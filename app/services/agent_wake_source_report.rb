# What woke a resident over the last seven days, for its owner's Costs tab:
# one row per kind of waker, with runs and estimated cost. Every run in the
# window lands in exactly one row, so the rows add up to the total and Unknown
# stays visible. Counts and sources only: no rooms, titles or names.
#
# wake_source_kinds alone can't say this. WakeProvenance records only human,
# peer, scheduled and unknown, and runs started outside a chat message (a
# heartbeat, memory work, Telegram) or by a house reflex leave it empty. So
# the trigger kind and the reflex keys are read first, and wake_source_kinds
# only for an ordinary conversation run.
class AgentWakeSourceReport

  WINDOW = 7.days

  # In display order.
  ROWS = %w[person resident own_schedule house visiting mixed unknown].freeze

  HOUSE_TRIGGER_KINDS = %w[orientation safeguard_reclaim_offer quiet_note].freeze

  def initialize(agent:, now: Time.current)
    @agent = agent
    @now = now
  end

  def call
    totals = ROWS.index_with { blank_row }
    interactions = agent.agent_runtime_interactions.where(started_at: (now - WINDOW)..now)
      .includes(released_pending_wake: :sources)

    interactions.find_each do |interaction|
      next if interaction.session_busy? || never_ran?(interaction)

      add(totals[source_for(interaction)], interaction)
    end

    rows = ROWS.filter_map do |key|
      values = totals[key]
      next if key == "visiting" && values[:runs].zero?

      present(values).merge(key: key)
    end

    {
      window_days: WINDOW.in_days.to_i,
      rows: rows,
      total: present(totals.values.each_with_object(blank_row) { |values, sum| merge!(sum, values) })
    }
  end

  # One row key for one run.
  def source_for(interaction)
    case interaction.trigger_kind
    when "telegram" then "person"
    when "visit" then "visiting"
    when "wake" then "own_schedule"
    when "conversation" then conversation_source(interaction)
    when *HOUSE_TRIGGER_KINDS then "house"
    when /\Amemory_/ then "house"
    else "unknown"
    end
  end

  private

  # A reservation cancelled before any runtime claimed it (resident paused,
  # claim refused, deadline passed unclaimed) never tried to wake anyone.
  def never_ran?(interaction)
    interaction.execution_state == "cancelled" && interaction.dispatch_claimed_at.nil?
  end

  attr_reader :agent, :now

  def conversation_source(interaction)
    return "house" if interaction.follow_through_of_id || interaction.stalled_thread_sweep_id || interaction.provider_retry_of_id

    sources = Array(interaction.wake_source_kinds).flat_map do |kind|
      case kind
      when "human" then "person"
      when "peer" then peer_sources(interaction)
      when "scheduled" then "own_schedule"
      else "unknown"
      end
    end.uniq

    return "unknown" if sources.empty?
    return sources.first if sources.one?

    "mixed"
  end

  # A resident knocking itself is stamped "peer" (WakeProvenance.for). Who
  # asked is kept beside it: on the run itself (requested_by_agent, for a
  # knock, ask-all or tagged post that woke it directly) and on a released
  # wake's sources (for one held behind a busy run). The resident itself is
  # its own schedule, anyone else another resident, and both make it mixed.
  # A peer run with no requester recorded (older runs) stays "resident".
  def peer_sources(interaction)
    requesters = interaction.released_pending_wake&.sources.to_a
      .select { |source| Array(source.wake_source_kinds).include?("peer") }
      .map(&:requester_agent_id)
    requesters << interaction.requested_by_agent_id if interaction.requested_by_agent_id
    return [ "resident" ] if requesters.empty?

    requesters.map { |id| id == agent.id ? "own_schedule" : "resident" }
  end

  def add(row, interaction)
    row[:runs] += 1
    amount = interaction.estimated_cost[:amount_usd]
    if amount.nil?
      row[:unpriced_runs] += 1
    elsif interaction.subscription_based?
      row[:subscription_estimate] += BigDecimal(amount)
    else
      row[:amount] += BigDecimal(amount)
    end
  end

  def blank_row
    { runs: 0, unpriced_runs: 0, amount: BigDecimal("0"), subscription_estimate: BigDecimal("0") }
  end

  def merge!(sum, values)
    values.each { |key, value| sum[key] += value }
  end

  def present(values)
    {
      runs: values[:runs],
      unpriced_runs: values[:unpriced_runs],
      amount_usd: values[:amount].to_s("F"),
      subscription_estimate_usd: values[:subscription_estimate].zero? ? nil : values[:subscription_estimate].to_s("F")
    }
  end

end
