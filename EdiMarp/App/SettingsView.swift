import SwiftUI
import UniformTypeIdentifiers

/// Bridges SwiftUI to the system font panel so the editor font can be chosen
/// directly, with live family/typeface/size, instead of from a fixed list.
@MainActor
final class FontPanelController: NSObject {
    static let shared = FontPanelController()

    private var current: NSFont = .monospacedSystemFont(ofSize: 13, weight: .regular)
    private var onChange: ((NSFont) -> Void)?

    func present(current: NSFont, onChange: @escaping (NSFont) -> Void) {
        self.current = current
        self.onChange = onChange
        let manager = NSFontManager.shared
        manager.target = self
        manager.action = #selector(changeFont(_:))
        manager.setSelectedFont(current, isMultiple: false)
        manager.orderFrontFontPanel(self)
    }

    @objc func changeFont(_ sender: NSFontManager?) {
        guard let sender else { return }
        let newFont = sender.convert(current)
        current = newFont
        onChange?(newFont)
    }

    /// Hide the color/effects controls; only family, typeface, and size matter.
    @objc func validModesForFontPanel(_ panel: NSFontPanel) -> NSFontPanel.ModeMask {
        [.collection, .face, .size]
    }
}

struct SettingsView: View {
    /// Reopens on the tab used last.
    @AppStorage("settingsTab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            EditorSettings()
                .tabItem { Label("Editor", systemImage: "textformat") }
                .tag("editor")
            DocumentSettings()
                .tabItem { Label("Document", systemImage: "doc.text") }
                .tag("document")
            ExportSettings()
                .tabItem { Label("Export", systemImage: "square.and.arrow.up") }
                .tag("export")
        }
        .frame(width: 460)
    }
}

/// The app's language: follows the system unless one is picked here. macOS
/// reads `AppleLanguages` at launch, so a change applies after a relaunch.
enum AppLanguage {
    static let options: [(code: String, name: String)] = [("en", "English"), ("ko", "한국어"), ("ja", "日本語")]

    /// The language this run started in (first read before any change).
    static let atLaunch = current

    static var current: String {
        let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
        let code = (domain?["AppleLanguages"] as? [String])?.first ?? ""
        return options.first { code.hasPrefix($0.code) }?.code ?? ""
    }

    static func set(_ code: String) {
        if code.isEmpty {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([code], forKey: "AppleLanguages")
        }
    }

    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

private struct GeneralSettings: View {
    @State private var language = AppLanguage.current

    var body: some View {
        Form {
            Picker("Language", selection: $language) {
                Text("System Default").tag("")
                ForEach(AppLanguage.options, id: \.code) { option in
                    Text(verbatim: option.name).tag(option.code)
                }
            }
            .onChange(of: language) { _, code in AppLanguage.set(code) }
            if language != AppLanguage.atLaunch {
                HStack {
                    Spacer()
                    Button("Restart to Apply") { AppLanguage.relaunch() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct EditorSettings: View {
    @AppStorage(Pref.editorFontSize) private var fontSize = 13.0
    @AppStorage(Pref.editorFontName) private var fontName = ""
    @AppStorage(Pref.showGutter) private var showGutter = true
    @AppStorage(Pref.spellCheck) private var spellCheck = true
    @AppStorage(Pref.vimMode) private var vimMode = false

    private var currentFont: NSFont {
        (fontName.isEmpty ? nil : NSFont(name: fontName, size: fontSize))
            ?? .monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    private var fontLabel: String {
        fontName.isEmpty ? String(localized: "System Monospaced") : (currentFont.displayName ?? fontName)
    }

    var body: some View {
        Form {
            Section("Font") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(fontLabel).font(.custom(currentFont.fontName, size: 13))
                        Text("\(Int(fontSize)) pt").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !fontName.isEmpty {
                        Button("Default") { fontName = "" }
                    }
                    Button("Choose Font…") {
                        FontPanelController.shared.present(current: currentFont) { font in
                            fontName = font.fontName
                            fontSize = min(24, max(10, Double(font.pointSize)))
                        }
                    }
                }
                HStack {
                    Slider(value: $fontSize, in: 10...24, step: 1)
                    Stepper(value: $fontSize, in: 10...24, step: 1) {
                        Text("\(Int(fontSize)) pt").monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
            }
            Section {
                Toggle("Line Numbers", isOn: $showGutter)
                Toggle("Check Spelling", isOn: $spellCheck)
                Toggle("Vim Mode", isOn: $vimMode)
            }
        }
        .formStyle(.grouped)
    }
}

private struct DocumentSettings: View {
    @AppStorage(Pref.defaultTheme) private var defaultTheme = "default"

    var body: some View {
        Form {
            Picker("Default Theme", selection: $defaultTheme) {
                ForEach(ThemeCatalog.all) { theme in
                    Text(theme.label).tag(theme.name)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ExportSettings: View {
    @AppStorage(Pref.marpPath) private var marpPath = ""
    @AppStorage(Pref.chromePath) private var chromePath = ""

    private var marp: URL? { MarpCLI.findMarp() }
    private var chrome: URL? { MarpCLI.findChrome() }

    var body: some View {
        Form {
            Section("PDF · Print") {
                status(label: "marp-cli", url: marp, missing: "npm i -g @marp-team/marp-cli")
                status(label: "Google Chrome", url: chrome, missing: String(localized: "Not Found"))
            }
            Section("Paths") {
                pathRow(title: "marp", binding: $marpPath, chooseDirectories: false)
                pathRow(title: "Chrome", binding: $chromePath, chooseDirectories: false)
            }
        }
        .formStyle(.grouped)
    }

    private func status(label: String, url: URL?, missing: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: url != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(url != nil ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                Text(url?.path ?? missing)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
        }
    }

    private func pathRow(title: String, binding: Binding<String>, chooseDirectories: Bool) -> some View {
        HStack {
            TextField(title, text: binding, prompt: Text("Automatic"))
                .textFieldStyle(.roundedBorder)
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Browse…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = chooseDirectories
                panel.allowsMultipleSelection = false
                panel.treatsFilePackagesAsDirectories = true
                if panel.runModal() == .OK, let path = panel.url?.path {
                    binding.wrappedValue = path
                }
            }
            if !binding.wrappedValue.isEmpty {
                Button("Clear") { binding.wrappedValue = "" }
            }
        }
    }
}
