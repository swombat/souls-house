package house.souls.app;

import android.content.pm.ApplicationInfo;
import android.content.res.Configuration;
import android.graphics.Color;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.WebView;
import androidx.annotation.NonNull;
import androidx.annotation.VisibleForTesting;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
import androidx.swiperefreshlayout.widget.SwipeRefreshLayout;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import com.getcapacitor.BridgeActivity;
import com.getcapacitor.CapConfig;
import java.util.Collections;

public class MainActivity extends BridgeActivity {
    private static final String INGRESS_OBJECT_NAME = "housePhoneIngress";
    private static final String SCROLL_OBJECT_NAME = "housePhoneScroll";
    private static final int LIGHT_BAR_BACKGROUND = Color.WHITE;
    private static final int DARK_BAR_BACKGROUND = 0xFF09090B;
    private static final int SPINNER_TEAL = 0xFF307C85;
    private static final int SPINNER_CORAL = 0xFFF15D61;
    private static final long REFRESH_POLL_INITIAL_MS = 250L;
    private static final long REFRESH_POLL_INTERVAL_MS = 150L;
    private static final long REFRESH_TIMEOUT_MS = 8000L;
    private static final String SCROLL_TRACKER_SCRIPT =
        "(function(){"
            + "if(window!==window.top||!window.housePhoneScroll)return;"
            + "var scrolled=new Set(),last=null,raf=false;"
            + "function isScrolled(el){"
            + "return !!(el&&el.nodeType===1&&el.isConnected&&el.scrollTop>0&&el.scrollHeight>el.clientHeight);"
            + "}"
            + "function report(){"
            + "raf=false;"
            + "scrolled.forEach(function(el){if(!isScrolled(el))scrolled.delete(el);});"
            + "var doc=document.scrollingElement||document.documentElement;"
            + "var docTop=(window.scrollY||(doc?doc.scrollTop:0)||0)>0;"
            + "var val=(docTop||scrolled.size>0)?'1':'0';"
            + "if(val!==last){last=val;try{window.housePhoneScroll.postMessage(val);}catch(e){}}"
            + "}"
            + "function schedule(){if(!raf){raf=true;requestAnimationFrame(report);}}"
            + "document.addEventListener('scroll',function(e){"
            + "var t=e.target;"
            + "if(isScrolled(t))scrolled.add(t);else if(t&&t.nodeType===1)scrolled.delete(t);"
            + "report();"
            + "},{capture:true,passive:true});"
            + "document.addEventListener('touchstart',function(e){"
            + "var el=e.target;"
            + "while(el&&el.nodeType===1){if(isScrolled(el))scrolled.add(el);el=el.parentElement;}"
            + "report();"
            + "},{capture:true,passive:true});"
            + "window.addEventListener('DOMContentLoaded',function(){"
            + "report();"
            + "if(document.body&&typeof MutationObserver!=='undefined'){"
            + "new MutationObserver(schedule).observe(document.body,{childList:true,subtree:true});"
            + "}"
            + "},{once:true});"
            + "report();"
            + "})();";

