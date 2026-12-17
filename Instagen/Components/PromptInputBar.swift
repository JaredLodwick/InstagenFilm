import SwiftUI
import UIKit

struct PromptInputBar: View {
    @Binding var text: String
    // Changed: Accept a binding to the focus state so the parent can control/observe it
    var isFocused: FocusState<Bool>.Binding
    var onSubmit: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    
    // New: Controlled externally to show processing state
    var showGlow: Bool = false
    
    // MARK: - Configuration
    /// The default placeholder text to display when the input is empty.
    var placeholder: String = "Describe a custom style or edits..."
    /// A list of placeholders to cycle through. If this is non-empty, it overrides `placeholder`.
    var cyclingPlaceholders: [String] = []

    private let controlHeight: CGFloat = 44
    
    // State for cycling placeholders
    @State private var currentPlaceholderIndex: Int = 0
    
    // Pulse animation state for "Processing" text
    @State private var processingOpacity: Double = 1.0
    
    // Namespace required for Liquid Glass morphing effects
    @Namespace private var glassNamespace

    var body: some View {
        if #available(iOS 18.0, *) {
            // New Liquid Glass implementation with morphing effects
            SwiftUI.GlassEffectContainer(spacing: 20) {
                HStack(alignment: .bottom, spacing: 12) {
                    inputFieldContent
                        .frame(maxWidth: .infinity)
                        .glassEffect(nil, in: RoundedRectangle(cornerRadius: 20, style: .continuous)) // Explicit nil to resolve ambiguity
                        .glassEffectID("inputBar", in: glassNamespace)
                        .overlay {
                            if showGlow {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .intelligenceStroke()
                                    .allowsHitTesting(false)
                            }
                        }
                        .debugBorder(RoundedRectangle(cornerRadius: 20, style: .continuous))

                    // Only show the close button when the field is focused (keyboard is up)
                    // Hide close button if we are showing glow (processing state usually implies no interaction)
                    if isFocused.wrappedValue && !showGlow, let onClose {
                        Button(action: {
                            isFocused.wrappedValue = false
                            onClose()
                        }) {
                            ZStack {
                                closeButtonContent
                            }
                            .frame(width: controlHeight, height: controlHeight, alignment: .center)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .glassEffect(nil, in: Circle()) // Explicit nil to resolve ambiguity
                        .glassEffectID("closeButton", in: glassNamespace)
                        // Transition ensures the button scales in/out, aiding the morph effect
                        .transition(.scale.combined(with: .opacity))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 0)
            // Animate layout changes smoothly so the liquid glass can morph
            .animation(.spring(response: 0.4, dampingFraction: 0.75), value: isFocused.wrappedValue)
            .task(id: cyclingPlaceholders) {
                await runPlaceholderCycle()
            }
            .onChange(of: showGlow) { _, newValue in
                if newValue {
                    // Start pulsing when glow appears
                    withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                        processingOpacity = 0.3
                    }
                    // Disable focus if processing
                    isFocused.wrappedValue = false
                } else {
                    // Reset opacity when glow stops
                    withAnimation(.easeOut(duration: 0.2)) {
                        processingOpacity = 1.0
                    }
                }
            }
        } else {
            // Fallback implementation for older OS versions
            HStack(alignment: .bottom, spacing: 8) {
                GlassContainer(in: RoundedRectangle(cornerRadius: 20, style: .continuous)) {
                    inputFieldContent
                }
                .overlay {
                    if showGlow {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .intelligenceStroke()
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity)
                .debugBorder(RoundedRectangle(cornerRadius: 20, style: .continuous))

                // Only show the close button when the field is focused
                if isFocused.wrappedValue && !showGlow, let onClose {
                    GlassCircleButton(size: controlHeight, action: {
                        isFocused.wrappedValue = false
                        onClose()
                    }) {
                        closeButtonContent
                    }
                    .foregroundStyle(.white)
                    .transition(.opacity.combined(with: .scale))
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: isFocused.wrappedValue)
            .task(id: cyclingPlaceholders) {
                await runPlaceholderCycle()
            }
            .onChange(of: showGlow) { _, newValue in
                if newValue {
                    withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                        processingOpacity = 0.3
                    }
                    isFocused.wrappedValue = false
                } else {
                    withAnimation(.easeOut(duration: 0.2)) {
                        processingOpacity = 1.0
                    }
                }
            }
        }
    }
    
    // MARK: - Logic
    
    private var activePlaceholder: String {
        if showGlow {
            return "Processing"
        }
        if !cyclingPlaceholders.isEmpty {
            return cyclingPlaceholders[currentPlaceholderIndex]
        }
        return placeholder
    }
    
    private func runPlaceholderCycle() async {
        guard !cyclingPlaceholders.isEmpty else { return }
        
        // Ensure we start fresh if the list changes
        currentPlaceholderIndex = 0
        
        // Cycle continuously
        while !Task.isCancelled {
            // Wait for 3 seconds
            try? await Task.sleep(nanoseconds: 3 * 1_000_000_000)
            
            if !cyclingPlaceholders.isEmpty {
                withAnimation(.easeInOut(duration: 1.0)) {
                    currentPlaceholderIndex = (currentPlaceholderIndex + 1) % cyclingPlaceholders.count
                }
            }
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private var inputFieldContent: some View {
        ZStack(alignment: .topLeading) {
            // Animated Placeholder overlay
            // Show placeholder if text is empty OR if we are processing (override text visibility)
            if text.isEmpty || showGlow {
                Text(activePlaceholder)
                    .foregroundStyle(.white.opacity(0.6))
                    .allowsHitTesting(false)
                    .id(activePlaceholder) // Identifies string change for transition
                    .transition(.opacity)
                    .opacity(showGlow ? processingOpacity : 1.0)
            }
            
            // Actual Input Field
            // Hide the text field content visually if processing so "Processing" takes over
            if !showGlow {
                if #available(iOS 16.0, *) {
                    let noNewlineBinding = Binding<String>(
                        get: { text },
                        set: { newValue in
                            if newValue.contains("\n") {
                                text = newValue.replacingOccurrences(of: "\n", with: "")
                                onSubmit?()
                            } else {
                                text = newValue
                            }
                        }
                    )
                    TextField("", text: noNewlineBinding, axis: .vertical)
                        .lineLimit(1...8)
                        .textInputAutocapitalization(.sentences)
                        .disableAutocorrection(false)
                        .focused(isFocused)
                        .submitLabel(.go)
                        .foregroundStyle(.white)
                        .tint(.white)
                } else {
                    TextField("", text: $text)
                        .textInputAutocapitalization(.sentences)
                        .disableAutocorrection(false)
                        .focused(isFocused)
                        .submitLabel(.go)
                        .onSubmit {
                            onSubmit?()
                        }
                        .foregroundStyle(.white)
                        .tint(.white)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: controlHeight, alignment: .center)
        // Disable interaction if glow is active
        .allowsHitTesting(!showGlow)
    }

    @ViewBuilder
    private var closeButtonContent: some View {
        if UIImage(named: "close") != nil {
            Image("close")
                .resizable()
                .renderingMode(.original)
                .scaledToFit()
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: "xmark")
                .font(.system(size: 17, weight: .semibold))
        }
    }
}
