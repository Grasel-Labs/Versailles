import Foundation
import Testing
import VersaillesCore
import VersaillesWindows
import WinSDK

@Test("The portable modules read the person's Windows languages, not Foundation's fixed answer")
func theCoreGetsTheWindowsLanguages() {
    let before = Locale.windowsLanguages
    defer { Locale.windowsLanguages = before }
    Locale.windowsLanguages = ["x-unset"]
    adoptWindowsLanguages()
    // Asked here apart from adoptWindowsLanguages: the list Windows itself gives.
    let expected = windowsPreferredUILanguages()
    #expect(!expected.isEmpty, "Windows has no preferred UI languages")
    #expect(Locale.windowsLanguages != ["x-unset"])
    #expect(Locale.windowsLanguages == expected)
}

private func windowsPreferredUILanguages() -> [String] {
    var count: ULONG = 0, size: ULONG = 0
    guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, nil, &size), size > 0 else { return [] }
    var names = [WCHAR](repeating: 0, count: Int(size))
    guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, &names, &size) else { return [] }
    return names.split(separator: 0).map { String(decoding: $0, as: UTF16.self) }
}
