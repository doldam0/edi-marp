import Foundation

/// One key press as the Vim engine sees it. The app converts `NSEvent`s into
/// these; keys with ⌘ never reach the engine.
public enum VimKey: Hashable, Sendable {
    case char(Character)
    case ctrl(Character)
    case escape, enter, backspace, tab
    case left, right, up, down
}

/// Text in a register. `linewise` registers hold whole lines (ending in a
/// newline) and are put above / below the current line.
public struct VimRegister: Equatable, Sendable {
    public var text: String
    public var linewise: Bool

    public init(text: String, linewise: Bool) {
        self.text = text
        self.linewise = linewise
    }
}

public enum VimEffect: Equatable, Sendable {
    case undo, redo, save, beep
}

/// What the editor should do after a key: apply `edits` as one undoable step,
/// then set `selection` and run `effects`. `handled == false` means the key
/// belongs to the text view (typing in insert mode).
public struct VimResult: Sendable {
    public var handled = true
    public var edits: [Edit] = []
    public var selection: NSRange?
    public var effects: [VimEffect] = []
    public var actionName = "Vim"

    public init(handled: Bool = true, edits: [Edit] = [], selection: NSRange? = nil,
                effects: [VimEffect] = [], actionName: String = "Vim") {
        self.handled = handled
        self.edits = edits
        self.selection = selection
        self.effects = effects
        self.actionName = actionName
    }

    static let passThrough = VimResult(handled: false)
    static let beep = VimResult(effects: [.beep])
}

/// A modal Vim layer over a plain text buffer. It never owns the text: each
/// key is resolved against the current text and selection into edits and a
/// new selection, which the editor applies through its normal undoable path,
/// so the markdown stays the single source of truth.
///
/// Supported: counts; `h j k l w b e W B E ge 0 ^ $ _ + - gg G { } % f F t T ; ,
/// n N` and arrows; operators `d c y > < gu gU g~` with motions, doubled for
/// lines, and text objects `iw aw iW aW i" a" i' a' i` a` i( a( ib i[ i{ iB i<`;
/// `x X s S D C Y p P J r ~ u ⌃R .`; `i a I A o O`; `v V` with operators;
/// `/ ? * #` search and `:N`, `:w`; `⌃D ⌃U ⌃F ⌃B`.
public final class VimEngine {
    public enum Mode: String, Sendable {
        case normal, insert, visual, visualLine
    }

    public private(set) var mode: Mode = .normal

    /// Reads the register for `p` / `P`. Defaults to an internal register.
    public var readRegister: () -> VimRegister?
    public var writeRegister: (VimRegister) -> Void
    /// Lines in the visible page, for `⌃D` / `⌃F`.
    public var pageLines: () -> Int = { 40 }
    public var indentUnit = "  "

    private var stored: VimRegister?
    private var keys: [VimKey] = []
    private var cmdline: String?
    private var anchor = 0
    private var cursor = 0
    private var goal: Int?
    private var lastFind: (kind: Character, char: Character)?
    private var lastSearch: (pattern: String, ignoreCase: Bool, forward: Bool)?
    private var lastChange: (keys: [VimKey], inserted: String?)?
    private var pendingChange: [VimKey]?
    private var insertStart = 0
    private var insertBase = 0
    private var replaying = false

    public init() {
        readRegister = { nil }
        writeRegister = { _ in }
        readRegister = { [unowned self] in stored }
        writeRegister = { [unowned self] in stored = $0 }
    }

    /// Keys typed so far for an unfinished command, or the `/` `:` command line.
    public var pending: String {
        if let cmdline { return cmdline }
        return keys.map(Self.label).joined()
    }

    /// Drops any half-typed command and returns to `mode`.
    public func reset(to mode: Mode = .normal) {
        self.mode = mode
        keys.removeAll()
        cmdline = nil
        pendingChange = nil
        goal = nil
    }

    /// The editor's selection changed by other means (mouse, find bar): a
    /// selection drag becomes visual mode, a click leaves it.
    public func selectionChanged(to selection: NSRange, in text: String) {
        guard mode != .insert else { return }
        keys.removeAll()
        if selection.length > 0 {
            let b = Buf(text as NSString)
            if mode == .normal { mode = .visual }
            anchor = selection.location
            cursor = b.prev(NSMaxRange(selection))
        } else if mode != .normal {
            mode = .normal
        }
    }

    /// Where the block cursor sits for a caret at `offset` in normal mode:
    /// never past the last character of a line.
    public func normalCursor(for offset: Int, in text: String) -> Int {
        let b = Buf(text as NSString)
        return mode == .normal ? b.clampNormal(offset) : b.charStart(min(cursor, b.n))
    }

    public func handle(_ key: VimKey, text: String, selection: NSRange) -> VimResult {
        let s = text as NSString
        if mode == .insert { return handleInsert(key, s, selection) }
        if cmdline != nil { return handleCmdline(key, s, selection) }
        return handleCommand(key, s, selection)
    }

    // MARK: Insert mode

    private func handleInsert(_ key: VimKey, _ s: NSString, _ sel: NSRange) -> VimResult {
        guard Self.isEscape(key) else { return .passThrough }
        let b = Buf(s)
        let caret = sel.location
        if let change = pendingChange, !replaying {
            var inserted: String?
            if caret >= insertStart, b.n - insertBase == caret - insertStart {
                inserted = s.substring(with: NSRange(location: insertStart, length: caret - insertStart))
            }
            lastChange = (change, inserted)
        }
        pendingChange = nil
        mode = .normal
        let st = b.start(b.line(min(caret, b.n)))
        return VimResult(selection: NSRange(location: caret > st ? b.prev(caret) : caret, length: 0))
    }

    private func enterInsert(at caret: Int, newLength: Int, keys: [VimKey]) {
        mode = .insert
        insertStart = caret
        insertBase = newLength
        pendingChange = replaying ? nil : keys
    }

    // MARK: Command line (/ ? :)

    private func handleCmdline(_ key: VimKey, _ s: NSString, _ sel: NSRange) -> VimResult {
        guard var line = cmdline else { return .passThrough }
        switch key {
        case .escape, .ctrl("["), .ctrl("c"):
            cmdline = nil
            return VimResult()
        case .backspace:
            line.removeLast()
            cmdline = line.isEmpty ? nil : line
            return VimResult()
        case .char(let c):
            cmdline = line + String(c)
            return VimResult()
        case .enter:
            cmdline = nil
            return runCmdline(line, Buf(s), sel)
        default:
            return VimResult()
        }
    }

