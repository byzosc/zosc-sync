import Observation

/// A pretend computer inside the app, to look around without owning one. Also what an App Store reviewer can use. The songs are made up.
@MainActor @Observable
final class DemoHost {
    private(set) var state: HostState
    let name = String(localized: "Demo computer")
    private let songs = [(String(localized: "Two Waves"), String(localized: "Demo Orchestra")), (String(localized: "In Step"), String(localized: "Demo Orchestra")), (String(localized: "Slow Tide"), String(localized: "Demo Trio"))]
    private var song = 0
    @ObservationIgnored private var joining: Task<Void, Never>?

    init() {
        var s = HostState(); s.phase = .on; s.podVolume = 32; s.speakerVolume = 24; s.mute = false; s.linked = true; s.offset = 250; s.offsetAuto = 250; s.err = 0.3; s.latency = 22050; s.acks = 0; s.played = true; s.hasPlayer = true
        s.outputs = [.init(id: "desk", name: String(localized: "Desk speakers"), on: true), .init(id: "phones", name: String(localized: "Headphones"), on: false)]
        s.pods = [.init(id: "living", name: String(localized: "Living room"), on: true), .init(id: "bed", name: String(localized: "Bedroom"), on: false)]
        state = s; play(0); state.media?.playing = true
    }

    private func play(_ i: Int) { song = (i + songs.count) % songs.count; state.media = .init(app: "", title: songs[song].0, artist: songs[song].1, playing: true) }

    func obey(_ c: String) {
        switch c {
        case "next": play(song + 1)
        case "prev": play(song - 1)
        case "on":
            // Long enough to see the two slices look for each other
            state.phase = .connecting; joining?.cancel(); joining = Task { [weak self] in try? await Task.sleep(for: .seconds(1.6)); if !Task.isCancelled { self?.state.phase = .on; self?.state.err = 0.3 } }
        case "off": joining?.cancel(); state.expect(c)
        case "calibrate": state.offset = state.offsetAuto
        default: state.expect(c)
        }
    }
}
