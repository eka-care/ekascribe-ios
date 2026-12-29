import Foundation

public enum ScribeRecordingAlert: String, Sendable {
    case micInUse
    /// The call or app that took the mic has let it go; the session is still paused.
    case micAvailable
    case stillRecording
    case pausedNoResponse
    case lowBattery
    case durationLimitReached
}

public struct ScribeUnfinishedSession: Sendable, Identifiable {
    public var id: String { sessionId }
    public let sessionId: String
    public let createdAt: Date
    public let recordedMs: Int
    public let patientName: String?
    public let patientId: String?
    public let visitId: String?

    public init(sessionId: String, createdAt: Date, recordedMs: Int, patientName: String?, patientId: String?, visitId: String?) {
        self.sessionId = sessionId
        self.createdAt = createdAt
        self.recordedMs = recordedMs
        self.patientName = patientName
        self.patientId = patientId
        self.visitId = visitId
    }
}

struct SessionPatientMetadata: Codable {
    var name: String?
    var patientId: String?
    var age: Int?
    var sex: String?
    var visitId: String?

    init(_ patient: PatientDetail?) {
        name = patient?.name
        patientId = patient?.patientId
        age = patient?.age
        sex = patient?.biologicalSex
        visitId = patient?.visitId
    }

    var encoded: String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(_ raw: String?) -> SessionPatientMetadata? {
        guard let data = raw?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SessionPatientMetadata.self, from: data)
    }
}

public struct ScribePendingSession: Sendable, Identifiable {
    public var id: String { sessionId }
    public let sessionId: String
    public let createdAt: Date
    public let recordedMs: Int
    public let patientName: String?
    public let patientId: String?
    public let visitId: String?
    public let isSyncing: Bool
    public let failureMessage: String?

    public init(sessionId: String, createdAt: Date, recordedMs: Int, patientName: String?, patientId: String?, visitId: String?, isSyncing: Bool, failureMessage: String?) {
        self.sessionId = sessionId
        self.createdAt = createdAt
        self.recordedMs = recordedMs
        self.patientName = patientName
        self.patientId = patientId
        self.visitId = visitId
        self.isSyncing = isSyncing
        self.failureMessage = failureMessage
    }
}
