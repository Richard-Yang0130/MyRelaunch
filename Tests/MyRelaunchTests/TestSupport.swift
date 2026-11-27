import Foundation
@testable import MyRelaunch

func makeApp(_ id: String, name: String? = nil, category: String? = "Utilities", utility: Bool = false) -> AppInfo {
    AppInfo(
        id: id,
        name: name ?? id,
        url: URL(fileURLWithPath: "/Applications/\(name ?? id).app"),
        category: category,
        isApple: id.hasPrefix("com.apple."),
        isUtility: utility
    )
}

func flattenIDs(_ pages: [[Entry]]) -> [String] {
    pages.flatMap { page in
        page.flatMap { entry -> [String] in
            switch entry {
            case .app(let id): return [id]
            case .folder(let folder): return folder.apps
            }
        }
    }
}
