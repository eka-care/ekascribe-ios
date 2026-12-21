import Foundation

struct CreateSessionRequest: Encodable {
    let sessionId: String
    let templates: [String]
    let model: String
    let languageHint: [String]
    let transcriptLanguage: String
    let uploadType: String = "chunked"
    let communicationProtocol: String = "http"
    let sessionMode: String
    let patientDetails: CreateSessionPatientDTO?
    let additionalData: [String: String]?
    /// Where the session was started: "emr" (from an appointment) or "scribe".
    let source: String
    /// The appointment id for "emr", the session id for "scribe".
    let sourceId: String

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case templates
        case model
        case languageHint = "language_hint"
        case transcriptLanguage = "transcript_language"
        case uploadType = "upload_type"
        case communicationProtocol = "communication_protocol"
        case sessionMode = "session_mode"
        case patientDetails = "patient_details"
        case additionalData = "additional_data"
        case source
        case sourceId = "source_id"
    }
}

struct CreateSessionPatientDTO: Encodable {
    let oid: String?
    let name: String?
    let age: String?
    let gender: String?
}

struct EndSessionRequest: Encodable {
    let audioFilesSent: Int
    let audioFilesUploaded: Int

    enum CodingKeys: String, CodingKey {
        case audioFilesSent = "audio_files_sent"
        case audioFilesUploaded = "audio_files_uploaded"
    }
}
