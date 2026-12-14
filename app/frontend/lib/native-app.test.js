import { describe, expect, it } from 'vitest';
import { isNativeApp, PLANS_ON_WEB } from './native-app';

describe('isNativeApp', () => {
  it('is the server flag, from the shell user agent', () => {
    expect(isNativeApp({ native_app: true }, null)).toBe(true);
    expect(isNativeApp({ native_app: false }, null)).toBe(false);
    expect(isNativeApp(undefined, null)).toBe(false);
  });

  it('recognises builds without the user agent by their verified phone bridge', () => {
    const ios = { webkit: { messageHandlers: { housePhoneIngress: { postMessage() {} } } } };
    const android = { housePhoneIngress: { postMessage() {} } };
    expect(isNativeApp({}, ios)).toBe(true);
    expect(isNativeApp({}, android)).toBe(true);
    expect(isNativeApp({}, {})).toBe(false);
  });

  it('says where plans are, without a link', () => {
    expect(PLANS_ON_WEB).toBe('Plans are managed on the web at souls.house.');
  });
});
