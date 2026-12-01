import Foundation
import UIKit
import WebKit

/// Exact origin & caller-frame policy (isMainFrame, scheme, host, effective port;
/// HTTPS mandatory in release builds).
enum HousePhoneOriginPolicy {
    struct ParsedOrigin: Equatable {
        let scheme: String
        let host: String
        let effectivePort: Int
        let normalized: String
    }

    static func parseOrigin(_ rawURL: String?, requireHTTPS: Bool) -> ParsedOrigin? {
        guard let raw = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(),
              !host.isEmpty,
              comps.user == nil,
              comps.password == nil else {
            return nil
        }
        if requireHTTPS {
            guard scheme == "https" else { return nil }
        } else {
            guard scheme == "https" || scheme == "http" else { return nil }
        }
        let defaultPort = (scheme == "https") ? 443 : 80
        let effectivePort = comps.port ?? defaultPort
        guard (1...65535).contains(effectivePort) else { return nil }
        let normalized = (effectivePort == defaultPort)
            ? "\(scheme)://\(host)"
            : "\(scheme)://\(host):\(effectivePort)"
        return ParsedOrigin(scheme: scheme, host: host, effectivePort: effectivePort, normalized: normalized)
    }

    static func isAllowedDocumentURL(_ currentURL: URL?, configuredURL: String?, requireHTTPS: Bool) -> Bool {
        guard let allowed = parseOrigin(configuredURL, requireHTTPS: requireHTTPS),
              let current = parseOrigin(currentURL?.absoluteString, requireHTTPS: requireHTTPS) else {
            return false
        }
        return allowed.scheme == current.scheme
            && allowed.host == current.host
            && allowed.effectivePort == current.effectivePort
    }

    /// Verifies the calling WKFrameInfo at native message ingress before any
    /// HousePhone method is invoked.
    static func isAllowedCallerFrame(
        isMainFrame: Bool,
        securityOriginProtocol: String,
        securityOriginHost: String,
        securityOriginPort: Int,
        frameURL: URL?,
        configuredURL: String?,
        requireHTTPS: Bool
    ) -> Bool {
        guard isMainFrame,
              let allowed = parseOrigin(configuredURL, requireHTTPS: requireHTTPS) else {
            return false
        }
        let callerScheme = securityOriginProtocol.lowercased()
        let callerHost = securityOriginHost.lowercased()
        if requireHTTPS && callerScheme != "https" { return false }
        let defaultPort = (callerScheme == "https") ? 443 : 80
        let callerPort = (securityOriginPort == 0) ? defaultPort : securityOriginPort
        guard callerScheme == allowed.scheme,
              callerHost == allowed.host,
              callerPort == allowed.effectivePort else {
            return false
        }
        return isAllowedDocumentURL(frameURL, configuredURL: configuredURL, requireHTTPS: requireHTTPS)
    }
}

/// Request-bound capture session coordinator preventing stale camera completions
/// from binding to a replacement request or clearing newer UI.
final class HousePhonePromptCoordinator {
    struct CaptureSession: Equatable {
        let requestId: String
        let token: Int
    }

    private(set) var activePrompt: PhotoRequestPrompt?
    private var activeToken: Int = 0

    func isSameActivePrompt(_ requestId: String) -> Bool {
        activePrompt?.requestId == requestId
    }

    @discardableResult
    func activate(_ prompt: PhotoRequestPrompt) -> Int {
        activePrompt = prompt
        activeToken += 1
        return activeToken
    }

    func cancel(_ requestId: String) -> Bool {
        guard let current = activePrompt else { return false }
        if requestId.isEmpty || current.requestId == requestId {
            activePrompt = nil
            activeToken += 1
            return true
        }
        return false
    }

    func clearAll() {
        activePrompt = nil
        activeToken += 1
    }

    func beginCapture(requestId: String, now: Date = Date()) -> CaptureSession? {
        guard let current = activePrompt, current.requestId == requestId else { return nil }
        if current.isExpired(at: now) {
            activePrompt = nil
            activeToken += 1
            return nil
        }
        activeToken += 1
        return CaptureSession(requestId: requestId, token: activeToken)
    }

