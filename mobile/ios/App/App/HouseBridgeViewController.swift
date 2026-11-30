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
        if ingressInstalled {
            webView?.configuration.userContentController.removeScriptMessageHandler(
                forName: Self.ingressName,
                contentWorld: .page
            )
        }
    }
}
