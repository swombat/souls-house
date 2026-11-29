import Capacitor
import Foundation
import UIKit

/// Custom Capacitor plugin for phone enrolment and native photo capture on iOS.
/// Credentials stay in Keychain and camera capture + Send confirmation are owned
/// entirely by native UIKit controllers.
@objc(HousePhonePlugin)
public class HousePhonePlugin: CAPPlugin, CAPBridgedPlugin, CompanionSocketClientDelegate,
                               UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    public let identifier = "HousePhonePlugin"
    public let jsName = "HousePhone"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "getInstallationInfo", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "completeEnrollment", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "signOut", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getStatus", returnType: CAPPluginReturnPromise),
    ]

    private let store = HousePhoneStore()
    private lazy var client = CompanionSocketClient(store: store)
    private var activePrompt: PhotoRequestPrompt?
    private var activeAlert: UIAlertController?
    private var cameraCaptureInFlight = false

    public override func load() {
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

    @objc func getInstallationInfo(_ call: CAPPluginCall) {
        guard verifyAllowedOrigin(call, explicitOrigin: nil) else { return }
        call.resolve([
            "platform": "ios",
            "installationDigest": store.getInstallationDigest(),
            "deviceName": UIDevice.current.name,
            "enrolled": store.isEnrolled,
            "deviceId": store.deviceId as Any,
        ])
    }

    @objc func completeEnrollment(_ call: CAPPluginCall) {
        guard let token = call.getString("enrollmentToken"),
              let requestId = call.getString("deviceRequestId"),
              let origin = call.getString("serverOrigin") else {
            call.reject("Missing enrollment parameters")
            return
        }
        guard verifyAllowedOrigin(call, explicitOrigin: origin) else { return }

        client.redeemEnrollment(serverOrigin: origin, enrollmentToken: token, deviceRequestId: requestId) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let deviceId):
                self.client.disconnect()
                self.client.connect()
                call.resolve(["enrolled": true, "deviceId": deviceId])
            case .failure(let error):
                call.reject("Enrollment redemption failed", nil, error)
            }
        }
    }

    @objc func signOut(_ call: CAPPluginCall) {
        guard verifyAllowedOrigin(call, explicitOrigin: nil) else { return }
        DispatchQueue.main.async { self.dismissActiveUi() }
        client.revokeOnSignOut {
            call.resolve(["signedOut": true])
        }
    }

    @objc func getStatus(_ call: CAPPluginCall) {
        guard verifyAllowedOrigin(call, explicitOrigin: nil) else { return }
        call.resolve([
            "enrolled": store.isEnrolled,
            "connected": client.isConnected,
            "deviceId": store.deviceId as Any,
        ])
    }

    private func verifyAllowedOrigin(_ call: CAPPluginCall, explicitOrigin: String?) -> Bool {
        guard let configured = bridge?.config.serverURL,
              let allowedHost = URL(string: configured)?.host?.lowercased() else {
            call.reject("App server URL not configured")
            return false
        }
        var currentHost: String?
        if Thread.isMainThread {
            currentHost = bridge?.webView?.url?.host?.lowercased()
        } else {
            DispatchQueue.main.sync {
                currentHost = self.bridge?.webView?.url?.host?.lowercased()
            }
        }
        guard currentHost == allowedHost else {
            call.reject("Bridge unavailable for this origin")
            return false
        }
        if let explicitOrigin = explicitOrigin {
            guard let target = URL(string: explicitOrigin),
                  let scheme = target.scheme?.lowercased(),
                  (scheme == "https" || scheme == "http"),
                  target.host?.lowercased() == allowedHost else {
                call.reject("Server origin mismatch")
                return false
            }
        }
        return true
    }

    func companionClient(_ client: CompanionSocketClient, didChangeConnection connected: Bool) {
        notifyListeners("connectionState", data: ["connected": connected])
    }

    func companionClient(_ client: CompanionSocketClient, didReceivePhotoRequest prompt: PhotoRequestPrompt) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let presenter = self.bridge?.viewController else { return }
            if self.activePrompt?.requestId == prompt.requestId { return }
            self.dismissActiveUi()
            self.activePrompt = prompt

            var message = "\(prompt.residentName) is asking for a photo to send to \(prompt.chatTitle)."
            if !prompt.reason.isEmpty {
                message += "\n\n\"\(prompt.reason)\""
            }
            message += "\n\nYou decide whether to take and send a photo."

            let alert = UIAlertController(title: "Photo request", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Decline", style: .cancel) { [weak self] _ in
                self?.declineActivePrompt()
            })
            alert.addAction(UIAlertAction(title: "Take photo", style: .default) { [weak self] _ in
                self?.presentNativeCamera()
            })
            self.activeAlert = alert
            presenter.present(alert, animated: true) {
                self.client.ackPhotoRequest(prompt.requestId)
            }
        }
    }

    func companionClient(_ client: CompanionSocketClient, didCancelPhotoRequest requestId: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let current = self.activePrompt, (requestId.isEmpty || current.requestId == requestId) {
                self.dismissActiveUi()
            }
        }
    }

    func companionClient(_ client: CompanionSocketClient, didReceiveDeviceControl reason: String) {
        DispatchQueue.main.async { [weak self] in
            self?.dismissActiveUi()
        }
    }

    private func presentNativeCamera() {
        guard let presenter = bridge?.viewController,
              UIImagePickerController.isSourceTypeAvailable(.camera) else {
            declineActivePrompt()
            return
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = self
        cameraCaptureInFlight = true
        presenter.present(picker, animated: true)
    }

    public func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        cameraCaptureInFlight = false
        picker.dismiss(animated: true) { [weak self] in
            self?.declineActivePrompt()
        }
    }

    public func imagePickerController(_ picker: UIImagePickerController,
                                      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        cameraCaptureInFlight = false
        let image = info[.originalImage] as? UIImage
        picker.dismiss(animated: true) { [weak self] in
            guard let self = self, let prompt = self.activePrompt,
                  let image = image, let jpeg = image.jpegData(compressionQuality: 0.85) else {
                self?.declineActivePrompt()
                return
            }
            self.showSendConfirmation(prompt: prompt, jpegData: jpeg)
        }
    }

    private func showSendConfirmation(prompt: PhotoRequestPrompt, jpegData: Data) {
        guard let presenter = bridge?.viewController else { return }
        let alert = UIAlertController(
            title: "Review photo",
            message: "Send this photo to \(prompt.chatTitle) for \(prompt.residentName)?",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.declineActivePrompt()
        })
        alert.addAction(UIAlertAction(title: "Retake", style: .default) { [weak self] _ in
            self?.presentNativeCamera()
        })
        alert.addAction(UIAlertAction(title: "Send to \(prompt.chatTitle)", style: .default) { [weak self] _ in
            self?.client.uploadPhoto(requestId: prompt.requestId, jpegData: jpegData) { ok in
                DispatchQueue.main.async {
                    self?.activePrompt = nil
                    if !ok, let vc = self?.bridge?.viewController {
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
        })
        activeAlert = alert
        presenter.present(alert, animated: true)
    }

    private func declineActivePrompt() {
        let prompt = activePrompt
        dismissActiveUi()
        if let prompt = prompt {
            client.declinePhotoRequest(prompt.requestId)
        }
    }

    private func dismissActiveUi() {
        activeAlert?.dismiss(animated: true)
        activeAlert = nil
        activePrompt = nil
    }
}
