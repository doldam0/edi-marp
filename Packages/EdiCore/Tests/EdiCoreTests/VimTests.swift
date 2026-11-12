import Testing
import Foundation
@testable import EdiCore

/// Drives a `VimEngine` the way the editor does: applies its edits and
/// selection, and types passed-through keys as an insert-mode text view would.
/// `|` in the text marks the caret.
private final class Vim {
    let engine = VimEngine()
    var text: String
    var selection: NSRange
    var undo: [(String, NSRange)] = []
    var redo: [(String, NSRange)] = []
    var beeps = 0
    var saves = 0

    init(_ marked: String) {
        let caret = (marked as NSString).range(of: "|").location
        text = marked.replacingOccurrences(of: "|", with: "")
        selection = NSRange(location: caret == NSNotFound ? 0 : caret, length: 0)
    }

    var marked: String {
        let ns = NSMutableString(string: text)
        ns.insert("|", at: selection.location)
        return ns as String
    }

    var mode: VimEngine.Mode { engine.mode }

    @discardableResult
    func type(_ input: String) -> Vim {
        for key in Self.keys(input) { press(key) }
        return self
    }

    private func press(_ key: VimKey) {
        let r = engine.handle(key, text: text, selection: selection)
        guard r.handled else { typeInsert(key); return }
        if !r.edits.isEmpty {
            undo.append((text, selection))
            redo.removeAll()
            text = r.edits.apply(to: text)
        }
        if let s = r.selection { selection = s }
        for effect in r.effects {
            switch effect {
            case .beep: beeps += 1
            case .save: saves += 1
            case .undo:
                if let (t, s) = undo.popLast() { redo.append((text, selection)); text = t; selection = s }
            case .redo:
                if let (t, s) = redo.popLast() { undo.append((text, selection)); text = t; selection = s }
            }
        }
    }

    private func typeInsert(_ key: VimKey) {
        let ns = NSMutableString(string: text)
        switch key {
        case .char(let c):
            ns.replaceCharacters(in: selection, with: String(c))
            selection = NSRange(location: selection.location + (String(c) as NSString).length, length: 0)
        case .enter:
            ns.replaceCharacters(in: selection, with: "\n")
            selection = NSRange(location: selection.location + 1, length: 0)
        case .backspace where selection.location > 0:
            ns.deleteCharacters(in: NSRange(location: selection.location - 1, length: 1))
            selection = NSRange(location: selection.location - 1, length: 0)
        default: break
        }
        text = ns as String
    }

    static func keys(_ input: String) -> [VimKey] {
        var keys: [VimKey] = []
        var rest = Substring(input)
        let named: [String: VimKey] = ["<esc>": .escape, "<cr>": .enter, "<bs>": .backspace,
                                       "<c-r>": .ctrl("r"), "<c-d>": .ctrl("d"), "<c-u>": .ctrl("u"),
                                       "<c-c>": .ctrl("c")]
        while let c = rest.first {
            if c == "<", let close = rest.firstIndex(of: ">"), let key = named[String(rest[...close])] {
                keys.append(key)
                rest = rest[rest.index(after: close)...]
            } else {
                keys.append(.char(c))
                rest = rest.dropFirst()
            }
        }
        return keys
    }
}

@Suite struct VimMotions {
    @Test func hjkl() {
        #expect(Vim("a|bc\ndef").type("l").marked == "ab|c\ndef")
        #expect(Vim("a|bc\ndef").type("j").marked == "abc\nd|ef")
        #expect(Vim("abc\nd|ef").type("k").marked == "a|bc\ndef")
        #expect(Vim("abc|").type("h").marked == "a|bc")
        // l stops on the last character in normal mode.
        #expect(Vim("a|bc").type("5l").marked == "ab|c")
    }

    @Test func stickyColumn() {
        #expect(Vim("abcd|ef\nx\nabcdef").type("jj").marked == "abcdef\nx\nabcd|ef")
        #expect(Vim("a|bc\nabcdefgh").type("$j").marked == "abc\nabcdefg|h")
    }

    @Test func words() {
        #expect(Vim("|foo bar.baz").type("w").marked == "foo |bar.baz")
        #expect(Vim("|foo bar.baz").type("ww").marked == "foo bar|.baz")
        #expect(Vim("|foo bar.baz").type("W").marked == "foo |bar.baz")
        #expect(Vim("|foo bar.baz").type("2W").marked == "foo bar.ba|z")
        #expect(Vim("foo bar.ba|z").type("b").marked == "foo bar.|baz")
        #expect(Vim("foo bar.ba|z").type("B").marked == "foo |bar.baz")
        #expect(Vim("|foo bar").type("e").marked == "fo|o bar")
        #expect(Vim("fo|o bar").type("e").marked == "foo ba|r")
        #expect(Vim("foo ba|r").type("ge").marked == "fo|o bar")
        #expect(Vim("|foo\n\nbar").type("w").marked == "foo\n|\nbar")
        #expect(Vim("|한글 단어").type("w").marked == "한글 |단어")
    }

