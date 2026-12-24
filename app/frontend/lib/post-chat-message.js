// Sends what is in the conversation composer. Resolves to the answer's JSON
// ({} when it is not the app's) and, if refused, why; a lost connection rejects.
import { accountChatMessagesPath } from '@/routes';

export async function postChatMessage({ accountId, chatId, userId, sent, files = [], audioSignedId = null }) {
  const formData = new FormData();
  formData.append('message[content]', sent.content);
  formData.append('draft_revision', sent.revision);
  files.forEach((file) => formData.append('files[]', file));
  if (audioSignedId) formData.append('audio_signed_id', audioSignedId);

  const response = await fetch(accountChatMessagesPath(accountId, chatId), {
    method: 'POST',
    headers: {
      Accept: 'application/json',
      'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]')?.content || '',
      'X-Draft-User': userId,
    },
    credentials: 'same-origin',
    body: formData,
  });
  const data = await response.json().catch(() => ({}));
  const reasons = data?.errors || ['Failed to send message'];
  return {
    ok: response.ok,
    data,
    error: response.ok ? null : Array.isArray(reasons) ? reasons.join(', ') : reasons,
  };
}
