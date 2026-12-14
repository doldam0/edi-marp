import Foundation

struct ThemeInfo: Identifiable, Hashable {
    let name: String
    let label: String
    var id: String { name }
}

enum ThemeCatalog {
    static let all: [ThemeInfo] = [
        ThemeInfo(name: "default", label: "Default"),
        ThemeInfo(name: "gaia", label: "Gaia"),
        ThemeInfo(name: "uncover", label: "Uncover"),
        ThemeInfo(name: "paper", label: "Paper"),
        ThemeInfo(name: "noir", label: "Noir"),
    ]

    static func label(for name: String) -> String {
        all.first { $0.name == name }?.label ?? name
    }
}
