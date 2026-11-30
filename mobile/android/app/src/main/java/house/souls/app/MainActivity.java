package house.souls.app;

import android.content.pm.ApplicationInfo;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.Rect;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Bundle;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.WebBackForwardList;
import android.webkit.WebHistoryItem;
import android.webkit.WebView;
import android.widget.FrameLayout;
import android.widget.TextView;
import androidx.activity.OnBackPressedCallback;
import androidx.annotation.NonNull;
import androidx.annotation.VisibleForTesting;
import androidx.coordinatorlayout.widget.CoordinatorLayout;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import com.getcapacitor.Bridge;
import com.getcapacitor.BridgeActivity;
import com.getcapacitor.BridgeWebViewClient;
import com.getcapacitor.CapConfig;
import java.util.Collections;

public class MainActivity extends BridgeActivity {
    private static final String INGRESS_OBJECT_NAME = "housePhoneIngress";
    private static final String NAV_PREFS_NAME = "house_phone_nav_v1";
    private static final String KEY_LAST_PATH = "last_path";
    private static final String STATE_WEBVIEW_BUNDLE = "house_phone_webview_state";
    private static final int LIGHT_BAR_BACKGROUND = Color.WHITE;
    private static final int DARK_BAR_BACKGROUND = 0xFF09090B;

    private static volatile CapConfig testConfigOverride;
    private HousePhonePlugin housePhone;
    private View rootContainer;
    private TextView forwardButton;
    private String configuredNormalizedOrigin;
    private boolean requireHttpsOrigin = true;
    private Bundle pendingWebViewState;
    private String pendingRestoreUrl;

    @VisibleForTesting
    static void setTestConfigOverride(CapConfig override) {
        testConfigOverride = override;
    }

    @Override
    public void onCreate(Bundle savedInstanceState) {
        // HousePhone is intentionally NOT registered on Capacitor's shared bridge so it
        // can never be reached via the unverified legacy JavascriptInterface fallback.
        pendingWebViewState = savedInstanceState != null
            ? savedInstanceState.getBundle(STATE_WEBVIEW_BUNDLE)
            : null;
        super.onCreate(savedInstanceState);
        installBackNavigationHandler();
    }

    @Override
    public void onSaveInstanceState(@NonNull Bundle outState) {
        super.onSaveInstanceState(outState);
        WebView webView = bridge != null ? bridge.getWebView() : null;
        if (webView != null && configuredNormalizedOrigin != null) {
            String currentUrl = webView.getUrl();
            if (HouseNavigationPolicy.isSafeToPreserveWebViewState(currentUrl, configuredNormalizedOrigin, requireHttpsOrigin)) {
                Bundle webViewState = new Bundle();
                if (webView.saveState(webViewState) != null) {
                    outState.putBundle(STATE_WEBVIEW_BUNDLE, webViewState);
                }
            }
        }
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
        installSystemBarInsets(webView);
        super.load();
        installForwardNavigationButton(webView);
        installNavigationPersistence(webView);
    }

    private void installBackNavigationHandler() {
        OnBackPressedCallback callback = new OnBackPressedCallback(true) {
            @Override
            public void handleOnBackPressed() {
                WebView webView = bridge != null ? bridge.getWebView() : null;
                if (webView != null && webView.canGoBack()) {
                    webView.goBack();
                    webView.post(() -> updateForwardButtonVisibility(webView));
                    return;
                }
                setEnabled(false);
                try {
                    getOnBackPressedDispatcher().onBackPressed();
                } finally {
                    setEnabled(true);
                }
            }
        };
        getOnBackPressedDispatcher().addCallback(this, callback);
    }

