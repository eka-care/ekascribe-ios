import Foundation

/// `GET /voice/api/v1/sessions/{id}`
struct SessionDetailsResponse: Decodable {
    let data: SessionDetailsDTO?
}

struct SessionDetailsDTO: Decodable {
    let sessionId: String?
    let status: String?
    let userStatus: String?
    let createdAt: ScribeJSONValue?
    let patientDetails: ScribeJSONValue?
    let audioMatrix: ScribeJSONValue?
    let inputLanguage: [String]?
    let documents: [SessionDocumentDTO]?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case status
        case userStatus = "user_status"
        case createdAt = "created_at"
        case patientDetails = "patient_details"
        case audioMatrix = "audio_matrix"
        case inputLanguage = "input_language"
        case documents
    }
}

struct SessionDocumentDTO: Decodable {
    let documentId: String?
    let sessionId: String?
    let templateId: String?
    let documentName: String?
    let documentType: String?
    let type: String?
    let status: String?
    let errors: [DocumentIssueDTO?]?
    let warnings: [DocumentIssueDTO?]?
    let publish: ScribeJSONValue?
    let createdAt: ScribeJSONValue?
    let presignedUrl: String?
    let lang: String?
    let publishDocumentType: String?

    enum CodingKeys: String, CodingKey {
        case documentId = "document_id"
        case sessionId = "session_id"
        case templateId = "template_id"
        case documentName = "document_name"
        case documentType = "document_type"
        case type
        case status
        case errors
        case warnings
        case publish
        case createdAt = "created_at"
        case presignedUrl = "presigned_url"
        case lang
        case publishDocumentType = "publish_document_type"
    }
}

struct DocumentIssueDTO: Decodable {
    let code: String?
    let msg: String?
}

/// `GET /voice/api/v1/documents/{id}` and `POST /voice/api/v1/documents`
struct DocumentResponse: Decodable {
    let data: DocumentDTO?
}

struct DocumentDTO: Decodable {
    let documentId: String?
    let sessionId: String?
    let templateId: String?
    let documentName: String?
    let type: String?
    let status: String?
    let presignedUrl: String?
    let tiptapJson: ScribeJSONValue?
    let tipTapData: ScribeJSONValue?
    let publishedAt: ScribeJSONValue?
    let contentUpdatedAt: ScribeJSONValue?

    enum CodingKeys: String, CodingKey {
        case documentId = "document_id"
        case sessionId = "session_id"
        case templateId = "template_id"
        case documentName = "document_name"
        case type
        case status
        case presignedUrl = "presigned_url"
        case tiptapJson = "tiptap_json"
        case tipTapData = "tip_tap_data"
        case publishedAt = "published_at"
        case contentUpdatedAt = "content_updated_at"
    }
}

/// Responses whose body the SDK does not read beyond success or failure.
struct EmptyResponse: Decodable {
    init(from decoder: Decoder) throws {}
}

/// `GET /voice/api/v1/doctors/suggest`
struct DoctorSuggestionsResponse: Decodable {
    let doctors: [DoctorSuggestionDTO]?
}

struct DoctorSuggestionDTO: Decodable {
    let doctorId: String?
    let name: String?
    let specialization: String?
    let city: String?

    enum CodingKeys: String, CodingKey {
        case doctorId = "doctor_id"
        case name
        case specialization
        case city
    }
}

/// `GET /voice/api/v1/sessions/{id}/documents/{id}/vault-upload`: a presigned S3 form for the PDF.
struct VaultUploadResponse: Decodable {
    struct Payload: Decodable {
        let upload: VaultUploadForm?
    }

    struct VaultUploadForm: Decodable {
        let url: String
        let fields: [String: String]
    }

    let data: Payload?
}
