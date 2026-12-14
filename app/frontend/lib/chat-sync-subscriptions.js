export function buildChatSubscriptions({ account, chat, costsOpen = () => false }) {
  const subscriptions = {};

  if (chat) {
    subscriptions[`Chat:${chat.id}`] = [
      'chat',
      'messages',
      'runtime_interactions',
      'agents',
      'addable_agents',
      // Costs only while their drawer is open (see createCostsLoader).
      () => (costsOpen() ? ['cost_breakdown'] : []),
    ];
    subscriptions[`Chat:${chat.id}:messages`] = 'messages';
    // The account's voice engine or voice mode switch changing reaches an open
    // conversation, so the voice panel stops reading with the old engine
    // (SpeechEngine, Mira in jEDyze). A change to the site's scope reaches it
    // the same way: VoiceModeInvalidationJob sends a content-free marker to
    // every account's stream (Setting:all stays admin-only).
    subscriptions[`Account:${account.id}`] = ['voice_mode'];
    // Residents joining or leaving this account (guests or home residents)
    // updates the Manage residents / Assign resident lists in an open chat.
    subscriptions[`GuestDirectory:${account.id}`] = ['agents', 'available_agents', 'addable_agents'];
    subscriptions[`HomeResidentRoster:${account.id}`] = ['agents', 'available_agents', 'addable_agents'];

    if (chat.active_whiteboard) {
      subscriptions[`Whiteboard:${chat.active_whiteboard.id}`] = ['chat', 'messages'];
    }
  }

  return subscriptions;
}

export function chatSyncSignature({ account, chat }) {
  // Only channel identity changes require resubscription. Reconnecting after
  // every message also causes a catch-up reload for each new subscription.
  return `${account.id}|${chat?.id ?? 'none'}|${chat?.active_whiteboard?.id ?? 'none'}`;
}

// cost_breakdown is the slowest prop on a conversation and only the costs
// drawer reads it. The drawer loads it each time it goes from closed to open;
// while it stays open, chat broadcasts and finished runs refresh it too
// (costsOpen above, and costsOpen in chat-runtime-activity); while it is shut
// nothing asks for it.
export function createCostsLoader(reload) {
  let wasOpen = false;
  return (open) => {
    if (open && !wasOpen) reload(['cost_breakdown']);
    wasOpen = Boolean(open);
  };
}
