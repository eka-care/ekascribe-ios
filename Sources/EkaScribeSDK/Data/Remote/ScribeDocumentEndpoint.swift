import Alamofire
import Foundation

/// Session and document endpoints of the v1 sessions API, as the web SDK calls them.
enum ScribeDocumentEndpoint: RequestProvider {
    case getSessionDetails(sessionId: String, presigned: Bool)
    case getDocument(documentId: String)
    case saveDocument(body: SaveDocumentRequest)
    case deleteDocument(documentId: String)
    case publishDocument(sessionId: String, documentId: String, body: PublishDocumentRequest)
    case addSessionContext(sessionId: String, body: SessionContextRequest)
    case deleteSession(sessionId: String)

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
        }
    }

    var method: HTTPMethod {
        switch self {
        case .getSessionDetails, .getDocument:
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
        case .getSessionDetails, .getDocument, .deleteDocument, .deleteSession: return nil
        }
    }

    var queryItems: [String: String] {
        switch self {
        case .getSessionDetails(_, let presigned):
            return ["presigned": presigned ? "true" : "false"]
        default:
            return [:]
        }
    }
}
