import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform

/// Secret storage backed by the Windows Credential Manager (`wincred`).
///
/// Each `SecretRef` maps to a generic credential named
/// `"<service>/<ref.name>"`; the blob holds the UTF-8 secret. Secret values
/// never appear in errors or descriptions.
///
/// Windows keeps at most `pieceBytes` in one credential, and a signed-in session
/// is longer. The rest of a long secret goes to `"<name>#<stamp>.<n>"`, and the
/// comment of the main credential says which stamp and how many. The main one
/// is written last, so a secret is read whole, the old one or the new one.
public struct WindowsCredentialStore: SecretStore, WindowsKeyRemoving, Sendable {
    /// Credential target prefix; keeps Versailles secrets grouped and
    /// distinguishable from other Credential Manager entries.
    public let service: String

    /// A test puts a deletion that Windows refuses in its place.
    var erase: @Sendable (String) -> DWORD = WindowsCredentialStore.erase

    /// `CRED_MAX_CREDENTIAL_BLOB_SIZE`.
    static let pieceBytes = SplitCredentialStorage.pieceBytes
    /// One reader or writer at a time inside this process; `withLock` also takes a named Win32 mutex across processes.
    private static let lock = NSLock()

    public init(service: String = "dev.versailles.secrets") {
        self.service = service
    }

    private func targetName(for ref: SecretRef) -> String {
        "\(service)/\(ref.name)"
    }

    private struct Backend: SplitCredentialBackend {
        let store: WindowsCredentialStore
        func read(_ name: String) throws -> SplitCredentialRecord? { try store.read(name) }
        func write(_ bytes: [UInt8], to name: String, comment: String?) throws { try store.write(bytes, to: name, comment: comment) }
        func delete(_ name: String) throws { try store.delete(name) }
        func listPieces(of target: String) throws -> [String] { try store.storedPieces(of: target) }
        func newStamp() -> String { UUID().uuidString }
        func withLock<T>(_ body: () throws -> T) throws -> T { try store.withLock(body) }
    }

    private static func mutexName(for service: String) -> String {
        let clean = String(service.map {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") ? $0 : "_"
        })
        return "Local\\dev.versailles.credentials.\(clean.prefix(180))"
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try Self.lock.withLock {
            let handle = Self.mutexName(for: service).withCString(encodedAs: UTF16.self) {
                CreateMutexW(nil, false, $0)
            }
            guard let handle else {
                throw VersaillesError.system(operation: "credential.lock", code: Int32(GetLastError()))
            }
            defer { _ = CloseHandle(handle) }
            let wait = WaitForSingleObject(handle, 15_000)
            let waitAbandoned = DWORD(0x80) // WAIT_ABANDONED
            guard wait == DWORD(WAIT_OBJECT_0) || wait == waitAbandoned else {
                let code = wait == DWORD(WAIT_TIMEOUT) ? DWORD(ERROR_TIMEOUT) : GetLastError()
                throw VersaillesError.system(operation: "credential.lock", code: Int32(code))
            }
            defer { _ = ReleaseMutex(handle) }
            return try body()
        }
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        try SplitCredentialStorage.read(target: targetName(for: ref), using: Backend(store: self))
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        try SplitCredentialStorage.set(secret, target: targetName(for: ref), using: Backend(store: self))
    }

    public func removeSecret(for ref: SecretRef) async throws {
        try SplitCredentialStorage.remove(target: targetName(for: ref), using: Backend(store: self))
    }

    /// The pieces of `target` that Windows holds, named by its main credential or not: a write that never ended, or a
    /// deletion that Windows refused, leaves some with part of the secret.
    private func storedPieces(of target: String) throws -> [String] {
        var filter = wideString("\(target)#*")
        var count: DWORD = 0, found: UnsafeMutablePointer<PCREDENTIALW?>?
        guard filter.withUnsafeMutableBufferPointer({ CredEnumerateW($0.baseAddress, 0, &count, &found) }), let found else {
            let code = GetLastError()
            if code == DWORD(ERROR_NOT_FOUND) { return [] }
            throw VersaillesError.system(operation: "credential.list", code: Int32(code))
        }
        defer { CredFree(found) }
        return UnsafeBufferPointer(start: found, count: Int(count)).compactMap { entry -> String? in
            guard let name = entry?.pointee.TargetName.map({ String(decodingCString: $0, as: UTF16.self) }) else { return nil }
            // `<stamp>.<n>` alone: another secret may have a name that starts the same way.
            return SplitCredentialStorage.isPiece(name, of: target) ? name : nil
        }
    }

