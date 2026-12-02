import Foundation

// MARK: - Session details

/// A session as the v1 sessions API returns it: its state and every document it produced
/// (notes, transcript, context). Mirrors `TGetV1SessionDetailsData` in the web SDK.
public struct ScribeSessionDetails: Sendable {
    public let sessionId: String
    public let status: String?
    /// "init", "recording_started", "commit", …
    public let userStatus: String?
    public let createdAt: Date?
    public let patient: ScribePatientInfo?
    public let audioQuality: String?
    public let inputLanguages: [String]
    public let documents: [ScribeSessionDocument]

    public init(
        sessionId: String,
        status: String?,
        userStatus: String?,
        createdAt: Date?,
        patient: ScribePatientInfo?,
        audioQuality: String?,
        inputLanguages: [String],
        documents: [ScribeSessionDocument]
    ) {
        self.sessionId = sessionId
        self.status = status
        self.userStatus = userStatus
        self.createdAt = createdAt
        self.patient = patient
        self.audioQuality = audioQuality
        self.inputLanguages = inputLanguages
        self.documents = documents
    }

    /// Generated notes, oldest first (the order the web shows tabs in).
    public var notes: [ScribeSessionDocument] {
        documents.filter { $0.documentType == .notes || $0.documentType == .custom }
    }

    public var transcripts: [ScribeSessionDocument] {
        documents.filter { $0.documentType == .transcript }
    }

    public var context: [ScribeSessionDocument] {
        documents.filter { $0.documentType == .context }
    }

    /// The structured prescription (Eka EMR) document, when the session produced one.
    public func document(forTemplateId templateId: String) -> ScribeSessionDocument? {
        documents.first { $0.templateId == templateId }
    }
}

public enum ScribeDocumentType: Sendable, Hashable {
    case notes
    case context
    case transcript
    case integration
    case custom
    case other(String)

    init(rawValue: String?) {
        switch rawValue {
        case "notes": self = .notes
        case "context": self = .context
        case "transcript": self = .transcript
        case "integration": self = .integration
        case "custom", "document": self = .custom
        default: self = .other(rawValue ?? "")
        }
    }
}

public enum ScribeDocumentStatus: Sendable, Hashable {
    case inProgress
    case success
    case partialSuccess
    case failure
    case other(String)

    init(rawValue: String?) {
        switch rawValue?.lowercased() {
        case "in-progress", "in_progress", "inprogress", "pending", "processing": self = .inProgress
        case "success", "completed": self = .success
        case "partial_success", "partial-success": self = .partialSuccess
        case "failure", "failed", "error": self = .failure
        default: self = .other(rawValue ?? "")
        }
    }

    public var isFinished: Bool {
        switch self {
        case .success, .partialSuccess, .failure: return true
        case .inProgress, .other: return false
        }
    }
}

public struct ScribeDocumentIssue: Sendable, Hashable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// One document of a session. Content is not inline: fetch it with `EkaScribe.getDocument`
/// or download `presignedURL` with `EkaScribe.downloadDocumentContent`.
public struct ScribeSessionDocument: Sendable, Identifiable, Hashable {
    public var id: String { documentId }
    public let documentId: String
    public let sessionId: String
    public let templateId: String?
    public let name: String?
    public let documentType: ScribeDocumentType
    /// Content format: "markdown", "json", "eka_emr", …
    public let format: String?
    public let status: ScribeDocumentStatus
    public let errors: [ScribeDocumentIssue]
    public let warnings: [ScribeDocumentIssue]
    public let publish: ScribeJSONValue?
    public let createdAt: Date?
    public let presignedURL: URL?
    public let language: String?
    public let publishDocumentType: ScribePublishDocumentType?

