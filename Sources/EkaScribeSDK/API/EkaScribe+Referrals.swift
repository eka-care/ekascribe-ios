import Foundation

/// Referrals: the doctors a note can refer the patient to, as the web's referral search finds
/// them. Picking one codes the referral with its `doctor_id`.
public extension EkaScribe {

    /// Doctors to refer to, by name, as the web's referral search offers them.
    func suggestDoctors(name: String, specialization: String? = nil) async -> Result<[ScribeDoctorSuggestion], Error> {
        await perform({ await $0.suggestDoctors(name: name, specialization: specialization) }) { response in
            (response.doctors ?? []).compactMap { dto in
                guard let id = dto.doctorId, let name = dto.name, !id.isEmpty, !name.isEmpty else { return nil }
                return ScribeDoctorSuggestion(doctorId: id, name: name, specialization: dto.specialization, city: dto.city)
            }
        }
    }
}
