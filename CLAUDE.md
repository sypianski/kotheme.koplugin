# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A [KOReader](https://github.com/koreader/koreader) plugin (`kotheme`) with two independent,
purely cosmetic layers. No semantic behaviour changes.

1. **Widget style** (the original KoTheme): rounded notifications, more padding, thinner borders,
   subtle button rounding, pillow-shaped highlight rects. Menu *More tools → KoTheme → Widget
   style*; setting key `enabled` (default on).
2. **Reading colour** (palettes for LCD/OLED screens): a warm filter over the rendered page,
   amber accent highlights and, for light palettes, tinted chrome. Menu *More tools → KoTheme →
   Reading colour*; setting key `variant` (default `nil` = off).

| File | Role |
|---|---|
| `main.lua` (~410 lines) | the plugin: menu, settings, all monkey-patches |
| `palettes.lua` | design tokens: every colour as a plain `{r,g,b}` triple, no KOReader imports |
| `kompensacja.lua` | pure-Lua colour maths: page-filter ops model + pre-compensated highlight colours for dark palettes (no KOReader imports) |
| `tests/` | `lua tests/kompensacja_test.lua` (all palettes), `lua tests/patches_test.lua` (patch idempotence, logging, scaling, with mock classes) |
| `_meta.lua` | manifest |

There is **no build step, no dependencies to install, no linter config**; the pure-Lua tests in `tests/` run with plain `lua`.
"Building" = copying this directory.

## Repo layout vs. install layout

The repo root **is** the plugin's contents. To run inside KOReader the directory must be named
`kotheme.koplugin/` and dropped into KOReader's `plugins/` dir (see README for per-platform paths).
There is no packaging script — copy/symlink `main.lua`, `palettes.lua`, `kompensacja.lua` and `_meta.lua` into a
`kotheme.koplugin/` folder. Restart KOReader to load.

## Architecture — how the patching works

Settings live in `settings/kotheme.lua` (KOReader `LuaSettings`) and are mirrored in a shared state
table `S` (kept in `package.loaded["kotheme_state"]`, so a reloaded plugin shares it with the
patches already installed) read **at call time** by every patch: `S.enabled` (widget style) and
`S.variant` (palette name; an unknown name read from disk falls back to `nil`). So both toggles act without a restart:
the menu callbacks only save the setting and force a repaint (`setDirty("all", ...)`).

Five patches, each installed once; the guard is a marker **on the patched class**
(`Class._kotheme_patched_<method>`, original kept in `Class._kotheme_orig_<method>`), see `install()`.
Errors in the drawing path are logged once per session (`warn_once`):

| Patch | Target | Marker | Installed |
|---|---|---|---|
| `_patch_notification` | `Notification.init` | `_kotheme_patched_init` | `init` |
| `_patch_infomessage` | `InfoMessage.init` | `_kotheme_patched_init` | `init` |
| `_patch_button` | `Button.init` | `_kotheme_patched_init` | `init` |
| `_patch_highlight_rect` | `ReaderView.drawHighlightRect` | `_kotheme_patched_drawHighlightRect` | `init` + `onReaderReady` |
| `_patch_readerview_filter` | `ReaderView.paintTo` | `_kotheme_patched_paintTo` | `init` + `onReaderReady` |

The two `ReaderView` patches are retried in `onReaderReady` because the reader module is not
always loadable at plugin init. Two patch styles coexist — match the existing one when editing:

- **Widget `init` wrap** (Notification, InfoMessage, Button): capture `_orig = Widget.init`, set
  fields *before* and/or mutate the frame *after* calling `_orig`. Geometry only when `_enabled`;
  then `tint_frame(frame)`, which recolours background + border only for a **light** palette.
- **Method replace with fallback** (highlight rect): with `_enabled` off it calls `_orig`
  unchanged (stock highlights). Otherwise it draws the pillow shape (`draw_rounded_rows`,
  radius / bow / pad, all via `Screen:scaleBySize`) inside `pcall`, using the palette `accent` for
  uncoloured `lighten` highlights; on success `_orig` runs with `drawer = nil` to draw only the note mark, on
  error `_orig` draws the highlight normally.
- **Page filter** (`ReaderView.paintTo`): after the stock paint, if a palette is active, filter
  `self.dimen` in `pcall`. `kind = "multiply"` (light): multiply by `page_bg`. `kind = "invert"`
  (dark): invert the page **unless KOReader night mode is already on** (it has inverted), multiply
  by `page_fg`, then blend `lift` over black (graphite) — again only when kotheme inverted.

