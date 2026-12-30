# /conversations/ID (also /chats/ID and /c/ID): a conversation's address
# without its account. Residents write links this way in messages, following
# the shape of the API's addresses. It forwards to the page inside the
# conversation's own account, for a reader who could open that page; anyone
# else gets the 404 an unknown ID gets, so it never says which account a
# conversation is in. A #fragment survives, as browsers carry it across.
class ConversationLinksController < ApplicationController

  require_feature_enabled :chats

  def show
    chat = readable_chats.find_by!(id: Chat.id_from_public_id(params[:id]))
    redirect_to account_chat_path(chat.account, chat)
  end

  private

  # What find_current_user_account! and the chat page allow, over every account.
  def readable_chats
    chats = Chat.kept.visible_to(Current.user)
    Current.user.site_admin ? chats : chats.where(account_id: Current.user.confirmed_accounts.select(:id))
  end

end
