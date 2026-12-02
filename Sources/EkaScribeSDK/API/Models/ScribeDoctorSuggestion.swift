import Foundation

/// A doctor the referral search found.
public struct ScribeDoctorSuggestion: Sendable, Hashable {
    public let doctorId: String
    public let name: String
    public let specialization: String?
    public let city: String?

    public init(doctorId: String, name: String, specialization: String?, city: String?) {
        self.doctorId = doctorId
        self.name = name
        self.specialization = specialization
        self.city = city
    }
}
