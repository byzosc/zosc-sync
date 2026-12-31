import SwiftUI

/// One line to type in
struct Field: View {
    @Binding var text: String
    let prompt: String, id: String
    var bad = false
    @FocusState private var focused: Bool
    var body: some View {
        TextField(text: $text, prompt: Text(verbatim: prompt).foregroundStyle(Osc.Paint.inkSoft)) { Text(verbatim: prompt) }
            .textFieldStyle(.plain).style(Osc.Style.body).padding(.horizontal, Osc.Size.cardPad).frame(minHeight: Osc.Size.button).background(Osc.Paint.well).clipShape(.rect(cornerRadius: Osc.Radius.bar))
            .overlay { RoundedRectangle(cornerRadius: Osc.Radius.bar).stroke(bad ? Osc.Paint.alert : Osc.Paint.ink, lineWidth: Osc.Stroke.focus).opacity(focused || bad ? 1 : 0).animation(Osc.Motion.quick, value: focused) }
            .focused($focused).accessibilityIdentifier(id)
    }
}
