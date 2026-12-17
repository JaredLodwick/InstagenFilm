import SwiftUI
import UIKit

struct ActionCircleButton: View {
    let systemOrAssetName: String
    let title: String
    let action: () -> Void
    var backgroundColor: Color = Color(red: 0x29/255.0, green: 0x29/255.0, blue: 0x29/255.0)

    private let circleSize: CGFloat = 70
    private let iconSize: CGFloat = 24

    var body: some View {
        VStack(spacing: 8) {
            GlassCircleButton(size: circleSize, action: action) {
                ZStack {
                    if UIImage(named: systemOrAssetName) != nil {
                        Image(systemOrAssetName)
                            .resizable()
                            .renderingMode(.template)
                            .scaledToFit()
                            .frame(width: iconSize, height: iconSize)
                            .foregroundStyle(.white)
                    } else {
                        Image(systemName: systemOrAssetName)
                            .resizable()
                            .scaledToFit()
                            .frame(width: iconSize, height: iconSize)
                            .foregroundStyle(.white)
                    }
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)

            Text(title)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(.white)
                .opacity(0.95)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(maxWidth: circleSize + 6)
        }
        .frame(minWidth: circleSize, alignment: .center)
        .debugBorder(RoundedRectangle(cornerRadius: 8))
    }
}
