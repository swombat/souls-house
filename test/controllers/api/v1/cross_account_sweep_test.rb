require "test_helper"
require_relative "cross_account_sweep/support"
require_relative "cross_account_sweep/inventory"
Dir[File.join(__dir__, "cross_account_sweep", "cases_*.rb")].sort.each { |file| require file }

# Every /api/v1 route, read from the router, sits in exactly one of four places:
#
#   1. swept (cross_account_sweep/cases_*.rb): another account's key gets 404
#      and writes nothing, and the key's own account reaches the action;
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

  HUMAN_ONLY_GATES = %w[require_human_actor! require_human_key].freeze
  RESIDENT_ONLY_GATES = %w[require_resident! require_resident require_agent! require_resident_action].freeze
  PROBE_DENIALS = [ 401, 403, 404 ].freeze

  test "every /api/v1 route is in exactly one place, and every place names only real routes" do
    routes = ApiV1CrossAccountSweep.router.keys
    places = {
      "swept" => CASES.keys, "SHARED" => SHARED.keys, "NOT_SWEPT" => NOT_SWEPT, "OTHER_AUTH" => OTHER_AUTH.keys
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

  test "each swept route is swept with every key kind that can reach it" do
    router = ApiV1CrossAccountSweep.router
    CASES.each_value do |c|
      target = router.fetch(c.route)
      callbacks = ApiV1CrossAccountSweep.before_callbacks(target[:controller], target[:action])
      human_only = callbacks.intersect?(HUMAN_ONLY_GATES)
      resident_only = callbacks.intersect?(RESIDENT_ONLY_GATES)

      assert_not c.keys.include?(:resident) && human_only, "#{c.route} refuses resident keys; sweep :human only"
      assert_not c.keys.include?(:human) && resident_only, "#{c.route} refuses person keys; sweep :resident only"
      assert c.keys.include?(:human) || resident_only, "#{c.route} takes a person's key: sweep :human too"
      next if c.keys.include?(:resident) || human_only

      assert c.resident_skipped.present?, "#{c.route} takes a resident key: sweep :resident too, or say why not"
    end
  end

  test "OTHER_AUTH routes refuse a request with no credential" do
    OTHER_AUTH.each do |key, mechanism|
      next if mechanism.is_a?(Hash) && mechanism[:public].present?

      verb, template = key.split(" ", 2)
      verb = verb.split("|").first.downcase
      # A glob gets "config" so the backup route parses its operation and
      # reaches authentication instead of refusing the shape first.
      path = template.gsub(/\(\/\*\w+\)/, "/config").gsub(/:\w+/, "sweep-bogus")
      send(verb, path, headers: { "Authorization" => "Bearer sweep-bogus" })
      assert_includes PROBE_DENIALS, response.status, "#{key} (#{mechanism}) answered #{response.status} to a bogus credential"
    end
  end

  CASES.each_value do |c|
    c.keys.each do |kind|
      test "#{c.route} with a #{kind} key: another account's is 404 and writes nothing; its own is #{c.own_status(kind)}" do
        home = ApiV1CrossAccountSweep.make_side("home")
        foreign = ApiV1CrossAccountSweep.make_side("foreign")

        target = c.build.call(foreign, kind)
        assert_routes_to c, target[:path]
        before = ApiV1CrossAccountSweep.fingerprint
        assert_no_enqueued_jobs do
          request_as home, kind, c, target
        end
        assert_response :not_found, "#{c.route}: #{kind} key reached another account's #{target[:path]}"
        assert_equal before, ApiV1CrossAccountSweep.fingerprint, "#{c.route}: a denied #{kind} request wrote"

        own = c.build.call(home, kind)
        request_as home, kind, c, own
        assert_response c.own_status(kind), "#{c.route}: #{kind} key did not reach its own account's #{own[:path]}"
      end
    end
  end

  private

  def request_as(side, kind, sweep_case, target)
    headers = { "Authorization" => "Bearer #{side.key(kind).raw_token}" }
    params = target.fetch(:params, {})
    send(sweep_case.verb, target[:path], params:, headers:, as: (:json unless sweep_case.verb == :get))
  end

  # The case built a path for the route it claims, not a neighbour.
  def assert_routes_to(sweep_case, path)
    expected = ApiV1CrossAccountSweep.router.fetch(sweep_case.route)
    recognized = Rails.application.routes.recognize_path(path, method: sweep_case.verb)
    assert_equal expected.values_at(:controller, :action), recognized.values_at(:controller, :action),
      "#{sweep_case.route}: built path #{path} routes elsewhere"
  end

end
