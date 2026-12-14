---
marp: true
theme: noir
paginate: true
---

<!-- _class: lead -->

# *edi* · marp

One line of markdown is a slide.
Write on the left, see it on the right.

---

## Why this editor

- **Cursor = slide.** The slide under the cursor is always on screen
- **Click the preview** and the editor jumps to that line
- Every GUI action comes down to a **text edit** in the markdown
- So **⌘Z** undoes all of it

---

## A keyboard is all you need

| Shortcut | Action |
| --- | --- |
| `⌘ ⏎` | New slide below |
| `⌘ ⇧ D` | Duplicate slide |
| `⌘ ⇧ ↑ / ↓` | Move slide |
| `⌥ ⌘ P` | Start presenting |
| `⌥ ⌘ I` | Inspector |
| `⌘ S` | Save |

---

<!-- _class: invert -->

## Directives live in the inspector

Toggle `lead`, `invert`, page numbers, and background color
in the **inspector** on the right, and a comment like
`<!-- _class: invert -->` is written into the slide for you.

---

## Code and math, as is

```swift
func insertSlide(in deck: Deck, at index: Int) -> [Edit] {
    // Every transform is a pure function → [Edit]
    return [Edit(range: at, insert: "---\n\n# New\n")]
}
```

$$
\hat{f}(\xi) = \int_{-\infty}^{\infty} f(x)\, e^{-2\pi i x \xi}\, dx
$$

---

## Try another theme

The **Theme** menu in the toolbar has
`default` · `gaia` · `uncover`, plus
this app's own **paper** and **noir**.

> This line is a quote, not a speaker note.

<!-- This is a speaker note. Press N while presenting to open it. -->

---

<!-- _class: lead -->

# Now start writing

Press `⌘ ⏎` to make the next slide.
