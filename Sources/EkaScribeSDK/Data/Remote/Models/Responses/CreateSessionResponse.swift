import Foundation

struct CreateSessionResponse: Decodable {
    let sessionId: String?
    let status: String?
    let uploadUrl: ScribeJSONValue?

    var bid: String? {
        uploadUrl?["uploadData"]?["fields"]?["x-amz-meta-bid"]?.stringValue
    }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case status
        case uploadUrl = "upload_url"
    }
}

struct EndSessionResponse: Decodable {
    let sessionId: String?
    let status: String?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case status
        case message
    }
}
