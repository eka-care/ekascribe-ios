import Foundation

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
