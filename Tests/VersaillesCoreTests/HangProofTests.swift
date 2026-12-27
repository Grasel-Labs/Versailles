import Testing

// Throwaway: proves that CI names a test that hangs. Never merged.
@Test("a display name that must not show", arguments: ["an argument that must not show"])
func hangsOnPurpose(_ value: String) async throws {
    try await Task.sleep(for: .seconds(100_000))
}
