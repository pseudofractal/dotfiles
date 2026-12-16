import { Action, ActionPanel, Detail, Icon, List } from "@vicinae/api"

interface FontEntry {
  id: string
  role: string
  family: string
  description: string
  keywords: string[]
  icon: Icon
  typst: string
  latex: string
}

const TYPST_BLOCK = `#set text(font: ("Gelasio", "霞鶩文楷 TC", "Baloo 2", "Baloo Bhaina 2"), size: 10.5pt) // body + fallbacks
#show heading: set text(font: "Goeist", weight: 700) // headings
#show math.equation: set text(font: "XCharter Math Rounded", size: 0.99em) // math
#show raw: set text(font: "Maple Mono NF", size: 0.87em) // code
#show figure.caption: set text(font: "Solway", weight: 500) // slab accents`

const LATEX_BLOCK = `\\usepackage{fontspec}
\\usepackage{unicode-math}
\\setmainfont{Gelasio} % body
\\setsansfont{Goeist} % headings / UI
\\setmonofont{Maple Mono NF CN} % code
\\setmathfont{XCharter Math Rounded} % math
\\newfontfamily\\slabfont{Solway} % slab accents
\\newfontfamily\\cjkkai{LXGW WenKai TC} % CJK Kai
\\newfontfamily\\hindifont{Baloo 2} % Hindi
\\newfontfamily\\odiafont{Baloo Bhaina 2} % Odia`

const ROLE_FONTS: FontEntry[] = [
  {
    id: "goeist",
    role: "Headings / UI",
    family: "Goeist",
    description: "Variable rounded sans; weight 700 for headings and 500 for labels.",
    keywords: ["heading", "headings", "title", "ui", "label", "sans", "goeist"],
    icon: Icon.Bold,
    typst: '#show heading: set text(font: "Goeist", weight: 700)',
    latex: "\\setsansfont{Goeist}",
  },
  {
    id: "gelasio",
    role: "Body serif",
    family: "Gelasio",
    description: "Primary reading serif for academic prose; regular + true italic, 10.5pt.",
    keywords: ["body", "serif", "prose", "text", "italic", "gelasio"],
    icon: Icon.Paragraph,
    typst: '#set text(font: "Gelasio", size: 10.5pt)',
    latex: "\\setmainfont{Gelasio}",
  },
  {
    id: "xcharter-math",
    role: "Math",
    family: "XCharter Math Rounded",
    description: "Primary physics math; pairs with Gelasio at 0.99em inline and display.",
    keywords: ["math", "equation", "physics", "xcharter", "xcharter math rounded"],
    icon: Icon.Calculator,
    typst: '#show math.equation: set text(font: "XCharter Math Rounded", size: 0.99em)',
    latex: "\\setmathfont{XCharter Math Rounded}",
  },
  {
    id: "maple-mono",
    role: "Mono / code",
    family: "Maple Mono NF CN",
    description: "Code and inline code at 0.87em; Typst uses the family name Maple Mono NF.",
    keywords: [
      "mono",
      "code",
      "raw",
      "inline",
      "terminal",
      "maple",
      "maple mono nf",
      "maple mono nf cn",
      "nerd font",
    ],
    icon: Icon.Code,
    typst: '#show raw: set text(font: "Maple Mono NF", size: 0.87em)',
    latex: "\\setmonofont{Maple Mono NF CN}",
  },
  {
    id: "solway",
    role: "Slab accents",
    family: "Solway",
    description: "Rounded slab accent for captions, theorem labels, and pull quotes at weight 500.",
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
    role: "CJK Kai",
    family: "LXGW WenKai TC",
    description: "Warm rounded CJK Kai fallback; Typst knows this family as 霞鶩文楷 TC.",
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
    role: "Hindi / Devanagari",
    family: "Baloo 2",
    description: "Rounded Devanagari fallback for Hindi.",
    keywords: ["hindi", "devanagari", "baloo", "baloo 2"],
    icon: Icon.Text,
    typst: '#set text(font: "Baloo 2")',
    latex: "\\newfontfamily\\hindifont{Baloo 2}",
  },
  {
    id: "baloo-bhaina-2",
    role: "Odia",
    family: "Baloo Bhaina 2",
    description: "Rounded Odia fallback.",
    keywords: ["odia", "oriya", "baloo", "baloo bhaina", "baloo bhaina 2"],
    icon: Icon.Text,
    typst: '#set text(font: "Baloo Bhaina 2")',
    latex: "\\newfontfamily\\odiafont{Baloo Bhaina 2}",
  },
]

