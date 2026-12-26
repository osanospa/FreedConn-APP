import XCTest
@testable import R1PlusApp

final class LocalizationTests: XCTestCase {
    func testSpanishIsCompleteForRepresentativeUserFacingCopyAndEnglishFallsBack() {
        let spanish = Locale(identifier: "es")
        let english = Locale(identifier: "en")

        XCTAssertEqual(L10n.text("Ride", locale: spanish), "Ruta")
        XCTAssertEqual(L10n.text("Device", locale: spanish), "Dispositivo")
        XCTAssertEqual(L10n.text("Library", locale: spanish), "Biblioteca")
        XCTAssertEqual(L10n.text("More", locale: spanish), "Más")
        XCTAssertEqual(L10n.text("Ride", locale: english), "Ride")
        XCTAssertEqual(L10n.text("Device", locale: english), "Device")
    }

    func testSpanishRepresentativeScreensContainNoEnglishPresentationCopy() {
        let spanish = Locale(identifier: "es")
        let keys = [
            "Set up connection", "Camera settings", "Bluetooth capability",
            "No local captures", "Connections", "Privacy", "Set Up R1-Plus"
        ]

        let rendered = keys.map { L10n.text($0, locale: spanish) }
        XCTAssertEqual(rendered, [
            "Configurar conexión", "Ajustes de cámara", "Capacidad Bluetooth",
            "No hay capturas locales", "Conexiones", "Privacidad", "Configurar R1-Plus"
        ])
        XCTAssertFalse(rendered.contains(where: keys.contains))
    }

    func testPluralAndInterpolationUseSpanishGrammarAndPreserveTechnicalValues() {
        let spanish = Locale(identifier: "es")

        XCTAssertEqual(L10n.readiness(ready: 1, total: 1, locale: spanish), "1 de 1 listo")
        XCTAssertEqual(L10n.readiness(ready: 2, total: 4, locale: spanish), "2 de 4 listos")
        XCTAssertEqual(
            L10n.settingConfirmation(title: "Resolución de video", oldValue: "720P", newValue: "1080P", locale: spanish),
            "Ajuste: Resolución de video\nActual: 720P\nNuevo: 1080P"
        )
    }

    func testAutomationNotificationAndPrivacyCopyAreLocalized() {
        let spanish = Locale(identifier: "es")
        let english = Locale(identifier: "en")

        XCTAssertEqual(LocalizedCopy.notificationTitle(locale: spanish), "Prepara la cámara R1-Plus")
        XCTAssertEqual(LocalizedCopy.prepareCameraIntentTitle(locale: spanish), "Preparar mi cámara")
        XCTAssertEqual(LocalizedCopy.bluetoothPrivacy(locale: spanish), "Comprueba si tu R1-Plus ofrece un servicio Bluetooth compatible accesible para la app.")
        XCTAssertEqual(LocalizedCopy.prepareCameraIntentTitle(locale: english), "Prepare My Camera")
        XCTAssertEqual(LocalizedCopy.localNetworkPrivacy(locale: english), "Connect to your R1-Plus camera on its local Wi-Fi network.")
    }

    func testRawMenuOptionBytesAreNeverLocalized() async throws {
        let client = LocalizationDeviceClient(value: Data("720P".utf8))
        let menu = [DeviceSetting(id: 0, name: "Resolución de video", allowedValues: ["720P", "1080P"])]
        let service = SettingTransactionService(client: client, tokenKey: Data("localization-test".utf8))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)

        XCTAssertEqual(confirmation.title, "Resolución de video")
        XCTAssertEqual(confirmation.newValue, "1080P")
        _ = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)

        let written = await client.writtenValue()
        XCTAssertEqual(written, Data("1080P".utf8))
    }
}

private actor LocalizationDeviceClient: DeviceClient {
    private var value: Data
    private var write: Data?

    init(value: Data) { self.value = value }

    func request(group: UInt8, command: UInt8, payload: Data) async throws -> Data {
        if group == 4, command == 0 { return value }
        if group == 4, command == 1 {
            let length = Int(payload[4])
            write = payload.subdata(in: 5..<(5 + length))
            value = write ?? value
            return Data()
        }
        return Data()
    }

    func writtenValue() -> Data? { write }
}
