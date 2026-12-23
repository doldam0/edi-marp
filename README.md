# edi · marp

Edit [Marp](https://marp.app) slides in the [web editor](https://doldam0.github.io/edi-marp/editor/)
or the desktop apps for macOS and Windows. Open a **workspace folder** holding your deck, theme CSS, and images; write
markdown on the left, compile the preview on the right, and drive everything with
native sidebars, inspectors, menus, and keyboard shortcuts.

The guiding idea: **the markdown is the single source of truth.** Every GUI action —
toggling a directive, switching themes, reordering slides — is a pure
`(Deck) -> [Edit]` transform applied to the text through one undo stack. There is no
hidden slide model to drift out of sync, and ⌘Z reverses any action, GUI or typed.

## Web editor

[Start in the browser](https://doldam0.github.io/edi-marp/editor/) without an account.
Chrome and Edge can open a folder with read/write permission. In other browsers
import files into a browser draft and export the workspace as ZIP. The editor
keeps drafts in IndexedDB on this device. Back them up before clearing site
data. External images and fonts may still contact their original hosts.

The Korean web UI has Monaco, optional Vim keys, custom theme CSS, drag and drop,
manual compilation (Ctrl/⌘ R), save and compile (Ctrl/⌘ S), presentation,
HTML export and browser printing to PDF. Moving a file leaves Markdown links
unchanged. Only Markdown, CSS, text and supported images are loaded from folders.
After the initial online load the installed web app can reopen offline.

From the repo root, use Node 22 or later and run:

```sh
npm ci --prefix apps/web
npm run dev --prefix apps/web
npm run build --prefix apps/web
cd apps/web
npx playwright install chromium
npm test
```

The static output in `apps/web/dist` uses the same bundled engine as macOS.
Serve it over HTTPS or localhost. GitHub Pages publishes it under `editor/`.

## Windows download

[Download EdiMarp for Windows x64](https://github.com/doldam0/edi-marp/releases/latest/download/EdiMarp-windows-x64.exe).
The installer is unsigned. The app uses WebView2 and shares the Korean web editor
with native folder access. PDF export requires Marp CLI and Chrome or Edge.

To build on Windows with Rust, MSVC Build Tools, WebView2 and Node 22 installed, run
`npm ci --prefix apps/web`, `npm ci --prefix apps/windows`, then `npm run build --prefix apps/windows`.

## macOS download

Install on macOS 26 or later (Apple Silicon or Intel) with
[Homebrew](https://github.com/doldam0/homebrew-tap):

```bash
brew install --cask doldam0/tap/edi-marp
```

If you already installed the same build from the DMG, add `--adopt` to the
install command.

To update EdiMarp:

```bash
brew update
brew upgrade --cask edi-marp
```

Alternatively, download **EdiMarp.dmg** from the [latest release](https://github.com/doldam0/edi-marp/releases/latest)
or the [website](https://doldam0.github.io/edi-marp/).

The app is not notarized yet. If macOS blocks the first launch, open **System
Settings → Privacy & Security** and choose **Open Anyway**.

The app speaks English, Korean, and Japanese. It follows the system language;
**Settings → General → Language** picks one just for the app (applied on relaunch).

## Running the macOS app

Requires macOS 26+ and Xcode 26+. PDF export (and print) shell out to the
[`marp` CLI](https://github.com/marp-team/marp-cli) rendering in headless
Chrome, so they need `marp-cli` and Google Chrome installed:

```bash
npm i -g @marp-team/marp-cli   # for PDF / print; HTML and preview need neither
```

The app is not sandboxed, so it can launch the CLI; preview and HTML export work
without it.

```bash
# 1. Build the Marp engine bundle (once, or after changing engine/)
cd engine && npm install && npm run build && cd ..

# 2. Generate the Xcode project (needs xcodegen: `brew install xcodegen`)
xcodegen generate

# 3. Open and run
open EdiMarp.xcodeproj
```

Or build and launch from the command line:

```bash
xcodebuild -project EdiMarp.xcodeproj -scheme EdiMarp -configuration Debug \
  -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/EdiMarp.app
```

On first launch, open a folder as a **workspace** (⌘O) or create one (⌘⇧N). A
workspace is any folder; the app finds the markdown decks and `/* @theme */` CSS files
in it and its subfolders, and resolves image paths relative to it. Access to the folder
persists across launches via a security-scoped bookmark.

## Architecture

```
Packages/EdiCore/       Pure Swift: the parser and the transforms. No UI, fully tested.
  Deck.swift            Parses markdown into slides, directives, line/offset maps.
  Transforms.swift      (Deck, …) -> [Edit] : insert/move/duplicate/delete slides,
                        set global & per-slide directives, toggle classes.
  Edit.swift            A UTF-16 text replacement; [Edit].apply(to:) for tests.

engine/                 TypeScript: @marp-team/marp-core bundled to one IIFE that
                        runs inside a hidden WKWebView. Renders a deck to inline-SVG
                        slides and exports a standalone HTML deck. No network access.

EdiMarp/                The SwiftUI app.
  Workspace/            Workspace (the folder, its decks, themes, file tree, and the
                        active DeckSession), the security-scoped bookmark, and the
                        ediasset:// scheme handler that serves workspace images.
  Document/             DeckSession: the active deck's parse, render, preview state,
                        and undoable mutations, autosaved to its file.
  Editor/               NSTextView wrapper with markdown and CSS highlighting and a
                        gutter that numbers lines and badges slide boundaries.
  Engine/               MarpEngine (the hidden render WebView) and SlideHostView
                        (one slide in its own transparent WebView).
  Views/                NavigationSplitView shell, sidebar (slides / files), editor
                        pane, focus/grid preview, inspector, presenter, toolbar.
  Export/               Standalone HTML (images inlined) via marp-core; PDF and
                        print via the marp CLI (headless Chrome, vector output).
```

Things worth calling out:

- **The markdown is the only state.** `DeckSession.apply` runs a transform and feeds the
  resulting edits to the text view, so a click in the inspector and a keystroke land on
  the same undo stack. Text changes are observed through the text storage, so typing,
  programmatic edits, and undo/redo keep the slide outline current.
- **Compile on demand.** Opening a deck builds its first preview. Use **Compile** (⌘R)
  or save explicitly (⌘S or Vim `:w`) to refresh slides and thumbnails. Autosave
  only writes files. Starting a presentation compiles pending changes first.
  While the preview is current, the cursor and preview track each other. With
  pending edits you can browse the previous slides without moving the caret.
- **The editor shows one "current file".** The `</>` and brush buttons jump to the active
  deck and its theme CSS; the file explorer opens any file in the workspace. Each open
  file keeps its own buffer and undo stack, while the preview stays on the active deck.
- **Organize files in the sidebar.** Click a folder row to expand or collapse it.
  Drop files from Finder onto a folder, the workspace name, or empty sidebar space to copy them there.
  Drag a file within the explorer to move it. Existing files are never overwritten.
  Moving a file leaves relative links in Markdown and CSS unchanged.
- **Themes are editable text.** Point the deck at a `/* @theme name */` file in the
  workspace and the brush opens it; save or compile to preview CSS changes. With a built-in
  theme the brush offers to create an editable custom copy.
- **Rendering is isolated.** Marp runs as JavaScript in a hidden WebView, so a parse error
  never takes down the UI; each slide draws in its own WebView, and images are served from
  the workspace through a private URL scheme. The preview renders Marp's HTML output
  (plain `<section>`, scaled to fit) rather than its inline-SVG output, which a `WKWebView`
  fails to paint.
- **Two rendering paths, one Marp.** The preview and HTML export use the bundled
  `marp-core` engine in-process, so compilation works offline. PDF (and print)
  go through the `marp` CLI, which renders in headless Chrome and so produces a true vector
  PDF with the theme's gradients intact — WebKit's own PDF drawing turns a `radial-gradient`
  that fades to `transparent` into a hard-edged disc. The two track the same Marp version.
- **Images manage themselves.** Drop an image on the editor or preview, or use **이미지 추가**
  (`⌃⌘I`), and the file is copied into the workspace's `assets/` folder and an image tag is
  inserted into the deck at the caret; an image already inside the workspace is referenced in
  place. The markdown stays the source of truth and the preview serves the file by path.
- **Localized through one String Catalog.** UI strings are written in English in the
  code and serve as keys in `EdiMarp/Resources/Localizable.xcstrings`, which holds the
  Korean and Japanese translations; English is the development region, so any other
  system language falls back to it. The welcome deck has a copy per
  language under `Resources/Samples/*.lproj`.
- **The whole folder is the workspace.** Decks and `/* @theme */` CSS are found recursively,
  so a deck in a subfolder and a theme beside it both show up.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘ ⏎` | New slide below |
| `⌘ ⇧ D` | Duplicate slide |
| `⌘ ⇧ ⌫` | Delete slide |
| `⌘ ⇧ ↑ / ↓` | Move slide up / down |
| `⌥ ⌘ ↑ / ↓` | Previous / next slide |
| `⌘ ⇧ L` / `⌘ ⇧ I` | Toggle `lead` / `invert` class |
| `⌘ 1 / 2 / 3` | Editor · Split · Preview layout |
| `⌥ ⌘ G` | Toggle slide grid |
| `⌥ ⌘ I` | Toggle inspector |
| `⌥ ⌘ 1 / 2` | Edit deck markdown / theme CSS |
| `⌘ 0` | Sidebar: slides / files |
| `⌥ ⌘ P` | Start presenting |
| `⌃ ⌘ I` | Add image(s) to the deck |
| `⌘ /` | Toggle comment (selection or current line) |
| `⌘ B` · `⌘ I` | Bold · italic (selection, or the line minus its list / heading marker) |
| `⌥ ⌘ V` | Toggle Vim mode |
| `⌘ O` · `⌘ ⇧ N` | Open / new workspace |
| `⌘ R` | Compile preview |
| `⌘ S` · `⌘ ⇧ E` · `⌘ P` | Save and compile · Export HTML · Print |
| `⌃ ⌘ R` | Reload engine |

In the presenter window: arrows / space / `j` `k` `h` `l` to move, `N` for speaker
notes with a next-slide preview, `Esc` to exit.

## Editor suggestions

- In Marp front matter and directive comments, start a key such as `theme` or `_class`. Theme values include workspace themes.
- Type `![](` or `<img src="` to search workspace images by file name or folder. Paths are relative to the active Markdown file.
- Type `<di` and press Tab to insert a paired `div` tag. Completing `<img` puts the caret in the source attribute.
- Fenced code blocks offer local keyword completion and syntax highlighting for Python, JavaScript, TypeScript, Swift, Rust, C++, Java, shell, SQL, CSS, JSON and YAML. This uses a bundled vocabulary and works offline.
- Navigate with the arrow keys, accept with Tab or Return, and dismiss with Escape. Control-Space opens suggestions manually. On macOS, Option-Escape also works if Control-Space switches input sources. With Vim enabled, use Insert mode.

## Vim mode

Turn it on with the **VIM** button in the editor header, `⌥⌘V`, or Settings → Editor.
The header shows the mode (`NORMAL` / `INSERT` / `VISUAL` / `V-LINE`) and any
half-typed command. The engine (`Packages/EdiCore/.../Vim.swift`) resolves each key
against the text into ordinary edits, so Vim commands share the one undo stack with
typing and GUI actions.

- **Motions** — `h j k l` `w b e W B E ge` `0 ^ $ _ + -` `gg G` `{ }` `%`
  `f F t T ; ,` `/ ? n N * #` `⌃D ⌃U ⌃F ⌃B`, all with counts.
- **Operators** — `d c y > < gu gU g~` with any motion, doubled for whole lines, and the
  text objects `iw aw iW aW`, `i" a" i' a'`, ``i` a` ``, `i( a( ib`, `i[ a[`, `i{ a{ iB`, `i< a<`.
- **Commands** — `x X s S D C Y p P J r ~ u ⌃R .` and `i a I A o O`.
- **Visual** — `v` / `V`, then a motion or text object and `d c y > < u U ~ J p o`.
- **Command line** — `:N` jumps to line N, `:w` saves.

Yanks and deletes go to the system clipboard, so `yy` then `⌘V` works in other apps.
With the Korean input source active, command keys still work (`ㅓ` is read as `j`).

## Themes

Marp's `default`, `gaia`, and `uncover`, plus two that ship with the app: **paper** (a
serif editorial look) and **noir** (black with a lime accent); their CSS lives in
`engine/src/themes/`. A workspace can hold its own `/* @theme name */` CSS files, which
appear in the theme menu and can be edited as text with the brush button.

## Tests

```bash
cd Packages/EdiCore && swift test     # parser + transforms
```

The app also has an opt-in scripted smoke test (62 checks) that drives a real window
through every slide operation, undo, theme switch, layout change, the editor's deck /
theme toggle, the custom-theme flow, recursive deck/theme scanning, and image import:

```bash
EDIMARP_DEBUG=/tmp/diag.log EDIMARP_DEBUG_SCRIPT=1 \
  EDIMARP_TEST_WORKSPACE=/path/to/a/workspace \
  EdiMarp.app/Contents/MacOS/EdiMarp -ApplePersistenceIgnoreState YES
```

The test workspace needs a `noir`-themed deck of at least seven slides as `deck.md`,
an `images/dot.png`, and a subfolder holding a markdown deck and a `/* @theme extra */`
CSS file.

## Headless export

```bash
EDIMARP_EXPORT_INPUT=deck.md EDIMARP_EXPORT_OUTPUT=deck.pdf \
  EdiMarp.app/Contents/MacOS/EdiMarp      # .pdf or .html
```

Workspace themes (recursively) and relative images in the deck's folder are included;
exported HTML inlines images as data URIs so the file is self-contained, and PDF uses
the marp CLI (so it needs `marp-cli` and Chrome).

## Engine live reload

The app watches the engine bundle inside its own `.app` and reloads it on change
(marking previews for recompilation). To iterate on the engine without restarting, point Vite's
output at the built app and run it in watch mode:

```bash
cd engine
EDIMARP_OUT_DIR="$(cd ..; pwd)/build/DerivedData/Build/Products/Debug/EdiMarp.app/Contents/Resources" \
  npm run watch
```

(The app loads the engine bundle from inside its own `.app`, so live reload writes there
rather than to the source tree.) `⌃⌘R` reloads the engine manually.

## Not included

- PPTX / Keynote export (HTML and PDF only).
- Unused-asset cleanup and broken-link warnings (images are imported and served,
  but not pruned or validated).

## Contributing

Commit messages, branches, and releases follow the conventions in
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE) © 2026 doldam0
