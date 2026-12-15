import Foundation

public struct ScribeGeneratedNote: Sendable {
    public let documentId: String?
    public let sections: [ScribeSection]
}

public extension EkaScribe {

    func generateNote(
        sessionId: String,
        templateId: String,
        documentId: String? = nil,
        onUpdate: @escaping @Sendable ([ScribeSection]) -> Void = { _ in }
    ) async -> Result<ScribeGeneratedNote, Error> {
        let client: ScribeNetworkClient
        do {
            client = try requireNetworkClient()
        } catch {
            return .failure(error)
        }
        let input = AgentRunInput(threadId: sessionId, runId: UUID().uuidString)
        let encodedTemplate = templateId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? templateId
        let stream = client.stream(
            path: "/voice/v1/scribe/agent/runs/\(encodedTemplate)",
            queryItems: documentId.map { ["document_id": $0] } ?? [:],
            body: input,
            headers: ["Accept": "text/event-stream", "x-protocol": "ag-ui"]
        )

        var state = AgentRunState()
        var frames = SSEFrameReader()
        var finished = false
        do {
            for try await chunk in stream {
                for event in frames.append(chunk) {
                    switch state.apply(event) {
                    case .updated: onUpdate(state.sections)
                    case .finished: finished = true
                    case .failed(let message):
                        return .failure(ScribeDocumentError(statusCode: -1, message: message))
                    case .ignored: break
                    }
                }
                if finished { break }
            }
            for event in frames.flush() where !finished {
                if case .finished = state.apply(event) { finished = true }
            }
        } catch {
            if !finished { return .failure(error) }
        }

        guard finished else {
            return .failure(ScribeDocumentError(statusCode: -1, message: "The note stopped generating before it finished"))
        }
        if let requested = documentId, let received = state.documentId, !received.isEmpty, received != requested {
            return .failure(ScribeDocumentError(statusCode: -1, message: "Generated document did not match the requested document."))
        }
        return .success(ScribeGeneratedNote(documentId: state.documentId ?? documentId, sections: state.sections))
    }
}

struct AgentRunInput: Encodable {
    let threadId: String
    let runId: String
    let state: [String: String] = [:]
    let messages: [String] = []
    let tools: [String] = []
    let context: [String] = []
    let forwardedProps: [String: String] = [:]

    enum CodingKeys: String, CodingKey {
        case threadId = "thread_id"
        case runId = "run_id"
        case state, messages, tools, context
        case forwardedProps = "forwarded_props"
    }
}

struct SSEFrameReader {
    private var buffer = Data()
    private static let separator = Data("\n\n".utf8)

    mutating func append(_ data: Data) -> [ScribeJSONValue] {
        buffer.append(data.filter { $0 != UInt8(ascii: "\r") })
        var events: [ScribeJSONValue] = []
        while let range = buffer.range(of: Self.separator) {
            let frame = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
            buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            if let event = Self.parse(frame) { events.append(event) }
        }
        return events
    }

    mutating func flush() -> [ScribeJSONValue] {
        defer { buffer.removeAll() }
        return Self.parse(buffer).map { [$0] } ?? []
    }

    private static func parse(_ frame: Data) -> ScribeJSONValue? {
        guard let text = String(data: frame, encoding: .utf8) else { return nil }
        let payload = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.hasPrefix("data:") }
            .map { $0.dropFirst(5).drop { $0 == " " } }
            .joined(separator: "\n")
        guard !payload.isEmpty, let data = payload.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ScribeJSONValue.self, from: data)
    }
}

struct AgentRunState {
    enum Outcome {
        case updated
        case finished
        case failed(String)
        case ignored
    }

    private(set) var value: ScribeJSONValue = .object([:])

    var documentId: String? { value["document_id"]?.stringValue }

    var sections: [ScribeSection] {
        guard let list = value["sections"]?.arrayValue,
              let data = try? JSONEncoder().encode(ScribeJSONValue.array(list)),
              let decoded = try? JSONDecoder().decode([ScribeSection].self, from: data) else { return [] }
        return decoded.sorted { $0.order < $1.order }
    }

