import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

extension Icon {
    /// 系统菜单、菜单栏要的是一张图，不是画出来的东西
    @MainActor static func template(_ n: Name, size: CGFloat = Osc.Size.icon) -> NSImage {
        let r = ImageRenderer(content: Icon(n, size: size).foregroundStyle(.black)); r.scale = 2; let i = r.nsImage ?? NSImage(); i.isTemplate = true; return i // design: 模板图只看透明度，颜色由系统给
    }
    @MainActor static func picture(_ n: Name, size: CGFloat = Osc.Size.icon) -> Image { Image(nsImage: template(n, size: size)) }
}

extension Measure {
    /// 二维码连白边多宽，跟 Windows 版一样
    static let code: CGFloat = 248
}

/// 二维码：哪些格子是黑的，四周不带白边
enum Qr {
    static func dots(_ text: String) -> [[Bool]] {
        let f = CIFilter.qrCodeGenerator(); f.message = Data(text.utf8); f.correctionLevel = "M"; guard let i = f.outputImage else { return [] }
        let w = Int(i.extent.width), h = Int(i.extent.height); var p = [UInt8](repeating: 255, count: w * h * 4); CIContext(options: [.workingColorSpace: NSNull()]).render(i, toBitmap: &p, rowBytes: w * 4, bounds: i.extent, format: .RGBA8, colorSpace: nil)
        let all = (0..<h).map { y in (0..<w).map { x in p[(y * w + x) * 4] < 128 } }, rows = all.indices.filter { all[$0].contains(true) }; guard let a = rows.first, let b = rows.last else { return [] }
        return all[a...b].map { Array($0[a...b]) } // 正方的，上下左右一样宽的边
    }
}

/// 一律浅底深点，深色里也一样，不然有的手机扫不出来。四周留四格
struct QrCode: View {
    let dots: [[Bool]]
    var body: some View {
        Canvas { c, s in
            let n = dots.count + 8, u = (min(s.width, s.height) / CGFloat(n)).rounded(.down), side = u * CGFloat(n), x0 = (s.width - side) / 2, y0 = (s.height - side) / 2; var p = Path()
            for (y, r) in dots.enumerated() { for (x, on) in r.enumerated() where on { p.addRect(CGRect(x: x0 + CGFloat(x + 4) * u, y: y0 + CGFloat(y + 4) * u, width: u, height: u)) } }
            c.fill(Path(roundedRect: CGRect(x: x0, y: y0, width: side, height: side), cornerRadius: Osc.Radius.card), with: .color(Osc.Paint.card)); c.fill(p, with: .color(Osc.Paint.ink))
        }
        .environment(\.colorScheme, .light).accessibilityElement().accessibilityLabel(Text("QR code")).accessibilityAddTraits(.isImage)
    }
}

/// 这个窗口现在看不看得见：菜单栏的面板收起来时，里面的东西其实还在
struct Watching: NSViewRepresentable {
    let changed: (Bool) -> Void
    func makeNSView(context: Context) -> Eye { Eye() }
    func updateNSView(_ v: Eye, context: Context) { v.changed = changed }
    final class Eye: NSView {
        var changed: (Bool) -> Void = { _ in }; private var token: NSObjectProtocol?, seen = false
        override func viewDidMoveToWindow() {
            token.map(NotificationCenter.default.removeObserver); token = nil; guard let w = window else { tell(false); return }
            token = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }; look()
        }
        private func look() { tell(window?.occlusionState.contains(.visible) ?? false) }
        private func tell(_ v: Bool) { if v != seen { seen = v; changed(v) } }
        deinit { token.map(NotificationCenter.default.removeObserver) }
    }
}
