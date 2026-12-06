import Foundation

public enum WallpaperAtmosphere: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, aurora, sunlight, fireflies, mist

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var detail: String {
        switch self {
        case .none: return "No atmosphere overlay."
        case .aurora: return "Slow ribbons of teal and violet light drift above the wallpaper and gently follow the cursor."
        case .sunlight: return "Soft afternoon rays enter from the upper corner, with a slow change in angle."
        case .fireflies: return "Small warm lights float and fade independently, gently moving away from the cursor."
        case .mist: return "Thin wisps drift along the lower edge and part around the cursor."
        }
    }
}
