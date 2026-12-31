// Run on the Mac with DeviceTestStore.swift and -D OSCSYNC_DEVICE_TEST.
// The storage double never calls Security or reads the app's own preferences.
import Foundation
import Security

private final class Items: DeviceTestStorage {
    var values = [String: Data]()
    func read(_ key: String) -> Data? { values[key] }
    func write(_ data: Data?, for key: String) { values[key] = data }
}

@main
enum CheckDeviceStore {
    static func main() {
        let memory = Items()
        let domains = (0..<3).map { _ in "test.oscsync." + UUID().uuidString }
        defer { for domain in domains { UserDefaults.standard.removePersistentDomain(forName: domain) } }
        let stores: [UserDefaults] = domains.map { DeviceTestStore(storage: memory, localDomain: $0) }
        let app = stores[0], broadcast = stores[1], widget = stores[2]
        let id = UUID().uuidString
        app.set(id, forKey: "deviceID")
        precondition(broadcast.string(forKey: "deviceID") == id && widget.string(forKey: "deviceID") == id)
        let input: Data? = Data([1, 2, 3])
        for key in ["computer", "outputCheck", "sending", "lastSeen", "broadcast.lastGroup", "broadcast.shownGroup"] {
            app.set(input, forKey: key)
            precondition(broadcast.data(forKey: key) == input && widget.data(forKey: key) == input)
        }
        broadcast.set(Data([4]), forKey: "sending")
        precondition(app.data(forKey: "sending") == Data([4]) && widget.data(forKey: "computer") == input)
        broadcast.removeObject(forKey: "broadcast.shownGroup")
        precondition(app.data(forKey: "broadcast.shownGroup") == nil && widget.data(forKey: "broadcast.lastGroup") == input)
        let removed: Data? = nil
        app.set(removed, forKey: "computer")
        precondition(broadcast.data(forKey: "computer") == nil && memory.values["computer"] == nil)
        widget.set(id, forKey: "refused")
        app.set("Test", forKey: "deviceName")
        precondition(app.string(forKey: "refused") == id && widget.string(forKey: "deviceName") == "Test")
        app.set(true, forKey: "networkAsked")
        app.set(false, forKey: "linked")
        app.set("test", forKey: "typed")
        precondition(app.bool(forKey: "networkAsked") && !broadcast.bool(forKey: "networkAsked"))
        precondition(app.object(forKey: "linked") as? Bool == false && widget.object(forKey: "linked") == nil)
        precondition(app.string(forKey: "typed") == "test" && broadcast.string(forKey: "typed") == nil)
        app.set(id, forKey: "unexpected")
        precondition(memory.values["unexpected"] == nil && app.object(forKey: "unexpected") == nil)
        memory.values["outputCheck"] = Data([0xFF])
        precondition(broadcast.data(forKey: "outputCheck") == nil)
        let q = DeviceTestItems.query("computer")
        precondition(q[kSecAttrSynchronizable as String] as? Bool == false)
        precondition(q[kSecAttrAccount as String] as? String == "computer")
        precondition(q[kSecAttrService as String] as? String == "com.zosc.oscsync.devshared.settings.v1")
        print("PASS three stores, nine shared keys, three private keys, independent updates, removal, invalid input, local query")
    }
}
