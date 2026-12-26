import Foundation
@testable import R1PlusApp

actor ScriptedClient: DeviceClient {
    enum Step: Equatable {
        case read(UInt32, Data)
        case readFailure(UInt32)
        case readCancellation(UInt32)
        case write(UInt32, Data)
        case writeFailure(UInt32, Data)
        case writeCancellation(UInt32, Data)
    }

    private var steps: [Step]
    private(set) var calls: [String] = []
    private(set) var writeValues: [Data] = []

    init(_ steps: [Step]) { self.steps = steps }

    func request(group: UInt8, command: UInt8, payload: Data) async throws -> Data {
        guard !steps.isEmpty else { throw TestError.unexpected }
        let step = steps.removeFirst()
        if group == 4, command == 0, payload.count == 4 {
            let id = try payload.readUInt32LE(at: 0)
            calls.append("read:\(id)")
            switch step {
            case let .read(expected, value) where expected == id: return value
            case let .readFailure(expected) where expected == id: throw TestError.scripted
            case let .readCancellation(expected) where expected == id: throw CancellationError()
            default: throw TestError.unexpected
            }
        }
        if group == 4, command == 1, payload.count >= 5 {
            let id = try payload.readUInt32LE(at: 0)
            let length = Int(payload[4])
            guard payload.count == 5 + length else { throw TestError.unexpected }
            let value = payload.subdata(in: 5..<payload.count)
            writeValues.append(value)
            calls.append("write:\(id):\(value.map { String(format: "%02x", $0) }.joined())")
            switch step {
            case let .write(expected, expectedValue) where expected == id && expectedValue == value: return Data()
            case let .writeFailure(expected, expectedValue) where expected == id && expectedValue == value: throw TestError.scripted
            case let .writeCancellation(expected, expectedValue) where expected == id && expectedValue == value: throw CancellationError()
            default: throw TestError.unexpected
            }
        }
        throw TestError.unexpected
    }

    func remaining() -> Int { steps.count }
    func recordedCalls() -> [String] { calls }
    func recordedWriteValues() -> [Data] { writeValues }
}

enum TestError: Error { case unexpected, scripted }

extension Data {
    init(text: String) { self.init(text.utf8) }
}