    @Test func lineMotions() {
        #expect(Vim("  ab|c").type("0").marked == "|  abc")
        #expect(Vim("  ab|c").type("^").marked == "  |abc")
        #expect(Vim("|abc").type("$").marked == "ab|c")
        #expect(Vim("a\n  b\nc|").type("gg").marked == "|a\n  b\nc")
        #expect(Vim("|a\n  b\nc").type("G").marked == "a\n  b\n|c")
        #expect(Vim("|a\n  b\nc").type("2G").marked == "a\n  |b\nc")
        #expect(Vim("|a\n  b\nc").type(":2<cr>").marked == "a\n  |b\nc")
    }

    @Test func paragraphsAndPairs() {
        #expect(Vim("|a\nb\n\nc").type("}").marked == "a\nb\n|\nc")
        #expect(Vim("a\nb\n\n|c").type("{").marked == "a\nb\n|\nc")
        #expect(Vim("|f(a, (b))").type("%").marked == "f(a, (b)|)")
        #expect(Vim("f(a, (b)|)").type("%").marked == "f|(a, (b))")
    }

    @Test func findChar() {
        #expect(Vim("|a,b,c").type("f,").marked == "a|,b,c")
        #expect(Vim("|a,b,c").type("f,;").marked == "a,b|,c")
        #expect(Vim("|a,b,c").type("t,").marked == "|a,b,c")
        #expect(Vim("|a,b,c").type("t,;").marked == "a,|b,c")
        #expect(Vim("a,b,|c").type("F,").marked == "a,b|,c")
        #expect(Vim("a,b,|c").type("T,").marked == "a,b,|c")
        #expect(Vim("a,b,|c").type("F,;").marked == "a|,b,c")
        #expect(Vim("a,b,|c").type("F,,").marked == "a,b|,c")
    }

    @Test func search() {
        #expect(Vim("|one two one two").type("/two<cr>").marked == "one |two one two")
        #expect(Vim("|one two one two").type("/two<cr>n").marked == "one two one |two")
        #expect(Vim("|one two one two").type("/two<cr>nn").marked == "one |two one two")
        #expect(Vim("one two one |two").type("?one<cr>").marked == "one two |one two")
        #expect(Vim("|foo food foo").type("*").marked == "foo food |foo")
        #expect(Vim("|Abc abc").type("/abc<cr>").marked == "Abc |abc")
    }
}

@Suite struct VimOperators {
    @Test func deleteWithMotions() {
        #expect(Vim("|foo bar baz").type("dw").marked == "|bar baz")
        #expect(Vim("|foo bar baz").type("d2w").marked == "|baz")
        #expect(Vim("|foo bar baz").type("2dw").marked == "|baz")
        #expect(Vim("foo |bar\nbaz").type("dw").marked == "foo| \nbaz")
        #expect(Vim("foo |bar baz").type("d$").marked == "foo| ")
        #expect(Vim("foo |bar baz").type("D").marked == "foo| ")
        #expect(Vim("foo |bar baz").type("de").marked == "foo | baz")
        #expect(Vim("a|bc").type("x").marked == "a|c")
        #expect(Vim("ab|c").type("x").marked == "a|b")
        #expect(Vim("a|bcd").type("3x").marked == "|a")
        #expect(Vim("ab|c").type("X").marked == "a|c")
        #expect(Vim("|a,b,c").type("dt,").marked == "|,b,c")
        #expect(Vim("|a,b,c").type("df,").marked == "|b,c")
    }

    @Test func deleteLines() {
        #expect(Vim("a\n|b\nc").type("dd").marked == "a\n|c")
        #expect(Vim("a\nb\n|c").type("dd").marked == "a\n|b")
        #expect(Vim("|a\nb\nc").type("2dd").marked == "|c")
        #expect(Vim("|a\nb\nc").type("dj").marked == "|c")
        #expect(Vim("a\nb\n|c").type("dk").marked == "|a")
        #expect(Vim("a\n  |b\nc").type("dd").marked == "a\n|c")
        #expect(Vim("a\nb\n|c\n").type("dd").marked == "a\n|b\n")
        #expect(Vim("|a\nb\nc").type("dG").marked == "|")
    }

