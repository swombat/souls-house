package house.souls.app;

import android.content.pm.ApplicationInfo;
import android.os.Bundle;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import com.getcapacitor.BridgeActivity;
import java.util.Collections;

public class MainActivity extends BridgeActivity {
    private static final String INGRESS_OBJECT_NAME = "housePhoneIngress";
    private HousePhonePlugin housePhone;

    @Override
    public void onCreate(Bundle savedInstanceState) {
        // HousePhone is intentionally NOT registered on Capacitor's shared bridge so it
        // can never be reached via the unverified legacy JavascriptInterface fallback.
        super.onCreate(savedInstanceState);
        installVerifiedHousePhoneIngress();
    }

    private void installVerifiedHousePhoneIngress() {
        if (bridge == null || bridge.getWebView() == null || bridge.getConfig() == null) return;

        boolean requireHttps = (getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) == 0;
        String configuredUrl = bridge.getConfig().getServerUrl();
        boolean supported = WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER);
        boolean legacy = bridge.getConfig().isUsingLegacyBridge();

        if (!HousePhoneGuard.shouldInstallIngress(supported, legacy, configuredUrl, requireHttps)) {
            return;
        }
        String normalizedOrigin = HousePhoneGuard.configuredNormalizedOrigin(configuredUrl, requireHttps);
        if (normalizedOrigin == null) return;

        HousePhonePlugin controller = new HousePhonePlugin(this, normalizedOrigin);
        try {
            WebViewCompat.addWebMessageListener(
                bridge.getWebView(),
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