    mutating func apply(_ event: ScribeJSONValue) -> Outcome {
        switch event["type"]?.stringValue {
        case "STATE_SNAPSHOT":
            guard let snapshot = event["snapshot"], snapshot.objectValue != nil else { return .ignored }
            value = snapshot
            return .updated
        case "STATE_DELTA":
            guard let ops = event["delta"]?.arrayValue else { return .ignored }
            for op in ops { applyPatch(op) }
            return .updated
        case "RUN_FINISHED":
            return .finished
        case "RUN_ERROR":
            return .failed(event["message"]?.stringValue ?? "The note couldn't be generated")
        default:
            return .ignored
        }
    }

    private mutating func applyPatch(_ op: ScribeJSONValue) {
        guard let kind = op["op"]?.stringValue, let path = op["path"]?.stringValue else { return }
        let tokens = Self.pointer(path)
        switch kind {
        case "add", "replace":
            value = Self.setting(op["value"] ?? .null, at: tokens[...], in: value, inserting: kind == "add")
        case "remove":
            value = Self.removing(at: tokens[...], in: value)
        case "move", "copy":
            guard let from = op["from"]?.stringValue else { return }
            let fromTokens = Self.pointer(from)
            guard let moved = Self.reading(at: fromTokens[...], in: value) else { return }
            if kind == "move" { value = Self.removing(at: fromTokens[...], in: value) }
            value = Self.setting(moved, at: tokens[...], in: value, inserting: true)
        default:
            break
        }
    }

    private static func pointer(_ path: String) -> [String] {
        guard path.hasPrefix("/") else { return [] }
        return path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map {
            $0.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
        }
    }

    private static func reading(at tokens: ArraySlice<String>, in node: ScribeJSONValue) -> ScribeJSONValue? {
        guard let token = tokens.first else { return node }
        switch node {
        case .object(let object):
            return object[token].flatMap { reading(at: tokens.dropFirst(), in: $0) }
        case .array(let array):
            guard let index = Int(token), array.indices.contains(index) else { return nil }
            return reading(at: tokens.dropFirst(), in: array[index])
        default:
            return nil
        }
    }

    private static func setting(
        _ newValue: ScribeJSONValue,
        at tokens: ArraySlice<String>,
        in node: ScribeJSONValue,
        inserting: Bool
    ) -> ScribeJSONValue {
        guard let token = tokens.first else { return newValue }
        let rest = tokens.dropFirst()
        switch node {
        case .object(var object):
            object[token] = rest.isEmpty ? newValue : setting(newValue, at: rest, in: object[token] ?? .object([:]), inserting: inserting)
            return .object(object)
        case .array(var array):
            if token == "-" {
                if rest.isEmpty { array.append(newValue) }
                return .array(array)
            }
            guard let index = Int(token), index >= 0 else { return node }
            if rest.isEmpty {
                if array.indices.contains(index) {
                    array[index] = newValue
                } else if inserting, index == array.count {
                    array.append(newValue)
                }
            } else if array.indices.contains(index) {
                array[index] = setting(newValue, at: rest, in: array[index], inserting: inserting)
            }
            return .array(array)
        default:
            return node
        }
    }

    private static func removing(at tokens: ArraySlice<String>, in node: ScribeJSONValue) -> ScribeJSONValue {
        guard let token = tokens.first else { return node }
        let rest = tokens.dropFirst()
        switch node {
        case .object(var object):
            if rest.isEmpty {
                object[token] = nil
            } else if let child = object[token] {
                object[token] = removing(at: rest, in: child)
            }
            return .object(object)
        case .array(var array):
            guard let index = Int(token), array.indices.contains(index) else { return node }
            if rest.isEmpty {
                array.remove(at: index)
            } else {
                array[index] = removing(at: rest, in: array[index])
            }
            return .array(array)
        default:
            return node
        }
    }
}
