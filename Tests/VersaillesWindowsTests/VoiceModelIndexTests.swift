import Foundation
import Synchronization
import Testing
@testable import VersaillesWindows

/// Small made-up models: the real one is 653 MB.
@Suite(.timeLimit(.minutes(1))) final class VoiceModelIndexTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("indice-\(UUID().uuidString)", isDirectory: true)
    private var folder: URL { root.appendingPathComponent("tiny", isDirectory: true) }

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: root) }

    // MARK: - A model by hand (onnx.proto)

    private static func field(_ number: UInt8, _ value: [UInt8]) -> [UInt8] {
        var bytes = [number << 3 | 2], count = value.count
        while count > 127 { bytes.append(UInt8(count & 127) | 128); count >>= 7 }
        return bytes + [UInt8(count)] + value
    }

    private static func field(_ number: UInt8, _ text: String) -> [UInt8] { field(number, Array(text.utf8)) }

    private static let large = (0..<5_000).map { UInt8($0 % 251) }
    private static let exact = [UInt8](repeating: 7, count: 4_096)
    private static let small = [UInt8](repeating: 9, count: 4_095)

    /// dims, data_type and name come before and after the weights, as the file may have them in any order.
    private static func model(_ tensors: [[UInt8]]) -> [UInt8] {
        let node = field(1, field(1, "x") + field(4, "MatMul") + field(5, field(5, large)))
        return [0x08, 0x08] + field(2, "made up") + field(7, node + field(2, "graph") + tensors.flatMap { field(5, $0) } + field(11, "in"))
            + field(8, [0x10, 0x11])
    }

    private static let whole = model([
        [0x08, 0x88, 0x27, 0x10, 0x03] + field(8, "large") + field(9, large),
        field(9, exact) + [0x10, 0x03] + field(8, "exact"),
        [0x10, 0x03] + field(8, "small") + field(9, small),
        [0x10, 0x01] + field(4, large) + field(8, "floats"),
    ])

    private static func elsewhere(_ offset: Int, _ length: Int) -> [UInt8] {
        [("location", "encoder.int8.onnx"), ("offset", "\(offset)"), ("length", "\(length)")].flatMap { field(13, field(1, $0) + field(2, $1)) } + [0x70, 0x01]
    }

    private static func position(of bytes: [UInt8], after field: String) throws -> Int {
        let data = Data(whole), name = try #require(data.range(of: Data(field.utf8)))
        return try #require(data.range(of: Data(bytes), in: name.upperBound..<data.count)).lowerBound
    }

    // MARK: - The writer

    @Test func onlyTheLargeWeightsStayInTheModelAndEveryOtherByteIsTheSame() throws {
        let large = try Self.position(of: Self.large, after: "large"), exact = try #require(Data(Self.whole).range(of: Data(Self.exact))).lowerBound
        let expected = Self.model([
            [0x08, 0x88, 0x27, 0x10, 0x03] + Self.field(8, "large") + Self.elsewhere(large, 5_000),
            [0x10, 0x03] + Self.field(8, "exact") + Self.elsewhere(exact, 4_096),
            [0x10, 0x03] + Self.field(8, "small") + Self.field(9, Self.small),
            [0x10, 0x01] + Self.field(4, Self.large) + Self.field(8, "floats"),
        ])
        let made = try VoiceModelIndex.made(from: Data(Self.whole))
        #expect(made == Data(expected))
        #expect(try VoiceModelIndex.made(from: Data(Self.whole)) == made)
    }

    @Test func aFileThatIsCutOrIsNotAModelIsRefused() {
        for count in stride(from: 1, to: Self.whole.count, by: 97) {
            #expect(throws: (any Error).self, "\(count)") { try VoiceModelIndex.made(from: Data(Self.whole.prefix(count))) }
        }
        let lengthPastTheEnd: [UInt8] = [0x3A] + [UInt8](repeating: 0xFF, count: 9) + [0x01]
        for bytes in [lengthPastTheEnd, [0x3A] + [UInt8](repeating: 0xFF, count: 12), [0x3B, 0x00], Array("not a model".utf8)] {
            #expect(throws: (any Error).self) { try VoiceModelIndex.made(from: Data(bytes)) }
        }
    }

    // MARK: - Opening

    private func pinned() throws -> VoiceModelIndex {
        let copy = root.appendingPathComponent("pinned")
        try VoiceModelIndex.made(from: Data(Self.whole)).write(to: copy)
        return VoiceModelIndex(bytes: WindowsVoiceModels.bytes(at: copy), sha256: try #require(WindowsVoiceModels.sha256(copy)), model: "model", engine: "engine")
    }

    private func putModel(_ bytes: [UInt8] = VoiceModelIndexTests.whole) throws { try Data(bytes).write(to: folder.appendingPathComponent("encoder.int8.onnx")) }
    private func names(in folder: URL? = nil) throws -> Set<String> { try Set(FileManager.default.contentsOfDirectory(atPath: (folder ?? self.folder).path)) }
    private func path(_ name: String) -> URL { folder.appendingPathComponent(name) }

    /// The encoders an engine was asked to open, in order. `refuses`: the ones it does not open.
    private func opened(_ index: VoiceModelIndex, in folder: URL? = nil, refuses: Set<String> = []) -> [String] {
        var asked: [String] = []
        let handle = index.open(in: folder ?? self.folder) { encoder in
            asked.append(encoder)
            return refuses.contains(encoder) ? nil : UnsafeMutableRawPointer(bitPattern: 1)
        }
        #expect((handle == nil) == refuses.contains(asked.last ?? ""))
        return asked
    }

    @Test func theIndexIsMadeOnceAndUsedFromThenOn() throws {
        let index = try pinned()
        try putModel()
        #expect(opened(index) == ["encoder.index.onnx"])
        #expect(try names() == ["encoder.int8.onnx", "encoder.index.onnx", "encoder.index.txt"])
        // With no model to make it from, it can only be the one that was there.
        try FileManager.default.removeItem(at: path("encoder.int8.onnx"))
        #expect(opened(index) == ["encoder.index.onnx"])
    }

    @Test func aDamagedIndexIsNeverOpenedAndIsMadeAgain() throws {
        let index = try pinned()
        try putModel()
        _ = opened(index)
        var bytes = try Data(contentsOf: path("encoder.index.onnx"))
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: path("encoder.index.onnx"))
        #expect(opened(index) == ["encoder.index.onnx"])
        #expect(WindowsVoiceModels.sha256(path("encoder.index.onnx")) == index.sha256)
        try bytes.write(to: path("encoder.index.onnx"))
        try FileManager.default.removeItem(at: path("encoder.int8.onnx"))
        #expect(opened(index) == ["encoder.int8.onnx"])
    }

    @Test func anIndexThatIsNotThePinnedOneIsNotKept() throws {
        let index = try pinned()
        try putModel(Self.model([Self.field(9, Self.large)]))
        #expect(opened(index) == ["encoder.int8.onnx"])
        #expect(try names() == ["encoder.int8.onnx"])
    }

    /// A folder in the place of each file stands for a disk that does not take it.
    @Test(arguments: ["encoder.index.txt", "encoder.index.onnx.part"])
    func whatCannotBeWrittenLeavesTheModelAsItWas(_ name: String) throws {
        let index = try pinned()
        try putModel()
        try FileManager.default.createDirectory(at: path(name).appendingPathComponent("x"), withIntermediateDirectories: true)
        #expect(opened(index) == ["encoder.int8.onnx"])
        #expect(try !names().contains("encoder.index.onnx"))
    }

    /// A full disk takes the note and not the index.
    @Test func aFullDiskOpensTheModelAndTheIndexComesWhenThereIsRoom() throws {
        let index = try pinned(), full = path("encoder.index.onnx.part")
        try putModel()
        try FileManager.default.createDirectory(at: full.appendingPathComponent("x"), withIntermediateDirectories: true)
        try Data("damaged".utf8).write(to: path("encoder.index.onnx"))
        #expect(opened(index) == ["encoder.int8.onnx"])
        try? FileManager.default.removeItem(at: full)
        #expect(try names() == ["encoder.int8.onnx"], "a note would keep the index away for good, and a damaged index would keep its room")
        #expect(opened(index) == ["encoder.index.onnx"])
    }

    @Test func anEngineThatRefusesTheIndexGetsTheModelAndIsNotAskedAgain() throws {
        let index = try pinned()
        try putModel()
        #expect(opened(index, refuses: ["encoder.index.onnx"]) == ["encoder.index.onnx", "encoder.int8.onnx"])
        #expect(opened(index) == ["encoder.int8.onnx"])
    }

    @Test func anEngineThatOpensNeitherSaysNothingOfTheIndex() throws {
        let index = try pinned()
        try putModel()
        #expect(opened(index, refuses: ["encoder.index.onnx", "encoder.int8.onnx"]) == ["encoder.index.onnx", "encoder.int8.onnx"])
        #expect(opened(index) == ["encoder.index.onnx"])
    }

    /// What is on the disk while the engine opens the index is what the next start finds if the app dies there.
    private func diskWhenTheAppDies(_ index: VoiceModelIndex, in folder: URL? = nil) throws -> URL {
        let folder = folder ?? self.folder
        let after = root.appendingPathComponent("after-\(UUID().uuidString)")
        var copied = false
        _ = index.open(in: folder) { encoder in
            #expect(encoder == "encoder.index.onnx")
            copied = (try? FileManager.default.copyItem(at: folder, to: after)) != nil
            return UnsafeMutableRawPointer(bitPattern: 1)
        }
        try #require(copied)
        return after
    }

    @Test func anAppThatDiedInTwoOpeningsDoesNotTryItAgain() throws {
        let index = try pinned()
        try putModel()
        let after = try diskWhenTheAppDies(index, in: diskWhenTheAppDies(index))
        for _ in 1...3 { #expect(opened(index, in: after) == ["encoder.int8.onnx"]) }
    }

    /// It may have been the person, or the power.
    @Test func anAppThatDiedInOneOpeningTriesItOnceMoreAndKeepsWhatOpens() throws {
        let index = try pinned()
        try putModel()
        let after = try diskWhenTheAppDies(index)
        #expect(opened(index, in: after) == ["encoder.index.onnx"])
        #expect(opened(index, in: try diskWhenTheAppDies(index, in: diskWhenTheAppDies(index, in: after))) == ["encoder.index.onnx"])
    }

    /// What the app leaves when it ends while it makes the index: a part, and no note.
    @Test func aHalfMadeIndexIsMadeAgainAndLeavesNoPart() throws {
        let index = try pinned()
        try putModel()
        try Data("half".utf8).write(to: path("encoder.index.onnx.part"))
        #expect(opened(index) == ["encoder.index.onnx"])
        #expect(try names() == ["encoder.int8.onnx", "encoder.index.onnx", "encoder.index.txt"])
    }

    /// The index opened and only the note could not say so.
    @Test func aNoteThatCannotBeWrittenAfterTheOpeningIsNoFailure() throws {
        let index = try pinned(), note = path("encoder.index.txt")
        try putModel()
        for _ in 1...3 {
            var asked: [String] = []
            _ = index.open(in: folder) { encoder in
                asked.append(encoder)
                try? FileManager.default.removeItem(at: note)
                try? FileManager.default.createDirectory(at: note.appendingPathComponent("x"), withIntermediateDirectories: true)
                return UnsafeMutableRawPointer(bitPattern: 1)
            }
            #expect(asked == ["encoder.index.onnx"])
        }
    }

    @Test func anotherEngineTriesTheIndexAgain() throws {
        let index = try pinned()
        var newer = index
        newer.engine = "newer"
        try putModel()
        let refused = try diskWhenTheAppDies(index, in: diskWhenTheAppDies(index))
        #expect(opened(newer, in: refused) == ["encoder.index.onnx"])
        // That the engine before opened it says nothing of this one, which may end the app.
        _ = opened(index)
        #expect(opened(newer, in: try diskWhenTheAppDies(newer, in: diskWhenTheAppDies(newer))) == ["encoder.int8.onnx"])
    }

    @Test func theIndexOfAnotherModelIsNotUsed() throws {
        let index = try pinned(), other = VoiceModelIndex(bytes: index.bytes, sha256: index.sha256, model: "other", engine: index.engine)
        try putModel()
        _ = opened(index)
        // With no model to make it from, only the one that was there could open.
        try FileManager.default.removeItem(at: path("encoder.int8.onnx"))
        #expect(opened(other) == ["encoder.int8.onnx"])
    }

    @Test func anAppClosedInALaterOpeningKeepsTheIndex() throws {
        let index = try pinned()
        try putModel()
        _ = opened(index)
        #expect(opened(index, in: try diskWhenTheAppDies(index)) == ["encoder.index.onnx"])
    }

    @Test func anIndexMadeAgainIsOnTrialAgain() throws {
        let index = try pinned()
        try putModel()
        _ = opened(index)
        try FileManager.default.removeItem(at: path("encoder.index.onnx"))
        #expect(opened(index, in: try diskWhenTheAppDies(index, in: diskWhenTheAppDies(index))) == ["encoder.int8.onnx"])
    }

    /// Two engines of the same model open together: the trial of one is not a death to the other.
    @Test func twoEnginesAtOnceBothGetTheIndex() throws {
        let index = try pinned(), folder = folder, asked = Mutex<[String]>([])
        try putModel()
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            _ = index.open(in: folder) { encoder in
                asked.withLock { $0.append(encoder) }
                return UnsafeMutableRawPointer(bitPattern: 1)
            }
        }
        #expect(asked.withLock { $0 } == Array(repeating: "encoder.index.onnx", count: 4))
    }

    @Test func onlyAnEngineThatOpensNothingMarksTheModelAsDamaged() async throws {
        let index = try pinned(), folder = folder, failures = Mutex(0)
        try putModel()
        func engine(refuses: Set<String>) -> WindowsParakeet {
            WindowsParakeet(folder: folder, keepLoaded: { true }, verify: { true }, onLoadFailed: { failures.withLock { $0 += 1 } }, hooks: .init(
                load: { _, _, _ in index.open(in: folder) { refuses.contains($0) ? nil : UnsafeMutableRawPointer(bitPattern: 1) } },
                lastFault: { 0 }, unload: { _ in }, read: { _, _, _ in nil }))
        }
        let falling = engine(refuses: ["encoder.index.onnx"])
        #expect(await falling.waitUntilLoaded())
        #expect(!falling.didFailToLoad && failures.withLock { $0 } == 0)
        let broken = engine(refuses: ["encoder.index.onnx", "encoder.int8.onnx"])
        #expect(await !broken.waitUntilLoaded())
        #expect(broken.didFailToLoad && failures.withLock { $0 } == 1)
    }

    @Test func theAppFindsTheIndexOfItsModelByTheFolder() throws {
        #expect(VoiceModelIndex.pinned(for: root.appendingPathComponent(WindowsVoiceModel.parakeet.folderName)) == WindowsVoiceModel.parakeet.index)
        #expect(WindowsVoiceModel.parakeet.index?.sha256.count == 64)
        #expect(VoiceModelIndex.pinned(for: root.appendingPathComponent(WindowsVoiceModel.fluidPro.folderName)) == nil)
        #expect(VoiceModelIndex.pinned(for: folder) == nil)
    }

    // MARK: - Beside the model

    private func installed() throws -> (models: WindowsVoiceModels, model: WindowsVoiceModel) {
        let copy = root.appendingPathComponent("model")
        try Data(Self.whole).write(to: copy)
        let model = WindowsVoiceModel(id: "tiny", name: "Tiny", folderName: "tiny", files: [
            .init(name: "encoder.int8.onnx", url: "https://example.invalid/e", bytes: Int64(Self.whole.count), sha256: try #require(WindowsVoiceModels.sha256(copy))),
        ], index: try pinned())
        let models = WindowsVoiceModels(root: root, settings: root.lastPathComponent, models: [model])
        for name in WindowsVoiceModel.engineParts.keys { try Data().write(to: path(name)) }
        try putModel()
        return (models, model)
    }

    @Test func theIndexCountsForNothingButGoesWithTheModel() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent) }
        let (models, model) = try installed()
        #expect(models.isInstalled(model))
        #expect(model.downloadBytes == WindowsVoiceModel.engine.bytes + Int64(Self.whole.count))
        _ = opened(try #require(model.index))
        try Data().write(to: path("encoder.index.onnx.part"))
        await models.perform(.remove("tiny"))
        await models.job?.value
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// The model a person downloaded before there was an index stays as it is, and the index comes from it.
    @Test func whoAlreadyHasTheModelDownloadsNothing() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent) }
        let (models, model) = try installed(), before = try Data(contentsOf: path("encoder.int8.onnx"))
        #expect(models.isInstalled(model) && models.inUse == model)
        #expect(opened(try #require(model.index)) == ["encoder.index.onnx"])
        #expect(try Data(contentsOf: path("encoder.int8.onnx")) == before)
        #expect(models.isInstalled(model) && models.inUse == model)
        #expect(await models.job == nil)
        #expect(await models.phase == .idle)
    }

    /// Nothing the index left behind outlives a new download: neither the file nor the note that it once failed.
    @Test func aNewDownloadStartsWithoutTheIndex() async throws {
        let (_, model) = try installed(), index = try #require(model.index)
        _ = opened(index, refuses: ["encoder.index.onnx"])
        try await WindowsVoiceModels.removeMismatchedFiles(of: model, in: folder)
        #expect(try names() == ["encoder.int8.onnx"])
        #expect(opened(index) == ["encoder.index.onnx"])
    }

    /// Windows deletes no file that an engine has mapped, and another part of the app may keep an engine of a model that is not in use.
    @Test func aRemovalClosesTheEnginesThatStillHoldTheModel() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent) }
        let (models, _) = try installed(), encoder = path("encoder.int8.onnx"), wasThere = Mutex<[Bool]>([])
        let engine = WindowsParakeet(folder: folder, keepLoaded: { true }, hooks: .init(
            load: { _, _, _ in UnsafeMutableRawPointer(bitPattern: 1) }, lastFault: { 0 },
            unload: { handle in if handle != nil { wasThere.withLock { $0.append(FileManager.default.fileExists(atPath: encoder.path)) } } },
            read: { _, _, _ in nil }))
        #expect(await engine.waitUntilLoaded())
        await models.perform(.remove("tiny"))
        await models.job?.value
        #expect(wasThere.withLock { $0 } == [true])
        #expect(!engine.isLoaded && !FileManager.default.fileExists(atPath: folder.path))
    }
}