- **Dark palettes and highlights** (`kompensacja.lua`): the page filter runs *after* KOReader drew
  the highlights, so for `kind = "invert"` colours are drawn pre-compensated
  (`Kompensacja.compensate`: invert/divide by `page_fg`, undo `lift`) as a blend OVER with the
  intended alpha; the accent uses the palette's `accent_alpha` so it keeps a minimum contrast
  (`MIN_HL_CONTRAST`, tested). Coloured underline/strikeout get the compensated colour. Model valid
  when night mode is off or the buffer is software-inverted (`bb:getInverse() == 1`); hardware
  night mode (buffer not inverted) falls back to the old drawing. Light palettes are unchanged.
  `Kompensacja.filter_ops` is the single list of filter operations used both by `paintTo` and the tests.

Key constraints baked into the code (don't regress these):

- `_patch_button` deliberately uses `Size.radius.default` (2), **not** `Size.radius.button` (7),
  because KOReader's button highlight-feedback code special-cases `radius == Size.radius.button`;
  the smaller radius keeps buttons on the safe invert path. See the comment above the fn.
- Field mutations use `rawget` / `not self.frame.radius` checks so per-instance overrides set by
  callers win over the theme defaults.
- `Blitbuffer` is required lazily inside functions (`col24` / `col32`), after the FFI is up.
- Dark palettes leave menus and popups to KOReader's own night mode on purpose: recolouring every
  grayscale widget's text is not something a plugin can do safely. Only light palettes tint
  chrome (dark ink on cream stays readable).
- The page filter runs on every `ReaderView` paint: cheap on LCD/OLED, wasteful on e-ink. That is
  why every palette is opt-in and the default is off.
- All sizing goes through `Screen:scaleBySize(...)` / `Size.*` — never hardcode pixel values.

## Palettes (`palettes.lua`)

`Palettes.order = { "papier", "oled", "grafit" }` is the menu order; `Palettes.defs[name]` holds
`label`, `kind` (`multiply` | `invert`), `dark`, `page_bg`, `page_fg`, `ui_bg`, `ui_fg`, `border`,
`accent`, `lift` (`{r,g,b,alpha}` or `nil`). `Palettes.get(name)` returns `nil` for `nil` or an
unknown name. Add a palette by adding a `defs` entry **and** its name to `order`; keep colours in
this file only (it is the single source of truth). The `variant` value stored on devices is the
palette name, so do not rename existing ones.

## Menu / settings contract

`addToMainMenu` registers *KoTheme* under `more_tools` with two entries: the widget-style toggle
(`enabled`) and the reading-colour radio list (`variant`, "Off" = `nil`). Both save + flush the
`LuaSettings`; `onFlushSettings` flushes on app-level flush events. The `enabled` flag is also
read by the separate userpatch `koreader-frontespico` as a kill-switch for its splash — keep the
settings file name (`kotheme.lua`) and key (`enabled`) stable. (`variant` does not affect
frontespico.)

## Coordination with the plugin family

kotheme does **not** take part in `pluginaro` and has no overlay or key bindings. Sibling repos:
`keyreader` (with `visel`), `kopad` (gamepad), `marjenoti`, `textolimiti`, `frontespico`; each is
its own GitHub repo with the family rules in its own `CLAUDE.md`. Its only cross-repo contract is
the `enabled` kill-switch above. The `ReaderView.drawHighlightRect` patch draws every highlight
KOReader paints through that method, whichever plugin created it; keep its fallback to `_orig` so
a bug here never hides them. (keyreader separately replaces `drawXPointerSavedHighlight` — check
both when highlight rendering looks wrong.)

Working copies: develop in `~/utensili/koreader/kotheme`;
`~/modi/koreader/koplugins/kotheme.koplugin` is a submodule checkout of the same repo used for
deployment — pull there after pushing, do not commit there.

## Testing changes

Run `lua tests/kompensacja_test.lua` and `lua tests/patches_test.lua` (plain Lua, no KOReader). The
rest needs a device. Verify manually inside KOReader: restart, trigger a notification / info
popup / button dialog, open a document and highlight text, then switch each reading colour (and
night mode on / off with a dark palette). When touching upstream widget internals, confirm against
the KOReader version noted in the README (tested with 2026.03) — the patches reach into private
structure (e.g. `self.movable[1]` for `InfoMessage`, `ReaderView.paintTo` / `drawHighlightRect`
signatures) that can shift between releases.

## License

AGPL-3.0 (matches KOReader). Keep new files compatible.
