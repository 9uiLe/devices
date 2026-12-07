import SwiftUI

struct FloatingCapsuleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        if #available(macOS 26, *) {
            configuration.label
                .padding(.horizontal, 11)
                .background {
                    if configuration.isPressed {
                        Capsule().fill(.primary.opacity(0.12))
                    }
                }
                .glassEffect(
                    .regular.tint(prominent ? .accentColor : nil).interactive(isEnabled),
                    in: Capsule()
                )
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.5)
        } else {
            configuration.label
                .modifier(CapsuleControl(prominent: prominent, pressed: configuration.isPressed))
        }
    }
}

private struct CapsuleControl: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    let prominent: Bool
    let pressed: Bool

    func body(content: Content) -> some View {
        content
            .fontWeight(.medium)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 11)
            .frame(minHeight: 24)
            .background {
                Capsule()
                    .fill(prominent ? Color.accentColor : Color.primary.opacity(0.12))
                    .overlay {
                        Capsule().fill(.black.opacity(pressed ? 0.16 : 0))
                    }
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.5)
    }
}
