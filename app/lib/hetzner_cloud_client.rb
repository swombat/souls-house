# Thin client for the Hetzner Cloud servers API, for resident placement.
#
# Deliberately small and not wired to anything yet: create, find and delete
# one server. It holds the procurement boundary, so it fails closed:
#
# * no default token; a blank token raises NotConfigured before any request,
#   and requests only ever go to the fixed production API origin
# * server types and locations must be on an explicit allowlist
# * SSH keys are required, so Hetzner never generates a root password;
#   callers only ever receive Server values, which have no field for one
# * a create whose outcome is not known (timeout, dropped connection, 5xx,
#   unreadable or malformed success) raises CreateOutcomeUnknown, which is
#   never retryable here. Retry decisions belong to the durable operation
#   layer that will call this client.
# * labels support discovery, not idempotency: Hetzner will accept two creates
#   with the same labels, and an empty find_by_placement shortly after an
#   unknown create is not proof that no server was bought
# * delete checks that the server is managed by this house AND belongs to the
#   expected placement before sending DELETE, and reports acceptance, not
#   completion: Hetzner deletes asynchronously
class HetznerCloudClient

  BASE_URL = "https://api.hetzner.cloud/v1".freeze
  MANAGED_LABEL = "souls-house/managed".freeze
  PLACEMENT_LABEL = "souls-house/placement".freeze
  # Discovery only, like the placement label: never idempotency or proof.
  OPERATION_LABEL = "souls-house/operation".freeze
  LIST_PAGE_SIZE = 50
  # More pages than this for one label selector is not a listing we trust.
  LIST_MAX_PAGES = 20
  PAGINATION_KEYS = %w[page per_page next_page last_page total_entries].freeze
  RETRYABLE_CODES = %w[rate_limit_exceeded locked conflict timeout unavailable].freeze
  CAPACITY_CODES = %w[resource_unavailable resource_limit_exceeded placement_error].freeze
  # Only these refusals keep Hetzner's own sentence: theirs is a fixed text
  # about the account or the datacentre ("Primary IP limit exceeded"). Other
  # codes, invalid_input above all, can quote what was sent, and the create
  # carries an enrollment token, so their text is never kept.
  MESSAGE_KEPT_CODES = CAPACITY_CODES
  PROVIDER_MESSAGE_MAX = 160
  LIMIT_NAME = /\A[a-z][a-z0-9_]{0,63}\z/
  LIMIT_NAMES_MAX = 5
  NETWORK_ERRORS = [SystemCallError, IOError, Timeout::Error, SocketError, OpenSSL::SSL::SSLError].freeze

  class Error < StandardError

    # provider_message: Hetzner's one-line refusal text, for MESSAGE_KEPT_CODES
    # only. limit_names: the limits a resource_limit_exceeded names, e.g.
    # primary_ip_limit. Both empty for anything this house raised itself.
    attr_reader :status, :code, :provider_message, :limit_names

    def initialize(message, status: nil, code: nil, provider_message: nil, limit_names: [])
      super(message)
      @status = status
      @code = code
      @provider_message = provider_message
      @limit_names = limit_names
    end

    # Whether the same read or delete may reasonably be tried again later.
    def retryable?
      RETRYABLE_CODES.include?(code) || status.to_i >= 500
    end

  end

  class NotConfigured < Error; end

  class Refused < Error

    def retryable? = false

  end

  class NotFound < Error; end
  # Stock or project limits: Hetzner could not supply this type/location now.
  class CapacityUnavailable < Error; end
  # A server with this name already exists in the project.
  class NameTaken < Error; end
  # A paginated listing could not be read completely. Callers must not treat
  # the pages they did get as the whole answer.
  class IncompleteListing < Error; end

  # The create request may or may not have produced a server. Never retryable
  # from here: a blind retry can buy a second machine.
  class CreateOutcomeUnknown < Error

    def retryable? = false

  end

  Server = Data.define(:id, :name, :status, :server_type, :location, :image_id, :ipv4, :ipv6, :labels) do
    def self.from_api(json)
      new(
        id: json.fetch("id"),
        name: json["name"],
        status: json["status"],
        server_type: json.dig("server_type", "name"),
        location: json.dig("datacenter", "location", "name") || json.dig("location", "name"),
        image_id: json["image"].is_a?(Hash) ? json["image"]["id"] : nil,
        ipv4: json.dig("public_net", "ipv4", "ip"),
        ipv6: json.dig("public_net", "ipv6", "ip"),
        labels: json["labels"] || {}
      )
    end

    def managed?
      labels[MANAGED_LABEL] == "true"
    end

    def placement_id
      labels[PLACEMENT_LABEL]
    end

    def operation_id
      labels[OPERATION_LABEL]
    end
  end

  # A create returns its server and the action that boots it. The action id is
  # kept so reconciliation can tell "still starting" from "failed to start".
  Created = Data.define(:server, :action_id, :action_status)

  # Hetzner action states are running, success and error.
  Action = Data.define(:id, :command, :status, :error_code)

  # Hetzner accepted the delete; the server is gone only once the action
  # finishes, which a caller must reconcile (find_server returning nil).
  DeleteAccepted = Data.define(:server_id, :action_id, :action_status)

  def self.from_credentials
    config = Rails.application.credentials.hetzner_cloud || {}
    new(
      token: config[:api_token],
      allowed_server_types: Array(config[:allowed_server_types]),
      allowed_locations: Array(config[:allowed_locations])
    )
  end

  def initialize(token:, allowed_server_types:, allowed_locations:)
    require "net/http"

    @token = token.to_s
    @allowed_server_types = allowed_server_types.map(&:to_s).freeze
    @allowed_locations = allowed_locations.map(&:to_s).freeze
  end

  # Creates one resident server labelled with the house's placement record id.
  # Returns the Server; use create_server_with_action for the boot action too.
  def create_server(**kwargs)
    create_server_with_action(**kwargs).server
  end

  def create_server_with_action(name:, placement_id:, server_type:, location:, image:, ssh_keys:, user_data: nil, labels: {})
    refuse!("Server type is not on the allowlist") unless @allowed_server_types.include?(server_type.to_s)
    refuse!("Location is not on the allowlist") unless @allowed_locations.include?(location.to_s)
    refuse!("At least one SSH key is required") if Array(ssh_keys).empty?
    refuse!("A placement id is required") if placement_id.blank?

    payload = {
      name: name,
      server_type: server_type,
      location: location,
      image: image,
      ssh_keys: Array(ssh_keys),
      start_after_create: true,
      labels: labels.transform_keys(&:to_s).merge(MANAGED_LABEL => "true", PLACEMENT_LABEL => placement_id.to_s)
    }
    payload[:user_data] = user_data if user_data.present?

    body = request(:post, "/servers", payload)
    server = body["server"]
    unless server.is_a?(Hash) && server["id"].is_a?(Integer) && server["id"].positive?
      raise CreateOutcomeUnknown.new("Hetzner Cloud create returned success without a valid server id", code: "outcome_unknown")
    end

    begin
      action = body["action"].is_a?(Hash) ? body["action"] : {}
      action_id = action["id"].is_a?(Integer) && action["id"].positive? ? action["id"] : nil
      Created.new(server: Server.from_api(server), action_id:, action_status: action["status"])
    rescue TypeError, NoMethodError, KeyError
      # A server may have been bought even though its description is malformed.
      raise CreateOutcomeUnknown.new("Hetzner Cloud create returned a malformed server", code: "outcome_unknown")
    end
  end

  # Mean CPU (percent of one vCPU) over a window, or nil when Hetzner has no
  # points for it yet. Read-only.
  def server_cpu(id, start:, finish:)
    body = request(:get, "/servers/#{Integer(id)}/metrics", nil,
      type: "cpu", start: start.utc.iso8601, end: finish.utc.iso8601, step: 60)
    values = body.dig("metrics", "time_series", "cpu", "values") || []
    numbers = values.filter_map { |_time, value| Float(value, exception: false) }
    numbers.empty? ? nil : (numbers.sum / numbers.size).round(2)
  end

  # Gross monthly list price in EUR per location for each server type name:
  # { "cx23" => { "fsn1" => 4.15, ... } }. Read-only.
  def server_type_prices(names)
    Array(names).to_h do |name|
      body = request(:get, "/server_types", nil, name: name.to_s)
      type = Array(body["server_types"]).find { |row| row["name"] == name.to_s } || {}
      prices = Array(type["prices"]).to_h do |price|
        [ price["location"].to_s, Float(price.dig("price_monthly", "gross"), exception: false)&.round(2) ]
      end
      [ name.to_s, prices.compact ]
    end
  end

  def find_server(id)
    Server.from_api(request(:get, "/servers/#{Integer(id)}").fetch("server"))
  rescue NotFound
    nil
  end

  # Which locations can sell each server type right now, from GET
  # /server_types (the old /datacenters endpoint is gone since June 2026):
  # { "cx23" => { "fsn1" => false, "nbg1" => false, ... }, ... } for every
  # type Hetzner lists. One request, one page, a short timeout; a page that
  # says there are more raises IncompleteListing rather than answering for
  # half the types. Read-only.
  def server_type_availability
    body = request(:get, "/server_types", nil, { per_page: LIST_PAGE_SIZE }, 10)
    types = body["server_types"]
    incomplete!("of server types is malformed") unless types.is_a?(Array)
    incomplete!("of server types has more than one page") unless body.dig("meta", "pagination", "next_page").nil?

    types.each_with_object({}) do |type, result|
      next unless type.is_a?(Hash) && type["name"].is_a?(String)

      result[type["name"]] = Array(type["locations"]).each_with_object({}) do |location, places|
        next unless location.is_a?(Hash) && location["name"].is_a?(String)

        # A missing or non-boolean answer is not "unavailable": fail the check.
        incomplete!("of server types has a malformed availability") unless [ true, false ].include?(location["available"])

        places[location["name"]] = location["available"]
      end
    end
  end

  # Servers this house created for one placement (normally zero or one).
  def find_by_placement(placement_id)
    list_servers("#{MANAGED_LABEL}=true,#{PLACEMENT_LABEL}=#{placement_id}")
  end

  # Servers this house created for one procurement operation, every page.
  def find_by_operation(operation_id)
    list_servers("#{MANAGED_LABEL}=true,#{OPERATION_LABEL}=#{operation_id}")
  end

  # Returns the action, or nil when Hetzner says it does not exist. An answer
  # about a different action is an error, never a substitute.
  def find_action(id)
    action_from(request(:get, "/actions/#{Integer(id)}").fetch("action"), expected_id: Integer(id))
  rescue NotFound
    nil
  end

  # The create_server actions Hetzner holds for one server (normally one),
  # for recovering a boot action whose id the house never received.
  def create_actions_for(server_id)
    body = request(:get, "/servers/#{Integer(server_id)}/actions", nil, command: "create_server", per_page: LIST_PAGE_SIZE)
    actions = body["actions"]
    pagination = body.dig("meta", "pagination")
    incomplete!("of actions is missing pagination") unless actions.is_a?(Array) && pagination.is_a?(Hash)
    incomplete!("of actions is missing pagination") unless PAGINATION_KEYS.all? { |key| pagination.key?(key) }
    # One page only, and it must say it holds everything.
    unless pagination["page"] == 1 && pagination["next_page"].nil? && pagination["last_page"] == 1 &&
        pagination["total_entries"] == actions.size && actions.size <= LIST_PAGE_SIZE
      incomplete!("of actions is not complete")
    end

    actions.map { |json| action_from(json) }
  end

  # Asks Hetzner to delete a server that belongs to the given placement.
  # Returns DeleteAccepted, or :already_absent when the server does not exist.
  def delete_server(id, placement_id:)
    refuse!("A placement id is required") if placement_id.blank?

    server = find_server(id)
    return :already_absent if server.nil?
    refuse!("Server is not the one requested") unless server.id == Integer(id)
    refuse!("Server is not managed by this house") unless server.managed?
    refuse!("Server belongs to a different placement") unless server.placement_id == placement_id.to_s

    action = request(:delete, "/servers/#{server.id}")["action"] || {}
    DeleteAccepted.new(server_id: server.id, action_id: action["id"], action_status: action["status"])
  rescue NotFound
    :already_absent
  end

  # --- moving a resident between servers (Agents::ServerMove) ---------------
  #
  # Each of these acts on one server the house created, checked by its
  # managed label before anything is sent. They return the provider Action;
  # none waits for it. A request whose outcome is not known raises
  # ActionOutcomeUnknown: the caller reads the server's actions before
  # deciding to send it again.

  class ActionOutcomeUnknown < Error; end

  # Asks the operating system to shut down (ACPI). The server is off only
  # when find_server says so.
  def shutdown_server(id) = server_action(id, "shutdown")

  # Cuts the power. For a server that did not answer a shutdown, or a copy
  # that must not keep running.
  def poweroff_server(id) = server_action(id, "poweroff")

  def poweron_server(id) = server_action(id, "poweron")

  # Writes an image over the server's disk and starts it. Everything on the
  # server's disk is replaced.
  def rebuild_server(id, image:)
    server_action(id, "rebuild", { image: Integer(image) })
  end

  # Starts a snapshot of the server's disk. Returns [image id, Action].
  def create_snapshot(id, description:, labels: {})
    managed_server!(id)
    body = action_request("/servers/#{Integer(id)}/actions/create_image",
      { type: "snapshot", description: description.to_s.first(100),
        labels: labels.transform_keys(&:to_s).merge(MANAGED_LABEL => "true") })
    image_id = body.dig("image", "id")
    unless image_id.is_a?(Integer) && image_id.positive?
      raise ActionOutcomeUnknown.new("Hetzner Cloud snapshot returned no image id", code: "outcome_unknown")
    end

    [ image_id, action_from(body.fetch("action")) ]
  end

  # Snapshot image ids this house made that carry a label value.
  def snapshot_ids_labelled(key, value)
    body = request(:get, "/images", nil, type: "snapshot", per_page: LIST_PAGE_SIZE,
      label_selector: "#{MANAGED_LABEL}=true,#{key}=#{value}")
    images = body["images"]
    incomplete!("of images is malformed") unless images.is_a?(Array)
    incomplete!("of images has more than one page") unless body.dig("meta", "pagination", "next_page").nil?

    images.map { |image| image.fetch("id") }
  end

  # true once the image is gone (deleted now or already absent).
  def delete_snapshot(image_id)
    request(:delete, "/images/#{Integer(image_id)}")
    true
  rescue NotFound
    true
  end

  # The server's actions for one command, newest last.
  def server_actions(id, command)
    body = request(:get, "/servers/#{Integer(id)}/actions", nil, command: command.to_s, sort: "id:asc",
      per_page: LIST_PAGE_SIZE)
    actions = body["actions"]
    incomplete!("of actions is malformed") unless actions.is_a?(Array)

    actions.map { |json| action_from(json) }
  end

  private

  def managed_server!(id)
    server = find_server(id)
    raise NotFound.new("Hetzner Cloud server is absent", status: 404, code: "not_found") if server.nil?
    refuse!("Server is not managed by this house") unless server.managed?

    server
  end

  def server_action(id, command, payload = {})
    managed_server!(id)
    action_from(action_request("/servers/#{Integer(id)}/actions/#{command}", payload).fetch("action"))
  end

  # A POST that is not a create: an unknown outcome is its own error, so it
  # is never mistaken for a purchase that may exist.
  def action_request(path, payload)
    request(:post, path, payload)
  rescue CreateOutcomeUnknown => e
    raise ActionOutcomeUnknown.new(e.message, status: e.status, code: "action_outcome_unknown")
  rescue KeyError
    raise ActionOutcomeUnknown.new("Hetzner Cloud action reply is malformed", code: "action_outcome_unknown")
  end

  def action_from(json, expected_id: nil)
    raise Error.new("Hetzner Cloud action is malformed", code: "invalid_response") unless json.is_a?(Hash) && json["id"].is_a?(Integer)
    if expected_id && json["id"] != expected_id
      raise Error.new("Hetzner Cloud returned a different action", code: "mismatched_action")
    end

    error = json["error"].is_a?(Hash) ? json["error"]["code"] : nil
    Action.new(id: json["id"], command: json["command"], status: json["status"], error_code: error)
  end

  # Follows Hetzner's pagination to the end. Any page that cannot be read,
  # or pagination metadata that does not add up, raises rather than returning
  # a partial list: an absent server must never be inferred from a short read.
  def list_servers(selector)
    servers = []
    page = 1
    loop do
      raise IncompleteListing.new("Hetzner Cloud listing has too many pages", code: "incomplete_listing") if page > LIST_MAX_PAGES

      body = request(:get, "/servers", nil, label_selector: selector, page:, per_page: LIST_PAGE_SIZE)
      batch = body["servers"]
      pagination = body.dig("meta", "pagination")
      incomplete!("is missing pagination") unless batch.is_a?(Array) && pagination.is_a?(Hash)
      incomplete!("is missing pagination") unless PAGINATION_KEYS.all? { |key| pagination.key?(key) }

      total = pagination["total_entries"]
      last_page = pagination["last_page"]
      next_page = pagination["next_page"]
      unless pagination["page"] == page && pagination["per_page"] == LIST_PAGE_SIZE &&
          total.is_a?(Integer) && total >= 0 && last_page.is_a?(Integer) && last_page >= 1 &&
          batch.size <= LIST_PAGE_SIZE
        incomplete!("pagination is inconsistent")
      end

      servers.concat(batch.map { |json| Server.from_api(json) })
      if next_page.nil?
        # The last page must be the last page, and everything must be here.
        incomplete!("ended early") unless page == last_page && servers.size == total
        break
      end
      unless next_page == page + 1 && next_page <= last_page && batch.size == LIST_PAGE_SIZE
        incomplete!("pagination is inconsistent")
      end

      page = next_page
    end
    servers
  rescue TypeError, NoMethodError, KeyError
    raise IncompleteListing.new("Hetzner Cloud listing is malformed", code: "incomplete_listing")
  end

  def incomplete!(detail)
    raise IncompleteListing.new("Hetzner Cloud listing #{detail}", code: "incomplete_listing")
  end

  def refuse!(message)
    raise Refused.new(message, code: "refused")
  end

  # read_timeout is positional: callers pass query as bare keywords.
  def request(method, path, payload = nil, query = nil, read_timeout = 30)
    raise NotConfigured.new("Hetzner Cloud API token is not configured", code: "not_configured") if @token.blank?

    uri = URI("#{BASE_URL}#{path}")
    uri.query = URI.encode_www_form(query) if query.present?
    http_request = { get: Net::HTTP::Get, post: Net::HTTP::Post, delete: Net::HTTP::Delete }.fetch(method).new(uri)
    http_request["Authorization"] = "Bearer #{@token}"
    http_request["Content-Type"] = "application/json"
    http_request.body = payload.to_json if payload

    response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout:) do |http|
      http.request(http_request)
    end
    handle(response, method)
  rescue *NETWORK_ERRORS => e
    if method == :post
      raise CreateOutcomeUnknown.new("Hetzner Cloud create did not complete (#{e.class})", code: "outcome_unknown")
    end

    raise Error.new("Could not reach Hetzner Cloud (#{e.class})", code: "unavailable")
  end

  # Error text carries only Hetzner's error code and the HTTP status, never the
  # upstream message, which can echo request inputs. The message is kept apart,
  # and only for codes whose text is Hetzner's own (MESSAGE_KEPT_CODES).
  def handle(response, method)
    status = response.code.to_i
    body = response.body.present? ? JSON.parse(response.body) : {}
    body = {} unless body.is_a?(Hash)
    return body if status.between?(200, 299)

    error = body["error"].is_a?(Hash) ? body["error"] : {}
    code = error["code"].to_s.match?(/\A[a-z_]{1,64}\z/) ? error["code"] : "http_#{status}"
    message = "Hetzner Cloud #{code} (HTTP #{status})"
    # A create that timed out or failed server-side may still have bought
    # something, whatever error code came with it.
    if method == :post && (status >= 500 || status == 408)
      raise CreateOutcomeUnknown.new(message, status:, code: "outcome_unknown")
    end

    raise error_class(code, status).new(message, status:, code:, **refusal_detail(code, error))
  rescue JSON::ParserError
    if method == :post
      raise CreateOutcomeUnknown.new("Hetzner Cloud create returned an unreadable response (HTTP #{status})", status:, code: "outcome_unknown")
    end

    raise Error.new("Hetzner Cloud returned an unreadable response (HTTP #{status})", status:, code: "invalid_response")
  end

  # The status decides first: a server-side failure is never read as
  # "absent" or "refused" because of the code that came with it.
  def error_class(code, status)
    return Error unless status.between?(400, 499) && status != 408
    return NotFound if status == 404 && [ "not_found", "http_404" ].include?(code)
    return CapacityUnavailable if CAPACITY_CODES.include?(code)
    return NameTaken if code == "uniqueness_error"

    Error
  end

  # The narrow part of a refusal worth keeping: a bounded single line of
  # Hetzner's text and the validated limit names. Never the raw details. A
  # malformed limits list loses the names, not the sentence.
  def refusal_detail(code, error)
    return {} unless MESSAGE_KEPT_CODES.include?(code)

    text = error["message"].is_a?(String) ? error["message"].gsub(/[[:cntrl:]]/, " ").squish : ""
    limits = error["details"].is_a?(Hash) && error["details"]["limits"].is_a?(Array) ? error["details"]["limits"] : []
    names = limits.filter_map { |limit| limit["name"] if limit.is_a?(Hash) && limit["name"].is_a?(String) && limit["name"].match?(LIMIT_NAME) }
    { provider_message: text.presence&.truncate(PROVIDER_MESSAGE_MAX), limit_names: names.uniq.first(LIMIT_NAMES_MAX) }
  end

end