    public init(
        documentId: String,
        sessionId: String,
        templateId: String?,
        name: String?,
        documentType: ScribeDocumentType,
        format: String?,
        status: ScribeDocumentStatus,
        errors: [ScribeDocumentIssue] = [],
        warnings: [ScribeDocumentIssue] = [],
        publish: ScribeJSONValue? = nil,
        createdAt: Date? = nil,
        presignedURL: URL? = nil,
        language: String? = nil,
        publishDocumentType: ScribePublishDocumentType? = nil
    ) {
        self.documentId = documentId
        self.sessionId = sessionId
        self.templateId = templateId
        self.name = name
        self.documentType = documentType
        self.format = format
        self.status = status
        self.errors = errors
        self.warnings = warnings
        self.publish = publish
        self.createdAt = createdAt
        self.presignedURL = presignedURL
        self.language = language
        self.publishDocumentType = publishDocumentType
    }

    /// When the document was last published to the EMR, from `publish.emr_webhook`.
    public var lastPublishedAt: Date? {
        guard let webhook = publish?["emr_webhook"],
              webhook["status"]?.stringValue != "unpublished" else { return nil }
        let raw = webhook["published_at"]?.numberValue ?? webhook["updated_at"]?.numberValue
        return raw.map(ScribeDateParsing.date(fromEpoch:))
    }
}

/// A single document fetched by id: metadata plus its editor JSON when it has one.
public struct ScribeDocumentDetail: Sendable {
    public let documentId: String
    public let sessionId: String?
    public let templateId: String?
    public let name: String?
    public let format: String?
    public let status: ScribeDocumentStatus
    public let presignedURL: URL?
    /// The rich-text editor document (TipTap JSON) the web saves for edited notes.
    public let editorJSON: ScribeJSONValue?
    public let publishedAt: Date?
    public let contentUpdatedAt: Date?

    public init(
        documentId: String,
        sessionId: String?,
        templateId: String?,
        name: String?,
        format: String?,
        status: ScribeDocumentStatus,
        presignedURL: URL?,
        editorJSON: ScribeJSONValue?,
        publishedAt: Date?,
        contentUpdatedAt: Date?
    ) {
        self.documentId = documentId
        self.sessionId = sessionId
        self.templateId = templateId
        self.name = name
        self.format = format
        self.status = status
        self.presignedURL = presignedURL
        self.editorJSON = editorJSON
        self.publishedAt = publishedAt
        self.contentUpdatedAt = contentUpdatedAt
    }

    /// Published, and not edited since.
    public var isPublished: Bool {
        guard let publishedAt else { return false }
        guard let contentUpdatedAt else { return true }
        return publishedAt >= contentUpdatedAt
    }
}

// MARK: - Publish

/// What the doctor files a published document as. The first publish fixes it.
public enum ScribePublishDocumentType: String, Codable, Sendable, CaseIterable {
    case prescription
    case labReport = "lab_report"
    case dischargeSummary = "discharge_summary"
    case vaccineCertificate = "vaccine_certificate"
    case insurance
    case invoice
    case scan
    case other
}

// MARK: - Structured sections

/// The render kinds the scribe backend gives a section. Mirrors `SECTION_KINDS` on the web.
public enum ScribeSectionKind: String, Codable, Sendable, CaseIterable {
    case list = "LIST"
    case table = "TABLE"
    case keyValue = "KEY_VALUE"
    case narrative = "NARRATIVE"
    case medicationTable = "MEDICATION_TABLE"
    case vitalTable = "VITAL_TABLE"
    case labResults = "LAB_RESULTS"
    case labInvestigations = "LAB_INVESTIGATIONS"
    case procedures = "PROCEDURES"
    case patientMedicalHistory = "PATIENT_MEDICAL_HISTORY"
    case examinationFindings = "EXAMINATION_FINDINGS"
    case diagnosis = "DIAGNOSIS"
    case followUp = "FOLLOW_UP"
    case ipAdmission = "IP_ADMISSION"
    case referral = "REFERRAL"
    case symptoms = "SYMPTOMS"
}

