# Specifications

Specification of every established feature. **When a feature's behavior
changes or a new feature is established, update its section here in the
same change.** Binding constraints that must never regress live in
[RULES.md](RULES.md) - this file describes how things WORK.

## S1. Card data layer

- `CardDatabase` (autoload) scans the cdb folders (`res://cdb`, then
  `user://cdb`) at startup and loads EVERY `*.cdb` file found, whatever
  its name and however many there are. All sources are MERGED into one
  unified database, `user://cdb_cache/merged.cdb`: each source is
  attached ALONE (attach, copy, detach), so SQLite's 10-attached-dbs
  limit can never be hit (R13).
- Merge order: `cards.cdb` first, then everything else alphabetically.
  Duplicate card ids resolve to the earlier file (`id` INTEGER PRIMARY
  KEY + INSERT OR IGNORE) - official data is never shadowed.
- Structure check per file against the STANDARD ygopro column set:
  `datas` needs all 11 standard columns; `texts` needs id / name /
  desc (str columns optional - missing ones stay NULL; extra columns
  ignored). Columns are selected BY NAME, so column order differences
  do not corrupt data; corrupt / foreign files are skipped with a
  warning and never break the editor.
- The merge is CACHED: `user://cdb_cache/manifest.json` (source
  path/size/mtime + MERGE_VERSION) lists ONLY the sources that
  actually merged. Unchanged sources open the cache directly (console:
  "cdb: merged cache up to date, opening it directly"); any added /
  removed / changed source - or one skipped last time - rebuilds it
  once (console: "cdb: merged N/M databases"). The manifest is
  deleted before a rebuild and written only after the merge loop
  (never by one-off merges); unreadable or invalid caches rebuild
  themselves. MERGE_VERSION is 2 since round 11 - round 10's merge
  SQL had a string-format bug (`"a(%s)" + "b %s %s" % [...]` formats
  only the second fragment because `%` binds tighter than `+`; the
  concatenation must be parenthesized first, see R13.3), and the
  bump flushes the empty caches that bug produced.
- TEMP views: `all_datas` / `all_texts` select the standard columns
  from the merged tables (R13) - all queries go through them.
- All cards are preloaded into an in-memory cache at startup
  (`_card_cache`, `_name_cache`, `_desc_cache`); runtime lookups are
  dictionary reads.
- Search SQL shape: `SELECT all_datas.id FROM all_datas JOIN all_texts ON
  all_datas.id=all_texts.id WHERE <conditions> GROUP BY all_datas.id
  ORDER BY all_texts.name` (see S3).

## S2. Search pipeline

