# Inside the Souls House phone app (mobile/) the house sells nothing. App
# Store guideline 3.1.3(f) and Google Play's payments policy accept a free
# companion app to a paid web service only when the app has no purchasing and
# no call to action to buy. The shell says it is the app by ending its user
# agent with "SoulsHouseApp/<platform>" (mobile/capacitor.config.ts). The
# house reads that here, once, as native_app?, and shares it with every page
# as native_app: pages hide pricing and payment when it is set, and the
# actions that take money refuse it (refuse_in_native_app), so a hidden
# button is never the only guard. Accounts and what they already pay for are
# untouched; plans are bought and changed on the web.
module NativeApp

  extend ActiveSupport::Concern

  USER_AGENT = %r{\bSoulsHouseApp/(?:ios|android)\b}i
  def self.user_agent?(user_agent) = USER_AGENT.match?(user_agent.to_s)

  # The one neutral line, naming this house (Setting#site_name), never a link.
  def self.plans_on_web = "Plans are managed on the web at #{Setting.instance.site_name}."

  included do
    helper_method :native_app?
    inertia_share native_app: -> { native_app? }
  end

  class_methods do
    # Refuses the given actions inside the app, before anything else runs.
    def refuse_in_native_app(**options)
      prepend_before_action(options) { refuse_native_app_purchase if native_app? }
    end
  end

  private

  def native_app? = NativeApp.user_agent?(request.user_agent)

  # JSON callers (the wizard's Stripe steps) get the neutral line as an
  # error; pages go home, where nothing is for sale either.
  def refuse_native_app_purchase
    if request.format.json?
      render json: { error: NativeApp.plans_on_web }, status: :forbidden
    else
      redirect_to root_path, alert: NativeApp.plans_on_web
    end
  end

end
