import XCTest
@testable import EkaScribeSDK

final class SessionDocumentMappingTests: XCTestCase {

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    func testSessionDetailsMapsDocumentsByType() throws {
        let response = try decode(SessionDetailsResponse.self, """
        {"data": {
          "session_id": "s1", "status": "completed", "user_status": "commit", "created_at": 1764000000,
          "patient_details": {"username": "Lakshmi", "age": 58, "biologicalSex": "F", "oid": "p1"},
          "audio_matrix": {"quality": "good"},
          "input_language": ["en-IN"],
          "documents": [
            {"document_id": "d2", "template_id": "eka_emr_template", "document_type": "notes", "type": "eka_emr",
             "status": "success", "created_at": 1764000200,
             "publish": {"emr_webhook": {"status": "success", "published_at": 1764000300}}},
            {"document_id": "d1", "document_type": "transcript", "type": "markdown", "status": "success",
             "created_at": 1764000100, "presigned_url": "https://example.com/t", "lang": "en-IN"},
            {"document_id": "d3", "document_type": "context", "status": "in-progress",
             "errors": [{"code": "E1", "msg": "bad", "type": null}]}
          ]
        }}
        """)

        let details = EkaScribe.mapSessionDetails(try XCTUnwrap(response.data), fallbackSessionId: "x")

        XCTAssertEqual(details.sessionId, "s1")
        XCTAssertEqual(details.patient?.name, "Lakshmi")
        XCTAssertEqual(details.patient?.age, 58)
        XCTAssertEqual(details.audioQuality, "good")
        XCTAssertEqual(details.documents.map(\.documentId), ["d3", "d1", "d2"])
        XCTAssertEqual(details.notes.map(\.documentId), ["d2"])
        XCTAssertEqual(details.transcripts.first?.presignedURL?.absoluteString, "https://example.com/t")
        XCTAssertEqual(details.context.first?.errors, [ScribeDocumentIssue(code: "E1", message: "bad")])
        XCTAssertEqual(details.context.first?.status, .inProgress)

        let emr = try XCTUnwrap(details.document(forTemplateId: "eka_emr_template"))
        XCTAssertEqual(emr.status, .success)
        XCTAssertEqual(emr.lastPublishedAt, Date(timeIntervalSince1970: 1764000300))
    }

    func testUnpublishedDocumentHasNoPublishDate() throws {
        let dto = try decode(SessionDocumentDTO.self, """
        {"document_id": "d", "publish": {"emr_webhook": {"status": "unpublished", "published_at": 1764000300}}}
        """)
        XCTAssertNil(EkaScribe.mapSessionDocument(dto, sessionId: "s")?.lastPublishedAt)
    }

    func testFailedPublishIsNotShownAsPublished() throws {
        func date(_ webhook: String) throws -> Date? {
            let dto = try decode(SessionDocumentDTO.self, #"{"document_id": "d", "publish": {"emr_webhook": \#(webhook)}}"#)
            return EkaScribe.mapSessionDocument(dto, sessionId: "s")?.lastPublishedAt
        }
        XCTAssertNil(try date(#"{"status": "failed", "updated_at": 1764000300}"#))
        XCTAssertEqual(try date(#"{"status": "failed", "updated_at": 1764000300, "published_at": 1764000000}"#), Date(timeIntervalSince1970: 1764000000))
        XCTAssertEqual(try date(#"{"status": "success", "updated_at": 1764000300}"#), Date(timeIntervalSince1970: 1764000300))
    }

    func testDocumentDetailPublishedOnlyWhenNotEditedSince() throws {
        let response = try decode(DocumentResponse.self, """
        {"data": {"document_id": "d", "published_at": 1000, "content_updated_at": 2000,
                  "tiptap_json": {"type": "doc", "content": []}}}
        """)
        let detail = EkaScribe.mapDocument(try XCTUnwrap(response.data), fallbackDocumentId: "x")
        XCTAssertFalse(detail.isPublished)
        XCTAssertEqual(detail.editorJSON?["type"], "doc")
    }

    func testPublishRequestEncodesSectionsInWebShape() throws {
        let section = ScribeSection(
            key: "symptoms",
            displayName: "Symptoms",
            kind: .symptoms,
            payload: [
                "headers": [["key": "symptom", "label": "Symptom", "type": "text"]],
                "rows": [["symptom": "Fever", "symptom_id": "s-1"]]
            ],
            order: 0,
            editedByUser: true
        )
        let data = try JSONEncoder().encode(PublishDocumentRequest(sections: [section], publishDocumentType: .prescription))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["publish_document_type"] as? String, "prescription")
        let encoded = try XCTUnwrap((json["sections"] as? [[String: Any]])?.first)
        XCTAssertEqual(encoded["display_name"] as? String, "Symptoms")
        XCTAssertEqual(encoded["kind"] as? String, "SYMPTOMS")
        XCTAssertEqual(encoded["edited_by_user"] as? Bool, true)
        XCTAssertEqual((encoded["status"] as? [String: Any])?["state"] as? String, "ready")

        let roundTrip = try JSONDecoder().decode(ScribeSection.self, from: JSONSerialization.data(withJSONObject: encoded))
        XCTAssertEqual(roundTrip, section)
    }

    func testJSONValueStringValue() {
        XCTAssertEqual(ScribeJSONValue.number(58).stringValue, "58")
        XCTAssertEqual(ScribeJSONValue.number(36.6).stringValue, "36.6")
        XCTAssertNil(ScribeJSONValue.string("  ").stringValue)
        XCTAssertNil(ScribeJSONValue.null.stringValue)
    }
}
