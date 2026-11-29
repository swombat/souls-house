package house.souls.app;

import android.content.pm.ApplicationInfo;
import android.os.Bundle;
import android.webkit.WebView;
import androidx.annotation.VisibleForTesting;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import com.getcapacitor.BridgeActivity;
import com.getcapacitor.CapConfig;
import java.util.Collections;

public class MainActivity extends BridgeActivity {
    private static final String INGRESS_OBJECT_NAME = "housePhoneIngress";
    private static volatile CapConfig testConfigOverride;
    private HousePhonePlugin housePhone;

    @VisibleForTesting
    static void setTestConfigOverride(CapConfig override) {
        testConfigOverride = override;
    }

    @Override
    public void onCreate(Bundle savedInstanceState) {
        // HousePhone is intentionally NOT registered on Capacitor's shared bridge so it
        // can never be reached via the unverified legacy JavascriptInterface fallback.
        super.onCreate(savedInstanceState);
    }

    @Override
    protected void load() {
        // BridgeActivity.onCreate inflates capacitor_bridge_layout_main (creating R.id.webview)
        // and then calls load(), where super.load() creates Bridge and starts the initial
        // webView.loadUrl(appUrl). Register the WebMessageListener BEFORE super.load() so
        // AndroidX injects window.housePhoneIngress into the very first cold-launch document.
        CapConfig effectiveConfig = resolveEffectiveConfig();
        this.config = effectiveConfig;
        WebView webView = findViewById(com.getcapacitor.android.R.id.webview);
        installVerifiedHousePhoneIngress(webView, effectiveConfig);
        super.load();
    }

    private CapConfig resolveEffectiveConfig() {
        boolean debuggable = (getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0;
        if (debuggable && testConfigOverride != null) {
            return testConfigOverride;
        }
        if (this.config != null) {
            return this.config;
        }
        return CapConfig.loadDefault(this);
    }

    private void installVerifiedHousePhoneIngress(WebView webView, CapConfig capConfig) {
        if (webView == null || capConfig == null) return;

        boolean requireHttps = (getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) == 0;
        String configuredUrl = capConfig.getServerUrl();
        boolean supported = WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER);
        boolean legacy = capConfig.isUsingLegacyBridge();

        if (!HousePhoneGuard.shouldInstallIngress(supported, legacy, configuredUrl, requireHttps)) {
            return;
        }
        String normalizedOrigin = HousePhoneGuard.configuredNormalizedOrigin(configuredUrl, requireHttps);
        if (normalizedOrigin == null) return;

        HousePhonePlugin controller = new HousePhonePlugin(this, normalizedOrigin);
        try {
            WebViewCompat.addWebMessageListener(
                webView,
                INGRESS_OBJECT_NAME,
                Collections.singleton(normalizedOrigin),
                (view, message, sourceOrigin, isMainFrame, replyProxy) -> {
                    String callerOrigin = sourceOrigin != null ? sourceOrigin.toString() : null;
                    if (!HousePhoneGuard.isAllowedIngressCaller(isMainFrame, callerOrigin, configuredUrl, requireHttps)) {
                        controller.rejectIngress(message.getData(), replyProxy, "Bridge unavailable for this frame or origin");
                        return;
                    }
                    controller.handleIngressMessage(message.getData(), replyProxy);
                }
            );
            housePhone = controller;
        } catch (Exception ignored) {
            // Fail closed: keep HousePhone unavailable if verified ingress cannot be installed.
            controller.onDestroy();
            housePhone = null;
        }
    }

    @Override
    public void onStart() {
        super.onStart();
        if (housePhone != null) housePhone.onStart();
    }

    @Override
    public void onStop() {
        super.onStop();
        if (housePhone != null) housePhone.onStop();
    }

    @Override
    public void onDestroy() {
        if (housePhone != null) {
            housePhone.onDestroy();
            housePhone = null;
        }
        super.onDestroy();
    }
}
