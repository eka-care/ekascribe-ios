import Foundation

struct SaveDocumentRequest: Encodable {
    let sessionId: String
    let type: String?
    let documentName: String?
    let documentId: String?
    let publish: ScribeJSONValue?
    let tiptapJson: ScribeJSONValue?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case type
        case documentName = "document_name"
        case documentId = "document_id"
        case publish
        case tiptapJson = "tiptap_json"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionId, forKey: .sessionId)
        try container.encodeIfPresent(type, forKey: .type)
        try container.encodeIfPresent(documentName, forKey: .documentName)
        try container.encodeIfPresent(documentId, forKey: .documentId)
        try container.encodeIfPresent(publish, forKey: .publish)
        try container.encodeIfPresent(tiptapJson, forKey: .tiptapJson)
    }
}

struct PublishDocumentRequest: Encodable {
    let sections: [ScribeSection]
    let publishDocumentType: ScribePublishDocumentType?

    enum CodingKeys: String, CodingKey {
        case sections
        case publishDocumentType = "publish_document_type"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sections, forKey: .sections)
        try container.encodeIfPresent(publishDocumentType, forKey: .publishDocumentType)
    }
}

struct SessionContextRequest: Encodable {
    let context: ScribeJSONValue
}

struct UpdateSessionAdditionalDataRequest: Encodable {
    let additionalData: ScribeJSONValue

    enum CodingKeys: String, CodingKey {
        case additionalData = "additional_data"
    }
}

struct UpdateSessionPatientRequest: Encodable {
    let patientDetails: CreateSessionPatientDTO?

    enum CodingKeys: String, CodingKey {
        case patientDetails = "patient_details"
    }

    private struct Empty: Encodable {}

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let patientDetails {
            try container.encode(patientDetails, forKey: .patientDetails)
        } else {
            try container.encode(Empty(), forKey: .patientDetails)
        }
    }
}
