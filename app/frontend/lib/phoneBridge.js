// WebView bridge for the native phone shell (mobile/).
//
// The native plugin signal is used only to detect the app shell and coordinate
// code-free enrolment: the installation secret and device credential never
// cross into JavaScript, and the server never trusts this bridge for
// authorization.

function getPlugin(win = typeof window !== 'undefined' ? window : null) {
  return win?.Capacitor?.Plugins?.HousePhone ?? null;
}

export function isPhoneApp(win = typeof window !== 'undefined' ? window : null) {
  return Boolean(getPlugin(win));
}

function readCsrfToken(doc = typeof document !== 'undefined' ? document : null) {
  return doc?.querySelector?.('meta[name="csrf-token"]')?.getAttribute('content') ?? '';
}

function makeRequestId() {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return crypto.randomUUID();
  }
  return `phone-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
}

/**
 * Enrols this phone installation for the signed-in account if it is not yet
 * enrolled (or when explicitly re-adding after removal with { readd: true }).
 *
 * Returns one of:
 *   { status: 'not_app' }
 *   { status: 'already_enrolled', deviceId }
 *   { status: 'enrolled', deviceId, newlyEnrolled: true }
 *   { status: 'removed' }
 *   { status: 'error', error }
 */
export async function syncPhoneEnrollment({
  accountId,
  readd = false,
  win = typeof window !== 'undefined' ? window : null,
  doc = typeof document !== 'undefined' ? document : null,
  fetchImpl = typeof fetch !== 'undefined' ? fetch : null,
} = {}) {
  const plugin = getPlugin(win);
  if (!plugin || !accountId || !fetchImpl) {
    return { status: 'not_app' };
  }

  const info = await plugin.getInstallationInfo();
  if (info.enrolled && !readd) {
    return { status: 'already_enrolled', deviceId: info.deviceId ?? null };
  }

  const requestId = makeRequestId();
  const response = await fetchImpl(`/accounts/${encodeURIComponent(accountId)}/phones/enrollments`, {
    method: 'POST',
    credentials: 'same-origin',
    headers: {
      'Content-Type': 'application/json',
      Accept: 'application/json',
      'X-CSRF-Token': readCsrfToken(doc),
    },
    body: JSON.stringify({
      installation_digest: info.installationDigest,
      name: info.deviceName,
      device_request_id: requestId,
      readd: Boolean(readd),
    }),
  });

  if (response.status === 409) {
    const body = await response.json().catch(() => ({}));
    if (body.error === 'removed') {
      return { status: 'removed' };
    }
    return { status: 'error', error: body.error ?? 'conflict' };
  }

  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    return { status: 'error', error: body.error ?? `http_${response.status}` };
  }

  const grant = await response.json();
  const completed = await plugin.completeEnrollment({
    enrollmentToken: grant.enrollment_token,
    deviceRequestId: grant.device_request_id,
    serverOrigin: win.location.origin,
  });

  return {
    status: 'enrolled',
    deviceId: completed?.deviceId ?? null,
    newlyEnrolled: true,
  };
}

export async function signOutPhoneApp(win = typeof window !== 'undefined' ? window : null) {
  const plugin = getPlugin(win);
  if (!plugin) return false;
  await plugin.signOut();
  return true;
}
