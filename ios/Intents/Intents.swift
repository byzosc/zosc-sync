import AppIntents
import WidgetKit

/// What the computer can be asked for without opening the app
struct PlayPauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or pause"
    static let description = IntentDescription("Plays or pauses the music on your computer.")
    func perform() async throws -> some IntentResult { try await go("toggle"); return .result() }
}

/// For the button in the widget: it does what its symbol says. "Play or pause" could do the opposite when the widget's news is old.
struct SetPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or pause"
    static let isDiscoverable = false
    @Parameter(title: "On") var play: Bool
    init() {}
    init(_ on: Bool) { play = on }
    func perform() async throws -> some IntentResult { try await go(play ? "play" : "pause"); return .result() }
}

/// For the button in a widget that knows nothing: ask, and change nothing
struct LookIntent: AppIntent {
    static let title: LocalizedStringResource = "Update"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult { try await go(nil); return .result() }
}

struct NextSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Next song"
    static let description = IntentDescription("Skips to the next song on your computer.")
    func perform() async throws -> some IntentResult { try await go("next"); return .result() }
}

struct PreviousSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous song"
    static let description = IntentDescription("Goes back one song on your computer.")
    func perform() async throws -> some IntentResult { try await go("prev"); return .result() }
}

/// On: the computer's sound comes from its speakers and the HomePod together
struct BothIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Play together"
    static let description = IntentDescription("Plays the computer’s sound on its speakers and the HomePod together.")
    @Parameter(title: "On") var value: Bool
    init() {}
    init(_ on: Bool) { value = on }
    func perform() async throws -> some IntentResult { try await go(value ? "on" : "off"); return .result() }
}

enum WhichSpeaker: String, AppEnum {
    case homePod, computer
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Speaker"
    static let caseDisplayRepresentations: [WhichSpeaker: DisplayRepresentation] = [.homePod: "HomePod", .computer: "Computer speakers"]
}

struct VolumeIntent: AppIntent {
    static let title: LocalizedStringResource = "Set volume"
    static let description = IntentDescription("Sets how loud the HomePod or the computer’s speakers are.")
    @Parameter(title: "Speaker", default: .homePod) var speaker: WhichSpeaker
    @Parameter(title: "Volume", default: 30, inclusiveRange: (0, 100)) var percent: Int
    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$speaker) to \(\.$percent)%") }
    func perform() async throws -> some IntentResult { try await go("\(speaker == .homePod ? "podvol" : "speaker") \(percent)"); return .result() }
}

struct WhatIsPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "What’s playing"
    static let description = IntentDescription("Tells which song is playing on your computer.")
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let s = try await Errand.run([]), m = s.media
        let text = [m?.title, m?.artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return text.isEmpty || m?.playing != true ? .result(value: text, dialog: "Nothing is playing") : .result(value: text, dialog: "\(text)")
    }
}

private func go(_ command: String?) async throws {
    defer { WidgetCenter.shared.reloadAllTimelines(); if #available(iOS 18, *) { ControlCenter.shared.reloadAllControls() } }
    try await Errand.run(command.map { [$0] } ?? [])
}
