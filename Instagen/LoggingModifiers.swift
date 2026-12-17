import SwiftUI

private struct ViewLifecycleLogger: ViewModifier {
    let name: String

    func body(content: Content) -> some View {
        content
            .onAppear {
                AppLogger.shared.log(.info, "Nav", "\(name) appeared")
            }
            .onDisappear {
                AppLogger.shared.log(.info, "Nav", "\(name) disappeared")
            }
    }
}

extension View {
    func logLifecycle(_ name: String) -> some View {
        modifier(ViewLifecycleLogger(name: name))
    }
}