    @Test func change() {
        let v = Vim("|foo bar").type("cw")
        #expect(v.mode == .insert)
        #expect(v.type("baz<esc>").marked == "ba|z bar")
        #expect(Vim("foo b|ar").type("ciwqux<esc>").marked == "foo qu|x")
        #expect(Vim("  a|b\nc").type("ccx<esc>").marked == "  |x\nc")
        #expect(Vim("a|bc").type("Cz<esc>").marked == "a|z")
        #expect(Vim("a|bc").type("sz<esc>").marked == "a|zc")
        #expect(Vim("x|\n").type("Sy<esc>").marked == "|y\n")
    }

    @Test func textObjects() {
        #expect(Vim("say \"hi |there\" ok").type("di\"").marked == "say \"|\" ok")
        #expect(Vim("say \"hi |there\" ok").type("da\"").marked == "say | ok")
        #expect(Vim("f(a, |b)").type("di(").marked == "f(|)")
        #expect(Vim("f(a, |b)").type("dab").marked == "|f")
        #expect(Vim("h1 {\n  co|lor: red;\n}").type("di{").marked == "h1 {\n|\n}")
        #expect(Vim("one |two three").type("daw").marked == "one |three")
        #expect(Vim("one two |three").type("daw").marked == "one tw|o")
        #expect(Vim("[a, |b]").type("ci]x<esc>").marked == "[|x]")
    }

    @Test func yankAndPut() {
        #expect(Vim("|a\nb").type("yyp").marked == "a\n|a\nb")
        #expect(Vim("a\n|b").type("yyp").marked == "a\nb\n|b")
        #expect(Vim("a\n|b").type("yyP").marked == "a\n|b\nb")
        #expect(Vim("|foo bar").type("ywP").marked == "foo| foo bar")
        #expect(Vim("|foo bar").type("yw$p").marked == "foo barfoo| ")
        #expect(Vim("|ab").type("xp").marked == "b|a")
        #expect(Vim("|a\nb").type("ddp").marked == "b\n|a")
        #expect(Vim("|a").type("yy3p").marked == "a\n|a\na\na")
    }

    @Test func indentAndCase() {
        #expect(Vim("|a\nb").type(">>").marked == "  |a\nb")
        #expect(Vim("|a\nb").type(">j").marked == "  |a\n  b")
        #expect(Vim("    |a").type("<<").marked == "  |a")
        #expect(Vim("|hello world").type("gUiw").marked == "|HELLO world")
        #expect(Vim("|Hello").type("g~~").marked == "|hELLO")
        #expect(Vim("|abc").type("~~").marked == "AB|c")
    }

    @Test func joinAndReplace() {
        #expect(Vim("|a\n  b\nc").type("J").marked == "a| b\nc")
        #expect(Vim("|a\nb\nc").type("3J").marked == "a b| c")
        #expect(Vim("|abc").type("rx").marked == "|xbc")
        #expect(Vim("|abc").type("2rx").marked == "x|xc")
        #expect(Vim("a|bc").type("r<cr>").marked == "a\n|c")
    }

    @Test func insertCommands() {
        #expect(Vim("a|bc").type("iX<esc>").marked == "a|Xbc")
        #expect(Vim("a|bc").type("aX<esc>").marked == "ab|Xc")
        #expect(Vim("  a|bc").type("IX<esc>").marked == "  |Xabc")
        #expect(Vim("a|bc").type("AX<esc>").marked == "abc|X")
        #expect(Vim("  a|b\nc").type("ox<esc>").marked == "  ab\n  |x\nc")
        #expect(Vim("a\n  |b").type("Ox<esc>").marked == "a\n  |x\n  b")
    }
}

@Suite struct VimModes {
    @Test func visual() {
        let v = Vim("a|bcd").type("vl")
        #expect(v.mode == .visual)
        #expect(v.selection == NSRange(location: 1, length: 2))
        #expect(v.type("d").marked == "a|d")
        #expect(Vim("a|bcd").type("vly$p").marked == "abcdb|c")
        #expect(Vim("a\n|b\nc").type("Vjd").marked == "|a")
        #expect(Vim("|a\nb\nc").type("Vj>").marked == "  |a\n  b\nc")
        #expect(Vim("x |foo y").type("viwU").marked == "x |FOO y")
        #expect(Vim("x |foo y").type("vec").type("z<esc>").marked == "x |z y")
        #expect(Vim("a|bc").type("v<esc>").mode == .normal)
    }

