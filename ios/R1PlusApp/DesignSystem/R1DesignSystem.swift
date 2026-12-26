import SwiftUI

enum R1Design {
    static let accent = Color(uiColor: .systemBlue)
    static let cornerRadius: CGFloat = 16
    static let mediaCornerRadius: CGFloat = 18
    static let sectionSpacing: CGFloat = 18
    static let groupedSurface = Color(uiColor: .secondarySystemGroupedBackground)
    static let raisedGroupedSurface = Color(uiColor: .tertiarySystemGroupedBackground)
    static let separator = Color(uiColor: .separator)
}

struct PremiumSurfaceModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(reduceTransparency ? R1Design.groupedSurface : R1Design.groupedSurface.opacity(0.94))
            .clipShape(RoundedRectangle(cornerRadius: R1Design.cornerRadius, style: .continuous))
            .overlay(alignment: .bottom) {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: R1Design.cornerRadius, style: .continuous)
                        .stroke(R1Design.separator, lineWidth: 1)
                }
            }
    }
}

extension View {
    func premiumSurface() -> some View { modifier(PremiumSurfaceModifier()) }
}

struct StatusPill: View {
    let text: String
    let systemImage: String
    var tint: Color = R1Design.accent

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().stroke(Color.primary.opacity(0.16)) }
            .accessibilityElement(children: .combine)
    }
}
