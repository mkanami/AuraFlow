import Foundation

public enum WallpaperEdgeMaterial: String, Codable, CaseIterable, Identifiable, Sendable {
    // Alternate edge materials remain decodable for migration; the UI exposes Frost.
    case frost, embers, moss
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .frost: return "Frost"
        case .embers: return "Embers"
        case .moss: return "Glowing moss"
        }
    }
    public var detail: String {
        switch self {
        case .frost: return "Ice grows inward from uneven edges, melts beneath the cursor, then slowly freezes over. Freeze reach can cover the whole screen."
        case .embers: return "A charred amber rim dims beneath the cursor, then rekindles with a gentle pulse."
        case .moss: return "Fine luminous fronds retreat beneath the cursor and gradually grow back along the edges."
        }
    }
}