    @Test func undoRedo() {
        let v = Vim("|a b c").type("dwdw")
        #expect(v.marked == "|c")
        #expect(v.type("u").marked == "|b c")
        #expect(v.type("u").marked == "|a b c")
        #expect(v.type("<c-r>").marked == "|b c")
    }

    @Test func dotRepeat() {
        #expect(Vim("|a b c d").type("dw.").marked == "|c d")
        #expect(Vim("|a b c d").type("dw2.").marked == "|d")
        #expect(Vim("|a\nb\nc").type("dd.").marked == "|c")
        #expect(Vim("|foo foo").type("cwbar<esc>w.").marked == "bar ba|r")
        #expect(Vim("|a\nb").type("A;<esc>j.").marked == "a;\nb|;")
        #expect(Vim("|abc").type("x..").marked == "|")
    }

    @Test func pendingAndEscape() {
        let v = Vim("|abc")
        v.type("2d")
        #expect(v.engine.pending == "2d")
        v.type("<esc>")
        #expect(v.engine.pending == "")
        #expect(v.marked == "|abc")
        v.type("/ab")
        #expect(v.engine.pending == "/ab")
        v.type("<esc>")
        #expect(v.engine.pending == "")
    }

    @Test func invalidKeysBeep() {
        let v = Vim("|abc").type("Q")
        #expect(v.beeps == 1)
        #expect(v.marked == "|abc")
    }

    @Test func saveCommand() {
        #expect(Vim("|a").type(":w<cr>").saves == 1)
    }

    @Test func scrollKeepsColumn() {
        let v = Vim("|0\n1\n2\n3\n4\n5")
        v.engine.pageLines = { 4 }
        #expect(v.type("<c-d>").marked == "0\n1\n|2\n3\n4\n5")
        #expect(v.type("<c-u>").marked == "|0\n1\n2\n3\n4\n5")
        let w = Vim("ab|c\nx\nabcdef")
        w.engine.pageLines = { 2 }
        #expect(w.type("<c-d>").marked == "abc\n|x\nabcdef")
        #expect(w.type("<c-d>").marked == "abc\nx\nab|cdef")
    }

    @Test func lineNumbersClamp() {
        #expect(Vim("|a\nb\nc").type("2gg").marked == "a\n|b\nc")
        #expect(Vim("|a\nb\nc").type("9gg").marked == "a\nb\n|c")
        #expect(Vim("a\nb\n|c").type("9G").marked == "a\nb\n|c")
        #expect(Vim("a\n|b").type(":0<cr>").marked == "|a\nb")
        #expect(Vim("|a\nb").type(":9<cr>").marked == "a\n|b")
    }

    @Test func visualObjectsAndLinePut() {
        #expect(Vim("f(a|b)").type("vi(d").marked == "f(|)")
        #expect(Vim("f|(ab)").type("di(").marked == "f(|)")
        #expect(Vim("<a|b>").type("ci<x<esc>").marked == "<|x>")
        #expect(Vim("a{b{|c}d}").type("di{").marked == "a{b{|}d}")
        #expect(Vim("a{b|{c}d}").type("da{").marked == "a{b|d}")
        #expect(Vim("|x\na\nb").type("ywjVp").marked == "x\n|x\nb")
        #expect(Vim("|x\na\nb").type("yyjVp").marked == "x\n|x\nb")
    }

    @Test func registerContents() {
        let yank = Vim("|a\nb").type("yj")
        #expect(yank.engine.readRegister() == VimRegister(text: "a\nb\n", linewise: true))
        let delete = Vim("a\n|b").type("dd")
        #expect(delete.marked == "|a")
        #expect(delete.engine.readRegister() == VimRegister(text: "b\n", linewise: true))
        let change = Vim("|ab\nc").type("cc<esc>")
        #expect(change.engine.readRegister() == VimRegister(text: "ab\n", linewise: true))
        let word = Vim("|foo bar").type("yiw")
        #expect(word.engine.readRegister() == VimRegister(text: "foo", linewise: false))
    }

    @Test func cmdlineCancels() {
        let v = Vim("|abc").type(":12<c-c>")
        #expect(v.engine.pending == "")
        #expect(v.marked == "|abc")
    }

    @Test func mouseSelectionEntersVisual() {
        let v = Vim("|abcdef")
        v.engine.selectionChanged(to: NSRange(location: 1, length: 3), in: v.text)
        #expect(v.mode == .visual)
        v.selection = NSRange(location: 1, length: 3)
        #expect(v.type("d").marked == "a|ef")
    }
}
