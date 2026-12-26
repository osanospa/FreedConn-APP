import XCTest
@testable import R1PlusApp

final class LayoutAccessibilityTests: XCTestCase {
    func testRepresentativeSurfacesDeclareNarrowAndAccessibilityLayouts() {
        let scenarios = LayoutVerificationScenario.required
        let surfaces = Set(scenarios.map(\.surface))

        XCTAssertEqual(surfaces, Set(LayoutVerificationSurface.allCases))
        for surface in LayoutVerificationSurface.allCases {
            let entries = scenarios.filter { $0.surface == surface }
            XCTAssertTrue(entries.contains(where: { $0.width == 320 && $0.contentSize == .accessibility5 }))
            XCTAssertTrue(entries.contains(where: { $0.colorScheme == .dark && $0.increasedContrast }))
        }
    }

    func testRideConsoleAvoidsFixedHorizontalHeaderAtAccessibilitySizes() {
        XCTAssertEqual(LayoutPolicy.axis(for: .accessibility5), .vertical)
        XCTAssertEqual(LayoutPolicy.axis(for: .large), .horizontal)
        XCTAssertGreaterThanOrEqual(LayoutPolicy.minimumTouchTarget, 44)
    }

    func testRideMatchesApprovedVisibleHierarchyAndTruthfulCount() throws {
        let view = try featureSource("Ride/RideConsoleView.swift")
        let state = try featureSource("Ride/RideConsoleState.swift")

        XCTAssertTrue(view.contains("state.readiness.isFullyReady ? \"Ready to ride\" : \"Review the camera\""))
        XCTAssertTrue(view.contains("Text(\"Checked just now\")"))
        XCTAssertTrue(view.contains("Text(state.prepareReminder.title)"))
        XCTAssertTrue(view.contains("Automatic checks · audio alert if needed"))
        XCTAssertTrue(state.contains("\"%1$d / %2$d\""))
        XCTAssertTrue(state.contains("title: L10n.text(\"Check Before You Ride\")"))
        XCTAssertEqual(RideConsoleState.initial.readiness.items.map(\.title), ["Camera", "Mode", "microSD", "Audio"])
        XCTAssertEqual(ReadinessSummary(items: RideConsoleState.initial.readiness.items).compactStatusText, "0 / 4")
    }

