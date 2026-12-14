import Foundation

struct Snippet: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let text: String
}

enum Snippets {
    static let all: [Snippet] = [
        Snippet(id: "image", title: String(localized: "Image"), symbol: "photo", text: "![width:600px](image.png)\n"),
        Snippet(id: "bg", title: String(localized: "Background Image"), symbol: "photo.on.rectangle", text: "![bg right:40%](image.png)\n"),
        Snippet(id: "columns", title: String(localized: "Two Columns"), symbol: "rectangle.split.2x1",
                text: "<div style=\"display:grid;grid-template-columns:1fr 1fr;gap:1.5rem\">\n<div>\n\n\(String(localized: "Left"))\n\n</div>\n<div>\n\n\(String(localized: "Right"))\n\n</div>\n</div>\n"),
        Snippet(id: "code", title: String(localized: "Code Block"), symbol: "chevron.left.forwardslash.chevron.right", text: "```swift\n\n```\n"),
        Snippet(id: "math", title: String(localized: "Math"), symbol: "x.squareroot", text: "$$\n\n$$\n"),
        Snippet(id: "table", title: String(localized: "Table"), symbol: "tablecells", text: "| \(String(localized: "Item")) | \(String(localized: "Value")) |\n| --- | --- |\n|  |  |\n"),
        Snippet(id: "note", title: String(localized: "Speaker Notes"), symbol: "note.text", text: "<!-- \(String(localized: "Speaker Notes")) -->\n"),
    ]
}

enum Templates {
    static func blank(theme: String) -> String {
        "---\nmarp: true\ntheme: \(theme)\npaginate: true\n---\n\n# \n"
    }

    static var welcome: String {
        guard let url = Bundle.main.url(forResource: "Welcome", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return blank(theme: "default") }
        return text
    }
}
