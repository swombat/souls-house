import { describe, expect, it, vi } from 'vitest';
import {
  isPhoneApp,
  sharePhoneLocationOnce,
  signOutPhoneApp,
  startPhoneLiveLocation,
  stopPhoneLiveLocation,
  syncPhoneEnrollment,
  thisPhoneDeviceId,
} from './phoneBridge.js';

function makeIosWindow(postMessage) {
  return {
    location: { origin: 'https://example.test' },
    webkit: postMessage ? { messageHandlers: { housePhoneIngress: { postMessage } } } : undefined,
  };
}

function makeAndroidWindow(responder) {
  const ingress = {
    onmessage: null,
    postMessage: vi.fn((raw) => {
      const msg = JSON.parse(raw);
      const reply = responder(msg);
      ingress.onmessage?.({ data: JSON.stringify({ id: msg.id, ...reply }) });
    }),
  };
  return {
    location: { origin: 'https://example.test' },
    housePhoneIngress: ingress,
  };
}

function makeDoc(token = 'csrf-123') {
  return {
    querySelector: () => ({ getAttribute: () => token }),
  };
}

describe('phoneBridge', () => {
  it('returns not_app outside the verified native ingress', async () => {
    // Even if Capacitor.Plugins.HousePhone existed on an unverified bridge, it is ignored.
    const unverifiedWin = { Capacitor: { Plugins: { HousePhone: { getInstallationInfo: vi.fn() } } } };
    expect(isPhoneApp(unverifiedWin)).toBe(false);
    const result = await syncPhoneEnrollment({ accountId: 'acc_1', win: unverifiedWin, fetchImpl: vi.fn() });
    expect(result).toEqual({ status: 'not_app' });
  });

  it('opens a grant with the installation digest and redeems via iOS verified ingress without passing serverOrigin', async () => {
    const postMessage = vi.fn(async ({ method }) => {
      if (method === 'getInstallationInfo') {
        return {
          platform: 'ios',
          installationDigest: 'a'.repeat(64),
          deviceName: 'Daniel iPhone',
          enrolled: false,
          deviceId: null,
          capabilities: ['camera', 'location'],
        };
      }
      if (method === 'completeEnrollment') {
        return { enrolled: true, deviceId: 'dev_1' };
      }
      throw new Error(`unexpected method ${method}`);
    });
    const fetchImpl = vi.fn().mockResolvedValue({
      ok: true,
      status: 201,
      json: async () => ({
        enrollment_token: 'shpe_token',
        device_request_id: 'req-1',
      }),
    });

    const result = await syncPhoneEnrollment({
      accountId: 'acc_1',
      win: makeIosWindow(postMessage),
      doc: makeDoc('csrf-xyz'),
      fetchImpl,
    });

    expect(result).toEqual({ status: 'enrolled', deviceId: 'dev_1', newlyEnrolled: true });
    expect(fetchImpl).toHaveBeenCalledWith(
      '/accounts/acc_1/phones/enrollments',
      expect.objectContaining({
        method: 'POST',
        headers: expect.objectContaining({ 'X-CSRF-Token': 'csrf-xyz' }),
        body: expect.stringContaining('"capabilities":["camera","location"]'),
      })
    );
    expect(postMessage).toHaveBeenCalledWith({
      method: 'completeEnrollment',
      params: {
        enrollmentToken: 'shpe_token',
        deviceRequestId: 'req-1',
      },
    });
  });

  it('respects 409 removed on Android WebMessageListener ingress without calling completeEnrollment', async () => {
    const calls = [];
    const win = makeAndroidWindow((msg) => {
      calls.push(msg.method);
      return {
        ok: true,
        data: {
          installationDigest: 'b'.repeat(64),
          deviceName: 'Pixel',
          enrolled: false,
        },
      };
    });
    const fetchImpl = vi.fn().mockResolvedValue({
      ok: false,
      status: 409,
      json: async () => ({ error: 'removed' }),
    });

    const result = await syncPhoneEnrollment({
      accountId: 'acc_1',
      win,
      doc: makeDoc(),
      fetchImpl,
    });

    expect(result).toEqual({ status: 'removed' });
    expect(calls).toEqual(['getInstallationInfo']);
  });

  it('delegates sign-out revocation to the verified native ingress', async () => {
    const postMessage = vi.fn().mockResolvedValue({ signedOut: true });
    expect(await signOutPhoneApp(makeIosWindow(postMessage))).toBe(true);
    expect(postMessage).toHaveBeenCalledWith({ method: 'signOut', params: {} });
  });

  it('names the enrolled device id for the "This phone" badge, and null outside the app or before enrolment', async () => {
    expect(await thisPhoneDeviceId({ location: { origin: 'https://example.test' } })).toBe(null);

    const enrolled = makeAndroidWindow(() => ({ ok: true, data: { enrolled: true, deviceId: 'AbCdEf' } }));
    expect(await thisPhoneDeviceId(enrolled)).toBe('AbCdEf');

    const fresh = vi.fn().mockResolvedValue({ enrolled: false, deviceId: null });
    expect(await thisPhoneDeviceId(makeIosWindow(fresh))).toBe(null);

    const failing = vi.fn().mockRejectedValue(new Error('bridge down'));
    expect(await thisPhoneDeviceId(makeIosWindow(failing))).toBe(null);
  });

  it('delegates location sharing controls to the verified native ingress', async () => {
    const postMessage = vi
      .fn()
      .mockResolvedValueOnce({ active: true })
      .mockResolvedValueOnce({ active: true })
      .mockResolvedValueOnce({ stopped: true, serverCleared: false });
    const win = makeIosWindow(postMessage);

    await sharePhoneLocationOnce(win);
    await startPhoneLiveLocation('4h', win);
    expect(await stopPhoneLiveLocation('share-1', win)).toEqual({ stopped: true, serverCleared: false });

    expect(postMessage).toHaveBeenNthCalledWith(1, { method: 'shareLocationOnce', params: {} });
    expect(postMessage).toHaveBeenNthCalledWith(2, { method: 'startLiveLocation', params: { duration: '4h' } });
    expect(postMessage).toHaveBeenNthCalledWith(3, { method: 'stopLiveLocation', params: { shareId: 'share-1' } });
  });
});