    private func runCmdline(_ line: String, _ b: Buf, _ sel: NSRange) -> VimResult {
        let head = line.first!
        let body = String(line.dropFirst())
        if head == "/" || head == "?" {
            if !body.isEmpty {
                lastSearch = (NSRegularExpression.escapedPattern(for: body), body == body.lowercased(), head == "/")
            } else if let last = lastSearch {
                lastSearch = (last.pattern, last.ignoreCase, head == "/")
            }
            return moveTo(.search(reverse: false), count: nil, b, sel)
        }
        let cmd = body.trimmingCharacters(in: .whitespaces)
        if let n = Int(cmd) {
            let l = min(max(n, 1), b.lineCount) - 1
            return place(b.firstNonBlank(l), b)
        }
        switch cmd {
        case "w", "wa", "x", "wq", "update": return VimResult(effects: [.save])
        case "noh", "nohlsearch", "": return VimResult()
        default: return .beep
        }
    }

    // MARK: Normal & visual mode

    private func handleCommand(_ key: VimKey, _ s: NSString, _ sel: NSRange) -> VimResult {
        let b = Buf(s)
        if Self.isEscape(key) {
            keys.removeAll()
            if mode != .normal {
                mode = .normal
                return VimResult(selection: NSRange(location: b.clampNormal(cursor), length: 0))
            }
            return VimResult()
        }
        keys.append(key)
        switch parse() {
        case .incomplete:
            return VimResult()
        case .invalid:
            keys.removeAll()
            return .beep
        case .done(let cmd):
            let commandKeys = keys
            keys.removeAll()
            return execute(cmd, commandKeys, b, sel)
        }
    }

    // MARK: Parsing

    enum Op { case delete, change, yank, indent, outdent, lower, upper, toggleCase }

    enum Motion {
        case left, right, up, down
        case word(big: Bool), wordBack(big: Bool), wordEnd(big: Bool), wordEndBack(big: Bool)
        case lineStart, firstNonBlank, lineEnd, currentLine, nextLine, prevLine
        case lastLine, firstLine, paragraph(forward: Bool), matchPair
        case find(kind: Character, char: Character), repeatFind(reverse: Bool)
        case search(reverse: Bool), scroll(lines: Int, forward: Bool)
    }

    enum Target {
        case motion(Motion)
        case object(inner: Bool, Character)
    }

    enum Simple {
        case put(before: Bool), join, replace(Character), tildeCase, undo, redo, dot
        case insert(Character), visual(line: Bool), cmdline(Character), star(forward: Bool)
        case swapEnds
    }

    enum Command {
        case move(Motion, Int?)
        case op(Op, Target, Int?)
        case opLines(Op, Int)
        case visualOp(Op, linewise: Bool)
        case visualObject(inner: Bool, Character)
        case simple(Simple, Int?)
    }

    enum Parse {
        case incomplete, invalid
        case done(Command)
    }

    private enum MotionParse { case incomplete, invalid, ok(Motion) }

    private func char(_ i: Int) -> Character? {
        guard i < keys.count, case .char(let c) = keys[i] else { return nil }
        return c
    }

    private func parseCount(_ i: inout Int) -> Int? {
        var value: Int?
        while let c = char(i), let d = c.wholeNumberValue, c.isASCII, d > 0 || value != nil {
            value = min((value ?? 0) * 10 + d, 99_999)
            i += 1
        }
        return value
    }

    private static func multiply(_ a: Int?, _ b: Int?) -> Int? {
        if a == nil && b == nil { return nil }
        return (a ?? 1) * (b ?? 1)
    }

    private func parse() -> Parse {
        var i = 0
        let count = parseCount(&i)
        guard i < keys.count else { return .incomplete }
        return mode == .normal ? parseNormal(&i, count) : parseVisual(&i, count)
    }

    private func parseOperator(_ i: inout Int) -> (Op, Character)?? {
        guard let c = char(i) else { return .some(nil) }
        switch c {
        case "d": i += 1; return (.delete, "d")
        case "c": i += 1; return (.change, "c")
        case "y": i += 1; return (.yank, "y")
        case ">": i += 1; return (.indent, ">")
        case "<": i += 1; return (.outdent, "<")
        case "g":
            guard i + 1 < keys.count else { return nil }
            switch char(i + 1) {
            case "u": i += 2; return (.lower, "u")
            case "U": i += 2; return (.upper, "U")
            case "~": i += 2; return (.toggleCase, "~")
            default: return .some(nil)
            }
        default: return .some(nil)
        }
    }

    private func parseNormal(_ i: inout Int, _ count: Int?) -> Parse {
        guard let opParse = parseOperator(&i) else { return .incomplete }
        if case let (op, opChar)? = opParse {
            let count2 = parseCount(&i)
            let total = Self.multiply(count, count2)
            guard i < keys.count else { return .incomplete }
            // Doubled operator (dd, cc, yy, >>, guu, gUgU …): whole lines.
            if char(i) == opChar {
                return i + 1 == keys.count ? .done(.opLines(op, total ?? 1)) : .invalid
            }
            if [.lower, .upper, .toggleCase].contains(op), char(i) == "g" {
                guard i + 1 < keys.count else { return .incomplete }
                return char(i + 1) == opChar ? .done(.opLines(op, total ?? 1)) : .invalid
            }
            if let c = char(i), c == "i" || c == "a" {
                guard i + 1 < keys.count else { return .incomplete }
                guard let obj = char(i + 1), Self.objectKeys.contains(obj) else { return .invalid }
                return .done(.op(op, .object(inner: c == "i", obj), total))
            }
            switch parseMotion(&i) {
            case .incomplete: return .incomplete
            case .invalid: return .invalid
            case .ok(let m): return i == keys.count ? .done(.op(op, .motion(m), total)) : .invalid
            }
        }

        let key = keys[i]
        if key == .ctrl("r") { return .done(.simple(.redo, count)) }
        if let c = char(i) {
            switch c {
            case "x": return .done(.op(.delete, .motion(.right), count))
            case "X": return .done(.op(.delete, .motion(.left), count))
            case "s": return .done(.op(.change, .motion(.right), count))
            case "S": return .done(.opLines(.change, count ?? 1))
            case "D": return .done(.op(.delete, .motion(.lineEnd), count))
            case "C": return .done(.op(.change, .motion(.lineEnd), count))
            case "Y": return .done(.opLines(.yank, count ?? 1))
            case "p", "P": return .done(.simple(.put(before: c == "P"), count))
            case "J": return .done(.simple(.join, count))
            case "~": return .done(.simple(.tildeCase, count))
            case "u": return .done(.simple(.undo, count))
            case ".": return .done(.simple(.dot, count))
            case "i", "a", "I", "A", "o", "O": return .done(.simple(.insert(c), count))
            case "v", "V": return .done(.simple(.visual(line: c == "V"), count))
            case "/", "?", ":": return .done(.simple(.cmdline(c), count))
            case "*", "#": return .done(.simple(.star(forward: c == "*"), count))
            case "r":
                guard i + 1 < keys.count else { return .incomplete }
                if keys[i + 1] == .enter { return i + 2 == keys.count ? .done(.simple(.replace("\n"), count)) : .invalid }
                guard let r = char(i + 1) else { return .invalid }
                return .done(.simple(.replace(r), count))
            default: break
            }
        }
        switch parseMotion(&i) {
        case .incomplete: return .incomplete
        case .invalid: return .invalid
        case .ok(let m): return i == keys.count ? .done(.move(m, count)) : .invalid
        }
    }

