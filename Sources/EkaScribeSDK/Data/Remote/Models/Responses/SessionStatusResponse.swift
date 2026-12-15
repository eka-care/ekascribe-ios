import Foundation

struct SessionStatusResponse: Decodable {
    let sessionId: String?
    let status: String?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case status
    }
}
