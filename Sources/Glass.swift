import SwiftUI

// Use a single regular glass surface for a detached control group. System
// popovers already supply their own material. Never blur the image underneath.
private struct SnapControlSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius:radius,style:.continuous)
        if opaque {
            content.background(Color(nsColor:.windowBackgroundColor),in:shape)
                .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.55 : 0.2)))
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular,in:shape)
            } else {
                content.background(.regularMaterial,in:shape)
                    .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.12)))
            }
            #else
            content.background(.regularMaterial,in:shape)
                .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.12)))
            #endif
        }
    }
}

extension View {
    func snapControlSurface(radius: CGFloat = 22) -> some View {
        modifier(SnapControlSurface(radius:radius))
    }

    @ViewBuilder func snapGlassAction(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) }
            else { buttonStyle(.glass) }
        } else if prominent { buttonStyle(.borderedProminent) }
        else { buttonStyle(.bordered) }
        #else
        if prominent { buttonStyle(.borderedProminent) }
        else { buttonStyle(.bordered) }
        #endif
    }

    @ViewBuilder func snapGlassGroup() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing:6) { self }
        } else { self }
        #else
        self
        #endif
    }
}