    private func parseVisual(_ i: inout Int, _ count: Int?) -> Parse {
        if let c = char(i) {
            switch c {
            case "d", "x": return .done(.visualOp(.delete, linewise: false))
            case "X", "D": return .done(.visualOp(.delete, linewise: true))
            case "c", "s": return .done(.visualOp(.change, linewise: false))
            case "C", "S", "R": return .done(.visualOp(.change, linewise: true))
            case "y": return .done(.visualOp(.yank, linewise: false))
            case "Y": return .done(.visualOp(.yank, linewise: true))
            case ">": return .done(.visualOp(.indent, linewise: true))
            case "<": return .done(.visualOp(.outdent, linewise: true))
            case "u": return .done(.visualOp(.lower, linewise: false))
            case "U": return .done(.visualOp(.upper, linewise: false))
            case "~": return .done(.visualOp(.toggleCase, linewise: false))
            case "J": return .done(.simple(.join, count))
            case "p", "P": return .done(.simple(.put(before: c == "P"), count))
            case "o", "O": return .done(.simple(.swapEnds, count))
            case "v", "V": return .done(.simple(.visual(line: c == "V"), count))
            case "/", "?": return .done(.simple(.cmdline(c), count))
            case "i", "a":
                guard i + 1 < keys.count else { return .incomplete }
                guard let obj = char(i + 1), Self.objectKeys.contains(obj) else { return .invalid }
                return .done(.visualObject(inner: c == "i", obj))
            default: break
            }
        }
        switch parseMotion(&i) {
        case .incomplete: return .incomplete
        case .invalid: return .invalid
        case .ok(let m): return i == keys.count ? .done(.move(m, count)) : .invalid
        }
    }

    private static let objectKeys: Set<Character> = ["w", "W", "\"", "'", "`", "(", ")", "b", "[", "]", "{", "}", "B", "<", ">"]

    private func parseMotion(_ i: inout Int) -> MotionParse {
        let key = keys[i]
        i += 1
        switch key {
        case .left, .backspace, .ctrl("h"): return .ok(.left)
        case .right: return .ok(.right)
        case .up, .ctrl("p"): return .ok(.up)
        case .down, .ctrl("n"), .ctrl("j"): return .ok(.down)
        case .enter: return .ok(.nextLine)
        case .ctrl("d"): return .ok(.scroll(lines: max(1, pageLines() / 2), forward: true))
        case .ctrl("u"): return .ok(.scroll(lines: max(1, pageLines() / 2), forward: false))
        case .ctrl("f"): return .ok(.scroll(lines: max(1, pageLines() - 2), forward: true))
        case .ctrl("b"): return .ok(.scroll(lines: max(1, pageLines() - 2), forward: false))
        case .char(let c):
            switch c {
            case "h": return .ok(.left)
            case "l", " ": return .ok(.right)
            case "j": return .ok(.down)
            case "k": return .ok(.up)
            case "w", "W": return .ok(.word(big: c == "W"))
            case "b", "B": return .ok(.wordBack(big: c == "B"))
            case "e", "E": return .ok(.wordEnd(big: c == "E"))
            case "0": return .ok(.lineStart)
            case "^": return .ok(.firstNonBlank)
            case "$": return .ok(.lineEnd)
            case "_": return .ok(.currentLine)
            case "+": return .ok(.nextLine)
            case "-": return .ok(.prevLine)
            case "G": return .ok(.lastLine)
            case "{", "}": return .ok(.paragraph(forward: c == "}"))
            case "%": return .ok(.matchPair)
            case "n", "N": return .ok(.search(reverse: c == "N"))
            case ";", ",": return .ok(.repeatFind(reverse: c == ","))
            case "f", "F", "t", "T":
                guard i < keys.count else { return .incomplete }
                guard let target = char(i) else { return .invalid }
                i += 1
                return .ok(.find(kind: c, char: target))
            case "g":
                guard i < keys.count else { return .incomplete }
                let next = char(i)
                i += 1
                switch next {
                case "g": return .ok(.firstLine)
                case "e", "E": return .ok(.wordEndBack(big: next == "E"))
                default: return .invalid
                }
            default: return .invalid
            }
        default: return .invalid
        }
    }

    // MARK: Execution

    private func execute(_ cmd: Command, _ keys: [VimKey], _ b: Buf, _ sel: NSRange) -> VimResult {
        let pos = mode == .normal ? b.clampNormal(sel.location) : b.charStart(min(cursor, b.n))
        if case .move = cmd {} else { goal = nil }
        switch cmd {
        case .move(let m, let count):
            return moveTo(m, count: count, b, NSRange(location: pos, length: 0))

        case .op(let op, let target, let count):
            guard let span = span(for: target, op: op, count: count, pos, b) else { return .beep }
            return apply(op, span, pos, b, keys)

        case .opLines(let op, let count):
            let l = b.line(pos)
            return apply(op, Span(lines: l, min(l + count - 1, b.lineCount - 1), b), pos, b, keys)

        case .visualOp(let op, let forceLines):
            let span: Span
            if mode == .visualLine || forceLines {
                span = Span(lines: b.line(min(anchor, cursor)), b.line(max(anchor, cursor)), b)
            } else {
                span = Span(range: visualRange(b), linewise: false)
            }
            mode = .normal
            return apply(op, span, span.range.location, b, keys, fromVisual: true)

        case .visualObject(let inner, let obj):
            guard let r = textObject(inner: inner, obj, pos, b), r.length > 0 else { return .beep }
            if mode == .visualLine { mode = .visual }
            anchor = r.location
            cursor = b.prev(NSMaxRange(r))
            return VimResult(selection: visualRange(b))

        case .simple(let simple, let count):
            return run(simple, count, pos, b, sel, keys)
        }
    }

    /// Moves the caret (normal) or the selection's moving end (visual).
    private func moveTo(_ m: Motion, count: Int?, _ b: Buf, _ sel: NSRange) -> VimResult {
        let pos = mode == .normal ? b.clampNormal(sel.location) : b.charStart(min(cursor, b.n))
        let keepGoal: Bool
        switch m {
        case .up, .down, .scroll: keepGoal = true
        default: keepGoal = false
        }
        if !keepGoal { goal = nil }
        guard case let (t, _)? = evaluate(m, count, pos, b, forOperator: false) else { return .beep }
        if case .lineEnd = m { goal = Int.max }
        if mode == .normal { return place(t, b) }
        cursor = b.clampNormal(t)
        return VimResult(selection: visualRange(b))
    }

