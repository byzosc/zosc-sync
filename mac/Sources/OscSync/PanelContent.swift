import OscSyncPanel
import SwiftUI

extension PanelLauncher {
    static func controller(_ model: Model, motion: MenuMotion, navigation: Panel.Navigation? = nil, quit: @escaping () -> Void,
                           measure: @escaping @MainActor (CGSize) -> Void) -> NSViewController {
        let content = Panel(model, navigation: navigation, quit: quit)
            .environment(motion)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in measure(size) }
            // Keep the mask aligned with the actual window during relayout.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Osc.Paint.ground)
            .clipShape(.rect(cornerRadius: Osc.Radius.card, style: .continuous))
        let controller = NSHostingController(rootView: content)
        controller.sizingOptions = [.intrinsicContentSize]
        return controller
    }
}
