# The signed-in page inside the mobile app opens a phone's enrolment
# (PhoneEnrollment.open!). It is given the installation secret's digest by
# the app's native code and hands the grant straight back to it; native code
# redeems it at /api/v1/companion/phone/enroll with the secret.
class Accounts::PhoneEnrollmentsController < ApplicationController

  before_action :set_account

  rate_limit to: 20, within: 10.minutes, only: :create, store: RateLimitStore,
    scope: "phone-enrollment", by: -> { "user:#{Current.user.id}" },
    with: -> { render json: { error: "too_many_tries" }, status: :too_many_requests }

  def create
    response.headers["Cache-Control"] = "no-store"
    caps = params[:capabilities].is_a?(Array) ? params[:capabilities] : nil
    grant, token = PhoneEnrollment.open!(account: @account, user: Current.user,
      installation_digest: params[:installation_digest], name: params[:name],
      request_id: params[:device_request_id], readd: params[:readd] == true || params[:readd] == "true",
      capabilities: caps)
    render json: { enrollment_token: token, device_request_id: grant.device_request_id,
      expires_at: grant.expires_at.iso8601(3), account_id: @account.to_param }, status: :created
  rescue PhoneEnrollment::Refused => error
    status = { "removed" => :conflict, "not_member" => :forbidden, "disabled" => :forbidden }.fetch(error.code, :unprocessable_entity)
    render json: { error: error.code }, status: status
  end

  private

  def set_account
    @account = find_current_user_account!(params[:account_id])
    Current.account = @account
  end

  def current_account
    @account || super
  end

end
