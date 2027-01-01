require "test_helper"

class ClassifyReplyExpectationsJobTest < ActiveJob::TestCase

  setup do
    @user = users(:user_1)
    @chat = accounts(:personal_account).chats.create!(title: "Attention")
    @ask = @chat.messages.create!(role: "assistant", content: "Test User, please choose")
  end

  test "bursts share one call and duplicate jobs do no work" do
    second = @chat.messages.create!(role: "assistant", content: "Also Test User, which date?")
    calls = 0
    UtilityInference.stub :decide, ->(state:, questions:) {
      calls += 1
      assert_equal [ @ask.id, second.id ], state[:messages].pluck(:id)
      questions.transform_values { 0.95 }
    } do
      2.times { perform_job }
    end
    assert_equal 1, calls
    assert_equal [ 0.95, 0.95 ], ReplyExpectation.state_open.pluck(:score).map(&:to_f)
  end

  test "a long backlog is read eight at a time, oldest first, until it is done" do
    asks = [ @ask ] + Array.new(8) { |n| @chat.messages.create!(role: "assistant", content: "Test User, question #{n}?") }
    batches = []
    UtilityInference.stub :decide, ->(state:, questions:) {
      batches << state[:messages].pluck(:id)
      questions.transform_values { 0.1 }
    } do
      clear_enqueued_jobs
      assert_enqueued_with(job: ClassifyReplyExpectationsJob, args: [ @chat.id ]) { perform_job }
      clear_enqueued_jobs
      assert_no_enqueued_jobs(only: ClassifyReplyExpectationsJob) { perform_job }
    end
    assert_equal [ asks.first(8).map(&:id), [ asks.last.id ] ], batches
  end

  test "a deleted message, a deleted conversation or a disabled account is not read" do
    UtilityInference.stub :decide, ->(**) { flunk "must not be sent to a provider" } do
      @ask.update_column(:discarded_at, Time.current)
      perform_job
      @ask.update_column(:discarded_at, nil)
      @chat.update_column(:discarded_at, Time.current)
      perform_job
      @chat.update_column(:discarded_at, nil)
      @chat.account.update_column(:disabled_at, Time.current)
      perform_job
    end
    assert @ask.reload.reply_attention_pending?
  end

  test "a conversation deleted or an account disabled during inference gets no row" do
    [ @chat, @chat.account ].zip(%i[discarded_at disabled_at]).each do |record, column|
      UtilityInference.stub :decide, ->(state:, questions:) {
        record.class.where(id: record.id).update_all(column => Time.current)
        questions.transform_values { 0.95 }
      } do
        perform_job
      end
      record.class.where(id: record.id).update_all(column => nil)
      assert_empty ReplyExpectation.where(message: @ask), record.class.name
    end
  end

  test "a reply or dismissal arriving during inference wins over its result" do
    UtilityInference.stub :decide, ->(state:, questions:) {
      ReplyDismissal.dismiss!(chat: @chat, user: @user, through: @ask)
      questions.transform_values { 0.95 }
    } do
      perform_job
    end
    assert ReplyExpectation.find_by!(message: @ask).state_dismissed?
  end

  test "recipient reply during inference creates answered not open" do
    UtilityInference.stub :decide, ->(state:, questions:) {
      @chat.messages.create!(role: "user", user: @user, content: "Later")
      questions.transform_values { 0.95 }
    } do
      perform_job
    end
    assert ReplyExpectation.find_by!(message: @ask).state_answered?
  end

  test "stale edited source does not accept result" do
    UtilityInference.stub :decide, ->(state:, questions:) {
      @ask.update!(content: "No need to reply")
      questions.transform_values { 0.95 }
    } do
      perform_job
    end
    assert_empty ReplyExpectation.where(message: @ask)
    assert @ask.reload.reply_attention_pending?
  end

  test "revocation during inference prevents creating a row" do
    UtilityInference.stub :decide, ->(state:, questions:) {
      Membership.find_by!(account: @chat.account, user: @user).update_column(:confirmed_at, nil)
      questions.transform_values { 0.95 }
    } do
      perform_job
    end
    assert_empty ReplyExpectation.where(message: @ask)
  end

  test "negative edit removes only open inference and provider errors do not clear it" do
    @chat.with_lock { ReplyExpectation.record!(message: @ask, user: @user, score: 0.95) }
    UtilityInference.stub :decide, ->(**) { raise UtilityInference::InvalidResponse, "unavailable" } do
      assert_enqueued_with(job: ClassifyReplyExpectationsJob) { perform_job }
    end
    assert_equal 1, ReplyExpectation.state_open.count
    UtilityInference.stub :decide, ->(state:, questions:) { questions.transform_values { 0.1 } } do
      perform_job
    end
    assert_empty ReplyExpectation.where(message: @ask)
  end

  test "pre-existing messages are not swept" do
    @ask.update_column(:reply_attention_pending, false)
    UtilityInference.stub :decide, ->(**) { flunk "No historical classification" } do
      perform_job
    end
    assert_empty ReplyExpectation.where(message: @ask)
  end

  test "an oversized message neither starves a smaller ask nor endlessly reschedules" do
    smaller = @chat.messages.create!(role: "assistant", content: "Test, a small new ask")
    UtilityInference.stub :decide, ->(state:, questions:) {
      raise UtilityInference::InputTooLong if state[:messages].any? { |m| m[:id] == @ask.id }
      questions.transform_values { 0.95 }
    } do
      clear_enqueued_jobs
      perform_job
      assert_enqueued_jobs 0, only: ClassifyReplyExpectationsJob
    end
    assert_not @ask.reload.reply_attention_pending?
    assert_not smaller.reload.reply_attention_pending?
    assert ReplyExpectation.find_by!(message: smaller).state_open?
  end

  test "uncertain routing preserves open rows and clears pending without a paid loop" do
    @chat.with_lock { ReplyExpectation.record!(message: @ask, user: @user, score: 0.95) }
    calls = 0
    UtilityInference.stub :decide, ->(state:, questions:) { calls += 1; questions.transform_values { 0.95 } } do
      clear_enqueued_jobs
      2.times { perform_job(uncertain: true) }
      assert_enqueued_jobs 0, only: ClassifyReplyExpectationsJob
    end
    assert_equal 1, calls
    assert_not @ask.reload.reply_attention_pending?
    assert ReplyExpectation.find_by!(message: @ask).state_open?
  end

  test "certain routing negative clears only open rows" do
    @chat.with_lock { ReplyExpectation.record!(message: @ask, user: @user, score: 0.95) }
    dismissed = @chat.messages.create!(role: "assistant", content: "Earlier ask")
    @chat.with_lock { ReplyExpectation.record!(message: dismissed, user: @user, score: 0.95) }
    ReplyExpectation.find_by!(message: dismissed).update!(state: :dismissed)
    UtilityInference.stub :decide, ->(state:, questions:) { questions.transform_values { 0.95 } } do
      perform_job(recipients: [])
    end
    assert_nil ReplyExpectation.find_by(message: @ask)
    assert ReplyExpectation.find_by!(message: dismissed).state_dismissed?
  end

  test "a reply during Luna resolution still wins" do
    UtilityInference.stub :decide, ->(state:, questions:) { questions.transform_values { 0.95 } } do
      perform_job { @chat.messages.create!(role: "user", user: @user, content: "Answer") }
    end
    assert ReplyExpectation.find_by!(message: @ask).state_answered?
  end

  test "an inferred flag skips a member who has not written here and is not named" do
    unnamed = @chat.messages.create!(role: "assistant", content: "Could you check this?")
    UtilityInference.stub :decide, ->(state:, questions:) { questions.transform_values { 0.95 } } do
      perform_job
    end
    assert ReplyExpectation.find_by!(message: @ask).state_open?, "named by first name"
    assert_nil ReplyExpectation.find_by(message: unnamed), "no owner fallback for a silent guess"
    assert_not unnamed.reload.reply_attention_pending?
  end

  test "an inferred flag reaches a member who has written earlier in the conversation" do
    @chat.messages.create!(role: "user", user: @user, content: "Here is the plan")
    later = @chat.messages.create!(role: "assistant", content: "Could you check this?")
    UtilityInference.stub :decide, ->(state:, questions:) { questions.transform_values { 0.95 } } do
      perform_job
    end
    assert ReplyExpectation.find_by!(message: later).state_open?
  end

  test "a tag still reaches someone who has neither written nor been inferred" do
    @user.profile.update!(first_name: "Daniel", last_name: "Tenner")
    tagged = @chat.messages.create!(role: "assistant", content: "@Daniel could you check this?")
    UtilityInference.stub :decide, ->(state:, questions:) { questions.transform_values { 0.95 } } do
      perform_job(recipients: [])
    end
    expectation = ReplyExpectation.find_by!(message: tagged, user: @user)
    assert_equal ReplyExpectation::DIRECT_MENTION_VERSION, expectation.classifier_version
  end

  private

  def perform_job(uncertain: false, recipients: nil)
    UtilityInference.stub :structured, ->(state:, **options) {
      yield if block_given?
      { "decisions" => state[:target_message_ids].map { |id|
        { "message_id" => id, "recipient_ids" => recipients || [ "user:#{@user.id}" ], "uncertain" => uncertain }
      } }
    } do
      ClassifyReplyExpectationsJob.perform_now(@chat.id)
    end
  end

end
