import Foundation

/// User-facing copy. Protocol identifiers and device bytes never pass through this type.
enum L10n {
    static func text(_ key: String, locale: Locale = .current) -> String {
        let bundle = localizedBundle(for: locale)
        return bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    static func format(_ key: String, _ arguments: CVarArg..., locale: Locale = .current) -> String {
        String(format: text(key, locale: locale), locale: locale, arguments: arguments)
    }

    static func readiness(ready: Int, total: Int, locale: Locale = .current) -> String {
        format(ready == 1 ? "%1$d of %2$d ready.one" : "%1$d of %2$d ready.other", ready, total, locale: locale)
    }

    static func settingConfirmation(title: String, oldValue: String, newValue: String, locale: Locale = .current) -> String {
        format("Setting: %@\nCurrent: %@\nNew: %@", title, oldValue, newValue, locale: locale)
    }

    private static func localizedBundle(for locale: Locale) -> Bundle {
        let language = locale.language.languageCode?.identifier ?? locale.identifier
        let preferred = language.hasPrefix("es") ? "es" : "en"
        guard let path = Bundle.main.path(forResource: preferred, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return .main }
        return bundle
    }
}

enum LocalizedCopy {
    static func notificationTitle(locale: Locale = .current) -> String { L10n.text("Prepare your R1-Plus camera", locale: locale) }
    static func notificationBody(locale: Locale = .current) -> String { L10n.text("Open the app to join camera Wi-Fi and confirm the device is ready before your ride.", locale: locale) }
    static func prepareCameraIntentTitle(locale: Locale = .current) -> String { L10n.text("Prepare My Camera", locale: locale) }
    static func bluetoothPrivacy(locale: Locale = .current) -> String { L10n.text("Check whether your R1-Plus exposes an app-accessible Bluetooth control service.", locale: locale) }
    static func localNetworkPrivacy(locale: Locale = .current) -> String { L10n.text("Connect to your R1-Plus camera on its local Wi-Fi network.", locale: locale) }
    static func notificationPrivacy(locale: Locale = .current) -> String { L10n.text("Remind you to prepare and check your camera before a ride.", locale: locale) }
}
