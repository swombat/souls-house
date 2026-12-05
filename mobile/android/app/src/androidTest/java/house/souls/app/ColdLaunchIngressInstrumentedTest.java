package house.souls.app;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertTrue;

import android.content.Context;
import android.os.Build;
import android.view.View;
import android.webkit.WebView;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.lifecycle.Lifecycle;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import com.getcapacitor.CapConfig;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import org.json.JSONObject;
import org.json.JSONTokener;
import org.junit.After;
import org.junit.Test;
import org.junit.runner.RunWith;

/**
 * Cold-launch WebView smoke test verifying that MainActivity registers the verified
 * WebViewCompat.WebMessageListener ("housePhoneIngress") BEFORE Capacitor starts the
 * initial navigation:
 * - Trusted top-level frame sees window.housePhoneIngress on first load (no manual refresh)
 *   and successfully calls getInstallationInfo.
 * - Same-origin iframe cannot invoke HousePhone (fail-closed isMainFrame check).
 */
@RunWith(AndroidJUnit4.class)
public class ColdLaunchIngressInstrumentedTest {
    private ServerSocket serverSocket;
    private ExecutorService serverPool;
    private final AtomicBoolean running = new AtomicBoolean(false);

    @After
    public void tearDown() throws Exception {
        MainActivity.setTestConfigOverride(null);
        running.set(false);
        if (serverSocket != null) {
            serverSocket.close();
        }
        if (serverPool != null) {
            serverPool.shutdownNow();
        }
    }

    @Test
    public void coldLaunchExposesIngressToTopFrameAndRejectsSubframeWithoutRefresh() throws Exception {
        CountDownLatch reportLatch = new CountDownLatch(1);
        AtomicReference<String> reportBody = new AtomicReference<>();

        serverSocket = new ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"));
        int port = serverSocket.getLocalPort();
        running.set(true);
        serverPool = Executors.newCachedThreadPool();
        serverPool.submit(() -> acceptLoop(reportBody, reportLatch));

        Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        CapConfig defaultConfig = CapConfig.loadDefault(context);
        assertFalse(
            "Bundled Android Capacitor config must keep captureInput disabled for normal IME/autocorrect",
            defaultConfig.isInputCaptured()
        );
        CapConfig testConfig = new CapConfig.Builder(context)
            .setServerUrl("http://127.0.0.1:" + port)
            .create();
        MainActivity.setTestConfigOverride(testConfig);

        try (ActivityScenario<MainActivity> scenario = ActivityScenario.launch(MainActivity.class)) {
            assertTrue(
                "Cold-launch page did not report back within 25s",
                reportLatch.await(25, TimeUnit.SECONDS)
            );
            scenario.onActivity(activity -> {
                WebView webView = activity.findViewById(com.getcapacitor.android.R.id.webview);
                assertNotNull("Expected Capacitor WebView", webView);
                if (Build.VERSION.SDK_INT >= 35) {
                    WindowInsetsCompat rootInsets = ViewCompat.getRootWindowInsets(activity.getWindow().getDecorView());
                    if (rootInsets != null) {
                        Insets bars = rootInsets.getInsets(
                            WindowInsetsCompat.Type.systemBars() | WindowInsetsCompat.Type.displayCutout()
                        );
                        int[] loc = new int[2];
                        webView.getLocationOnScreen(loc);
                        assertTrue(
                            "WebView top (" + loc[1] + ") must be inset below top system bar (" + bars.top + ")",
                            loc[1] >= bars.top
                        );
                        View container = (View) webView.getParent();
                        assertTrue(
                            "Root container top padding (" + container.getPaddingTop() + ") must cover top inset (" + bars.top + ")",
                            container.getPaddingTop() >= bars.top
                        );
                    }
                }
            });
        }

        String raw = reportBody.get();
        assertNotNull("Report payload missing", raw);
        JSONObject report = new JSONObject(raw);

        assertTrue("window.housePhoneIngress must be injected on cold launch without refresh", report.optBoolean("hasIngress"));

        JSONObject topReply = report.optJSONObject("topReply");
        assertNotNull("topReply missing: " + raw, topReply);
        assertEquals("cold-1", topReply.optString("id"));
        assertTrue("Expected top-frame getInstallationInfo to succeed: " + topReply, topReply.optBoolean("ok"));
        JSONObject data = topReply.optJSONObject("data");
        assertNotNull("data missing: " + topReply, data);
        assertEquals("android", data.optString("platform"));
        assertTrue(
            "Expected 64-char hex installationDigest",
            data.optString("installationDigest").matches("^[0-9a-f]{64}$")
        );

        JSONObject subframeReply = report.optJSONObject("subframeReply");
        assertNotNull("subframeReply missing: " + raw, subframeReply);
        assertFalse("Same-origin iframe must be rejected: " + subframeReply, subframeReply.optBoolean("ok"));
    }

