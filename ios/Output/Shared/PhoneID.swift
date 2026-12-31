import CryptoKit
import UIKit

/// By this the computer knows the phone again. The app and its extension must have the same one, or the computer would ask twice, and the extension may not
/// write anything the app could read. So neither stores it: both work it out from the number iOS gives all apps of one maker on one device.
enum PhoneID {
    static let value: String = {
        let v = UIDevice.current.identifierForVendor?.uuidString ?? "none"
        return SHA256.hash(data: Data(("oscsync output " + v).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }()
}