    func testStorageReadinessShowsOnlyLocalizedUsedGBAndTruthfulAccessibility() throws {
        XCTAssertEqual(AppStateMapper.storageUsedGB(usedBytes: 22_972 * 1_024, locale: Locale(identifier: "es")), "0,02 GB")
        XCTAssertEqual(AppStateMapper.storageUsedGB(usedBytes: 22_972 * 1_024, locale: Locale(identifier: "en")), "0.02 GB")
        let testFile = URL(fileURLWithPath: #filePath)
        let sourceURL = testFile
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("R1PlusApp/Features/Ride/RideConsoleView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        XCTAssertFalse(source.contains("R1-Plus does not report total capacity."))
        XCTAssertTrue(source.contains("microSD storage"))
        XCTAssertTrue(source.contains("Used %@"))
        XCTAssertFalse(source.localizedCaseInsensitiveContains("free space"))
    }

    func testLibraryMatchesApprovedSummaryMenuAndDayHierarchy() throws {
        let source = try featureSource("Library/LibraryView.swift")

        XCTAssertTrue(source.contains("Text(\"Recordings\")"))
        XCTAssertTrue(source.contains("Text(remoteItems.isEmpty ? \"Local videos · opening frame\" : \"iPhone and intercom recordings\")"))
        XCTAssertTrue(source.contains("private var presentationMenu: some View"))
        XCTAssertTrue(source.contains("daySelector(days: days, activeDay: activeDay)"))
        XCTAssertTrue(source.contains(".pickerStyle(.segmented)"))
        XCTAssertTrue(source.contains("case let .remote(item): Self.remoteTitle(for: item.timestamp)"))
        XCTAssertFalse(source.contains("Source: %@"))
        XCTAssertTrue(source.contains("Image(systemName: remoteItem == nil ? \"video\" : \"video.fill\")"))
        XCTAssertEqual(LibraryPresentation.smallGrid.columnCount, 5)
        XCTAssertEqual(LibraryPresentation.mediumGrid.columnCount, 4)
        XCTAssertEqual(LibraryPresentation.largeGrid.columnCount, 3)
    }

    func testDeviceMatchesApprovedStatusAndActionModules() throws {
        let source = try featureSource("DeviceUI/DeviceView.swift")

        for copy in ["Status and compatible controls", "GPSOCKET", "Local control", "RTSP UDP", "MJPEG preview", "Bluetooth", "Verified profiles", "Diagnostics", "Configuration"] {
            XCTAssertTrue(source.contains("\"\(copy)\""), copy)
        }
        XCTAssertTrue(source.contains("CameraSettingsSheet"))
        XCTAssertTrue(source.contains("Text(\"Menu settings\")"))
        XCTAssertTrue(source.contains("Button(\"Close\")"))
        XCTAssertTrue(source.contains("Button(\"Save\")"))
        XCTAssertTrue(source.contains("DiagnosticsSheet"))
        XCTAssertFalse(source.contains("Text(\"Battery\")"))
        XCTAssertFalse(source.contains("Check BLE"))
        XCTAssertFalse(source.contains("Set up connection"))
        XCTAssertFalse(source.localizedCaseInsensitiveContains("iphone battery"))
    }

    func testMoreMatchesExactlySixApprovedRowsAndRoutesSheets() throws {
        let source = try featureSource("Settings/SettingsView.swift")
        for copy in ["Tools", "Connection, settings, and automation", "Connection", "Set up and verify", "Configuration", "Apply when connected", "Audio alert", "Output selected by iOS", "Automation", "Prepare My Camera", "Export report", "Sanitized status and diagnostics", "Local storage", "Captures from this app"] {
            XCTAssertTrue(source.contains("\"\(copy)\""), copy)
        }
        XCTAssertTrue(source.contains("SettingsPrimaryRow"))
        XCTAssertTrue(source.contains("setUpConnection()"))
        XCTAssertTrue(source.contains("reusableDeviceView.configurationSheet"))
        XCTAssertTrue(source.contains("AutomationGuidanceSheet"))
        XCTAssertTrue(source.contains("Text(\"Password in local Keychain. No Bluetooth camera control or unverified recording.\")"))
        XCTAssertTrue(source.contains("Text(\"\\(value) ·\")"))
        XCTAssertEqual(source.components(separatedBy: "SettingsPrimaryRow(").count - 1, 6)
        let mainPage = try XCTUnwrap(source.components(separatedBy: "private enum SettingsSheet").first)
        XCTAssertFalse(mainPage.contains("Section(\"Connections\")"))
        XCTAssertFalse(mainPage.contains("Section(\"Assisted automation\")"))
        XCTAssertFalse(mainPage.contains("Section(\"Audio alert\")"))
    }

    func testSettingHelpControlsUseAccessibleCompactTouchTargets() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let sourceURL = testFile
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("R1PlusApp/Features/DeviceUI/DeviceView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        XCTAssertTrue(source.contains("@State private var expandedSettingHelpID: UInt32?"))
        XCTAssertTrue(source.contains("Text(setting.title)\n            settingHelpButton"))
        XCTAssertTrue(source.contains("Image(systemName: \"questionmark.circle\")"))
        XCTAssertTrue(source.contains(".symbolVariant(isExpanded ? .fill : .none)"))
        XCTAssertTrue(source.contains(".font(.system(size: 23, weight: .regular))"))
        XCTAssertTrue(source.contains(".foregroundStyle(isExpanded ? Color.accentColor : Color.secondary)"))
        XCTAssertTrue(source.contains(".frame(width: 44, height: 44, alignment: .leading)"))
        XCTAssertTrue(source.contains("L10n.format(isExpanded ? \"Hide help for %@\" : \"Show help for %@\", setting.title)"))
        XCTAssertTrue(source.contains(".background(R1Design.groupedSurface, in: RoundedRectangle"))
        XCTAssertTrue(source.contains("expandedSettingHelpID = expandedSettingHelpID == setting.parameterID ? nil : setting.parameterID"))
    }

    func testPrimaryTabsHaveLocalizedLabelsAndDistinctRealSymbols() {
        XCTAssertEqual(PrimaryTab.allCases.map(\.titleKey), ["Ride", "Library", "Device", "More"])
        XCTAssertEqual(PrimaryTab.allCases.map(\.systemImage), ["road.lanes", "rectangle.stack.fill", "camera.fill", "ellipsis.circle.fill"])
        XCTAssertEqual(Set(PrimaryTab.allCases.map(\.systemImage)).count, 4)
    }

    func testNativeIOSVisualSystemUsesSystemBlueGroupedSurfacesAndLargeTitles() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let appRoot = testFile
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("R1PlusApp")

        let design = try String(contentsOf: appRoot.appendingPathComponent("DesignSystem/R1DesignSystem.swift"), encoding: .utf8)
        XCTAssertTrue(design.contains("Color(uiColor: .systemBlue)"))
        XCTAssertTrue(design.contains("Color(uiColor: .secondarySystemGroupedBackground)"))
        XCTAssertTrue(design.contains("Color(uiColor: .tertiarySystemGroupedBackground)"))
        XCTAssertFalse(design.contains("Color(red: 0.37, green: 0.62, blue: 0.63)"))
        XCTAssertEqual(LayoutPolicy.destinationTitleKeys, ["Ride", "Library", "Device", "More"])
        XCTAssertEqual(LayoutPolicy.groupedCornerRadius, 16)
        XCTAssertTrue(LayoutPolicy.mediaCornerRadiusRange.contains(R1Design.mediaCornerRadius))
        XCTAssertTrue(LayoutPolicy.usesNativeTintOnlyTabSelection)

        let expectedTitles = [
            "Features/Ride/RideConsoleView.swift": "Ride",
            "Features/Library/LibraryView.swift": "Library",
            "Features/DeviceUI/DeviceView.swift": "Device",
            "Features/Settings/SettingsView.swift": "More"
        ]
        for (path, title) in expectedTitles {
            let source = try String(contentsOf: appRoot.appendingPathComponent(path), encoding: .utf8)
            XCTAssertTrue(source.contains(".navigationTitle(\"\(title)\")"), path)
            XCTAssertTrue(source.contains(".navigationBarTitleDisplayMode(.large)"), path)
        }

        let ride = try String(contentsOf: appRoot.appendingPathComponent("Features/Ride/RideConsoleView.swift"), encoding: .utf8)
        XCTAssertFalse(ride.contains("LinearGradient"))
        XCTAssertFalse(ride.contains("uppercased()"))
        XCTAssertTrue(ride.contains("cornerRadius: R1Design.mediaCornerRadius"))
    }

    func testRefreshActionsUseNativeTextToolbars() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let appRoot = testFile
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("R1PlusApp/Features")
        let library = try String(contentsOf: appRoot.appendingPathComponent("Library/LibraryView.swift"), encoding: .utf8)
        let device = try String(contentsOf: appRoot.appendingPathComponent("DeviceUI/DeviceView.swift"), encoding: .utf8)

        XCTAssertTrue(library.contains("Button(\"Refresh\", action: retry)"))
        XCTAssertTrue(device.contains("Button(\"Refresh\", action: refresh)"))
        XCTAssertFalse(device.contains("Label(\"Refresh device\", systemImage: \"arrow.clockwise\")"))
    }

    @MainActor
    func testMoreActionsUseInjectedClosures() {
        var connectionInvocations = 0
        var audioInvocations = 0
        var reportInvocations = 0
        var storageInvocations = 0
        let view = SettingsView(
            state: .initial,
            deviceState: .initial,
            setUpConnection: { connectionInvocations += 1 },
            selectSetting: { _, _ in },
            testAudioAlert: { audioInvocations += 1 },
            exportSanitizedReport: { reportInvocations += 1 },
            showLocalStorage: { storageInvocations += 1 }
        )

        view.setUpConnection()
        view.testAudioAlert()
        view.exportSanitizedReport()
        view.showLocalStorage()

        XCTAssertEqual(connectionInvocations, 1)
        XCTAssertEqual(audioInvocations, 1)
        XCTAssertEqual(reportInvocations, 1)
        XCTAssertEqual(storageInvocations, 1)
    }

    private func featureSource(_ path: String) throws -> String {
        let testFile = URL(fileURLWithPath: #filePath)
        let sourceURL = testFile
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("R1PlusApp/Features")
            .appendingPathComponent(path)
        return try String(contentsOf: sourceURL, encoding: .utf8)
    }
}
