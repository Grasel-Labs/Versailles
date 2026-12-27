import Foundation

/// A small file that stands for the encoder and says where each large weight is in it. The engine maps those from the
/// disk, where the encoder itself would be read whole and then copied. What it is made of, and so its bytes, never change.
struct VoiceModelIndex: Equatable, Sendable {
    let bytes: Int64
    let sha256: String
    /// The SHA-256 of the encoder it is made from.
    let model: String
    var engine: String = WindowsVoiceModel.engine.sha256

    private static let encoder = "encoder.int8.onnx"
    private static let name = "encoder.index.onnx"
    private static let note = "encoder.index.txt"
    /// Everything it leaves in the folder of the model.
    static let files = [name, name + ".part", note]
    /// Two engines may open the same model at once.
    private static let lock = NSLock()

    /// Written in the note from before the first opening. Found like that when the app opens again, the engine may have ended the
    /// app, or the person did, or the power: it is tried once more, and after that no longer.
    private enum State: String {
        case opening, openingAgain, refused, opened
    }

    /// Calls `load` with the encoder to open: the index, or the model itself when there is any trouble with the index.
    func open(in folder: URL, load: (_ encoder: String) -> UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
        Self.lock.withLock {
            let note = folder.appendingPathComponent(Self.note)
            if isReady(in: folder) {
                if let handle = load(Self.name) {
                    WindowsTrace.log("parakeet: index in use")
                    if state(in: note) != .opened {
                        // Left as it was, it would count as an opening that ended the app.
                        do { try write(.opened, to: note) } catch { try? FileManager.default.removeItem(at: note) }
                    }
                    return handle
                }
                WindowsTrace.log("parakeet: index not in use: the engine did not open it")
                try? write(.refused, to: note)
            }
            let handle = load(Self.encoder)
            // With the model refused too, the fault is not the index's.
            if handle == nil { try? FileManager.default.removeItem(at: note) }
            return handle
        }
    }

    static func pinned(for folder: URL) -> VoiceModelIndex? {
        WindowsVoiceModel.all.first { $0.folderName == folder.lastPathComponent }?.index
    }

    /// The same for whatever model is in the folder at `path`: one with no index opens as it is.
    static func open(_ path: String, load: (_ encoder: String) -> UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
        let folder = URL(fileURLWithPath: path)
        guard let index = pinned(for: folder) else { return load(encoder) }
        return index.open(in: folder, load: load)
    }

    private func isReady(in folder: URL) -> Bool {
        let index = folder.appendingPathComponent(Self.name), note = folder.appendingPathComponent(Self.note)
        let known = state(in: note)
        if known == .openingAgain || known == .refused {
            WindowsTrace.log("parakeet: index not in use: \(known == .refused ? "the engine did not open it before" : "the app ended twice while it opened")")
            return false
        }
        let isThere = known != nil && isPinned(index)
        if known == .opened, isThere { return true }
        do {
            // Before the note: an app that ends while it is made has not tried it.
            if !isThere { try make(index, from: folder.appendingPathComponent(Self.encoder)) }
            // The engine may end the app, and nothing after that would run.
            try write(known == .opening ? .openingAgain : .opening, to: note)
            return true
        } catch {
            WindowsTrace.log("parakeet: index not in use: \(type(of: error))")
            try? FileManager.default.removeItem(at: index)
            return false
        }
    }

    /// Nil when there is no note, or it was written with another engine or for another model: it says nothing of these.
    private func state(in note: URL) -> State? {
        guard let words = (try? String(contentsOf: note, encoding: .utf8))?.split(separator: " ").map(String.init),
              words.count == 3, words[0] == engine, words[1] == model else { return nil }
        return State(rawValue: words[2])
    }

    private func write(_ state: State, to note: URL) throws {
        try Data("\(engine) \(model) \(state.rawValue)".utf8).write(to: note)
    }

    private func isPinned(_ file: URL) -> Bool {
        WindowsVoiceModels.bytes(at: file) == bytes && WindowsVoiceModels.sha256(file) == sha256
    }

    private func make(_ index: URL, from model: URL) throws {
        let part = index.appendingPathExtension("part"), files = FileManager.default
        defer { try? files.removeItem(at: part) }
        // One that is not the pinned one is of no use, and its room may be the only room there is.
        if files.fileExists(atPath: index.path) { try files.removeItem(at: index) }
        try Self.made(from: Data(contentsOf: model, options: .alwaysMapped)).write(to: part)
        guard isPinned(part) else { throw NotAModel() }
        try files.moveItem(at: part, to: index)
    }

    // MARK: - The file

    struct NotAModel: Error {}

    /// `model` with the weights of 4,096 bytes or more left out, and every other byte as it is. The numbers are of onnx.proto.
    static func made(from model: Data) throws -> Data {
        try model.withUnsafeBytes { bytes in
            let file = Protobuf(bytes: bytes)
            return try file.copy(0..<bytes.count, changing: 7) { graph in // ModelProto.graph
                try file.copy(graph, changing: 5) { tensor in // GraphProto.initializer
                    var weights: Range<Int>?
                    var light = try file.copy(tensor, changing: 9) { raw in // TensorProto.raw_data
                        guard raw.count >= 4_096 else { return Data(bytes[raw]) }
                        weights = raw
                        return nil
                    }
                    guard let weights else { return light }
                    for (key, value) in [("location", Self.encoder), ("offset", "\(weights.lowerBound)"), ("length", "\(weights.count)")] {
                        light += Protobuf.field(13, Protobuf.field(1, Data(key.utf8)) + Protobuf.field(2, Data(value.utf8))) // external_data
                    }
                    return light + [14 << 3, 1] // data_location = EXTERNAL
                }
            }
        }
    }

    private struct Protobuf {
        let bytes: UnsafeRawBufferPointer

        static func field(_ number: Int, _ value: Data) -> Data { varint(number << 3 | 2) + varint(value.count) + value }

        private static func varint(_ value: Int) -> Data {
            var rest = value, bytes = Data()
            while rest > 127 { (bytes, rest) = (bytes + [UInt8(rest & 127) | 128], rest >> 7) }
            return bytes + [UInt8(rest)]
        }

        /// `message` with what `change` makes of each field `number`, which has a length; nil leaves the field out.
        func copy(_ message: Range<Int>, changing number: Int, _ change: (Range<Int>) throws -> Data?) throws -> Data {
            var copy = Data(), at = message.lowerBound
            while at < message.upperBound {
                let start = at, tag = try varint(&at, in: message)
                var length = 0
                switch tag & 7 {
                case 0: _ = try varint(&at, in: message)
                case 1: length = 8
                case 2: length = Int(clamping: try varint(&at, in: message))
                case 5: length = 4
                default: throw NotAModel()
                }
                guard length <= message.upperBound - at else { throw NotAModel() }
                let value = at..<at + length
                at = value.upperBound
                if tag == UInt64(number << 3 | 2) {
                    if let changed = try change(value) { copy += Self.field(number, changed) }
                } else {
                    copy += bytes[start..<at]
                }
            }
            return copy
        }

        private func varint(_ at: inout Int, in message: Range<Int>) throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, to: 64, by: 7) {
                guard at < message.upperBound else { break }
                let byte = bytes[at]
                at += 1
                value |= UInt64(byte & 127) << UInt64(shift)
                if byte < 128 { return value }
            }
            throw NotAModel()
        }
    }
}
