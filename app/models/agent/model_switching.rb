# Which models a resident may run on in a single conversation, chosen by the
# account. The resident's `model_id` stays its default; a conversation seat
# (ChatAgent#model_id) may select one of these instead. Selection never fires
# the account-wide model-change notice or an orientation wake: those stay keyed
# to `model_id`.
#
# A switchable model must be a catalogue model with a provider route and the
# same provider family as the default, so the auth mode, clamp setting and
# subscription stay the same across a switch, and the runtime keeps the same
# Chaos session. House offerings are excluded.
#
# `reasoning_effort` is the default model's effort. `model_efforts` holds one
# for each alternative model the owner has given one (JOonaJ); the others run
# at their profile default. A conversation may choose its own on top
# (ChatAgent#reasoning_effort).
module Agent::ModelSwitching

  extend ActiveSupport::Concern

  MAX_SWITCHABLE_MODELS = 8

  included do
    before_validation :normalize_switchable_model_ids
    before_validation :normalize_paid_model_ids
    before_validation :normalize_model_efforts
    validate :switchable_model_ids_are_valid
    validate :paid_model_ids_are_valid
    validate :model_efforts_are_supported
  end

  # The default first, then the allowlist, as [{ model_id:, label: }]. With
  # paid: true, a conversation seat's own list: the paid models the owner
  # has opted into follow (jNyPne), marked paid with their rates. Nothing
  # else offers them: not rooms, rhythms or the default model.
  def model_choices(paid: false)
    choices = ([ model_id ] + valid_switchable_model_ids).uniq.map do |id|
      { model_id: id, label: self.class.label_for_model(id) }
    end
    choices + (paid ? paid_model_choices : [])
  end

  def paid_model_choices
    return [] unless ResidentFallback::Selection.available?(self)

    paid_model_ids.filter_map do |id|
      next unless ResidentFallback::Models.find(id)

      { model_id: ResidentFallback::Selection.model_id_for(id), label: ResidentFallback::Selection.label(id),
        paid: true, rate: ResidentFallback::Models.rate_label(id) }
    end
  end

  def model_switching_available?(paid: false)
    model_choices(paid: paid).size > 1
  end

  # Why `candidate` cannot be selected in a conversation now, or nil. A paid
  # model is only ever a person's choice for one seat (paid: true).
  def model_selection_problem(candidate, paid: false)
    candidate = candidate.to_s
    return if candidate == model_id
    if ResidentFallback::Selection.paid_model?(candidate)
      return "is a paid model and can only be chosen by a person for one conversation" unless paid

      return ResidentFallback::Selection.problem(self, candidate)
    end
    return "is not on #{name}'s list of models for conversations" unless switchable_model_ids.include?(candidate)

    self.class.switchable_model_problem(candidate, default_model_id: model_id)
  end

  # The effort this resident uses on a model when a conversation has not
  # chosen one: a value from the model's profile, or "default" when the
  # provider decides (or the model has no such setting).
  def usual_effort_for(id)
    id = id.to_s
    return reasoning_effort if id == model_id

    base = ResidentFallback::Selection.base_id(id)
    own = model_efforts[id]
    return own if own && Chat.reasoning_effort_values(base).include?(own)

    Chat.reasoning_effort_config(base)&.fetch(:default)&.to_s || "default"
  end

  def valid_switchable_model_ids
    switchable_model_ids.select { |id| self.class.switchable_model_problem(id, default_model_id: model_id).nil? }
  end

  class_methods do
    def label_for_model(id)
      return ResidentFallback::Selection.label(id) if ResidentFallback::Selection.paid_model?(id)

      Chat.model_config(id.to_s)&.dig(:label) || id.to_s
    end

    # A model or effort as people and residents send it: nil when it is blank
    # or "default", which both leave the choice to the resident.
    def stated_choice(value)
      value = value.to_s.strip
      value unless value.empty? || value == "default"
    end

    # Why a model cannot run at an effort, or nil.
    def effort_problem(id, effort)
      values = Chat.reasoning_effort_values(ResidentFallback::Selection.base_id(id))
      return if values.include?(effort)
      return "has no effort setting" if values.empty?

      "does not offer \"#{effort}\" effort; choose #{values.to_sentence(last_word_connector: ' or ', two_words_connector: ' or ')}"
    end

    def model_family(id)
      id.to_s[%r{\A([^/]+)/}, 1]
    end

    def switchable_model_problem(candidate, default_model_id:)
      return "is a house model and cannot be selected per conversation" if HouseInference::Offering.find(candidate)
      return "is not in the model catalogue" unless Chat.model_config(candidate)&.dig(:provider_model_id)
      if HouseInference::Offering.find(default_model_id)
        return "cannot be used while the default model is a house model"
      end
      unless model_family(candidate) == model_family(default_model_id)
        return "is from a different provider than the default model"
      end

      nil
    end
  end

  private

  def normalize_switchable_model_ids
    self.switchable_model_ids = Array(switchable_model_ids).map { |id| id.to_s.strip }.compact_blank.uniq - [ model_id ]
  end

  def switchable_model_ids_are_valid
    if switchable_model_ids.size > MAX_SWITCHABLE_MODELS
      errors.add(:switchable_model_ids, "can list at most #{MAX_SWITCHABLE_MODELS} models")
    end
    # Only newly listed entries are refused: a later change of default model
    # must not make an unrelated save fail. Stale entries are reported when a
    # conversation tries to use them.
    added = switchable_model_ids - Array(switchable_model_ids_was)
    added.each do |id|
      problem = self.class.switchable_model_problem(id, default_model_id: model_id)
      errors.add(:switchable_model_ids, "#{self.class.label_for_model(id)} #{problem}") if problem
    end
  end

  # Only the listed alternatives keep an effort: the default model's is
  # `reasoning_effort`, and a model taken off the list drops its own.
  def normalize_model_efforts
    given = model_efforts.is_a?(Hash) ? model_efforts : {}
    self.model_efforts = given.to_h { |id, effort| [ id.to_s.strip, effort.to_s.strip ] }
      .slice(*switchable_model_ids).reject { |_, effort| effort.blank? || effort == "default" }
  end

  # Like the lists, only a new or changed entry is refused.
  def model_efforts_are_supported
    (model_efforts.to_a - (model_efforts_was || {}).to_a).each do |id, effort|
      next if Chat.reasoning_effort_values(id).include?(effort)

      errors.add(:model_efforts, "#{self.class.label_for_model(id)} #{self.class.effort_problem(id, effort)}")
    end
  end

  def normalize_paid_model_ids
    self.paid_model_ids = Array(paid_model_ids).map { |id| ResidentFallback::Selection.base_id(id.to_s.strip) }.compact_blank.uniq
  end

  # Like the switchable list, only newly listed entries are refused.
  def paid_model_ids_are_valid
    if paid_model_ids.size > ResidentFallback::Selection::MAX_MODELS
      errors.add(:paid_model_ids, "can list at most #{ResidentFallback::Selection::MAX_MODELS} models")
    end
    (paid_model_ids - Array(paid_model_ids_was)).each do |id|
      errors.add(:paid_model_ids, "#{self.class.label_for_model(id)} is not a paid model the house offers") unless ResidentFallback::Models.find(id)
    end
  end

end
