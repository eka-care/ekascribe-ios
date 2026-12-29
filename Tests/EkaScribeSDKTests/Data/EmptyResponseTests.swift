import XCTest
@testable import EkaScribeSDK

final class EmptyResponseTests: XCTestCase {
    func testAcceptedPublishWithNoBodySucceeds() async {
        for (status, body) in [(202, ""), (200, ""), (204, ""), (200, "{}"), (202, "Accepted")] {
            let result = await publish(status: status, body: body)
            guard case .success = result else { XCTFail("\(status) '\(body)' gave \(result)"); continue }
        }
    }

    func testRefusedPublishStillFails() async {
        guard case .serverError(let status, _, _) = await publish(status: 500, body: "") else { return XCTFail("Expected a failure") }
        XCTAssertEqual(status, 500)
    }

    private func publish(status: Int, body: String) async -> NetworkResult<EmptyResponse> {
        StubProtocol.reply = (status, Data(body.utf8))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let client = ScribeNetworkClient(
            baseURL: "https://example.test", clientInfo: ScribeClientInfo(clientId: "test"),
            tokenStorage: MockTokenStorage(), refreshTokenPath: "/refresh", logger: MockLogger(), configuration: configuration
        )
        return await client.execute(ScribeDocumentEndpoint.publishDocument(
            sessionId: "s", documentId: "d", body: PublishDocumentRequest(sections: [], publishDocumentType: .prescription)
        ))
    }
}

private final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var reply: (status: Int, body: Data) = (200, Data())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.reply.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !Self.reply.body.isEmpty { client?.urlProtocol(self, didLoad: Self.reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
