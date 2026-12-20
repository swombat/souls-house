require "test_helper"
require_relative "cross_account_sweep/support"
require_relative "cross_account_sweep/inventory"
# Static requires: the CI shard planner refuses dynamic ones.
require_relative "cross_account_sweep/cases_witness"
require_relative "cross_account_sweep/cases_agents_and_conversations"
require_relative "cross_account_sweep/cases_conversation_parts"
require_relative "cross_account_sweep/cases_account_things"
require_relative "cross_account_sweep/cases_writes"
require_relative "cross_account_sweep/cases_rhythms_and_memory"
require_relative "cross_account_sweep/cases_guests_and_stones"
require_relative "cross_account_sweep/cases_field_tables"
require_relative "cross_account_sweep/cases_companion_devices"
require_relative "cross_account_sweep/cases_device_streams"
require_relative "cross_account_sweep/cases_field_items"
require_relative "cross_account_sweep/cases_field_recordings"
require_relative "cross_account_sweep/cases_field_voice_samples"
require_relative "cross_account_sweep/cases_field_collections"
require_relative "cross_account_sweep/cases_visits"
require_relative "cross_account_sweep/cases_service_connection_reads"
require_relative "cross_account_sweep/cases_telegram_media"
require_relative "cross_account_sweep/cases_idless"
require_relative "cross_account_sweep/cases_comms_postiz"
require_relative "cross_account_sweep/cases_conversation_writes"
require_relative "cross_account_sweep/cases_account_admin"
require_relative "cross_account_sweep/cases_companion_operations"
require_relative "cross_account_sweep/cases_self"
require_relative "cross_account_sweep/cases_me"
require_relative "cross_account_sweep/cases_resident_connections"
require_relative "cross_account_sweep/cases_resident_admin"
require_relative "cross_account_sweep/cases_memory"
require_relative "cross_account_sweep/cases_residents"
require_relative "cross_account_sweep/cases_posts"
require_relative "cross_account_sweep/cases_rooms_commitments_reflexes"
require_relative "cross_account_sweep/cases_repositories_watches"
require_relative "cross_account_sweep/cases_tags_plan_offer"
require_relative "cross_account_sweep/cases_telegram"
require_relative "cross_account_sweep/cases_invitations_session"
require_relative "cross_account_sweep/cases_reads"
require_relative "cross_account_sweep/cases_self_reads"
require_relative "cross_account_sweep/cases_admin_gate"

