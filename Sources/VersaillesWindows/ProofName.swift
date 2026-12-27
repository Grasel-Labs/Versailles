import Foundation
import VersaillesCore
import VersaillesRuntime

/// Proof only, never merged: the three ways to read the name, chosen by `VERSAILLES_PROOF_NAME`. `opening` is what Linux does.
enum ProofName {
    enum Way: String, Sendable { case today, pause, opening }
    typealias Heard = WindowsParakeet.NativeResult

    static let way = ProcessInfo.processInfo.environment["VERSAILLES_PROOF_NAME"].flatMap(Way.init) ?? .today
    /// "Tudo bem, obrigado.", 16 kHz, 16 bits: the same sound the Linux app puts before the voice.
    static let opening: [Float] = {
        guard way == .opening, let path = ProcessInfo.processInfo.environment["VERSAILLES_PROOF_OPENING"],
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return [] }
        return data.withUnsafeBytes { bytes in bytes.bindMemory(to: Int16.self).map { Float($0) / 32_768 } }
    }()
    private static let longest = 12 * 16_000, silence = 3_200

    static func read(_ samples: [Float], _ rate: Int32, by hear: ([Float]) -> Heard?) -> Heard? {
        let began = Date()
        let heard = rate == 16_000 && !opening.isEmpty ? afterTheOpening(samples, by: hear) : hear(samples)
        WindowsTrace.log("proof: read \(samples.count * 1000 / Int(rate)) ms in \(Int(Date().timeIntervalSince(began) * 1000)) ms chars=\(heard?.text.count ?? -1)")
        return heard
    }

    private static func afterTheOpening(_ samples: [Float], by hear: ([Float]) -> Heard?) -> Heard? {
        let before = beforeTheVoice(in: samples)
        var heard = readAll(Array(samples[before...]), by: hear)
        let marks = heard?.wordMarks.map { $0 + before } ?? []
        heard?.wordMarks = marks
        return heard
    }

    private static func beforeTheVoice(in samples: [Float]) -> Int {
        let window = 320, quiet: Float = 0.03
        let levels = stride(from: 0, to: samples.count, by: window).map { start in
            samples[start..<min(start + window, samples.count)].reduce(Float(0)) { $0 + $1 * $1 }
        }
        guard let loudest = levels.max(), let voice = levels.firstIndex(where: { $0 >= loudest * quiet * quiet }) else { return 0 }
        return max(0, voice * window - 8_000)
    }

    private static func readAll(_ samples: [Float], by hear: ([Float]) -> Heard?) -> Heard? {
        guard !samples.isEmpty, samples.count < longest else { return hear(samples) }
        let start = opening.count + silence
        guard let heard = hear(opening + [Float](repeating: 0, count: silence) + samples) else { return nil }
        let words = heard.text.split(whereSeparator: \.isWhitespace)
        guard words.isEmpty || heard.wordMarks.count == words.count + 1 else { return hear(samples) }
        let first = zip(words, heard.wordMarks).prefix { $0.1 < start - silence / 2 }.count, isThere = first < words.count
        return Heard(text: words[first...].joined(separator: " "), confidence: nil,
                     wordMarks: isThere ? heard.wordMarks[first...].map { max(0, $0 - start) } : [],
                     wordMinLogProbs: isThere ? heard.wordMinLogProbs.map { Array($0.dropFirst(first)) } : nil)
    }
}
