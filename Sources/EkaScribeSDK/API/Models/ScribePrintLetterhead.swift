import Foundation

public struct ScribePrintLetterhead: Sendable, Equatable {
    public struct Section: Sendable, Equatable {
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
    public let compact: Bool

    public init(header: Section?, footer: Section?, compact: Bool = false) {
        self.header = header
        self.footer = footer
        self.compact = compact
    }
}
