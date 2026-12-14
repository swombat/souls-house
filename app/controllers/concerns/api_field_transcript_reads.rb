# Opt in by action. Never change current_api_account: audio, corrections
# and all other actions still go through the ordinary home-only guard.
module ApiFieldTranscriptReads

  extend ActiveSupport::Concern
  include ApiHomeAccountOnly

  class_methods do
    def allow_guest_transcripts(*actions)
      resident_read = -> { current_api_agent && actions.include?(action_name.to_sym) }
      skip_before_action :refuse_foreign_account_id!, if: resident_read
      before_action :resolve_transcript_account!, if: resident_read
    end
  end

  private

  def resolve_transcript_account!
    return unless params.key?(:account_id)
    raise ActiveRecord::RecordNotFound unless params[:account_id].is_a?(String) && params[:account_id].present?

    account = requested_account
    return if account == current_api_account
    raise ActiveRecord::RecordNotFound unless account.guest_field_transcripts_enabled?

    response.headers["Cache-Control"] = "no-store"
    @guest_field_account = account
  rescue Hashids::InputError
    raise ActiveRecord::RecordNotFound
  end

end
