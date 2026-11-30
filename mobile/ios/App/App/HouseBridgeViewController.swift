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
    private var housePhone: HousePhonePlugin?
    private var ingressInstalled = false
    private var refreshControl: UIRefreshControl?
    private var loadingObservation: NSKeyValueObservation?
    private var refreshTimeoutWorkItem: DispatchWorkItem?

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
            requireHTTPS: requireHTTPS
        )
        let trampoline = WeakHousePhoneIngressHandler(target: controller)
        webView.configuration.userContentController.addScriptMessageHandler(
            trampoline,
            contentWorld: .page,
            name: Self.ingressName
        )
        housePhone = controller
        ingressInstalled = true
    }

    override open func viewDidLoad() {
        super.viewDidLoad()
        installSafeAreaContainer()
        installPullToRefresh()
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

    private func installPullToRefresh() {
        guard let webView = self.webView else {
            return
        }

        let control = UIRefreshControl()
        control.tintColor = UIColor(red: 0x30 / 255.0, green: 0x7C / 255.0, blue: 0x85 / 255.0, alpha: 1.0)
        control.addTarget(self, action: #selector(handlePullToRefresh(_:)), for: .valueChanged)
        webView.scrollView.bounces = true
        webView.scrollView.alwaysBounceVertical = true
        webView.scrollView.refreshControl = control
        self.refreshControl = control

        self.loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] _, change in
            guard change.newValue == false else { return }
            DispatchQueue.main.async {
                self?.finishPullToRefresh()
            }
        }
    }

    @objc private func handlePullToRefresh(_ sender: UIRefreshControl) {
        refreshTimeoutWorkItem?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            self?.finishPullToRefresh()
        }
        refreshTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: timeout)
        webView?.reload()
    }

    private func finishPullToRefresh() {
        refreshTimeoutWorkItem?.cancel()
        refreshTimeoutWorkItem = nil
        if let control = refreshControl, control.isRefreshing {
            control.endRefreshing()
        }
    }

    deinit {
        refreshTimeoutWorkItem?.cancel()
        loadingObservation?.invalidate()
        if ingressInstalled {
            webView?.configuration.userContentController.removeScriptMessageHandler(
                forName: Self.ingressName,
                contentWorld: .page
            )
        }
    }
}
