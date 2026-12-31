import SwiftUI

struct SettingsPage: View {
    @Environment(Remote.self) private var remote
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var name = SharedStore.deviceName
    @State private var privacy = false

    var body: some View {
        SheetPage(title: String(localized: "Settings")) {
            Titled(title: "This device is called", note: String(localized: "The computer shows this name when it asks whether to allow this device")) {
                Field(text: $name, prompt: UIDevice.current.name, id: "device-name").submitLabel(.done).onSubmit { remote.rename(name) }
            }
            Titled(title: nil, note: String(localized: "ZoscSync talks only to your own computer. No account, no ads, no tracking")) {
                Rows {
                    if remote.demo == nil { Button { remote.startDemo(); dismiss() } label: { Row(name: String(localized: "Look around without a computer")) { RowMark(icon: .forward) } }.buttonStyle(RowStyle()) }
                    Button {
                        if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                    } label: {
                        Row(name: String(localized: "Language")) {
                            let language = Bundle.main.preferredLocalizations.first ?? "en"
                            Text(verbatim: Locale(identifier: language).localizedString(forLanguageCode: String(language.prefix(2))) ?? language)
                                .style(Osc.Style.body, Osc.Paint.inkSoft)
                            RowMark(icon: .forward)
                        }
                    }.buttonStyle(RowStyle()).accessibilityIdentifier("language")
                    Button { privacy = true } label: { Row(name: String(localized: "Privacy")) { RowMark(icon: .forward) } }.buttonStyle(RowStyle()).accessibilityIdentifier("privacy")
                    Row(name: String(localized: "Version")) { Text(verbatim: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "").style(Osc.Style.readout, Osc.Paint.inkSoft) }.accessibilityElement(children: .combine)
                }
            }
        }
        .presentationDetents([.medium, .large]).onDisappear { remote.rename(name) }.sheet(isPresented: $privacy) { PrivacyPage() }
    }
}

struct AddressPage: View {
    @Environment(Remote.self) private var remote
    @Environment(\.dismiss) private var dismiss
    @State private var typed = SharedStore.computer?.address ?? SharedStore.typed
    @State private var wrong = false
    @FocusState private var focused: Bool

    var body: some View {
        SheetPage(title: String(localized: "Type an address")) {
            VStack(spacing: Osc.Space.s16) {
                VStack(alignment: .leading, spacing: Osc.Space.s8) {
                    Field(text: $typed, prompt: "192.168.1.20", id: "address", bad: wrong).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.go).focused($focused).onSubmit(go).onChange(of: typed) { wrong = false }
                    Sentence(text: wrong ? String(localized: "That isn’t an address. It looks like 192.168.1.20 or my-pc.local") : String(localized: "ZoscSync on the computer shows it. Away from home, use its Tailscale address"), align: .leading).style(Osc.Style.note, wrong ? Osc.Paint.alert : Osc.Paint.inkSoft).padding(.horizontal, Osc.Size.cardPad)
                }
                Button("Connect", action: go).buttonStyle(.main).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("connect")
            }
        }
        .presentationDetents([.medium, .large]).onAppear { focused = true }
    }

    private func go() { if HostAddress.valid(typed) { remote.pick(address: typed); dismiss() } else { wrong = true } }
}

/// The privacy policy, readable without a network. The same text belongs on the web page the App Store asks for, see store/privacy.md.
struct PrivacyPage: View {
    var body: some View {
        SheetPage(title: String(localized: "Privacy")) {
            VStack(alignment: .leading, spacing: Osc.Space.s16) {
                Text("ZoscSync does not collect, store or share anything about you.")
                Text("It connects to the computer you choose and to nothing else. That computer gets the buttons you press, the name you gave this device, and a random number by which it knows the device again.")
                Text("When you play the sound of this device on the speakers, that computer also gets the sound. It is not recorded. iOS hands over the picture on the screen as well; it is dropped at once and never leaves this device.")
                Text("The connection to the computer is not encrypted. Use it on a network you trust.")
                Text("There are no servers of ours, no accounts, no ads, no statistics and no code from others in this app.")
            }
            .style(Osc.Style.body).frame(maxWidth: .infinity, alignment: .leading)
        }
        .presentationDetents([.large])
    }
}