    private func read(_ name: String) throws -> SplitCredentialRecord? {
        var target = wideString(name)
        var credential: UnsafeMutablePointer<CREDENTIALW>?
        let found = target.withUnsafeMutableBufferPointer { buffer in
            CredReadW(buffer.baseAddress, DWORD(CRED_TYPE_GENERIC), 0, &credential)
        }
        guard found, let credential else {
            let code = GetLastError()
            if code == DWORD(ERROR_NOT_FOUND) { return nil }
            throw VersaillesError.system(operation: "credential.read", code: Int32(code))
        }
        defer { CredFree(credential) }
        let record = credential.pointee
        guard record.CredentialBlobSize > 0, let blob = record.CredentialBlob else { return nil }
        let bytes = Array(UnsafeBufferPointer(start: blob, count: Int(record.CredentialBlobSize)))
        return SplitCredentialRecord(bytes: bytes, comment: record.Comment.map { String(decodingCString: $0, as: UTF16.self) })
    }

    private func write(_ bytes: [UInt8], to name: String, comment: String? = nil) throws {
        var target = wideString(name)
        var userName = wideString(service)
        var note = wideString(comment ?? "")
        try target.withUnsafeMutableBufferPointer { targetBuffer in
            try userName.withUnsafeMutableBufferPointer { userBuffer in
                try note.withUnsafeMutableBufferPointer { noteBuffer in
                    try bytes.withUnsafeBufferPointer { blobBuffer in
                        var record = CREDENTIALW()
                        record.Type = DWORD(CRED_TYPE_GENERIC)
                        record.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)
                        record.TargetName = targetBuffer.baseAddress
                        record.UserName = userBuffer.baseAddress
                        record.Comment = comment == nil ? nil : noteBuffer.baseAddress
                        record.CredentialBlobSize = DWORD(blobBuffer.count)
                        record.CredentialBlob = UnsafeMutablePointer<BYTE>(mutating: blobBuffer.baseAddress)
                        let written = withUnsafeMutablePointer(to: &record) { CredWriteW($0, 0) }
                        guard written else {
                            throw VersaillesError.system(operation: "credential.write", code: Int32(GetLastError()))
                        }
                    }
                }
            }
        }
    }

    private func delete(_ name: String) throws {
        let code = erase(name)
        if code != 0, code != DWORD(ERROR_NOT_FOUND) {
            throw VersaillesError.system(operation: "credential.delete", code: Int32(code))
        }
    }

    /// The deletion of Windows: 0, or its error code.
    static func erase(_ name: String) -> DWORD {
        name.withCString(encodedAs: UTF16.self) { CredDeleteW($0, DWORD(CRED_TYPE_GENERIC), 0) } ? 0 : GetLastError()
    }

    /// Every secret of this service, whatever its name. It goes on past one that Windows refuses, and then says so.
    func removeAll() throws {
        try withLock {
            var filter = wideString("\(service)/*")
            var count: DWORD = 0, found: UnsafeMutablePointer<PCREDENTIALW?>?
            guard filter.withUnsafeMutableBufferPointer({ CredEnumerateW($0.baseAddress, 0, &count, &found) }), let found else {
                let code = GetLastError()
                if code == DWORD(ERROR_NOT_FOUND) { return }
                throw VersaillesError.system(operation: "credential.list", code: Int32(code))
            }
            defer { CredFree(found) }
            var refusal: DWORD?
            for credential in UnsafeBufferPointer(start: found, count: Int(count)).compactMap({ $0?.pointee })
            where !CredDeleteW(credential.TargetName, credential.Type, 0) {
                refusal = GetLastError()
            }
            if let refusal { throw VersaillesError.system(operation: "credential.delete", code: Int32(refusal)) }
        }
    }
}
