import CWinNative
import Foundation
import VersaillesCore
import VersaillesRuntime

// The microphone of Linux behind the names of the shared files.

extension NativeMicrophone {
    /// ``RoomMicrophone/shared``. `mayBeMuted`: for whoever waits for a word at any time, and hears it when the person turns the
    /// microphone on again. A request is told at once that nobody will hear it.
    static func room(_ room: RoomMicrophone = .shared, mayBeMuted: Bool = false) -> NativeMicrophone {
        NativeMicrophone(start: { rate, channels, _, _, onChunk, onError, context in
                             room.start(rate: rate, channels: channels, onChunk: onChunk, onError: onError, context: context)
                         },
                         waitOpen: { room.waitOpen($0, for: .milliseconds(Int($1)), mayBeMuted: mayBeMuted) },
                         latency: { room.latency($0) }, stop: { room.stop($0) })
    }

    /// Who said words heard over what this computer plays (`SessionCoordinator.Dependencies.measureVoice`), which `read` may have to
    /// write down too. Nil: nobody can tell.
    static func whoSaid(_ words: String, at times: [UInt64]?, read: ParakeetHearing?) async -> MeasuredVoice? {
        await RoomMicrophone.shared.played?.whoSaid(words, at: times, read: read)
    }
}

extension WindowsAudioInput {
    /// The one that opens a microphone here: the other, with a `piece`, is of the devices of Windows.
    public convenience init() { self.init(device: .room()) }
    static var ofTheName: WindowsAudioInput { WindowsAudioInput(device: .room(mayBeMuted: true)) }
}

extension LinuxPermissionsProvider {
    /// No program outside a sandbox is asked for it.
    static func isMicrophoneConsentDenied() -> Bool { false }
}

extension MicrophoneCircumstances {
    /// What the sound server says now. A lid that is closed turns no microphone off here.
    static func current(errorCode: Int32, permissionsDenied: Bool) -> MicrophoneCircumstances {
        let denied = permissionsDenied || errorCode == Int32(VERSAILLES_WIN_AUDIO_ERR_ACCESS_DENIED)
        guard LinuxSpeech.hasSoundServer else { return MicrophoneCircumstances(lidClosed: nil, defaultInputIsBuiltIn: nil, accessDenied: denied ? true : nil) }
        var kind: Int32 = 0, muted: Int32 = 0
        let isThere = versailles_win_default_microphone_info(nil, 0, &kind, nil, nil, &muted) != 0
        return MicrophoneCircumstances(
            lidClosed: nil, defaultInputIsBuiltIn: isThere ? kind == 1 : nil, accessDenied: denied ? true : nil,
            noMicrophone: !denied && (!isThere || errorCode == Int32(VERSAILLES_WIN_AUDIO_ERR_NO_DEVICE)) ? true : nil,
            deviceInUse: errorCode == Int32(VERSAILLES_WIN_AUDIO_ERR_IN_USE) ? true : nil,
            muted: muted != 0 || errorCode == Int32(VERSAILLES_LINUX_AUDIO_ERR_MUTED) ? true : nil)
    }
}

extension MicrophoneInUse {
    static func current() -> MicrophoneInUse? {
        var name = [CChar](repeating: 0, count: 256), kind: Int32 = 0, rate: Int32 = 0, channels: Int32 = 0
        guard versailles_win_default_microphone_info(&name, Int32(name.count), &kind, &rate, &channels, nil) != 0 else { return nil }
        // The name of a headset has its Bluetooth address in it.
        var hash = [CChar](repeating: 0, count: 65)
        let bytes = name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        guard !bytes.isEmpty, versailles_win_sha256_bytes(bytes, bytes.count, &hash) != 0 else { return nil }
        let kinds: [Int32: FailureReportVoice.Microphone] = [1: .builtIn, 2: .bluetooth, 3: .usb]
        return MicrophoneInUse(key: String(decoding: hash.prefix(12).map { UInt8(bitPattern: $0) }, as: UTF8.self), kind: kinds[kind] ?? .other,
                               sampleRate: Double(rate), channels: Int(channels))
    }
}
