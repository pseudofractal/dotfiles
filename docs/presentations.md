# Presentations

`present` opens a PDF with Sioyek rendering the slides and pdfpc providing the
presenter console. Sioyek's custom color mode is turned off so the deck keeps
its original palette.

## Quick start

```fish
present                        # fuzzy PDF picker
present slides.pdf             # Sioyek slides + pdfpc console
present --no-console slides.pdf # Sioyek presentation mode only
```

With no arguments, `present` opens a fuzzy PDF picker over `~/Downloads`,
`~/Documents`, `~/GitHub`, and `~/vault`. It uses `fd` to find PDFs and `fzf` to
search them, with a `pdfinfo` summary in the preview pane.

`present` takes a single PDF path and the optional `--no-console` flag; it does
not pass pdfpc flags through.

## Vicinae

Search for **Present PDF** in Vicinae. It lists Downloads, Documents, GitHub,
and Vault with PDF counts. Typing searches every PDF in those folders; Enter
starts `present` on the selected file. The action panel also has **Open in
Sioyek** and **Copy Path**.

## Presenter console

`present` uses Sioyek as the projected renderer and pdfpc for the presenter
console: notes, timer, and navigation. pdfpc controls the slide number; a
polling bridge mirrors each change into Sioyek's presentation mode through
Sioyek's IPC. Sioyek's custom color mode is turned off so the slides keep their
original palette.

`present --no-console` skips pdfpc and uses only Sioyek's presentation mode.
`present-sioyek` is the explicit form of the console bridge.

```fish
present-sioyek slides.pdf
```

Keep the pdfpc console focused on the laptop and move the Sioyek window to the
projector with `Mod-P`. On a single screen, `Mod+Left` and `Mod+Right` switch
between the console and the slides. Close the pdfpc console to end the
presentation; the bridge then closes its Sioyek instance.

### Why the pdfpc console

- Works with any PDF, including Typst and LaTeX exports.
- Notes are written in the app and stored in a `slides.pdfpc` file next to the
  PDF, so they work even when the slides contain no embedded notes.
- Shows the current and next slide, remaining time, overview, overlays, and
  videos.
- Mature, packaged in nixpkgs, and usable on Wayland.

### Speaker notes

In the presenter window, press `Ctrl+N` to edit the note for the current slide
and `Esc` to save it. Notes are Markdown by default (`-f markdown`) and stored in
the `.pdfpc` sidecar.

pdfpc also displays notes embedded in the PDF, such as Beamer notes or PDF
annotations. Notes imported from PDF annotations are read-only. For Typst
Polylux decks, `polylux2pdfpc` converts the overlay metadata to `.pdfpc`.

### Displays

List the monitors pdfpc can see:

```fish
pdfpc -M
```

Then select the presenter and presentation monitors explicitly if needed:

```fish
pdfpc -w both -1 0 -2 1 slides.pdf
```

- `-1` is the presenter monitor, `-2` the presentation monitor.
- `-w both` keeps both windows windowed; Niri then fullscreens the presentation
  window so it renders at the output resolution.
- `-W` enables the Wayland HiDPI workaround.

The Niri configuration pins the `pdfpc - presenter` window to `eDP-1` and
focuses it. It also opens the `pdfpc - presentation` window fullscreen: a tiled
window gets pdfpc's default half-width tile, and pdfpc renders the slides at the
window size, so the presentation would look half-resolution. Fullscreen makes
pdfpc render at the output resolution. Use `Mod+Left` to switch to the
presenter console and `Mod+Right` to return to the slides. With a projector,
move the fullscreen presentation window to it with `Mod-P`.

If pdfpc still puts both windows on the laptop, add a rule for the projector
output after finding its name with `niri msg outputs`:

```nix
(rule
  [(match {app-id = "pdfpc"; title = "pdfpc - presentation";})]
  [
    {open-on-output = "HDMI-A-1";} # replace with the projector output
    {open-fullscreen = true;}
    {open-focused = false;}
  ])
```

As a last resort, run pdfpc under XWayland with `GDK_BACKEND=x11`, where it can
position its windows itself.

## Alternatives

| Tool                    | Notes                                                                                                                                                                                          |
| ----------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `pympress`              | More configurable presenter layout, media, highlighting; notes come from PDF annotations or Beamer notes, so plain PDFs need extra work. Wayland secondary-screen detection can be unreliable. |
| `beamerpresenter`       | Qt-based, rich notes, drawing and highlighting; more complex, but good if you annotate slides. Available as `beamerpresenter-poppler` or `beamerpresenter-mupdf`.                              |
| `dais`                  | Modern Rust presenter with Markdown notes, `.pdfpc` compatibility, and a browser remote. Not packaged in nixpkgs; install with Cargo if you want to try it.                                    |
| `dspdfviewer`           | Only works with Beamer's "notes on second screen" double-width PDFs.                                                                                                                           |
| `IpePresenter`          | Notes only from its own PDF annotations and has a limited PDF renderer.                                                                                                                        |
| Okular, Sioyek, Zathura | Good PDF readers, but no presenter console with notes and a separate audience window.                                                                                                          |
| LibreOffice Impress     | Has a presenter console, but only for Impress documents, not arbitrary PDFs.                                                                                                                   |
