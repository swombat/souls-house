require "net/http"
require "json"

# Starts the production deploy workflows from the site-admin menu.
#
# The deploy workflows only attach the deploy key when the GitHub actor is
# the owner (see .github/workflows/deploy-house.yml), so the token used here
# acts as the owner's hand. It should be a fine-grained PAT scoped to this one
# repository with Actions read/write and nothing else, stored at
# credentials.github.deploy_token. Nothing here can choose what ships: every
# dispatch is pinned to master, which is reviewed and protected.
class HouseDeploy

  WORKFLOWS = {
    "rails" => {
      file: "deploy-rails.yml",
      name: "Deploy Rails",
      description: "Rebuild and restart the Rails app from master. This page will reconnect when it comes back."
    },
    "runtime" => {
      file: "deploy-runtime.yml",
      name: "Rebuild residents",
      description: "Rebuild resident images from master, keeping the Chaos revision they already run."
    },
    "chaos" => {
      file: "deploy-chaos.yml",
      name: "Update Chaos",
      description: "Adopt the current Chaos release in resident images."
    },
    "both" => {
      file: "deploy-both.yml",
      name: "Deploy both",
      description: "Rails and Chaos together."
    }
  }.freeze

  # Runs on its own when CI passes on master (Rails only). Listed with the
  # manual runs so the page shows every deploy, but there is no button for it.
  AUTOMATIC = {
    key: "rails_auto",
    file: "deploy-rails-on-green.yml",
    name: "Deploy Rails (automatic, after green CI)"
  }.freeze

  REF = "master"
  TIMEOUT = 10

  class Error < StandardError; end

  # (method, path, body) -> [status_code, headers_hash, parsed_body_or_nil]
  class_attribute :transport, default: ->(method, path, body) { HouseDeploy.http(method, path, body) }

  class_attribute :token_source, default: -> { Rails.application.credentials.dig(:github, :deploy_token) }

  # The sha the running build was made from (Kamal sets it), so the page can
  # tell whether master is ahead of what is live.
  class_attribute :deployed_version_source, default: -> { ENV["KAMAL_VERSION"] }

  def self.token
    token_source.call.presence
  end

  def self.configured?
    token.present?
  end

  def self.repo
    DeployInfo.repo
  end

  def self.workflows
    WORKFLOWS.map { |key, config| { key: key, name: config[:name], description: config[:description] } }
  end

  def self.dispatch!(key)
    config = WORKFLOWS.fetch(key.to_s) { raise Error, "Unknown deploy: #{key}" }
    raise Error, "No deploy token configured" unless configured?

    status, _headers, body = transport.call(:post, "/repos/#{repo}/actions/workflows/#{config[:file]}/dispatches", { ref: REF })
    return config if [ 200, 204 ].include?(status)

    raise Error, failure_message(status, body)
  end

  # Recent deploy runs, manual and automatic, newest first, plus the token's
  # expiry as GitHub reports it on every authenticated response. If only the
  # automatic listing fails, the manual runs still come back and
  # partial_error says what is missing.
  def self.status(limit: 10)
    return { configured: false, runs: [], token_expires_at: nil, error: nil } unless configured?

    status, headers, body = transport.call(:get, "/repos/#{repo}/actions/runs?event=workflow_dispatch&branch=#{REF}&per_page=50", nil)
    expires_at = parse_expiry(headers)
    unless status == 200 && body.is_a?(Hash)
      return { configured: true, runs: [], token_expires_at: expires_at, error: failure_message(status, body) }
    end

    automatic, partial_error = automatic_runs
    runs = (deploy_runs(body) + automatic).sort_by { |run| run[:created_at].to_s }.reverse.first(limit)
    upcoming = partial_error ? nil : next_deploy(automatic)
    # Couldn't read master: say so, so the page keeps the row it already has
    # instead of clearing it on a GitHub blip.
    next_unknown = partial_error.present? || upcoming == :unknown
    upcoming = nil if upcoming == :unknown

    { configured: true, runs: runs, next: upcoming, next_unknown: next_unknown,
      token_expires_at: expires_at, error: nil, partial_error: partial_error }
  end

  # What happens next when master is ahead of the running build and no
  # automatic run for master's head is listed yet. A superseded run reads like
  # the end of the story; the next deploy is the newer commit's own green CI,
  # and this says where that stands. nil when live is master, when an
  # automatic run for master's head is already on the list, or when there is
  # no deployed sha. :unknown when GitHub didn't say what master is.
  #
  # state: waiting_ci / starting (CI green, deploy run not listed yet) /
  # ci_failed / ci_cancelled / ci_unknown (CI lookup failed; worth retrying).
  def self.next_deploy(automatic)
    deployed = deployed_version_source.call.to_s[DeployInfo::SHA, 1]
    return nil if deployed.blank?

    status, _headers, commit = transport.call(:get, "/repos/#{repo}/commits/#{REF}", nil)
    return :unknown unless status == 200 && commit.is_a?(Hash) && commit["sha"].is_a?(String)

    sha = commit["sha"]
    return nil if sha.start_with?(deployed)

    short = sha.first(7)
    return nil if automatic.any? { |run| run[:head_sha] == short }

    status, _headers, body = transport.call(:get, "/repos/#{repo}/actions/workflows/#{CI_FILE}/runs?head_sha=#{sha}&event=push&per_page=1", nil)
    ci = status == 200 && body.is_a?(Hash) ? Array(body["workflow_runs"]).first : nil

    {
      head_sha: short,
      message: commit.dig("commit", "message").to_s.lines.first.to_s.strip.truncate(80),
      state: next_state(status, ci),
      url: ci&.dig("html_url") || commit["html_url"]
    }
  end

  def self.next_state(status, ci)
    return "ci_unknown" unless status == 200
    # A push's CI run can take a few seconds to be listed.
    return "waiting_ci" if ci.nil? || ci["status"] != "completed"

    case ci["conclusion"]
    when "success" then "starting"
    when "cancelled" then "ci_cancelled"
    else "ci_failed"
    end
  end

  DEPLOYING_TTL = 15.seconds
  # CI on master counts: a merge waits on it before the automatic deploy runs.
  CI_FILE = "ci.yml"

  # Statuses GitHub gives a run that hasn't finished. Asked for by status, so a
  # long deploy can't drop off a page of newer, finished runs.
  ACTIVE_STATUSES = %w[in_progress queued waiting].freeze

  # The workflows whose runs on master mean the pipeline is moving.
  PIPELINE_PATHS = (WORKFLOWS.values.map { |config| config[:file] } + [ AUTOMATIC[:file], CI_FILE ])
    .map { |file| ".github/workflows/#{file}" }.freeze

  # Whether master's pipeline is moving right now: CI on master or any deploy
  # workflow, manual or automatic, queued or running. true, false, or nil when
  # it can't be told (no token, GitHub unreachable). One listing per active
  # status, asked at the same time: when nothing is running every listing has
  # to come back empty before the answer is false, and one after another that
  # was three waits on GitHub for each read. Cached briefly because the
  # site-admin badge asks on every page.
  def self.deploying?
    return nil unless configured?

    Rails.cache.fetch("house_deploy/deploying:#{repo}", expires_in: DEPLOYING_TTL, skip_nil: true) do
      answers = CommitStatus.parallel_map(ACTIVE_STATUSES) { |run_status| pipeline_run_listed?(run_status) }
      # One listing that found a run settles it. Otherwise a listing that
      # failed leaves it unknown: the run may be in the one we couldn't read.
      if answers.include?(true) then true
      elsif answers.include?(nil) then nil
      else false
      end
    end
  rescue StandardError => e
    Rails.logger.warn("[HouseDeploy] deploying?: #{e.class}: #{e.message}")
    nil
  end

  # Whether GitHub lists a run of CI or a deploy workflow on master with this
  # status. nil when the listing couldn't be read, which includes one that
  # raised: the listings are asked together, and an error that escaped here
  # would throw away a run another listing had found.
  def self.pipeline_run_listed?(run_status)
    status, _headers, body = transport.call(:get, "/repos/#{repo}/actions/runs?branch=#{REF}&status=#{run_status}&per_page=100", nil)
    return nil unless status == 200 && body.is_a?(Hash)

    Array(body["workflow_runs"]).any? { |run| PIPELINE_PATHS.include?(run["path"].to_s.split("@").first) && run["status"] != "completed" }
  rescue StandardError => e
    Rails.logger.warn("[HouseDeploy] deploying? (#{run_status}): #{e.class}: #{e.message}")
    nil
  end

  def self.deploy_runs(body)
    files = WORKFLOWS.to_h { |key, config| [ ".github/workflows/#{config[:file]}", key ] }
    files[".github/workflows/#{AUTOMATIC[:file]}"] = AUTOMATIC[:key]
    names = WORKFLOWS.transform_values { |config| config[:name] }.merge(AUTOMATIC[:key] => AUTOMATIC[:name])

    Array(body.is_a?(Hash) ? body["workflow_runs"] : nil).filter_map { |run|
      key = files[run["path"].to_s.split("@").first]
      next unless key
      # A skipped automatic run is a CI run that didn't pass: nothing deployed.
      next if run["conclusion"] == "skipped"

      {
        id: run["id"],
        # A rerun keeps the run id and bumps run_attempt; outcomes and job
        # evidence belong to one attempt.
        attempt: (run["run_attempt"] || 1).to_i,
        workflow: key,
        name: names[key],
        status: run["status"],
        conclusion: run["conclusion"],
        head_sha: run["head_sha"].to_s.first(7),
        actor: run.dig("triggering_actor", "login") || run.dig("actor", "login"),
        created_at: run["created_at"],
        updated_at: run["updated_at"],
        url: run["html_url"]
      }
    }
  end

  DEPLOYED_STEP = "Deployment verified"
  SUPERSEDED_STEP = "Master moved on, nothing deployed"
  DEFERRED_STEP = "A backup held the switch, nothing deployed"

  # The automatic workflow is triggered by workflow_run, so the
  # workflow_dispatch listing never includes it. Returns [runs, error].
  #
  # A successful automatic run doesn't by itself mean anything shipped: the
  # deploy job can be skipped, or the host can find master has moved on. So
  # each finished run's outcome comes from which marker step ran, and the
  # commit shown is the one CI tested (carried in the run name), not the
  # workflow run's own head_sha.
  def self.automatic_runs(limit: 5)
    status, _headers, body = transport.call(:get, "/repos/#{repo}/actions/workflows/#{AUTOMATIC[:file]}/runs?branch=#{REF}&per_page=#{limit}", nil)
    return [ [], "Couldn't list automatic deploys: #{failure_message(status, body)}" ] unless status == 200 && body.is_a?(Hash)

    raw = Array(body["workflow_runs"]).index_by { |run| run["id"] }
    runs = deploy_runs(body).select { |run| run[:workflow] == AUTOMATIC[:key] }.first(limit).map { |run|
      tested = raw.dig(run[:id], "display_title").to_s[/\b[0-9a-f]{40}\b/]
      run.merge(head_sha: tested.to_s.first(7).presence || "?", outcome: automatic_outcome(run))
    }
    [ runs, nil ]
  end

  # deployed / superseded / not_deployed for a finished successful run. A
  # superseded host outcome fails the GitHub job (#313: green with nothing
  # shipped looked like a deploy), so a failed run is read too, but only to
  # name superseded; any other failure is nil and its conclusion says so.
  # nil while running.
  # A finished attempt never changes, so its outcome is cached per attempt.
  # (A rerun keeps the run id, so caching by id alone would show the first
  # attempt's outcome for every later one.)
  def self.automatic_outcome(run)
    return nil unless run[:status] == "completed" && %w[success failure].include?(run[:conclusion])

    attempt = (run[:attempt] || 1).to_i
    Rails.cache.fetch([ "house_deploy/automatic_outcome", run[:id], attempt, run[:conclusion] ], expires_in: 1.day, skip_nil: true) do
      status, _headers, body = transport.call(:get, "/repos/#{repo}/actions/runs/#{run[:id]}/attempts/#{attempt}/jobs", nil)
      next nil unless status == 200 && body.is_a?(Hash)

      ran = Array(body["jobs"]).flat_map { |job| Array(job["steps"]) }
        .select { |step| step["conclusion"] == "success" }.map { |step| step["name"] }
      if run[:conclusion] == "failure"
        if ran.include?(SUPERSEDED_STEP) then "superseded"
        elsif ran.include?(DEFERRED_STEP) then "deferred"
        end
      elsif ran.include?(DEPLOYED_STEP) then "deployed"
      elsif ran.include?(SUPERSEDED_STEP) then "superseded"
      else "not_deployed"
      end
    end
  end

  def self.failure_message(status, body)
    detail = body.is_a?(Hash) ? body["message"] : nil
    case status
    when 401 then "GitHub rejected the deploy token (expired or revoked?)"
    when 403, 404 then "The deploy token can't run workflows on #{repo}#{": #{detail}" if detail}"
    when nil then "GitHub unreachable"
    else "GitHub returned #{status}#{": #{detail}" if detail}"
    end
  end

  def self.parse_expiry(headers)
    raw = headers.to_h.transform_keys { |k| k.to_s.downcase }["github-authentication-token-expiration"]
    raw = raw.first if raw.is_a?(Array)
    return nil if raw.blank?

    Time.zone.parse(raw.to_s)&.iso8601
  rescue ArgumentError
    nil
  end

  def self.http(method, path, body)
    uri = URI("https://api.github.com#{path}")
    request = method == :post ? Net::HTTP::Post.new(uri) : Net::HTTP::Get.new(uri)
    request["Accept"] = "application/vnd.github+json"
    request["X-GitHub-Api-Version"] = "2022-11-28"
    request["Authorization"] = "Bearer #{token}"
    if body
      request["Content-Type"] = "application/json"
      request.body = JSON.generate(body)
    end
    response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: TIMEOUT, read_timeout: TIMEOUT) do |http|
      http.request(request)
    end
    parsed = response.body.present? ? (JSON.parse(response.body) rescue nil) : nil
    [ response.code.to_i, response.each_header.to_h, parsed ]
  rescue StandardError => e
    Rails.logger.warn("[HouseDeploy] #{method} #{path}: #{e.class}: #{e.message}")
    [ nil, {}, nil ]
  end

end
