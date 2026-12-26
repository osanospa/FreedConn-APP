import XCTest
@testable import R1PlusApp

final class LocalizationInventoryTests: XCTestCase {
    func testEveryCatalogEntryHasEnglishAndSpanishAndUserCopyDiffers() throws {
        let catalog = try loadCatalog()
        let strings = try XCTUnwrap(catalog["strings"] as? [String: Any])

        for (key, rawEntry) in strings {
            let entry = try XCTUnwrap(rawEntry as? [String: Any], key)
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any], key)
            let english = try value(for: "en", in: localizations, key: key)
            let spanish = try value(for: "es", in: localizations, key: key)
            XCTAssertFalse(english.isEmpty, "Empty English fallback for \(key)")
            XCTAssertFalse(spanish.isEmpty, "Missing Spanish for \(key)")
            if !LocalizationInventory.technicalEqualValueAllowlist.contains(key) {
                XCTAssertNotEqual(spanish, english, "Untranslated user-facing key: \(key)")
            }
        }
    }

    func testDynamicUserFacingInventoryExistsInCatalog() throws {
        let catalog = try loadCatalog()
        let strings = try XCTUnwrap(catalog["strings"] as? [String: Any])
        let missing = LocalizationInventory.requiredDynamicKeys.subtracting(strings.keys)
        XCTAssertTrue(missing.isEmpty, "Missing dynamic keys: \(missing.sorted())")
    }

    func testRepresentativeIntentNotificationPrivacyAndErrors() {
        let es = Locale(identifier: "es")
        XCTAssertEqual(LocalizedCopy.prepareCameraIntentTitle(locale: es), "Preparar mi cámara")
        XCTAssertEqual(L10n.text("Open Live Camera", locale: es), "Abrir cámara en vivo")
        XCTAssertEqual(LocalizedCopy.notificationTitle(locale: es), "Prepara la cámara R1-Plus")
        XCTAssertEqual(LocalizedCopy.localNetworkPrivacy(locale: es), "Conéctate a la cámara R1-Plus en su red Wi-Fi local.")
        XCTAssertEqual(L10n.text("Invalid GPSOCKET signature", locale: es), "Firma GPSOCKET no válida")
        XCTAssertEqual(L10n.text("Setting verification failed; rollback succeeded", locale: es), "Falló la verificación del ajuste; se restauró el valor anterior")
        XCTAssertEqual(L10n.text("The R1-Plus Wi-Fi passphrase is invalid.", locale: es), "La contraseña Wi-Fi de R1-Plus no es válida.")
    }

    func testPreRideCopyIsSpanishPrimaryWithEnglishFallback() {
        let es = Locale(identifier: "es")
        let en = Locale(identifier: "en")
        XCTAssertEqual(L10n.text("Check Before You Ride", locale: es), "Comprobar ahora")
        XCTAssertEqual(L10n.text("Check Before You Ride", locale: en), "Check now")
        XCTAssertEqual(
            L10n.text("Readiness check running", locale: es),
            "Comprobación en curso"
        )
        let spoken = L10n.format("Pre-ride check found a problem with: %@.", "la conexión de la cámara", locale: es)
        XCTAssertEqual(spoken, "La comprobación antes de salir encontró un problema con: la conexión de la cámara.")
        XCTAssertFalse(spoken.contains("192.168.25.1"))
    }

    private func loadCatalog() throws -> [String: Any] {
        let testFile = URL(fileURLWithPath: #filePath)
        let url = testFile
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("R1PlusApp/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func value(for language: String, in localizations: [String: Any], key: String) throws -> String {
        let localization = try XCTUnwrap(localizations[language] as? [String: Any], "\(key): \(language)")
        let unit = try XCTUnwrap(localization["stringUnit"] as? [String: Any], "\(key): \(language)")
        return try XCTUnwrap(unit["value"] as? String, "\(key): \(language)")
    }
}
