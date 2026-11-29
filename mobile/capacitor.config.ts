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
  },
  android: {
    allowMixedContent: false,
    captureInput: true,
    webContentsDebuggingEnabled: false,
  },
};

export default config;