    func validateSession(_ session: CaptureSession?, now: Date = Date()) -> PhotoRequestPrompt? {
        guard let session = session,
              let current = activePrompt,
              activeToken == session.token,
              current.requestId == session.requestId else {
            return nil
        }
        if current.isExpired(at: now) {
            activePrompt = nil
            activeToken += 1
            return nil
        }
        return current
    }

    func canSend(session: CaptureSession?, previewDecoded: Bool, now: Date = Date()) -> Bool {
        guard previewDecoded else { return false }
        return validateSession(session, now: now) != nil
    }

    @discardableResult
    func clearIfMatches(requestId: String, token: Int) -> Bool {
        guard let current = activePrompt, current.requestId == requestId, activeToken == token else {
            return false
        }
        activePrompt = nil
        activeToken += 1
        return true
    }
}

/// Native preview modal that renders the actual captured JPEG alongside the
/// destination before enabling Send. If preview decoding fails, Send is omitted
/// and only Retake / Cancel are offered.
private final class PhotoPreviewViewController: UIViewController {
    private let prompt: PhotoRequestPrompt
    private let previewImage: UIImage?
    private let onSend: () -> Void
    private let onRetake: () -> Void
    private let onCancel: () -> Void

    init(prompt: PhotoRequestPrompt, previewImage: UIImage?,
         onSend: @escaping () -> Void, onRetake: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.prompt = prompt
        self.previewImage = previewImage
        self.onSend = onSend
        self.onRetake = onRetake
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = UILabel()
        titleLabel.text = "Review photo"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textAlignment = .center
        stack.addArrangedSubview(titleLabel)

        if let image = previewImage {
            let imageView = UIImageView(image: image)
            imageView.contentMode = .scaleAspectFit
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = 10
            imageView.backgroundColor = .secondarySystemBackground
            imageView.heightAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
            stack.addArrangedSubview(imageView)

            let destLabel = UILabel()
            destLabel.text = "Send this photo to \(prompt.chatTitle) for \(prompt.residentName)?"
            destLabel.font = .preferredFont(forTextStyle: .body)
            destLabel.numberOfLines = 0
            destLabel.textAlignment = .center
            stack.addArrangedSubview(destLabel)

            let sendButton = UIButton(type: .system)
            sendButton.setTitle("Send to \(prompt.chatTitle)", for: .normal)
            sendButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
            sendButton.backgroundColor = .systemBlue
            sendButton.setTitleColor(.white, for: .normal)
            sendButton.layer.cornerRadius = 10
            sendButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
            sendButton.addTarget(self, action: #selector(handleSend), for: .touchUpInside)
            stack.addArrangedSubview(sendButton)
        } else {
            let errorLabel = UILabel()
            errorLabel.text = "Could not preview captured photo. You can retake or cancel."
            errorLabel.font = .preferredFont(forTextStyle: .body)
            errorLabel.numberOfLines = 0
            errorLabel.textAlignment = .center
            stack.addArrangedSubview(errorLabel)
        }

        let secondaryRow = UIStackView()
        secondaryRow.axis = .horizontal
        secondaryRow.distribution = .fillEqually
        secondaryRow.spacing = 12

        let retakeButton = UIButton(type: .system)
        retakeButton.setTitle("Retake", for: .normal)
        retakeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        retakeButton.addTarget(self, action: #selector(handleRetake), for: .touchUpInside)
        secondaryRow.addArrangedSubview(retakeButton)

        let cancelButton = UIButton(type: .system)
        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.setTitleColor(.systemRed, for: .normal)
        cancelButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        cancelButton.addTarget(self, action: #selector(handleCancel), for: .touchUpInside)
        secondaryRow.addArrangedSubview(cancelButton)

        stack.addArrangedSubview(secondaryRow)

        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
        ])
    }

    @objc private func handleSend() {
        dismiss(animated: true) { self.onSend() }
    }

    @objc private func handleRetake() {
        dismiss(animated: true) { self.onRetake() }
    }

    @objc private func handleCancel() {
        dismiss(animated: true) { self.onCancel() }
    }
}

/// Native controller for phone enrolment and photo capture on iOS.
/// Reachable ONLY via HouseBridgeViewController's verified WKScriptMessageHandlerWithReply
/// ("housePhoneIngress"), which checks WKFrameInfo.isMainFrame, securityOrigin, and frame URL
/// before dispatching any method.
final class HousePhonePlugin: NSObject, CompanionSocketClientDelegate,
                              UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private weak var viewController: UIViewController?
    private let configuredOrigin: String
    private let configuredURL: String
    private let requireHTTPS: Bool
    private let onSignOut: (() -> Void)?
    private let store = HousePhoneStore()
    private lazy var client = CompanionSocketClient(store: store)
    private lazy var locationManager = HouseLocationManager(client: client)
    private let coordinator = HousePhonePromptCoordinator()
    private weak var activePresentedController: UIViewController?
    private var pendingCaptureSession: HousePhonePromptCoordinator.CaptureSession?
    private var cameraCaptureInFlight = false

