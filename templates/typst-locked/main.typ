#set document(title: "{{title}}", author: "{{author}}")
#set page(paper: "a4", margin: (x: 22mm, top: 20mm, bottom: 20mm))
#set text(font: "Gelasio", size: 10.5pt, lang: "en")
#set par(justify: true, leading: 0.65em)

// Locked v3 thesis suite: Goeist + Gelasio + XCharter Math Rounded + Maple Mono NF.
#show heading: set text(font: "Goeist", weight: 700)
#show math.equation: set text(font: "XCharter Math Rounded", size: 0.99em)
#show raw: set text(font: "Maple Mono NF", size: 0.87em)
#show raw.where(block: false): box.with(
  fill: luma(242),
  inset: (x: 2pt, y: 0pt),
  outset: (y: 1.5pt),
  radius: 2pt,
)
#show raw.where(block: true): block.with(
  width: 100%,
  fill: luma(248),
  stroke: 0.5pt + luma(215),
  radius: 3pt,
  inset: 6pt,
)

= {{title}}

#text(font: "Goeist", weight: 500, size: 11pt)[{{author}}]

#v(4pt)
#text(font: "Gelasio", style: "italic", size: 9pt)[Optional affiliation or note.]

= Introduction

Body prose stays in Gelasio. Inline math $omega_(ell m n) = 2 pi f_(ell m n) - i slash tau_(ell m n)$ uses XCharter Math Rounded at `0.99em`, while `inline code` uses Maple Mono NF at `0.87em`.

$ h(t) = sum_(ell, m, n) A_(ell m n) e^(-(t - t_0) slash tau_(ell m n)) e^(-i [2 pi f_(ell m n) (t - t_0) + phi_(ell m n)]) $

#text(font: "Solway", weight: 500)[Slab accent: captions, theorem labels, or pull quotes.]
