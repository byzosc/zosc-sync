import SwiftUI

/// Each row belongs to a live registration. No local list or saved selection survives it.
struct ReceiverPage: View {
    @Environment(Remote.self) private var remote

    var body: some View {
        SheetPage(title: String(localized: "Additional speakers")) {
            if let list = remote.mixerReceivers {
                if let notice = remote.notice { Toast(text: notice) }
                if list.isEmpty {
                    Text("No other speakers available").style(Osc.Style.body, Osc.Paint.inkSoft)
                } else {
                    let labels = Self.labels(for: list)
                    Titled(note: remote.preparingBroadcast ? String(localized: "Select speakers for the next broadcast from this device.") :
                            String(localized: "Choose one or more. When this device stops sending sound, the selection clears.")) {
                        VStack(spacing: Osc.Space.s12) {
                            ForEach(list) { receiver in
                                ReceiverRow(receiver: receiver, name: labels[receiver.id] ?? String(localized: "Speaker"))
                                    .id(receiver.id + (remote.preparingBroadcast ? "-preview" : "-live"))
                                    .disabled(remote.preparingBroadcast && remote.startBlocked)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Display a short part of the public registration ID only where the names alone are ambiguous.
    static func labels(for list: [HostState.Receiver]) -> [String: String] {
        var labels: [String: String] = [:]
        for (name, matches) in Dictionary(grouping: list, by: { displayName($0.name) }) {
            var length = 4
            while length < 32, Set(matches.map { $0.id.suffix(length) }).count < matches.count { length += 1 }
            for r in matches { labels[r.id] = matches.count == 1 ? name : "\(name) · \(r.id.suffix(length))" }
        }
        return labels
    }

    /// Never use connection details as a fallback name.
    private static func displayName(_ raw: String) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let punctuation = CharacterSet(charactersIn: " -_’'()（）")
        let allowed = CharacterSet.alphanumerics.union(.nonBaseCharacters).union(punctuation)
        let looksLikeID = name.split(separator: " ").contains { $0.count >= 16 && $0.allSatisfy(\.isHexDigit) }
        guard !name.isEmpty, !looksLikeID, name.unicodeScalars.allSatisfy(allowed.contains) else {
            return String(localized: "Speaker")
        }
        return name
    }
}

private struct ReceiverRow: View {
    let receiver: HostState.Receiver, name: String
    @Environment(Remote.self) private var remote
    @State private var drag: Int?

    var body: some View {
        let id = receiver.id, pending = remote.receiverPending(id)
        Rows {
            Button { remote.selectReceiver(id, on: !receiver.on) } label: {
                Row(icon: .laptop, name: name) {
                    if pending { ProgressView().controlSize(.small) }
                    RowMark(icon: receiver.on ? .check : .plus)
                }
            }
            .buttonStyle(RowStyle()).disabled(pending)
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityAddTraits(receiver.on ? .isSelected : [])
            .accessibilityIdentifier("receiver-\(id)")

            HStack(spacing: Osc.Space.s12) {
                Icon(.sound).foregroundStyle(Osc.Paint.inkSoft)
                // Only the thumb follows the finger. Live values still come from the host.
                Slider(value: Binding {
                    Double(drag ?? receiver.volume)
                } set: { value in
                    let v = Int(value.rounded())
                    if drag != nil { drag = v }
                    remote.setReceiverVolume(id, to: v)
                }, in: 0...100, step: 1, onEditingChanged: { editing in
                    drag = editing ? receiver.volume : nil
                }) { Text(verbatim: name) }
                .disabled(remote.preparingBroadcast && !receiver.on)
                .accessibilityIdentifier("rvol-\(id)")
                Text(verbatim: "\(receiver.volume)").style(Osc.Style.readout).monospacedDigit()
                    .frame(minWidth: Osc.Space.s32, alignment: .trailing)
                    .accessibilityIdentifier("confirmed-volume-\(id)")
            }
            .padding(.horizontal, Osc.Size.cardPad).frame(minHeight: Osc.Size.hit)
        }
    }
}
