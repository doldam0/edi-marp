// Original sample artwork. It travels with the workspace like any other image.
const rings = Array.from(
  { length: 25 },
  (_, i) =>
    `<ellipse cx="${600 + i * 6}" cy="590" rx="${515 - i * 14}" ry="${200 + i * 6}" transform="rotate(${-42 + i * 2.4} 600 590)" fill="none" stroke="#f8faff" stroke-width="2.5"/>`,
).join('')
const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 1200">
<defs><radialGradient id="a" cx=".32" cy=".2" r=".87"><stop stop-color="#fff3bb"/><stop offset=".46" stop-color="#ffac4b"/><stop offset=".83" stop-color="#f9673b"/><stop offset="1" stop-color="#cb432d"/></radialGradient></defs>
${rings}<circle cx="648" cy="548" r="155" fill="url(#a)"/><circle cx="236" cy="376" r="38" fill="#f8faff"/><circle cx="944" cy="834" r="19" fill="#fff"/></svg>`
const theme = `/* @theme orbit */
@import 'default';
section { font-family: 'Avenir Next','Segoe UI',sans-serif; padding: 80px; background:#f6f6f3; color:#172441; font-size:34px; letter-spacing:-.03em; }
h1,h2 {color:inherit; font-weight:700; letter-spacing:-.035em; line-height:1.12}
h1 {font-size:100px;margin:20px 0}
h2 {font-size:62px}
h3 {font-size:22px;letter-spacing:.12em;font-weight:550}
section.lead[data-background-image]{background-position:right center!important;background-size:54% auto!important} section.lead {background-color:#2848cc;color:white}
section.lead strong {color:#ffbd65}
section.lead p {font-size:28px}
section::after {color:inherit;opacity:.65}
section.sun {background:#ffb04d;color:#241a38}`
export const example: [string, string | Blob][] = [
  [
    'Orbit.md',
    `---
marp: true
theme: orbit
paginate: true
---

<!-- _class: lead -->

![bg right:50% contain](assets/orbit.svg)

### DESIGN STUDIES   /   01

# Orbit

움직임을 만드는 디자인

<!-- 발표자 노트는 여기에 작성하세요. -->

---

## 정지된 화면에 움직임을 담기

- **반복**으로 눈이 따라갈 길을 만듭니다.
- **간격**으로 속도를 표현합니다.
- **대비**로 시선을 멈출 곳을 정합니다.

---

<!-- _class: sun -->

### EXERCISE

## 원 하나를 놓고,
## 24번 회전해 보세요.

---

<!-- _class: lead -->

# Your turn.

제목을 바꾸고 컴파일을 눌러 보세요.
`,
  ],
  ['orbit.css', theme],
  ['assets/orbit.svg', new Blob([svg], { type: 'image/svg+xml' })],
]
