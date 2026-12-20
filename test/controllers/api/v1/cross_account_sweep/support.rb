# Shared machinery for Api::V1::CrossAccountSweepTest. Not a test file: the
# sweep test requires it, with the inventory and every cases_*.rb beside it.
module ApiV1CrossAccountSweep

  # One swept route. Every case accounts for both key kinds: each kind is
  # either swept or refused.
  #
  # keys:    kinds swept. The outsider's key of that kind gets 404 and changes
  #          no persisted state; then the target account's own key of that kind
  #          sends the identical path and params and gets `own`, exactly.
  # own:     that exact status (a symbol such as :ok, :no_content, :created;
  #          never :success), for all swept kinds or per kind.
  # refused: { kind => exact status } for kinds the route turns away. Asserted
  #          on the same target with the target account's key of that kind, so
  #          a route that lets the kind through after all fails here.
  # build:   called as build.(side, kind); creates the target in side.account
  #          and returns { path:, params:, headers:, effect: }. headers may be
  #          a lambda, called per request (a fresh Idempotency-Key each time).
  #          as: overrides the request encoding (JSON for writes by default;
  #          as: nil sends params, a file among them, as multipart).
  #          around: a lambda given the request as a callable; it must call
  #          it once (a stubbed outbound client around a proxying route).
  #          outbound: a lambda returning the calls that stubbed client has
  #          answered so far; a denied or refused request must leave it empty.
  #          A write case's effect is a lambda that is true once the owner's
  #          request has made its change.
  # outsider: the outsider's exact status, :not_found unless the route skips
  #          what another account names instead of refusing it (an empty
  #          200). The no-writes and unchanged-tables checks hold either way,
  #          and such a target names outsider_body: { field => value }, which
  #          the outsider's response must match (conversation_ids: []). A
  #          value may be a lambda given the field and the outsider's own
  #          target (built the same way), true when it is right: a list
  #          showing exactly the outsider's own fixture, by id.
  Case = Struct.new(:route, :keys, :own, :refused, :outsider, :build, keyword_init: true) do
    def verb = route.split(" ", 2).first.downcase.to_sym
    def template = route.split(" ", 2).last
    def own_status(kind) = own.is_a?(Hash) ? own.fetch(kind) : own
  end

  KINDS = %i[human resident].freeze
  CASES = {}

  # The two single-kind shapes the case files share.
  RESIDENT_ONLY = { keys: :resident, refused: { human: :forbidden } }.freeze
  HUMAN_ONLY = { keys: :human, refused: { resident: :forbidden } }.freeze

  def self.sweep(route, keys: KINDS, own: :ok, refused: {}, outsider: :not_found, &build)
    raise ArgumentError, "#{route} is swept twice" if CASES.key?(route)

    keys = Array(keys)
    # A route no key kind may use isn't swept: leave it outside CASES (Mira).
    raise ArgumentError, "#{route}: sweep at least one key kind" if keys.empty?
    unless (keys + refused.keys).sort == KINDS.sort && (keys & refused.keys).empty?
      raise ArgumentError, "#{route}: each key kind must be swept or refused, exactly once"
    end

    CASES[route] = Case.new(route:, keys:, own:, refused:, outsider:, build:)
  end

  # A route that acts on the caller itself (/api/v1/agent/..., a person's own
  # account list), not on a record an account owns, so there is no other
  # account's target to 404 on (Mira, YbkLqe). The boundary it holds is that
  # each caller reads and changes only its own. Two sides, each seeded:
  #
  # key:     the one kind the route serves; refused: { other kind => exact
  #          status }, asserted on the caller's own state with nothing written.
  # own:     the exact status of the caller's own request.
  # named:   the exact status when the same request also names the other
  #          side's account_id (own unless the route refuses a foreign one).
  #          When it is own, the request must still act on the caller only.
  # build:   build.(side) seeds side's own state and returns { path:, params:,
  #          as:, seen:, read:, state:, effect: }:
  #          seen:   for a read, the side's own value; the two sides' differ.
  #          read:   a lambda body -> the value the body shows; its presence
  #                  makes the case a read, whatever the verb.
  #          state:  for a write, a lambda -> the side's persisted value; the
  #                  other side's request must leave it as it was.
  #          effect: for a write, a lambda true once the side's own request
  #                  made its change.
  SelfCase = Struct.new(:route, :key, :own, :named, :refused, :build, keyword_init: true) do
    def verb = route.split(" ", 2).first.downcase.to_sym
  end

  SELF_CASES = {}

  def self.sweep_self(route, key:, refused:, own: :ok, named: own, &build)
    raise ArgumentError, "#{route} is swept twice" if CASES.key?(route) || SELF_CASES.key?(route) || GATE_CASES.key?(route)
    unless ([ key ] + refused.keys).sort == KINDS.sort
      raise ArgumentError, "#{route}: the other key kind must be refused"
    end

    SELF_CASES[route] = SelfCase.new(route:, key:, own:, named:, refused:, build:)
  end

  # A route that crosses accounts on purpose (the site-admin reports): there
  # is no other account's target to 404 on, so the boundary is the gate
  # itself (Mira, Reed, jXQkZJ). Three sides: a and b are ordinary accounts,
  # admin's person is a site admin. Refused with 403 and nothing of b's in
  # the body: a's person key, and admin's own resident key (so the test pins
  # the person-only check, not only is_site_admin?). Allowed: admin's person
  # key, which must see both a and b, so a report that quietly narrows to
  # the caller's account fails too.
  #
  # build:  build.(a, b) seeds the two and returns { path:, params:, seen:,
  #         read:, b_marks: }:
  #         seen:    what the admin's read must show of a and b, exactly.
  #         read:    a lambda body -> that value.
  #         b_marks: strings of b's (name, ids) no refused body may contain.
  GateCase = Struct.new(:route, :build, keyword_init: true) do
    def verb = route.split(" ", 2).first.downcase.to_sym
  end

  GATE_CASES = {}

  def self.sweep_gate(route, &build)
    raise ArgumentError, "#{route} is swept twice" if CASES.key?(route) || SELF_CASES.key?(route) || GATE_CASES.key?(route)

    GATE_CASES[route] = GateCase.new(route:, build:)
  end

  # An account with one owner and one resident, and a key of each kind.
  Side = Struct.new(:name, :account, :user, :resident, :human_key, :resident_key, keyword_init: true) do
    def key(kind) = kind == :resident ? resident_key : human_key
  end

  def self.make_side(name)
    user = User.create!(email_address: "#{name}-#{SecureRandom.hex(4)}@sweep.test", password: "sweep-password-123")
    account = Account.create!(name: "Sweep #{name}", account_type: :team)
    Membership.create!(account:, user:, role: :owner, confirmed_at: 1.day.ago)
    resident = Agent.create!(account:, name: "#{name.capitalize} Resident", system_prompt: "sweep", active: true, runtime: "external")
    Side.new(
      name:, account:, user:, resident:,
      human_key: ApiKey.generate_for(user, name: "sweep #{name}", account:),
      resident_key: ApiKey.generate_for(user, name: "sweep #{name} resident", agent: resident)
    )
  end

  # A digest of every row of every table: a denied request that inserts,
  # updates or deletes anything persisted shows up as a changed table name.
  # The one thing ignored is the acting key's own usage stamp
  # (ApiKey#touch_usage!). "No persisted state change", not "no SQL ran".
  def self.fingerprint(acting_key:)
    connection = ActiveRecord::Base.connection
    (connection.tables - %w[schema_migrations ar_internal_metadata]).sort.to_h do |table|
      row = "to_jsonb(t)"
      if table == "api_keys"
        row = "(#{row} - (CASE WHEN t.id = #{Integer(acting_key.id)} THEN ARRAY['last_used_at','last_used_ip'] ELSE ARRAY[]::text[] END))"
      end
      sql = "SELECT md5(coalesce(string_agg(j, ',' ORDER BY j), '')) FROM (SELECT #{row}::text AS j FROM #{connection.quote_table_name(table)} t) s"
      [ table, connection.select_value(sql) ]
    end
  end

  # The callbacks that actually run before an action, by name. Conditional
  # ones (if:/unless: with a method or proc) carry a trailing "?".
  def self.before_callbacks(controller_path, action)
    klass = "#{controller_path}_controller".camelize.constantize
    controller = klass.new
    controller.action_name = action
    filter = AbstractController::Callbacks::ActionFilter
    klass._process_action_callbacks.select { |cb| cb.kind == :before }.filter_map do |cb|
      ifs = cb.instance_variable_get(:@if) || []
      unlesses = cb.instance_variable_get(:@unless) || []
      next unless ifs.grep(filter).all? { |f| f.match?(controller) }
      next if unlesses.grep(filter).any? { |f| f.match?(controller) }

      conditional = (ifs + unlesses).any? { |f| !f.is_a?(filter) }
      "#{cb.filter}#{'?' if conditional}"
    end
  end

  # "VERB /api/v1/..." => { controller:, action: } for every /api/v1 route.
  def self.router
    Rails.application.routes.routes.each_with_object({}) do |route, all|
      path = route.path.spec.to_s.delete_suffix("(.:format)")
      next unless path.start_with?("/api/v1/")

      key = "#{route.verb} #{path}"
      raise "#{key} is routed twice" if all.key?(key)

      all[key] = { controller: route.defaults[:controller], action: route.defaults[:action] }
    end
  end

end
