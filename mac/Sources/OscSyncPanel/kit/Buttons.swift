import SwiftUI

/// The button of design/parts.md: at most one main button per screen, quiet ones for stop and cancel, plain ones are only words
struct OscButton: ButtonStyle {
    enum Kind { case main, quiet, plain }
    var kind = Kind.main
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration c: Configuration) -> some View {
        c.label.style(Osc.Style.name, kind == .main ? Osc.Paint.onInk : Osc.Paint.ink).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) // rather another line than three dots
            .padding(.horizontal, Osc.Size.cardPad).padding(.vertical, Osc.Space.s8).frame(maxWidth: .infinity, minHeight: Osc.Size.button)
            .background(kind == .main ? Osc.Paint.ink : kind == .quiet ? Osc.Paint.well : .clear)
            .overlay { Pressed(on: c.isPressed, color: kind == .main ? Osc.Paint.onInk : Osc.Paint.ink) }
            .clipShape(.rect(cornerRadius: Osc.Radius.bar)).contentShape(.rect(cornerRadius: Osc.Radius.bar))
            .opacity(enabled ? 1 : Osc.Alpha.disabled)
    }
}
/// Small and quiet, at the end of a line
struct SmallButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.style(Osc.Style.note.weight(.semibold)).padding(.horizontal, Osc.Space.s16).frame(minHeight: Osc.Size.buttonSmall).background(Osc.Paint.well).overlay { Pressed(on: c.isPressed) }
            .clipShape(.rect(cornerRadius: Osc.Radius.bar)).contentShape(.rect).opacity(enabled ? 1 : Osc.Alpha.disabled)
    }
}

extension ButtonStyle where Self == OscButton {
    static var main: OscButton { OscButton() }
    static var quiet: OscButton { OscButton(kind: .quiet) }
    static var bare: OscButton { OscButton(kind: .plain) }
}

/// A veil of the text's own colour while a finger is down, and on the Mac a thinner one while the pointer is over it
struct Pressed: View {
    let on: Bool
    var color = Osc.Paint.ink
    #if os(macOS)
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    private var veil: Double { on ? Osc.Alpha.press : over && enabled ? Osc.Alpha.hover : 0 }
    #else
    private var veil: Double { on ? Osc.Alpha.press : 0 }
    #endif

    var body: some View {
        let v = color.opacity(veil).animation(on ? Osc.Motion.press : Osc.Motion.quick, value: veil).allowsHitTesting(false)
        #if os(macOS)
        v.background { Pointer { over = $0 } }
        #else
        v
        #endif
    }
}

/// Just an icon to press: no background until a finger is on it
struct KeyStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.foregroundStyle(Osc.Paint.ink).frame(minWidth: Osc.Size.hit, minHeight: Osc.Size.hit).overlay { Pressed(on: c.isPressed) }
            .clipShape(.rect(cornerRadius: Osc.Radius.bar)).contentShape(.rect(cornerRadius: Osc.Radius.bar)).opacity(enabled ? 1 : Osc.Alpha.disabled)
    }
}

/// What a button says, with a sign before it
struct SignLabel: View {
    let icon: Icon.Name, text: LocalizedStringKey
    var body: some View { HStack(spacing: Osc.Space.s8) { Icon(icon); Text(text) } }
}

/// A button that has been pressed and is still at it: same size, the small disc, and what is happening
struct BusyLabel: View {
    let text: LocalizedStringKey
    /// The color of the words on that button: Osc.Paint.ink on a quiet one
    var ink = Osc.Paint.onInk
    @State private var disc = SyncDisc()
    var body: some View { HStack(spacing: Osc.Space.s12) { SyncDiscView(disc, size: Osc.Size.discSmall, rest: ink, sync: ink); Text(text) }.onAppear { disc.set(.drift) } }
}
