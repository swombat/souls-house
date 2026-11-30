// WebView bridge for the native phone shell (mobile/).
//
// Communicates strictly through the verified native ingress channel
// ("housePhoneIngress" via WKScriptMessageHandlerWithReply on iOS or
// WebViewCompat.WebMessageListener on Android), never through Capacitor's
// shared unverified bridge. Installation secrets and device credentials
// never cross into JavaScript.

let nextCallId = 1;
const androidPending = new WeakMap();

function getAndroidIngress(win) {
  const ingress = win?.housePhoneIngress;
  return ingress && typeof ingress.postMessage === 'function' ? ingress : null;
}

function getIosIngress(win) {
  const handler = win?.webkit?.messageHandlers?.housePhoneIngress;
  return handler && typeof handler.postMessage === 'function' ? handler : null;
}

export function isPhoneApp(win = typeof window !== 'undefined' ? window : null) {
  return Boolean(getIosIngress(win) || getAndroidIngress(win));
}

function invokeNative(win, method, params = {}) {
  const ios = getIosIngress(win);
  if (ios) {
    return Promise.resolve(ios.postMessage({ method, params }));
  }

  const android = getAndroidIngress(win);
  if (android) {
    let pending = androidPending.get(android);
    if (!pending) {
      pending = new Map();
      androidPending.set(android, pending);
      android.onmessage = (event) => {
        let msg;
        try {
          msg = typeof event?.data === 'string' ? JSON.parse(event.data) : event?.data;
        } catch {
          return;
        }
        const entry = pending.get(msg?.id);
        if (!entry) return;
        pending.delete(msg.id);
        if (msg.ok) {
          entry.resolve(msg.data);
        } else {
          entry.reject(new Error(msg.error || 'Native bridge error'));
        }
      };
    }

    const id = `hp-${nextCallId++}`;
    return new Promise((resolve, reject) => {
      pending.set(id, { resolve, reject });
      android.postMessage(JSON.stringify({ id, method, params }));
    });
  }

  return Promise.reject(new Error('Not running inside native phone app'));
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
  if (!isPhoneApp(win) || !accountId || !fetchImpl) {
    return { status: 'not_app' };
  }

  const info = await invokeNative(win, 'getInstallationInfo');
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
      ...(Array.isArray(info.capabilities) ? { capabilities: info.capabilities } : {}),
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
  const completed = await invokeNative(win, 'completeEnrollment', {
    enrollmentToken: grant.enrollment_token,
    deviceRequestId: grant.device_request_id,
  });

  return {
    status: 'enrolled',
    deviceId: completed?.deviceId ?? null,
    newlyEnrolled: true,
  };
}

export async function signOutPhoneApp(win = typeof window !== 'undefined' ? window : null) {
  if (!isPhoneApp(win)) return false;
  await invokeNative(win, 'signOut');
  return true;
}

/**
 * The device id this app installation is enrolled as (the same id the
 * Devices page uses for its card), or null outside the app or before
 * enrolment. Lets the page mark "This phone".
 */
export async function thisPhoneDeviceId(win = typeof window !== 'undefined' ? window : null) {
  if (!isPhoneApp(win)) return null;
  try {
    const info = await invokeNative(win, 'getInstallationInfo');
    return info?.enrolled && info.deviceId ? String(info.deviceId) : null;
  } catch {
    return null;
  }
}

export async function sharePhoneLocationOnce(win = typeof window !== 'undefined' ? window : null) {
  if (!isPhoneApp(win)) throw new Error('Not running inside native phone app');
  return invokeNative(win, 'shareLocationOnce');
}

export async function startPhoneLiveLocation(duration = '1h', win = typeof window !== 'undefined' ? window : null) {
  if (!isPhoneApp(win)) throw new Error('Not running inside native phone app');
  return invokeNative(win, 'startLiveLocation', { duration });
}

export async function stopPhoneLiveLocation(shareId = null, win = typeof window !== 'undefined' ? window : null) {
  if (!isPhoneApp(win)) return { stopped: false, serverCleared: false };
  const result = await invokeNative(win, 'stopLiveLocation', shareId ? { shareId } : {});
  return {
    stopped: result?.stopped !== false,
    serverCleared: result?.serverCleared !== false,
  };
}
