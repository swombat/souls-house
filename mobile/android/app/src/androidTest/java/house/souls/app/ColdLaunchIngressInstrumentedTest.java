package house.souls.app;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertTrue;
import static androidx.test.espresso.Espresso.onView;
import static androidx.test.espresso.matcher.ViewMatchers.isAssignableFrom;

import android.content.Context;
import android.os.Build;
import android.view.View;
import android.webkit.WebView;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.swiperefreshlayout.widget.SwipeRefreshLayout;
import androidx.test.core.app.ActivityScenario;
import androidx.test.espresso.action.CoordinatesProvider;
import androidx.test.espresso.action.GeneralSwipeAction;
import androidx.test.espresso.action.Press;
import androidx.test.espresso.action.Swipe;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import com.getcapacitor.CapConfig;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.json.JSONObject;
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
                SwipeRefreshLayout refresh = activity.getSwipeRefreshLayoutForTesting();
                assertNotNull("Expected SwipeRefreshLayout for pull-to-refresh", refresh);
                assertNotNull("Expected Capacitor WebView", webView);
                assertEquals("WebView should be wrapped by SwipeRefreshLayout", refresh, webView.getParent());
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
                        View container = (View) refresh.getParent();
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
    public void pullDownAtTopReloadsPage() throws Exception {
        AtomicInteger loadCount = new AtomicInteger(0);
        CountDownLatch firstLoadLatch = new CountDownLatch(1);
        CountDownLatch reloadLatch = new CountDownLatch(2);

        startCustomServer((method, path, body, out) -> {
            if ("/".equals(path)) {
                int n = loadCount.incrementAndGet();
                firstLoadLatch.countDown();
                reloadLatch.countDown();
                writeResponse(
                    out,
                    "200 OK",
                    "text/html; charset=utf-8",
                    "<!doctype html><html><body style='margin:0;height:100vh'>load-" + n + "</body></html>"
                );
            } else {
                writeResponse(out, "404 Not Found", "text/plain", "not found");
            }
        });

        try (ActivityScenario<MainActivity> scenario = launchWithServer()) {
            assertTrue("Initial page did not load", firstLoadLatch.await(20, TimeUnit.SECONDS));
            // Wait briefly for WebView initial paint to settle before swiping
            Thread.sleep(600);
            performDownwardDrag();
            assertTrue(
                "Deliberate pull-to-refresh at scroll top should reload the page (loads=" + loadCount.get() + ")",
                reloadLatch.await(15, TimeUnit.SECONDS)
            );
            assertTrue("Expected at least 2 loads after pull-to-refresh", loadCount.get() >= 2);
        }
    }

    @Test
    public void dragDownInsideScrolledInnerContainerScrollsWithoutReloading() throws Exception {
        AtomicInteger loadCount = new AtomicInteger(0);
        CountDownLatch readyLatch = new CountDownLatch(1);

        String html = "<!doctype html><html><head><style>"
            + "html,body{margin:0;height:100%;overflow:hidden;}"
            + "#messages{height:100vh;overflow-y:auto;-webkit-overflow-scrolling:touch;}"
            + "#spacer{height:4000px;background:linear-gradient(#eee,#ccc);}"
            + "</style></head><body>"
            + "<div id='messages'><div id='spacer'></div></div>"
            + "<script>"
            + "const el = document.getElementById('messages');"
            + "el.scrollTop = 1500;"
            + "el.dispatchEvent(new Event('scroll'));"
            + "fetch('/ready',{method:'POST'});"
            + "</script></body></html>";

        startCustomServer((method, path, body, out) -> {
            if ("/".equals(path)) {
                loadCount.incrementAndGet();
                writeResponse(out, "200 OK", "text/html; charset=utf-8", html);
            } else if ("POST".equals(method) && "/ready".equals(path)) {
                readyLatch.countDown();
                writeResponse(out, "200 OK", "application/json", "{\"ok\":true}");
            } else {
                writeResponse(out, "404 Not Found", "text/plain", "not found");
            }
        });

        try (ActivityScenario<MainActivity> scenario = launchWithServer()) {
            assertTrue("Scrolled chat page did not load", readyLatch.await(20, TimeUnit.SECONDS));

            // Wait until native side observes the scrolled inner container
            long deadline = System.currentTimeMillis() + 5000;
            AtomicBoolean nativeSawScroll = new AtomicBoolean(false);
            while (System.currentTimeMillis() < deadline && !nativeSawScroll.get()) {
                scenario.onActivity(a -> nativeSawScroll.set(a.hasScrolledInnerContainerForTesting()));
                if (!nativeSawScroll.get()) Thread.sleep(100);
            }
            assertTrue("MainActivity should observe scrolled inner container before drag", nativeSawScroll.get());

            performDownwardDrag();
            Thread.sleep(1500);

            assertEquals("Dragging down inside scrolled inner container must NOT reload the page", 1, loadCount.get());

            CountDownLatch evalLatch = new CountDownLatch(1);
            AtomicReference<String> scrollTopValue = new AtomicReference<>("");
            scenario.onActivity(activity -> {
                SwipeRefreshLayout refresh = activity.getSwipeRefreshLayoutForTesting();
                assertNotNull(refresh);
                assertFalse("SwipeRefreshLayout must not be refreshing", refresh.isRefreshing());
                WebView webView = activity.findViewById(com.getcapacitor.android.R.id.webview);
                webView.evaluateJavascript("document.getElementById('messages').scrollTop", value -> {
                    scrollTopValue.set(value);
                    evalLatch.countDown();
                });
            });
            assertTrue("Timed out reading inner scrollTop", evalLatch.await(5, TimeUnit.SECONDS));
            double finalScrollTop = Double.parseDouble(scrollTopValue.get());
            assertTrue(
                "Dragging down should scroll inner container toward older messages (expected < 1500, got " + finalScrollTop + ")",
                finalScrollTop < 1500.0
            );
        }
    }

    private interface TestHttpHandler {
        void handle(String method, String path, String body, OutputStream out) throws Exception;
    }

    private void startCustomServer(TestHttpHandler handler) throws Exception {
        serverSocket = new ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"));
        running.set(true);
        serverPool = Executors.newCachedThreadPool();
        serverPool.submit(() -> {
            while (running.get()) {
                try {
                    Socket client = serverSocket.accept();
                    serverPool.submit(() -> handleCustomConnection(client, handler));
                } catch (Exception ignored) {
                    if (!running.get()) break;
                }
            }
        });
    }

    private ActivityScenario<MainActivity> launchWithServer() {
        Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        CapConfig testConfig = new CapConfig.Builder(context)
            .setServerUrl("http://127.0.0.1:" + serverSocket.getLocalPort())
            .create();
        MainActivity.setTestConfigOverride(testConfig);
        return ActivityScenario.launch(MainActivity.class);
    }

    private static void performDownwardDrag() {
        CoordinatesProvider start = view -> {
            int[] loc = new int[2];
            view.getLocationOnScreen(loc);
            return new float[] { loc[0] + view.getWidth() * 0.5f, loc[1] + view.getHeight() * 0.25f };
        };
        CoordinatesProvider end = view -> {
            int[] loc = new int[2];
            view.getLocationOnScreen(loc);
            return new float[] { loc[0] + view.getWidth() * 0.5f, loc[1] + view.getHeight() * 0.80f };
        };
        onView(isAssignableFrom(SwipeRefreshLayout.class))
            .perform(new GeneralSwipeAction(Swipe.SLOW, start, end, Press.FINGER));
    }

    private void handleCustomConnection(Socket socket, TestHttpHandler handler) {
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
                if (line.toLowerCase().startsWith("content-length:")) {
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
            handler.handle(method, path, body, s.getOutputStream());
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
