class Users::PhoneCallsController < ApplicationController

  # The number shown is one of the person's own, found by its id; a number in
  # the request is only ever the one to ring.
  def create
    number = Current.user.linked_phone_numbers.find(params[:phone_number_id])
    call = PhoneCall.test!(linked_phone_number: number, to: params[:to])
    audit(:phone_test_call, call)
    redirect_to user_phone_numbers_path
  rescue PhoneCall::Refused => error
    redirect_to user_phone_numbers_path, alert: error.message
  end

  # What the other phone showed.
  def update
    call = Current.user.phone_calls.where(kind: "test").find(params[:id])
    return head(:unprocessable_entity) unless call.update(displayed: params[:displayed])

    redirect_to user_phone_numbers_path
  end

end
