class CompanionOperation < ApplicationRecord

  include ObfuscatesId

  class Refused < StandardError; end

  READ_KINDS = %w[drives list stat search read].freeze
  WRITE_KINDS = %w[mkdir write copy move rename trash].freeze
  ARGUMENT_KEYS = {
    "mkdir" => %w[volume path],
    "write" => %w[volume path mode input_size],
    "copy" => %w[source_volume source_path volume path],
    "move" => %w[source_volume source_path volume path],
    "rename" => %w[volume path destination],
    "trash" => %w[volume path quarantine],
    "execute" => %w[input_size timeout_seconds]
  }.freeze
  # Desktop arguments are validated in full by the companion's allowlisted
  # grammar; the house checks the outer shape and the grant.
  DESKTOP_KEYS = %w[command app steps timeout_seconds interactive compact skeleton max_depth surface root
    window_id wait_for wait_timeout_ms role name value text description native_id exact first last count nth
    limit ref property combo direction amount url].freeze
  DESKTOP_MAX_ARGUMENTS = 24.kilobytes
  DESKTOP_VERBS = %w[snapshot find get is click type press scroll open].freeze
  DESKTOP_APP = /\A[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}\z/
  # Chrome, through the companion's extension: each verb's arguments, required
  # ones first. The house refuses unknown verbs and names; the companion and
  # the extension check types and ranges.
  BROWSER_VERBS = {
    "tabs" => [ [], [] ],
    "open" => [ %w[url], [] ],
    "navigate" => [ %w[tab_id], %w[url action] ],
    "close" => [ %w[tab_id], [] ],
    "read_page" => [ %w[tab_id], %w[mode max_depth root_ref] ],
    "find" => [ %w[tab_id query], %w[limit] ],
    "click" => [ %w[tab_id], %w[ref x y button count] ],
    "type" => [ %w[tab_id text], %w[ref clear] ],
    "press" => [ %w[tab_id key], [] ],
    "scroll" => [ %w[tab_id], %w[ref x y delta_x delta_y] ],
    "screenshot" => [ %w[tab_id], %w[format full_page] ],
    "dialog" => [ %w[tab_id action], %w[prompt_text] ],
    "eval" => [ %w[tab_id expression], %w[await_promise] ],
    "console" => [ %w[tab_id], %w[limit clear] ],
    "network" => [ %w[tab_id], %w[limit clear] ]
  }.freeze
  # Chrome takes at most 1 MB per native message.
  BROWSER_MAX_ARGUMENTS = 256.kilobytes
  # Their arguments can be private, so they wait in the expiring input row and
  # the durable row keeps a receipt.
  RECEIPT_KINDS = %w[desktop browser].freeze
  ACTIVE_STATES = %w[pending dispatched].freeze
  MAX_BODY = 8.megabytes
  MAX_INLINE = 64.kilobytes
  # Fixed refusal classes a companion may report. Anything else (raw errors,
  # paths, OS messages, unknown words) is stored as the generic "failed".
  # The companion reports "protected" ahead of any other class for a path in
  # a protected subtree, so these codes never reveal what lies inside one.
  # "clock" means the companion refused the operation because its deadline was
  # out of range by the device's own clock: usually the computer's time is
  # wrong (one was nine hours off), occasionally a very late delivery.
  SAFE_ERRORS = %w[denied cancelled deadline invalid unsupported unavailable changed failed
    protected symlink not_found clock].freeze

  belongs_to :companion_device
  belongs_to :agent
  has_one :body, class_name: "CompanionOperationBody", dependent: :destroy
  has_one :input, class_name: "CompanionOperationInput", dependent: :destroy

  def self.start!(device:, agent:, kind:, arguments:)
    raise Refused, "That device runs no operations" unless device.computer?
    raise Refused, "Unsupported operation" unless READ_KINDS.include?(kind) || ARGUMENT_KEYS.key?(kind) || RECEIPT_KINDS.include?(kind)
    limit = { "desktop" => DESKTOP_MAX_ARGUMENTS, "browser" => BROWSER_MAX_ARGUMENTS }.fetch(kind, 8.kilobytes)
    raise Refused, "Invalid arguments" unless arguments.is_a?(Hash) && arguments.to_json.bytesize <= limit
    if kind == "browser"
      check_browser_arguments!(arguments)
    else
      keys = kind == "desktop" ? DESKTOP_KEYS : ARGUMENT_KEYS.fetch(kind, %w[volume path offset limit pattern cursor])
      raise Refused, "Unexpected arguments" unless (arguments.keys - keys).empty?
    end
    if %w[write execute].include?(kind)
      size = arguments["input_size"]
      raise Refused, "Invalid input size" unless size.is_a?(Integer) && size.between?(0, MAX_BODY)
    end
    if kind == "write"
      raise Refused, "Invalid write mode" unless %w[create overwrite append].include?(arguments.fetch("mode", "create"))
    end
    if kind == "desktop"
      raise Refused, "Invalid desktop arguments" if arguments.key?("input_size")
      valid_step = ->(step) do
        step.is_a?(Hash) && DESKTOP_VERBS.include?(step["command"]) && step["app"].is_a?(String) &&
          DESKTOP_APP.match?(step["app"]) && (step.keys - DESKTOP_KEYS).empty? &&
          step.keys.exclude?("steps") && step.keys.exclude?("timeout_seconds")
      end
      if arguments["command"] == "batch"
        steps = arguments["steps"]
        raise Refused, "Invalid batch" unless (arguments.keys - %w[command steps timeout_seconds]).empty? &&
          steps.is_a?(Array) && steps.size.between?(1, 16) && steps.all?(&valid_step)
      else
        raise Refused, "Invalid desktop command" unless valid_step.call(arguments.except("timeout_seconds"))
      end
    end
    timeout = %w[execute desktop browser].include?(kind) ? arguments.fetch("timeout_seconds", 30) : 30
    maximum = RECEIPT_KINDS.include?(kind) ? 120 : 300
    raise Refused, "Invalid timeout" unless timeout.is_a?(Integer) && timeout.between?(1, maximum)

    device.with_lock do
      where(companion_device: device, state: ACTIVE_STATES).where(deadline: ..Time.current).update_all(state: "timed_out", outcome: "deadline")
      raise Refused, "Device unavailable" unless device.revoked_at.nil? && !device.paused? && device.connection_epoch.present?
      raise Refused, "Grant denied" unless permitted?(device, agent, kind, arguments)
      raise Refused, "Device busy" if where(companion_device: device, state: ACTIVE_STATES).count >= 4

      deadline = timeout.seconds.from_now
      if RECEIPT_KINDS.include?(kind)
        # The durable row and the Cable envelope carry a receipt only (verbs,
        # apps, input size). Typed text, URLs, refs and the rest wait in the expiring
        # input row, which the device fetches once over HTTP.
        payload = JSON.generate(arguments).b
        operation = create!(companion_device: device, agent: agent, kind: kind,
          arguments: receipt(arguments).merge("input_size" => payload.bytesize),
          connection_epoch: device.connection_epoch, grant_revision: device.grant_revision, deadline: deadline)
        operation.create_input!(data: payload, expires_at: [ deadline, 10.minutes.from_now ].min)
        operation
      else
        create!(companion_device: device, agent: agent, kind: kind, arguments: arguments,
          connection_epoch: device.connection_epoch, grant_revision: device.grant_revision, deadline: deadline)
      end
    end
  end

  # One verb, or a batch of 1 to 16. A batch step may leave out tab_id: it
  # then means the tab the step before it used, so "open" and "read_page" can
  # travel together.
  def self.check_browser_arguments!(arguments)
    return check_browser_step!(arguments.except("timeout_seconds")) unless arguments["command"] == "batch"

    steps = arguments["steps"]
    raise Refused, "Unexpected arguments" unless (arguments.keys - %w[command steps timeout_seconds]).empty?
    raise Refused, "A batch takes 1 to 16 steps" unless steps.is_a?(Array) && steps.size.between?(1, 16)

    steps.each_with_index { |step, index| check_browser_step!(step, batch: true, first: index.zero?) }
  end

  def self.check_browser_step!(step, batch: false, first: false)
    command = step["command"] if step.is_a?(Hash)
    raise Refused, "Unknown browser command" unless BROWSER_VERBS.key?(command)

    required, optional = BROWSER_VERBS[command]
    allowed = required + optional + %w[command profile_id]
    required -= %w[tab_id] if batch && !first
    missing = required.reject { |key| step.key?(key) }
    raise Refused, "#{command} needs #{missing.to_sentence}" if missing.any?

    unexpected = step.keys - allowed
    raise Refused, "#{command} doesn't take #{unexpected.first.to_s.truncate(40)}" if unexpected.any?
  end
  private_class_method :check_browser_arguments!, :check_browser_step!

  def self.receipt(arguments)
    receipt = arguments.slice("command", "app", "timeout_seconds")
    if arguments["command"] == "batch"
      receipt["steps"] = arguments["steps"].map { |step| step.slice("command", "app") }
    end
    receipt
  end

  def self.permitted?(device, agent, kind, arguments)
    return false if device.account.reload.disabled? || agent.account_id != device.account_id || !agent.reload.active?

    resident = device.policy.fetch("residents", []).find { |r| r["id"] == agent.obfuscated_id }
    return false unless resident
    return true if kind == "drives"
    return resident["execute"] == true if kind == "execute"
    return resident[kind] == true if RECEIPT_KINDS.include?(kind)

    grants = resident.fetch("volumes", [])
    allowed = ->(volume, write) do
      grants.any? { |g| g["volume"] == volume && (write ? g["access"] == "write" : %w[read write].include?(g["access"])) }
    end
    return false unless allowed.call(arguments["volume"], WRITE_KINDS.include?(kind))
    return allowed.call(arguments["source_volume"], kind == "move") if %w[copy move].include?(kind)

    true
  end

  def input_required?
    kind.in?(%w[write execute] + RECEIPT_KINDS)
  end

  # The upload is actor/device/operation-bound; never place file bytes, argv or
  # stdin in the long-lived arguments/audit row or on the Cable envelope.
  def attach_input!(data)
    companion_device.with_lock do
      with_lock do
        raise Refused, "Input unavailable" unless state == "pending" && input_required? && deliverable?
        raise Refused, "Input already supplied" if input
        raise Refused, "Invalid input size" unless data.is_a?(String) && data.bytesize == arguments["input_size"] && data.bytesize <= MAX_BODY

        create_input!(data: data.b, expires_at: [ deadline, 10.minutes.from_now ].min)
      end
    end
  end

  def take_input!(epoch:, revision:)
    companion_device.with_lock do
      with_lock do
        return unless state == "dispatched" && epoch == connection_epoch && revision == grant_revision && deliverable?

        saved = input
        return unless saved
        data = saved.expires_at.future? ? saved.data : nil
        saved.destroy!
        data
      end
    end
  end

  # A screenshot, like a file read, comes back as raw bytes.
  def binary_result_allowed?
    kind.in?(%w[read browser])
  end

  # A command's output or a page's text can be larger than a listing.
  def json_result_limit
    kind.in?(%w[execute browser]) ? MAX_BODY : MAX_INLINE
  end

  # The row exists before any broadcast. Reconnect never replays it.
  def dispatch!
    companion_device.with_lock do
      with_lock do
        return false unless state == "pending" && deliverable?
        return false if input_required? && (!input || input.expires_at <= Time.current)

        update!(state: "dispatched")
        CompanionChannel.broadcast_to(companion_device, envelope)
        true
      end
    end
  end

  def envelope
    { type: "request", request_id: obfuscated_id, device_id: companion_device.obfuscated_id,
      resident_id: agent.obfuscated_id, resident_name: agent.name,
      grant_revision: grant_revision, connection_epoch: connection_epoch,
      deadline: deadline.iso8601(6), operation: kind, arguments: arguments, input_required: input_required?,
      policy: companion_device.policy }
  end

  def deliverable?
    device = companion_device
    device.revoked_at.nil? && !device.paused? && device.connection_epoch == connection_epoch &&
      device.grant_revision == grant_revision && deadline.future? &&
      self.class.permitted?(device, agent, kind, arguments)
  end

  # Both dispatch and delivery hold the device lock before the operation lock.
  # Contents live separately and expire, while the safe operation audit remains.
  def complete!(epoch:, revision:, data: nil, content_type: "application/json", error: nil)
    companion_device.with_lock do
      with_lock do
        return false unless state == "dispatched"
        unless epoch == connection_epoch && revision == grant_revision && deliverable?
          update!(state: "cancelled", outcome: "changed")
          return false
        end
        if error
          update!(state: "failed", outcome: SAFE_ERRORS.include?(error) ? error : "failed")
        else
          raise Refused, "Result too large" unless data.is_a?(String) && data.bytesize <= MAX_BODY
          raise Refused, "Invalid content type" unless %w[application/json application/octet-stream].include?(content_type)
          create_body!(data: data.b, content_type: content_type, expires_at: 10.minutes.from_now)
          update!(state: "completed", outcome: "ok")
          CompanionBodyExpiryJob.set(wait: 10.minutes).perform_later(body.id)
        end
        true
      end
    end
  end

  def take_body!
    companion_device.with_lock do
      with_lock do
        unless state == "completed" && deliverable?
          body&.destroy!
          return
        end
        saved = body
        return unless saved
        data = saved.expires_at.future? ? [ saved.data, saved.content_type ] : nil
        saved.destroy!
        data
      end
    end
  end

end
