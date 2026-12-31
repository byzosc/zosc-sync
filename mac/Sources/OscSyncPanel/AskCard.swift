import OscSyncHost
import OscSyncShared
import SwiftUI

/// 有新设备想连。弹出来的小窗和面板里用同一张，画法见 design/parts.md 第 4 节
public struct AskCard: View {
    let v: Gate.Visitor, answer: (Bool) -> Void
    /// 它不等了：号码变灰，只剩一个“好”。late：等太久没人点，不然是对方自己走了
    var gone: Gate.End?
    /// 刚弹出来的半秒点不动“允许”，免得正在点别的时误点
    @State private var ready = false
    @FocusState private var focus: Bool
    public init(_ v: Gate.Visitor, gone: Gate.End? = nil, ready: Bool = false, _ answer: @escaping (Bool) -> Void) { self.v = v; self.gone = gone; self.answer = answer; _ready = State(initialValue: ready) }

    private static func request(_ v: Gate.Visitor) -> String {
        v.sound ? W("wants to play on this Mac") : W("wants to control the sound here")
    }
    public static func announcement(_ v: Gate.Visitor) -> String {
        [W("“\(v.name)”"), request(v), v.code.map(String.init).joined(separator: " ")].joined(separator: " ")
    }
    public var body: some View {
        VStack(spacing: 0) {
            // 想放声音的，和只遥控的，问的不是一件事
            VStack(spacing: 0) {
                Text(verbatim: W("“\(v.name)”")).lineLimit(1).truncationMode(.middle)
                Text(verbatim: Self.request(v)).multilineTextAlignment(.center)
            }
            .style(Osc.Style.title).fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            Text(verbatim: v.code).style(Osc.Style.code, gone != nil ? Osc.Paint.inkFaint : Osc.Paint.ink).tracking(Osc.Style.codeTracking).padding(.vertical, Osc.Space.s20).accessibilityLabel(Text(verbatim: v.code.map(String.init).joined(separator: " ")))
            Sentence(text: gone == .late ? W("It has stopped waiting. Connect again there, and this asks again") : gone != nil ? W("It’s no longer waiting") : W("Allow it if both numbers match. You’ll only be asked once")).style(Osc.Style.note, Osc.Paint.inkSoft).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Osc.Space.s8) {
                if gone != nil { Button("OK") { answer(false) }.buttonStyle(.quiet) } else {
                    Button("Don’t allow") { answer(false) }.buttonStyle(.quiet).focused($focus)
                    Button("Allow") { answer(true) }.buttonStyle(.main).disabled(!ready)
                }
            }.padding(.top, Osc.Space.s20)
        }
        .padding(Osc.Space.s24).frame(maxWidth: .infinity)
        .onAppear { focus = true }.task { try? await Task.sleep(for: .seconds(Osc.Wait.arm)); ready = true }
    }
}