    private func place(_ offset: Int, _ b: Buf) -> VimResult {
        if mode != .normal {
            cursor = b.clampNormal(offset)
            return VimResult(selection: visualRange(b))
        }
        return VimResult(selection: NSRange(location: b.clampNormal(offset), length: 0))
    }

    private func visualRange(_ b: Buf) -> NSRange {
        if mode == .visualLine {
            let l0 = b.line(min(anchor, cursor)), l1 = b.line(max(anchor, cursor))
            return NSRange(location: b.start(l0), length: b.endIncl(l1) - b.start(l0))
        }
        let lo = min(anchor, cursor, b.n), hi = min(max(anchor, cursor), b.n)
        return NSRange(location: lo, length: b.next(hi) - lo)
    }

    struct Span {
        var range: NSRange
        var linewise: Bool
        var lines: ClosedRange<Int> = 0...0

        init(range: NSRange, linewise: Bool) {
            self.range = range
            self.linewise = linewise
        }

        init(lines l0: Int, _ l1: Int, _ b: Buf) {
            range = NSRange(location: b.start(l0), length: b.endIncl(l1) - b.start(l0))
            linewise = true
            lines = l0...l1
        }
    }

    private func span(for target: Target, op: Op, count: Int?, _ pos: Int, _ b: Buf) -> Span? {
        switch target {
        case .object(let inner, let obj):
            guard let r = textObject(inner: inner, obj, pos, b) else { return nil }
            return Span(range: r, linewise: false)
        case .motion(let m):
            goal = nil
            // `cw` on a word changes to the end of the word, not up to the next.
            if op == .change, case .word(let big) = m, pos < b.n, b.cls(pos, big: big) != 0 {
                var t = pos
                let c = b.cls(pos, big: big)
                while t + 1 < b.n, b.cls(t + 1, big: big) == c { t += 1 }
                for _ in 1..<max(1, count ?? 1) { t = wordEnd(t, big, b) }
                return Span(range: NSRange(location: pos, length: b.next(b.charStart(t)) - pos), linewise: false)
            }
            guard case let (t, kind)? = evaluate(m, count, pos, b, forOperator: true) else { return nil }
            switch kind {
            case .linewise:
                return Span(lines: b.line(min(pos, t)), b.line(max(pos, t)), b)
            case .inclusive:
                let lo = min(pos, t), hi = max(pos, t)
                return Span(range: NSRange(location: lo, length: b.next(hi) - lo), linewise: false)
            case .exclusive:
                let lo = min(pos, t), hi = max(pos, t)
                return Span(range: NSRange(location: lo, length: hi - lo), linewise: false)
            }
        }
    }

    private func apply(_ op: Op, _ span: Span, _ pos: Int, _ b: Buf, _ keys: [VimKey],
                       fromVisual: Bool = false) -> VimResult {
        let s = b.s
        var range = span.range
        let record = { [self] in if !replaying && !fromVisual { lastChange = (keys, nil) } }

        switch op {
        case .yank:
            var text = s.substring(with: range)
            if span.linewise && !text.hasSuffix("\n") { text += "\n" }
            writeRegister(VimRegister(text: text, linewise: span.linewise))
            let caret: Int
            if fromVisual || !span.linewise {
                caret = min(pos, range.location)
            } else {
                caret = b.line(pos) == span.lines.lowerBound ? pos : b.firstNonBlank(span.lines.lowerBound)
            }
            return VimResult(selection: NSRange(location: b.clampNormal(caret), length: 0))

        case .delete:
            var text = s.substring(with: range)
            if span.linewise {
                if !text.hasSuffix("\n") { text += "\n" }
                // Deleting the last line: take the newline before it instead.
                if NSMaxRange(range) == b.n, range.location > 0, range.length == 0 || b.u[b.n - 1] != 10 {
                    range = NSRange(location: range.location - 1, length: range.length + 1)
                }
            }
            if range.length == 0 && !span.linewise { return VimResult(selection: NSRange(location: pos, length: 0)) }
            writeRegister(VimRegister(text: text, linewise: span.linewise))
            let edit = Edit.delete(range)
            let after = Buf(([edit].apply(to: s as String)) as NSString)
            var at = min(range.location, after.n)
            // Don't land on the phantom empty line after a trailing newline.
            if span.linewise, at == after.n, at > 0 { at = after.start(after.line(at - 1)) }
            let caret = span.linewise ? after.firstNonBlank(after.line(at)) : at
            record()
            return VimResult(edits: [edit], selection: NSRange(location: after.clampNormal(caret), length: 0),
                             actionName: "Delete")

        case .change:
            var text = s.substring(with: range)
            let edit: Edit
            let caret: Int
            if span.linewise {
                if !text.hasSuffix("\n") { text += "\n" }
                let l0 = span.lines.lowerBound
                let indentEnd = b.firstNonBlank(l0)
                let indent = s.substring(with: NSRange(location: b.start(l0), length: indentEnd - b.start(l0)))
                range = NSRange(location: b.start(l0), length: b.end(span.lines.upperBound) - b.start(l0))
                edit = Edit(range: range, insert: indent)
                caret = range.location + (indent as NSString).length
            } else {
                edit = Edit.delete(range)
                caret = range.location
            }
            if range.length > 0 { writeRegister(VimRegister(text: text, linewise: span.linewise)) }
            let newLength = b.n - range.length + (edit.insert as NSString).length
            enterInsert(at: caret, newLength: newLength, keys: fromVisual ? [] : keys)
            if fromVisual { pendingChange = nil }
            return VimResult(edits: range.length > 0 || !edit.insert.isEmpty ? [edit] : [],
                             selection: NSRange(location: caret, length: 0), actionName: "Change")

        case .indent, .outdent:
            let lines = span.linewise ? span.lines : b.line(range.location)...b.line(max(range.location, NSMaxRange(range) - 1))
            var edits: [Edit] = []
            for l in lines {
                let st = b.start(l), e = b.end(l)
                if op == .indent {
                    if e > st { edits.append(Edit(at: st, insert: indentUnit)) }
                } else {
                    var i = st
                    if i < e, b.u[i] == 9 {
                        i += 1
                    } else {
                        while i < e, i - st < (indentUnit as NSString).length, b.u[i] == 32 { i += 1 }
                    }
                    if i > st { edits.append(.delete(NSRange(location: st, length: i - st))) }
                }
            }
            let after = Buf((edits.apply(to: s as String)) as NSString)
            record()
            return VimResult(edits: edits, selection: NSRange(location: after.firstNonBlank(lines.lowerBound), length: 0),
                             actionName: op == .indent ? "Indent" : "Outdent")

        case .lower, .upper, .toggleCase:
            if span.linewise { range = NSRange(location: range.location, length: max(0, b.end(span.lines.upperBound) - range.location)) }
            let text = s.substring(with: range)
            let changed: String
            switch op {
            case .lower: changed = text.lowercased()
            case .upper: changed = text.uppercased()
            default: changed = Self.toggled(text)
            }
            record()
            let edits = changed == text ? [] : [Edit(range: range, insert: changed)]
            let after = Buf((edits.apply(to: s as String)) as NSString)
            return VimResult(edits: edits, selection: NSRange(location: after.clampNormal(range.location), length: 0),
                             actionName: "Change Case")
        }
    }

