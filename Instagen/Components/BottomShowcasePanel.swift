import SwiftUI

struct BottomShowcasePanel: View {
    let text: String
    let onRedo: () -> Void
    let onEdit: () -> Void
    let onPrint: () -> Void
    let onShare: () -> Void

    var onRestyle: () -> Void = {}
    var showActions: Bool
    var isPrompt: Bool = false
    var isOriginalPage: Bool = false
    var onVerticalDragEnded: ((CGFloat) -> Void)? = nil

    private let actionControlHeight: CGFloat = 70

    var body: some View {
        VStack(spacing: 0) {
            if !text.isEmpty {
                Text(text)
                    .font(.system(size: 16))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(isPrompt ? .center : .leading)
                    .padding(.top, 16)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: isPrompt ? .center : .leading)
            }

            VStack(spacing: 0) {
                if isOriginalPage {
                    Button(action: onRestyle) {
                        GlassContainer(in: Capsule(), level: .clear) {
                            Text("Restyle")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: actionControlHeight, maxHeight: actionControlHeight)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                } else {
                    HStack(spacing: 16) {
                        Spacer(minLength: 0)
                        ActionCircleButton(systemOrAssetName: "redo",  title: "Redo",  action: onRedo)
                        ActionCircleButton(systemOrAssetName: "edit",  title: "Edit",  action: onEdit)
                        ActionCircleButton(systemOrAssetName: "print", title: "Print", action: onPrint)
                        ActionCircleButton(systemOrAssetName: "share", title: "Share", action: onShare)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(16)
            .opacity(showActions ? 1.0 : 0.0)
        }
        .background(
            Rectangle()
                .fill(Color.black.opacity(0.88))
                .blur(radius: 50)
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: FullScreenPanelHeightPreferenceKey.self, value: proxy.size.height)
            }
        )
        .gesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .local)
                .onEnded { value in
                    onVerticalDragEnded?(value.translation.height)
                }
        )
    }
}

struct FullScreenPanelHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
