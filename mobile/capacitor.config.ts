import type { CapacitorConfig } from '@capacitor/cli';

const appUrl = process.env.MOBILE_APP_URL || 'https://souls.house';
const appHost = new URL(appUrl).hostname;

const config: CapacitorConfig = {
  appId: process.env.MOBILE_APP_ID || 'house.souls.app',
  appName: process.env.MOBILE_APP_NAME || 'Souls House',
  webDir: 'www',
  server: {
    url: appUrl,
    // Strictly allow only the configured app origin inside the WebView.
    // Hosted Stone origins and external sites must open outside the WebView
    // so they never receive Capacitor bridge access.
    allowNavigation: [appHost],
    errorPath: 'offline.html',
  },
  ios: {
    contentInset: 'automatic',
    limitsNavigationsToAppBoundDomains: false,
    // Tells the house it is inside the app, which then sells nothing there
    // (App Store 3.1.3(f); app/controllers/concerns/native_app.rb).
    appendUserAgent: 'SoulsHouseApp/ios',
  },
  android: {
    allowMixedContent: false,
    // As on iOS: the house hides pricing and payment inside the app.
    appendUserAgent: 'SoulsHouseApp/android',
    // Keep the standard Chromium WebView InputConnection so Android keyboards
    // (e.g. Gboard) provide autocorrect, suggestions, and normal text layouts
    // instead of Capacitor's raw BaseInputConnection(this, false) fallback.
    captureInput: false,
    webContentsDebuggingEnabled: false,
  },
};

export default config;