const ALTERNATE_FONTS: FontEntry[] = [
  {
    id: "besley",
    role: "Serif alternate",
    family: "Besley",
    description: "Variable rounded serif alternate.",
    keywords: ["serif", "alternate", "besley"],
    icon: Icon.Book,
    typst: '#set text(font: "Besley")',
    latex: "\\newfontfamily\\besleyfont{Besley}",
  },
  {
    id: "manjari",
    role: "Sans alternate",
    family: "Manjari",
    description: "Overall sans alternate.",
    keywords: ["sans", "alternate", "manjari"],
    icon: Icon.Text,
    typst: '#set text(font: "Manjari")',
    latex: "\\newfontfamily\\manjarifont{Manjari}",
  },
  {
    id: "national-park",
    role: "Sans alternate",
    family: "National Park",
    description: "Rounded variable sans alternate.",
    keywords: ["sans", "alternate", "national park"],
    icon: Icon.Text,
    typst: '#set text(font: "National Park")',
    latex: "\\newfontfamily\\nationalparkfont{National Park}",
  },
  {
    id: "google-sans-flex",
    role: "Sans alternate",
    family: "Google Sans Flex",
    description: "Variable rounded sans alternate with a live ROND axis.",
    keywords: ["sans", "alternate", "google", "google sans flex"],
    icon: Icon.Text,
    typst: '#set text(font: "Google Sans Flex")',
    latex: "\\newfontfamily\\googlesansfont{Google Sans Flex}",
  },
  {
    id: "micfong-math",
    role: "Math alternate",
    family: "MicfongSansMath Rounded",
    description: "Sans math alternate and Maple twin; the previous locked v2 primary.",
    keywords: ["math", "alternate", "sans", "micfong", "micfongsansmath rounded"],
    icon: Icon.Calculator,
    typst: '#show math.equation: set text(font: "MicfongSansMath Rounded")',
    latex: "\\newfontfamily\\micfongmath{MicfongSansMath Rounded}",
  },
  {
    id: "micfong-math-bold",
    role: "Bold math alternate",
    family: "MicfongSansMath Bold Rounded",
    description: "Bold companion for MicfongSansMath Rounded.",
    keywords: ["math", "bold", "alternate", "micfong", "micfongsansmath bold rounded"],
    icon: Icon.Calculator,
    typst: '#show math.equation: set text(font: "MicfongSansMath Bold Rounded")',
    latex: "\\newfontfamily\\micfongmathbold{MicfongSansMath Bold Rounded}",
  },
  {
    id: "xcharter-math-bold",
    role: "Bold math",
    family: "XCharter Math Bold Rounded",
    description: "Bold companion for XCharter Math Rounded.",
    keywords: ["math", "bold", "xcharter", "xcharter math bold rounded"],
    icon: Icon.Calculator,
    typst: '#show math.equation: set text(font: "XCharter Math Bold Rounded")',
    latex: "\\newfontfamily\\mathboldfont{XCharter Math Bold Rounded}",
  },
  {
    id: "notosansmath",
    role: "Math alternate",
    family: "NotoSansMath v3000 full Rounded",
    description: "Alternative OpenType physics math with exact weight.",
    keywords: ["math", "alternate", "noto", "notosansmath", "notosansmath v3000 full rounded"],
    icon: Icon.Calculator,
    typst: '#show math.equation: set text(font: "NotoSansMath v3000 full Rounded")',
    latex: "\\newfontfamily\\notosansmath{NotoSansMath v3000 full Rounded}",
  },
]