    private void installForwardNavigationButton(WebView webView) {
        if (webView == null || !(webView.getParent() instanceof ViewGroup)) return;
        ViewGroup parent = (ViewGroup) webView.getParent();

        int widthPx = dpToPx(36);
        int heightPx = dpToPx(48);
        TextView button = new TextView(this);
        button.setText("\u2192");
        button.setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f);
        button.setGravity(Gravity.CENTER);
        button.setContentDescription("Forward");
        button.setVisibility(View.GONE);
        button.setElevation(dpToPx(4));
        button.setOnClickListener(v -> {
            if (webView.canGoForward()) {
                webView.goForward();
                webView.post(() -> updateForwardButtonVisibility(webView));
            } else {
                updateForwardButtonVisibility(webView);
            }
        });
        button.addOnLayoutChangeListener((v, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom) -> {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                if (v.getVisibility() == View.VISIBLE && right > left && bottom > top) {
                    v.setSystemGestureExclusionRects(
                        Collections.singletonList(new Rect(0, 0, right - left, bottom - top))
                    );
                } else {
                    v.setSystemGestureExclusionRects(Collections.emptyList());
                }
            }
        });

        ViewGroup.LayoutParams lp;
        if (parent instanceof CoordinatorLayout) {
            CoordinatorLayout.LayoutParams clp = new CoordinatorLayout.LayoutParams(widthPx, heightPx);
            clp.gravity = Gravity.END | Gravity.CENTER_VERTICAL;
            lp = clp;
        } else {
            FrameLayout.LayoutParams flp = new FrameLayout.LayoutParams(widthPx, heightPx);
            flp.gravity = Gravity.END | Gravity.CENTER_VERTICAL;
            lp = flp;
        }
        parent.addView(button, lp);
        forwardButton = button;
        styleForwardButton(getResources().getConfiguration());
        updateForwardButtonVisibility(webView);
    }

    private void styleForwardButton(Configuration configuration) {
        if (forwardButton == null) return;
        boolean isNight =
            (configuration.uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
        GradientDrawable bg = new GradientDrawable();
        bg.setShape(GradientDrawable.RECTANGLE);
        float radius = dpToPx(20);
        bg.setCornerRadii(new float[] { radius, radius, 0f, 0f, 0f, 0f, radius, radius });
        bg.setColor(isNight ? 0xD927272A : 0xE6F4F4F5);
        bg.setStroke(dpToPx(1), isNight ? 0xFF3F3F46 : 0xFFD4D4D8);
        forwardButton.setBackground(bg);
        forwardButton.setTextColor(isNight ? 0xFFF4F4F5 : 0xFF18181B);
    }

    private void updateForwardButtonVisibility(WebView webView) {
        if (forwardButton == null || webView == null) return;
        boolean canForward = webView.canGoForward();
        forwardButton.setVisibility(canForward ? View.VISIBLE : View.GONE);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && !canForward) {
            forwardButton.setSystemGestureExclusionRects(Collections.emptyList());
        }
    }

    private int dpToPx(int dp) {
        return Math.round(dp * getResources().getDisplayMetrics().density);
    }

    private void installNavigationPersistence(WebView webView) {
        if (webView == null || configuredNormalizedOrigin == null) return;
        Bridge currentBridge = this.bridge;
        if (currentBridge != null) {
            currentBridge.setWebViewClient(new BridgeWebViewClient(currentBridge) {
                @Override
                public void doUpdateVisitedHistory(WebView view, String url, boolean isReload) {
                    super.doUpdateVisitedHistory(view, url, isReload);
                    recordNavigationUrl(url);
                    updateForwardButtonVisibility(view);
                }

                @Override
                public void onPageFinished(WebView view, String url) {
                    super.onPageFinished(view, url);
                    updateForwardButtonVisibility(view);
                }
            });
        }

        boolean hasDeepLink = getIntent() != null && getIntent().getData() != null;
        boolean webViewHistoryRestored = false;
        Bundle stateToRestore = pendingWebViewState;
        pendingWebViewState = null;
        if (!hasDeepLink && stateToRestore != null) {
            webView.stopLoading();
            WebBackForwardList restoredHistory = webView.restoreState(stateToRestore);
            if (restoredHistory != null && restoredHistory.getSize() > 0) {
                WebHistoryItem currentItem = restoredHistory.getCurrentItem();
                String restoredCurrentUrl = currentItem != null ? currentItem.getUrl() : null;
                if (HouseNavigationPolicy.isSafeToPreserveWebViewState(
                    restoredCurrentUrl,
                    configuredNormalizedOrigin,
                    requireHttpsOrigin
                )) {
                    webViewHistoryRestored = true;
                    updateForwardButtonVisibility(webView);
                }
            }
        }

        String savedPath = getSharedPreferences(NAV_PREFS_NAME, MODE_PRIVATE).getString(KEY_LAST_PATH, null);
        HouseNavigationPolicy.RestoreDecision decision = HouseNavigationPolicy.chooseRestoreAction(
            hasDeepLink,
            webViewHistoryRestored,
            configuredNormalizedOrigin,
            savedPath,
            requireHttpsOrigin
        );
        if (decision.action == HouseNavigationPolicy.RestoreAction.LOAD_SAVED_URL && decision.url != null) {
            pendingRestoreUrl = decision.url;
            webView.stopLoading();
            webView.loadUrl(decision.url);
        } else if (!hasDeepLink && !webViewHistoryRestored && stateToRestore != null) {
            // If restoreState yielded an unsafe/empty history and we have no saved route,
            // reload the configured home URL cleanly.
            webView.stopLoading();
            webView.loadUrl(configuredNormalizedOrigin);
        }
    }

    private void recordNavigationUrl(String url) {
        if (configuredNormalizedOrigin == null || url == null) return;
        if (pendingRestoreUrl != null) {
            if (url.equals(pendingRestoreUrl)) {
                pendingRestoreUrl = null;
            } else if (url.equals(configuredNormalizedOrigin) || url.equals(configuredNormalizedOrigin + "/")) {
                // Ignore the cancelled initial root load while restoring the saved route.
                return;
            } else {
                pendingRestoreUrl = null;
            }
        }
        String persistable = HouseNavigationPolicy.normalizePersistablePath(
            url,
            configuredNormalizedOrigin,
            requireHttpsOrigin
        );
        if (persistable != null) {
            getSharedPreferences(NAV_PREFS_NAME, MODE_PRIVATE)
                .edit()
                .putString(KEY_LAST_PATH, persistable)
                .apply();
        } else if (url.equals(configuredNormalizedOrigin) || url.equals(configuredNormalizedOrigin + "/")) {
            clearSavedNavigationPath();
        }
    }

    private void clearSavedNavigationPath() {
        pendingRestoreUrl = null;
        getSharedPreferences(NAV_PREFS_NAME, MODE_PRIVATE)
            .edit()
            .remove(KEY_LAST_PATH)
            .apply();
    }

    private void installSystemBarInsets(WebView webView) {
        if (webView == null) return;
        if (!(webView.getParent() instanceof ViewGroup)) return;
        ViewGroup parent = (ViewGroup) webView.getParent();
        rootContainer = parent;

        // Pad the root container by system bars, display cutouts, and IME so the WebView
        // never draws under the status bar, camera cutout, navigation bar, or soft keyboard
        // (especially under Android 15+ enforced edge-to-edge).
        ViewCompat.setOnApplyWindowInsetsListener(parent, (view, windowInsets) -> {
            Insets bars = windowInsets.getInsets(
                WindowInsetsCompat.Type.systemBars() | WindowInsetsCompat.Type.displayCutout()
            );
            Insets ime = windowInsets.getInsets(WindowInsetsCompat.Type.ime());
            int bottom = Math.max(bars.bottom, ime.bottom);
            view.setPadding(bars.left, bars.top, bars.right, bottom);
            return WindowInsetsCompat.CONSUMED;
        });
        applySystemBarAppearance(getResources().getConfiguration());
        ViewCompat.requestApplyInsets(parent);
    }

    private void applySystemBarAppearance(Configuration configuration) {
        boolean isNight =
            (configuration.uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
        if (rootContainer != null) {
            rootContainer.setBackgroundColor(isNight ? DARK_BAR_BACKGROUND : LIGHT_BAR_BACKGROUND);
        }
        styleForwardButton(configuration);
        WindowInsetsControllerCompat controller =
            WindowCompat.getInsetsController(getWindow(), getWindow().getDecorView());
        if (controller != null) {
            controller.setAppearanceLightStatusBars(!isNight);
            controller.setAppearanceLightNavigationBars(!isNight);
        }
    }

    @Override
    public void onConfigurationChanged(@NonNull Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        applySystemBarAppearance(newConfig);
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
        this.configuredNormalizedOrigin = normalizedOrigin;
        this.requireHttpsOrigin = requireHttps;

        HousePhonePlugin controller = new HousePhonePlugin(this, normalizedOrigin, this::clearSavedNavigationPath);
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
        WebView webView = bridge != null ? bridge.getWebView() : null;
        if (webView != null) {
            recordNavigationUrl(webView.getUrl());
        }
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
