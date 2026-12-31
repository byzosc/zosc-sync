import SwiftUI

/// Things to open or choose, on one card with hairlines in between. Every row draws the line below itself; the last one is cut off.
struct Rows<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { VStack(spacing: 0) { content }.padding(.bottom, -Osc.Stroke.hair).background(Osc.Paint.card).clipShape(.rect(cornerRadius: Osc.Radius.bar)) }
}
private struct RowLine: View { var body: some View { Osc.Paint.line.frame(height: Osc.Stroke.hair).padding(.leading, Osc.Size.cardPad) } }

struct Row<Trailing: View>: View {
    var icon: Icon.Name?
    let name: String
    var note = "", bad = false
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: Osc.Space.s12) {
            if let icon { Icon(icon).foregroundStyle(Osc.Paint.ink) }
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: name).style(Osc.Style.name)
                if !note.isEmpty { Text(verbatim: note).style(Osc.Style.note, bad ? Osc.Paint.alert : Osc.Paint.inkSoft) }
            }
            Spacer(minLength: 0)
            trailing
        }
        .multilineTextAlignment(.leading).padding(.horizontal, Osc.Size.cardPad).padding(.vertical, Osc.Space.s8).frame(maxWidth: .infinity, minHeight: Osc.Size.row, alignment: .leading)
            .overlay(alignment: .bottom) { RowLine() }
    }
}
extension Row where Trailing == EmptyView { init(icon: Icon.Name? = nil, name: String, note: String = "", bad: Bool = false) { self.init(icon: icon, name: name, note: note, bad: bad) { EmptyView() } } }

/// The mark at the end of the row that is in use, and the arrow of one that leads on
struct RowMark: View {
    let icon: Icon.Name?
    var body: some View { if let icon { Icon(icon, size: icon == .forward ? Osc.Size.iconSmall : Osc.Size.icon).foregroundStyle(icon == .forward ? Osc.Paint.inkFaint : Osc.Paint.ink) } }
}

struct RowStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View { c.label.contentShape(.rect).overlay { Pressed(on: c.isPressed) }.opacity(enabled ? 1 : Osc.Alpha.disabled) }
}

/// A heading, a card, and what there is to know about it underneath
struct Titled<Content: View>: View {
    var title: LocalizedStringKey?
    var note: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: Osc.Space.s8) {
            if let title { Text(title).style(Osc.Style.note, Osc.Paint.inkSoft).padding(.horizontal, Osc.Size.cardPad).accessibilityAddTraits(.isHeader) }
            content
            if let note { Sentence(text: note, align: .leading).style(Osc.Style.note, Osc.Paint.inkSoft).padding(.horizontal, Osc.Size.cardPad) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// On is filled with ink, off is only a rim with a smaller knob
struct SwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration c: Configuration) -> some View {
        Button { c.isOn.toggle() } label: {
            HStack(spacing: Osc.Space.s12) {
                c.label.frame(maxWidth: .infinity, alignment: .leading) // a Spacer beside it would take half of the width, and long words would break too early
                Capsule().fill(c.isOn ? Osc.Paint.ink : .clear).overlay { Capsule().strokeBorder(c.isOn ? Osc.Paint.ink : Osc.Paint.inkFaint, lineWidth: Osc.Stroke.rim) }
                    .overlay(alignment: c.isOn ? .trailing : .leading) { Circle().fill(c.isOn ? Osc.Paint.onInk : Osc.Paint.inkSoft).scaleEffect(c.isOn ? 1 : 0.8).padding(Osc.Stroke.rim * 2) }
                    .frame(width: Osc.Size.switchWidth, height: Osc.Size.switchHeight).animation(still ? nil : Osc.Motion.shift, value: c.isOn)
            }
            .padding(.trailing, Osc.Size.cardPad).overlay(alignment: .bottom) { RowLine() } // the line of the row in it ends before the switch
        }
        .buttonStyle(RowStyle()).accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
    }
}

/// Two or three things of which one is on
struct Choice<Value: Hashable>: View {
    let options: [(Value, LocalizedStringKey)], value: Value, pick: (Value) -> Void
    @Namespace private var place
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let all = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        all {
            ForEach(options, id: \.0) { v, name in
                Button { pick(v) } label: {
                    Text(name).style(Osc.Style.body, v == value ? Osc.Paint.ink : Osc.Paint.inkSoft).multilineTextAlignment(.center).padding(.horizontal, Osc.Space.s8).frame(maxWidth: .infinity, minHeight: Osc.Size.hit)
                        .background { if v == value { RoundedRectangle(cornerRadius: Osc.Radius.bar - Osc.Space.s4).fill(Osc.Paint.chosen).matchedGeometryEffect(id: "on", in: place) } }
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless).accessibilityAddTraits(v == value ? .isSelected : [])
            }
        }
        .padding(Osc.Space.s4).background(Osc.Paint.well).clipShape(.rect(cornerRadius: Osc.Radius.bar)).opacity(enabled ? 1 : Osc.Alpha.disabled).animation(still ? nil : Osc.Motion.shift, value: value)
    }
}
