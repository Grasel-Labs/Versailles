import Foundation
import Testing
import VersaillesCore
@testable import VersaillesWindows
import WinSDK

extension WindowsVoiceModel {
    /// No disk has room for it, so its download ends before the internet.
    static let huge = WindowsVoiceModel(id: "enorme", name: "Enorme", folderName: "enorme",
                                        files: [File(name: "encoder.int8.onnx", url: "https://example.invalid/enorme", bytes: .max / 4, sha256: "")])
}

extension WindowsVoiceModels {
    /// As if it had been downloaded: empty files under its names.
    nonisolated func pretendToHave(_ model: WindowsVoiceModel) throws {
        let folder = try #require(folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in model.files.map(\.name) + WindowsVoiceModel.engineParts.keys { try Data().write(to: folder.appendingPathComponent(file)) }
    }
}

/// The real hash, which notes what it read. The engine's libraries are pretend ones: their pinned hash is answered by name.
private final class CountingHash: @unchecked Sendable {
    private let lock = NSLock()
    private var read: [String] = []
    private var rotten: Set<String> = []
    private var after: @Sendable (URL) -> Void = { _ in }

    func callAsFunction(_ file: URL) -> String? {
        let name = file.lastPathComponent
        let (isRotten, then) = lock.withLock { read.append(name); return (rotten.contains(name), after) }
        defer { then(file) }
        return isRotten ? "rot" : WindowsVoiceModel.engineParts[name] ?? WindowsVoiceModels.sha256(file)
    }

    /// From now on `name` hashes as something else while its file stays as it is.
    func rot(_ name: String) { lock.withLock { _ = rotten.insert(name) } }
    func afterReading(_ then: @escaping @Sendable (URL) -> Void) { lock.withLock { after = then } }
    func take() -> [String] { lock.withLock { defer { read = [] }; return read.sorted() } }
}

/// A downloaded model of two small files, and the check that `WindowsParakeet` runs before loading it.
private struct Downloaded: Sendable {
    static let libraries = WindowsVoiceModel.engineParts.keys.sorted()
    static let everything = (libraries + ["encoder.int8.onnx", "tokens.txt"]).sorted()
    static let good = Data("good-model-content".utf8)
    static let swapped = Data("swap-model-content".utf8)
    static let then = Date(timeIntervalSince1970: 1_700_000_000)

    let model: WindowsVoiceModel
    let folder: URL
    let hash = CountingHash()
    var tokens: URL { folder.appendingPathComponent("tokens.txt") }

    func passes(trusting: Bool = true) -> Bool {
        WindowsVoiceModels.hasValidFiles(of: model, in: folder, trusting: trusting) { hash($0) }
    }

    /// Times are set by the tests: two writes in a row may fall in one tick of the file system's clock.
    static func date(_ file: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }
}

@Suite final class WindowsVoiceModelsTests {
    private var made: [URL] = []

    deinit {
        for root in made {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
        }
    }

