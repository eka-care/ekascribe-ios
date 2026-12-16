import Foundation

public struct SessionEvent: Sendable {
    public let sessionId: String
    public let eventName: SessionEventName
    public let eventType: EventType
    public let message: String
    public var metadata: [String: String]
    public let timestampMs: Int

    public init(
        sessionId: String,
        eventName: SessionEventName,
        eventType: EventType,
        message: String,
        metadata: [String: String] = [:],
        timestampMs: Int
    ) {
        self.sessionId = sessionId
        self.eventName = eventName
        self.eventType = eventType
        self.message = message
        self.metadata = metadata
        self.timestampMs = timestampMs
    }
}

public enum EventType: String, Sendable {
    case success
    case error
    case info
}

public enum SessionEventName: String, Sendable {
    case sessionStartInitiated
    case recordingStarted
    case sessionStartFailed
    case sessionPaused
    case sessionResumed
    case sessionStopInitiated
    case sessionCompleted
    case sessionFailed
    case audioFocusChanged
    case modelDownloadStarted
    case modelDownloadCompleted
    case modelDownloadFailed
    case modelDownloadCached
    case pipelineStopped
    case chunkEncoded
    case chunkUploadStarted
    case chunkUploaded
    case chunkUploadFailed
    case chunkProcessingFailed
    case chunkRetryStarted
    case chunkRetrySuccess
    case chunkRetryFailed
    case uploadRetryStarted
    case uploadRetryCompleted
    /// `POST voice/v1/sessions` succeeded. Metadata: `folderName`, `bid`.
    case createSessionSuccess
    /// `POST voice/v1/sessions` failed. Metadata: `error`.
    case createSessionFailed
    /// `POST voice/v1/sessions/{id}/end` succeeded.
    case endSessionSuccess
    /// `POST voice/v1/sessions/{id}/end` failed. Metadata: `error`.
    case endSessionFailed
    /// The recorded duration was saved on the session after End. Metadata: `durationSeconds`.
    case updateAudioDurationSuccess
    /// Saving the recorded duration failed. Metadata: `durationSeconds`, `error`.
    case updateAudioDurationFailed
    /// Legacy transaction flow only. The SDK now creates sessions through the Sessions API and
    /// sends `createSessionSuccess` / `createSessionFailed` instead.
    case initTransactionSuccess
    case initTransactionFailed
    /// Legacy transaction flow only; replaced by `endSessionSuccess` / `endSessionFailed`.
    case stopTransactionSuccess
    case stopTransactionFailed
    /// Sent only when a session saved by an older SDK version still needs the legacy commit call.
    case commitTransactionSuccess
    case commitTransactionFailed
    case pollResultSuccess
    case pollResultFailed
    case pollResultTimeout
    case transcriptReady
    case outputReady
    case sessionResultReceived
    case recorderSetupFailed
    case fullAudioGenerated
    case fullAudioGenerationFailed
    case fullAudioUploaded
    case fullAudioUploadFailed
    case sessionCancelled
    case micSelected
    case micRouteChanged
    case recordingAlert
    case recordingOffline
    case sessionQueuedForSync
    case sessionSyncStarted
    case sessionSynced
    case sessionSyncFailed
}
