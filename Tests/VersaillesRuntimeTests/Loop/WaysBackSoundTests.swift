import Foundation
import Testing
import VersaillesPlatform
@testable import VersaillesRuntime

private final class ScriptedSound: SoundLevelKeeping, @unchecked Sendable {
    private struct State {
        let levels: [SoundLevel]
        var read = 0
    }

    private let state: Box<State>

    init(_ volumes: [Float]) {
        state = Box(State(levels: volumes.map { SoundLevel(output: "speakers", volume: $0, isMuted: false) }))
    }

    func level() async -> SoundLevel? {
        var answer: SoundLevel?
        state.update { state in
            defer { state.read += 1 }
            answer = state.levels[min(state.read, state.levels.count - 1)]
        }
        return answer
    }

    func restore(_ level: SoundLevel, from left: SoundLevel) async -> Bool { false }
}

@Suite("The sound a request left")
struct WaysBackSoundTests {
    private static func level(_ volume: Float) -> SoundLevel {
        SoundLevel(output: "speakers", volume: volume, isMuted: false)
    }

    private static func left(_ volumes: [Float]) async -> SoundLevel? {
        let sound = ScriptedSound(volumes), time = ManualTimeSource(), finished = Box(false)
        let reading = Task {
            defer { finished.value = true }
            return await WaysBack.soundLeft(after: level(volumes[0]), in: sound, clock: time.source)
        }
        while !finished.value {
            if !time.advanceToNextWake() { await Task.yield() }
        }
        return await reading.value
    }

    @Test("one change of the request is taken back", arguments: [
        [0.5, 0.5625, 0.5625], [0.5, 0.5, 0.5],
    ])
    func oneChange(volumes: [Float]) async {
        let expected = volumes[1] == volumes[0] ? volumes[0] : volumes[1]
        #expect(await Self.left(volumes)?.volume == expected)
    }

    @Test("a second change may be the person's and stops the way back")
    func secondChange() async {
        #expect(await Self.left([0.5, 0.5625, 0.5625, 0.775, 0.775]) == nil)
    }
}
