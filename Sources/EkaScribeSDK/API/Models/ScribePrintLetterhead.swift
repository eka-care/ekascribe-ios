import Foundation

/// The letterhead a doctor set for printing in Scribe settings: an image (or blank space) at the
/// top and bottom of every page, sized in centimetres.
public struct ScribePrintLetterhead: Sendable, Equatable {
    public struct Section: Sendable, Equatable {
        /// `nil` when the section is blank space of the given size.
        public let imageURL: URL?
        public let widthCM: Double?
        public let heightCM: Double?

        public init(imageURL: URL?, widthCM: Double?, heightCM: Double?) {
            self.imageURL = imageURL
            self.widthCM = widthCM
            self.heightCM = heightCM
        }
    }

    public let header: Section?
    public let footer: Section?

    public init(header: Section?, footer: Section?) {
        self.header = header
        self.footer = footer
    }
}