function BlockPreview({ kind, content }: { kind: "Typst" | "LaTeX"; content: string }) {
  const markdown = `# ${kind} — all fonts block\n\n\`\`\`${kind.toLowerCase()}\n${content}\n\`\`\``

  return (
    <Detail
      navigationTitle={`${kind} — all fonts block`}
      markdown={markdown}
      actions={
        <ActionPanel>
          <Action.CopyToClipboard
            title={`Copy ${kind} Block`}
            content={content}
            icon={Icon.CopyClipboard}
          />
        </ActionPanel>
      }
    />
  )
}

function BlockItem({
  kind,
  description,
  content,
  icon,
  keywords,
}: {
  kind: "Typst" | "LaTeX"
  description: string
  content: string
  icon: Icon
  keywords: string[]
}) {
  const typstBlock = kind === "Typst"
  return (
    <List.Item
      title={`${kind} — all fonts block`}
      subtitle={description}
      icon={icon}
      keywords={["all", "block", "bundle", "preamble", kind.toLowerCase(), ...keywords]}
      actions={
        <ActionPanel>
          <Action.CopyToClipboard
            title={`Copy Full ${kind} Block`}
            content={content}
            icon={Icon.CopyClipboard}
          />
          <Action.CopyToClipboard
            title={typstBlock ? "Copy Full LaTeX Block" : "Copy Full Typst Block"}
            content={typstBlock ? LATEX_BLOCK : TYPST_BLOCK}
            icon={Icon.CopyClipboard}
          />
          <ActionPanel.Section title="Preview">
            <Action.Push
              title={`Preview ${kind} Block`}
              icon={Icon.Eye}
              target={<BlockPreview kind={kind} content={content} />}
            />
          </ActionPanel.Section>
        </ActionPanel>
      }
    />
  )
}

function FontItem({ font }: { font: FontEntry }) {
  return (
    <List.Item
      title={`${font.role} — ${font.family}`}
      subtitle={font.description}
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
            title="Copy Typst One-liner"
            content={font.typst}
            icon={Icon.Code}
            shortcut={{ modifiers: ["cmd"], key: "t" }}
          />
          <Action.CopyToClipboard
            title="Copy LaTeX One-liner"
            content={font.latex}
            icon={Icon.Code}
            shortcut={{ modifiers: ["cmd"], key: "l" }}
          />
          <ActionPanel.Section title="Full blocks">
            <Action.CopyToClipboard
              title="Copy Full Typst Block"
              content={TYPST_BLOCK}
              icon={Icon.CodeBlock}
              shortcut={{ modifiers: ["cmd", "shift"], key: "t" }}
            />
            <Action.CopyToClipboard
              title="Copy Full LaTeX Block"
              content={LATEX_BLOCK}
              icon={Icon.CodeBlock}
              shortcut={{ modifiers: ["cmd", "shift"], key: "l" }}
            />
          </ActionPanel.Section>
        </ActionPanel>
      }
    />
  )
}

export default function LockedFonts() {
  return (
    <List
      navigationTitle="Locked Fonts"
      searchBarPlaceholder="Search fonts, roles, or snippets"
      filtering
    >
      <List.Section title="Full blocks" subtitle="Copy every role at once">
        <BlockItem
          kind="Typst"
          description="Body, headings, math, code, captions, and script fallbacks"
          content={TYPST_BLOCK}
          icon={Icon.CodeBlock}
          keywords={["typst", "one-liner", "all fonts"]}
        />
        <BlockItem
          kind="LaTeX"
          description="LuaLaTeX fontspec + unicode-math setup for all families"
          content={LATEX_BLOCK}
          icon={Icon.CodeBlock}
          keywords={["latex", "lualatex", "fontspec", "unicode-math", "all fonts"]}
        />
      </List.Section>
      <List.Section title="Roles" subtitle="What to use for what">
        {ROLE_FONTS.map((font) => (
          <FontItem key={font.id} font={font} />
        ))}
      </List.Section>
      <List.Section title="Alternates" subtitle="Swap-ins and companions">
        {ALTERNATE_FONTS.map((font) => (
          <FontItem key={font.id} font={font} />
        ))}
      </List.Section>
    </List>
  )
}
