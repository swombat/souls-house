class Admin::DeploysController < ApplicationController

  skip_before_action :set_current_account
  before_action :require_site_admin

  def index
    render inertia: "admin/deploys", props: {
      workflows: HouseDeploy.workflows,
      repo: HouseDeploy.repo,
      chaos_ref_drift: Backup::LocalAgentRuntimeImage.fallback_drift,
      # Set only on the render right after a dispatch, wherever it was pressed
      # (this page or the Site Admin menu), so the page follows the new run
      # even before GitHub lists it.
      just_requested: flash[:deploy_requested].present?,
      deploy_status: -> { HouseDeploy.status }
    }
  end

  # Polled by the page as plain JSON, so a proxy error during a Rails restart
  # is just a failed fetch rather than an Inertia error modal.
  def status
    render json: HouseDeploy.status
  end

  def create
    key = params[:workflow].to_s
    config = HouseDeploy.dispatch!(key)
    audit(:admin_deploy_dispatched, nil, workflow: key, ref: HouseDeploy::REF)
    flash[:deploy_requested] = key
    redirect_to admin_deploys_path, notice: "#{config[:name]} requested. GitHub usually shows the run within a few seconds."
  rescue HouseDeploy::Error => e
    audit(:admin_deploy_failed, nil, workflow: key, error: e.message)
    redirect_to admin_deploys_path, alert: e.message
  end

  private

  def require_site_admin
    return if Current.user&.is_site_admin?

    if request.format.json?
      head :not_found
    else
      redirect_to root_path
    end
  end

end
