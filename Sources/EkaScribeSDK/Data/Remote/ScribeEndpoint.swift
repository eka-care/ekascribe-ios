import Alamofire
import Foundation

/// All Scribe API endpoints, defined declaratively.
enum ScribeEndpoint: RequestProvider {
    case createSession(body: CreateSessionRequest)
    case endSession(sessionId: String, body: EndSessionRequest)
    case initTransaction(sessionId: String, body: InitTransactionRequest)
    case stopTransaction(sessionId: String, body: StopTransactionRequest)
    case commitTransaction(sessionId: String, body: StopTransactionRequest)
    case getSession(sessionId: String, templateId: String? = nil)
    case processTemplate(sessionId: String, templateId: String)
    case getTemplates
    case updateTemplates(body: UpdateTemplatesRequest)
    case getUserConfig
    case updateUserConfig(body: UpdateUserConfigRequest)
    case getHistory(count: Int?, oid: String?)

    var path: String {
        switch self {
        case .createSession:
            return "/voice/v1/sessions?version=v2"
        case .endSession(let sessionId, _):
            return "/voice/v1/sessions/\(sessionId)/end"
        case .initTransaction(let sessionId, _):
            return "/voice/api/v2/transaction/init/\(sessionId)"
        case .stopTransaction(let sessionId, _):
            return "/voice/api/v2/transaction/stop/\(sessionId)"
        case .commitTransaction(let sessionId, _):
            return "/voice/api/v2/transaction/commit/\(sessionId)"
        case .getSession(let sessionId, _):
            return "/voice/v1/sessions/\(sessionId)"
        case .processTemplate(let sessionId, let templateId):
            let encodedTemplate = templateId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? templateId
            return "/voice/v1/sessions/\(sessionId)/process/template/\(encodedTemplate)"
        case .getTemplates:
            return "/voice/api/v1/template"
        case .updateTemplates, .getUserConfig, .updateUserConfig:
            return "/voice/api/v2/config/"
        case .getHistory:
            return "/voice/api/v2/transaction/history"
        }
    }

    var method: HTTPMethod {
        switch self {
        case .createSession, .endSession, .initTransaction, .stopTransaction, .commitTransaction, .processTemplate:
            return .post
        case .getSession, .getTemplates, .getUserConfig, .getHistory:
            return .get
        case .updateTemplates, .updateUserConfig:
            return .put
        }
    }

    var body: (any Encodable)? {
        switch self {
        case .createSession(let body): return body
        case .endSession(_, let body): return body
        case .initTransaction(_, let body): return body
        case .stopTransaction(_, let body): return body
        case .commitTransaction(_, let body): return body
        case .updateTemplates(let body): return body
        case .updateUserConfig(let body): return body
        case .processTemplate, .getSession,
             .getTemplates, .getUserConfig, .getHistory:
            return nil
        }
    }

    var queryItems: [String: String] {
        switch self {
        case .getSession(_, let templateId):
            var items = ["version": "v2"]
            if let templateId { items["template_id"] = templateId }
            return items
        case .getHistory(let count, let oid):
            var items: [String: String] = [:]
            if let count { items["count"] = String(count) }
            if let oid, !oid.isEmpty { items["oid"] = oid }
            return items
        default:
            return [:]
        }
    }
}
