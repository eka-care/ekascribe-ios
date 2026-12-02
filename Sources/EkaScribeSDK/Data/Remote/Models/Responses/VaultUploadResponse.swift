import Foundation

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
