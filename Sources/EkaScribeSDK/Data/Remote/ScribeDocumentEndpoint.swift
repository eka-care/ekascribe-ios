import Alamofire
import Foundation

enum ScribeDocumentEndpoint: RequestProvider {
    case getSessionDetails(sessionId: String, presigned: Bool)
    case getDocument(documentId: String)
    case saveDocument(body: SaveDocumentRequest)
    case deleteDocument(documentId: String)
    case publishDocument(sessionId: String, documentId: String, body: PublishDocumentRequest)
    case addSessionContext(sessionId: String, body: SessionContextRequest)
    case deleteSession(sessionId: String)
    case suggestDoctors(name: String, specialization: String?)
    case vaultUpload(sessionId: String, documentId: String, documentType: String?)

    var path: String {
        switch self {
        case .getSessionDetails(let sessionId, _):
            return "/voice/api/v1/sessions/\(sessionId)"
        case .getDocument(let documentId), .deleteDocument(let documentId):
            return "/voice/api/v1/documents/\(documentId)"
        case .saveDocument:
            return "/voice/api/v1/documents"
        case .publishDocument(let sessionId, let documentId, _):
            return "/voice/api/v1/sessions/\(sessionId)/documents/\(documentId)/publish"
        case .addSessionContext(let sessionId, _):
            return "/voice/api/v1/sessions/\(sessionId)/context"
        case .deleteSession(let sessionId):
            return "/voice/api/v2/transaction/\(sessionId)"
        case .suggestDoctors:
            return "/voice/api/v1/doctors/suggest"
        case .vaultUpload(let sessionId, let documentId, _):
            return "/voice/api/v1/sessions/\(sessionId)/documents/\(documentId)/vault-upload"
        }
    }

    var method: HTTPMethod {
        switch self {
        case .getSessionDetails, .getDocument, .suggestDoctors, .vaultUpload:
            return .get
        case .saveDocument, .publishDocument:
            return .post
        case .addSessionContext:
            return .patch
        case .deleteDocument, .deleteSession:
            return .delete
        }
    }

    var body: (any Encodable)? {
        switch self {
        case .saveDocument(let body): return body
        case .publishDocument(_, _, let body): return body
        case .addSessionContext(_, let body): return body
        case .getSessionDetails, .getDocument, .deleteDocument, .deleteSession, .suggestDoctors, .vaultUpload: return nil
        }
    }

    var queryItems: [String: String] {
        switch self {
        case .getSessionDetails(_, let presigned):
            return ["presigned": presigned ? "true" : "false"]
        case .saveDocument(let body) where body.tiptapJson != nil:
            return ["tiptap_json": "true"]
        case .suggestDoctors(let name, let specialization):
            var items = ["name": name]
            if let specialization, !specialization.isEmpty { items["specialization"] = specialization }
            return items
        case .vaultUpload(_, _, let documentType):
            return documentType.map { ["publish_document_type": $0] } ?? [:]
        default:
            return [:]
        }
    }
}
