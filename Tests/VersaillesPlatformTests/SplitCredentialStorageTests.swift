import Foundation
import Testing
import VersaillesCore
@testable import VersaillesPlatform

@Suite("SplitCredentialStorage")
struct SplitCredentialStorageTests {
    private final class MemoryStore: @unchecked Sendable {
        let stateLock = NSLock()
        let operationLock = NSRecursiveLock()
        var records: [String: SplitCredentialRecord] = [:]
        var deleteOrder: [String] = []
        var refusedDeletes: Set<String> = []
        var failWriteTo: String?
        var failReadOf: String?
        var onAfterMainWrite: ((String) -> Void)?
        var onBeforeListPieces: ((String) -> Void)?
        var onBeforeMainDelete: ((String) -> Void)?

        func snapshot() -> [String: SplitCredentialRecord] {
            stateLock.withLock { records }
        }
    }

    private struct Backend: SplitCredentialBackend {
        let store: MemoryStore
        let useLock: Bool
        let stamp: String

        func read(_ name: String) throws -> SplitCredentialRecord? {
            if store.failReadOf == name { throw VersaillesError.system(operation: "credential.read", code: 5) }
            return store.stateLock.withLock { store.records[name] }
        }

        func write(_ bytes: [UInt8], to name: String, comment: String?) throws {
            if store.failWriteTo == name { throw VersaillesError.system(operation: "credential.write", code: 5) }
            store.stateLock.withLock { store.records[name] = SplitCredentialRecord(bytes: bytes, comment: comment) }
            if !name.contains("#"), let hook = store.onAfterMainWrite {
                store.onAfterMainWrite = nil
                hook(name)
            }
        }

        func delete(_ name: String) throws {
            if !name.contains("#"), let hook = store.onBeforeMainDelete {
                store.onBeforeMainDelete = nil
                hook(name)
            }
            store.stateLock.withLock { store.deleteOrder.append(name) }
            if store.refusedDeletes.contains(name) {
                throw VersaillesError.system(operation: "credential.delete", code: 5)
            }
            _ = store.stateLock.withLock { store.records.removeValue(forKey: name) }
        }

        func listPieces(of target: String) throws -> [String] {
            if let hook = store.onBeforeListPieces {
                store.onBeforeListPieces = nil
                hook(target)
            }
            return store.stateLock.withLock {
                store.records.keys.filter { SplitCredentialStorage.isPiece($0, of: target) }.sorted()
            }
        }

        func newStamp() -> String { stamp }

        func withLock<T>(_ body: () throws -> T) throws -> T {
            if useLock { return try store.operationLock.withLock(body) }
            return try body()
        }
    }

    private let target = "dev.versailles.secrets/key"

