//
//  Toolbar.swift
//  Instagen
//
//  Created by Jared Lodwick on 1/11/26.
//

import Foundation
import SwiftUI

// MARK: - Button Styles

/// A button style that wraps content in a glass circle (for Menu labels and similar)
struct GlassCircleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .background {
                if #available(iOS 18.0, *) {
                    GlassContainer(in: Circle()) {
                        Color.clear
                    }
                } else {
                    Circle()
                        .fill(.thinMaterial)
                }
            }
            .opacity(configuration.isPressed ? 0.7 : 1.0)
            .debugBorder(Circle())
    }
}

// MARK: - Toolbar Items

/// A reusable toolbar title pill (glass capsule with text)
struct ToolbarTitlePill: View {
    enum TitleStyle {
        case small
        case medium
    }

    let title: String
    let style: TitleStyle

    private var fontSize: CGFloat {
        switch style {
        case .small: return 12
        case .medium: return 17
        }
    }

    private let pillHeight: CGFloat = 44

    var body: some View {
        if #available(iOS 18.0, *) {
            GlassContainer(in: Capsule()) {
                Text(title)
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .lineLimit(1)
                    .frame(height: pillHeight, alignment: .center)
            }
            .debugBorder(Capsule())
        } else {
            ZStack {
                Capsule().fill(.thinMaterial)
                Text(title)
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .lineLimit(1)
            }
            .frame(height: pillHeight)
            .debugBorder(Capsule())
        }
    }
}
