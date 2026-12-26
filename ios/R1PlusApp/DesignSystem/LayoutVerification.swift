import Foundation
import SwiftUI

enum LayoutVerificationSurface: String, CaseIterable, Sendable {
    case ride, device, library, more, setupSheet, settingConfirmation
    case bluetoothUnavailable, bluetoothError, bluetoothBattery
}

struct LayoutVerificationScenario: Equatable, Sendable {
    let surface: LayoutVerificationSurface
    let width: CGFloat
    let contentSize: DynamicTypeSize
    let colorScheme: ColorScheme
    let increasedContrast: Bool

    static let required: [Self] = LayoutVerificationSurface.allCases.flatMap { surface in
        [
            Self(surface: surface, width: 393, contentSize: .large, colorScheme: .light, increasedContrast: false),
            Self(surface: surface, width: 320, contentSize: .accessibility5, colorScheme: .light, increasedContrast: false),
            Self(surface: surface, width: 393, contentSize: .accessibility5, colorScheme: .dark, increasedContrast: true)
        ]
    }
}

enum LayoutAxis: Equatable, Sendable { case horizontal, vertical }

enum LayoutPolicy {
    static let minimumTouchTarget: CGFloat = 44
    static let rideReadinessColumnCount = 2
    static let destinationTitleKeys = ["Ride", "Library", "Device", "More"]
    static let groupedCornerRadius: CGFloat = 16
    static let mediaCornerRadiusRange: ClosedRange<CGFloat> = 16...18
    static let usesNativeTintOnlyTabSelection = true

    static func axis(for size: DynamicTypeSize) -> LayoutAxis {
        size.isAccessibilitySize ? .vertical : .horizontal
    }
}
