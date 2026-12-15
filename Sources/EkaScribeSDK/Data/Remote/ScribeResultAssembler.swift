import Foundation

enum ScribeResultAssembler {

    static func downloadableDocuments(_ details: SessionDetailsDTO) -> [(documentId: String, url: URL)] {
        (details.documents ?? []).compactMap { document in
            guard let documentId = document.documentId,
                  category(of: document) != "context",
                  isFinishedWithContent(ResultStatus(raw: document.status)),
                  let url = (document.presignedUrl ?? document.downloadUrl).flatMap(URL.init(string:)) else { return nil }
            return (documentId, url)
        }
    }

    static func build(_ details: SessionDetailsDTO, contents: [String: String]) -> ScribeResultResponse {
        var custom: [ScribeResultResponse.OutputDTO?] = []
        var integration: [ScribeResultResponse.IntegrationDTO?] = []
        var transcript: [ScribeResultResponse.TranscriptDTO?] = []

        let documents = (details.documents ?? []).sorted {
            (ScribeDateParsing.date(from: $0.createdAt) ?? .distantPast) < (ScribeDateParsing.date(from: $1.createdAt) ?? .distantPast)
        }

        let integrationTemplates = Set(documents.filter { category(of: $0) == "integration" }.compactMap(\.templateId))

        for document in documents {
            let kind = category(of: document)
            if kind != "integration", kind != "transcript", let templateId = document.templateId,
               integrationTemplates.contains(templateId) {
                continue
            }
            let format = document.documentType == nil ? nil : document.type
            let status = ResultStatus(raw: document.status)
            let value = document.documentId.flatMap { contents[$0] }
            let errors = document.errors?.map { $0.map { ScribeResultResponse.ResultErrorDTO(code: $0.code, msg: $0.msg, type: nil) } }
            let warnings = document.warnings?.map { $0.map { ScribeResultResponse.ResultWarningDTO(code: $0.code, msg: $0.msg, type: nil) } }

            switch kind {
            case "context":
                continue
            case "transcript":
                transcript.append(ScribeResultResponse.TranscriptDTO(
                    documentId: document.documentId,
                    documentType: "transcript",
                    errors: errors,
                    lang: document.lang,
                    status: status,
                    type: format,
                    value: value,
                    warnings: warnings
                ))
            case "integration":
                integration.append(ScribeResultResponse.IntegrationDTO(
                    documentId: document.documentId,
                    documentType: "integration",
                    errors: errors,
                    name: document.documentName,
                    status: status,
                    templateId: document.templateId,
                    type: format,
                    value: value,
                    warnings: warnings
                ))
            default:
                custom.append(ScribeResultResponse.OutputDTO(
                    documentId: document.documentId,
                    documentType: "custom",
                    errors: errors,
                    name: document.documentName,
                    status: status,
                    templateId: document.templateId,
                    format: format,
                    value: value,
                    warnings: warnings
                ))
            }
        }

        let quality = details.audioMatrix?["quality"]?.numberValue
            ?? details.audioMatrix?["quality"]?.stringValue.flatMap(Double.init)
        return ScribeResultResponse(data: ScribeResultResponse.ResultData(
            audioMatrix: quality.map { ScribeResultResponse.AudioMatrixDTO(quality: $0) },
            createdAt: details.createdAt?.stringValue,
            output: nil,
            templateResults: ScribeResultResponse.TemplateResultsDTO(
                custom: custom,
                integration: integration,
                transcript: transcript
            )
        ))
    }

    static func base64Content(_ data: Data) -> String? {
        guard let raw = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let decoded = Data(base64Encoded: trimmed), String(data: decoded, encoding: .utf8) != nil {
            return trimmed
        }
        return Data(raw.utf8).base64EncodedString()
    }

    private static func category(of document: SessionDocumentDTO) -> String {
        (document.documentType ?? document.type ?? "").lowercased()
    }

    private static func isFinishedWithContent(_ status: ResultStatus) -> Bool {
        status == .success || status == .partialCompleted
    }
}
