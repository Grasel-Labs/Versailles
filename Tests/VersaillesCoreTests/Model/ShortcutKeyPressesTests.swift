import Testing
import VersaillesCore

struct ShortcutKeyPressesTests {
    @Test func onlyDrawnKeysMoveInEitherOrder() {
        var row = ShortcutKeyPresses(keys: ["Fn", "Control"])
        row.set("A", down: true, at: 0)
        row.set("Control", down: true, at: 0)
        #expect(row.down == ["Control"])
        row.set("Fn", down: true, at: 0.1)
        #expect(row.down == ["Control", "Fn"])
        row.set("Control", down: false, at: 0.2)
        #expect(row.down == ["Fn"])
        row.set("Fn", down: false, at: 0.3)
        #expect(row.down.isEmpty)
    }

    @Test func bothSidesAndPointerCanHoldOneKey() {
        var row = ShortcutKeyPresses(keys: ["Shift"])
        row.set("Shift", source: .left, down: true, at: 0)
        row.set("Shift", source: .right, down: true, at: 0.1)
        row.set("Shift", source: .left, down: false, at: 0.2)
        #expect(row.down == ["Shift"])
        row.set("Shift", source: .pointer, down: true, at: 0.3)
        row.set("Shift", source: .right, down: false, at: 0.4)
        #expect(row.down == ["Shift"])
        row.set("Shift", source: .pointer, down: false, at: 0.5)
        #expect(row.down.isEmpty)
    }

    @Test func aTapLastsThroughThePressAndANewPressCancelsItsRelease() {
        var row = ShortcutKeyPresses(keys: ["F20"])
        row.set("F20", down: true, at: 0)
        row.set("F20", down: false, at: 0.001)
        #expect(row.down == ["F20"])
        #expect(row.nextRelease == 0.09)
        row.set("F20", down: true, at: 0.05)
        row.advance(to: 0.1)
        #expect(row.down == ["F20"])
        #expect(row.nextRelease == nil)
        row.set("F20", down: false, at: 0.11)
        row.advance(to: 0.2)
        #expect(row.down.isEmpty)
        #expect(row.nextRelease == nil)
    }

    @Test func losingFocusClearsHeldAndPendingKeys() {
        var row = ShortcutKeyPresses(keys: ["Option", "Space"])
        row.set("Option", down: true, at: 0)
        row.set("Space", down: true, at: 0)
        row.set("Space", down: false, at: 0.01)
        row.reset()
        #expect(row.down.isEmpty)
        #expect(row.nextRelease == nil)
    }
}
