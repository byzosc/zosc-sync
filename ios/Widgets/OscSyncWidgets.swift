import AppIntents
import SwiftUI
import WidgetKit

@main
struct OscSyncWidgets: WidgetBundle {
    init() { SharedStore.adopt() }
    var body: some Widget {
        RemoteWidget()
        if #available(iOS 18, *) { BothControl(); PlayControl(); NextControl() }
    }
}

struct Provider: TimelineProvider {
    private let sample = Entry(seen: .sample, fresh: true, computer: "")
    func placeholder(in context: Context) -> Entry { sample }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(context.isPreview ? sample : now().first!) }

    /// Asks the computer when what is known is no longer fresh. iOS allows this a few dozen times a day.
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Task {
            if !LastSeen.load().justLooked(at: SharedStore.computer) { _ = try? await Errand.run([], patience: 5) }
            completion(Timeline(entries: now(), policy: .after(Date().addingTimeInterval(LastSeen.age))))
        }
    }

    /// What is known now, and the moment from which it is old
    private func now() -> [Entry] {
        let c = SharedStore.computer, seen = LastSeen.load(), fresh = seen.fresh(for: c)
        let e = Entry(seen: seen, fresh: fresh, computer: c?.name, letIn: c?.letIn == true)
        if !fresh { return [e] }; var old = e; old.date = seen.goodUntil; old.fresh = false; return [e, old]
    }
}

struct RemoteWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "remote", provider: Provider()) { Fitted(entry: $0).containerBackground(Osc.Paint.card, for: .widget) }
            .configurationDisplayName("Remote").description("Play, pause and skip the music on your computer.").supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

private struct Fitted: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family
    var body: some View { WidgetFace(entry: entry, family: family) }
}

// MARK: Control Center, Lock Screen, Action button

@available(iOS 18, *)
struct BothControl: ControlWidget {
    /// known: the computer has said so lately
    struct Now { var on = false, known = false, paired: Bool? }
    struct Current: ControlValueProvider {
        var previewValue: Now { Now(on: true, known: true) }
        func currentValue() async throws -> Now {
            let c = SharedStore.computer; if !LastSeen.load().justLooked(at: c) { _ = try? await Errand.run([], patience: 4) }
            let seen = LastSeen.load(), known = seen.fresh(for: c); return Now(on: known && seen.both, known: known, paired: seen.paired)
        }
    }
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: LastSeen.control, provider: Current()) { now in
            ControlWidgetToggle("Both together", isOn: now.on, action: BothIntent()) { on in
                Label(!now.known && on == now.on ? "No answer" : on ? now.paired == false ? "On" : "Both" : now.paired == nil ? "Computer only" : "Off",
                      systemImage: on && now.paired != false ? "hifispeaker.2.fill" : "hifispeaker")
            }
        }.displayName("Both together").description("Plays the computer’s sound on its speakers and the HomePod together.")
    }
}

@available(iOS 18, *)
struct PlayControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "play") { ControlWidgetButton(action: PlayPauseIntent()) { Label("Play or pause", systemImage: "playpause.fill") } }.displayName("Play or pause").description("Plays or pauses the music on your computer.")
    }
}

@available(iOS 18, *)
struct NextControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "next") { ControlWidgetButton(action: NextSongIntent()) { Label("Next song", systemImage: "forward.fill") } }.displayName("Next song").description("Skips to the next song on your computer.")
    }
}
