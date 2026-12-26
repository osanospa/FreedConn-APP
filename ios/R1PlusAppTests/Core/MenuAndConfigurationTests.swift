import XCTest
@testable import R1PlusApp

final class MenuAndConfigurationTests: XCTestCase {
    private let menu = """
    <Menu>
      <Setting id="0x0" name="Resolution"><Option value="1080P">Full HD</Option><Option value="720P">HD</Option></Setting>
      <Setting id="0x301" name="Wi-Fi password" />
    </Menu>
    """

    func testParsesSettingsAndOptions() throws {
        let settings = try MenuParser().parse(Data(menu.utf8))
        XCTAssertEqual(settings[0], DeviceSetting(id: 0, name: "Resolution", allowedValues: ["1080P", "720P"]))
        XCTAssertEqual(settings[1].id, 0x301)
    }

    func testEmitsNonSettingElementOpenedByParameterAttribute() throws {
        let fixture = """
        <Menu><Item parameter="0x204" name="Beep"><Choice val="on"/><Choice value="off"/></Item></Menu>
        """

        XCTAssertEqual(
            try MenuParser().parse(Data(fixture.utf8)),
            [DeviceSetting(id: 0x204, name: "Beep", allowedValues: ["on", "off"])]
        )
    }

    func testCollectsTrimmedTextFromAttributeFreeDescendants() throws {
        let fixture = """
        <Menu><Entry param="0x200" name="Frequency"><Option> 50 Hz </Option><Option>\n60 Hz\n</Option></Entry></Menu>
        """

        XCTAssertEqual(
            try MenuParser().parse(Data(fixture.utf8)).first?.allowedValues,
            ["50 Hz", "60 Hz"]
        )
    }

    func testParsesRealNestedMenuNamesAndWireIDs() throws {
        let fixture = """
        <Menu><Categories><Category><Name>Record</Name><Settings>
          <Setting><Name>Resolution</Name><ID>0x0000000</ID><Values>
            <Value><Name>1080FHD 1920x1080</Name><ID>0x00</ID></Value>
            <Value><Name>1080P 1440x1080</Name><ID>0x01</ID></Value>
          </Values></Setting>
          <Setting><Name>Exposure</Name><ID>0x0000001</ID><Values>
            <Value><Name>-1/3</Name><ID>0x07</ID></Value>
          </Values></Setting>
        </Settings></Category></Categories></Menu>
        """

        let settings = try MenuParser().parse(Data(fixture.utf8))

        XCTAssertEqual(settings[0].name, "Resolution")
        XCTAssertEqual(settings[0].allowedValues, ["1080FHD 1920x1080", "1080P 1440x1080"])
        XCTAssertEqual(settings[0].options.map(\.wireValue), [Data([0x00]), Data([0x01])])
        XCTAssertEqual(settings[1].options, [DeviceSettingOption(name: "-1/3", wireValue: Data([0x07]))])
    }

    func testRejectsMalformedMenuAndDuplicateIDsInBothFormats() {
        XCTAssertThrowsError(try MenuParser().parse(Data("<Menu>".utf8)))
        let duplicate = "<Menu><Setting id='1'/><Setting><Name>Duplicate</Name><ID>0x1</ID></Setting></Menu>"
        XCTAssertThrowsError(try MenuParser().parse(Data(duplicate.utf8)))
    }

    func testConfigurationAlwaysRedactsPassword() {
        let configuration = DeviceConfiguration(values: [
            0: Data("1080P".utf8),
            SettingPolicy.wifiPasswordID: Data("never-return-this".utf8)
        ])
        XCTAssertEqual(configuration.displayValue(for: 0), "1080P")
        XCTAssertEqual(configuration.displayValue(for: SettingPolicy.wifiPasswordID), "[REDACTED]")
        XCTAssertFalse(String(describing: configuration).contains("never-return-this"))
    }

    func testConfigurationDisplaysInvalidUTF8WithoutReplacementDecodingAndTrimsOnlyTrailingNUL() {
        let configuration = DeviceConfiguration(values: [
            0: Data([0x20, 0xFF, 0x00]),
            1: Data([0x20, 0x41, 0x20, 0x00, 0x00])
        ])

        XCTAssertEqual(configuration.displayValue(for: 0), "0x20ff")
        XCTAssertEqual(configuration.displayValue(for: 1), " A ")
        XCTAssertFalse(configuration.displayValue(for: 0)?.contains("�") == true)
    }

