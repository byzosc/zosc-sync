import SwiftUI

/// Keep the keyboard cue inside the control instead of outlining its
/// rectangular hit area. Settings and Back use the same press response.
struct PanelIconStyle: ButtonStyle {
    var active: Bool? = nil
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var hover = false

    func makeBody(configuration c: Configuration) -> some View {
        let down = enabled && c.isPressed
        let over = enabled && hover
        let strong = active == true
        let diameter: CGFloat = active == nil ? 28 : 30
        let target: CGFloat = active == nil ? Osc.Size.hit : 48
        let fill = strong ? Osc.Paint.ink : active == nil ? Color.clear : Osc.Paint.ground
        return c.label
            .foregroundStyle(strong ? Osc.Paint.onInk : Osc.Paint.inkSoft)
            .frame(width: diameter, height: diameter)
            .background {
                Circle().fill(fill)
                Circle().fill(strong ? Osc.Paint.onInk : Osc.Paint.ink)
                    .opacity(down ? 0.22 : over ? 0.10 : 0)
                if active == false { Circle().strokeBorder(Osc.Paint.line) }
            }
            .scaleEffect(still ? 1 : down ? 0.92 : over ? 1.055 : 1)
            .frame(width: target, height: target)
            .overlay {
                if focused {
                    Circle().strokeBorder(Osc.Paint.ink, lineWidth: 1.25)
                        .frame(width: min(target, diameter + 7), height: min(target, diameter + 7))
                }
            }
            .contentShape(.rect)
            .onHover { hover = $0 }
            .animation(still ? nil : Osc.Motion.quick, value: hover)
            .animation(still ? nil : Osc.Motion.press, value: down)
            .animation(still ? nil : Osc.Motion.quick, value: active)
    }
}

/// One capsule defines the entire edge of the switch. The moving knob
/// never changes the footprint of the row, even in a disabled state.
struct PanelSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    @FocusState private var focused: Bool

    func makeBody(configuration c: Configuration) -> some View {
        Button { c.isOn.toggle() } label: {
            HStack(spacing: Osc.Space.s12) {
                c.label.frame(maxWidth: .infinity, alignment: .leading)
                Capsule(style: .circular)
                    .fill(c.isOn ? Osc.Paint.ink : Osc.Paint.inkFaint)
                    .overlay {
                        if !c.isOn {
                            Capsule(style: .circular).fill(Osc.Paint.card).padding(Osc.Stroke.rim)
                        }
                    }
                    .overlay(alignment: .leading) {
                        let size = Osc.Size.switchHeight - 4 * Osc.Stroke.rim
                        Circle().fill(c.isOn ? Osc.Paint.onInk : Osc.Paint.inkSoft)
                            .frame(width: size, height: size)
                            .scaleEffect(c.isOn ? 1 : 0.82)
                            .offset(x: Osc.Stroke.rim * 2 + (c.isOn ? Osc.Size.switchWidth - Osc.Size.switchHeight : 0))
                    }
                    .frame(width: Osc.Size.switchWidth, height: Osc.Size.switchHeight)
                    .clipShape(.capsule(style: .circular))
                    .overlay {
                        if focused {
                            Capsule(style: .circular).strokeBorder(Osc.Paint.ink, lineWidth: 1.25).padding(-3)
                        }
                    }
                    .animation(still ? nil : Osc.Motion.quick, value: c.isOn)
            }
            .padding(.trailing, Osc.Size.cardPad)
            .overlay(alignment: .bottom) {
                Osc.Paint.line.frame(height: Osc.Stroke.hair).padding(.leading, Osc.Size.cardPad)
            }
        }
        .buttonStyle(RowStyle())
        .focused($focused)
        .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
        .focusEffectDisabled()
    }
}