    init(viewController: UIViewController, configuredOrigin: String, configuredURL: String, requireHTTPS: Bool, onSignOut: (() -> Void)? = nil) {
        self.viewController = viewController
        self.configuredOrigin = configuredOrigin
        self.configuredURL = configuredURL
        self.requireHTTPS = requireHTTPS
        self.onSignOut = onSignOut
        super.init()
        client.delegate = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        if store.isEnrolled {
            client.connect()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        client.disconnect()
    }

    @objc private func handleWillEnterForeground() {
        if store.isEnrolled {
            client.connect()
        }
    }

    @objc private func handleDidEnterBackground() {
        if !cameraCaptureInFlight {
            client.disconnect()
        }
    }

    /// Native message ingress verifying WKFrameInfo (main frame + securityOrigin + frame URL)
    /// before invoking any HousePhone method.
    func handleIngressMessage(_ message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let frame = message.frameInfo
        let origin = frame.securityOrigin
        guard HousePhoneOriginPolicy.isAllowedCallerFrame(
            isMainFrame: frame.isMainFrame,
            securityOriginProtocol: origin.protocol,
            securityOriginHost: origin.host,
            securityOriginPort: origin.port,
            frameURL: frame.request.url,
            configuredURL: configuredURL,
            requireHTTPS: requireHTTPS
        ) else {
            replyHandler(nil, "Bridge unavailable for this frame or origin")
            return
        }

        guard let body = message.body as? [String: Any],
              let method = body["method"] as? String else {
            replyHandler(nil, "Invalid bridge request")
            return
        }
        let params = (body["params"] as? [String: Any]) ?? [:]

        switch method {
        case "getInstallationInfo":
            var info: [String: Any] = [
                "platform": "ios",
                "installationDigest": store.getInstallationDigest(),
                "deviceName": UIDevice.current.name,
                "enrolled": store.isEnrolled,
                "capabilities": ["camera", "location"],
            ]
            if let deviceId = store.deviceId {
                info["deviceId"] = deviceId
            } else {
                info["deviceId"] = NSNull()
            }
            replyHandler(info, nil)

        case "completeEnrollment":
            guard let token = params["enrollmentToken"] as? String, !token.isEmpty,
                  let requestId = params["deviceRequestId"] as? String, !requestId.isEmpty else {
                replyHandler(nil, "Missing enrollment parameters")
                return
            }
            // Always redeem against the native configured origin, never a JS-provided URL.
            client.redeemEnrollment(serverOrigin: configuredOrigin, enrollmentToken: token, deviceRequestId: requestId) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else {
                        replyHandler(nil, "Bridge unavailable")
                        return
                    }
                    switch result {
                    case .success(let deviceId):
                        self.client.disconnect()
                        self.client.connect()
                        replyHandler(["enrolled": true, "deviceId": deviceId], nil)
                    case .failure(let error):
                        replyHandler(nil, "Enrollment redemption failed: \(error.localizedDescription)")
                    }
                }
            }

        case "signOut":
            locationManager.stopUnconditionally()
            DispatchQueue.main.async {
                self.dismissActiveUi()
                self.onSignOut?()
            }
            client.revokeOnSignOut {
                DispatchQueue.main.async {
                    replyHandler(["signedOut": true], nil)
                }
            }

        case "getStatus":
            var status: [String: Any] = [
                "enrolled": store.isEnrolled,
                "connected": client.isConnected,
            ]
            if let deviceId = store.deviceId {
                status["deviceId"] = deviceId
            } else {
                status["deviceId"] = NSNull()
            }
            replyHandler(status, nil)

        case "shareLocationOnce":
            guard store.isEnrolled else {
                replyHandler(nil, "Phone is not enrolled yet")
                return
            }
            locationManager.shareOnce { result in
                switch result {
                case .success(let payload): replyHandler(payload, nil)
                case .failure(let error): replyHandler(nil, error.localizedDescription)
                }
            }

        case "startLiveLocation":
            guard store.isEnrolled else {
                replyHandler(nil, "Phone is not enrolled yet")
                return
            }
            let duration = (params["duration"] as? String) ?? "1h"
            locationManager.startLive(duration: duration) { result in
                switch result {
                case .success(let payload): replyHandler(payload, nil)
                case .failure(let error): replyHandler(nil, error.localizedDescription)
                }
            }

        case "stopLiveLocation":
            let shareId = params["shareId"] as? String
            locationManager.stop(shareId: shareId) { serverCleared in
                replyHandler(["stopped": true, "serverCleared": serverCleared], nil)
            }

        default:
            replyHandler(nil, "Unknown method")
        }
    }

    func companionClient(_ client: CompanionSocketClient, didChangeConnection connected: Bool) {
        // Native foreground socket state; JS reads status on demand via verified ingress.
    }

    func companionClient(_ client: CompanionSocketClient, didReceivePhotoRequest prompt: PhotoRequestPrompt) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let presenter = self.viewController else { return }
            guard !prompt.isExpired() else { return }
            if self.coordinator.isSameActivePrompt(prompt.requestId) { return }

            let promptToken = self.coordinator.activate(prompt)
            self.pendingCaptureSession = nil
            self.dismissPresentedControllerOnly {
                guard self.coordinator.isSameActivePrompt(prompt.requestId) else { return }
                var message = "\(prompt.residentName) is asking for a photo to send to \(prompt.chatTitle)."
                if !prompt.reason.isEmpty {
                    message += "\n\n\"\(prompt.reason)\""
                }
                message += "\n\nYou decide whether to take and send a photo."

                let alert = UIAlertController(title: "Photo request", message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Decline", style: .cancel) { [weak self] _ in
                    self?.declinePromptIfCurrent(requestId: prompt.requestId, token: promptToken)
                })
                alert.addAction(UIAlertAction(title: "Take photo", style: .default) { [weak self] _ in
                    self?.presentNativeCamera(for: prompt.requestId)
                })
                self.activePresentedController = alert
                presenter.present(alert, animated: true) {
                    self.client.ackPhotoRequest(prompt.requestId)
                }
            }
        }
    }

    func companionClient(_ client: CompanionSocketClient, didCancelPhotoRequest requestId: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.coordinator.cancel(requestId) {
                self.pendingCaptureSession = nil
                self.dismissPresentedControllerOnly(completion: nil)
            }
        }
    }

    func companionClient(_ client: CompanionSocketClient, didReceiveDeviceControl reason: String) {
        locationManager.stopUnconditionally()
        DispatchQueue.main.async { [weak self] in
            self?.dismissActiveUi()
        }
    }

    func companionClient(_ client: CompanionSocketClient, didStopLocation shareId: String) {
        locationManager.stopFromRemote(shareId: shareId)
    }

    private func presentNativeCamera(for requestId: String) {
        guard let session = coordinator.beginCapture(requestId: requestId) else { return }
        guard let presenter = viewController,
              UIImagePickerController.isSourceTypeAvailable(.camera) else {
            declineSession(session)
            return
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = self
        pendingCaptureSession = session
        cameraCaptureInFlight = true
        activePresentedController = picker
        presenter.present(picker, animated: true)
    }

    public func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        cameraCaptureInFlight = false
        let session = pendingCaptureSession
        pendingCaptureSession = nil
        picker.dismiss(animated: true) { [weak self] in
            guard let self = self else { return }
            if self.activePresentedController === picker {
                self.activePresentedController = nil
            }
            if let session = session, self.coordinator.validateSession(session) != nil {
                self.declineSession(session)
            }
        }
    }

    public func imagePickerController(_ picker: UIImagePickerController,
                                      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        cameraCaptureInFlight = false
        let session = pendingCaptureSession
        pendingCaptureSession = nil
        let image = info[.originalImage] as? UIImage
        picker.dismiss(animated: true) { [weak self] in
            guard let self = self else { return }
            if self.activePresentedController === picker {
                self.activePresentedController = nil
            }
            guard let session = session,
                  let prompt = self.coordinator.validateSession(session) else {
                return
            }
            let jpeg = image?.jpegData(compressionQuality: 0.85)
            let decodedPreview = jpeg.flatMap { UIImage(data: $0) }
            self.showSendConfirmation(prompt: prompt, session: session, jpegData: jpeg, previewImage: decodedPreview)
        }
    }

    private func showSendConfirmation(prompt: PhotoRequestPrompt,
                                      session: HousePhonePromptCoordinator.CaptureSession,
                                      jpegData: Data?,
                                      previewImage: UIImage?) {
        guard let presenter = viewController else { return }
        guard coordinator.validateSession(session) != nil else { return }

        let previewVC = PhotoPreviewViewController(
            prompt: prompt,
            previewImage: previewImage,
            onSend: { [weak self] in
                guard let self = self,
                      let jpeg = jpegData,
                      self.coordinator.canSend(session: session, previewDecoded: previewImage != nil) else {
                    return
                }
                self.client.uploadPhoto(requestId: prompt.requestId, jpegData: jpeg) { ok in
                    DispatchQueue.main.async {
                        self.coordinator.clearIfMatches(requestId: prompt.requestId, token: session.token)
                        if !ok, let vc = self.viewController {
                            let notice = UIAlertController(
                                title: "Photo not sent",
                                message: "This request was cancelled, revoked, or expired. Your photo was not sent.",
                                preferredStyle: .alert
                            )
                            notice.addAction(UIAlertAction(title: "OK", style: .default))
                            vc.present(notice, animated: true)
                        }
                    }
                }
            },
            onRetake: { [weak self] in
                self?.presentNativeCamera(for: prompt.requestId)
            },
            onCancel: { [weak self] in
                self?.declineSession(session)
            }
        )
        activePresentedController = previewVC
        presenter.present(previewVC, animated: true)
    }

    private func declinePromptIfCurrent(requestId: String, token: Int) {
        if coordinator.clearIfMatches(requestId: requestId, token: token) {
            client.declinePhotoRequest(requestId)
        }
    }

    private func declineSession(_ session: HousePhonePromptCoordinator.CaptureSession) {
        if coordinator.clearIfMatches(requestId: session.requestId, token: session.token) {
            client.declinePhotoRequest(session.requestId)
        }
    }

    private func dismissPresentedControllerOnly(completion: (() -> Void)?) {
        if let presented = activePresentedController {
            activePresentedController = nil
            presented.dismiss(animated: true, completion: completion)
        } else {
            completion?()
        }
    }

    private func dismissActiveUi() {
        coordinator.clearAll()
        pendingCaptureSession = nil
        dismissPresentedControllerOnly(completion: nil)
    }
}
