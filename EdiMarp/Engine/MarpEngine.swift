import WebKit

struct RenderResult {
    let slides: [String]
    let css: String
    let notes: [[String]]
    let aspect: Double
    let width: Double
    let height: Double
    let theme: String
}

enum EngineError: LocalizedError {
    case badResponse
    case missingBundle
    var errorDescription: String? {
        switch self {
        case .badResponse: String(localized: "The render engine sent an unexpected response.")
        case .missingBundle: String(localized: "The render engine bundle (engine.js) wasn’t found.")
        }
    }
}

/// Marp runs as JavaScript inside a hidden WKWebView. Swift talks to it only
/// through `callAsyncJavaScript`, so the engine is a pure function of the
/// markdown and never touches app state.
@MainActor
final class MarpEngine: NSObject, WKNavigationDelegate {
    static let shared = MarpEngine()

    /// Posted when the engine bundle is reloaded (dev live reload) so open
    /// sessions can re-render against the new engine.
    static let didReloadNotification = Notification.Name("MarpEngineDidReload")

    private let webView: WKWebView
    private let ready = ReadyGate()
    private let engineURL: URL?
    private var watch: DispatchSourceFileSystemObject?

    private override init() {
        webView = WKWebView(frame: .zero, configuration: WebKitShared.configuration())
        engineURL = Bundle.main.url(forResource: "engine", withExtension: "html")
        super.init()
        webView.navigationDelegate = self
        load()
        startWatchingIfDev()
    }

    private func load() {
        ready.close()
        guard let engineURL else { return }
        webView.loadFileURL(engineURL, allowingReadAccessTo: engineURL.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready.open()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        NSLog("EdiMarp engine: provisional navigation failed: %@", error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        NSLog("EdiMarp engine: navigation failed: %@", error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        NSLog("EdiMarp engine: web content process terminated; reloading")
        load()
    }

    // MARK: Live reload

    /// Reloads the engine bundle and notifies observers to re-render.
    func reload() {
        load()
        NotificationCenter.default.post(name: MarpEngine.didReloadNotification, object: nil)
    }

    private func startWatchingIfDev() {
        #if DEBUG
        guard let engineURL else { return }
        let jsURL = engineURL.deletingLastPathComponent().appendingPathComponent("engine.js")
        let fd = open(jsURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: .main)
        source.setEventHandler { [weak self] in
            // Vite rewrites the file; re-arm by reloading after a short settle.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self?.reload()
                self?.rearmWatch()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watch = source
        NSLog("EdiMarp engine: watching %@ for live reload", jsURL.path)
        #endif
    }

    private func rearmWatch() {
        #if DEBUG
        // A rename/replace invalidates the fd, so re-establish the watch.
        watch?.cancel()
        watch = nil
        startWatchingIfDev()
        #endif
    }

    // MARK: Calls

    /// Runs `script` in the engine page once it has loaded.
    private func call(_ script: String, _ arguments: [String: Any]) async throws -> Any? {
        await ready.wait()
        return try await webView.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
    }

    func render(_ source: String, extraThemes: [String] = []) async throws -> RenderResult {
        let value = try await call("return EdiEngine.render(source, extraThemes)",
                                   ["source": source, "extraThemes": extraThemes])
        guard let dict = value as? [String: Any],
              let slides = dict["slides"] as? [String],
              let css = dict["css"] as? String else { throw EngineError.badResponse }
        let notes = (dict["notes"] as? [[String]]) ?? Array(repeating: [], count: slides.count)
        let width = (dict["width"] as? Double) ?? 1280
        let height = (dict["height"] as? Double) ?? 720
        let aspect = (dict["aspect"] as? Double) ?? width / height
        let theme = (dict["theme"] as? String) ?? "default"
        return RenderResult(slides: slides, css: css, notes: notes, aspect: aspect, width: width, height: height, theme: theme)
    }

    func exportHTML(_ source: String, title: String, extraThemes: [String] = []) async throws -> String {
        let value = try await call("return EdiEngine.exportHtml(source, title, extraThemes)",
                                   ["source": source, "title": title, "extraThemes": extraThemes])
        guard let html = value as? String else { throw EngineError.badResponse }
        return html
    }

    func themes(extraThemes: [String] = []) async throws -> [String] {
        let value = try await call("return EdiEngine.themes(extraThemes)", ["extraThemes": extraThemes])
        return (value as? [String]) ?? []
    }
}
