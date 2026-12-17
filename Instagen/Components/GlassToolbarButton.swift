import SwiftUI

// Legacy wrapper for GlassCircleButton - kept for backward compatibility
// Consider migrating to GlassCircleButton directly
struct GlassToolbarButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        GlassCircleButton(action: action) {
            label()
        }
        .foregroundStyle(.white)
        .debugBorder(Circle())
    }
}
