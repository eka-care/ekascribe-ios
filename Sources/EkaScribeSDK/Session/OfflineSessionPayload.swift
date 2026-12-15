import Foundation

struct OfflineSessionPayload: Codable {
    struct Template: Codable {
        var templateId: String
        var templateType: String
        var templateName: String?
    }

    struct Patient: Codable {
        var age: Int?
        var biologicalSex: String?
        var name: String?
        var patientId: String?
        var visitId: String?
    }

    var languages: [String]
    var mode: String
    var modelType: String
    var outputTemplates: [Template]?
    var patient: Patient?
    var section: String?
    var speciality: String?
    var additionalData: [String: String]?
    var transcriptLanguage: String
    var awaitingSync = false
    var syncError: String?
    var fullAudioPath: String?
    var audioDurationSec: Int?
    var stopInFlight: Bool?

    init(_ config: SessionConfig) {
        languages = config.languages
        mode = config.mode
        modelType = config.modelType
        outputTemplates = config.outputTemplates?.map {
            Template(templateId: $0.templateId, templateType: $0.templateType, templateName: $0.templateName)
        }
        patient = config.patientDetails.map(Patient.init)
        section = config.section
        speciality = config.speciality
        additionalData = config.additionalData
        transcriptLanguage = config.transcriptLanguage
    }

    var sessionConfig: SessionConfig {
        SessionConfig(
            languages: languages,
            mode: mode,
            modelType: modelType,
            outputTemplates: outputTemplates?.map {
                OutputTemplate(templateId: $0.templateId, templateType: $0.templateType, templateName: $0.templateName)
            },
            patientDetails: patient.map {
                PatientDetail(age: $0.age, biologicalSex: $0.biologicalSex, name: $0.name, patientId: $0.patientId, visitId: $0.visitId)
            },
            section: section,
            speciality: speciality,
            additionalData: additionalData,
            transcriptLanguage: transcriptLanguage
        )
    }

    var encoded: String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(_ raw: String?) -> OfflineSessionPayload? {
        guard let data = raw?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(OfflineSessionPayload.self, from: data)
    }
}

extension OfflineSessionPayload.Patient {
    init(_ detail: PatientDetail) {
        age = detail.age
        biologicalSex = detail.biologicalSex
        name = detail.name
        patientId = detail.patientId
        visitId = detail.visitId
    }
}

extension DataManager {
    func offlinePayload(_ sessionId: String) async -> OfflineSessionPayload? {
        guard let record = try? await getSession(sessionId) else { return nil }
        return OfflineSessionPayload.decode(record.metadata)
    }

    func updateOfflinePayload(_ sessionId: String, _ update: (inout OfflineSessionPayload) -> Void) async {
        guard var payload = await offlinePayload(sessionId) else { return }
        update(&payload)
        try? await updateSessionPayload(sessionId, payload.encoded)
    }
}
