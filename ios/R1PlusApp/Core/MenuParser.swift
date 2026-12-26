import Foundation

struct DeviceSettingOption: Equatable, Sendable {
    let name: String
    let wireValue: Data
}

struct DeviceSetting: Equatable, Sendable {
    let id: UInt32
    let name: String
    let options: [DeviceSettingOption]

    init(id: UInt32, name: String, options: [DeviceSettingOption]) {
        self.id = id
        self.name = name
        self.options = options
    }

    init(id: UInt32, name: String, allowedValues: [String]) {
        self.init(
            id: id,
            name: name,
            options: allowedValues.map { DeviceSettingOption(name: $0, wireValue: Data($0.utf8)) }
        )
    }

    var allowedValues: [String] { options.map(\.name) }

    func displayValue(for rawValue: Data) -> String {
        if let exact = options.first(where: { $0.wireValue == rawValue }) { return exact.name }
        let trimmed = rawValue.trimmingTrailingNUL
        return options.first(where: { $0.wireValue == trimmed })?.name ?? trimmed.settingBytesDisplayValue
    }

    func wireValue(for visibleName: String) -> Data? {
        options.first(where: { $0.name == visibleName })?.wireValue
    }

    func normalizedWireValue(_ rawValue: Data) -> Data {
        if options.contains(where: { $0.wireValue == rawValue }) { return rawValue }
        return rawValue.trimmingTrailingNUL
    }
}

enum MenuParserError: Error, Equatable {
    case invalidXML
    case duplicateID(UInt32)
}

final class MenuParser: NSObject, XMLParserDelegate {
    private struct NestedSetting {
        var id: UInt32?
        var name = ""
        var options: [DeviceSettingOption] = []
        var optionName = ""
        var optionWireValue: Data?
        var valueDepth: Int?
        let settingDepth: Int
    }

    private var settings: [DeviceSetting] = []
    private var seenIDs: Set<UInt32> = []
    private var legacyID: UInt32?
    private var legacyName = ""
    private var legacyOptions: [DeviceSettingOption] = []
    private var legacyElementName: String?
    private var legacyElementDepth: Int?
    private var legacyTextDepths: Set<Int> = []
    private var nested: NestedSetting?
    private var elements: [String] = []
    private var textAtDepth: [Int: String] = [:]
    private var parseError: Error?

    func parse(_ data: Data) throws -> [DeviceSetting] {
        settings = []
        seenIDs = []
        legacyID = nil
        legacyName = ""
        legacyOptions = []
        legacyElementName = nil
        legacyElementDepth = nil
        legacyTextDepths = []
        nested = nil
        elements = []
        textAtDepth = [:]
        parseError = nil

        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse(), parseError == nil else { throw parseError ?? MenuParserError.invalidXML }
        return settings
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        elements.append(elementName.lowercased())
        let depth = elements.count
        textAtDepth[depth] = ""
        let attributes = Dictionary(uniqueKeysWithValues: attributeDict.map { ($0.key.lowercased(), $0.value) })

        if legacyID == nil, nested == nil,
           let rawID = attributes.first(where: { ["id", "param", "parameter"].contains($0.key) })?.value,
           let id = UInt32.parseDeviceID(rawID) {
            guard register(id, parser: parser) else { return }
            legacyID = id
            legacyName = attributes["name"] ?? "Setting 0x\(String(id, radix: 16))"
            legacyOptions = []
            legacyElementName = elementName.lowercased()
            legacyElementDepth = depth
            return
        }

        if legacyID == nil, nested == nil, elementName.caseInsensitiveCompare("Setting") == .orderedSame {
            nested = NestedSetting(settingDepth: depth)
            return
        }

        if legacyID != nil {
            if let value = attributes["value"] ?? attributes["val"] {
                legacyOptions.append(DeviceSettingOption(name: value, wireValue: Data(value.utf8)))
            } else if attributes.isEmpty, depth > (legacyElementDepth ?? depth) {
                legacyTextDepths.insert(depth)
            }
            return
        }

        if nested != nil, elementName.caseInsensitiveCompare("Value") == .orderedSame {
            nested?.optionName = ""
            nested?.optionWireValue = nil
            nested?.valueDepth = depth
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textAtDepth[elements.count, default: ""].append(string)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let depth = elements.count
        let element = elementName.lowercased()
        let parent = depth > 1 ? elements[depth - 2] : nil
        let text = textAtDepth.removeValue(forKey: depth)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if legacyID != nil {
            if legacyTextDepths.remove(depth) != nil, !text.isEmpty {
                legacyOptions.append(DeviceSettingOption(name: text, wireValue: Data(text.utf8)))
            }
            if element == legacyElementName, depth == legacyElementDepth, let id = legacyID {
                settings.append(DeviceSetting(id: id, name: legacyName, options: legacyOptions))
                legacyID = nil
                legacyName = ""
                legacyOptions = []
                legacyElementName = nil
                legacyElementDepth = nil
                legacyTextDepths = []
            }
        } else if var current = nested {
            if element == "name", parent == "setting", depth == current.settingDepth + 1 {
                current.name = text
            } else if element == "id", parent == "setting", depth == current.settingDepth + 1 {
                current.id = UInt32.parseDeviceID(text)
            } else if let valueDepth = current.valueDepth {
                if element == "name", parent == "value", depth == valueDepth + 1 {
                    current.optionName = text
                } else if element == "id", parent == "value", depth == valueDepth + 1 {
                    current.optionWireValue = Data.parseWireValue(text)
                } else if element == "value", depth == valueDepth {
                    if !current.optionName.isEmpty, let wireValue = current.optionWireValue {
                        current.options.append(DeviceSettingOption(name: current.optionName, wireValue: wireValue))
                    }
                    current.optionName = ""
                    current.optionWireValue = nil
                    current.valueDepth = nil
                }
            }

            if element == "setting", depth == current.settingDepth {
                if let id = current.id, register(id, parser: parser) {
                    let name = current.name.isEmpty ? "Setting 0x\(String(id, radix: 16))" : current.name
                    settings.append(DeviceSetting(id: id, name: name, options: current.options))
                } else if current.id == nil {
                    parseError = MenuParserError.invalidXML
                    parser.abortParsing()
                }
                nested = nil
            } else {
                nested = current
            }
        }

        elements.removeLast()
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if self.parseError == nil { self.parseError = MenuParserError.invalidXML }
    }

    private func register(_ id: UInt32, parser: XMLParser) -> Bool {
        guard seenIDs.insert(id).inserted else {
            parseError = MenuParserError.duplicateID(id)
            parser.abortParsing()
            return false
        }
        return true
    }
}

private extension UInt32 {
    static func parseDeviceID(_ text: String) -> UInt32? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("0x") { return UInt32(trimmed.dropFirst(2), radix: 16) }
        return UInt32(trimmed, radix: 10)
    }
}

private extension Data {
    static func parseWireValue(_ text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("0x") {
            var hex = String(trimmed.dropFirst(2))
            guard !hex.isEmpty, hex.allSatisfy(\.isHexDigit) else { return nil }
            if hex.count.isMultiple(of: 2) == false { hex = "0" + hex }
            var bytes = Data()
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
                bytes.append(byte)
                index = next
            }
            return bytes
        }
        guard let value = UInt8(trimmed) else { return nil }
        return Data([value])
    }
}