    @Test("ordinary round-trips, UTF-8, boundaries, overwrites, and unrelated names")
    func ordinaryCases() throws {
        let store = MemoryStore()
        let backend = Backend(store: store, useLock: true, stamp: "11111111-1111-1111-1111-111111111111")
        let other = Backend(store: store, useLock: true, stamp: "22222222-2222-2222-2222-222222222222")

        // 1. absent read & 2. absent remove
        #expect(try SplitCredentialStorage.read(target: target, using: backend) == nil)
        try SplitCredentialStorage.remove(target: target, using: backend)

        // 3. short ASCII, 4. UTF-8, 5. exact piece boundary (2560), 6. boundary + 1 (2561)
        for value in ["first", "s3nh4-pãsswörd-🔐-ümlaut", String(repeating: "a", count: 2560), String(repeating: "b", count: 2561)] {
            try SplitCredentialStorage.set(Secret(value), target: target, using: backend)
            #expect(try SplitCredentialStorage.read(target: target, using: backend)?.reveal() == value)
        }

        // 7. long -> long overwrite replaces stamp and sweeps old pieces
        let longOne = "x" + String(repeating: "é", count: 4000)
        let longTwo = String(repeating: "y", count: 6000)
        try SplitCredentialStorage.set(Secret(longOne), target: target, using: backend)
        #expect(store.snapshot().count == 4)
        try SplitCredentialStorage.set(Secret(longTwo), target: target, using: other)
        #expect(try SplitCredentialStorage.read(target: target, using: other)?.reveal() == longTwo)
        #expect(store.snapshot().count == 3)

        // 8. long -> short sweeps all pieces
        try SplitCredentialStorage.set(Secret("short"), target: target, using: backend)
        #expect(store.snapshot().keys.sorted() == [target])

        // 9. unrelated key with `#` prefix is untouched; 10. orphan piece is swept on save
        let unrelated = "\(target)#other"
        let orphan = "\(target)#33333333-3333-3333-3333-333333333333.1"
        store.records[unrelated] = SplitCredentialRecord(bytes: Array("keep".utf8))
        store.records[orphan] = SplitCredentialRecord(bytes: Array("stale".utf8))
        try SplitCredentialStorage.set(Secret("fresh"), target: target, using: backend)
        #expect(store.snapshot().keys.sorted() == [target, unrelated])

        // 11. damaged comment count is ignored safely
        #expect(SplitCredentialStorage.pieces(of: target, comment: "versailles-pieces 11111111-1111-1111-1111-111111111111 999").isEmpty)
        #expect(!SplitCredentialStorage.isPiece(unrelated, of: target))
        #expect(!SplitCredentialStorage.isPiece("other#11111111-1111-1111-1111-111111111111.1", of: target))
    }

    @Test("concurrent writer winning before sweep keeps its live pieces while superseded pieces are dropped")
    func winnerPiecesSurviveSweepEvenWithoutLock() throws {
        let store = MemoryStore()
        let stampA = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        let stampB = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        let writerA = Backend(store: store, useLock: false, stamp: stampA)
        let writerB = Backend(store: store, useLock: false, stamp: stampB)
        let valueA = String(repeating: "a", count: 7000)
        let valueB = String(repeating: "b", count: 7000)

        store.onAfterMainWrite = { _ in
            try? SplitCredentialStorage.set(Secret(valueB), target: target, using: writerB)
        }
        try SplitCredentialStorage.set(Secret(valueA), target: target, using: writerA)

        // Writer B won: its secret must still read whole, and writer A's pieces must be gone.
        #expect(try SplitCredentialStorage.read(target: target, using: writerB)?.reveal() == valueB)
        #expect(store.snapshot().keys.allSatisfy { !$0.contains(stampA) })
    }

    @Test("remove during set sweep leaves target absent and removes superseded pieces")
    func removeBeforeSweepDoesNotLeaveOrphans() throws {
        let store = MemoryStore()
        let stampA = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        let writerA = Backend(store: store, useLock: false, stamp: stampA)

        store.onAfterMainWrite = { _ in
            try? SplitCredentialStorage.remove(target: target, using: writerA)
        }
        try SplitCredentialStorage.set(Secret(String(repeating: "a", count: 7000)), target: target, using: writerA)

        #expect(store.snapshot().isEmpty)
    }

