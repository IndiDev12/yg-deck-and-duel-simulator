# Project rules

Binding rules for the deck editor. Every rule here was explicitly agreed
with the project owner - violating one is a regression even if the code
"works". **When a new rule is agreed, add it here in the same change**
(and reference it from `CHECKPOINT.md`).

## R1. Ban filters never touch the SQL

Ban-list filtering (Banned / Limited / Semi-Limited tri-states) is applied
IN MEMORY after the search query (`SearchBox._filter_ban_states`).
Generating SQL with one term per card id (OR chains for includes, `!=`
AND chains for excludes) froze the editor for 1-2 minutes when include
and exclude were combined - never reintroduce that shape
(`SearchConditions.gd` carries a reminder note).

## R2. CardPreview panel alpha is always 0

The CardPreview root panel's `self_modulate` alpha is ALWAYS 0 (fully
transparent) in every theme, in both `DeckEditor.tscn` and
`card_preview.tscn`, and at runtime (`DeckEditor._apply_theme_panelling`
hardcodes it). The panel background must never become visible; only the
badges bar, name header and description inside it show.

## R3. Preview properties badges alpha is always 1

The `CardProperiesBadgesBar` and its badge panels are ALWAYS fully opaque
(`self_modulate` alpha 1) in every theme, so the badge icons stay clearly
visible. Not themeable (no `badges_alpha` cfg key anymore).

## R4. Search box popup mode - exact spec

When the search box mode is POPUP:

1. The DOCKED search box stays in the scene tree, HIDDEN.
2. Its original place is taken by a wide "Card Search" button
   (expand-fill, icon + text, tooltip). Its label must be TRIM-ABLE:
   `text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS` so it
   shrinks with an ellipsis on narrow columns.
3. Clicking the button opens a borderless themed Window containing a
   SYNCED COPY of the whole search box inside a vertical ScrollContainer.
4. The popup window has an in-content themed header ("Card Search" title)
   with the Close button INSIDE the header, on the right. The header is
   also the window drag grip.
5. Closing the popup only HIDES it (button re-opens it, filters kept).
   Only the Settings switch returns to panel mode.
6. Every filter change in the popup is mirrored into the docked box via
   signal-free state capture/apply (`SearchBox.capture_state` /
   `apply_state`) so both stay in sync and switching modes loses nothing.
7. The popup background is a solid themed backdrop (desktop never shows
   through), restyled on theme changes.

## R5. Wallpaper system rules

1. The preferred wallpaper form is a REAL UI scene (`wallpaper.tscn`,
   e.g. the bundled crimson-glow Panel) instanced behind the editor - not
   a texture on a generated node.
2. `wallpaper.cfg` is a GUIDE (display name, description, content
   pointers) - it must keep supporting ALL FIVE content types:
   scene / panel / image / video (.ogv) / shader (canvas_item + TIME).
3. The registry must pick up any wallpaper folder dropped into
   `assets/wallpapers/` or `user://wallpapers/` when the settings dialog
   reopens.
4. A dim overlay (0-85%) always sits between the wallpaper and the UI.

## R6. CustomSplitContainer behavior contract

`custom_split_container.gd` is a Godot 4.6 port of a Godot 3.x splitter.
It must keep: side-by-side full-height layout of VISIBLE children only,
colored splitter bars with hover highlight + H-resize cursor, draggable
bars with extra grab padding, minimum-size clamping (children never shrink
below their minimums), drag ratio persistence across window resizes, and
automatic re-flow when children are added / removed / hidden. The
"Lock panel splitters" setting works by setting mouse_filter to IGNORE.

## R7. Card preview flip animation

1. Every reveal STARTS face-down on the card back cover
   (`textures/card_covers/cover.jpg`), then flips over to reveal the face
   ("turning the card over"), with a short face-down beat first.
2. Hovering a NEW card while a flip is still running kills the tween and
   starts a FRESH flip from the FIRST frame - never a hard cut to the end
   state.
3. Re-hovering the card that is already fully shown does nothing.

## R8. Preview card growth

The preview card image keeps its 24:35 aspect ratio: its height follows
the preview pane width (`width / ratio`). The height is capped at what
the pane can really offer (pane height minus the CardInfo minimum), so
the card keeps growing with the pane width until it fills the pane - it
must never stop at an arbitrary fraction of the viewport, and never
shrink below the base 120x175 minimum from the scene.

## R9. Theme system rules

1. A theme = folder in `assets/themes/` or `user://themes/` with exactly
   one `*.tres` Theme resource, optional `theme.cfg`
   (`name`, `dark`, `panel_alpha`, `desc_alpha`), and `textures/`
   overrides falling back to the `default` theme by identical path.
2. `panel_alpha` / `desc_alpha` are themeable; R2/R3 alphas are not.
3. Never assign `Window.theme` directly anywhere - popup windows inherit
   the theme from the scene root; an explicit Window theme breaks that.
4. All contrast helpers key off `dark` (explicit cfg key or
   auto-detected from the Panel background luminance).

## R10. Documentation and folder hygiene

1. Every asset / docs folder carries a `_.md` describing its contents -
   keep them updated when the folders change.
2. User-facing how-to / configuration docs live in `docs/`.
3. Agent-facing map / specs / rules / checkpoint live in `AGENT/`.
4. Scratch working notes go to `AGENT/_temp_md/` (see its `_.md`), never
   into docs or specs.
