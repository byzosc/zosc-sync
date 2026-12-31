import AppKit
import AVKit
import UniformTypeIdentifiers

/// A local, unprotected movie. Offset the video track rather than sleeping
/// before starting both tracks, which would leave the original skew intact.
enum Movie {
    enum Failure: Error { case unsupported }
    static func timeline(_ url: URL, milliseconds ms: Int) async throws -> AVMutableComposition {
        guard url.isFileURL, (0...5000).contains(ms),
              ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()) else { throw Failure.unsupported }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard try await asset.load(.isPlayable), try await !asset.load(.hasProtectedContent) else {
            throw Failure.unsupported
        }
        let timeline = AVMutableComposition()
        for kind: AVMediaType in [.audio, .video] {
            guard let src = try await asset.loadTracks(withMediaType: kind).first,
                  let dst = timeline.addMutableTrack(withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw Failure.unsupported }
            let range = try await src.load(.timeRange)
            guard range.start.isNumeric, range.duration.isNumeric, range.duration > .zero else {
                throw Failure.unsupported
            }
            let offset = CMTime(value: CMTimeValue(kind == .video ? ms : 0), timescale: 1000)
            try dst.insertTimeRange(range, of: src, at: range.start + offset)
            if kind == .video { dst.preferredTransform = try await src.load(.preferredTransform) }
        }
        return timeline
    }
}

@MainActor final class Player: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow?
    let ms: Int
    let labels: [String]
    init(_ ms: Int, labels: [String]) { self.ms = ms; self.labels = labels }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Stop when the routing app goes away, including while the picker is open.
        FileHandle.standardInput.readabilityHandler = { pipe in
            if pipe.availableData.isEmpty {
                pipe.readabilityHandler = nil
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .init(filenameExtension: "m4v") ?? .mpeg4Movie]
        picker.allowsMultipleSelection = false
        picker.canChooseDirectories = false
        picker.message = labels[0]
        NSApp.activate(ignoringOtherApps: true)
        picker.begin { [self] answer in
            guard answer == .OK, let url = picker.url else { NSApp.terminate(nil); return }
            Task { @MainActor in
                do { show(try await Movie.timeline(url, milliseconds: ms)) }
                catch { fail() }
            }
        }
    }

    func fail() {
        let alert = NSAlert()
        alert.messageText = labels[1]
        alert.runModal()
        NSApp.terminate(nil)
    }

    var status: NSKeyValueObservation?
    func show(_ asset: AVComposition) {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        let item = AVPlayerItem(asset: asset)
        status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            if item.status == .failed { DispatchQueue.main.async { self?.fail() } }
        }
        let player = AVPlayer(playerItem: item)
        player.allowsExternalPlayback = false
        view.player = player
        let win = NSWindow(contentRect: .init(x: 0, y: 0, width: 840, height: 472),
                           styleMask: [.titled, .resizable, .closable, .miniaturizable],
                           backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.title = "ZoscSync · +\(ms) ms"
        win.delegate = self
        win.contentView = view
        win.center()
        window = win
        win.makeKeyAndOrderFront(nil)
        // Playback always begins with a user gesture on the native controls.
    }
    func windowWillClose(_ notification: Notification) {
        status = nil
        (window?.contentView as? AVPlayerView)?.player?.pause()
        NSApp.terminate(nil)
    }
}

@main struct Video {
    @MainActor static func main() async {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--check" {
            // No player, UI, device access or playback in this path.
            do {
                for ms in [0, 250, 550, 1775] {
                    let comp = try await Movie.timeline(URL(fileURLWithPath: args[2]), milliseconds: ms)
                    for kind: AVMediaType in [.audio, .video] {
                        guard let t = try await comp.loadTracks(withMediaType: kind).first,
                              let seg = try await t.load(.segments).first(where: { !$0.isEmpty }),
                              abs((seg.timeMapping.target.start - seg.timeMapping.source.start).seconds
                                  - (kind == .video ? Double(ms) / 1000 : 0)) < 0.002 else { exit(2) }
                    }
                    print("timing ok \(ms)")
                }
            } catch { exit(3) }
            return
        }
        guard args.count == 5, args[1] == "--movie", let ms = Int(args[2]), (0...5000).contains(ms) else { exit(1) }
        let app = NSApplication.shared
        let delegate = Player(ms, labels: Array(args[3...4]))
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
