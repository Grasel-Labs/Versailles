import AVFoundation
import Foundation
import os
import VersaillesCore
import VersaillesRuntime
import VersaillesPlatform

extension MicrophoneLane: AgentTestAudioLane {}

public extension WakeEngineAudioSource {
    /// The agent test mode: hears `room` instead of a device, and everything after the device is the same. No permission is
    /// read and no engine is made. With `musicFilter`, the recording goes through the same ``MicrophoneLane`` as the device
    /// and hears what the test's played file played; without it, nothing is filtered and who spoke is told only by whether
    /// the Mac plays (``VoiceInTheRoom/hearsARecording(_:)``).
    convenience init(room: AgentTestRoom, tail: MicrophoneTail?, musicFilter: MusicFilter? = nil) {
        // The moment of the block being handed over; the frame asks for it at once, on the same thread.
        let moment = OSAllocatedUnfairLock(initialState: UInt64(0))
        self.init(driver: Driver(mayOpenMicrophone: { true }, open: { onBuffer, _ in
            let leave = room.listen { chunk in
                guard let buffer = Self.buffer(of: chunk) else { return false }
                let host = chunk.hostTimeNanos
                moment.withLock { $0 = host }
                let time: AVAudioTime?
                if musicFilter != nil {
                    // The stamp is the end of the block; the lane aligns its first sample in the reference.
                    let frames = chunk.data.count / MemoryLayout<Int16>.size
                    let first = Double(host) / 1e9 - Double(frames) / Double(Self.format.sampleRate)
                    time = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: first))
                } else {
                    time = nil
                }
                onBuffer(buffer, time)
                return true
            }
            return Capture(close: leave)
        }), musicFilter: musicFilter, tail: tail, hostTime: { moment.withLock { $0 } })
    }

    private static func buffer(of chunk: AudioChunk) -> AVAudioPCMBuffer? {
        let frames = chunk.data.count / MemoryLayout<Int16>.size
        guard let format = PCMDataEncoder.avFormat(for: chunk.format),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.int16ChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        chunk.data.withUnsafeBytes { UnsafeMutableRawPointer(samples[0]).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return buffer
    }
}
