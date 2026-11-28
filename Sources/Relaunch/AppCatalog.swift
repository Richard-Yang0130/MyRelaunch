import AppKit
import Foundation

struct AppInfo: Identifiable, Hashable {
    /// Bundle identifier, or the path for bundles without one.
    let id: String
    let name: String
    let url: URL
    /// Human-readable App Store category, used to name new folders.
    let category: String?
    let isApple: Bool
    let isUtility: Bool
}

/// Shared catalog constants. Scanning and duplicate selection live exclusively
/// in AppCatalogService/CatalogFileScanner, never on the main thread.
enum AppCatalog {
    static var watchedFolders: [URL] {
        AppCatalogService.standardRoots()
    }

    /// "public.app-category.developer-tools" -> "Developer Tools"
    static func categoryName(_ uti: String) -> String? {
        guard let raw = uti.split(separator: ".").last.map(String.init), !raw.isEmpty else { return nil }
        if raw.hasSuffix("games") { return "Games" }
        let special = [
            "graphics-design": "Graphics & Design",
            "healthcare-fitness": "Health & Fitness",
            "social-networking": "Social Networking",
            "photography": "Photo & Video",
            "video": "Photo & Video",
        ]
        if let s = special[raw] { return s }
        return raw.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
    }
}
