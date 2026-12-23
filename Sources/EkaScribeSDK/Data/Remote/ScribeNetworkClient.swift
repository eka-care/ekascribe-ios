import Alamofire
import Foundation

/// Central network client for all Scribe API calls.
/// Holds a configured Alamofire Session with auth interceptor and logging.
final class ScribeNetworkClient: @unchecked Sendable {
    private let session: Session
    private let baseURL: String
    private let logger: Logger

    init(
        baseURL: String,
        clientInfo: ScribeClientInfo,
        tokenStorage: any EkaScribeTokenStorage,
        refreshTokenPath: String,
        logger: Logger,
        configuration: URLSessionConfiguration = .af.default
    ) {
        let interceptor = AuthInterceptor(
            baseURL: baseURL,
            clientInfo: clientInfo,
            tokenStorage: tokenStorage,
            refreshTokenPath: refreshTokenPath,
            logger: logger
        )
        let eventMonitors: [EventMonitor] = [APILogger(logger: logger)]
        self.session = Session(configuration: configuration, interceptor: interceptor, eventMonitors: eventMonitors)
        self.baseURL = baseURL
        self.logger = logger
    }

    func execute<T: Decodable>(_ endpoint: RequestProvider) async -> NetworkResult<T> {
        let url = baseURL + endpoint.path

        var headers = HTTPHeaders()
        for (key, value) in endpoint.additionalHeaders {
            headers.add(name: key, value: value)
        }

        let dataRequest: DataRequest

        if let body = endpoint.body {
            dataRequest = session.request(
                url,
                method: endpoint.method,
                parameters: AnyEncodable(body),
                encoder: JSONParameterEncoder.default,
                headers: headers.isEmpty ? nil : headers
            )
        } else if !endpoint.queryItems.isEmpty {
            dataRequest = session.request(
                url,
                method: endpoint.method,
                parameters: endpoint.queryItems,
                encoder: URLEncodedFormParameterEncoder.default,
                headers: headers.isEmpty ? nil : headers
            )
        } else {
            dataRequest = session.request(
                url,
                method: endpoint.method,
                headers: headers.isEmpty ? nil : headers
            )
        }

        let response = await dataRequest.validate().serializingDecodable(T.self).response
        let statusCode = response.response?.statusCode ?? -1

        switch response.result {
        case .success(let decoded):
            return .success(decoded, statusCode: statusCode)

        case .failure(let afError):
            if afError.isSessionTaskError || afError.isExplicitlyCancelledError {
                return .networkError(afError)
            }
            // Accepted with no body (202), or one we don't read: the request still succeeded.
            if (200..<300).contains(statusCode), let empty = EmptyResponse() as? T {
                return .success(empty, statusCode: statusCode)
            }
            if let data = response.data {
                let info = extractErrorInfo(data: data)
                let message = info.message ?? HTTPURLResponse.localizedString(forStatusCode: statusCode)
                return .serverError(statusCode: statusCode, message: message, errorCode: info.errorCode)
            }
            if statusCode >= 400 {
                return .serverError(statusCode: statusCode, message: HTTPURLResponse.localizedString(forStatusCode: statusCode))
            }
            return .unknownError(afError)
        }
    }

    /// Execute a GET request against a full URL (e.g. credentials on a different host).
    func execute<T: Decodable>(url: String) async -> NetworkResult<T> {
        let dataRequest = session.request(url, method: .get)

        let response = await dataRequest.validate().serializingDecodable(T.self).response
        let statusCode = response.response?.statusCode ?? -1

        switch response.result {
        case .success(let decoded):
            return .success(decoded, statusCode: statusCode)

        case .failure(let afError):
            if afError.isSessionTaskError || afError.isExplicitlyCancelledError {
                return .networkError(afError)
            }
            if let data = response.data {
                let info = extractErrorInfo(data: data)
                let message = info.message ?? HTTPURLResponse.localizedString(forStatusCode: statusCode)
                return .serverError(statusCode: statusCode, message: message, errorCode: info.errorCode)
            }
            if statusCode >= 400 {
                return .serverError(statusCode: statusCode, message: HTTPURLResponse.localizedString(forStatusCode: statusCode))
            }
            return .unknownError(afError)
        }
    }

    func stream(
        path: String,
        queryItems: [String: String] = [:],
        body: any Encodable,
        headers: [String: String] = [:]
    ) -> AsyncThrowingStream<Data, Error> {
        var components = URLComponents(string: baseURL + path)
        if !queryItems.isEmpty {
            components?.queryItems = queryItems.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else {
            return AsyncThrowingStream { $0.finish(throwing: URLError(.badURL)) }
        }
        var httpHeaders = HTTPHeaders()
        for (key, value) in headers {
            httpHeaders.add(name: key, value: value)
        }
        let request = session.streamRequest(
            url,
            method: .post,
            parameters: AnyEncodable(body),
            encoder: JSONParameterEncoder.default,
            headers: httpHeaders
        )
        .validate()

        return AsyncThrowingStream { continuation in
            let task = Task {
                var errorBody = Data()
                for await chunk in request.streamTask().streamingData() {
                    switch chunk.event {
                    case .stream(let result):
                        if case .success(let data) = result {
                            if request.response.map({ (200..<300).contains($0.statusCode) }) == false {
                                errorBody.append(data)
                            } else {
                                continuation.yield(data)
                            }
                        }
                    case .complete(let completion):
                        if let error = completion.error {
                            let statusCode = completion.response?.statusCode ?? -1
                            if statusCode > 0, !(200..<300).contains(statusCode) {
                                let message = extractErrorInfo(data: errorBody).message
                                    ?? HTTPURLResponse.localizedString(forStatusCode: statusCode)
                                continuation.finish(throwing: ScribeDocumentError(statusCode: statusCode, message: message))
                            } else {
                                continuation.finish(throwing: error)
                            }
                        } else {
                            continuation.finish()
                        }
                        return
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
                request.cancel()
            }
        }
    }

    private func extractErrorInfo(data: Data) -> (message: String?, errorCode: String?) {
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil)
        }
        if let topMessage = payload["message"] as? String {
            return (topMessage, nil)
        }
        if let errorObj = payload["error"] as? [String: Any] {
            let message = errorObj["display_message"] as? String ?? errorObj["message"] as? String
            let code = errorObj["code"] as? String
            return (message, code)
        }
        return (nil, nil)
    }
}
