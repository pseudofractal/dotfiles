import { Action, ActionPanel, Icon, List } from "@vicinae/api"

interface FontEntry {
  id: string
  title: string
  family: string
  keywords: string[]
  icon: Icon
  typst: string
  latex: string
}

const TYPST_BLOCK = `#set text(font: ("Gelasio", "霞鶩文楷 TC", "Baloo 2", "Baloo Bhaina 2"), size: 10.5pt)
#show heading: set text(font: "Goeist", weight: 700)
#show math.equation: set text(font: "XCharter Math Rounded", size: 0.99em)
#show raw: set text(font: "Maple Mono NF", size: 0.87em)
#show figure.caption: set text(font: "Solway", weight: 500)`

const LATEX_BLOCK = `\\usepackage{fontspec}
\\usepackage{unicode-math}
\\setmainfont{Gelasio}
\\setsansfont{Goeist}
\\setmonofont{Maple Mono NF CN}
\\setmathfont{XCharter Math Rounded}
\\newfontfamily\\slabfont{Solway}
\\newfontfamily\\cjkkai{LXGW WenKai TC}
\\newfontfamily\\hindifont{Baloo 2}
\\newfontfamily\\odiafont{Baloo Bhaina 2}`

const FONTS: FontEntry[] = [
  {
    id: "goeist",
    title: "Headings — Goeist",
    family: "Goeist",
    keywords: ["heading", "headings", "title", "ui", "label", "sans", "goeist", "700"],
    icon: Icon.Bold,
    typst: '#show heading: set text(font: "Goeist", weight: 700)',
    latex: "\\setsansfont{Goeist}",
  },
  {
    id: "gelasio",
    title: "Body — Gelasio",
    family: "Gelasio",
    keywords: ["body", "serif", "prose", "text", "italic", "gelasio"],
    icon: Icon.Paragraph,
    typst: '#set text(font: "Gelasio", size: 10.5pt)',
    latex: "\\setmainfont{Gelasio}",
  },
  {
    id: "xcharter-math",
    title: "Math — XCharter Math Rounded",
    family: "XCharter Math Rounded",
    keywords: ["math", "equation", "physics", "xcharter"],
    icon: Icon.Calculator,
    typst: '#show math.equation: set text(font: "XCharter Math Rounded", size: 0.99em)',
    latex: "\\setmathfont{XCharter Math Rounded}",
  },
  {
    id: "maple-mono",
    title: "Code — Maple Mono NF CN",
    family: "Maple Mono NF CN",
    keywords: [
      "mono",
      "code",
      "raw",
      "inline",
      "terminal",
      "maple",
      "maple mono nf",
      "maple mono nf cn",
    ],
    icon: Icon.Code,
    typst: '#show raw: set text(font: "Maple Mono NF", size: 0.87em)',
    latex: "\\setmonofont{Maple Mono NF CN}",
  },
  {
    id: "solway",
    title: "Slab accents — Solway",
    family: "Solway",
    keywords: [
      "slab",
      "accent",
      "caption",
      "captions",
      "theorem",
      "label",
      "quote",
      "pull quote",
      "solway",
    ],
    icon: Icon.QuoteBlock,
    typst: '#show figure.caption: set text(font: "Solway", weight: 500)',
    latex: "\\newfontfamily\\slabfont{Solway}",
  },
  {
    id: "lxgw-wenkai",
    title: "CJK Kai — LXGW WenKai TC",
    family: "LXGW WenKai TC",
    keywords: [
      "cjk",
      "chinese",
      "japanese",
      "kai",
      "lxgw",
      "lxgw wenkai",
      "lxgw wenkai tc",
      "wenkai",
      "霞鶩文楷",
    ],
    icon: Icon.Text,
    typst: '#set text(font: "霞鶩文楷 TC")',
    latex: "\\newfontfamily\\cjkkai{LXGW WenKai TC}",
  },
  {
    id: "baloo-2",
    title: "Hindi — Baloo 2",
    family: "Baloo 2",
    keywords: ["hindi", "devanagari", "baloo", "baloo 2"],
    icon: Icon.Text,
    typst: '#set text(font: "Baloo 2")',
    latex: "\\newfontfamily\\hindifont{Baloo 2}",
  },
  {
    id: "baloo-bhaina-2",
    title: "Odia — Baloo Bhaina 2",
    family: "Baloo Bhaina 2",
    keywords: ["odia", "oriya", "baloo", "baloo bhaina", "baloo bhaina 2"],
    icon: Icon.Text,
    typst: '#set text(font: "Baloo Bhaina 2")',
    latex: "\\newfontfamily\\odiafont{Baloo Bhaina 2}",
  },
]

function FontItem({ font }: { font: FontEntry }) {
  return (
    <List.Item
      title={font.title}
      icon={font.icon}
      keywords={["font", "typst", "latex", ...font.keywords]}
      actions={
        <ActionPanel>
          <Action.CopyToClipboard
            title="Copy Font Name"
            content={font.family}
            icon={Icon.CopyClipboard}
          />
          <Action.CopyToClipboard
            title="Copy Typst"
            content={font.typst}
            icon={Icon.Code}
            shortcut={{ modifiers: ["cmd"], key: "t" }}
          />
          <Action.CopyToClipboard
            title="Copy LaTeX"
            content={font.latex}
            icon={Icon.Code}
            shortcut={{ modifiers: ["cmd"], key: "l" }}
          />
        </ActionPanel>
      }
    />
  )
}

function BlockItem({
  title,
  content,
  keywords,
}: {
  title: string
  content: string
  keywords: string[]
}) {
  return (
    <List.Item
      title={title}
      icon={Icon.CodeBlock}
      keywords={["all", "block", "fonts", ...keywords]}
      actions={
        <ActionPanel>
          <Action.CopyToClipboard
            title={`Copy ${title}`}
            content={content}
            icon={Icon.CopyClipboard}
          />
        </ActionPanel>
      }
    />
  )
}

export default function LockedFonts() {
  return (
    <List navigationTitle="Locked Fonts" searchBarPlaceholder="Search fonts" filtering>
      <List.Section title="All fonts">
        <BlockItem title="Typst block" content={TYPST_BLOCK} keywords={["typst", "preamble"]} />
        <BlockItem
          title="LaTeX block"
          content={LATEX_BLOCK}
          keywords={["latex", "lualatex", "fontspec", "unicode-math", "preamble"]}
        />
      </List.Section>
      <List.Section title="Roles">
        {FONTS.map((font) => (
          <FontItem key={font.id} font={font} />
        ))}
      </List.Section>
    </List>
  )
}
