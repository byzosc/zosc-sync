import UIKit

/// Settings shared across the app, broadcast extension and widgets.
enum SharedStore {
    #if OSCSYNC_DEVICE_TEST
    static let defaults: UserDefaults = DeviceTestStore(storage: DeviceTestItems())
    #else
    static let group = "group.com.zosc.oscsync"
    static let defaults = UserDefaults(suiteName: group) ?? .standard
    #endif

    /// Call once at the start of every process: the host knows this device by one secret id, whichever process is talking to it
    static func adopt() { HubLink.store = defaults }

    /// The computer that was picked. A host is remembered by its id, older hosts by their name.
    struct Computer: Codable, Equatable {
        var key: String?
        var name: String
        var address: String?
        /// It let this device in the last time. Until it does, only the app itself may knock: a widget would hang up again long before anyone could click Allow.
        var letIn: Bool?
        /// The admitted host behind a manually entered address. Keep the address as the UI choice.
        var verifiedHostID: String?

        var id: String { key ?? address ?? name }
        var choice: HostKeeper.Choice {
            guard let address else { return .host(key ?? name, name: name) }
            return Finder.mayReach(address) ? .address(address) : .host("")
        }
    }

    static var computer: Computer? {
        get { defaults.data(forKey: "computer").flatMap { try? JSONDecoder().decode(Computer.self, from: $0) } }
        set {
            if computer?.id != newValue?.id { outputCheck = nil; BroadcastGroup.forget() }
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "computer")
        }
    }

    /// A safety check for the first sample of a new broadcast. Only the host owns the selection.
    /// Never restore these flags by sending a command on connection.
    struct OutputCheck: Codable, Equatable {
        let speaker: Bool, pod: Bool, pending: Bool
        init(_ targets: HostState.Targets, pending: Bool = false) {
            speaker = targets.speaker; pod = targets.pod; self.pending = pending
        }
        func accepts(_ current: HostState.Targets?) -> Bool {
            !pending && current == HostState.Targets(speaker: speaker, pod: pod)
        }
    }

    static var outputCheck: OutputCheck? {
        get { defaults.data(forKey: "outputCheck").flatMap { try? JSONDecoder().decode(OutputCheck.self, from: $0) } }
        set {
            if outputCheck != newValue { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "outputCheck") }
        }
    }

    /// The computer that said no, or whose question was called off. It is not asked again until the person wants it, not even after a new start of the app
    static var refused: String? { get { defaults.string(forKey: "refused") } set { defaults.set(newValue, forKey: "refused") } }
    static func turnedDown(_ c: Computer) { BroadcastGroup.forget(); refused = c.id; mustAsk(c) }
    /// It doesn't know this device, or not any more: from now on no widget knocks there
    static func mustAsk(_ c: Computer) { if var now = computer, now.id == c.id, now.letIn != false { now.letIn = false; computer = now } }

    /// What was typed last as an address, so that nobody has to do it twice
    static var typed: String { get { defaults.string(forKey: "typed") ?? "" } set { defaults.set(newValue, forKey: "typed") } }

    /// iOS asks about the local network once, the first time an app looks around. While its question is on the screen it already reports "denied".
    static var networkAsked: Bool { get { defaults.bool(forKey: "networkAsked") } set { defaults.set(newValue, forKey: "networkAsked") } }

    /// What the computer shows when it asks whether to allow this device. iOS only tells an app "iPhone" or "iPad", so people can type their own.
    static var deviceName: String {
        get { defaults.string(forKey: "deviceName") ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "deviceName") }
    }
    /// The same name from every process, so that the computer never sees two devices where there is one
    static var ownName: String { deviceName.isEmpty ? UIDevice.current.name : deviceName }
}