# Every /api/v1 route, read from the router, sits in exactly one of four places:
#
#   1. swept (cross_account_sweep/cases_*.rb): another account's key gets 404
#      and writes nothing, and the key's own account reaches the action; or,
#      for a route that acts on the caller itself (sweep_self), each caller
#      reads and changes only its own, even naming the other's account; or,
#      for a route that crosses accounts on purpose (sweep_gate), only a
#      site admin's person key passes and it sees every account;
#   2. SHARED: answers alike for every account, on purpose, with a reason;
#   3. NOT_SWEPT: named, not yet covered. Compared by name, so retiring one
#      cannot make room for another;
#   4. OTHER_AUTH: never sees an API key; its own credential is recorded and
#      probed, so a dropped callback fails instead of passing as an exemption.
#
# Moving a route from 3 to 2 is a product decision; it shows up as a diff here.
# "Classified" (this file's first test) is not "swept" (the generated tests).
class Api::V1::CrossAccountSweepTest < ActionDispatch::IntegrationTest

  include ApiV1CrossAccountSweep
  include ActiveJob::TestHelper

  # Interactive stones (the write-link cases) need their separate domain set.
  setup do
    @stones_domain = ENV["SOULSHOUSE_STONES_DOMAIN"]
    ENV["SOULSHOUSE_STONES_DOMAIN"] = "soulstones.test"
  end

  teardown do
    ENV["SOULSHOUSE_STONES_DOMAIN"] = @stones_domain
    WebMock.reset! # the visited-house stubs (cases_visits.rb)
  end

  # A header credential must be what refuses: 401 or 403. A 404 there could be
  # a bogus id failing its lookup with the credential check gone (Reed). Only
  # routes whose credential is the path or body token itself may answer 404.
  HEADER_DENIALS = [ 401, 403 ].freeze
  TOKEN_DENIALS = [ 401, 403, 404 ].freeze
  WRITE_SQL = /\A\s*(INSERT\s+INTO|UPDATE|DELETE\s+FROM|TRUNCATE)\s+"?(\w+)"?/i
  # ApiKey#touch_usage!, exactly; its id bind must be the acting key's.
  USAGE_TOUCH_SQL = /\AUPDATE "api_keys" SET "last_used_at" = \$1, "last_used_ip" = \$2 WHERE "api_keys"."id" = \$3\z/

  test "every cases file on disk is required above" do
    on_disk = Dir[File.join(__dir__, "cross_account_sweep", "cases_*.rb")].map { |f| File.basename(f, ".rb") }
    required = File.read(__FILE__).scan(%r{require_relative "cross_account_sweep/(cases_\w+)"}).flatten
    assert_equal on_disk.sort, required.sort
  end

  test "every /api/v1 route is in exactly one place, and every place names only real routes" do
    routes = ApiV1CrossAccountSweep.router.keys
    places = {
      "swept" => CASES.keys, "swept (self)" => SELF_CASES.keys, "swept (gate)" => GATE_CASES.keys,
      "SHARED" => SHARED.keys, "NOT_SWEPT" => NOT_SWEPT, "OTHER_AUTH" => OTHER_AUTH.keys
    }

    places.each do |name, keys|
      assert_empty keys.tally.select { |_, n| n > 1 }.keys, "#{name} lists a route twice"
      assert_empty keys - routes, "#{name} names routes the router no longer has (stale)"
    end
    overlaps = places.to_a.combination(2).filter_map do |(a, ak), (b, bk)|
      common = ak & bk
      "#{a} and #{b}: #{common.join(', ')}" if common.any?
    end
    assert_empty overlaps, "routes in two places"
    assert_empty routes - places.values.flatten, "routes in no place: classify each one"
  end

  test "API-key routes run authenticate_api_key! and OTHER_AUTH routes do not" do
    ApiV1CrossAccountSweep.router.each do |key, target|
      callbacks = ApiV1CrossAccountSweep.before_callbacks(target[:controller], target[:action])
      if OTHER_AUTH.key?(key)
        assert_not_includes callbacks.map { |c| c.delete_suffix("?") }, "authenticate_api_key!",
          "#{key} is in OTHER_AUTH but takes an API key: sweep or classify it instead"
      else
        assert_includes callbacks, "authenticate_api_key!", "#{key} skips API-key auth: move it to OTHER_AUTH with its mechanism"
      end
    end
  end

  # A smoke probe, not proof that the named credential is what refused: a
  # bogus id can fail its lookup before any credential check runs. The real
  # guarantees live in each controller's focused tests.
  test "OTHER_AUTH routes turn away a bogus credential (smoke probe)" do
    wrong = OTHER_AUTH.flat_map do |key, mechanism|
      next [] if mechanism.is_a?(Hash) && mechanism[:public].present?

      verbs, template = key.split(" ", 2)
      path = probe_path(template)
      denials = TOKEN_CREDENTIAL_ROUTES.include?(key) ? TOKEN_DENIALS : HEADER_DENIALS
      verbs.split("|").filter_map do |verb|
        # A path the router doesn't match would 404 without reaching the controller.
        assert_routes_to key, verb.downcase.to_sym, path
        send(verb.downcase, path, headers: { "Authorization" => "Bearer sweep-bogus" })
        "#{verb} #{template} (#{mechanism}): #{response.status}" unless denials.include?(response.status)
      end
    end
    assert_empty wrong, "OTHER_AUTH routes that did not turn away a bogus credential with #{HEADER_DENIALS} (#{TOKEN_DENIALS} for token routes)"
  end

  CASES.each_value do |c|
    c.keys.each do |kind|
      test "#{c.route}, #{kind} key: another account's is #{c.outsider} with no state change; the owner's is #{c.own_status(kind)}" do
        outsider = ApiV1CrossAccountSweep.make_side("outsider")
        owner = ApiV1CrossAccountSweep.make_side("owner")
        target = c.build.call(owner, kind)
        assert_routes_to c.route, c.verb, target[:path]
        assert target[:effect] || target[:read] || c.verb == :get, "#{c.route} is a write: name its effect"
        # The outsider gets the same setup in its own account (a vault, a seat,
        # a feature switched on), so its 404 can't come from lacking one (Reed).
        outsiders_own = c.build.call(outsider, kind)

        before = ApiV1CrossAccountSweep.fingerprint(acting_key: outsider.key(kind))
        WebMock::RequestRegistry.instance.reset!
        writes = sql_writes(outsider.key(kind)) do
          assert_no_enqueued_jobs { request_as outsider, kind, c, target }
        end
        assert_status c.outsider, "#{c.route}: an outsider's #{kind} key reached #{target[:path]}"
        # A route that skips another account's IDs answers 200, so its body
        # must show that nothing was acted on (Mira, #1316).
        unless c.outsider == :not_found
          assert target[:outsider_body], "#{c.route}: an outsider's #{c.outsider} needs outsider_body"
          target[:outsider_body].each do |field, value|
            shown = response.parsed_body[field.to_s]
            if value.respond_to?(:call)
              assert value.call(shown, outsiders_own), "#{c.route}: an outsider's #{kind} response #{field}: #{shown.inspect}"
            else
              assert_equal value, shown, "#{c.route}: an outsider's #{kind} response #{field}"
            end
          end
        end
        assert_no_outbound target, "#{c.route}: a denied #{kind} request"
        assert_empty writes, "#{c.route}: a denied #{kind} request issued writes"
        after = ApiV1CrossAccountSweep.fingerprint(acting_key: outsider.key(kind))
        assert_empty before.keys.reject { |table| before[table] == after[table] },
          "#{c.route}: a denied #{kind} request changed these tables"

        if target[:read]
          assert_without_effect(owner.key(kind), target, "#{c.route}: the owner's read") do
            request_as owner, kind, c, target
          end
        else
          request_as owner, kind, c, target
        end
        assert_status c.own_status(kind), "#{c.route}: the owner's #{kind} key, same target"
        assert_equal target.fetch(:seen), target[:read].call(response.parsed_body) if target[:read]
        # A write case names the change the owner's request makes, so a status
        # alone can't pass for the operation having happened.
        assert target[:effect].call, "#{c.route}: the owner's #{kind} request did not make its change" if target[:effect]
        request_as outsider, kind, c, outsiders_own
        assert_status c.own_status(kind), "#{c.route}: the outsider's #{kind} key on its own equivalent target"
        if outsiders_own[:read]
          assert_not_equal target.fetch(:seen), outsiders_own.fetch(:seen)
          assert_equal outsiders_own.fetch(:seen), outsiders_own[:read].call(response.parsed_body)
        end
      end
    end

    c.refused.each do |kind, status|
      test "#{c.route} refuses a #{kind} key with #{status}, on the owner's own target, with no state change" do
        owner = ApiV1CrossAccountSweep.make_side("owner")
        target = c.build.call(owner, kind)
        assert_routes_to c.route, c.verb, target[:path]
        # A refusal is held to what the cross-account 404 is held to: nothing
        # written, nothing enqueued, every table as it was (Mira, #1267).
        assert_without_effect(owner.key(kind), target, "#{c.route}: a refused #{kind} request") do
          request_as owner, kind, c, target
        end
        assert_status status, "#{c.route}: the owner's #{kind} key was expected to be refused"
      end
    end
  end

  SELF_CASES.each_value do |c|
    test "#{c.route}, #{c.key} key: each caller reads and changes only its own, even naming the other's account" do
      a = ApiV1CrossAccountSweep.make_side("a")
      b = ApiV1CrossAccountSweep.make_side("b")
      # By identity: a build may replace a side's key (DELETE /session signs
      # its own key out), which changes the Side struct's value hash.
      targets = {}.compare_by_identity
      targets[a] = c.build.call(a)
      targets[b] = c.build.call(b)
      targets.each_value { |t| assert_routes_to c.route, c.verb, t[:path] }
      # A read names what it shows (read:); anything else is a write. A POST
      # can be a read (a recall answers from the caller's own vault).
      reads = targets[a].key?(:read)
      if reads
        assert_not_equal targets[a][:seen], targets[b][:seen], "#{c.route}: seed the two sides so their reads can be told apart"
      else
        assert targets.values.all? { |t| t[:effect] && t[:state] }, "#{c.route} is a write: name its effect and state"
      end

      [ [ a, b ], [ b, a ] ].each do |me, other|
        theirs = targets[other]
        [ [ {}, c.own, "its own request" ],
          [ { account_id: other.account.to_param }, c.named, "naming #{other.name}'s account" ] ].each do |extra, status, label|
          # A write starts from freshly seeded state each time, its effect not
          # yet true, so a request that does nothing can't pass on the change
          # an earlier one made (Mira, #1320).
          mine = reads ? targets[me] : c.build.call(me)
          assert_not mine[:effect].call, "#{c.route}: #{me.name}'s seeded state already shows the change" unless reads
          target = mine.merge(params: mine.fetch(:params, {}).merge(extra))
          others_before = theirs[:state]&.call
          if status == c.own
            request_as me, c.key, c, target
          else
            # A named request that is refused is held to what any refusal is
            # held to, on the caller's side too (Mira, #1322).
            assert_without_effect(me.key(c.key), target, "#{c.route}: #{me.name}'s #{c.key} key, #{label}, refused") do
              request_as me, c.key, c, target
            end
          end
          assert_status status, "#{c.route}: #{me.name}'s #{c.key} key, #{label}"
          unless reads
            # The other side is untouched whether or not the request succeeded.
            others_after = theirs[:state].call
            assert others_before == others_after, "#{c.route}: #{me.name}'s write, #{label}, changed #{other.name}'s (#{others_before.inspect} -> #{others_after.inspect})"
          end
          next unless status == c.own

          if reads
            assert_equal mine[:seen], mine[:read].call(response.parsed_body), "#{c.route}: #{me.name}'s read, #{label}, shows another's"
          else
            assert mine[:effect].call, "#{c.route}: #{me.name}'s write, #{label}, did not make its change"
          end
        end
      end
    end

    c.refused.each do |kind, status|
      test "#{c.route} refuses a #{kind} key with #{status}, on the caller's own state, with no state change" do
        owner = ApiV1CrossAccountSweep.make_side("owner")
        target = c.build.call(owner)
        assert_without_effect(owner.key(kind), target, "#{c.route}: a refused #{kind} request") do
          request_as owner, kind, c, target
        end
        assert_status status, "#{c.route}: the owner's #{kind} key was expected to be refused"
      end
    end
  end

  GATE_CASES.each_value do |c|
    test "#{c.route}: a person key without site admin and a site admin's resident key get 403 showing nothing of b; the site admin's person key sees a and b" do
      a = ApiV1CrossAccountSweep.make_side("a")
      b = ApiV1CrossAccountSweep.make_side("b")
      admin = ApiV1CrossAccountSweep.make_side("admin")
      admin.user.update_columns(is_site_admin: true)
      target = c.build.call(a, b)
      assert_routes_to c.route, c.verb, target[:path]

      [ [ a, :human, "#{a.name}'s person key (not a site admin)" ],
        [ admin, :resident, "the site admin's own resident key" ] ].each do |side, kind, label|
        assert_without_effect(side.key(kind), target, "#{c.route}: #{label}") do
          request_as side, kind, c, target
        end
        assert_status :forbidden, "#{c.route}: #{label}"
        shown = target[:b_marks].select { |mark| response.body.include?(mark) }
        assert_empty shown, "#{c.route}: #{label} was refused with b's in the body"
      end

      request_as admin, :human, c, target
      assert_status :ok, "#{c.route}: the site admin's person key"
      assert_equal target[:seen], target[:read].call(response.parsed_body), "#{c.route}: the site admin's report does not show exactly a and b"
    end
  end

  private

  # The request in the block leaves no trace: no write statements, no jobs,
  # no outbound call, every table as it was.
  def assert_without_effect(acting_key, target, label)
    before = ApiV1CrossAccountSweep.fingerprint(acting_key: acting_key)
    WebMock::RequestRegistry.instance.reset!
    writes = sql_writes(acting_key) do
      assert_no_enqueued_jobs { yield }
    end
    assert_no_outbound target, label
    assert_empty writes, "#{label} issued writes"
    after = ApiV1CrossAccountSweep.fingerprint(acting_key: acting_key)
    assert_empty before.keys.reject { |table| before[table] == after[table] },
      "#{label} changed these tables"
  end

  # Write statements attempted while the block runs, as "OPERATION table"
  # (never values), apart from the acting key's own usage stamp.
  def sql_writes(acting_key)
    writes = []
    callback = ->(*, payload) do
      sql = payload[:sql].to_s
      match = sql.match(WRITE_SQL) or next
      next if usage_touch?(sql, payload, acting_key)

      writes << "#{match[1].split.first.upcase} #{match[2]}"
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    writes
  end

  def request_as(side, kind, sweep_case, target)
    extra = target[:headers].respond_to?(:call) ? target[:headers].call : target.fetch(:headers, {})
    headers = extra.merge("Authorization" => "Bearer #{side.key(kind).raw_token}")
    params = target.fetch(:params, {})
    # JSON unless the case says otherwise (as: nil sends a file as multipart).
    as = target.key?(:as) ? target[:as] : (:json unless sweep_case.verb == :get)
    request = -> { send(sweep_case.verb, target[:path], params:, headers:, as:) }
    # around: wraps every request on this target, outsider's and owner's alike
    # (a stubbed outbound client), so a gate that let the outsider through
    # would reach the same stub and answer like the owner.
    target[:around] ? target[:around].call(request) : request.call
  end

  def usage_touch?(sql, payload, acting_key)
    return false unless sql.match?(USAGE_TOUCH_SQL)

    binds = payload[:type_casted_binds]
    binds = binds.call if binds.respond_to?(:call)
    binds.to_a.last.to_i == acting_key.id
  end

  # Fills a route template with values its constraints accept. A glob gets a
  # restic lock name, an operation every backup verb accepts, so the request
  # reaches the signature check instead of refusing its shape first.
  def probe_path(template)
    digest = "0" * 64
    template.gsub(/\(\/\*\w+\)/, "/locks/#{digest}")
      .gsub(%r{(host_runner/images/):id}, "\\1sha256:#{digest}")
      .gsub(%r{(host_runner/(?:seeds|runner_bundles|birth_bundles)/):id}, "\\1#{digest}")
      .gsub(/:[a-z_]\w*/, "sweep-bogus")
  end

  # Nothing left the house for a denied or refused request: no HTTP request
  # through WebMock (registry reset just before it), and no call recorded by
  # the target's stubbed client (outbound:, a lambda returning the calls so
  # far). Checked before any owner request can add to the same trace (Mira).
  def assert_no_outbound(target, label)
    requested = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map(&:to_s)
    assert_empty requested, "#{label} made HTTP requests"
    assert_empty target[:outbound].call, "#{label} reached the stubbed outbound client" if target[:outbound]
  end

  # Exact: :ok is 200 and only 200.
  def assert_status(expected, message)
    assert_equal Rack::Utils.status_code(expected), response.status, "#{message} (body: #{response.body.to_s[0, 300]})"
  end

  # The path routes to the route it is meant to exercise, not a neighbour,
  # and not nowhere.
  def assert_routes_to(route_key, verb, path)
    expected = ApiV1CrossAccountSweep.router.fetch(route_key)
    recognized = Rails.application.routes.recognize_path(path, method: verb)
    assert_equal expected.values_at(:controller, :action), recognized.values_at(:controller, :action),
      "#{route_key}: built path #{path} routes elsewhere"
  end

end