    private func run(_ simple: Simple, _ count: Int?, _ pos: Int, _ b: Buf, _ sel: NSRange, _ keys: [VimKey]) -> VimResult {
        let s = b.s
        let n = max(1, count ?? 1)
        let record = { [self] in if !replaying && mode == .normal { lastChange = (keys, nil) } }

        switch simple {
        case .undo:
            return VimResult(effects: Array(repeating: .undo, count: n))
        case .redo:
            return VimResult(effects: Array(repeating: .redo, count: n))
        case .dot:
            return repeatLastChange(count, s, sel)

        case .insert(let c):
            let l = b.line(pos), st = b.start(l), e = b.end(l)
            var caret = pos
            var edits: [Edit] = []
            let indent = s.substring(with: NSRange(location: st, length: b.firstNonBlank(l) - st))
            switch c {
            case "a": caret = e > st ? b.next(pos) : pos
            case "I": caret = b.firstNonBlank(l)
            case "A": caret = e
            case "o":
                edits = [Edit(at: e, insert: "\n" + indent)]
                caret = e + 1 + (indent as NSString).length
            case "O":
                edits = [Edit(at: st, insert: indent + "\n")]
                caret = st + (indent as NSString).length
            default: break
            }
            let newLength = b.n + edits.reduce(0) { $0 + ($1.insert as NSString).length }
            enterInsert(at: caret, newLength: newLength, keys: keys)
            return VimResult(edits: edits, selection: NSRange(location: caret, length: 0), actionName: "Insert Line")

        case .visual(let line):
            let target: Mode = line ? .visualLine : .visual
            if mode == target {
                mode = .normal
                return VimResult(selection: NSRange(location: b.clampNormal(cursor), length: 0))
            }
            if mode == .normal { anchor = pos; cursor = pos }
            mode = target
            return VimResult(selection: visualRange(b))

        case .swapEnds:
            swap(&anchor, &cursor)
            return VimResult(selection: visualRange(b))

        case .cmdline(let c):
            cmdline = String(c)
            return VimResult()

        case .star(let forward):
            guard pos < b.n, b.cls(pos, big: false) == 1 else { return .beep }
            var lo = pos, hi = pos
            while lo > 0, b.cls(lo - 1, big: false) == 1 { lo -= 1 }
            while hi < b.n, b.cls(hi, big: false) == 1 { hi += 1 }
            let word = s.substring(with: NSRange(location: lo, length: hi - lo))
            lastSearch = ("\\b" + NSRegularExpression.escapedPattern(for: word) + "\\b", false, forward)
            return moveTo(.search(reverse: false), count: count, b, NSRange(location: lo, length: 0))

        case .replace(let c):
            let e = b.end(b.line(pos))
            var end = pos
            for _ in 0..<n {
                guard end < e else { return .beep }
                end = b.next(end)
            }
            let range = NSRange(location: pos, length: end - pos)
            if c == "\n" {
                record()
                return VimResult(edits: [Edit(range: range, insert: "\n")], selection: NSRange(location: pos + 1, length: 0),
                                 actionName: "Replace")
            }
            let text = String(repeating: String(c), count: n)
            record()
            let last = pos + (text as NSString).length - (String(c) as NSString).length
            return VimResult(edits: [Edit(range: range, insert: text)], selection: NSRange(location: last, length: 0),
                             actionName: "Replace")

        case .tildeCase:
            let e = b.end(b.line(pos))
            guard pos < e else { return .beep }
            var end = pos
            for _ in 0..<n where end < e { end = b.next(end) }
            let range = NSRange(location: pos, length: end - pos)
            let text = s.substring(with: range)
            let changed = Self.toggled(text)
            record()
            let after = Buf(([Edit(range: range, insert: changed)].apply(to: s as String)) as NSString)
            let caret = min(pos + (changed as NSString).length, after.end(after.line(pos)))
            return VimResult(edits: changed == text ? [] : [Edit(range: range, insert: changed)],
                             selection: NSRange(location: after.clampNormal(caret), length: 0), actionName: "Change Case")

        case .join:
            let fromNormal = mode == .normal
            let first: Int, joins: Int
            if mode == .normal {
                first = b.line(pos)
                joins = max(1, n - 1)
            } else {
                first = b.line(min(anchor, cursor))
                joins = max(1, b.line(max(anchor, cursor)) - first)
                mode = .normal
            }
            guard first + 1 < b.lineCount else { return .beep }
            let text = NSMutableString(string: s)
            var caret = pos
            for _ in 0..<min(joins, b.lineCount - 1 - first) {
                let cur = Buf(text)
                let e = cur.end(first)
                var next = e + 1
                let nextEnd = cur.end(first + 1)
                while next < nextEnd, cur.u[next] == 32 || cur.u[next] == 9 { next += 1 }
                var trimmed = e
                while trimmed > cur.start(first), cur.u[trimmed - 1] == 32 || cur.u[trimmed - 1] == 9 { trimmed -= 1 }
                let lineEmpty = trimmed == cur.start(first)
                let joinsNothing = next == nextEnd
                let startsWithParen = next < nextEnd && cur.u[next] == 41
                let glue = lineEmpty || joinsNothing || startsWithParen ? "" : " "
                text.replaceCharacters(in: NSRange(location: trimmed, length: next - trimmed), with: glue)
                caret = glue.isEmpty ? max(cur.start(first), trimmed - (lineEmpty ? 0 : 1)) : trimmed
                if lineEmpty { caret = cur.start(first) }
            }
            if fromNormal { record() }
            guard let edit = Self.diff(s, text) else { return VimResult() }
            let after = Buf(text)
            return VimResult(edits: [edit], selection: NSRange(location: after.clampNormal(caret), length: 0), actionName: "Join Lines")

        case .put(let before):
            guard let reg = readRegister(), !reg.text.isEmpty else { return .beep }
            if mode != .normal {
                let range = mode == .visualLine
                    ? Span(lines: b.line(min(anchor, cursor)), b.line(max(anchor, cursor)), b).range
                    : visualRange(b)
                let wasLines = mode == .visualLine
                mode = .normal
                var text = String(repeating: reg.text, count: n)
                if reg.linewise && !wasLines { text = "\n" + text }
                if !reg.linewise && wasLines { text += "\n" }
                let edit = Edit(range: range, insert: text)
                let after = Buf(([edit].apply(to: s as String)) as NSString)
                return VimResult(edits: [edit], selection: NSRange(location: after.clampNormal(range.location), length: 0),
                                 actionName: "Paste")
            }
            record()
            if reg.linewise {
                var text = reg.text
                if !text.hasSuffix("\n") { text += "\n" }
                text = String(repeating: text, count: n)
                let l = b.line(pos)
                let at: Int, insert: String, lineStart: Int
                if before {
                    at = b.start(l); insert = text; lineStart = at
                } else if b.end(l) < b.n {
                    at = b.end(l) + 1; insert = text; lineStart = at
                } else {
                    at = b.n; insert = "\n" + text.dropLast(); lineStart = at + 1
                }
                let edit = Edit(at: at, insert: insert)
                let after = Buf(([edit].apply(to: s as String)) as NSString)
                return VimResult(edits: [edit], selection: NSRange(location: after.firstNonBlank(after.line(lineStart)), length: 0),
                                 actionName: "Paste")
            }
            let text = String(repeating: reg.text, count: n)
            let at = before || b.end(b.line(pos)) == b.start(b.line(pos)) ? pos : b.next(pos)
            let edit = Edit(at: at, insert: text)
            let after = Buf(([edit].apply(to: s as String)) as NSString)
            let end = at + (text as NSString).length
            return VimResult(edits: [edit], selection: NSRange(location: after.clampNormal(after.prev(end)), length: 0),
                             actionName: "Paste")
        }
    }