5. When a new spec or rule is agreed, update
   `AGENT/SPECIFICATIONS.md` / `AGENT/RULES.md` and `AGENT/CHECKPOINT.md`
   in the same change.

## R11. Delivery packaging

Deliveries are complete ZIP archives of the project (e.g.
`Deck-Editor-round<N>.zip`) that must download and extract cleanly - the
owner tests locally in the Godot 4.6 editor. Keep the archive
self-contained (project file, scenes, scripts, assets, cdb, lflist,
docs; no `.godot/` cache, no `.git/`).

## R12. Data / environment facts

- Godot 4.6, GL Compatibility renderer, GDScript only (no C#).
- Card data: ygopro `cdb` databases queried through godot-sqlite; every
  `*.cdb` in the cdb folders is loaded and merged (R13); all cards
  preloaded into memory at startup.
- Ban lists: `lflist.conf` (classic + fork formats); card limits respect
  the cdb `alias` field (alternate arts share limits).
- Card images: external pics folder (`<id>.jpg` / `.png`), async loaded,
  LRU cached, card cover fallback.
- The project is iterated in rounds: implement -> owner tests locally ->
  feedback -> fix. Regressions reported by the owner take priority.

## R13. Card database folder scanning

1. EVERY `*.cdb` file in `res://cdb/` and `user://cdb/` is loaded at
   startup, whatever its file name and HOWEVER MANY there are - no
   name is hardcoded except the PREFERENCE for `cards.cdb` to be
   merged FIRST (so it wins duplicate card ids).
2. SQLite allows at most 10 ATTACHed databases per connection, so the
   files are NEVER all attached at once: all sources are MERGED into
   one unified database (`user://cdb_cache/merged.cdb`), each source
   attached ALONE (attach, copy, detach) - the limit can never be
   reached. The merge is CACHED: the manifest (path/size/mtime +
   MERGE_VERSION) lists ONLY the sources that ACTUALLY merged, so it
   re-runs when a source file was added, removed, changed - or was
   skipped last time (a transient failure like a locked file is
   retried, never cached). A half-finished merge is never treated as
   complete: the manifest is deleted first, written only after the
   merge loop, and never by one-off merges. When MERGE LOGIC changes,
   bump MERGE_VERSION so existing caches rebuild once.
3. SQL built from concatenated string fragments must be PARENTHESIZED
   before the GDScript `%` format operator is applied - `%` binds
   TIGHTER than `+`, so `"a(%s)" + "b %s" % [...]` formats only the
   second fragment and leaks a raw `%s` into the query (round 11's
   bug). Write `("a(%s)" + "b %s") % [...]`.
4. Structure check against the STANDARD ygopro column set (constants,
   not anchored to any one file): `datas` needs all standard columns,
   `texts` needs id/name/desc (str columns optional, extra columns
   ignored). Columns are selected BY NAME, so column order differences
   cannot corrupt data. A file that is corrupt, not a database, or
   lacks the required columns is SKIPPED with a warning - it must
   never block or corrupt the editor.
5. On file-name conflicts between the folders, `res://cdb/` wins.
6. All queries go through the `all_datas` / `all_texts` TEMP views
   over the merged tables.

## R14. Background music always loops

Every music track - built-in, imported project file, or loose
`user://` file, ogg / mp3 / wav - is forced to LOOP at load time
(`AudioManager._force_music_loop`). Never rely on the file's own or
the import system's loop settings. SFX stay one-shot (never looped).

## R15. Duel formats are pre-Pendulum only

The duel setup offers ONLY rule sets from BEFORE the Pendulum era:
GOAT (2005), Master Rule 1 (2000) and Master Rule 3 (2011). The field
is the classic 5 monster / 5 spell zone layout per player - NO extra
monster zones, no pendulum zones. The MR4/MR5 presets stay in
`DuelConstants.FORMAT_FLAGS` for future rounds but must not appear in
the setup dialog until the owner asks for them.

## R15. Duel resource management (round 22, owner-mandated)

1. Board card meshes use the DOWNSCALED textures
   (`ThumbnailLoader.get_texture_small`, 176x256); full-size
   `get_texture` stays reserved for the deck editor grid, the card
   preview and the center reveal. A duel NEVER decodes a full-size
   image just to show a card on the field.
2. Card art loads LAZILY: a card's texture is requested only when its
   face can be seen (viewed side's hand, face-up board cards) or when
   it is about to be revealed. Deck piles stay cover-only. Prefetch
   per sync: viewed hand + both extra decks + the top 3 of each deck.
3. The duel engine is fed ONLY the ydk decks' cards (+ alias targets
   + every token) via `CardDatabase.get_ocg_feed_arrays_for` - never
   the whole cdb.
4. The CLIENT shuffles the ydk before feeding and mirrors the SAME
   order (verified at the C level: the core never shuffles a fed
   deck; feeding [S1, S0, S2...] with seq 0..N makes the engine list
   == the mirror; draws pop the mirror's back). Shuffle effects
   resync via query. NOBODY shuffles decks or hands manually - the
   manual Shuffle Deck entry and the dummy's shuffle answer are
   forbidden.
5. Every dummy (practice opponent) response must be VALID - a rejected
   answer makes the core reply MSG_RETRY in a loop (the reported
   zone-pick freeze). Formats verified with build-ocg/hang/game_core.