    private static volatile CapConfig testConfigOverride;
    private HousePhonePlugin housePhone;
    private View rootContainer;
    private SwipeRefreshLayout swipeRefreshLayout;
    private volatile boolean pageHasScrolledContainer = false;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private Runnable refreshCheckRunnable;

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
        installInnerScrollTracker(webView, effectiveConfig);
        installSystemBarInsetsAndPullToRefresh(webView);
        super.load();
    }

    private void installInnerScrollTracker(WebView webView, CapConfig capConfig) {
        if (webView == null || capConfig == null) return;
        boolean requireHttps = (getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) == 0;
        String configuredUrl = capConfig.getServerUrl();
        String normalizedOrigin = HousePhoneGuard.configuredNormalizedOrigin(configuredUrl, requireHttps);
        if (normalizedOrigin == null) return;
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) return;
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return;

        try {
            WebViewCompat.addWebMessageListener(
                webView,
                SCROLL_OBJECT_NAME,
                Collections.singleton(normalizedOrigin),
                (view, message, sourceOrigin, isMainFrame, replyProxy) -> {
                    String callerOrigin = sourceOrigin != null ? sourceOrigin.toString() : null;
                    if (!HousePhoneGuard.isAllowedIngressCaller(isMainFrame, callerOrigin, configuredUrl, requireHttps)) {
                        return;
                    }
                    String data = message.getData();
                    if ("1".equals(data)) {
                        pageHasScrolledContainer = true;
                    } else if ("0".equals(data)) {
                        pageHasScrolledContainer = false;
                    }
                }
            );
            WebViewCompat.addDocumentStartJavaScript(
                webView,
                SCROLL_TRACKER_SCRIPT,
                Collections.singleton(normalizedOrigin)
            );
        } catch (Exception ignored) {
            pageHasScrolledContainer = false;
        }
    }

    private void installSystemBarInsetsAndPullToRefresh(WebView webView) {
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

        // Wrap the WebView in a SwipeRefreshLayout for native pull-to-refresh while keeping
        // R.id.webview intact for BridgeActivity and Capacitor.
        if (parent instanceof SwipeRefreshLayout) {
            swipeRefreshLayout = (SwipeRefreshLayout) parent;
            return;
        }
        int index = parent.indexOfChild(webView);
        ViewGroup.LayoutParams originalParams = webView.getLayoutParams();
        parent.removeView(webView);

        SwipeRefreshLayout refresh = new SwipeRefreshLayout(this);
        refresh.setColorSchemeColors(SPINNER_TEAL, SPINNER_CORAL);
        refresh.setOnChildScrollUpCallback(
            (swipeParent, child) ->
                pageHasScrolledContainer || webView.getScrollY() > 0 || webView.canScrollVertically(-1)
        );
        refresh.setOnRefreshListener(() -> {
            webView.reload();
            scheduleRefreshCompletionCheck(webView, refresh, System.currentTimeMillis() + REFRESH_TIMEOUT_MS);
        });

        refresh.addView(
            webView,
            new ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        );
        parent.addView(refresh, index, originalParams);
        swipeRefreshLayout = refresh;
    }

    private void scheduleRefreshCompletionCheck(WebView webView, SwipeRefreshLayout refresh, long deadlineMs) {
        cancelRefreshCompletionCheck();
        refreshCheckRunnable = new Runnable() {
            @Override
            public void run() {
                if (!refresh.isRefreshing()) {
                    return;
                }
                if (webView.getProgress() >= 100 || System.currentTimeMillis() >= deadlineMs) {
                    refresh.setRefreshing(false);
                    return;
                }
                mainHandler.postDelayed(this, REFRESH_POLL_INTERVAL_MS);
            }
        };
        mainHandler.postDelayed(refreshCheckRunnable, REFRESH_POLL_INITIAL_MS);
    }

    private void cancelRefreshCompletionCheck() {
        if (refreshCheckRunnable != null) {
            mainHandler.removeCallbacks(refreshCheckRunnable);
            refreshCheckRunnable = null;
        }
    }

    private void applySystemBarAppearance(Configuration configuration) {
        boolean isNight =
            (configuration.uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
        if (rootContainer != null) {
            rootContainer.setBackgroundColor(isNight ? DARK_BAR_BACKGROUND : LIGHT_BAR_BACKGROUND);
        }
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
        cancelRefreshCompletionCheck();
        if (housePhone != null) {
            housePhone.onDestroy();
            housePhone = null;
        }
        super.onDestroy();
    }

    @VisibleForTesting
    SwipeRefreshLayout getSwipeRefreshLayoutForTesting() {
        return swipeRefreshLayout;
    }

    @VisibleForTesting
    boolean hasScrolledInnerContainerForTesting() {
        return pageHasScrolledContainer;
    }
}
