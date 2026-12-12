@preconcurrency import AVFoundation

/// Microphone permission (iOS 17+ / macOS 14+ API).
public enum MicrophonePermission {
    /// Shows the system prompt the first time; afterwards returns the stored answer.
    public static func request() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    public static var isGranted: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }
}
