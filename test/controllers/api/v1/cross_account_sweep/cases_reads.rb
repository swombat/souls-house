# Reading X through the house: resident keys only, and nothing names a
# record, so it is swept as a self-case. Each read is metered against the
# caller's own resident (a MeteredActionEvent), and that event is what must
# land on the caller and nowhere else. The reader is stubbed; each request's
# fake answer carries a provider id made from its own query, so the event the
# effect finds is this request's, not an earlier one's. A refused request
# must not reach the reader (outbound).
module ApiV1CrossAccountSweep

  def self.sweep_x_reader(calls)
    Object.new.tap do |reader|
      reader.define_singleton_method(:prepare) { |**attributes| attributes }
      reader.define_singleton_method(:call) do |prepared|
        calls << prepared
        { operation: "search", model: "sweep", content: "Sweep answer.", citations: [], usage: {},
          provider_request_id: "sweep-#{prepared[:query]}" }
      end
    end
  end

  sweep_self "POST /api/v1/x_reads", key: :resident, refused: { human: :forbidden } do |side|
    query = "Sweep read #{side.name} #{SecureRandom.hex(3)}"
    events = MeteredActionEvent.where(agent: side.resident, action: Api::V1::XReadsController::ACTION)
    calls = []
    { path: "/api/v1/x_reads", params: { operation: "search", query: },
      around: ->(request) { XReader.stub(:new, -> { sweep_x_reader(calls) }) { request.call } }, outbound: -> { calls },
      state: -> { events.reload.pluck(:id) },
      effect: -> {
        calls.map { |c| c[:query] } == [ query ] &&
          events.where(account: side.account, outcome: "completed", provider_request_id: "sweep-#{query}").count == 1
      } }
  end

end
