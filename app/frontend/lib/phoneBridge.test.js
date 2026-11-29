import { describe, expect, it, vi } from 'vitest';
import { isPhoneApp, signOutPhoneApp, syncPhoneEnrollment } from './phoneBridge.js';

function makeWindow(plugin) {
  return {
    location: { origin: 'https://example.test' },
    Capacitor: plugin ? { Plugins: { HousePhone: plugin } } : undefined,
  };
}

function makeDoc(token = 'csrf-123') {
  return {
    querySelector: () => ({ getAttribute: () => token }),
  };
}

describe('phoneBridge', () => {
  it('returns not_app outside the native shell', async () => {
    expect(isPhoneApp(makeWindow(null))).toBe(false);
    const result = await syncPhoneEnrollment({ accountId: 'acc_1', win: makeWindow(null), fetchImpl: vi.fn() });
    expect(result).toEqual({ status: 'not_app' });
  });

  it('opens a grant with the installation digest and hands it to native code to redeem', async () => {
    const plugin = {
      getInstallationInfo: vi.fn().mockResolvedValue({
        platform: 'ios',
        installationDigest: 'a'.repeat(64),
        deviceName: 'Daniel iPhone',
        enrolled: false,
        deviceId: null,
      }),
      completeEnrollment: vi.fn().mockResolvedValue({ enrolled: true, deviceId: 'dev_1' }),
    };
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
      win: makeWindow(plugin),
      doc: makeDoc('csrf-xyz'),
      fetchImpl,
    });

    expect(result).toEqual({ status: 'enrolled', deviceId: 'dev_1', newlyEnrolled: true });
    expect(fetchImpl).toHaveBeenCalledWith(
      '/accounts/acc_1/phones/enrollments',
      expect.objectContaining({
        method: 'POST',
        headers: expect.objectContaining({ 'X-CSRF-Token': 'csrf-xyz' }),
      }),
    );
    expect(plugin.completeEnrollment).toHaveBeenCalledWith({
      enrollmentToken: 'shpe_token',
      deviceRequestId: 'req-1',
      serverOrigin: 'https://example.test',
    });
  });

  it('respects 409 removed without calling completeEnrollment', async () => {
    const plugin = {
      getInstallationInfo: vi.fn().mockResolvedValue({
        installationDigest: 'b'.repeat(64),
        deviceName: 'Pixel',
        enrolled: false,
      }),
      completeEnrollment: vi.fn(),
    };
    const fetchImpl = vi.fn().mockResolvedValue({
      ok: false,
      status: 409,
      json: async () => ({ error: 'removed' }),
    });

    const result = await syncPhoneEnrollment({
      accountId: 'acc_1',
      win: makeWindow(plugin),
      doc: makeDoc(),
      fetchImpl,
    });

    expect(result).toEqual({ status: 'removed' });
    expect(plugin.completeEnrollment).not.toHaveBeenCalled();
  });

  it('delegates sign-out revocation to the native plugin', async () => {
    const plugin = { signOut: vi.fn().mockResolvedValue({ signedOut: true }) };
    expect(await signOutPhoneApp(makeWindow(plugin))).toBe(true);
    expect(plugin.signOut).toHaveBeenCalledTimes(1);
  });
});
