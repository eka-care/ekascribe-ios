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
    /// A call or another app is using the microphone.
    case microphoneBusy
    /// The device has no usable microphone input.
    case microphoneUnavailable
    case retryExhausted
    case txnLimitReached
    case noAudioRecorded
    case sessionExpired
    case authenticationRequired
    case unknown
}

extension ErrorCode {
    var analyticsName: String {
        var result = ""
        for character in rawValue {
            if character.isUppercase, !result.isEmpty { result.append("_") }
            result.append(character)
        }
        return result.uppercased()
    }
}
