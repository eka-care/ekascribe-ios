import Foundation

struct ScribeResultResponse: Decodable {
    let data: ResultData?
    var sessionStatus: String? = nil

    var hasFailed: Bool {
        ["failed", "failure", "error", "system_failure", "request_failure", "expired"].contains(sessionStatus?.lowercased() ?? "")
    }

    var firstErrorMessage: String? {
        let results = data?.templateResults
        let messages = (results?.transcript?.compactMap { $0 }.flatMap { $0.errors ?? [] } ?? [])
            + (results?.custom?.compactMap { $0 }.flatMap { $0.errors ?? [] } ?? [])
            + (results?.integration?.compactMap { $0 }.flatMap { $0.errors ?? [] } ?? [])
        return messages.compactMap { $0?.msg }.first { !$0.isEmpty }
    }

    struct ResultData: Decodable {
        let audioMatrix: AudioMatrixDTO?
        let createdAt: String?
        let output: [OutputDTO?]?
        let templateResults: TemplateResultsDTO?

        enum CodingKeys: String, CodingKey {
            case audioMatrix = "audio_matrix"
            case createdAt = "created_at"
            case output
            case templateResults = "template_results"
        }
    }

    struct AudioMatrixDTO: Decodable {
        let quality: Double?
    }

    struct OutputDTO: Decodable {
        let documentId: String?
        let documentType: String?
        let errors: [ResultErrorDTO?]?
        let name: String?
        let status: ResultStatus?
        let templateId: String?
        private let type: String?
        let value: String?
        let warnings: [ResultWarningDTO?]?

        var templateType: TemplateType? {
            TemplateType(rawValue: type ?? "")
        }

        enum CodingKeys: String, CodingKey {
            case documentId = "document_id"
            case documentType = "document_type"
            case errors
            case name
            case status
            case templateId = "template_id"
            case type
            case value
            case warnings
        }
    }

    struct TemplateResultsDTO: Decodable {
        let custom: [OutputDTO?]?
        let integration: [IntegrationDTO?]?
        let transcript: [TranscriptDTO?]?
    }

    struct TranscriptDTO: Decodable {
        let documentId: String?
        let documentType: String?
        let errors: [ResultErrorDTO?]?
        let lang: String?
        let status: ResultStatus?
        let type: String?
        let value: String?
        let warnings: [ResultWarningDTO?]?

        enum CodingKeys: String, CodingKey {
            case documentId = "document_id"
            case documentType = "document_type"
            case errors
            case lang
            case status
            case type
            case value
            case warnings
        }
    }

    struct IntegrationDTO: Decodable {
        let documentId: String?
        let documentType: String?
        let errors: [ResultErrorDTO?]?
        let name: String?
        let status: ResultStatus?
        let templateId: String?
        let type: String?
        let value: String?
        let warnings: [ResultWarningDTO?]?

        enum CodingKeys: String, CodingKey {
            case documentId = "document_id"
            case documentType = "document_type"
            case errors
            case name
            case status
            case templateId = "template_id"
            case type
            case value
            case warnings
        }
    }

    struct ResultErrorDTO: Decodable {
        let code: String?
        let msg: String?
        let type: String?
    }

    struct ResultWarningDTO: Decodable {
        let code: String?
        let msg: String?
        let type: String?
    }
}

enum ResultStatus: Decodable {
    case inProgress
    case success
    case failure
    case partialCompleted
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(raw: try container.decode(String.self))
    }

    init(raw: String?) {
        switch raw?.lowercased() {
        case "in-progress", "in_progress", "processing", "pending":
            self = .inProgress
        case "success", "completed":
            self = .success
        case "failure", "failed", "error":
            self = .failure
        case "partial_success", "partial-success", "partial_completed", "partial":
            self = .partialCompleted
        default:
            self = .unknown
        }
    }
}

extension ScribeResultResponse.OutputDTO {
    init(
        documentId: String?,
        documentType: String?,
        errors: [ScribeResultResponse.ResultErrorDTO?]?,
        name: String?,
        status: ResultStatus?,
        templateId: String?,
        format: String?,
        value: String?,
        warnings: [ScribeResultResponse.ResultWarningDTO?]?
    ) {
        self.documentId = documentId
        self.documentType = documentType
        self.errors = errors
        self.name = name
        self.status = status
        self.templateId = templateId
        self.type = format
        self.value = value
        self.warnings = warnings
    }
}