    func testFullSafeCatalogHasThreeCategoriesNineteenEntriesAndEighteenWritable() {
        XCTAssertEqual(SettingPolicy.cameraDescriptors.count, 19)
        XCTAssertEqual(SettingPolicy.cameraWritableIDs.count, 18)
        XCTAssertEqual(SettingPolicy.cameraDescriptors.filter { $0.category == .record }.count, 8)
        XCTAssertEqual(SettingPolicy.cameraDescriptors.filter { $0.category == .capture }.count, 7)
        XCTAssertEqual(SettingPolicy.cameraDescriptors.filter { $0.category == .system }.count, 4)
        XCTAssertFalse(SettingPolicy.cameraWritableIDs.contains(0x209))
        for id: UInt32 in [0x206, 0x207, 0x208, 0x300, 0x301] {
            XCTAssertNil(SettingPolicy.descriptor(for: id))
            XCTAssertFalse(SettingPolicy.cameraWritableIDs.contains(id))
        }
    }

    func testCameraAllowlistIntersectionUsesCentralDescriptorsAndExcludesUnsafeIDs() throws {
        let fixture = """
        <Menu>
          <Setting id="0x000" name="Device resolution"><Option value="1080P"/><Option value="720P"/></Setting>
          <Setting id="0x007" name="Device sensor"><Option value="high"/></Setting>
          <Setting id="0x200" name="Device frequency"><Option value="50 Hz"/></Setting>
          <Setting id="0x204" name="Device sounds" />
          <Setting id="0x209" name="Device screen"><Option value="off"/></Setting>
          <Setting id="0x205" name="Date format"><Option value="DD/MM/YY"/></Setting>
          <Setting id="0x206" name="Destructive"><Option value="erase"/></Setting>
          <Setting id="0x207" name="Destructive"><Option value="erase"/></Setting>
          <Setting id="0x208" name="Destructive"><Option value="erase"/></Setting>
          <Setting id="0x300" name="Wi-Fi name"><Option value="unsafe"/></Setting>
          <Setting id="0x301" name="Wi-Fi password"><Option value="unsafe"/></Setting>
          <Setting id="0x999" name="Unknown"><Option value="unsafe"/></Setting>
        </Menu>
        """

        let parsed = try MenuParser().parse(Data(fixture.utf8))
        let exposed = SettingPolicy.exposedSettings(from: parsed)

        XCTAssertEqual(exposed.map(\.id), [0x000, 0x007, 0x200, 0x204, 0x205, 0x209])
        XCTAssertEqual(exposed.first?.name, SettingPolicy.descriptor(for: 0x000)?.title)
        for id: UInt32 in [0x206, 0x207, 0x208, 0x300, 0x301, 0x999] {
            XCTAssertFalse(SettingPolicy.cameraWritableIDs.contains(id))
        }
    }

    func testEveryAllowlistedSettingHasOneCentralNonSecretDescriptor() {
        XCTAssertEqual(Set(SettingPolicy.cameraDescriptors.filter(\.isWritable).map(\.id)), SettingPolicy.cameraWritableIDs)
        XCTAssertTrue(SettingPolicy.cameraDescriptors.allSatisfy { !$0.title.isEmpty })
        XCTAssertTrue(SettingPolicy.cameraDescriptors.allSatisfy { !SettingPolicy.wifiIDs.contains($0.id) })
    }

    func testEveryDescriptorHasDistinctLocalizedHelpInEnglishAndSpanish() {
        let descriptors = SettingPolicy.cameraDescriptors
        let englishHelp = descriptors.map { $0.help(locale: Locale(identifier: "en")) }
        let spanishHelp = descriptors.map { $0.help(locale: Locale(identifier: "es")) }

        XCTAssertEqual(englishHelp.count, 19)
        XCTAssertEqual(Set(englishHelp).count, 19)
        XCTAssertEqual(Set(spanishHelp).count, 19)
        for (descriptor, help) in zip(descriptors, englishHelp) {
            XCTAssertFalse(help.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertNotEqual(help, descriptor.title)
        }
        for (english, spanish) in zip(englishHelp, spanishHelp) {
            XCTAssertFalse(spanish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertNotEqual(english, spanish)
        }
        XCTAssertTrue(SettingPolicy.descriptor(for: 0x005)?.help(locale: Locale(identifier: "en")).contains("does not switch intercom or helmet microphones") == true)
        XCTAssertTrue(SettingPolicy.descriptor(for: 0x209)?.help(locale: Locale(identifier: "en")).contains("read-only") == true)
    }

    func testEveryDescriptorHelpKeyExistsInStringCatalogInBothLanguages() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let catalogURL = testFile
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("R1PlusApp/Resources/Localizable.xcstrings")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: Any])

        for descriptor in SettingPolicy.cameraDescriptors {
            let entry = try XCTUnwrap(strings[descriptor.helpKey] as? [String: Any], descriptor.helpKey)
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any], descriptor.helpKey)
            for language in ["en", "es"] {
                let localization = try XCTUnwrap(localizations[language] as? [String: Any], "\(descriptor.helpKey): \(language)")
                let unit = try XCTUnwrap(localization["stringUnit"] as? [String: Any], "\(descriptor.helpKey): \(language)")
                let value = try XCTUnwrap(unit["value"] as? String, "\(descriptor.helpKey): \(language)")
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
