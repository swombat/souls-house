require "test_helper"

class AgentWakeSourceReportTest < ActiveSupport::TestCase

  setup do
    @user = users(:user_1)
    @account = @user.personal_account
    @agent = @account.agents.create!(name: "Counted", system_prompt: "Test", runtime: "external")
    @sibling = @account.agents.create!(name: "Sibling", system_prompt: "Test", runtime: "external")
    @chat = @account.chats.new(title: "Two residents", manual_responses: true)
    @chat.agents = [ @agent, @sibling ]
    @chat.save!
  end

  test "each kind of run lands in its row" do
    expectations = {
      "person" => [ run!(trigger_kind: "telegram"), conversation!([ "human" ]) ],
      "resident" => [ conversation!([ "peer" ]) ],
      "own_schedule" => [ run!(trigger_kind: "wake"), conversation!([ "scheduled" ]) ],
      "house" => [
        run!(trigger_kind: "memory_aggregation_daily"), run!(trigger_kind: "orientation"),
        run!(trigger_kind: "safeguard_reclaim_offer")
      ],
      "visiting" => [ run!(trigger_kind: "visit") ],
      "mixed" => [ conversation!([ "peer", "human" ]), conversation!([ "scheduled", "peer" ]) ],
      "unknown" => [ conversation!([]), conversation!([ "unknown" ]), run!(trigger_kind: "something_new") ]
    }
    report = AgentWakeSourceReport.new(agent: @agent)

    expectations.each do |key, runs|
      runs.each { |run| assert_equal key, report.source_for(run), "#{run.trigger_kind} #{run.wake_source_kinds}" }
    end
  end

  test "house reflexes are read before the wake source they carry" do
    original = conversation!([ "human" ])
    follow_through = conversation!([ "human" ], follow_through_of: original)
    retry_run = conversation!([ "peer" ], provider_retry_of: original)
    report = AgentWakeSourceReport.new(agent: @agent)

    assert_equal "house", report.source_for(follow_through)
    assert_equal "house", report.source_for(retry_run)
  end

  test "a queued self-knock counts as the resident's own, a sibling's knock as another resident's, both as mixed" do
    self_run = released!(requesters: [ @agent ])
    sibling_run = released!(requesters: [ @sibling ])
    both_run = released!(requesters: [ @agent, @sibling ])
    report = AgentWakeSourceReport.new(agent: @agent)

    assert_equal "own_schedule", report.source_for(self_run)
    assert_equal "resident", report.source_for(sibling_run)
    assert_equal "mixed", report.source_for(both_run)
  end

  test "a run woken directly by a resident is the resident's own when it asked itself" do
    self_run = conversation!([ "peer" ], requested_by_agent: @agent)
    sibling_run = conversation!([ "peer" ], requested_by_agent: @sibling)
    unrecorded_run = conversation!([ "peer" ])
    held_and_direct = released!(requesters: [ @sibling ])
    held_and_direct.update!(requested_by_agent: @agent)
    report = AgentWakeSourceReport.new(agent: @agent)

    assert_equal "own_schedule", report.source_for(self_run)
    assert_equal "resident", report.source_for(sibling_run)
    assert_equal "resident", report.source_for(unrecorded_run)
    assert_equal "mixed", report.source_for(held_and_direct)
  end

  test "a queued self-knock coalesced with a person's message is mixed" do
    run = released!(requesters: [ @agent ], wake_source_kinds: [ "peer", "human" ])
    wake = run.released_pending_wake
    wake.sources.create!(kind: "message", message: @chat.messages.create!(role: "user", user: @user, content: "Hi"),
      user: @user, wake_source_kinds: [ "human" ])

    assert_equal "mixed", AgentWakeSourceReport.new(agent: @agent).source_for(run.reload)
  end

  test "rows add up to the total, counting subscription and unpriced runs" do
    run!(trigger_kind: "telegram")
    run!(trigger_kind: "telegram", provider_auth_mode: "oauth_account")
    run!(trigger_kind: "wake", model: "future-model")
    conversation!([])

    report = AgentWakeSourceReport.new(agent: @agent).call
    rows = report[:rows].index_by { |row| row[:key] }

    assert_equal 7, report[:window_days]
    assert_equal 4, report.dig(:total, :runs)
    assert_equal report.dig(:total, :runs), report[:rows].sum { |row| row[:runs] }
    assert_equal 2, rows.dig("person", :runs)
    assert_equal "0.00225", rows.dig("person", :amount_usd)
    assert_equal "0.00225", rows.dig("person", :subscription_estimate_usd)
    assert_equal 1, rows.dig("own_schedule", :unpriced_runs)
    assert_equal "0.0", rows.dig("own_schedule", :amount_usd)
    assert_equal 1, rows.dig("unknown", :runs)
  end

  test "keeps every row but Visiting another house even when empty, and leaves busy runs and old runs out" do
    run!(trigger_kind: "telegram", transport_status: 409, runtime_status: "already_running")
    run!(trigger_kind: "telegram", started_at: 8.days.ago)

    report = AgentWakeSourceReport.new(agent: @agent).call

    assert_equal %w[person resident own_schedule house mixed unknown], report[:rows].pluck(:key)
    assert_equal 0, report.dig(:total, :runs)
  end

  test "leaves out reservations cancelled before any runtime claimed them" do
    run!(trigger_kind: "telegram", execution_state: "cancelled", finished_at: 1.hour.ago)
    run!(trigger_kind: "telegram", execution_state: "cancelled", finished_at: 1.hour.ago, dispatch_claimed_at: 1.hour.ago)

    report = AgentWakeSourceReport.new(agent: @agent).call

    assert_equal 1, report.dig(:total, :runs)
  end

  test "shows Visiting another house once a visit has run" do
    run!(trigger_kind: "visit")

    assert_includes AgentWakeSourceReport.new(agent: @agent).call[:rows].pluck(:key), "visiting"
  end

  test "counts only this resident's runs" do
    run!(trigger_kind: "telegram", agent: @sibling)

    assert_equal 0, AgentWakeSourceReport.new(agent: @agent).call.dig(:total, :runs)
  end

  private

  def run!(**attributes)
    AgentRuntimeInteraction.create!(
      {
        agent: @agent,
        trigger_kind: "wake",
        started_at: 1.hour.ago,
        telemetry_schema_version: 1,
        usage_scope: "trigger",
        usage_complete: true,
        provider: "anthropic",
        model: "claude-sonnet-5",
        uncached_input_tokens: 1_000,
        cache_creation_input_tokens: 0,
        cache_read_input_tokens: 0,
        output_tokens: 25
      }.merge(attributes)
    )
  end

  def conversation!(wake_source_kinds, **attributes)
    run!(trigger_kind: "conversation", chat: @chat, wake_source_kinds: wake_source_kinds, **attributes)
  end

  # A run released from a wake that the given residents queued by knocking.
  def released!(requesters:, wake_source_kinds: [ "peer" ])
    run = conversation!(wake_source_kinds)
    wake = PendingWake.create!(chat: @chat, agent: @agent, requested_by: "a knock", first_requested_at: 2.hours.ago,
      last_requested_at: 2.hours.ago, released_at: 1.hour.ago, released_interaction: run)
    requesters.each do |requester|
      wake.sources.create!(kind: "trigger", requester_agent: requester, wake_source_kinds: [ "peer" ])
    end
    run.reload
  end

end
