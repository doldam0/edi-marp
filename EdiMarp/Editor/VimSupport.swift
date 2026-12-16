import AppKit
import SwiftUI
import EdiCore

/// The editor's text view. It only adds a hook in front of `keyDown`, so Vim
/// mode sees each key before the input method and the text system do.
final class EditorTextView: NSTextView {
    var keyHandler: ((NSEvent) -> Bool)?
    var afterTyping: (() -> Void)?
    var dismissSuggestions: (() -> Void)?
    var onWindowChange: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        super.keyDown(with: event)
        if event.modifierFlags.intersection([.command, .control]).isEmpty,
           let c = event.characters?.first, c.isLetter || c.isNumber || #"_: `~-<(/."'%"#.contains(c) {
            afterTyping?()
        }
    }

    override func resignFirstResponder() -> Bool {
        dismissSuggestions?()
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }
}

/// Vim's state for the editor header, observed by SwiftUI.
@MainActor
final class VimStatus: ObservableObject {
    @Published var enabled = false
    @Published var mode: VimEngine.Mode = .normal
    @Published var pending = ""
}

/// The block cursor drawn over the character under the caret in normal mode.
final class BlockCursorView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 1.5
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.42).cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Yanks go to the system clipboard (like Vim's `clipboard=unnamed`), so
/// `yy` then ⌘V works across apps. Whether the text was whole lines is
/// remembered for as long as the clipboard still holds that text.
enum VimClipboard {
    private static var last: VimRegister?

    static func write(_ register: VimRegister) {
        last = register
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(register.text, forType: .string)
    }

    static func read() -> VimRegister? {
        let text = NSPasteboard.general.string(forType: .string)
        if let last, last.text == text { return last }
        guard let text, !text.isEmpty else { return last }
        return VimRegister(text: text, linewise: false)
    }
}

extension VimKey {
    /// The key for an event, or nil when it should go to the text view as is
    /// (⌘ shortcuts, function keys, Home / End / Page keys).
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { return nil }
        switch event.keyCode {
        case 53: self = .escape; return
        case 36, 76: self = .enter; return
        case 51: self = .backspace; return
        case 48: self = .tab; return
        case 123: self = .left; return
        case 124: self = .right; return
        case 125: self = .down; return
        case 126: self = .up; return
        default: break
        }
        let shift = flags.contains(.shift)
        if flags.contains(.control) {
            guard let c = event.charactersIgnoringModifiers?.first else { return nil }
            self = .ctrl(Character(String(Self.qwerty(c, shift: false)).lowercased()))
            return
        }
        guard let c = event.characters?.first else { return nil }
        if let scalar = c.unicodeScalars.first, (0xF700...0xF8FF).contains(scalar.value) { return nil }
        self = .char(Self.qwerty(c, shift: shift))
    }

    /// With the Korean 2-set layout active, commands arrive as jamo; map them
    /// back to the QWERTY key so `ㅓ` still means `j`.
    private static func qwerty(_ c: Character, shift: Bool) -> Character {
        guard let key = jamo[c] else { return c }
        return shift ? Character(String(key).uppercased()) : key
    }

    private static let jamo: [Character: Character] = [
        "ㅂ": "q", "ㅈ": "w", "ㄷ": "e", "ㄱ": "r", "ㅅ": "t", "ㅛ": "y", "ㅕ": "u", "ㅑ": "i", "ㅐ": "o", "ㅔ": "p",
        "ㅁ": "a", "ㄴ": "s", "ㅇ": "d", "ㄹ": "f", "ㅎ": "g", "ㅗ": "h", "ㅓ": "j", "ㅏ": "k", "ㅣ": "l",
        "ㅋ": "z", "ㅌ": "x", "ㅊ": "c", "ㅍ": "v", "ㅠ": "b", "ㅜ": "n", "ㅡ": "m",
        "ㅃ": "Q", "ㅉ": "W", "ㄸ": "E", "ㄲ": "R", "ㅆ": "T", "ㅒ": "O", "ㅖ": "P",
    ]
}

/// The editor header's Vim controls: the mode and half-typed command, and
/// the toggle.
struct VimControls: View {
    @ObservedObject var status: VimStatus
    @AppStorage(Pref.vimMode) private var vimMode = false
    var focus: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if vimMode && status.enabled {
                if !status.pending.isEmpty {
                    Text(status.pending)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Text(modeLabel)
                    .foregroundStyle(modeColor)
            }
            Button {
                vimMode.toggle()
                focus()
            } label: {
                Text("VIM")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .frame(width: 32, height: 18)
                    .headerToggle(active: vimMode)
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(vimMode ? Color.clear : Color.secondary.opacity(0.35), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .help(vimMode ? Text("Turn off Vim mode (⌥⌘V)") : Text("Turn on Vim mode (⌥⌘V)"))
        }
        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
    }

    private var modeLabel: String {
        switch status.mode {
        case .normal: "NORMAL"
        case .insert: "INSERT"
        case .visual: "VISUAL"
        case .visualLine: "V-LINE"
        }
    }

    private var modeColor: Color {
        switch status.mode {
        case .normal: .secondary
        case .insert: .accentColor
        case .visual, .visualLine: .orange
        }
    }
}
