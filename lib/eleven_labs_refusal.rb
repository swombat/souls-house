# What ElevenLabs said when it refused a request, read from its error body
# ({"detail": {"status": "payment_issue", "message": "..."}}). ElevenLabs
# answers a billing problem with the same 401 it uses for a bad key, so the
# status code alone tells the wrong person the wrong thing: on 10 Dec a
# failed invoice read as "Invalid ElevenLabs API key" (eqZLRj).
module ElevenLabsRefusal

  Reason = Struct.new(:status, :message, keyword_init: true)

  BILLING = %w[payment_issue quota_exceeded].freeze
  STATUS_SHAPE = /\A[a-z][a-z0-9_]{0,63}\z/
  MESSAGE_LIMIT = 300

  # The refusal's status and message, or nil when the body carries neither.
  # A status that isn't code-shaped is dropped, so it is safe to show.
  def self.parse(body)
    detail = JSON.parse(body.to_s)
    detail = detail["detail"] if detail.is_a?(Hash)
    return nil unless detail.is_a?(Hash)

    status = detail["status"].to_s
    status = nil unless status.match?(STATUS_SHAPE)
    message = detail["message"].is_a?(String) ? detail["message"].squish.truncate(MESSAGE_LIMIT).presence : nil
    return nil unless status || message

    Reason.new(status:, message:)
  rescue JSON::ParserError
    nil
  end

  # Only the status, for callers that keep vendor wording out of what they
  # store (ElevenLabsScribe).
  def self.status(body) = parse(body)&.status

  def self.billing?(body) = BILLING.include?(status(body))

  # Our sentence for a refused request (401, 402, 403, or a 429 that is
  # really a quota), with ElevenLabs's own message where it gave one. Only a
  # 401 with nothing readable is called a bad key; any other unclassified
  # refusal says its HTTP status and diagnoses nothing.
  def self.describe(body, code:)
    reason = parse(body)
    said = ->(text) { reason&.message ? "#{text} ElevenLabs says: #{reason.message}" : text }

    case reason&.status
    when *BILLING
      said.("The ElevenLabs account has a billing or quota problem (#{reason.status}), not a bad key.")
    when "missing_permissions"
      said.("The ElevenLabs API key lacks a permission this needs.")
    when "invalid_api_key"
      "Invalid ElevenLabs API key"
    when nil
      code.to_i == 401 ? "Invalid ElevenLabs API key" : said.("ElevenLabs refused the request (HTTP #{code}).")
    else
      reason.message ? "ElevenLabs refused the request (#{reason.status}): #{reason.message}" :
        "ElevenLabs refused the request (#{reason.status})"
    end
  end

end
