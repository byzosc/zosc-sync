import ReplayKit
import SwiftUI

/// Send the sound of this iPhone or iPad to the computer
struct SendRow: View {
    /// The page has a big button that stops it
    var bare = false
    @Environment(Remote.self) private var remote
    @Environment(\.dynamicTypeSize) private var type
    private let pad = UIDevice.current.userInterfaceIdiom == .pad

    var body: some View {
        let s = remote.sending, now = remote.sendingNow, bad = !now && s.stopped?.bad == true
        let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Osc.Space.s8)) : AnyLayout(HStackLayout(spacing: Osc.Space.s12))
        row {
            HStack(spacing: Osc.Space.s12) {
                Icon(.phone).foregroundStyle(Osc.Paint.ink)
                VStack(alignment: .leading, spacing: 0) {
                    Text(pad ? "Sound of this iPad" : "Sound of this phone").style(Osc.Style.name)
                    Sentence(text: line(s), align: .leading).style(Osc.Style.note, bad ? Osc.Paint.alert : Osc.Paint.inkSoft)
                }
                .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine).accessibilityIdentifier("send-line")
            }
            if !bare {
                Button(now ? "Stop" : "Play") { remote.stopSending() }.buttonStyle(SmallButton()).disabled(remote.demo != nil && !now).accessibilityHidden(!now).accessibilityIdentifier("send-stop")
                    // The system's own button has to get the tap that starts it, so it lies on top, all but invisible
                    .overlay { if !now, remote.demo == nil, !remote.startBlocked, !remote.stale { BroadcastButton(says: pad ? String(localized: "Play the sound of this iPad") : String(localized: "Play the sound of this phone")).opacity(0.011).padding(-Osc.Space.s8) } }
            }
        }
        .frame(minHeight: Osc.Size.hit)
    }

    private func line(_ s: SendStatus) -> String {
        if remote.demo != nil, !remote.sendingNow { return String(localized: "Needs a real computer") }
        if !remote.sendingNow { return s.stopped?.words(on: s.computer, saying: s.message) ?? String(localized: "Music, videos, games") }
        switch s.phase {
        case .waiting: return s.code.map { String(localized: "Click Allow on the computer, number \($0)") } ?? Trouble.waiting(say: "", code: nil, why: s.hold.flatMap(Trouble.Hold.init)).title
        case .on where s.quietFor > 8: return String(localized: "Nothing to hear. Apple Music and others won’t share it")
        case .on: return String(localized: "Stops when the screen locks. Volume down: only the speakers play")
        default: return String(localized: "Connecting…")
        }
    }
}

/// The system's button for starting a screen broadcast, set to our extension
struct BroadcastButton: UIViewRepresentable {
    /// The button inside would read out the name of its picture
    let says: String
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: Osc.Size.hit, height: Osc.Size.hit))
        v.preferredExtension = Bundle.main.bundleIdentifier.map { $0 + ".broadcast" }; v.showsMicrophoneButton = false; v.tintColor = .clear
        for case let b as UIButton in v.subviews { b.accessibilityLabel = says; b.accessibilityIdentifier = "send-start" }
        return v
    }
    func updateUIView(_ v: RPSystemBroadcastPickerView, context: Context) {}
}
