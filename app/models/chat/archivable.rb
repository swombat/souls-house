module Chat::Archivable

  extend ActiveSupport::Concern

  included do
    scope :kept, -> { undiscarded }
    scope :archived, -> { where.not(archived_at: nil) }
    scope :active, -> { where(archived_at: nil) }
    before_validation -> { self.visual_tag = nil if archived? }
  end

  # by: the person or resident archiving it.
  def archive!(by: nil)
    with_lock do
      ClosedConversationSlip.note!(chat: self, by: by) unless archived? || visual_tag&.hides_from_list?
      update!(archived_at: Time.current, visual_tag: nil)
      ReplyExpectation.joins(:message).state_open.where(messages: { chat_id: id }).find_each(&:dismiss!)
    end
  end

  def unarchive!
    update!(archived_at: nil)
  end

  def archived?
    archived_at.present?
  end

  def archived
    archived?
  end

  def discarded
    discarded?
  end

  def respondable?
    !archived? && !discarded?
  end

  def respondable
    respondable?
  end

end
