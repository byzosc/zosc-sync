import OscSyncHost
import OscSyncShared
import SwiftUI

struct SettingsPage: View {
    @ObservedObject var m: Model
    let back: () -> Void, scan: () -> Void, quit: () -> Void
    let speaker: (Panel.Page) -> Void

    var body: some View {
        // Keep navigation and quit outside the list when it needs to scroll.
        VStack(alignment: .leading, spacing: Osc.Space.s12) {
            HStack(spacing: Osc.Space.s8) {
                Button(action: back) { Icon(.back) }.buttonStyle(PanelIconStyle()).focusEffectDisabled().accessibilityLabel(Text("Back")).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings-back")
                Text("Settings").style(Osc.Style.title).accessibilityAddTraits(.isHeader)
            }
            .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .vertical) {
                page.fixedSize(horizontal: false, vertical: true)
                ScrollView { page }.scrollBounceBehavior(.basedOnSize)
            }
            HStack(spacing: Osc.Space.s8) {
                NameMark(height: Osc.Size.discSmall)
                Text(verbatim: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    .style(Osc.Style.note, Osc.Paint.inkFaint).lineLimit(1)
                Spacer(minLength: Osc.Space.s4)
                Button("Quit ZoscSync", action: quit).buttonStyle(.bare).fixedSize().accessibilityIdentifier("settings-quit")
            }
            .foregroundStyle(Osc.Paint.inkFaint)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxHeight: (NSScreen.main?.visibleFrame.height ?? 800) - Osc.Size.margin * 4, alignment: .top)
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: Osc.Size.section) {
            if !m.asSpeaker {
                Rows {
                    Button { speaker(.pod) } label: {
                        Row(icon: .speaker, name: W("Surround & calibration"),
                            note: m.state.rear ? W("Behind you") : W("Same sound")) { RowMark(icon: .forward) }
                    }.buttonStyle(RowStyle()).accessibilityIdentifier("settings-surround")
                    Button { speaker(.computer) } label: {
                        Row(icon: .computer, name: W("Computer speakers")) { RowMark(icon: .forward) }
                    }.buttonStyle(RowStyle()).accessibilityIdentifier("settings-computer")
                }
                Titled(title: "Overall delay", note: m.videoLead == nil ? nil : m.videoNote) { Choice(options: [(11025, "Short"), (22050, "Normal"), (66150, "Long")], value: m.state.latency ?? 22050) { m.send("latency \($0)") } }
                if let ms = m.movieDelay {
                    Titled(title: "Video sync", note: W("Delay the picture by about \(ms) ms for this movie.")) {
                        Button("Choose a video…") { m.chooseMovie() }
                            .buttonStyle(.quiet).disabled(m.showingMovie)
                            .accessibilityIdentifier("choose-movie")
                    }
                }
            }
            hosting
            if m.canOpenAtLogin { Rows { Toggle(isOn: Binding { m.atLogin } set: { m.setAtLogin($0) }) { Row(name: W("Open at login")) }.toggleStyle(PanelSwitchStyle()) }.onAppear { m.lookAtLogin() } }
            HStack(spacing: Osc.Space.s12) {
                Text("Language").style(Osc.Style.name)
                Spacer(minLength: Osc.Space.s8)
                Menu {
                    ForEach(Tongue.allCases, id: \.self) { language in
                        Button {
                            if language != m.tongue { m.speak(language) }
                        } label: {
                            if language == m.tongue {
                                Label { Text(verbatim: language.label) } icon: { Icon.picture(.check) }
                            } else { Text(verbatim: language.label) }
                        }.disabled(language == m.tongue)
                    }
                } label: {
                    HStack(spacing: Osc.Space.s4) {
                        Text(verbatim: m.tongue.label).style(Osc.Style.body)
                        Icon(.down, size: Osc.Size.iconSmall)
                    }
                    .padding(.horizontal, Osc.Space.s12).padding(.vertical, Osc.Space.s8)
                    .background(Osc.Paint.well, in: .capsule)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .accessibilityLabel(Text("Language")).accessibilityValue(Text(verbatim: m.tongue.label))
            }
        }
    }