public enum ScribeSectionState: String, Codable, Sendable {
    case pending
    case extracting
    case awaitingInput = "awaiting_input"
    case ready
    case saved
    case error
}

public struct ScribeSectionStatus: Codable, Sendable, Hashable {
    public var state: ScribeSectionState
    public var error: String?

    public init(state: ScribeSectionState = .ready, error: String? = nil) {
        self.state = state
        self.error = error
    }
}

/// One section of a structured note, in the shape the publish endpoint takes.
///
/// `payload` depends on `kind`:
/// - table kinds: `{ "headers": [{key, label, type}], "rows": [{<key>: value, <code key>: id}] }`
/// - `LIST`: `{ "items": [String] }`
/// - `KEY_VALUE`: `{ "items": [{key, value}] }`
/// - `NARRATIVE`: `{ "markdown": String }`
/// - `FOLLOW_UP`: `{ "date": ISO date, "interval": String, "notes": String }`
public struct ScribeSection: Codable, Sendable, Hashable, Identifiable {
    public var id: String { key }
    public var key: String
    public var displayName: String
    public var kind: ScribeSectionKind
    public var payload: ScribeJSONValue
    public var order: Int
    public var status: ScribeSectionStatus
    public var editedByUser: Bool

    public init(
        key: String,
        displayName: String,
        kind: ScribeSectionKind,
        payload: ScribeJSONValue,
        order: Int,
        status: ScribeSectionStatus = ScribeSectionStatus(),
        editedByUser: Bool = false
    ) {
        self.key = key
        self.displayName = displayName
        self.kind = kind
        self.payload = payload
        self.order = order
        self.status = status
        self.editedByUser = editedByUser
    }

    enum CodingKeys: String, CodingKey {
        case key
        case displayName = "display_name"
        case kind
        case payload
        case order
        case status
        case editedByUser = "edited_by_user"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        displayName = (try? container.decode(String.self, forKey: .displayName)) ?? ""
        kind = (try? container.decode(ScribeSectionKind.self, forKey: .kind)) ?? .narrative
        payload = (try? container.decode(ScribeJSONValue.self, forKey: .payload)) ?? .object([:])
        order = (try? container.decode(Int.self, forKey: .order)) ?? 0
        status = (try? container.decode(ScribeSectionStatus.self, forKey: .status)) ?? ScribeSectionStatus()
        editedByUser = (try? container.decode(Bool.self, forKey: .editedByUser)) ?? false
    }
}

/// Keys that hold a standard-terminology code in a section row. A row whose title has none
/// of them is free text ("not codified"). Mirrors `entity-code-keys.ts` on the web.
/// A doctor the referral search found.
public struct ScribeDoctorSuggestion: Sendable, Hashable {
    public let doctorId: String
    public let name: String
    public let specialization: String?
    public let city: String?

    public init(doctorId: String, name: String, specialization: String?, city: String?) {
        self.doctorId = doctorId
        self.name = name
        self.specialization = specialization
        self.city = city
    }
}

public enum ScribeEntityCodeKeys {
    public static let all: Set<String> = [
        "eka_code", "eka_id", "ekaId", "ekaid",
        "snomed_code", "snomed_id", "loinc_code",
        "icd10_code", "icd10_name",
        "diagnosis_id", "symptom_id", "medication_id",
        "investigationId", "procedure_id", "service_id",
    ]

    public static func isCodeKey(_ key: String) -> Bool { all.contains(key) }
}

// MARK: - Dates

enum ScribeDateParsing {
    /// Accepts seconds or milliseconds since 1970.
    static func date(fromEpoch value: Double) -> Date {
        Date(timeIntervalSince1970: value > 1e11 ? value / 1000 : value)
    }

    static func date(from value: ScribeJSONValue?) -> Date? {
        guard let value else { return nil }
        if let number = value.numberValue, number > 0 {
            return date(fromEpoch: number)
        }
        if let text = value.stringValue {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: text)
        }
        return nil
    }
}
