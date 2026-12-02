import Foundation

/// Sessions and documents, mirroring the web SDK's `sessions` and `documents` managers:
/// read a session and its documents, read and save a document, publish a structured note
/// to the EMR, add context, and delete.
public extension EkaScribe {

    // MARK: - Sessions

    /// The session and every document it produced. With `presigned`, each document carries a
    /// short-lived download URL for its content.
    func getSessionDetails(_ sessionId: String, presigned: Bool = true) async -> Result<ScribeSessionDetails, Error> {
        await perform({ await $0.getSessionDetails(sessionId, presigned: presigned) }) { response in
            guard let data = response.data else {
                throw ScribeDocumentError(statusCode: -1, message: "Session \(sessionId) has no details")
            }
            return Self.mapSessionDetails(data, fallbackSessionId: sessionId)
        }
    }

    /// Deletes the session and its documents on the server.
    func deleteSession(_ sessionId: String) async -> Result<Void, Error> {
        await perform({ await $0.deleteSession(sessionId) }) { _ in () }
    }

    /// Adds context (past sessions, documents, attachments, visits) the notes should draw on.
    /// `context` is sent as is, e.g. `["visits": [["visit_id": "…"]]]`.
    func addSessionContext(_ sessionId: String, context: ScribeJSONValue) async -> Result<Void, Error> {
        await perform({ await $0.addSessionContext(sessionId, SessionContextRequest(context: context)) }) { _ in () }
    }

    // MARK: - Documents

    func getDocument(_ documentId: String) async -> Result<ScribeDocumentDetail, Error> {
        await perform({ await $0.getDocument(documentId) }) { response in
            guard let data = response.data else {
                throw ScribeDocumentError(statusCode: -1, message: "Document \(documentId) not found")
            }
            return Self.mapDocument(data, fallbackDocumentId: documentId)
        }
    }

    /// Downloads a document's content from its presigned URL. Notes come base64-encoded and are
    /// decoded; transcripts are plain text. Returns UTF-8 text.
    func downloadDocumentContent(_ url: URL, isBase64Encoded: Bool = true) async -> Result<String, Error> {
        do {
            let service = try requireDocumentService()
            let data = try await service.download(url)
            guard let raw = String(data: data, encoding: .utf8) else {
                throw ScribeDocumentError(statusCode: -1, message: "Document content is not UTF-8 text")
            }
            guard isBase64Encoded else { return .success(raw) }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let decoded = Data(base64Encoded: trimmed).flatMap({ String(data: $0, encoding: .utf8) }) {
                return .success(decoded)
            }
            return .success(raw)
        } catch {
            return .failure(error)
        }
    }

    /// Creates a document in the session, or updates the one `documentId` names.
    /// `editorJSON` is the TipTap document the web editor saves.
    func saveDocument(
        sessionId: String,
        documentId: String? = nil,
        type: String? = nil,
        name: String? = nil,
        editorJSON: ScribeJSONValue? = nil,
        publish: ScribeJSONValue? = nil
    ) async -> Result<ScribeDocumentDetail, Error> {
        let request = SaveDocumentRequest(
            sessionId: sessionId,
            type: type,
            documentName: name,
            documentId: documentId,
            publish: publish,
            tiptapJson: editorJSON
        )
        return await perform({ await $0.saveDocument(request) }) { response in
            guard let data = response.data else {
                throw ScribeDocumentError(statusCode: -1, message: "Document was not saved")
            }
            return Self.mapDocument(data, fallbackDocumentId: documentId ?? "")
        }
    }

