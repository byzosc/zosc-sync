import AppIntents
import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    var date = Date(), seen = LastSeen(), fresh = false, computer: String?
    /// The computer has let this device in. Until then only the app may ask it, and there is nothing to press here
    var letIn = true
}

extension LastSeen {
    static var sample: LastSeen { var s = LastSeen(); s.title = String(localized: "Two Waves"); s.artist = String(localized: "Demo Orchestra"); s.playing = true; s.both = true; s.inSync = true; return s }
}

/// The widget as it is drawn, in every size. It lives here and not with the widgets, so that the app can show it too, for pictures.
struct WidgetFace: View {
    let entry: Entry, family: WidgetFamily
    private var seen: LastSeen { entry.seen }
    private var playing: Bool { entry.fresh && seen.playing }
    private var both: Bool { entry.fresh && seen.both }
    /// Without a computer that lets it in a tap can only open the app
    private var usable: Bool { entry.computer != nil && entry.letIn }
    /// The song, otherwise the computer
    private var title: String { !entry.fresh || seen.title.isEmpty ? playing ? String(localized: "Playing") : entry.computer ?? "ZoscSync" : seen.title }
    private var line: String {
        if entry.computer == nil { return String(localized: "Open the app to pick a computer") }
        if !entry.letIn { return String(localized: "Open the app, then click Allow on the computer") }
        if !entry.fresh { return seen.missed ? String(localized: "The computer didn’t answer") : String(localized: "Tap to see what it plays") }
        return seen.title.isEmpty ? playing ? "" : String(localized: "Nothing is playing") : seen.artist
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack { AccessoryWidgetBackground(); if !usable { Icon(.apart) } else if entry.fresh { Button(intent: SetPlayingIntent(!playing)) { Icon(playing ? .pause : .play).frame(maxWidth: .infinity, maxHeight: .infinity) }.buttonStyle(.plain).accessibilityLabel(playing ? Text("Pause") : Text("Play")) } else { Button(intent: LookIntent()) { Icon(.retry).frame(maxWidth: .infinity, maxHeight: .infinity) }.buttonStyle(.plain).accessibilityLabel(Text("Update")) } }
        case .accessoryRectangular:
            HStack {
                words; Spacer(minLength: Osc.Space.s4)
                if usable { if entry.fresh { Button(intent: SetPlayingIntent(!playing)) { Icon(playing ? .pause : .play) }.buttonStyle(.plain).accessibilityLabel(playing ? Text("Pause") : Text("Play")) } else { Button(intent: LookIntent()) { Icon(.retry) }.buttonStyle(.plain).accessibilityLabel(Text("Update")) } }
            }
        case .systemMedium:
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) { words; Spacer(minLength: Osc.Space.s8); mark }
                Spacer(minLength: Osc.Space.s8)
                HStack(spacing: Osc.Space.s8) {
                    if usable, entry.fresh {
                        key(.previous, PreviousSongIntent(), Text("Previous song")); play; key(.next, NextSongIntent(), Text("Next song")); Spacer(minLength: 0)
                        Button(intent: BothIntent(!both)) { HStack(spacing: Osc.Space.s4) { if both { Icon(.stop, size: Osc.Size.iconSmall) }; Text(both ? "Stop" : seen.paired == false ? "Start" : "Play together").font(Osc.Style.note.weight(.semibold)) }.foregroundStyle(Osc.Paint.onInk).padding(.horizontal, Osc.Space.s16).frame(minHeight: Osc.Size.hit).background(Osc.Paint.ink, in: .rect(cornerRadius: Osc.Radius.bar)) }.buttonStyle(.plain)
                    } else if usable { look }
                }
            }
        default:
            VStack(alignment: .leading, spacing: 0) {
                if usable, entry.fresh { mark; Spacer(minLength: Osc.Space.s8); words; Spacer(minLength: Osc.Space.s8); HStack(spacing: Osc.Space.s8) { play; key(.next, NextSongIntent(), Text("Next song")) } }
                else { HStack(alignment: .top, spacing: 0) { mark; Spacer(minLength: 0); if usable { look } }; Spacer(minLength: Osc.Space.s8); words }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var look: some View { key(.retry, LookIntent(), Text("Update")) }
    private var mark: some View { Icon(entry.fresh && seen.inSync ? .insync : .apart).foregroundStyle(Osc.Paint.ink).widgetAccentable() }
    private var words: some View {
        VStack(alignment: .leading, spacing: 0) { Text(verbatim: title).font(Osc.Style.name).foregroundStyle(Osc.Paint.ink).lineLimit(family == .systemSmall && entry.fresh ? 2 : 1); if !line.isEmpty { if entry.fresh, usable { Text(verbatim: line).font(Osc.Style.note).foregroundStyle(Osc.Paint.inkSoft).lineLimit(1) } else { Sentence(text: line, align: .leading).style(Osc.Style.note, Osc.Paint.inkSoft) } } }.accessibilityElement(children: .combine)
    }
    private var play: some View { key(playing ? .pause : .play, SetPlayingIntent(!playing), playing ? Text("Pause") : Text("Play")) }
    private func key(_ i: Icon.Name, _ intent: some AppIntent, _ label: Text) -> some View {
        Button(intent: intent) { Icon(i).foregroundStyle(Osc.Paint.ink).frame(width: Osc.Size.hit, height: Osc.Size.hit).background(Osc.Paint.well, in: .rect(cornerRadius: Osc.Radius.bar)) }.buttonStyle(.plain).accessibilityLabel(label)
    }
}
