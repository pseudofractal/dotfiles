# Fonts (Locked v3)

The thesis/typesetting font suite lives in `tools/locked-fonts/`. Home Manager installs it through `modules/core/fonts.nix`:

```nix
home.packages = with pkgs; [
  lockedFonts
  maple-mono.NF-CN
];
fonts.fontconfig.enable = true;
```

`maple-mono.NF-CN` comes from nixpkgs (all weights, including italics). `lockedFonts` packages the pinned files from `tools/locked-fonts/files/` (Goeist, Gelasio, Solway, XCharter Math Rounded, LXGW WenKai, Baloo 2, Baloo Bhaina 2, and the locked alternates).

## Rebuild and verify

New files in this git repo must be staged before flake evaluation sees them.

```fish
git add tools/locked-fonts
rebuild                         # or: nh home switch -c pseudofractal ~/dotfiles
fc-list : family | grep -E 'Goeist|Gelasio|Solway|XCharter|LXGW|Baloo'
```

Build the package alone without switching:

```fish
nix build ~/dotfiles#locked-fonts-v3
```

## Locked v3 roles

| Role                   | Family                                                                                                       | Notes                                                                            |
| ---------------------- | ------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------- |
| Headings, sans, labels | **Goeist**                                                                                                   | Variable weight (`500`–`700` for headings)                                       |
| Body serif             | **Gelasio**                                                                                                  | Regular + true Italic variable                                                   |
| Math                   | **XCharter Math Rounded**                                                                                    | `0.99em` inline and display against `1em` Gelasio body; Bold companion installed |
| Mono / code            | **Maple Mono NF** (`Maple Mono NF CN`)                                                                       | `0.87em` against Gelasio body; from nixpkgs                                      |
| Slab accent / captions | **Solway**                                                                                                   | Regular, Medium, Bold installed                                                  |
| CJK Kai                | **LXGW WenKai**                                                                                              | Regular                                                                          |
| Hindi / Odia           | **Baloo 2** / **Baloo Bhaina 2**                                                                             | Variable                                                                         |
| Alternates             | Manjari, National Park, Google Sans Flex, Besley, MicfongSansMath Rounded + Bold, NotoSansMath v3000 Rounded | Installed for fallback/experiments                                               |

The canonical manifest with hashes and role metadata is `~/Random/tasks/font-similarity-matching/locked_suite.json`.

## Typst preamble

Start a document from the installed template:

```fish
template typst-locked paper.typ
```

Or copy the preamble manually:

```typst
#set text(font: "Gelasio", size: 10.5pt)
#set par(justify: true, leading: 0.65em)
#show heading: set text(font: "Goeist", weight: 700)
#show math.equation: set text(font: "XCharter Math Rounded", size: 0.99em)
#show raw: set text(font: "Maple Mono NF", size: 0.87em)
```

Typst reads installed fonts through fontconfig, so no `--font-path` is needed after the Home Manager switch. To compile in a clean/offline environment or pin fonts explicitly, pass `--ignore-system-fonts --font-path <locked-fonts-out>/share/fonts/truetype --font-path <locked-fonts-out>/share/fonts/opentype --font-path ${pkgs.maple-mono.NF-CN}/share/fonts/truetype`.

## Vicinae helper

Search `Locked Fonts` in Vicinae for a searchable role-by-role cheat sheet:

- **Copy Font Name** copies the installed family name for system/fontconfig tools.
- **Copy Typst One-liner** and **Copy LaTeX One-liner** copy role-targeted snippets with the template's sizes and no color settings. LaTeX assumes LuaLaTeX with `fontspec` and `unicode-math`.
- **Typst — all fonts block** and **LaTeX — all fonts block** copy a complete setup block for every role plus script fallbacks.

Typst registers the CJK Kai family as `霞鶩文楷 TC` and the mono family as `Maple Mono NF`; fontconfig and LuaLaTeX use `LXGW WenKai TC` and `Maple Mono NF CN` instead. The helper emits the right name for each format.

## Updating the suite

Replace files in `tools/locked-fonts/files/` (and update the manifest in the font task directory), stage the changed files, run `nix build ~/dotfiles#locked-fonts-v3`, then `rebuild`.