    private var hosting: some View {
        Titled(title: "This Mac for others") {
            Rows {
                MacSpeakerSwitch(m: m)
                MacSharingSwitch(m: m)
                if m.open {
                    Button(action: scan) { Row(icon: .code, name: W("Use your phone as a remote")) { RowMark(icon: .forward) } }.buttonStyle(RowStyle())
                    ForEach(m.allowed, id: \.id) { d in
                        Row(icon: .phone, name: d.name) { Button { m.forget(d.id) } label: { Icon(.close, size: Osc.Size.iconSmall) }.buttonStyle(PanelIconStyle()).focusEffectDisabled().help(Text("Ask again next time")).accessibilityLabel(Text("Forget “\(d.name)”")) }
                    }
                    NewDeviceSwitch(m: m)
                }
            }
        }
    }
}

// Settings and the short path from the mixer act on the same two independent switches.
private struct MacSharingSwitch: View {
    @ObservedObject var m: Model
    var body: some View {
        Toggle(isOn: Binding { m.open } set: { m.setOpen($0) }) {
            Row(name: W("Other devices may play here"), note: m.sharingNote, bad: m.open && m.guestsBad)
        }.toggleStyle(PanelSwitchStyle()).accessibilityIdentifier("share-this-mac")
    }
}

private struct MacSpeakerSwitch: View {
    @ObservedObject var m: Model
    var body: some View {
        Toggle(isOn: Binding { m.asSpeaker } set: { m.setReceiver($0) }) {
            Row(name: W("Use this Mac as an extra speaker"), note: m.receiverNote)
        }.toggleStyle(PanelSwitchStyle()).disabled(!m.canJoin).accessibilityIdentifier("join-as-speaker")
    }
}

private struct NewDeviceSwitch: View {
    @ObservedObject var m: Model
    var body: some View {
        Toggle(isOn: Binding { m.newcomers } set: { m.setNewcomers($0) }) {
            Row(name: W("Ask about new devices"), note: W("Off: nobody new gets in, except with the code"))
        }.toggleStyle(PanelSwitchStyle())
    }
}

struct DevicesPage: View {
    @ObservedObject var m: Model
    let back: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: Osc.Size.section) {
            HStack(spacing: Osc.Space.s8) {
                Button(action: back) { Icon(.back) }.buttonStyle(PanelIconStyle()).focusEffectDisabled()
                    .accessibilityLabel(Text("Back")).keyboardShortcut(.cancelAction).accessibilityIdentifier("devices-back")
                Text("Devices").style(Osc.Style.title).accessibilityAddTraits(.isHeader)
            }
            ViewThatFits(in: .vertical) {
                directions.fixedSize(horizontal: false, vertical: true)
                ScrollView { directions }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxHeight: (NSScreen.main?.visibleFrame.height ?? 800) - Osc.Size.margin * 4, alignment: .top)
    }
    private var directions: some View {
        VStack(spacing: Osc.Size.section) {
            Titled(title: "Let other devices find this Mac",
                   note: m.guestsBad ? nil : W("On Windows, open More speakers and choose this Mac. On a phone, choose it in ZoscSync.")) {
                Rows {
                    MacSharingSwitch(m: m)
                    if m.open { NewDeviceSwitch(m: m) }
                }
            }
            Titled(title: "Add this Mac to another computer",
                   note: m.canSearchComputers ? W("Is ZoscSync open on it? Are both on the same network?") : nil) {
                Rows { MacSpeakerSwitch(m: m) }
            }
            if m.canSearchComputers {
                Button(action: m.searchComputers) {
                    Text(verbatim: m.searchingComputers ? W("Looking for your computer") : W("Search again"))
                }.buttonStyle(.quiet).disabled(m.searchingComputers)
                    .accessibilityIdentifier("search-computers")
            }
        }
    }
}

