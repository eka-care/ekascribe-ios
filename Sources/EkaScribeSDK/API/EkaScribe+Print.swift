import Foundation

public extension EkaScribe {

    func getPrintLetterhead() async -> Result<ScribePrintLetterhead?, Error> {
        let api: ScribeAPIServiceProtocol
        do {
            api = try requireAPI()
        } catch {
            return .failure(error)
        }
        switch await api.getUserConfig() {
        case .success(let response, _):
            let header = Self.letterheadSection(response.data?.header)
            let footer = Self.letterheadSection(response.data?.footer)
            let compact = response.data?.printCompact ?? false
            guard header != nil || footer != nil || compact else { return .success(nil) }
            return .success(ScribePrintLetterhead(header: header, footer: footer, compact: compact))
        case .serverError(let statusCode, let message, let errorCode):
            return .failure(ScribeDocumentError(statusCode: statusCode, message: message, errorCode: errorCode))
        case .networkError(let error), .unknownError(let error):
            return .failure(error)
        }
    }

    internal static func letterheadSection(_ dto: GetConfigResponse.PrintSectionDTO?) -> ScribePrintLetterhead.Section? {
        guard let dto else { return nil }
        let toCM: (Double?) -> Double? = { value in
            guard let value else { return nil }
            return dto.unit?.lowercased() == "mm" ? value / 10 : value
        }
        let url = dto.type == "image" ? dto.url.flatMap(URL.init(string:)) : nil
        guard url != nil || dto.height != nil else { return nil }
        return ScribePrintLetterhead.Section(imageURL: url, widthCM: toCM(dto.width), heightCM: toCM(dto.height))
    }
}