    // MARK: Dot repeat

    private func repeatLastChange(_ count: Int?, _ s: NSString, _ sel: NSRange) -> VimResult {
        guard var change = lastChange else { return .beep }
        if let count {
            var i = 0
            while i < change.keys.count, case .char(let c) = change.keys[i], c.isASCII, c.isNumber, i > 0 || c != "0" { i += 1 }
            change.keys = String(count).map { VimKey.char($0) } + change.keys.dropFirst(i)
        }
        replaying = true
        defer { replaying = false }
        let text = NSMutableString(string: s)
        var selection = NSRange(location: sel.location, length: 0)
        var effects: [VimEffect] = []
        for key in change.keys {
            let r = handle(key, text: text as String, selection: selection)
            for edit in r.edits.sorted(by: { $0.range.location > $1.range.location }) {
                text.replaceCharacters(in: edit.range, with: edit.insert)
            }
            if let next = r.selection { selection = next }
            effects += r.effects.filter { $0 == .beep }
        }
        if mode == .insert {
            if let inserted = change.inserted {
                text.replaceCharacters(in: NSRange(location: selection.location, length: 0), with: inserted)
                selection = NSRange(location: selection.location + (inserted as NSString).length, length: 0)
            }
            if let next = handle(.escape, text: text as String, selection: selection).selection { selection = next }
        }
        lastChange = (change.keys, change.inserted)
        let edits = Self.diff(s, text).map { [$0] } ?? []
        return VimResult(edits: edits, selection: selection, effects: effects, actionName: "Repeat")
    }

    /// The single edit turning `a` into `b`: their differing middle.
    static func diff(_ a: NSString, _ b: NSString) -> Edit? {
        if a.isEqual(to: b as String) { return nil }
        let la = a.length, lb = b.length
        var p = 0
        while p < la, p < lb, a.character(at: p) == b.character(at: p) { p += 1 }
        var q = 0
        while q < la - p, q < lb - p, a.character(at: la - 1 - q) == b.character(at: lb - 1 - q) { q += 1 }
        return Edit(range: NSRange(location: p, length: la - p - q),
                    insert: b.substring(with: NSRange(location: p, length: lb - p - q)))
    }

    // MARK: Motions

    enum Kind { case exclusive, inclusive, linewise }

    private func evaluate(_ m: Motion, _ count: Int?, _ pos: Int, _ b: Buf, forOperator: Bool) -> (Int, Kind)? {
        let n = max(1, count ?? 1)
        let l = b.line(pos)
        let last = b.lineCount - 1
        switch m {
        case .left:
            let st = b.start(l)
            guard pos > st else { return nil }
            var t = pos
            for _ in 0..<n where t > st { t = b.prev(t) }
            return (t, .exclusive)
        case .right:
            let e = b.end(l)
            var t = pos
            for _ in 0..<n where t < e { t = b.next(t) }
            return (t, .exclusive)
        case .up, .down:
            let tl = m.isDown ? min(l + n, last) : max(l - n, 0)
            guard tl != l else { return nil }
            let col = goal ?? b.column(pos)
            goal = col
            return (b.offset(line: tl, column: col), .linewise)
        case .scroll(let lines, let forward):
            let tl = forward ? min(l + lines * n, last) : max(l - lines * n, 0)
            guard tl != l else { return nil }
            let col = goal ?? b.column(pos)
            goal = col
            return (b.offset(line: tl, column: col), .linewise)
        case .lineStart:
            return (b.start(l), .exclusive)
        case .firstNonBlank:
            return (b.firstNonBlank(l), .exclusive)
        case .lineEnd:
            return (b.end(min(l + n - 1, last)), .exclusive)
        case .currentLine:
            return (b.firstNonBlank(min(l + n - 1, last)), .linewise)
        case .nextLine:
            guard l + n <= last else { return nil }
            return (b.firstNonBlank(l + n), .linewise)
        case .prevLine:
            guard l - n >= 0 else { return nil }
            return (b.firstNonBlank(l - n), .linewise)
        case .lastLine:
            let tl = count.map { min(max($0, 1), b.lineCount) - 1 } ?? last
            return (b.firstNonBlank(tl), .linewise)
        case .firstLine:
            let tl = count.map { min(max($0, 1), b.lineCount) - 1 } ?? 0
            return (b.firstNonBlank(tl), .linewise)
        case .word(let big):
            var t = pos
            for k in 0..<n {
                let from = t
                t = nextWordStart(t, big, b)
                // `dw` on a line's last word stops at the line end.
                if forOperator, k == n - 1, b.line(t) > b.line(from), t <= b.n {
                    t = max(from, b.end(b.line(from)))
                }
            }
            return (t, .exclusive)
        case .wordBack(let big):
            var t = pos
            for _ in 0..<n { t = prevWordStart(t, big, b) }
            return (t, .exclusive)
        case .wordEnd(let big):
            guard b.n > 0 else { return nil }
            var t = pos
            for _ in 0..<n { t = wordEnd(t, big, b) }
            return (t, .inclusive)
        case .wordEndBack(let big):
            var t = pos
            for _ in 0..<n { t = wordEndBack(t, big, b) }
            return (t, .inclusive)
        case .paragraph(let forward):
            var cur = l
            for _ in 0..<n {
                if forward {
                    var j = cur + 1
                    if b.isBlank(cur) { while j <= last, b.isBlank(j) { j += 1 } }
                    while j <= last, !b.isBlank(j) { j += 1 }
                    cur = min(j, last + 1)
                    if cur > last { return (b.n, .exclusive) }
                } else {
                    var j = cur - 1
                    if b.isBlank(cur) { while j >= 0, b.isBlank(j) { j -= 1 } }
                    while j >= 0, !b.isBlank(j) { j -= 1 }
                    cur = j
                    if cur < 0 { return (0, .exclusive) }
                }
            }
            return (b.start(cur), .exclusive)
        case .matchPair:
            return matchPair(pos, b).map { ($0, .inclusive) }
        case .find(let kind, let char):
            lastFind = (kind, char)
            return find(kind, char, pos, n, repeating: false, b)
        case .repeatFind(let reverse):
            guard let lastFind else { return nil }
            var kind = lastFind.kind
            if reverse {
                switch kind {
                case "f": kind = "F"
                case "F": kind = "f"
                case "t": kind = "T"
                default: kind = "t"
                }
            }
            return find(kind, lastFind.char, pos, n, repeating: true, b)
        case .search(let reverse):
            guard let lastSearch else { return nil }
            let forward = reverse ? !lastSearch.forward : lastSearch.forward
            var t = pos
            for _ in 0..<n {
                guard let next = search(lastSearch.pattern, ignoreCase: lastSearch.ignoreCase, forward: forward, from: t, b) else { return nil }
                t = next
            }
            return (t, .exclusive)
        }
    }

