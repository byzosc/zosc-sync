import CoreAudio
import Foundation
import MediaDevice
import Network
import OutputDriver
import UniformTypeIdentifiers

/// Puts the computers that run ZoscSync into iOS's own list of speakers, next to AirPlay. Needs iOS 27.
/// iOS starts this when someone opens that list, and again when they choose one of ours. Then the sound of every app goes to the computer
/// instead of the phone's speaker, also with the screen locked, and the volume buttons and the Lock Screen belong to it.
@main
final class OutputExtension: MediaDeviceExtension, RealtimeSampleHandling {
    /// The same text in the entitlement and in Info.plist. Never change it, nor the description there: iOS learns both when the phone starts,
    /// and with a new one no computer can be chosen until the phone has been restarted.
    var protocolType: UTType { UTType(exportedAs: "media-device-protocol.com.zosc.oscsync") }
    var supportsSimultaneousSessions: Bool { false }

    private lazy var routing: MediaDeviceRoutingManager = .routingManager(for: self)
    private let search = ComputerSearch()
    private var stream: SoundStream?, seen: [UUID: ComputerSearch.Found] = [:]

    required init() { HubLink.store = .standard }

    // MARK: Which computers there are

    func startDeviceDiscovery() {
        search.start { [weak self] l in
            guard let self else { return }
            for c in l { if let d = device(c) { if seen[c.id] == nil { routing.foundDevice(d) } else if seen[c.id] != c { routing.updateDevices([d]) } } }
            for (id, c) in seen where !l.contains(where: { $0.id == id }) { if let d = device(c) { routing.lostDevice(d) } }
            seen = Dictionary(l.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }
    func stopDeviceDiscovery() { search.stop() }

    /// The endpoint has to be one that really exists: iOS looks at it before it lets the sound go there
    private func device(_ c: ComputerSearch.Found) -> MediaOutputDevice? {
        MediaOutputDevice(id: c.id, displayName: c.name, capabilities: [.realtimeAudioStreaming], canGroupWithCurrentlyActivatedDevices: false, deviceType: c.laptop ? .laptopComputer : .desktopComputer, volumeControl: .absolute, canMute: true, requiredNetworkEndpoints: [c.endpoint])
    }

    // MARK: Chosen, and let go again

    func activateDevice(_ d: MediaOutputDevice, session: MediaOutputSession, for features: MediaOutputDevice.Capabilities) {
        guard let c = seen[d.id] ?? search.remembered(d.id) else { return routing.failedToActivateDevice(d, session: session, error: MediaDeviceError(.connectionFailed)) }
        // The sound card has to be there at once, or iOS gives up. The connection may take a little longer; until then the sound is dropped.
        let driver = OutputDriverMake(d.id.uuidString as CFString, c.name as CFString, SoundStream.latency)
        guard AudioServerPlugInRegisterMediaDeviceExtension(driver, { [weak self] in Task { @MainActor in self?.quit() } }) == noErr else { routing.failedToActivateDevice(d, session: session, error: MediaDeviceError(.connectionFailed)); return quit() }
        let s = SoundStream(to: c)
        s.volumeChanged = { [weak self] in self?.routing.volumeChanged(for: d) }
        s.ended = { [weak self] refused in self?.routing.sessionFailed(session, error: MediaDeviceError(refused ? .authorizationFailed : .connectionFailed)) }
        stream = s; s.start(); routing.activatedDevice(d, session: session)
    }

    func deactivateDevice(_ d: MediaOutputDevice, session: MediaOutputSession) { quit() }

    /// A sound card can't be taken back, so this process ends and the next choice starts a fresh one. Not right away: iOS still wants a word with it.
    private func quit() { stream?.stop(); stream = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) } }

    func startRealtimeSampleDelivery(session: MediaOutputSession) { stream?.play() }
    func stopRealtimeSampleDelivery(session: MediaOutputSession) { stream?.pause() }

    /// Nothing to type in: the computer asks whether it may, and the app takes care of that beforehand
    func connectUsingPairingCode(_ code: String?, to d: MediaOutputDevice, session: MediaOutputSession) { routing.activatedDevice(d, session: session) }

    // MARK: Volume

    func setVolume(_ v: Float, for d: MediaOutputDevice) { stream?.set(volume: Double(v)) }
    func volume(for d: MediaOutputDevice) -> Float { Float(stream?.volume.level ?? 0.5) }
    func changeVolume(by steps: Int, for d: MediaOutputDevice) { if let s = stream { s.set(volume: s.volume.level + Double(steps) / 16) } }
    func muteDevice(_ d: MediaOutputDevice) { stream?.toggleMute() }
    func isDeviceMuted(_ d: MediaOutputDevice) -> Bool { stream?.muted ?? false }

    // MARK: Addresses of films and songs, which we don't take

    func startSession(_ session: MediaOutputSession, identifier: String?, url: URL) { routing.sessionFailed(session, error: MediaDeviceError(.sessionFailed)) }
    func stopSession(_ session: MediaOutputSession) {}
    func sendData(_ data: Data, toApplication id: String, session: MediaOutputSession) {}
}