    /// Saves a document's text, as the web editor does on every pause in typing: asks for the
    /// document's edit URL, then uploads the markdown base64-encoded. Notes are read back with
    /// `downloadDocumentContent`.
    func saveDocumentContent(sessionId: String, documentId: String, markdown: String) async -> Result<Void, Error> {
        let detail: ScribeDocumentDetail
        switch await saveDocument(sessionId: sessionId, documentId: documentId) {
        case .success(let value): detail = value
        case .failure(let error): return .failure(error)
        }
        guard let url = detail.presignedURL else {
            return .failure(ScribeDocumentError(statusCode: -1, message: "Document \(documentId) has no edit URL"))
        }
        do {
            let service = try requireDocumentService()
            try await service.upload(Data(markdown.utf8).base64EncodedData(), to: url)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// Doctors to refer to, by name, as the web's referral search offers them.
    func suggestDoctors(name: String, specialization: String? = nil) async -> Result<[ScribeDoctorSuggestion], Error> {
        await perform({ await $0.suggestDoctors(name: name, specialization: specialization) }) { response in
            (response.doctors ?? []).compactMap { dto in
                guard let id = dto.doctorId, let name = dto.name, !id.isEmpty, !name.isEmpty else { return nil }
                return ScribeDoctorSuggestion(doctorId: id, name: name, specialization: dto.specialization, city: dto.city)
            }
        }
    }

    func deleteDocument(_ documentId: String) async -> Result<Void, Error> {
        await perform({ await $0.deleteDocument(documentId) }) { _ in () }
    }

    /// Publishes a structured note to the EMR. The backend requires at least one section.
    /// `documentType` is fixed by the first publish of the document.
    func publishDocument(
        sessionId: String,
        documentId: String,
        sections: [ScribeSection],
        documentType: ScribePublishDocumentType? = .prescription
    ) async -> Result<Void, Error> {
        guard !sections.isEmpty else {
            return .failure(ScribeDocumentError(statusCode: -1, message: "Nothing to publish: the note has no sections"))
        }
        let ordered = sections.enumerated().map { index, section -> ScribeSection in
            var copy = section
            copy.order = index
            return copy
        }
        let request = PublishDocumentRequest(sections: ordered, publishDocumentType: documentType)
        return await perform({ await $0.publishDocument(sessionId: sessionId, documentId: documentId, request) }) { _ in () }
    }

    /// Adds the published note's PDF to the patient's records, as the web does alongside
    /// `publishDocument`: gets the vault's upload form for the document, then posts the PDF to it.
    func uploadPublishedPDF(
        sessionId: String,
        documentId: String,
        pdf: Data,
        documentType: ScribePublishDocumentType? = .prescription
    ) async -> Result<Void, Error> {
        do {
            let service = try requireDocumentService()
            let form: VaultUploadResponse.VaultUploadForm
            switch await service.getVaultUploadForm(sessionId: sessionId, documentId: documentId, documentType: documentType?.rawValue) {
            case .success(let response, _):
                guard let upload = response.data?.upload else {
                    return .failure(ScribeDocumentError(statusCode: -1, message: "The records upload form is missing"))
                }
                form = upload
            case .serverError(let statusCode, let message, let errorCode):
                return .failure(ScribeDocumentError(statusCode: statusCode, message: message, errorCode: errorCode))
            case .networkError(let error), .unknownError(let error):
                return .failure(error)
            }
            guard let url = URL(string: form.url) else {
                return .failure(ScribeDocumentError(statusCode: -1, message: "The records upload URL is invalid"))
            }
            try await service.postForm(url: url, fields: form.fields, file: pdf, fileName: "document.pdf", mimeType: "application/pdf")
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Helpers

    private func perform<Response, Output>(
        _ call: (ScribeDocumentServiceProtocol) async throws -> NetworkResult<Response>,
        map: (Response) throws -> Output
    ) async -> Result<Output, Error> {
        do {
            let service = try requireDocumentService()
            switch try await call(service) {
            case .success(let response, _):
                return .success(try map(response))
            case .serverError(let statusCode, let message, let errorCode):
                return .failure(ScribeDocumentError(statusCode: statusCode, message: message, errorCode: errorCode))
            case .networkError(let error), .unknownError(let error):
                return .failure(error)
            }
        } catch {
            return .failure(error)
        }
    }

    internal static func mapSessionDetails(_ dto: SessionDetailsDTO, fallbackSessionId: String) -> ScribeSessionDetails {
        let sessionId = dto.sessionId ?? fallbackSessionId
        let patient = dto.patientDetails.flatMap { details -> ScribePatientInfo? in
            guard details.objectValue?.isEmpty == false else { return nil }
            return ScribePatientInfo(
                age: details["age"]?.numberValue.map { Int($0) },
                biologicalSex: details["biologicalSex"]?.stringValue ?? details["gender"]?.stringValue,
                name: details["username"]?.stringValue ?? details["name"]?.stringValue,
                patientId: details["oid"]?.stringValue ?? details["patient_id"]?.stringValue,
                visitId: details["visitid"]?.stringValue ?? details["visit_id"]?.stringValue
            )
        }
        let documents = (dto.documents ?? [])
            .compactMap { mapSessionDocument($0, sessionId: sessionId) }
            .sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
        return ScribeSessionDetails(
            sessionId: sessionId,
            status: dto.status,
            userStatus: dto.userStatus,
            createdAt: ScribeDateParsing.date(from: dto.createdAt),
            patient: patient,
            audioQuality: dto.audioMatrix?["quality"]?.stringValue,
            inputLanguages: dto.inputLanguage ?? [],
            documents: documents
        )
    }

    internal static func mapSessionDocument(_ dto: SessionDocumentDTO, sessionId: String) -> ScribeSessionDocument? {
        guard let documentId = dto.documentId else { return nil }
        let issues: ([DocumentIssueDTO?]?) -> [ScribeDocumentIssue] = { list in
            (list ?? []).compactMap { $0 }.map { ScribeDocumentIssue(code: $0.code ?? "", message: $0.msg ?? "") }
        }
        return ScribeSessionDocument(
            documentId: documentId,
            sessionId: dto.sessionId ?? sessionId,
            templateId: dto.templateId,
            name: dto.documentName,
            documentType: ScribeDocumentType(rawValue: dto.documentType),
            format: dto.type,
            status: ScribeDocumentStatus(rawValue: dto.status),
            errors: issues(dto.errors),
            warnings: issues(dto.warnings),
            publish: dto.publish,
            createdAt: ScribeDateParsing.date(from: dto.createdAt),
            presignedURL: dto.presignedUrl.flatMap(URL.init(string:)),
            language: dto.lang,
            publishDocumentType: dto.publishDocumentType.flatMap(ScribePublishDocumentType.init(rawValue:))
        )
    }

    internal static func mapDocument(_ dto: DocumentDTO, fallbackDocumentId: String) -> ScribeDocumentDetail {
        let editorJSON = [dto.tiptapJson, dto.tipTapData].compactMap { $0 }.first { !$0.isNull }
        return ScribeDocumentDetail(
            documentId: dto.documentId ?? fallbackDocumentId,
            sessionId: dto.sessionId,
            templateId: dto.templateId,
            name: dto.documentName,
            format: dto.type,
            status: ScribeDocumentStatus(rawValue: dto.status),
            presignedURL: dto.presignedUrl.flatMap(URL.init(string:)),
            editorJSON: editorJSON,
            publishedAt: ScribeDateParsing.date(from: dto.publishedAt),
            contentUpdatedAt: ScribeDateParsing.date(from: dto.contentUpdatedAt)
        )
    }
}

/// A sessions or documents call the server rejected.
public struct ScribeDocumentError: LocalizedError, Sendable {
    public let statusCode: Int
    public let message: String
    public let errorCode: String?

    public var errorDescription: String? { message }

    public init(statusCode: Int, message: String, errorCode: String? = nil) {
        self.statusCode = statusCode
        self.message = message
        self.errorCode = errorCode
    }
}
