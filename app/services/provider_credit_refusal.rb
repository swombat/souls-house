# Whether a failed BYO API-key run carries evidence that the provider refused
# the request because the account's API key is out of credit (#736).
#
# Checked against the runtime's own redacted runtime_failure (from Chaos's
# error event or stderr), never stdout, so quoted conversation text can never
# spoof it. Does not require error_kind == KIND so existing containers and VM
# residents classify immediately on Rails deploy before any image roll, and so
# older shims that filed OpenAI's 429 insufficient_quota under
# subscription_limit are reclassified cleanly on BYO API-key runs.
#
# BILLING is kept in step with _PROVIDER_CREDIT_EXHAUSTED in
# agent-runtime/trigger_shim.py (classify_provider_credit).
module ProviderCreditRefusal

  KIND = "provider_credit_exhausted".freeze
  BILLING = /
    credit\ balance\ is\ too\ low |
    \binsufficient_quota\b |
    exceeded\ your\ current\ quota[^\n.]{0,120}?check\ your\ plan\ and\ billing |
    \binsufficient\ credits\b |
    \bAPI\ Error:?\s*402\b |
    \bHTTP\s+402\b |
    \b402\s+Payment\ Required\b
  /ix

  module_function

  def evidenced?(body)
    return false unless body.is_a?(Hash)

    failure = body["runtime_failure"]
    return false unless failure.is_a?(Hash)

    text = [ failure["code"].presence, failure["message"].presence ].compact.join(": ")
    text.present? && BILLING.match?(text)
  end

end
