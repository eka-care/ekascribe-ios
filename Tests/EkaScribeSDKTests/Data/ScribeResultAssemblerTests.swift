import XCTest
@testable import EkaScribeSDK

final class ScribeResultAssemblerTests: XCTestCase {

    private func details(_ json: String) throws -> SessionDetailsDTO {
        try XCTUnwrap(JSONDecoder().decode(SessionDetailsResponse.self, from: Data(json.utf8)).data)
    }

    private let json = """
    {"data": {
      "session_id": "s1",
      "audio_matrix": {"quality": 0.8},
      "documents": [
        {"document_id": "d-ctx", "document_type": "context", "status": "success", "presigned_url": "https://x/ctx", "created_at": "2026-01-01T10:00:00Z"},
        {"document_id": "d-notes", "document_type": "custom", "type": "markdown", "template_id": "clinical_notes_template", "document_name": "Clinical Notes", "status": "success", "presigned_url": "https://x/notes", "created_at": "2026-01-01T10:00:03Z"},
        {"document_id": "d-emr", "document_type": "integration", "type": "eka_emr", "template_id": "eka_emr_template", "document_name": "EMR", "status": "success", "presigned_url": "https://x/emr", "created_at": "2026-01-01T10:00:02Z"},
        {"document_id": "d-tr", "document_type": "transcript", "status": "success", "download_url": "https://x/tr", "lang": "en", "created_at": "2026-01-01T10:00:01Z"},
        {"document_id": "d-wip", "document_type": "custom", "template_id": "soap", "status": "in-progress", "presigned_url": "https://x/wip", "created_at": "2026-01-01T10:00:04Z"}
      ]
    }}
    """

    func testDownloadsOnlyFinishedNonContextDocuments() throws {
        let ids = ScribeResultAssembler.downloadableDocuments(try details(json)).map(\.documentId)
        XCTAssertEqual(Set(ids), ["d-notes", "d-emr", "d-tr"])
    }

    func testBuildsTemplateResultsFromDocuments() throws {
        let notes = Data("# Notes".utf8).base64EncodedString()
        let transcript = Data("hello".utf8).base64EncodedString()
        let response = ScribeResultAssembler.build(try details(json), contents: ["d-notes": notes, "d-tr": transcript])
        let results = try XCTUnwrap(response.data?.templateResults)

        XCTAssertEqual(results.custom?.compactMap { $0?.documentId }, ["d-notes", "d-wip"])
        XCTAssertEqual(results.custom?.first??.templateType, .markdown)
        XCTAssertEqual(results.custom?.first??.value, notes)
        XCTAssertEqual(results.custom?.last??.status, .inProgress)
        XCTAssertEqual(results.integration?.first??.templateId, "eka_emr_template")
        XCTAssertEqual(results.transcript?.first??.value, transcript)
        XCTAssertEqual(response.data?.audioMatrix?.quality, 0.8)

        let result = SessionManager.mapToSessionResult(sessionId: "s1", response)
        XCTAssertEqual(result.templates.map(\.templateId), ["clinical_notes_template", "soap", "eka_emr_template", "transcript_template"])
        XCTAssertEqual(result.templates.last?.sections.first?.value, "hello")
    }

    func testDropsCustomCopyOfIntegrationTemplate() throws {
        let duplicate = """
        {"data": {"documents": [
          {"document_id": "d-custom", "document_type": "custom", "template_id": "eka_emr_template", "status": "success"},
          {"document_id": "d-int", "document_type": "integration", "template_id": "eka_emr_template", "status": "success"}
        ]}}
        """
        let response = ScribeResultAssembler.build(try details(duplicate), contents: [:])
        XCTAssertEqual(response.data?.templateResults?.custom?.count, 0)
        XCTAssertEqual(response.data?.templateResults?.integration?.first??.documentId, "d-int")
    }

    func testDecodesDocumentsWithUnexpectedFieldTypes() throws {
        let odd = """
        {"data": {"status": "processed", "audio_matrix": {}, "documents": [
          {"document_id": 42, "document_type": "transcript", "status": "failure", "errors": [{"code": 1001, "msg": "No speech detected"}], "presigned_url": null},
          {"document_id": "d2", "document_type": "custom", "status": "failure", "errors": ["Template failed"]}
        ]}}
        """
        let parsed = try details(odd)
        XCTAssertEqual(parsed.documents?.map(\.documentId), ["42", "d2"])
        var response = ScribeResultAssembler.build(parsed, contents: [:])
        response.sessionStatus = "failed"
        XCTAssertTrue(response.hasFailed)
        XCTAssertEqual(response.firstErrorMessage, "No speech detected")
    }

    func testBase64ContentKeepsEncodedTextAndEncodesPlainText() {
        let encoded = Data("note".utf8).base64EncodedString()
        XCTAssertEqual(ScribeResultAssembler.base64Content(Data((encoded + "\n").utf8)), encoded)
        XCTAssertEqual(ScribeResultAssembler.base64Content(Data("plain note!".utf8)), Data("plain note!".utf8).base64EncodedString())
    }

    func testResultStatusParsesDocumentStatuses() {
        XCTAssertEqual(ResultStatus(raw: "completed"), .success)
        XCTAssertEqual(ResultStatus(raw: "failed"), .failure)
        XCTAssertEqual(ResultStatus(raw: "partial_success"), .partialCompleted)
        XCTAssertEqual(ResultStatus(raw: "in-progress"), .inProgress)
    }
}