    @Test
    public void offlineRetryStaysInAppThroughSecondFailureAndRecoversWhenHouseComesOnline() throws Exception {
        int port;
        try (ServerSocket probe = new ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))) {
            port = probe.getLocalPort();
        }
        String expectedRetryUrl = "http://127.0.0.1:" + port + "/";

        Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        context.getSharedPreferences("house_phone_nav_v1", Context.MODE_PRIVATE).edit().clear().commit();
        CapConfig testConfig = new CapConfig.Builder(context)
            .setServerUrl("http://127.0.0.1:" + port)
            .setAllowNavigation(new String[] { "127.0.0.1" })
            .setErrorPath("offline.html")
            .create();
        MainActivity.setTestConfigOverride(testConfig);

        CountDownLatch recoveredLatch = new CountDownLatch(1);
        AtomicReference<String> recoveredBody = new AtomicReference<>();

        try (ActivityScenario<MainActivity> scenario = ActivityScenario.launch(MainActivity.class)) {
            JSONObject firstOffline = waitForOfflineReady(scenario, expectedRetryUrl, false, 25_000L);
            assertEquals(expectedRetryUrl, firstOffline.optString("retryUrl"));
            assertFalse("Retry button must be enabled once native supplies the configured house URL", firstOffline.optBoolean("disabled"));
            assertEquals(
                "App must remain in foreground on offline page (not hand off to Chrome)",
                Lifecycle.State.RESUMED,
                scenario.getState()
            );

            // Mark this offline document instance, then tap Try again while the house is still unreachable.
            evalJs(
                scenario,
                "window.__testOfflineGen = 1; document.getElementById('retry-button').click(); 'clicked';"
            );

            JSONObject secondOffline = waitForOfflineReady(scenario, expectedRetryUrl, true, 25_000L);
            assertEquals(expectedRetryUrl, secondOffline.optString("retryUrl"));
            assertFalse("Retry button must be re-enabled after failed retry reloads offline page", secondOffline.optBoolean("disabled"));
            assertEquals(
                "App must remain in foreground after a second failed retry (not hand off to Chrome)",
                Lifecycle.State.RESUMED,
                scenario.getState()
            );

            // Bring the configured test house back online on the exact same port.
            serverSocket = new ServerSocket();
            serverSocket.setReuseAddress(true);
            serverSocket.bind(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 8);
            running.set(true);
            serverPool = Executors.newCachedThreadPool();
            serverPool.submit(() -> acceptRecoveryLoop(recoveredBody, recoveredLatch));

            evalJs(scenario, "document.getElementById('retry-button').click(); 'clicked';");

            assertTrue(
                "Configured house did not receive recovered load within 25s after tapping Try again",
                recoveredLatch.await(25, TimeUnit.SECONDS)
            );
            assertEquals(
                "App must remain in foreground after recovery (not open Chrome)",
                Lifecycle.State.RESUMED,
                scenario.getState()
            );

            AtomicReference<String> finalWebViewUrl = new AtomicReference<>();
            scenario.onActivity(activity -> {
                WebView webView = activity.findViewById(com.getcapacitor.android.R.id.webview);
                if (webView != null) {
                    finalWebViewUrl.set(webView.getUrl());
                }
            });
            assertEquals(expectedRetryUrl, finalWebViewUrl.get());
        }

        String rawRecovered = recoveredBody.get();
        assertNotNull("Recovered report payload missing", rawRecovered);
        JSONObject recovered = new JSONObject(rawRecovered);
        assertEquals(expectedRetryUrl, recovered.optString("href"));
    }

    private JSONObject waitForOfflineReady(
        ActivityScenario<MainActivity> scenario,
        String expectedRetryUrl,
        boolean requireFreshGen,
        long timeoutMs
    ) throws Exception {
        long deadline = System.currentTimeMillis() + timeoutMs;
        JSONObject last = null;
        while (System.currentTimeMillis() < deadline) {
            JSONObject state = evalJson(
                scenario,
                "(function(){ var b = document.getElementById('retry-button');"
                    + " return { href: String(window.location.href || ''),"
                    + " disabled: b ? !!b.disabled : true,"
                    + " retryUrl: String(window.__SOULS_RETRY_URL__ || ''),"
                    + " hasGen: window.__testOfflineGen === 1 }; })()"
            );
            if (state != null) {
                last = state;
                String href = state.optString("href");
                boolean disabled = state.optBoolean("disabled", true);
                String retryUrl = state.optString("retryUrl");
                boolean hasGen = state.optBoolean("hasGen", false);
                if (href.endsWith("/offline.html")
                    && !disabled
                    && expectedRetryUrl.equals(retryUrl)
                    && (!requireFreshGen || !hasGen)) {
                    return state;
                }
            }
            Thread.sleep(250);
        }
        throw new AssertionError("Timed out waiting for offline.html ready state. Last state: " + last);
    }

    private JSONObject evalJson(ActivityScenario<MainActivity> scenario, String expression) throws Exception {
        String raw = evalJs(scenario, expression);
        if (raw == null || "null".equals(raw) || raw.isEmpty()) return null;
        Object parsed = new JSONTokener(raw).nextValue();
        if (parsed instanceof JSONObject) {
            return (JSONObject) parsed;
        }
        if (parsed instanceof String) {
            String str = (String) parsed;
            if (str.startsWith("{")) {
                return new JSONObject(str);
            }
        }
        return null;
    }

    private String evalJs(ActivityScenario<MainActivity> scenario, String script) throws Exception {
        CountDownLatch latch = new CountDownLatch(1);
        AtomicReference<String> result = new AtomicReference<>();
        scenario.onActivity(activity -> {
            WebView webView = activity.findViewById(com.getcapacitor.android.R.id.webview);
            if (webView == null) {
                latch.countDown();
                return;
            }
            webView.evaluateJavascript(script, value -> {
                result.set(value);
                latch.countDown();
            });
        });
        latch.await(5, TimeUnit.SECONDS);
        return result.get();
    }

    private void acceptRecoveryLoop(AtomicReference<String> recoveredBody, CountDownLatch recoveredLatch) {
        while (running.get()) {
            try {
                Socket client = serverSocket.accept();
                serverPool.submit(() -> handleRecoveryConnection(client, recoveredBody, recoveredLatch));
            } catch (Exception ignored) {
                if (!running.get()) break;
            }
        }
    }

    private void handleRecoveryConnection(
        Socket socket,
        AtomicReference<String> recoveredBody,
        CountDownLatch recoveredLatch
    ) {
        try (Socket s = socket) {
            s.setSoTimeout(5000);
            BufferedReader reader = new BufferedReader(new InputStreamReader(s.getInputStream(), StandardCharsets.UTF_8));
            String requestLine = reader.readLine();
            if (requestLine == null) return;
            String[] parts = requestLine.split(" ");
            String method = parts.length > 0 ? parts[0] : "GET";
            String path = parts.length > 1 ? parts[1] : "/";

            int contentLength = 0;
            String line;
            while ((line = reader.readLine()) != null && !line.isEmpty()) {
                String lower = line.toLowerCase();
                if (lower.startsWith("content-length:")) {
                    contentLength = Integer.parseInt(line.substring("content-length:".length()).trim());
                }
            }

            String body = "";
            if (contentLength > 0) {
                char[] buf = new char[contentLength];
                int read = 0;
                while (read < contentLength) {
                    int n = reader.read(buf, read, contentLength - read);
                    if (n < 0) break;
                    read += n;
                }
                body = new String(buf, 0, read);
            }

            if ("POST".equals(method) && "/recovered".equals(path)) {
                recoveredBody.set(body);
                recoveredLatch.countDown();
                writeResponse(s.getOutputStream(), "200 OK", "application/json", "{\"ok\":true}");
            } else {
                String html = "<!doctype html><html><head><title>HOUSE_RECOVERED</title></head><body><script>"
                    + "fetch('/recovered', { method: 'POST', headers: { 'Content-Type': 'application/json' },"
                    + " body: JSON.stringify({ href: window.location.href }) });"
                    + "</script></body></html>";
                writeResponse(s.getOutputStream(), "200 OK", "text/html; charset=utf-8", html);
            }
        } catch (Exception ignored) {
        }
    }

    private void acceptLoop(AtomicReference<String> reportBody, CountDownLatch reportLatch) {
        while (running.get()) {
            try {
                Socket client = serverSocket.accept();
                serverPool.submit(() -> handleConnection(client, reportBody, reportLatch));
            } catch (Exception ignored) {
                if (!running.get()) break;
            }
        }
    }

    private void handleConnection(Socket socket, AtomicReference<String> reportBody, CountDownLatch reportLatch) {
        try (Socket s = socket) {
            s.setSoTimeout(5000);
            BufferedReader reader = new BufferedReader(new InputStreamReader(s.getInputStream(), StandardCharsets.UTF_8));
            String requestLine = reader.readLine();
            if (requestLine == null) return;
            String[] parts = requestLine.split(" ");
            String method = parts.length > 0 ? parts[0] : "GET";
            String path = parts.length > 1 ? parts[1] : "/";

            int contentLength = 0;
            String line;
            while ((line = reader.readLine()) != null && !line.isEmpty()) {
                String lower = line.toLowerCase();
                if (lower.startsWith("content-length:")) {
                    contentLength = Integer.parseInt(line.substring("content-length:".length()).trim());
                }
            }

            String body = "";
            if (contentLength > 0) {
                char[] buf = new char[contentLength];
                int read = 0;
                while (read < contentLength) {
                    int n = reader.read(buf, read, contentLength - read);
                    if (n < 0) break;
                    read += n;
                }
                body = new String(buf, 0, read);
            }

            if ("POST".equals(method) && "/report".equals(path)) {
                reportBody.set(body);
                reportLatch.countDown();
                writeResponse(s.getOutputStream(), "200 OK", "application/json", "{\"ok\":true}");
            } else if ("/iframe".equals(path)) {
                writeResponse(s.getOutputStream(), "200 OK", "text/html; charset=utf-8", iframeHtml());
            } else {
                writeResponse(s.getOutputStream(), "200 OK", "text/html; charset=utf-8", topHtml());
            }
        } catch (Exception ignored) {
        }
    }

    private static void writeResponse(OutputStream out, String status, String contentType, String body) throws Exception {
        byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
        String headers = "HTTP/1.1 " + status + "\r\n"
            + "Content-Type: " + contentType + "\r\n"
            + "Content-Length: " + bytes.length + "\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n";
        out.write(headers.getBytes(StandardCharsets.UTF_8));
        out.write(bytes);
        out.flush();
    }

    private static String topHtml() {
        return "<!doctype html><html><body><script>"
            + "(async function() {"
            + "  const hasIngress = !!(window.housePhoneIngress && typeof window.housePhoneIngress.postMessage === 'function');"
            + "  let topReply = null;"
            + "  if (hasIngress) {"
            + "    topReply = await new Promise((resolve) => {"
            + "      window.housePhoneIngress.onmessage = (event) => {"
            + "        try { resolve(JSON.parse(event.data)); } catch (e) { resolve({ ok: false, error: 'parse' }); }"
            + "      };"
            + "      window.housePhoneIngress.postMessage(JSON.stringify({ id: 'cold-1', method: 'getInstallationInfo', params: {} }));"
            + "    });"
            + "  }"
            + "  const subframeReply = await new Promise((resolve) => {"
            + "    window.addEventListener('message', (ev) => resolve(ev.data), { once: true });"
            + "    const frame = document.createElement('iframe');"
            + "    frame.src = '/iframe';"
            + "    document.body.appendChild(frame);"
            + "  });"
            + "  await fetch('/report', {"
            + "    method: 'POST',"
            + "    headers: { 'Content-Type': 'application/json' },"
            + "    body: JSON.stringify({ hasIngress, topReply, subframeReply })"
            + "  });"
            + "})();"
            + "</script></body></html>";
    }

    private static String iframeHtml() {
        return "<!doctype html><html><body><script>"
            + "(function() {"
            + "  if (!(window.housePhoneIngress && typeof window.housePhoneIngress.postMessage === 'function')) {"
            + "    window.parent.postMessage({ ok: false, error: 'not_injected' }, '*');"
            + "    return;"
            + "  }"
            + "  window.housePhoneIngress.onmessage = (event) => {"
            + "    try { window.parent.postMessage(JSON.parse(event.data), '*'); }"
            + "    catch (e) { window.parent.postMessage({ ok: false, error: 'parse' }, '*'); }"
            + "  };"
            + "  window.housePhoneIngress.postMessage(JSON.stringify({ id: 'sub-1', method: 'getInstallationInfo', params: {} }));"
            + "})();"
            + "</script></body></html>";
    }
}
