# Shared machinery for Api::V1::CrossAccountSweepTest. Not a test file: the
# sweep test requires it, with the inventory and every cases_*.rb beside it.
module ApiV1CrossAccountSweep

  # One swept route: requested with another account's key it answers 404 and
  # writes nothing; requested with the key's own account it reaches the action.
  #
  # keys:  which key kinds to sweep. Both, unless the route refuses one; the
  #        test checks that against require_human_actor! in the callback chain.
  # own:   the status the own-account control must get, per kind or for all.
  #        Never "not 404": a 403 or 422 would prove nothing was reached.
  # build: called as build.(side, kind), where side is the account the target
  #        lives in. Creates the target there and returns { path:, params: }.
  Case = Struct.new(:route, :keys, :own, :resident_skipped, :build, keyword_init: true) do
    def verb = route.split(" ", 2).first.downcase.to_sym
    def template = route.split(" ", 2).last
    def own_status(kind) = own.is_a?(Hash) ? own.fetch(kind) : own
  end

  CASES = {}

  # resident_skipped: why a route reachable by both kinds is swept for a
  # person's key only. Required whenever keys omits :resident on a route that
  # does not refuse residents.
  def self.sweep(route, keys: %i[human resident], own: :success, resident_skipped: nil, &build)
    raise ArgumentError, "#{route} is swept twice" if CASES.key?(route)

    CASES[route] = Case.new(route:, keys: Array(keys), own:, resident_skipped:, build:)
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

  # Tables whose rows a denied request may legitimately touch: the acting
  # key's own usage stamp.
  UNWATCHED_TABLES = %w[schema_migrations ar_internal_metadata api_keys].freeze

  # Row count and newest updated_at for every table: a denied request that
  # inserts, deletes or updates a timestamped row anywhere shows up here.
  def self.fingerprint
    connection = ActiveRecord::Base.connection
    (connection.tables - UNWATCHED_TABLES).sort.to_h do |table|
      quoted = connection.quote_table_name(table)
      newest = connection.column_exists?(table, :updated_at) ? ", max(updated_at)" : ""
      [ table, connection.select_rows("SELECT count(*)#{newest} FROM #{quoted}").first ]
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
