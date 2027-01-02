class DecisionsController < ApplicationController

  include CompressedWhenPublic

  allow_unauthenticated_access

  def index
    @link_preview = LinkPreview.for(:decisions)
    decisions = Decision.all.map { |decision| decision.except(:body_html) }
    plain_page :decisions, decisions: decisions
    render inertia: "decisions/index", props: { decisions: }
  end

  def show
    decision = Decision.find(params[:slug])
    @link_preview = LinkPreview.for_decision(decision)
    plain_page :decision, decision: decision
    render inertia: "decisions/show", props: { decision:, description: @link_preview.description }
  end

end
