import Foundation

public extension EkaScribe {

    func suggestDoctors(name: String, specialization: String? = nil) async -> Result<[ScribeDoctorSuggestion], Error> {
        await perform({ await $0.suggestDoctors(name: name, specialization: specialization) }) { response in
            (response.doctors ?? []).compactMap { dto in
                guard let id = dto.doctorId, let name = dto.name, !id.isEmpty, !name.isEmpty else { return nil }
                return ScribeDoctorSuggestion(doctorId: id, name: name, specialization: dto.specialization, city: dto.city)
            }
        }
    }
}