    /// A folder and settings of its own, with the given models in place. They go away with the test.
    private func models(installed: [WindowsVoiceModel] = [], choice: String? = nil, of all: [WindowsVoiceModel] = WindowsVoiceModel.all) throws -> WindowsVoiceModels {
        let name = "voz-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        made.append(root)
        if let choice { try #require(UserDefaults(suiteName: name)).set(choice, forKey: WindowsVoiceModels.choiceKey) }
        let models = WindowsVoiceModels(root: root, settings: name, models: all)
        for model in installed { try models.pretendToHave(model) }
        return models
    }

    @Test func nothingDownloadedIsNoVoice() throws {
        let models = try models(choice: "parakeet-v3")
        #expect(models.inUse == nil)
    }

    @Test func theChosenModelIsUsedAndAnotherOneHereWhenItIsGone() throws {
        let both = [WindowsVoiceModel.parakeet, .fluidPro]
        #expect(try models(installed: both, choice: "fluid-speech-pro").inUse == .fluidPro)
        #expect(try models(installed: both).inUse == .parakeet)
        #expect(try models(installed: [.fluidPro], choice: "parakeet-v3").inUse == .fluidPro)
        #expect(try models(installed: both, choice: WindowsVoiceModels.off).inUse == nil)
    }

    @Test func theChoiceIsThereTheNextTimeTheAppOpens() async throws {
        let models = try models()
        await models.perform(.off)
        #expect(try UserDefaults.written(#require(models.root).lastPathComponent)[WindowsVoiceModels.choiceKey] as? String == WindowsVoiceModels.off)
    }

    @Test func aModelWithoutItsLastFileIsNotInstalled() throws {
        let models = try models(installed: [.parakeet])
        try FileManager.default.removeItem(at: #require(models.folder(of: .parakeet)).appendingPathComponent("encoder.int8.onnx"))
        #expect(!models.isInstalled(.parakeet))
    }

    @Test func removingTheOneInUseGoesToTheOther() async throws {
        let models = try models(installed: [.parakeet, .fluidPro], choice: "parakeet-v3")
        await models.perform(.remove("parakeet-v3"))
        await models.job?.value
        #expect(!FileManager.default.fileExists(atPath: try #require(models.folder(of: .parakeet)).path))
        #expect(models.inUse == .fluidPro)
        await models.perform(.remove("fluid-speech-pro"))
        await models.job?.value
        #expect(models.inUse == nil)
    }

    private func tiny(_ id: String = "tiny") -> WindowsVoiceModel {
        WindowsVoiceModel(id: id, name: "Tiny", folderName: id, files: [
            .init(name: "encoder.int8.onnx", url: "https://example.invalid/encoder", bytes: 0, sha256: ""),
        ])
    }

    private func marker(in folder: URL) -> URL { folder.appendingPathComponent(".versailles-removing") }

    /// Libraries still mapped by the engine do not turn a completed model removal into an error.
    @Test func aRemovalWithOnlyLibrariesLeftIsCompleteAndCleanedOnOpening() async throws {
        let model = tiny()
        let models = try models(installed: [model], of: [model])
        let folder = try #require(models.folder(of: model))
        let locked = folder.appendingPathComponent(WindowsVoiceModel.engineParts.keys.sorted()[0])
        do {
            let handle = CreateFileW(wideString(locked.path), DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil,
                                     DWORD(OPEN_EXISTING), 0, nil)
            try #require(handle != INVALID_HANDLE_VALUE)
            defer { CloseHandle(handle) }
            await models.perform(.remove(model.id))
            await models.job?.value
            #expect(await models.phase == .idle)
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("encoder.int8.onnx").path))
            #expect(FileManager.default.fileExists(atPath: locked.path))
            #expect(FileManager.default.fileExists(atPath: marker(in: folder).path))
        }
        let reopened = WindowsVoiceModels(root: models.root, settings: try #require(models.root).lastPathComponent, models: [model])
        await reopened.finishRemovals()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(await reopened.phase == .idle)
    }

    /// A model file Windows will not delete is the unfinished removal that gets the short message.
    @Test func aModelFileLeftBehindReportsRemovalLater() async throws {
        let model = tiny()
        let models = try models(installed: [model], of: [model])
        let folder = try #require(models.folder(of: model))
        let locked = folder.appendingPathComponent("encoder.int8.onnx")
        let handle = CreateFileW(wideString(locked.path), DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil,
                                 DWORD(OPEN_EXISTING), 0, nil)
        try #require(handle != INVALID_HANDLE_VALUE)
        defer { CloseHandle(handle) }
        await models.perform(.remove(model.id))
        await models.job?.value
        #expect(await models.phase == .failed(model.id, .removalLater))
        #expect(FileManager.default.fileExists(atPath: locked.path))
        #expect(FileManager.default.fileExists(atPath: marker(in: folder).path))
        let pt = WindowsVoiceModels.Failure.removalLater.text(preferredLanguages: ["pt-BR"])
        let en = WindowsVoiceModels.Failure.removalLater.text(preferredLanguages: ["en-US"])
        #expect(pt.contains("próxima") && en.contains("next time"))
    }

    /// Only an empty folder is removed; another file in it is nobody's to delete.
    @Test func aRemovalLeavesANonEmptyFolderAndItsOtherFiles() async throws {
        let model = tiny()
        let models = try models(installed: [model], of: [model])
        let folder = try #require(models.folder(of: model))
        let other = folder.appendingPathComponent("personal.txt")
        try Data("keep".utf8).write(to: other)
        await models.perform(.remove(model.id))
        await models.job?.value
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(try Data(contentsOf: other) == Data("keep".utf8))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("encoder.int8.onnx").path))
        #expect(!FileManager.default.fileExists(atPath: marker(in: folder).path), "nothing is left for the next opening")
    }

    /// A new download takes the folder over, even one that fails before its first byte: a later opening removes nothing.
    @Test func aDownloadCancelsThePendingRemoval() async throws {
        let models = try models(installed: [.huge], of: [.huge])
        let folder = try #require(models.folder(of: .huge))
        try Data().write(to: marker(in: folder))
        await models.perform(.download(WindowsVoiceModel.huge.id))
        await models.job?.value
        #expect(await models.phase == .failed(WindowsVoiceModel.huge.id, .space))
        #expect(!FileManager.default.fileExists(atPath: marker(in: folder).path))
        let encoder = folder.appendingPathComponent("encoder.int8.onnx")
        try Data("new-model".utf8).write(to: encoder)
        let reopened = WindowsVoiceModels(root: models.root, settings: try #require(models.root).lastPathComponent, models: [.huge])
        await reopened.finishRemovals()
        #expect(try Data(contentsOf: encoder) == Data("new-model".utf8))
    }

    /// The removal of the opening takes the same turn as the ones the person asks for: nothing is downloaded over it.
    @Test func nothingIsDownloadedWhileTheOpeningFinishesARemoval() async throws {
        let model = tiny()
        let models = try models(installed: [model], of: [model, .huge])
        let folder = try #require(models.folder(of: model))
        try Data().write(to: marker(in: folder))
        let key = WindowsParakeet.folderKey(folder)
        // A load under way, which the removal waits for.
        try #require(WindowsParakeet.enterLoad(key: key))
        let opening = Task { await models.finishRemovals() }
        await pollWhile { await models.phase != .removing(model.id) }
        await models.perform(.download(WindowsVoiceModel.huge.id))
        #expect(await models.phase == .removing(model.id))
        WindowsParakeet.leaveLoad(key: key)
        await opening.value
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(await models.phase == .idle)
    }

    /// Every pending model is finished, one after another, by the same opening call.
    @Test func anOpeningFinishesEveryPendingRemoval() async throws {
        let first = tiny("first"), second = tiny("second")
        let models = try models(installed: [first, second], of: [first, second])
        let firstFolder = try #require(models.folder(of: first)), secondFolder = try #require(models.folder(of: second))
        try Data().write(to: marker(in: firstFolder))
        try Data().write(to: marker(in: secondFolder))
        let reopened = WindowsVoiceModels(root: models.root, settings: try #require(models.root).lastPathComponent, models: [first, second])
        await reopened.finishRemovals()
        #expect(!FileManager.default.fileExists(atPath: firstFolder.path))
        #expect(!FileManager.default.fileExists(atPath: secondFolder.path))
        #expect(await reopened.phase == .idle)
    }

    /// The engine reads the files of the model until the request under way ends.
    @Test func aRemovalWaitsForTheRequestAndNothingWaitsForIt() async throws {
        let models = try models(installed: [.parakeet, .fluidPro], choice: "parakeet-v3")
        let (asks, ask) = AsyncStream<Void>.makeStream(), (ends, end) = AsyncStream<Void>.makeStream()
        let request = Task { for await _ in ends { break } }
        await models.connect(changed: { ask.yield(); return request }, moved: {})
        await models.perform(.remove("parakeet-v3"))
        for await _ in asks { break }
        #expect(models.inUse == .fluidPro && models.isInstalled(.parakeet))
        #expect(await models.phase == .removing("parakeet-v3"))
        await models.perform(.use("parakeet-v3"))
        await models.perform(.cancel)
        #expect(models.inUse == .fluidPro, "one that is going away does not come back into use")
        end.yield()
        await models.job?.value
        #expect(!models.isInstalled(.parakeet))
        #expect(await models.phase == .idle)
    }

    @Test func aModelThatDoesNotFitSaysSo() async throws {
        let models = try models(of: [.huge])
        await models.perform(.download("enorme"))
        await models.job?.value
        #expect(await models.phase == .failed("enorme", .space))
        #expect(models.inUse == nil)
    }

    @Test(arguments: ["use:a", "get:a", "remove:a", "cancel", "off"])
    func everyCommandOfThePageIsKnown(_ text: String) { #expect(WindowsVoiceModels.Command(text) != nil) }

    @Test(arguments: ["", "use", "cancel:a", "rm:a"])
    func anythingElseIsNot(_ text: String) { #expect(WindowsVoiceModels.Command(text) == nil) }

    @Test func everyFileIsPinnedAndTheEncoderIsLast() {
        for model in WindowsVoiceModel.all {
            #expect(model.files.last?.name == "encoder.int8.onnx")
            #expect(model.files.allSatisfy { $0.sha256.count == 64 && $0.url.hasPrefix("https://") && !$0.url.contains("/main/") })
        }
    }

    @Test func theHashIsSha256() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("São-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        #expect(WindowsVoiceModels.sha256(file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func aDamagedModelIsTrackedInPlainWordsAndClearedOnRemoval() async throws {
        let models = try models(installed: [.parakeet], choice: "parakeet-v3")
        let folder = try #require(models.folder(of: .parakeet))
        await models.markDamaged(folder: folder)
        #expect(await models.damaged == ["parakeet-v3"])
        #expect(await models.phase == .failed("parakeet-v3", .damaged))
        let pt = WindowsVoiceModels.Failure.damaged.text(preferredLanguages: ["pt-BR"])
        let en = WindowsVoiceModels.Failure.damaged.text(preferredLanguages: ["en-US"])
        #expect(pt.contains("Não deu para carregar esta voz"))
        #expect(en.contains("Could not load this voice"))
        #expect(!pt.contains("Mac") && !en.contains("Mac") && !pt.contains("C++") && !en.contains("C++"))
        await models.perform(.remove("parakeet-v3"))
        await models.job?.value
        #expect(await models.damaged.isEmpty)
        #expect(await models.phase == .idle)
    }

    @Test func redownloadRemovesTruncatedSwappedAndBadEngineFiles() async throws {
        let contentA = Data("good-model-content".utf8)
        let contentB = Data("swap-model-content".utf8)
        #expect(contentA.count == contentB.count)
        let realSha = try #require(WindowsVoiceModels.sha256(writeTemp(contentA)))
        let model = WindowsVoiceModel(id: "tiny", name: "Tiny", folderName: "tiny", files: [
            .init(name: "good.onnx", url: "https://example.invalid/good", bytes: Int64(contentA.count), sha256: realSha),
            .init(name: "truncated.onnx", url: "https://example.invalid/trunc", bytes: Int64(contentA.count), sha256: realSha),
            .init(name: "swapped.onnx", url: "https://example.invalid/swap", bytes: Int64(contentA.count), sha256: realSha),
        ])
        let models = try models(of: [model])
        let folder = try #require(models.folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try contentA.write(to: folder.appendingPathComponent("good.onnx"))
        try Data("short".utf8).write(to: folder.appendingPathComponent("truncated.onnx"))
        try contentB.write(to: folder.appendingPathComponent("swapped.onnx"))
        try Data("not-a-dll".utf8).write(to: folder.appendingPathComponent("sherpa-onnx-c-api.dll"))

        try await WindowsVoiceModels.removeMismatchedFiles(of: model, in: folder)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("good.onnx").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("truncated.onnx").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("swapped.onnx").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("sherpa-onnx-c-api.dll").path))
    }

    private func hold(_ file: URL) throws -> HeldFile {
        let handle = CreateFileW(wideString(file.path), DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        try #require(handle != INVALID_HANDLE_VALUE)
        return HeldFile(handle)
    }

    @Test func aGoodModelFileHeldWhileItIsReadIsNotDeleted() async throws {
        let good = Data("good-model-content".utf8)
        let sha = try #require(WindowsVoiceModels.sha256(writeTemp(good)))
        let model = WindowsVoiceModel(id: "tiny", name: "Tiny", folderName: "tiny", files: [
            .init(name: "good.onnx", url: "https://example.invalid/good", bytes: Int64(good.count), sha256: sha),
        ])
        let models = try models(of: [model])
        let folder = try #require(models.folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("good.onnx")
        try good.write(to: file)
        let heldFile = try hold(file)
        defer { heldFile.close() }
        let waits = Locked<[Int]>([])

        try await WindowsVoiceModels.removeMismatchedFiles(of: model, in: folder, sleep: { milliseconds in
            waits.update { $0.append(milliseconds) }
            heldFile.close()
        })

        #expect(waits.value == [10])
        #expect(WindowsVoiceModels.isPresent(file))
        #expect(try Data(contentsOf: file) == good)
    }

    @Test func aGoodEngineLibraryHeldWhileItIsReadIsNotDeleted() async throws {
        let good = Data("good-engine-library".utf8)
        let sha = try #require(WindowsVoiceModels.sha256(writeTemp(good)))
        let model = WindowsVoiceModel(id: "tiny", name: "Tiny", folderName: "tiny", files: [])
        let models = try models(of: [model])
        let folder = try #require(models.folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = folder.appendingPathComponent("onnxruntime.dll")
        try good.write(to: library)
        let heldFile = try hold(library)
        defer { heldFile.close() }
        let waits = Locked<[Int]>([])

        try await WindowsVoiceModels.removeMismatchedFiles(
            of: model,
            in: folder,
            parts: ["onnxruntime.dll": sha],
            sleep: { milliseconds in
                waits.update { $0.append(milliseconds) }
                heldFile.close()
            }
        )

        #expect(waits.value == [10])
        #expect(WindowsVoiceModels.isPresent(library))
        #expect(try Data(contentsOf: library) == good)
    }

    @Test func aFolderOrBrokenLinkUnderAModelFileNameIsRemoved() async throws {
        let good = Data("good-model-content".utf8)
        let sha = try #require(WindowsVoiceModels.sha256(writeTemp(good)))
        let model = WindowsVoiceModel(id: "tiny", name: "Tiny", folderName: "tiny", files: [
            .init(name: "folder.onnx", url: "https://example.invalid/folder", bytes: Int64(good.count), sha256: sha),
            .init(name: "link.onnx", url: "https://example.invalid/link", bytes: Int64(good.count), sha256: sha),
        ])
        let models = try models(of: [model])
        let folder = try #require(models.folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let oldFolder = folder.appendingPathComponent("folder.onnx", isDirectory: true)
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: false)
        try Data("old".utf8).write(to: oldFolder.appendingPathComponent("inside"))
        let link = folder.appendingPathComponent("link.onnx")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("missing-target"))
        let waits = Locked<[Int]>([])

        try await WindowsVoiceModels.removeMismatchedFiles(of: model, in: folder, sleep: { milliseconds in
            waits.update { $0.append(milliseconds) }
        })

        #expect(waits.value.isEmpty)
        #expect(!WindowsVoiceModels.isPresent(oldFolder))
        #expect(!WindowsVoiceModels.isPresent(link))
    }

    @Test func aHeldRegularModelFileStaysAndFailsInUse() async throws {
        let good = Data("good-model-content".utf8)
        let sha = try #require(WindowsVoiceModels.sha256(writeTemp(good)))
        let model = WindowsVoiceModel(id: "tiny", name: "Tiny", folderName: "tiny", files: [
            .init(name: "good.onnx", url: "https://example.invalid/good", bytes: Int64(good.count), sha256: sha),
        ])
        let models = try models(of: [model])
        let folder = try #require(models.folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("good.onnx")
        try good.write(to: file)
        let heldFile = try hold(file)
        defer { heldFile.close() }
        let waits = Locked<[Int]>([])

        await #expect(throws: WindowsVoiceModels.Failure.inUse) {
            try await WindowsVoiceModels.removeMismatchedFiles(of: model, in: folder, sleep: { milliseconds in
                waits.update { $0.append(milliseconds) }
            })
        }

        #expect(waits.value == [10, 20, 40, 80, 160, 320])
        heldFile.close()
        #expect(WindowsVoiceModels.isPresent(file))
        #expect(try Data(contentsOf: file) == good)
    }

    @Test func hasValidFilesRefusesTruncatedAndSwappedBeforeCallingTheEngine() async throws {
        let good = Data("good-model-content".utf8)
        let swapped = Data("swap-model-content".utf8)
        let sha = try #require(WindowsVoiceModels.sha256(writeTemp(good)))
        let model = WindowsVoiceModel(id: "tiny", name: "Tiny", folderName: "tiny", files: [
            .init(name: "tokens.txt", url: "https://example.invalid/tokens", bytes: Int64(good.count), sha256: sha),
        ])
        let models = try models(of: [model])
        let folder = try #require(models.folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Missing engine DLLs must fail verification.
        try good.write(to: folder.appendingPathComponent("tokens.txt"))
        #expect(!WindowsVoiceModels.hasValidFiles(of: model, in: folder))
        // When invoked via WindowsParakeet, verify failure marks failedToLoad and invokes onLoadFailed without touching sherpa-onnx.
        let (failed, fail) = AsyncStream<Void>.makeStream()
        let engine = WindowsParakeet(folder: folder,
                                     verify: { WindowsVoiceModels.hasValidFiles(of: model, in: folder) },
                                     onLoadFailed: { fail.yield() })
        let loaded = await engine.waitUntilLoaded()
        #expect(!loaded && engine.didFailToLoad)
        for await _ in failed { break }
        // Truncated and same-size swapped model files must both fail verification.
        try Data("short".utf8).write(to: folder.appendingPathComponent("tokens.txt"))
        #expect(!WindowsVoiceModels.hasValidFiles(of: model, in: folder))
        try swapped.write(to: folder.appendingPathComponent("tokens.txt"))
        #expect(!WindowsVoiceModels.hasValidFiles(of: model, in: folder))
    }

    private func downloaded() throws -> Downloaded {
        let sha = try #require(WindowsVoiceModels.sha256(writeTemp(Downloaded.good)))
        let model = WindowsVoiceModel(id: "tiny", name: "Tiny", folderName: "tiny", files: ["tokens.txt", "encoder.int8.onnx"].map {
            .init(name: $0, url: "https://example.invalid/\($0)", bytes: Int64(Downloaded.good.count), sha256: sha)
        })
        let folder = try #require(try models(of: [model]).folder(of: model))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in model.files.map(\.name) + Downloaded.libraries {
            let file = folder.appendingPathComponent(name)
            try Downloaded.good.write(to: file)
            try Downloaded.date(file, Downloaded.then)
        }
        return Downloaded(model: model, folder: folder)
    }

    @Test func aModelThatPassedIsNotHashedAgainWhileItsFilesAreTheSame() throws {
        let here = try downloaded()
        #expect(here.passes())
        #expect(here.hash.take() == Downloaded.everything)
        #expect(here.passes())
        #expect(here.hash.take() == Downloaded.libraries, "the engine's libraries are code: they are read every time")
    }

    @Test func otherContentOfTheSameSizeWrittenAtAnotherTimeIsHashedAgain() throws {
        let here = try downloaded()
        #expect(here.passes())
        try Downloaded.swapped.write(to: here.tokens)
        try Downloaded.date(here.tokens, Downloaded.then + 100)
        #expect(!here.passes())
    }

    @Test func anotherSizeAtTheSameTimeIsCheckedAgain() throws {
        let here = try downloaded()
        #expect(here.passes())
        try Data("short".utf8).write(to: here.tokens)
        try Downloaded.date(here.tokens, Downloaded.then)
        #expect(!here.passes())
    }

    @Test func anotherFileMovedIntoItsPlaceWithTheSameSizeAndTimeIsHashedAgain() throws {
        let here = try downloaded()
        #expect(here.passes())
        let other = here.folder.appendingPathComponent("other")
        try Downloaded.swapped.write(to: other)
        try Downloaded.date(other, Downloaded.then)
        try FileManager.default.removeItem(at: here.tokens)
        try FileManager.default.moveItem(at: other, to: here.tokens)
        #expect(!here.passes())
    }

    /// A copy or a restore may put the old time back: the file system's own time of the last change still moves.
    @Test func aFileRewrittenWithItsOldTimePutBackIsHashedAgain() throws {
        let here = try downloaded()
        #expect(here.passes())
        // That time steps in ticks of up to 16 ms.
        Thread.sleep(forTimeInterval: 0.05)
        try Downloaded.swapped.write(to: here.tokens)
        try Downloaded.date(here.tokens, Downloaded.then)
        #expect(!here.passes())
    }

    @Test func aFileThatChangesWhileItIsHashedIsNotRemembered() throws {
        let here = try downloaded()
        here.hash.afterReading { if $0.lastPathComponent == "tokens.txt" { try? Downloaded.date($0, Downloaded.then + 100) } }
        #expect(here.passes())
        _ = here.hash.take()
        here.hash.afterReading { _ in }
        #expect(here.passes())
        #expect(here.hash.take() == (Downloaded.libraries + ["tokens.txt"]).sorted())
    }

    @Test func aFailedCheckIsNotRemembered() throws {
        let here = try downloaded()
        try Downloaded.swapped.write(to: here.tokens)
        #expect(!here.passes())
        #expect(!here.passes())
        #expect(here.hash.take().filter { $0 == "tokens.txt" }.count == 2)
    }

    /// Removing and downloading again both go through here.
    @Test func aRemovalForgetsWhatPassed() async throws {
        let here = try downloaded()
        #expect(here.passes())
        _ = here.hash.take()
        await WindowsParakeet.beginRemoval(of: here.folder)
        WindowsParakeet.endRemoval(of: here.folder)
        #expect(here.passes())
        #expect(here.hash.take() == Downloaded.everything)
    }

    /// A failing disk leaves size and time as they were. What a whole check refuses is not trusted afterwards.
    @Test func theWholeCheckReadsEverythingAndWhatItRefusesIsNotTrusted() throws {
        let here = try downloaded()
        #expect(here.passes())
        _ = here.hash.take()
        #expect(here.passes(trusting: false))
        #expect(here.hash.take() == Downloaded.everything)
        here.hash.rot("tokens.txt")
        #expect(here.passes(), "the known limit: only the next opening of the app reads it again")
        #expect(!here.passes(trusting: false))
        #expect(!here.passes())
    }

    @Test func anEngineThatDoesNotOpenHasItsFilesHashedAgain() async throws {
        let here = try downloaded()
        #expect(here.passes())
        _ = here.hash.take()
        let engine = WindowsParakeet(folder: here.folder, verify: { here.passes() },
                                     hooks: .init(load: { _, _, _ in nil }, lastFault: { 0 }, unload: { _ in }, read: { _, _, _ in nil }))
        #expect(await !engine.waitUntilLoaded())
        #expect(here.hash.take() == Downloaded.libraries)
        #expect(here.passes())
        #expect(here.hash.take() == Downloaded.everything)
    }

    private func writeTemp(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sha-\(UUID().uuidString)")
        made.append(url)
        try data.write(to: url)
        return url
    }

    @Test func aMissingOrBrokenLibraryFailsCleanlyWithoutCrashing() async throws {
        let models = try models(installed: [.parakeet], choice: "parakeet-v3")
        let folder = try #require(models.folder(of: .parakeet))
        // Empty placeholder DLL: LoadLibraryExW fails and must return nil without crashing.
        let (failed, fail) = AsyncStream<Void>.makeStream()
        let engine = WindowsParakeet(folder: folder, onLoadFailed: { fail.yield() })
        let loaded = await engine.waitUntilLoaded()
        #expect(!loaded)
        #expect(engine.didFailToLoad)
        for await _ in failed { break }
        await #expect(throws: VersaillesError.self) {
            try await engine.words(in: [WindowsParakeetTests.chunk([Int16](repeating: 0, count: 160))])
        }
    }

    @Test func removalBlocksAndWaitsForAnActiveLoad() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)", isDirectory: true)
        let key = WindowsParakeet.folderKey(folder)
        #expect(WindowsParakeet.enterLoad(key: key))
        let (waiting, wait) = AsyncStream<Void>.makeStream()
        let (removed, done) = AsyncStream<Void>.makeStream()
        let remover = Task {
            wait.yield()
            await WindowsParakeet.beginRemoval(of: folder)
            done.yield()
        }
        for await _ in waiting { break }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!WindowsParakeet.enterLoad(key: key), "new loads must wait while removal is pending")
        WindowsParakeet.leaveLoad(key: key)
        for await _ in removed { break }
        await remover.value
        #expect(!WindowsParakeet.enterLoad(key: key))
        WindowsParakeet.endRemoval(of: folder)
        #expect(WindowsParakeet.enterLoad(key: key))
        WindowsParakeet.leaveLoad(key: key)
    }

    /// Downloads for real, about 690 MB each: `VERSAILLES_VOICE_DOWNLOAD_TEST=<folder>`. Puts it under an accented name.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_VOICE_DOWNLOAD_TEST"] != nil), arguments: WindowsVoiceModel.all)
    func downloadsAndLoads(_ model: WindowsVoiceModel) async throws {
        let base = try #require(ProcessInfo.processInfo.environment["VERSAILLES_VOICE_DOWNLOAD_TEST"])
        let settings = "voz-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: settings) }
        let models = WindowsVoiceModels(root: URL(fileURLWithPath: base).appendingPathComponent("José São"), settings: settings)
        let (changes, changed) = AsyncStream<Void>.makeStream()
        await models.connect(changed: { changed.yield(); return Task {} }, moved: {})
        await models.perform(.download(model.id))
        await models.job?.value
        #expect(await models.phase == .idle)
        for await _ in changes { break }
        #expect(models.inUse == model)
        let engine = WindowsParakeet(folder: try #require(models.folder(of: model)))
        #expect(try await engine.words(in: [WindowsParakeetTests.chunk([Int16](repeating: 0, count: 16_000))]).isEmpty)
    }
}