/// 用手机遥控：二维码里带一次性的钥匙，扫了就进，不用再点允许。离开这一页钥匙就作废
struct ScanPage: View {
    @ObservedObject var m: Model
    let back: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: Osc.Size.section) {
            HStack(spacing: Osc.Space.s8) {
                Button(action: leave) { Icon(.back) }.buttonStyle(PanelIconStyle()).focusEffectDisabled().accessibilityLabel(Text("Back")).keyboardShortcut(.cancelAction)
                Text("Use your phone as a remote").style(Osc.Style.title).accessibilityAddTraits(.isHeader)
            }
            if let j = m.joined {
                VStack(spacing: Osc.Space.s8) {
                    Icon(.check, size: Osc.Size.disc / 2).foregroundStyle(Osc.Paint.ink).padding(.vertical, Osc.Space.s16)
                    Text("“\(j.name)” joined with the code").style(Osc.Style.title).multilineTextAlignment(.center)
                    Sentence(text: W("From \(j.from). Not yours? Remove it")).style(Osc.Style.note, Osc.Paint.inkSoft)
                    Button("OK", action: leave).buttonStyle(.main).padding(.top, Osc.Space.s16); Button("Remove") { m.forget(j.id); leave() }.buttonStyle(.bare)
                }.frame(maxWidth: .infinity)
            } else if let u = m.page {
                VStack(spacing: Osc.Space.s12) {
                    QrCode(dots: m.invitation?.dots ?? []).frame(width: Measure.code, height: Measure.code)
                    Sentence(text: W("Scan it with your phone’s camera, on the same Wi-Fi. It works once")).style(Osc.Style.note, Osc.Paint.inkSoft)
                }.frame(maxWidth: .infinity)
                Titled(title: "Or open this in a browser") { Rows { Row(name: u.replacingOccurrences(of: "http://", with: "")) { Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u, forType: .string) }.buttonStyle(SmallButton()) } } }
            } else { Sentence(text: m.pageTrouble.isEmpty ? W("This Mac is not on your home network, so a phone can’t find it") : m.pageTrouble).style(Osc.Style.body, Osc.Paint.inkSoft).frame(maxWidth: .infinity).padding(.vertical, Osc.Space.s32) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: m.page) { while !Task.isCancelled { m.invite(); try? await Task.sleep(for: .seconds(240)) } }.onDisappear { m.uninvite() }
    }
    private func leave() { m.acknowledge(); back() }
}

