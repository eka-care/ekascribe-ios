import Foundation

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

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.flexibleString(.sessionId)
        status = c.flexibleString(.status)
        userStatus = c.flexibleString(.userStatus)
        createdAt = try? c.decodeIfPresent(ScribeJSONValue.self, forKey: .createdAt)
        patientDetails = try? c.decodeIfPresent(ScribeJSONValue.self, forKey: .patientDetails)
        audioMatrix = try? c.decodeIfPresent(ScribeJSONValue.self, forKey: .audioMatrix)
        inputLanguage = try? c.decodeIfPresent([String].self, forKey: .inputLanguage)
        documents = try? c.decodeIfPresent([SessionDocumentDTO].self, forKey: .documents)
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
    let downloadUrl: String?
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
        case downloadUrl = "download_url"
        case lang
        case publishDocumentType = "publish_document_type"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        documentId = c.flexibleString(.documentId)
        sessionId = c.flexibleString(.sessionId)
        templateId = c.flexibleString(.templateId)
        documentName = c.flexibleString(.documentName)
        documentType = c.flexibleString(.documentType)
        type = c.flexibleString(.type)
        status = c.flexibleString(.status)
        errors = try? c.decodeIfPresent([DocumentIssueDTO?].self, forKey: .errors)
        warnings = try? c.decodeIfPresent([DocumentIssueDTO?].self, forKey: .warnings)
        publish = try? c.decodeIfPresent(ScribeJSONValue.self, forKey: .publish)
        createdAt = try? c.decodeIfPresent(ScribeJSONValue.self, forKey: .createdAt)
        presignedUrl = c.flexibleString(.presignedUrl)
        downloadUrl = c.flexibleString(.downloadUrl)
        lang = c.flexibleString(.lang)
        publishDocumentType = c.flexibleString(.publishDocumentType)
    }
}

struct DocumentIssueDTO: Decodable {
    let code: String?
    let msg: String?

    enum CodingKeys: String, CodingKey {
        case code
        case msg
        case message
    }

    init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            code = nil
            msg = text
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = c.flexibleString(.code)
        msg = c.flexibleString(.msg) ?? c.flexibleString(.message)
    }
}

extension KeyedDecodingContainer {
    func flexibleString(_ key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return String(value) }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return String(value) }
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return String(value) }
        return nil
    }
}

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
    let agUiData: ScribeJSONValue?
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
        case agUiData = "ag_ui_data"
        case publishedAt = "published_at"
        case contentUpdatedAt = "content_updated_at"
    }
}

struct EmptyResponse: Decodable {
    init() {}
    init(from decoder: Decoder) throws {}
}