    @Test("transient read error during sweep preserves the newly written secret")
    func transientReadErrorDuringSweepKeepsNewSecret() throws {
        let store = MemoryStore()
        let writer = Backend(store: store, useLock: true, stamp: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        let value = String(repeating: "a", count: 7000)
        store.failReadOf = target
        try SplitCredentialStorage.set(Secret(value), target: target, using: writer)
        store.failReadOf = nil
        #expect(try SplitCredentialStorage.read(target: target, using: writer)?.reveal() == value)
    }

    @Test("remove deletes staged pieces that arrived before main was deleted when target stays absent")
    func removeCleansLateStagedPieces() throws {
        let store = MemoryStore()
        let backend = Backend(store: store, useLock: false, stamp: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        let latePiece = "\(target)#cccccccc-cccc-cccc-cccc-cccccccccccc.1"
        try SplitCredentialStorage.set(Secret("short"), target: target, using: backend)
        store.onBeforeMainDelete = { _ in
            store.records[latePiece] = SplitCredentialRecord(bytes: Array("part".utf8))
        }
        try SplitCredentialStorage.remove(target: target, using: backend)
        #expect(store.snapshot().isEmpty)
    }

    @Test("serialized lock prevents a deleted key from resurrecting across interleaved writers")
    func lockedInterleavingNeverResurrectsOrCorrupts() throws {
        let store = MemoryStore()
        let stampA = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        let stampB = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        let writerA = Backend(store: store, useLock: true, stamp: stampA)
        let writerB = Backend(store: store, useLock: true, stamp: stampB)
        let longA = String(repeating: "a", count: 6000)
        let longB = String(repeating: "b", count: 6000)
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "cred-race", attributes: .concurrent)
        for round in 0..<40 {
            group.enter()
            queue.async {
                defer { group.leave() }
                if round % 3 == 0 {
                    try? SplitCredentialStorage.set(Secret(longA), target: target, using: writerA)
                } else if round % 3 == 1 {
                    try? SplitCredentialStorage.set(Secret(longB), target: target, using: writerB)
                } else {
                    try? SplitCredentialStorage.remove(target: target, using: writerA)
                }
                if let value = try? SplitCredentialStorage.read(target: target, using: writerB)?.reveal() {
                    #expect(value == longA || value == longB)
                }
            }
        }
        group.wait()
        // Final state must be empty or one complete secret with zero orphan pieces.
        let records = store.snapshot()
        if let main = records[target] {
            let expectedPieces = Set(SplitCredentialStorage.pieces(of: target, comment: main.comment))
            #expect(Set(records.keys) == expectedPieces.union([target]))
        } else {
            #expect(records.isEmpty)
        }
    }

    @Test("failed write cleans only its own staged pieces and keeps the previous secret")
    func failedWritePreservesPreviousSecret() throws {
        let store = MemoryStore()
        let old = Backend(store: store, useLock: true, stamp: "11111111-1111-1111-1111-111111111111")
        let failing = Backend(store: store, useLock: true, stamp: "22222222-2222-2222-2222-222222222222")
        let previous = String(repeating: "p", count: 6000)
        try SplitCredentialStorage.set(Secret(previous), target: target, using: old)

        store.failWriteTo = target
        #expect(throws: (any Error).self) {
            try SplitCredentialStorage.set(Secret(String(repeating: "n", count: 6000)), target: target, using: failing)
        }
        #expect(try SplitCredentialStorage.read(target: target, using: old)?.reveal() == previous)
        #expect(store.snapshot().keys.allSatisfy { !$0.contains("22222222") })
    }

    @Test("remove deletes pieces before main, continues past refusal, and retry clears the rest")
    func removeGoesOnPastRefusal() throws {
        let store = MemoryStore()
        let backend = Backend(store: store, useLock: true, stamp: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        try SplitCredentialStorage.set(Secret(String(repeating: "z", count: 7000)), target: target, using: backend)
        let pieces = store.snapshot().keys.filter { $0 != target }.sorted()
        let refused = try #require(pieces.first)
        store.refusedDeletes = [refused]

        #expect(throws: (any Error).self) {
            try SplitCredentialStorage.remove(target: target, using: backend)
        }
        #expect(store.deleteOrder.last == target)
        #expect(Set(store.deleteOrder) == Set(pieces + [target]))
        #expect(store.snapshot().keys.sorted() == [refused])

        store.refusedDeletes = []
        try SplitCredentialStorage.remove(target: target, using: backend)
        #expect(store.snapshot().isEmpty)
    }

    @Test("missing piece reads as nil")
    func missingPieceReturnsNil() throws {
        let store = MemoryStore()
        let backend = Backend(store: store, useLock: true, stamp: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        try SplitCredentialStorage.set(Secret(String(repeating: "z", count: 7000)), target: target, using: backend)
        let first = try #require(store.snapshot().keys.first { $0.contains("#") })
        store.records.removeValue(forKey: first)
        #expect(try SplitCredentialStorage.read(target: target, using: backend) == nil)
    }
}