/// 点音箱的名字打开：用哪个、静音、早晚
struct SpeakerPage: View {
    @ObservedObject var m: Model
    let pod: Bool, back: () -> Void
    /// 打开这一页时是多少：微调从这里往两边走
    @State private var base: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: Osc.Space.s12) {
            HStack(spacing: Osc.Space.s8) {
                Button(action: back) { Icon(.back) }.buttonStyle(PanelIconStyle()).focusEffectDisabled().accessibilityLabel(Text("Back")).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("speaker-back")
                Text(verbatim: pod ? W("Surround & calibration") : m.speakerName(pod: false)).style(Osc.Style.title).lineLimit(1).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
            }
            .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .vertical) {
                page.fixedSize(horizontal: false, vertical: true)
                ScrollView { page }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxHeight: (NSScreen.main?.visibleFrame.height ?? 800) - Osc.Size.margin * 4, alignment: .top)
    }
    private var page: some View {
        let s = m.state, l = (pod ? s.pods : s.outputs) ?? []
        return VStack(alignment: .leading, spacing: Osc.Size.section) {
            if pod { soundOptions }
            VStack(spacing: Osc.Space.s4) {
                if !m.local && !m.live && (pod ? s.pods : s.outputs) == nil { Sentence(text: W("Connect to the computer first")).style(Osc.Style.body, Osc.Paint.inkSoft).frame(maxWidth: .infinity).padding(.vertical, Osc.Space.s12) }
                else if l.isEmpty { Sentence(text: pod ? W("No other speaker found") : W("The speaker shows up here once it is connected")).style(Osc.Style.body, Osc.Paint.inkSoft).frame(maxWidth: .infinity).padding(.vertical, Osc.Space.s12) }
                // 断线前的名单仍然能选，重连时先把选择发过去。
                if !l.isEmpty { Titled(title: "Which speaker") { Rows { ForEach(l) { i in Button { if !i.on { m.send((pod ? "pod " : "output ") + i.id) } } label: { Row(name: i.name) { RowMark(icon: i.on ? .check : nil) } }.buttonStyle(RowStyle()).accessibilityAddTraits(i.on ? .isSelected : []) } } } }
                if pod, m.local || m.live { Button("Search again") { m.send("scan") }.buttonStyle(.bare) }
            }
            if let q = s.mute { Rows { Toggle(isOn: Binding { q } set: { m.send("mute \($0 ? 1 : 0)") }) { Row(name: W("Mute"), note: W("Mutes both while playing together")) }.toggleStyle(PanelSwitchStyle()) } }
        }
    }

    @ViewBuilder private var soundOptions: some View {
        let s = m.state
        Titled(title: "HomePod plays", note: s.rear ? W("For a speaker behind you. Voices stay in front, and it fills in the sound around you") : W("The same sound as the computer")) {
            Choice(options: [(false, "Same sound"), (true, "Behind you")], value: s.rear) { m.send("rear \($0 ? 1 : 0)") }
        }
        Titled(title: "Listening position", note: m.canCalibrate || m.listening ?
               W("Place the computer’s microphone where you listen. It measures when each speaker’s sound arrives.") :
               W("Play through the computer speakers and HomePod together to calibrate.")) {
            Button { m.send("calibrate") } label: {
                if m.listening { BusyLabel(text: "Getting in sync…", ink: Osc.Paint.ink) }
                else { Text(m.local ? "Let this Mac listen and adjust" : "Let the computer listen and adjust") }
            }
            .buttonStyle(.quiet).disabled(!m.canCalibrate).accessibilityIdentifier("calibrate")
        }
        if m.needsMicrophone {
            Sentence(text: W("ZoscSync only listens for its own chirps, for a few seconds. Turn on Microphone for it in Settings")).style(Osc.Style.note, Osc.Paint.inkSoft)
            Button(Face.Act.microphone.label) { m.act(.microphone) }.buttonStyle(.bare)
        } else if !m.alignWords.isEmpty {
            Sentence(text: m.alignWords).style(Osc.Style.note, s.calibration == "failed" ? Osc.Paint.alert : Osc.Paint.inkSoft)
        } else if m.canCalibrate {
            Sentence(text: W("Both play a few sounds, for about ten seconds")).style(Osc.Style.note, Osc.Paint.inkSoft)
        }
        if m.local, let previous = m.mac.sync.previousAlignment, !m.listening {
            Button { m.mac.sync.undoAlignment(); m.refresh() } label: {
                Text(verbatim: W("Restore previous delay (\(Int(previous.rounded())) ms)"))
            }.buttonStyle(.quiet).accessibilityIdentifier("undo-alignment")
        }
        if let o = s.offset {
            Titled(note: W("Hear an echo? Drag until it’s gone")) {
                FineBar(value: o, base: m.measured ?? base ?? o) { m.send("offset \($0)") }
            }.onAppear { base = o }.disabled(m.listening)
            if let b = m.measured, abs(b - o) >= 1 {
                Button("Back to automatic") { m.send("offset \(Int(b.rounded()))") }.buttonStyle(.bare).disabled(m.listening)
            }
        }
    }
}
