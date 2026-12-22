# User Settings → Phone numbers: the person's own numbers, verified by a call,
# and test calls that show one of them.
class Users::PhoneNumbersController < ApplicationController

  RECENT_CALLS = 10

  def index
    numbers = Current.user.linked_phone_numbers.order(:id).to_a
    calls = Current.user.phone_calls.where(kind: "test").order(id: :desc).limit(RECENT_CALLS).to_a
    available = PhoneCall.available_to?(Current.user)
    if available
      numbers.each(&:refresh!)
      calls.each(&:refresh!)
    end

    render inertia: "user/phone_numbers", props: {
      available: available,
      numbers: numbers.map(&:page_json),
      calls: calls.map(&:page_json)
    }
  end

  # Also verifies a number again after a failed try.
  def create
    number = LinkedPhoneNumber.link!(user: Current.user, number: params[:number], label: params[:label])
    audit(:link_phone_number, number)
    redirect_to user_phone_numbers_path
  rescue LinkedPhoneNumber::Refused => error
    redirect_to user_phone_numbers_path, alert: error.message
  end

  def update
    number = Current.user.linked_phone_numbers.find(params[:id])
    return redirect_to(user_phone_numbers_path) if number.update(label: params[:label].to_s)

    redirect_to user_phone_numbers_path, alert: number.errors.full_messages.to_sentence
  end

  def destroy
    number = Current.user.linked_phone_numbers.find(params[:id])
    number.destroy!
    audit(:unlink_phone_number, number)
    redirect_to user_phone_numbers_path, notice: "Number removed."
  end

end
