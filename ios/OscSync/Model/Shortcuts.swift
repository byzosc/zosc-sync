import AppIntents

/// Ready-made for Siri and the Shortcuts app
struct OscSyncShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayPauseIntent(), phrases: ["Play or pause with \(.applicationName)"], shortTitle: "Play or pause", systemImageName: "playpause.fill")
        AppShortcut(intent: NextSongIntent(), phrases: ["Next song with \(.applicationName)"], shortTitle: "Next song", systemImageName: "forward.fill")
        AppShortcut(intent: WhatIsPlayingIntent(), phrases: ["What’s playing on \(.applicationName)"], shortTitle: "What’s playing", systemImageName: "music.note")
    }
}
