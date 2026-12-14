// Whether this page is inside the Souls House phone app, where the house
// sells nothing (App Store 3.1.3(f), Google Play payments policy): no
// pricing, no plan pickers, no card forms, no links to them. The server says
// so (native_app, from the shell's "SoulsHouseApp/<platform>" user agent;
// app/controllers/concerns/native_app.rb), and app builds older than that
// user agent are recognised by their verified phone bridge.
import { isPhoneApp } from '$lib/phoneBridge';

// The one neutral line, naming this house ($lib/branding siteName), never a link.
export const plansOnWeb = (siteName) => `Plans are managed on the web at ${siteName}.`;

export function isNativeApp(props, win = typeof window !== 'undefined' ? window : null) {
  return Boolean(props?.native_app) || isPhoneApp(win);
}
