import Capacitor
import UIKit

/// Subclasses CAPBridgeViewController to register the local HousePhonePlugin.
class HouseBridgeViewController: CAPBridgeViewController {
    override open func capacitorDidLoad() {
        bridge?.registerPluginInstance(HousePhonePlugin())
    }
}
