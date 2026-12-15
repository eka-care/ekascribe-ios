import Foundation

public extension EkaScribe {

    // MARK: - Sessions

    func getSessionDetails(_ sessionId: String, presigned: Bool = true) async -> Result<ScribeSessionDetails, Error> {
        await perform({ await $0.getSessionDetails(sessionId, presigned: presigned) }) { response in
            guard let data = response.data else {
                throw ScribeDocumentError(statusCode: -1, message: "Session \(sessionId) has no details")
            }
            return Self.mapSessionDetails(data, fallbackSessionId: sessionId)
        }
    }

    func deleteSession(_ sessionId: String) async -> Result<Void, Error> {
        await perform({ await $0.deleteSession(sessionId) }) { _ in () }
    }

    func addSessionContext(_ sessionId: String, context: ScribeJSONValue) async -> Result<Void, Error> {
        await perform({ await $0.addSessionContext(sessionId, SessionContextRequest(context: context)) }) { _ in () }
    }

    func removeSessionContext(_ sessionId: String, context: ScribeJSONValue) async -> Result<Void, Error> {
        await perform({ await $0.removeSessionContext(sessionId, SessionContextRequest(context: context)) }) { _ in () }
    }

    func updateSessionPatient(_ sessionId: String, patient: PatientDetail?) async -> Result<Void, Error> {
        let dto = patient.map {
            CreateSessionPatientDTO(oid: $0.patientId, name: $0.name, age: $0.age.map(String.init), gender: $0.biologicalSex)
        }
        if let dataManager = try? requireDataManager() {
            if let metadata = SessionPatientMetadata(patient).encoded {
                try? await dataManager.updateSessionMetadata(sessionId, metadata)
            }
            if let record = try? await dataManager.getSession(sessionId), record.uploadStage == TransactionStage.initialize.rawValue,
               OfflineSessionPayload.decode(record.metadata) != nil {
                await dataManager.updateOfflinePayload(sessionId) { payload in
                    payload.patient = patient.map(OfflineSessionPayload.Patient.init)
                }
                return .success(())
            }
        }
        return await perform({ await $0.updateSessionPatient(sessionId, UpdateSessionPatientRequest(patientDetails: dto)) }) { _ in () }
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

    func saveDocumentContent(sessionId: String, documentId: String, markdown: String) async -> Result<Void, Error> {
        await uploadDocumentBody(sessionId: sessionId, documentId: documentId, body: Data(markdown.utf8).base64EncodedData())
    }

    internal func uploadDocumentBody(sessionId: String, documentId: String, body: Data) async -> Result<Void, Error> {
        logger.debug("Documents", "upload start session=\(sessionId) document=\(documentId) bytes=\(body.count)")
        let detail: ScribeDocumentDetail
        switch await saveDocument(sessionId: sessionId, documentId: documentId) {
        case .success(let value): detail = value
        case .failure(let error):
            logger.warn("Documents", "upload could not get edit URL document=\(documentId)", error)
            return .failure(error)
        }
        guard let url = detail.presignedURL else {
            logger.warn("Documents", "upload has no edit URL document=\(documentId)", nil)
            return .failure(ScribeDocumentError(statusCode: -1, message: "Document \(documentId) has no edit URL"))
        }
        do {
            let service = try requireDocumentService()
            do {
                try await service.upload(body, to: url)
            } catch {
                logger.warn("Documents", "upload failed, retrying with a fresh URL document=\(documentId)", error)
                guard case .success(let fresh) = await saveDocument(sessionId: sessionId, documentId: documentId),
                      let freshURL = fresh.presignedURL else { throw error }
                try await service.upload(body, to: freshURL)
            }
            logger.debug("Documents", "upload done document=\(documentId)")
            return .success(())
        } catch {
            logger.warn("Documents", "upload failed document=\(documentId)", error)
            return .failure(error)
        }
    }

    func patchSessionAdditionalData(_ sessionId: String, additionalData: ScribeJSONValue) async -> Result<Void, Error> {
        await perform({ await $0.patchSessionAdditionalData(sessionId, UpdateSessionAdditionalDataRequest(additionalData: additionalData)) }) { _ in () }
    }

    func deleteDocument(_ documentId: String) async -> Result<Void, Error> {
        await perform({ await $0.deleteDocument(documentId) }) { _ in () }
    }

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

    func getPublishUploadForm(
        sessionId: String,
        documentId: String,
        documentType: ScribePublishDocumentType? = .prescription
    ) async -> Result<ScribePublishUploadForm, Error> {
        var lastError: Error = ScribeDocumentError(statusCode: -1, message: "The records upload form is missing")
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 800_000_000) }
            let result = await perform({
                await $0.getVaultUploadForm(sessionId: sessionId, documentId: documentId, documentType: documentType?.rawValue)
            }) { response -> ScribePublishUploadForm in
                guard let upload = response.data?.upload, let url = URL(string: upload.url) else {
                    throw ScribeDocumentError(statusCode: -1, message: "The records upload form is missing")
                }
                return ScribePublishUploadForm(url: url, fields: upload.fields, documentType: documentType)
            }
            switch result {
            case .success:
                return result
            case .failure(let error):
                lastError = error
                guard Self.isRetryable(error) else { return result }
            }
        }
        return .failure(lastError)
    }

    func uploadPublishedPDF(
        sessionId: String,
        documentId: String,
        pdf: Data,
        documentType: ScribePublishDocumentType? = .prescription,
        form preparedForm: ScribePublishUploadForm? = nil
    ) async -> Result<Void, Error> {
        let service: ScribeDocumentServiceProtocol
        do {
            service = try requireDocumentService()
        } catch {
            return .failure(error)
        }
        var form: ScribePublishUploadForm
        if let preparedForm, preparedForm.documentType == documentType {
            form = preparedForm
        } else {
            switch await getPublishUploadForm(sessionId: sessionId, documentId: documentId, documentType: documentType) {
            case .success(let fresh): form = fresh
            case .failure(let error): return .failure(error)
            }
        }
        do {
            try await service.postForm(url: form.url, fields: form.fields, file: pdf, fileName: "document.pdf", mimeType: "application/pdf")
            return .success(())
        } catch let error as ScribeDocumentError where error.statusCode == 403 {
            switch await getPublishUploadForm(sessionId: sessionId, documentId: documentId, documentType: documentType) {
            case .success(let fresh): form = fresh
            case .failure(let refetchError): return .failure(refetchError)
            }
            do {
                try await service.postForm(url: form.url, fields: form.fields, file: pdf, fileName: "document.pdf", mimeType: "application/pdf")
                return .success(())
            } catch {
                return .failure(error)
            }
        } catch {
            return .failure(error)
        }
    }

    private static func isRetryable(_ error: Error) -> Bool {
        if let error = error as? ScribeDocumentError {
            return error.statusCode >= 500
        }
        return true
    }

    // MARK: - Helpers

    internal func perform<Response, Output>(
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
            presignedURL: (dto.presignedUrl ?? dto.downloadUrl).flatMap(URL.init(string:)),
            language: dto.lang,
            publishDocumentType: dto.publishDocumentType.flatMap(ScribePublishDocumentType.init(rawValue:))
        )
    }

    internal static func agentSections(_ agentData: ScribeJSONValue?) -> [ScribeSection] {
        guard let list = agentData?["sections"]?.arrayValue,
              let data = try? JSONEncoder().encode(ScribeJSONValue.array(list)),
              let decoded = try? JSONDecoder().decode([ScribeSection].self, from: data) else { return [] }
        return decoded.sorted { $0.order < $1.order }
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
            sections: agentSections(dto.agUiData),
            publishedAt: ScribeDateParsing.date(from: dto.publishedAt),
            contentUpdatedAt: ScribeDateParsing.date(from: dto.contentUpdatedAt)
        )
    }
}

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

public struct ScribePublishUploadForm: Sendable {
    public let url: URL
    public let fields: [String: String]
    public let documentType: ScribePublishDocumentType?
}
