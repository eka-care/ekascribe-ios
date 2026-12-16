import Foundation

public enum ErrorCode: String, Codable, Sendable {
    case micPermissionDenied
    case sessionAlreadyActive
    case invalidConfig
    case encoderFailed
    case uploadFailed
    case modelLoadFailed
    case networkUnavailable
    case dbError
    case invalidStateTransition
    case initTransactionFailed
    case stopTransactionFailed
    case commitTransactionFailed
    case pollTimeout
    case transcriptionFailed
    case recorderSetupFailed
    case retryExhausted
    case txnLimitReached
    case noAudioRecorded
    case sessionExpired
    case authenticationRequired
    case unknown
}

extension ErrorCode {
    /// The code in UPPER_SNAKE (`noAudioRecorded` → `NO_AUDIO_RECORDED`), the form used in session
    /// event metadata across platforms, so analytics read the same everywhere.
    var analyticsName: String {
        var result = ""
        for character in rawValue {
            if character.isUppercase, !result.isEmpty { result.append("_") }
            result.append(character)
        }
        return result.uppercased()
    }
}