    private func nextWordStart(_ start: Int, _ big: Bool, _ b: Buf) -> Int {
        var i = start
        guard i < b.n else { return b.n }
        let c0 = b.cls(i, big: big)
        if c0 != 0 { while i < b.n, b.cls(i, big: big) == c0 { i += 1 } }
        while i < b.n, b.cls(i, big: big) == 0 {
            if b.u[i] == 10 {
                i += 1
                if i < b.n, b.u[i] == 10 { return i }
                continue
            }
            i += 1
        }
        return i
    }

    private func prevWordStart(_ start: Int, _ big: Bool, _ b: Buf) -> Int {
        guard start > 0 else { return 0 }
        var i = min(start, b.n) - 1
        while i > 0, b.cls(i, big: big) == 0 {
            if b.u[i] == 10, b.u[i - 1] == 10 { return i }
            i -= 1
        }
        let c = b.cls(i, big: big)
        if c == 0 { return i }
        while i > 0, b.cls(i - 1, big: big) == c { i -= 1 }
        return i
    }

    private func wordEnd(_ start: Int, _ big: Bool, _ b: Buf) -> Int {
        var i = start + 1
        while i < b.n, b.cls(i, big: big) == 0 { i += 1 }
        guard i < b.n else { return b.prev(b.n) }
        let c = b.cls(i, big: big)
        while i + 1 < b.n, b.cls(i + 1, big: big) == c { i += 1 }
        return b.charStart(i)
    }

    private func wordEndBack(_ start: Int, _ big: Bool, _ b: Buf) -> Int {
        var i = min(start, b.n - 1)
        guard i > 0 else { return 0 }
        let c0 = b.cls(i, big: big)
        if c0 != 0 {
            while i > 0, b.cls(i, big: big) == c0 { i -= 1 }
            if b.cls(i, big: big) == c0 { return 0 }
        }
        while i > 0, b.cls(i, big: big) == 0 { i -= 1 }
        return b.charStart(i)
    }

    private func find(_ kind: Character, _ char: Character, _ pos: Int, _ count: Int, repeating: Bool, _ b: Buf) -> (Int, Kind)? {
        let l = b.line(pos), st = b.start(l), e = b.end(l)
        let needle = String(char)
        var t = pos
        for k in 0..<count {
            let skip = (kind == "t" || kind == "T") && (k > 0 || repeating)
            if kind == "f" || kind == "t" {
                let from = skip ? b.next(b.next(t)) : b.next(t)
                guard from < e else { return nil }
                let r = b.s.range(of: needle, options: .literal, range: NSRange(location: from, length: e - from))
                guard r.location != NSNotFound else { return nil }
                t = kind == "t" ? b.prev(r.location) : r.location
            } else {
                let to = skip ? b.prev(t) : t
                guard to > st else { return nil }
                let r = b.s.range(of: needle, options: [.literal, .backwards], range: NSRange(location: st, length: to - st))
                guard r.location != NSNotFound else { return nil }
                t = kind == "T" ? NSMaxRange(r) : r.location
            }
        }
        return (t, kind == "f" || kind == "t" ? .inclusive : .exclusive)
    }

    private static let pairs: [unichar: (unichar, Bool)] = [40: (41, true), 41: (40, false), 91: (93, true), 93: (91, false), 123: (125, true), 125: (123, false)]

    private func matchPair(_ pos: Int, _ b: Buf) -> Int? {
        let e = b.end(b.line(pos))
        var i = pos
        while i < e, Self.pairs[b.u[i]] == nil { i += 1 }
        guard i < e, case let (other, forward)? = Self.pairs[b.u[i]] else { return nil }
        let me = b.u[i]
        var depth = 0
        var j = i
        while true {
            j += forward ? 1 : -1
            guard j >= 0, j < b.n else { return nil }
            if b.u[j] == me { depth += 1 }
            if b.u[j] == other {
                if depth == 0 { return j }
                depth -= 1
            }
        }
    }

