import SwiftUI
import UIKit

/// A reusable floating-label text field used across authentication surfaces.
struct StyledTextField<FocusKey: Hashable>: View {
    let title: String
    @Binding var text: String
    var isSecure: Bool = false

    /// Optional overrides for input traits.
    var textContentType: UITextContentType? = nil
    var keyboardType: UIKeyboardType? = nil
    var autoCapitalization: TextInputAutocapitalization = .never

    /// When true, disables gyroscope-driven tilt on the liquid metal stroke (saves perf on older devices).
    var disableGyro: Bool = false

    /// Optional external focus binding for driving focus programmatically.
    var focus: FocusState<FocusKey?>.Binding?
    var focusKey: FocusKey?

    @FocusState private var fieldIsFocused: Bool
    @State private var isPasswordVisible: Bool = false

    // Colors
    private let fill = Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0)
    private let corner: CGFloat = 12

    // Liquid metal stroke parameters
    private let lightParams = PresetStyle.light.makeParameters()
    private let mediumParams = PresetStyle.medium.makeParameters()

    // Sizing and paddings
    private let controlHeight: CGFloat = 60
    private let paddingH: CGFloat = 12
    private let paddingV: CGFloat = 8

    private let labelColor = Color(red: 0x7D / 255.0, green: 0x7D / 255.0, blue: 0x7E / 255.0)
    private let textColor = Color(red: 0xB5 / 255.0, green: 0xB5 / 255.0, blue: 0xB5 / 255.0)

    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let labelIsSmall = fieldIsFocused || hasText

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(fill)
                .overlay {
                    GeometryReader { geo in
                        LiquidMetalRectStroke(
                            width: geo.size.width,
                            height: geo.size.height,
                            cornerRadius: corner,
                            parameters: fieldIsFocused ? mediumParams : lightParams,
                            disableGyro: disableGyro
                        )
                    }
                }

            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    if !labelIsSmall {
                        Text(title)
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(labelColor)
                            .padding(.horizontal, paddingH)
                            .frame(height: controlHeight)
                            .allowsHitTesting(false)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        if labelIsSmall {
                            Text(title)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(labelColor)
                                .padding(.horizontal, paddingH)
                                .padding(.top, paddingV)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                                // Move only the small label down by 15pt without affecting the body text
                                .offset(y: 15)
                        }

                        Group {
                            if isSecure && !isPasswordVisible {
                                SecureField("", text: $text)
                                    .textContentType(textContentType ?? .password)
                            } else {
                                TextField("", text: $text)
                                    .textContentType(textContentType ?? (isSecure ? .password : .username))
                                    .keyboardType(keyboardType ?? (isSecure ? .default : .emailAddress))
                                    .textInputAutocapitalization(autoCapitalization)
                                    .autocorrectionDisabled()
                            }
                        }
                        .font(.system(size: 17))
                        .foregroundStyle(textColor)
                        .padding(.horizontal, paddingH)
                        .padding(.bottom, paddingV)
                        .focused($fieldIsFocused)
                        .applyFocusBinding(focus: focus, focusKey: focusKey)
                        .frame(height: controlHeight, alignment: .center)
                        .background(Color.clear)
                    }
                }

                if isSecure {
                    if fieldIsFocused {
                        Button {
                            isPasswordVisible.toggle()
                        } label: {
                            Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                                .resizable()
                                .scaledToFit()
                                .foregroundStyle(.white.opacity(0.4))
                                .frame(width: 22, height: 16)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 10)
                        .contentShape(Rectangle())
                        .transition(.opacity)
                    }
                } else if hasText && fieldIsFocused {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .resizable()
                            .scaledToFit()
                            .foregroundStyle(.white.opacity(0.4))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 10)
                    .contentShape(Rectangle())
                    .transition(.opacity)
                }
            }
            .frame(height: controlHeight)
            .contentShape(Rectangle())
        }
        .frame(height: controlHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            fieldIsFocused = true
        }
        .animation(.easeInOut(duration: 0.2), value: fieldIsFocused)
        .animation(.easeInOut(duration: 0.2), value: hasText)
    }
}

private extension View {
    @ViewBuilder
    func applyFocusBinding<FocusKey: Hashable>(focus: FocusState<FocusKey?>.Binding?, focusKey: FocusKey?) -> some View {
        if let focus, let focusKey {
            self.focused(focus, equals: focusKey)
        } else {
            self
        }
    }
}
