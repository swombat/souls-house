import Capacitor
import UIKit
import WebKit

/// Weak trampoline so WKUserContentController does not retain HousePhonePlugin.
private final class WeakHousePhoneIngressHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var target: HousePhonePlugin?

    init(target: HousePhonePlugin) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard let target = target else {
            replyHandler(nil, "Bridge unavailable")
            return
        }
        target.handleIngressMessage(message, replyHandler: replyHandler)
    }
}

/// Subclasses CAPBridgeViewController to install the verified top-frame-only
/// "housePhoneIngress" WKScriptMessageHandlerWithReply. HousePhone is intentionally
/// NOT registered on Capacitor's shared bridge because Capacitor's WebViewDelegationHandler
/// dispatches script messages without checking WKFrameInfo.
class HouseBridgeViewController: CAPBridgeViewController {
    private static let ingressName = "housePhoneIngress"
    private static let lastPathDefaultsKey = "house.souls.app.last_navigation_path"
    private var housePhone: HousePhonePlugin?
    private var ingressInstalled = false
    private var configuredNormalizedOrigin: String?
    private var requireHTTPSOrigin = true
    private var urlObservation: NSKeyValueObservation?
    private var loadingObservation: NSKeyValueObservation?
    private var pendingRestoreURL: String?

    override open func capacitorDidLoad() {
        #if DEBUG
        let requireHTTPS = false
        #else
        let requireHTTPS = true
        #endif

        guard let webView = self.webView,
              let configuredURL = bridge?.config.serverURL.absoluteString,
              let parsed = HousePhoneOriginPolicy.parseOrigin(configuredURL, requireHTTPS: requireHTTPS) else {
            // Fail closed: keep HousePhone unavailable if native server.url is missing/invalid.
            return
        }

        let controller = HousePhonePlugin(
            viewController: self,
            configuredOrigin: parsed.normalized,
            configuredURL: configuredURL,
            requireHTTPS: requireHTTPS,
            onSignOut: { [weak self] in
                self?.clearSavedNavigationPath()
            }
        )
        let trampoline = WeakHousePhoneIngressHandler(target: controller)
        webView.configuration.userContentController.addScriptMessageHandler(
            trampoline,
            contentWorld: .page,
            name: Self.ingressName
        )
        configuredNormalizedOrigin = parsed.normalized
        requireHTTPSOrigin = requireHTTPS
        housePhone = controller
        ingressInstalled = true
    }

    override open func viewDidLoad() {
        super.viewDidLoad()
        installSafeAreaContainer()
        installNavigationSupport()
    }

    private func installNavigationSupport() {
        guard let webView = self.webView else { return }
        // Native Safari-style edge-swipe back and forward navigation.
        webView.allowsBackForwardNavigationGestures = true

        guard let origin = configuredNormalizedOrigin else { return }
        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] _, change in
            guard let self = self, let newURL = change.newValue ?? nil else { return }
            self.recordNavigationURL(newURL.absoluteString)
        }
        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] webView, change in
            guard let self = self, change.newValue == false else { return }
            self.injectOfflineRetryTargetIfNeeded(webView: webView)
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )

        let savedPath = UserDefaults.standard.string(forKey: Self.lastPathDefaultsKey)
        if let restored = HouseNavigationPolicy.buildRestoredURL(
            configuredOrigin: origin,
            savedPath: savedPath,
            requireHTTPS: requireHTTPSOrigin
        ) {
            pendingRestoreURL = restored.absoluteString
            webView.stopLoading()
            webView.load(URLRequest(url: restored))
        }
    }

    @objc private func handleDidEnterBackground() {
        if let currentURL = webView?.url?.absoluteString {
            recordNavigationURL(currentURL)
        }
    }

    private func recordNavigationURL(_ urlString: String) {
        guard let origin = configuredNormalizedOrigin else { return }
        if let pending = pendingRestoreURL {
            if urlString == pending {
                pendingRestoreURL = nil
            } else if urlString == origin || urlString == origin + "/" {
                // Ignore the cancelled initial root load while restoring the saved route.
                return
            } else {
                pendingRestoreURL = nil
            }
        }
        if let persistable = HouseNavigationPolicy.normalizePersistablePath(
            urlString: urlString,
            configuredOrigin: origin,
            requireHTTPS: requireHTTPSOrigin
        ) {
            UserDefaults.standard.set(persistable, forKey: Self.lastPathDefaultsKey)
        } else if urlString == origin || urlString == origin + "/" {
            clearSavedNavigationPath()
        }
    }

    private func clearSavedNavigationPath() {
        pendingRestoreURL = nil
        UserDefaults.standard.removeObject(forKey: Self.lastPathDefaultsKey)
    }

    private func injectOfflineRetryTargetIfNeeded(webView: WKWebView) {
        guard let origin = configuredNormalizedOrigin,
              let currentURL = webView.url?.absoluteString,
              let errorURL = bridge?.config.errorPathURL?.absoluteString,
              HouseNavigationPolicy.isErrorPageURL(candidateURL: currentURL, errorURL: errorURL) else {
            return
        }
        let savedPath = UserDefaults.standard.string(forKey: Self.lastPathDefaultsKey)
        guard let retryURL = HouseNavigationPolicy.chooseOfflineRetryURL(
            configuredOrigin: origin,
            failedURL: nil,
            savedPath: savedPath,
            requireHTTPS: requireHTTPSOrigin
        ), let script = HouseNavigationPolicy.retryScript(retryURL: retryURL) else {
            return
        }
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func installSafeAreaContainer() {
        guard let webView = self.webView, self.view === webView else {
            return
        }

        // Constrain WKWebView strictly inside safeAreaLayoutGuide so fixed/sticky headers
        // and chat composers never sit under the status bar, Dynamic Island, or home indicator.
        let container = UIView(frame: webView.frame)
        container.backgroundColor = .systemBackground
        self.view = container

        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        container.addSubview(webView)

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.safeAreaLayoutGuide.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.trailingAnchor),
        ])
    }

    deinit {
        urlObservation?.invalidate()
        loadingObservation?.invalidate()
        NotificationCenter.default.removeObserver(self)
        if ingressInstalled {
            webView?.configuration.userContentController.removeScriptMessageHandler(
                forName: Self.ingressName,
                contentWorld: .page
            )
        }
    }
}
