import Foundation

/// `GET /voice/api/v1/doctors/suggest`
struct DoctorSuggestionsResponse: Decodable {
    let doctors: [DoctorSuggestionDTO]?
}

struct DoctorSuggestionDTO: Decodable {
    let doctorId: String?
    let name: String?
    let specialization: String?
    let city: String?

    enum CodingKeys: String, CodingKey {
        case doctorId = "doctor_id"
        case name
        case specialization
        case city
    }
}