    private func search(_ pattern: String, ignoreCase: Bool, forward: Bool, from pos: Int, _ b: Buf) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : []) else { return nil }
        let starts = regex.matches(in: b.s as String, range: NSRange(location: 0, length: b.n)).map(\.range.location)
        guard !starts.isEmpty else { return nil }
        if forward { return starts.first { $0 > pos } ?? starts.first }
        return starts.last { $0 < pos } ?? starts.last
    }

    // MARK: Text objects

    private func textObject(inner: Bool, _ obj: Character, _ pos: Int, _ b: Buf) -> NSRange? {
        switch obj {
        case "w", "W": return wordObject(inner: inner, big: obj == "W", pos, b)
        case "\"", "'", "`": return quoteObject(inner: inner, obj, pos, b)
        case "(", ")", "b": return bracketObject(inner: inner, open: 40, close: 41, pos, b)
        case "[", "]": return bracketObject(inner: inner, open: 91, close: 93, pos, b)
        case "{", "}", "B": return bracketObject(inner: inner, open: 123, close: 125, pos, b)
        case "<", ">": return bracketObject(inner: inner, open: 60, close: 62, pos, b)
        default: return nil
        }
    }

    private func wordObject(inner: Bool, big: Bool, _ pos: Int, _ b: Buf) -> NSRange? {
        let l = b.line(pos), st = b.start(l), e = b.end(l)
        guard pos < e else { return nil }
        func isBlank(_ i: Int) -> Bool { b.u[i] == 32 || b.u[i] == 9 }
        func run(from i: Int) -> (Int, Int) {
            let blank = isBlank(i)
            let c = b.cls(i, big: big)
            var lo = i, hi = i + 1
            while lo > st, blank ? isBlank(lo - 1) : (!isBlank(lo - 1) && b.cls(lo - 1, big: big) == c) { lo -= 1 }
            while hi < e, blank ? isBlank(hi) : (!isBlank(hi) && b.cls(hi, big: big) == c) { hi += 1 }
            return (lo, hi)
        }
        var (lo, hi) = run(from: pos)
        if inner { return NSRange(location: lo, length: hi - lo) }
        if isBlank(pos) {
            if hi < e { hi = run(from: hi).1 }
        } else if hi < e, isBlank(hi) {
            hi = run(from: hi).1
        } else {
            while lo > st, isBlank(lo - 1) { lo -= 1 }
        }
        return NSRange(location: lo, length: hi - lo)
    }

    private func quoteObject(inner: Bool, _ q: Character, _ pos: Int, _ b: Buf) -> NSRange? {
        let quote = (String(q) as NSString).character(at: 0)
        let l = b.line(pos), st = b.start(l), e = b.end(l)
        var marks: [Int] = []
        var i = st
        while i < e {
            if b.u[i] == quote, i == st || b.u[i - 1] != 92 { marks.append(i) }
            i += 1
        }
        var pair: (Int, Int)?
        var k = 0
        while k + 1 < marks.count {
            let (a, z) = (marks[k], marks[k + 1])
            if pos >= a && pos <= z { pair = (a, z); break }
            if a > pos && pair == nil { pair = (a, z); break }
            k += 2
        }
        guard case let (a, z)? = pair else { return nil }
        return inner ? NSRange(location: a + 1, length: z - a - 1) : NSRange(location: a, length: z - a + 1)
    }

    private func bracketObject(inner: Bool, open: unichar, close: unichar, _ pos: Int, _ b: Buf) -> NSRange? {
        guard b.n > 0 else { return nil }
        var o: Int?
        let p = min(pos, b.n - 1)
        if b.u[p] == open {
            o = p
        } else {
            var depth = 0
            var i = p - 1
            while i >= 0 {
                if b.u[i] == close { depth += 1 }
                if b.u[i] == open {
                    if depth == 0 { o = i; break }
                    depth -= 1
                }
                i -= 1
            }
        }
        guard let start = o else { return nil }
        var depth = 0
        var j = start + 1
        var c: Int?
        while j < b.n {
            if b.u[j] == open { depth += 1 }
            if b.u[j] == close {
                if depth == 0 { c = j; break }
                depth -= 1
            }
            j += 1
        }
        guard let end = c else { return nil }
        if !inner { return NSRange(location: start, length: end - start + 1) }
        var lo = start + 1, hi = end
        // A block whose brackets sit on their own lines: just the lines inside.
        if lo < hi, b.u[lo] == 10 {
            lo += 1
            var k = hi
            while k > lo, b.u[k - 1] == 32 || b.u[k - 1] == 9 { k -= 1 }
            if k > lo, b.u[k - 1] == 10 { hi = k - 1 }
        }
        return NSRange(location: lo, length: max(0, hi - lo))
    }

    // MARK: Helpers

    private static func isEscape(_ key: VimKey) -> Bool {
        key == .escape || key == .ctrl("[") || key == .ctrl("c")
    }

    private static func toggled(_ text: String) -> String {
        String(text.map { c -> String in
            let s = String(c)
            return s == s.uppercased() ? s.lowercased() : s.uppercased()
        }.joined())
    }

    private static func label(_ key: VimKey) -> String {
        switch key {
        case .char(let c): return String(c)
        case .ctrl(let c): return "^" + String(c).uppercased()
        case .escape: return "⎋"
        case .enter: return "⏎"
        case .backspace: return "⌫"
        case .tab: return "⇥"
        case .left: return "←"
        case .right: return "→"
        case .up: return "↑"
        case .down: return "↓"
        }
    }
}

private extension VimEngine.Motion {
    var isDown: Bool {
        if case .down = self { return true }
        return false
    }
}

/// A snapshot of the text with its line starts, for O(log n) line lookups.
struct Buf {
    let s: NSString
    let n: Int
    let u: [unichar]
    let starts: [Int]

    init(_ s: NSString) {
        self.s = s
        n = s.length
        var u = [unichar](repeating: 0, count: n)
        s.getCharacters(&u, range: NSRange(location: 0, length: n))
        var starts = [0]
        for (i, c) in u.enumerated() where c == 10 { starts.append(i + 1) }
        self.u = u
        self.starts = starts
    }

    var lineCount: Int { starts.count }

    func line(_ i: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= i { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func start(_ l: Int) -> Int { starts[l] }
    /// End of the line's content (its newline, or the text end).
    func end(_ l: Int) -> Int { l + 1 < starts.count ? starts[l + 1] - 1 : n }
    /// End of the line including its newline.
    func endIncl(_ l: Int) -> Int { l + 1 < starts.count ? starts[l + 1] : n }
    func isBlank(_ l: Int) -> Bool { start(l) == end(l) }

    func next(_ i: Int) -> Int { i >= n ? n : NSMaxRange(s.rangeOfComposedCharacterSequence(at: i)) }
    func prev(_ i: Int) -> Int { i <= 0 ? 0 : s.rangeOfComposedCharacterSequence(at: min(i, n) - 1).location }
    func charStart(_ i: Int) -> Int { i >= n ? n : s.rangeOfComposedCharacterSequence(at: i).location }

    func firstNonBlank(_ l: Int) -> Int {
        var i = start(l)
        let e = end(l)
        while i < e, u[i] == 32 || u[i] == 9 { i += 1 }
        return i
    }

    /// Normal mode keeps the cursor on a character, never on a line's newline.
    func clampNormal(_ offset: Int) -> Int {
        let i = max(0, min(offset, n))
        let l = line(i)
        let st = start(l), e = end(l)
        if e == st { return st }
        if i >= e { return prev(e) }
        return charStart(i)
    }

    func column(_ i: Int) -> Int {
        var c = 0
        var j = start(line(i))
        while j < i { j = next(j); c += 1 }
        return c
    }

    func offset(line l: Int, column col: Int) -> Int {
        var j = start(l)
        let e = end(l)
        var c = 0
        while c < col, j < e { j = next(j); c += 1 }
        return j
    }

    /// 0 blank, 1 word character, 2 punctuation. `big` (WORD) has no punctuation class.
    func cls(_ i: Int, big: Bool) -> Int {
        let c = u[i]
        if c == 32 || c == 9 || c == 10 || c == 13 || c == 0x3000 { return 0 }
        if big || c == 95 || (0xD800...0xDFFF).contains(c) { return 1 }
        if let scalar = Unicode.Scalar(c), CharacterSet.alphanumerics.contains(scalar) { return 1 }
        return 2
    }
}