1. `SearchBox._execute_search` reads every filter control:
   - text + Name/Description tri-states (LIKE / NOT LIKE, OR-combined)
   - OT tri-states (bitmask include / exclude)
   - main type checkboxes Monster/Spell/Trap -> one AND block per checked
     type (type bit + the tab's collector conditions), blocks OR-combined
   - ban tri-states -> collected, but NOT turned into SQL (R1)
2. `SearchConditions` builds the SQL fragments; `SearchQueryExecutor`
   executes with a per-SQL-string cache.
3. `SearchBox._filter_ban_states` filters the returned ids in memory
   against the active ban list table (include: keep ids whose state is
   included; exclude-only: drop ids whose state is excluded; ids outside
   the list count as unlimited=3).
4. `search_finished(ids)` is emitted; consumers: result count label,
   VisualGrid.set_results (virtual grid refresh), (popup copy also
   forwards to the grid).
5. Every user change of any filter control re-runs the search while the
   master search toggle is on; filter state changes also emit
   `state_changed_by_user` for the popup sync (R4).

## S3. Search UI

- Foldable filter groups (FoldableContainer); text row; master search
  toggle; Monster/Spell/Trap checkboxes + tab strip switching the visible
  panel; per-tab filter controls (OptionButton compare modes, LineEdit
  values, tri-state grids for attributes / races / subtypes / link
  arrows); ban tri-states (Banned / Limited / Semi-Limited); OT
  tri-states (OCG / TCG / ...).
- Tri-state buttons cycle OFF -> include (+) -> exclude (-) -> OFF, with
  tinted backgrounds per state and theme-aware colors; filter button
  labels are trim-able (`text_overrun_behavior`).
- Ban list selection: MenuButton in the deck AND search status bars;
  changing it persists and refreshes searches/deck rules.

## S4. Search results grid (VisualGrid)

- Virtual grid: up to 7 rows x 12 columns of live card slots; results
  beyond the window are virtual - scrolling shifts result indices into
  the slots (delta-row updates for single-row scrolls, full refresh for
  jumps).
- Custom VScrollBar (row steps); mouse wheel + keyboard navigation with
  focus frames; focused-card edge navigation scrolls the grid and keeps
  focus on the cards.
- Sorting: independent search-side sort (key + direction) applied to the
  result data; deck side has its own.
- Availability: results that cannot be added anymore (limits reached)
  are darkened via the availability checker from DeckEditor.
- Thumbnail loading is range-limited: only the visible window + buffer
  (~100 ids) is kept loading; scrolling drops out-of-range loads
  (`CardThumbnailLoader.set_active_range`).

## S5. Card preview

- Hover any card -> `update_preview(card_data)`; same card re-hover does
  nothing.
- Image: `card_preview_texture.gd` - aspect-locked growth (R8) + flip
  reveal animation (R7).
- Badges bar (right of the image, vertical, scrollable): level / rank
  (rank icon for xyz), pendulum scale (single number: max of both
  scales), link arrows 3x3 grid with active highlighting + count,
  attribute + race, spell / trap attribute + type. Visibility per card
  kind; textures via ThemeManager with default-theme fallback.
- Header: card name (RichTextLabel, god-card BBCode effects: Obelisk
  shake/blue, Slifer wave/red, Ra pulse/gold) + ATK/DEF row (hidden DEF
  for links, "?" for negative). Header self_modulate tinted by card type
  (god cards / link / xyz / synchro / fusion / ritual / spell / trap /
  token / normal / effect).
- Description: RichTextLabel (fit_content, wheel passed to the outer
  ScrollContainer), focusable with bright focus frame + keyboard
  scrolling (Up/Down/PageUp/PageDown/Home/End).
- Panel colors (ATK/DEF box, description backdrop) follow theme
  brightness on theme change.
- Fixed alphas: R2 (panel 0) and R3 (badges 1). Description alpha =
  theme `desc_alpha`.

## S6. Deck editing

- Zones: main (max 60) / extra (max 15) / side (max 15). Adds from search
  results auto-zone by card type (fusion/synchro/xyz/link -> extra);
  right click -> side.
- Deck rules (`DeckRules`): 3-copy rule, zone caps, ban list limits
  (alias-aware).
- Layout modes: tabs (Main/Extra/Side) or combined side-by-side zones
  (main+side, main+extra, side+extra, all) - selector in the deck status
  bar, persisted (`deck_layout`).
- Deck cards: click to remove (with confirmation-less removal + undo-able
  via re-adding), ban/OT tags, hover -> preview, keyboard navigable.
- Deck toolbar: New, Clear, Save, Save As, Rename (+ deck selector);
  themed modals for names and overwrite confirmation.
- Status bars: deck zone counts, type badges + bar chart counters
  (per type), sort controls, layout selector, ban list menu, Settings
  button; search status bar: result count, sort, ban list menu.

## S7. .ydk deck files

- Standard YGOPRO format (`#main` / `#extra` / `#side`, one id per line).
- Deck dir: `user://decks` if present (bundled example decks are copied
  there on first run), else `res://deck`.
- List / load / save / rename / delete via `YdkParser`; names sanitized;
  `decks_changed` signal refreshes the selector.

## S8. Search box popup mode

Exact spec: see R4. Implementation lives in `DeckEditor.gd`
(`_set_search_box_mode` / `_build_search_popup` / `_sync_search_state` /
`_update_search_open_button` / `_wire_popup_header_drag` /
`_style_popup_background`) + `SearchBox.capture_state` / `apply_state`.

## S9. Themes

- Registry scan of `assets/themes/` + `user://themes/` (folders with
  exactly one `.tres`); re-scan when the settings dialog opens; the
  current theme survives rescan or falls back to default.
- The Theme resource is assigned to the scene root (propagates into
  windows); texture lookups fall back to the default theme by path;
  lookups are cached per theme.
- `theme.cfg`: `name`, `dark`, `panel_alpha`, `desc_alpha` (R2/R3 fixed).
- Theme consumers react to `ThemeManager.theme_changed`: panel alphas,
  counter chips, type badges, popup background, TriStateButtons colors,
  preview internal panels, settings dialog hints.
- Full authoring guide: `docs/themes.md`; structure doc:
  `assets/themes/_.md`.

## S10. Wallpapers

- Layer inserted as first child of the scene root (full rect, mouse
  ignore); rebuilt on wallpaper change; dim overlay on top (persisted
  0-85%).
- Registry: folders in `assets/wallpapers/` + `user://wallpapers/` with
  `wallpaper.tscn` and/or `wallpaper.cfg`; five content types (scene /
  panel / image / video / shader); fallback to a flat dark panel on
  failure (R5).
- Full authoring guide: `docs/wallpapers.md`; `assets/wallpapers/_.md`.

## S11. Splitter containers

- Two nested `CustomSplitContainer`s structure the layout (preview |
  workspace; deck | search) - contract in R6.
- The search header split is a built-in VSplitContainer.
- Splitters lockable via settings (mouse_filter).

## S12. Audio

- Background music: single player, track list from
  `assets/audio/music/` + `user://audio/music/` (+ built-in ambient),
  volume / on-off persisted. EVERY music track is forced to loop at
  load time (`AudioManager._force_music_loop`, R14) - the static
  loaders default to loop OFF and import options are unreliable, so
  the loop flag is set explicitly for ogg / mp3 / wav.
- Interface sounds: global click (every Button press) + hover via
  scene-tree node hooks, add/remove/focus events; volume / on-off
  persisted; `assets/audio/sfx/` overrides by file stem. SFX are
  one-shot (never looped).

## S13. Settings

- `AppSettings`: `user://settings.cfg`, plain key=value lines, saved on
  every change. Full key table: `docs/configuration.md`.
- Settings dialog (themed, in-scene, backdrop click / Esc to close):
  Theme, Wallpaper + dim, Audio, Search box mode, Panels (splitter
  lock), UI sizes (preview text size, preview icons scale, card
  thumbnail scale). Card images folder picked from the deck header
  ("Images" button).

## S14. Keyboard navigation

- Focusable regions with bright focus frames: deck grids, search results
  grid, card description.
- Arrows walk cards; edge navigation scrolls the virtual grid and keeps
  focus; at scroll limits the events leave the grid so focus flows
  between regions; PageUp/Down/Home/End scroll; wheel scrolls.
- Description keyboard scrolling with focus frame (S5).

## S15. Home menu scene
`scenes/Home.tscn` is the app's main scene (project.godot). Wallpaper
layer + theme panelling like the editor; three buttons: Deck Editor
(scene switch), Duel Server (opens ServerSettingsDialog), Quit. The
wallpaper layer is REPARENTED to the tree root on every scene switch
(the WallpaperManager attaches it exactly once at startup - without
the hand-off the next scene would lose its background); the same
hand-off lives in DeckEditor's Menu button and the duel scene's Menu.

## S16. Duel Server dialog (server_settings_dialog.gd)
EDOPro-inspired in-scene modal overlay (NOT a Window - same pattern as
the settings dialog, rule R9.3). Shared player fields (nickname +
deck dropdown with Refresh), Host/Join tabs (port, room password /
IP, port), duel rules (duel MODE dropdown - see S20 - with the
tag-only partner-deck dropdown, format dropdown with data values
MR5/MR4/MR3/MR1/GOAT/SPEED/RUSH, LP, starting hand, draw per turn,
first-turn-attack + no-shuffle flags). Persists via AppSettings keys
`duel_*` (see docs/duels.md). API: `open()/close()`, signals
`start_duel_requested(config)` + `cancelled`; the config keys are the
contract consumed by DuelDriver.setup (docs/duels.md documents the
user-facing side).

## S17. Duel engine bridge (gd_ocg GDExtension)
ygopro-core (OCG API v11) statically linked (with its Lua 5.4 compiled
AS C++ for stack unwinding) into `bin/libgd_ocg.so` through the Rust
crate `rust-extension/gd_ocg` (godot-rust/gdext, api-4-6, lean class
set). GDScript must NEVER reference the `OcgDuel` type name directly -
`DuelDriver` instantiates it via `ClassDB.instantiate("OcgDuel")` so
every script still parses when the binary is missing (other
platforms). The extension auto-answers nothing - all duel logic lives
in the GDScript layer. Rebuild: `rust-extension/build.sh` (see
rust-extension/_.md). The card DB is fed from the merged cdb cache
(CardDatabase.get_ocg_feed_arrays -> OcgDuel.feed_cards_batch); raw
cdb level packing is split in Rust (level/lscale/rscale) exactly like
the preview does; link markers come from the def column for TYPE_LINK.

## S18. Duel message wire format
OcgDuel.get_message() buffers are a sequence of `[u32 size][u8 id]
[payload...]` LITTLE-ENDIAN packets (NOT the classic back-to-back
stream). Formats were verified line-by-line against the ygopro-core
master writers (playerop/processor/field/operations/card/duel .cpp):
locations come as loc_info (con u8, loc u8, seq u32, pos u32) in
MOVE/SET/SUMMONING/CHAINING handler/ATTACK/BATTLE and the
select-card entry (code u32 + loc_info), but the idle/battle
COMMAND lists use a SHORT entry (code u32, con u8, loc u8, seq u32 -
NO position) with chains adding desc u64 + mode u8, battle
attackable being code u32 + con u8 + loc u8 + seq u8 + direct u8,
tribute entries short + release u8, confirm_cards being u8 player +
short entries, CHAINING trigger being con u8 + loc u8 + seq u32, and
FIELD_DISABLED one combined u32 (P0 mask low 16, P1 high 16).
Responses (DuelMessages.resp_*): idle/battle commands
`(index << 16) | command` (0 summon, 1 spsummon... 6 to bp, 7 to ep;
battle: 0 activate chain, 1 attack, 2 to m2, 3 to ep), card lists
use the core's ProgressiveBuffer layout `[i32 type=0][u32 count]
[u32 indices...]` (empty list = confirm-without-picks for min==0,
i32 -1 = cancel), unselect_card `[i32 1][i32 index]` per round,
zones per pick `(owner_con u8, loc u8, seq u8)` triples (bit layout
of the place flag: bits 0-6 own mzone, 8-15 own szone, 16-31
opponent's), counters u16 per card, announce race u64 / others i32.
The core emits NO MSG_START/UPDATE_DATA/UPDATE_CARD - the client
mirrors the board from the event stream and queries (QUERY_BASIC/
QUERY_FULL flag sets, tuple format `u16 size + u32 flag + payload`
ending at QUERY_END; QUERY_IS_PUBLIC is ALWAYS written regardless
of flags). Extra monster zones: physical left = P0's mzone seq 5 =
P1's seq 6 (is_location_useable conflicts 0-seq-5 with 1-seq-6), so
the shared row renders ONE clickable tile serving both players'
mirrored slots and picks resolve to the ASKED player's slot.

## S19. Duel scene (scenes/Duel.tscn + gdscripts/duel/*)
Splitter (CustomSplitContainer, same behavior rules R6) with the deck
editor's CardPreview instance (R2 alpha-0 rule applies) and the 3D
pane (SubViewportContainer + SubViewport own world). Board state
mirror = DuelState (slots identified by con/loc/seq; deck lists use
seq 0 = top/back, 1 = bottom/front; cards remember their pile move
REASON for the grave/banished viewer); DuelDriver runs the engine and
is the ONLY code allowed to talk to the extension. Dummy practice
opponent: idle/battle prompts answered to-EP/first-valid; other
player-1 selects use the core's DUEL_SIMPLE_AI flag. The EVENT
TIMELINE in duel_scene.gd plays parsed events back in order (turn /
phase banners via duel_banner_vfx.gd, staggered draw deals, move
arcs that spawn at the source) with per-event holds; the prompt UI
presents only after the playback drained. The 3D view owns the
dynamic hand layout (central alignment, preferred separation until
the pane's visible width runs out, then shrink into overlap -
recomputed on every viewport resize for realtime splitter response),
the camera (reference view: fov 45, ~53 deg down, look target biased
toward the near player; distance iteratively re-fit so the whole
field incl. the near hand fits any pane aspect), the outlined square
zone tiles + pile name/count badges, the card pose rules (face-down =
cover-up, piles: deck/extra cover-up + grave/banished art-up, hand =
standing + per-frame camera-facing billboard), per-card single tween
slots (new animations replace running ones - never conflict), the
reveal overlay (cover flip first - same spirit as rule R7) and the
VFX/custom registry (scenes/duel/vfx/custom/<event>.tscn overrides).
HUD: LP plates, turn / phase line, the ALWAYS-VISIBLE phase button
bar between the fields (DP/SP/M1/BP/M2/EP - BP/M2/EP answer the live
idle/battle prompt; B/M/E keys), the status line and the prompt bar at
the TOP of the view (the bottom belongs to the hand). Card
interactions: the hover_on-style ACTION PANEL at the card (summon /
sp summon / activate / set / def-set / attack / view icon buttons -
only engine-allowed actions), pile context menus (View + Shuffle for
the own deck in Main Phase, engine command 8) opening the HORIZONTAL
pile viewer popup (reasons for grave/banished; covers for deck +
opponent's extra). PRIVACY: hidden cards never preview; only the top
card of a pile is hoverable/clickable; deck tops never preview.
Formats are pre-Pendulum only (rule R15). Videos:
videos/<passcode>-summon|attack.ogv + user://videos/registry.json,
click-skippable, non-blocking. Keyboard: Tab/arrows/Enter focus +
Escape. Panel positions = camera.unproject of the card, scaled
into pane coordinates.

## S20. Duel modes (single / tag / self)
The setup dialog's "Duel mode" picks the practice duel layout; the
config key `mode` (`single` / `tag` / `self`, constants + labels in
DuelConstants MODE_*) flows through DuelSession into DuelDriver.setup.

- **SINGLE**: the classic 1 vs 1. Both sides play the selected deck;
  player 0 is local, player 1 auto-played (idle/battle answered by
  the driver's dummy, complex selects by the core's
  DUEL_SIMPLE_AI flag).
- **TAG (2 vs 2, Tag Force style)**: the core's real tag-duel
  semantics - OCG_NewCardInfo `duelist 1` cards land in a team's
  tag-partner lists (`extra_lists_main/hand/extra`); each TEAM (0/1)
  shares one field + LP; on every NEW_TURN past the first the core
  emits MSG_TAG_SWAP for the turn team (u8 player, u32 main/extra/
  extra_p/hand counts, u32 decktop, then hand (code,pos) pairs, then
  extra (code,pos) pairs - DuelMessages parses it, DuelState mirrors
  it: new hand/extra from the contents, new deck as face-down
  placeholders that MSG_DRAW assigns real codes to; active_duelist
  flips per team). Team 0 = the local team: BOTH of its duelists are
  played by the user (prompts stay addressed to player 0). Team 1
  stays fully auto-played. Deck feeding: duelist 0 = the selected
  deck, duelist 1 = the partner deck (config partner_deck_path,
  default = the selected deck) for BOTH teams.
- **SELF**: the user plays both sides. DUEL_SIMPLE_AI is NOT set (the
  core would eat player 1's selects); the driver routes EVERY prompt
  to the UI; DuelState.reveal_all keeps both hands face-up; on every
  NEW_TURN the 3D view swings around the field (animated orbit, ~0.6s,
  perspective mirrored in the camera fit) so the turn player sits at
  the near side. Zone-selection flags (SELECT_PLACE/DISFIELD) are
  decoded relative to the ASKED player (set_zone_selection's
  for_player) because the core builds the disabled mask from that
  player's perspective; responses stay absolute (con/loc/seq). The
  setup dialog shows an "Opponent deck" row for self duels (persisted
  as duel_opponent_deck_name, kept separate from the tag
  duel_partner_deck_name): the driver feeds it to player 1 (default =
  the same deck), and the HUD plates show the two deck names so the
  sides stay distinguishable while the view flips.
- HUD/status/verdicts are mode-aware: team plates show "You &
  Partner" vs "Opponents A & B" with the active duelist in the turn
  line, self mode labels the sides "(A)/(B)" and every verdict says
  which side/team won.
