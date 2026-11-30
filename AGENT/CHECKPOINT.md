# Checkpoint

THE status file of the project: what is established, what is next, and
what needs checking right now. Update it in the same change as the work
it describes.

## Current state

Round 25 delivered - THE FREEZE ROUND. Every report from the owner's
checklist was root-caused with a REAL Godot runtime harness this round
(a downloaded Godot 4.6 binary runs the actual Duel scene headlessly
and under Xvfb for screenshots - static checks are no longer the only
verification):

1. THE ENGINE FREEZE (summon / set / activate zone pick, "not even
   able to cancel") - root cause found and fixed. DuelState.
   decode_location ASSIGNED the block size to the cursor
   (`pos = _advance_block(...)` instead of `pos += ...`): the walk
   jumped to a garbage offset inside the query buffer and looped
   FOREVER between two offsets, allocating a Dictionary per pass
   (~50 MB/s). The main thread never returned - the app froze and
   swelled until dead. It triggered whenever a zone query returned a
   card block followed by more slots - i.e. right after a summon /
   set / activate, EXACTLY the owner's repro. The parser is now
   forward-only and hardened: wire-read element counts are clamped to
   the remaining bytes, unknown tuples can never move the cursor
   backwards, and DuelDriver.pump counts EVERY loop pass (the
   dummy-answer path used to be unbounded too).
2. TURN-1 HAND CARDS DEAD (every drawn card but the first): the
   opening hand REUSES the views created for the deck pile - and deck
   burial had set clickable=false on all but the top card. The views
   kept that flag when they moved to the hand. Interactivity is now
   derived from the card's LOCATION (hand = face-visible side, field =
   always, piles = top only).
3. HOVER FLICKER (preview never stayed up): three stacked causes -
   the hover lift moved the whole node (collider included), same-value
   transform writes still fired re-syncs, and Godot's per-frame repick
   grazes the leaned hand colliders' top edge. Now: the lift moves a
   visual-only child, transform writes happen only on real changes,
   and a bogus mouse_exited for a card the verification ray still hits
   is ignored.
4. ZONE CLICKS SWALLOWED: the standing hand formed a collider wall
   between the camera and the near rows - during a ZONE selection the
   hand stops picking entirely, so every highlighted tile is reachable.
5. THE FIELD REWORK (the owner's mat spec): the far field is the near
   field ROTATED 180 DEGREES (a clone - each player's deck on their
   OWN right like a real table; it was a mirror before), the main
   monster / spell-trap zones are SQUARES with the card's LENGTH as
   their side (0.91) and every other zone is exactly the card mesh
   footprint (0.63 x 0.91), small gaps separate every zone (grave and
   banished no longer intersect), the shared extra monster zones sit
   inside a widened center strip under the floating phase console,
   the phase pills read LEFT-TO-RIGHT SP DP M1 BP M2 EP from the
   viewer (the console's local +X is screen-left after look_at), and
   the camera fit guards cover the hands' full extents.
6. POPUPS: a ScrollContainer reports a min width of 0, so both
   thumbnail popups collapsed to their header and hid the cards behind
   a scrollbar - now the width comes from the ROW's combined minimum
   size (expand with the content, scroll only at the pane boundary,
   badges trim instead of clipping).
7. THE FAR HAND STANDS: both hands share ONE recline angle (taken
   from the perspective row) - the opponent's hand used to derive its
   pitch from its own much steeper camera angle and lay almost flat.
   The hand scale uses the camera-space DEPTH (the euclidean distance
   over-scaled the row off-screen on a pitched camera).
8. PUZZLE MODE FIXED (it was dead on arrival): the decoder freeze
   killed it at boot, and the placement tuples passed the controller
   as the sequence and the sequence as the position (two monsters on
   one slot). It boots and plays 140+ turns flat-memory now.
9. Grave / banish messages: EVERY card sent to a public pile announces
   the full reason on the status line (hand limit, fusion material,
   tribute, cost, battle, rules...) - the reason matrix was already
   complete; now it is VISIBLE per event, not only in the pile viewer.
10. Self-duel response windows: the popup title names the RESPONDING
    side ("B may respond") - trigger effects of the non-turn side are
    legal in these windows even when they are not quick effects.
11. ocgapi-rust - the INTERPRETER MILESTONE landed: src/interpreter.rs
    (mlua vendored Lua 5.4, faithful interpreter.cpp/h + lua_obj.h
    port: card-script loading with the c<code> table + alias window,
    userdata model, function-handle registry, call/coroutine paths) +
    src/scriptlib.rs (91 Lua functions: Duel / Card / Effect / Group /
    Debug with the exact scriptlib.h unpacking errors). 28 tests with
    --features scripts, 17 without; the scriptless pipeline stays
    green; PORTING_STATUS.md tracks the remaining ~150 scriptlib
    functions + operations + chain solving.

Verification this round: godot --headless TestDuel (single GOAT + self
mode): RESULT PASS, 0 retries, 0 core errors, mouse hover + context
menu + zone pick + summon flow all true; DUEL_TEST_MODE=puzzle plays
140+ turns at flat ~400 MB (was +50 MB/s to OOM); real screenshots
under Xvfb verified the mat, the popups and the zone highlights.

Round 23 delivered (all rounds: implement -> owner tests locally in the
Godot 4.6 editor -> feedback -> fix): the FORMAT-DRIVEN 3D zone grid,
the always-on-top pile counters, the 3D billboard phase console, the
centered response popup with location badges, the complete ocgapi
reason texts, and the fixed-projected-size hand:

1. FORMAT-DRIVEN ZONE GRID (duel_view_3d.gd + DuelConstants.
   layout_for_flags + the setup dialog): every offered format builds
   its own mat - monster + spell/trap rows of SQUARE zones (5 columns,
   3 in Speed Duel); LEFT corner column = field zone (monster row
   depth) + pendulum-left tile (spell row depth, Pendulum era only) +
   EXTRA pile at the BACK corner (behind the spell row); RIGHT column
   = BANISHED (toward the center, in front of the graveyard) + GRAVE
   (monster row depth, in front of the deck) + pendulum-right tile
   (spell row depth) + DECK at the BACK corner (behind the last
   spell/trap zone); LINK formats (MR4/MR5) place the two shared
   EXTRA MONSTER zones in the center strip IN FRONT OF the fourth
   monster column of each side and mark the OUTER spell/trap zones as
   the pendulum zones (P badges, no dedicated tiles); the pendulum-era
   formats keep DEDICATED pendulum tiles. The setup dialog now offers
   every format: GOAT / MR1 / MR3 (2014, Pendulum era) / MR4 (Link) /
   MR5 / SPEED.
2. PILE STACK COUNTERS: every deck / extra / grave / banished tile
   carries a centered label with the live card count - billboarded
   (BILLBOARD_ENABLED), drawn WITHOUT the depth test and above every
   mesh (render priority), so the count reads THROUGH the pile from
   whichever angle, like a holographic counter.
3. 3D BILLBOARD PHASE CONSOLE (duel_view_3d.gd): the 2D phase bar is
   GONE - six REAL 3D pill buttons (SP / DP / M1 / BP / M2 / EP) float
   between the fields, face the camera from either side (self mode
   swings the view every turn) and are picked through real 3D physics
   (hover highlights the pill, clicks drive the engine exactly when
   the idle / battle prompts allow; B / M / E keys kept). The console
   height keeps every mat-level click path clear (monster-row rays
   pass over it, extra-monster-zone rays pass under it).
4. RESPONSE POPUP (duel_response_popup.gd): "a card can be activated
   in response" is a CENTERED popup - one THUMBNAIL per activatable
   card with an overlay BADGE at the bottom of each thumbnail telling
   WHERE the card is (whose hand / monster zone / spell zone /
   graveyard ...), plus the Pass button (forced activations show the
   note instead). It expands horizontally with its content and, once
   it touches the pane boundary (padding), the horizontal scroll
   carries the rest - the pile viewer got the same sizing rule (no
   more fixed 820px cap).
5. COMPLETE ocgapi REASON TEXTS (DuelConstants.reason_text): the
   missing bits were added (REASON_RULE / REASON_MATERIAL /
   REASON_CONTROL) and the whole matrix is covered in priority order -
   the hand-limit discard reads "Discarded (hand limit)" (RULE|
   DISCARD), each material kind reads its own message, rule-sent
   cards read "by the game rules", and so on (30+ combinations
   verified by console_reason_check).
6. FIXED-PROJECTED-SIZE HAND: the hand row keeps its MAX separation
   (0.11 card-edge gap) until the pane runs out of space, then
   compresses in REAL TIME while the splitter slides - and the row
   (cards + gaps) is measured at a reference camera distance and
   scaled with the LIVE distance, so the hand stays EXACTLY the same
   size on screen while the field shrinks / grows with the pane.
7. HAND-BOX PREVIEW RULE: a HAND card's contextual action box opens
   WITHOUT the framed card preview (the hand is right there) - just
   the action icons.
8. Hand interaction + zone picking stay fixed (round 22's shared
   rotation + verified dummy answers) - the headless TestDuel clicks
   a hand card, opens the panel, summons and picks the zone through
   the real mouse pipeline with ZERO retries, and the opponent hand
   keeps the projection rotation with the cover toward the camera.
9. New headless suites: format_check (550 checks - every format's
   zone grid, counters, console), response_popup_check (popup live +
   synthetic badges / boundary scroll), console_reason_check (the 3D
   pill click through the mouse pipeline + the reason matrix); the
   TestDuel seed is fixed so the mouse-pick stages are deterministic.

## Needs checking (owner verification list for Round 23)

1. Formats: start duels in each offered format - GOAT / MR1 look like
   the classic pre-Pendulum mat; MR3 (Pendulum era) adds the two
   DEDICATED pendulum tiles at the ends of the spell row (between the
   field zone + extra deck, and the graveyard + deck); MR4 / MR5 (Link)
   show the two shared extra monster zones in front of the 4th monster
   column and P badges on the outer spell/trap zones (no dedicated
   pendulum tiles); SPEED has 3 columns.
2. Piles sit in the new corners: deck + extra BEHIND the spell row,
   graveyard in front of the deck, banished in front of the graveyard,
   field zone at the monster row depth. Every pile shows its live
   COUNT in the zone center - visible THROUGH the pile, from any
   angle (billboarded, no depth test).
3. Phase buttons: the pills FLOAT between the fields as real 3D
   objects and keep facing your view (they flip with the camera in
   self mode); hover highlights, click enters Battle / Main 2 / ends
   the turn exactly when the engine allows; B / M / E keys still work.
4. Hand: drag the splitter - the field shrinks / grows but your hand
   cards keep their exact size on screen; the separation stays at max
   until the pane runs out of space, then compresses live.
5. Hand cards: click one - the contextual box is JUST the action
   icons (no card preview inside); every hand card still reacts
   (round-22 fix) and summons still pick zones without any freeze.
6. When a card can be activated in response, the popup shows the
   activatable cards' THUMBNAILS with a location badge at the bottom
   of each (whose hand / zone it is on) + Pass; forced activations
   show the note instead of Pass.
7. Grave reasons: end a turn with 6+ cards in hand - the discarded
   card's grave entry reads "Discarded (hand limit)"; XYZ / Synchro /
   Fusion materials each read their own message.
8. Pile viewer / response popup with many cards: they grow with the
   content and only scroll once they touch the pane's boundary.

## Previous state (Round 20 and earlier)

Round 20 delivered (all rounds: implement -> owner tests locally in the
Godot 4.6 editor -> feedback -> fix): the duel scene was rebuilt around
the reference project (old Godot 3.5.x dueling field /
duel_fieldv2026.tscn) on top of round 19:

1. CARD POSES (duel_card_view.gd): face-down cards / deck / extra
   piles lie COVER-UP (the card back texture, never the dark body -
   the old face-down pose only rolled the card around its own normal,
   which left the cover pointing at the table); grave / banished
   piles lie art-up (public); hand cards keep the per-frame billboard
   projection, hidden hands show the COVER to the camera.
2. PRE-PENDULUM FIELD ONLY (rule R15): the setup offers GOAT / MR1 /
   MR3 only; the extra monster zones are GONE (tiles, zone picking,
   stack positions); pile tiles carry name + live COUNT badges.
3. DUEL FLOW (duel_scene.gd event timeline): parsed engine events
   play back IN ORDER with small holds - turn banners ("YOUR TURN",
   blue/red flashes), phase-name banners (zoom-in), staggered DRAW
   deals that SPAWN AT THE DECK TOP, MOVE arcs spawning at the
   source slot - and the prompt UI only presents once the playback
   drained (the "cards appear rigidly" fix).
4. PHASE BUTTON BAR between the two players' fields, ALWAYS visible
   (DP/SP/M1/BP/M2/EP, the reference project's phase button
   textures; B/M/E keys kept): the current phase lit, BP/M2/EP
   clickable exactly when the engine allows it.
5. CARD ACTIONS: clicking a card opens the reference hover_on-style
   ACTION PANEL at the card - icon buttons (normal summon, special
   summon, activate, set, def-set, attack, view) + the framed card
   image (popup_appear animation). The 3D phase strip is removed
   (replaced by the 2D bar).
6. PILES: pile menus offer View (+ "Shuffle Deck" for your own deck
   in your Main Phase - engine command 8, the "shuffling not
   working" fix, with a pile wiggle on MSG_SHUFFLE_DECK) and open the
   HORIZONTAL pile viewer popup; grave / banished entries show WHY
   the card got there (MSG_MOVE reasons decoded - destroyed by
   battle / effect, sent, tributed, used as material ...).
7. PRIVACY: hidden cards never preview; only the TOP card of every
   pile is hoverable / clickable; deck tops never preview even for
   their owner.
8. The prompt bar moved to the TOP of the view (no conflict with the
   hand row at the bottom).
9. New reference textures: assets/themes/default/textures/duel_vfx/
   (action icons, phase buttons, card frame - see its _.md).

## Needs checking (owner verification list for Round 20)

1. Backs: your deck / extra piles show the CARD BACK (cover) from
   above, not dark slabs; set monsters show the cover; grave /
   banished show the faces; the opponent's hand shows covers to you.
2. Opening flow: turn banner -> phase banners -> the initial hands
   DEAL card after card from the decks -> the first turn's draw ->
   only then "Your main phase". Nothing appears rigidly.
3. Phase bar: always visible between the fields; BP clickable from
   your second turn's Main 1; EP ends the turn; M2 in battle; the lit
   button follows the current phase; B / M / E keys work.
4. Card actions: click a hand monster in your Main Phase - the action
   panel opens AT the card with icon buttons; Summon -> highlighted
   zone -> it lands with the reveal.
5. Piles: click your deck - "Shuffle Deck" (Main Phase only) wiggles
   the pile; "View ..." opens the horizontal popup (decks show
   covers); grave / banished entries show reasons; hover previews.
6. Privacy: hovering the opponent's hand / set cards / buried pile
   cards previews NOTHING; only the top card of a pile lifts.
7. View: the whole field incl. your hand stays visible at every
   splitter position; pile counts update live.
8. Formats: the setup only offers GOAT / MR1 / MR3 (GOAT default);
   the field has no extra monster zones.
9. Automated test: godot --headless --path . res://tests/TestDuel.tscn
   (updated for the action panel + paced flow) still PASSes.

## Previous state (Round 19 and earlier)

Round 19 delivered (all rounds: implement -> owner tests locally in the
Godot 4.6 editor -> feedback -> fix): the duel FIELD is rebuilt as one
OUTLINED SQUARE PLANE per zone (generated outline textures, tinted per
zone type, named pile captions - the round-18 painted field.obj
experiment and its assets/duel_field/ folder are REMOVED), card faces
use built-in QuadMesh primitives with CULL_DISABLED unshaded materials
(the "blacked cards" fix - art can never be lost to winding/culling,
the thumbnail loader is wired directly into the 3D view, the images
folder auto-probes res://pics + the executable's pics/), the PHASE
BUTTONS are a fixed always-on strip in the center band BETWEEN the two
player fields (allowed = bright + clickable, not-allowed = dimmed +
inert, mirrored for the far perspective, B/M/E keyboard shortcuts) and
the CONTEXTUAL MENU derives its actions from the LIVE pending prompt
with the full idle command set (Special Summon was missing before) in
a styled panel that flips sides and clamps inside the pane. Missing
card art is reported once in the duel status line. Rounds 16-18
(script sub-folders, physics picking, freeze fixes) are unchanged -
see docs/round18.md and docs/round19.md.

Round 15 delivered: the duel's WIRE PROTOCOL now
matches the real ocgapi master byte-for-byte (the round-12 parser
drifted on six messages - the idle/battle command lists over-read a
`pos u32` per card, which crashed `_parse_idle_cmd` at the first prompt
and made every to-BATTLE/to-END flag parse as 0, i.e. the "broken"
billboard phase buttons), card-list RESPONSES switched to the core's
real ProgressiveBuffer layout (the old u8-index list was invalid and
made the core reply MSG_RETRY), the extra monster zones became the
shared mirrored row the core actually models, SELF duels let the user
pick the opponent side's deck, and scriptless-card core errors are
reported as one-time warnings instead of red error spam. See "Round 15"
below.

Round 14 delivered: the reported duel-view crash is
fixed and the duel setup gains DUEL MODES - single (1 vs 1), tag (2
v2 teams, Tag Force style) and self (play both sides, the view flips
every turn). See "Round 14" below.

Round 13 delivered: the round-12 build could not run on the owner's
system - bin/libgd_ocg.so demanded GLIBC_2.38 (patched down to <=
2.34, patch script shipped as rust-extension/patch-glibc.py) and the
duel scripts had ~100 analyzer/parse errors (const-value constants
module alias, multi-line lambda traps, Variant-inference strictness,
a dead _play_builtin call, missing helper). All fixed; the project
opened clean again. Checkpoint was not updated in that round - this
entry records it.

Round 12 delivered. Round 12 is the big duel round:
Home menu scene, EDOPro-style duel server setup dialog, the ocgapi
duel engine compiled into the project (ygopro-core v11 wrapped by the
gd_ocg Rust GDExtension, bin/libgd_ocg.so) and the full 3D duel scene
(splitter + card preview + field/hands/HUD, contextual menus,
prompts, reveal overlay, VFX, video cutscene mechanism, practice
dummy opponent). Linux x86_64 binary ships; other platforms rebuild
via rust-extension/build.sh.

Round 11 delivered (all rounds: implement -> owner tests locally in the
Godot 4.6 editor -> feedback -> fix). Round 10's unified-merge rework
had a GDScript operator-precedence bug: the `%` string-format operator
binds tighter than `+`, so the concatenated merge INSERT formatted
only its second fragment - a raw `%s` reached SQLite ("near `%`":
syntax error") and EVERY source was skipped, leaving an empty card
pool that the manifest then recorded as a fresh cache. Round 11 fixes
the merge SQL, bumps MERGE_VERSION to 2 (all poisoned round-10 caches
rebuild once automatically) and hardens the manifest (only actually
merged sources are listed, so skipped files retry next start).

## Established (feature timeline)

## Round 22 (resources + classic mat)

Round 22 delivered (all rounds: implement -> owner tests locally in the
Godot 4.6 editor -> feedback -> fix): the RESOURCE MANAGEMENT and
CLASSIC-MAT round, merged on top of the round-21 base and verified
against the compiled core (build-ocg/hang harnesses): downscaled lazy
thumbnails (176x256 for every 3D mesh; full size stays with the deck
editor grid, the card preview and the center reveal), art requested
only when a card can be seen or is about to be revealed (viewed hand +
both extra decks + each deck's top 3 prefetched - the CLIENT's shuffle
mirror knows the true order), the engine fed ONLY the ydk decks' cards
(+ aliases + tokens), the CLIENT shuffles each ydk before feeding and
mirrors the same order (the core NEVER shuffles a fed deck - verified at
C level; feeding [S1, S0, S2...] with seq 0..N makes the engine list ==
the mirror), the mat rebuilt in the classic arrangement (square zones,
left column field/pendulum/extra, right column banished/grave/
pendulum/deck, the gap between the fields only as deep as the phase
bar), hand cards share ONE rotation from the row's center (uniform
line - the old per-card billboard splayed the cards and their pick
boxes), self-duel mode hides the far hand until the view swings there
(every turn change + temporarily while the other side answers), the
practice dummy answers EVERY select VALIDLY (the old -1 default made a
non-cancelable zone pick RETRY-storm - that was the reported freeze),
outside click closes every popup, Esc cancels selections when the
engine allows, the pile viewer uses downscaled art, and the manual
"Shuffle Deck" menu entry is REMOVED (nobody shuffles manually). See
"Round 22 (resources + classic mat)" below.

Round 21 delivered (all rounds: implement -> owner tests locally in the
Godot 4.6 editor -> feedback -> fix): the owner's editor (warnings
treated as errors) blocked round 20's duel scene on 11 GDScript
analyzer errors - ALL FIXED, plus the field re-skinned to the owner's
reference screenshot (see docs/round21.md):

1. ANALYZER CLEAN (duel_view_3d.gd): the 6 bare `_views.get(card)`
   inferences got explicit `DuelCardView` types, the pile-badge
   dictionary `.get()` an explicit `String` (renamed `name` ->
   `pile_name`, it shadowed Node.name), and the camera-fit guard loop
   a typed `Array[Vector3]` + explicit Vector3/float locals
   (`local` / `depth` / `ndc_x` / `ndc_y`). Whole-project audit for
   the same warning class: no other script carries a real
   INFERENCE_ON_VARIANT (remaining suspects are typed constructors /
   `as` casts / inferred returns).
2. SCREENSHOT FIELD LAYOUT: zone outlines are PER SIDE now (your
   zones SALMON, the opponent's RED - every zone of a side shares the
   side's color, piles included), the mat palette went flat gray
   (medium-gray backdrop, lighter mat, lightest center band), and the
   phase bar matches the reference pill row (SP / DP / M1 / BP / M2 /
   EP, blue pills, the LABEL INSIDE the pill, bar exactly centered
   between the fields; flow pills stay solid, action pills light up
   when the engine allows the switch).
3. Round 20's behavior set is unchanged (cover-up face-down piles,
   paced event timeline, action panel, pile viewer + reasons,
   privacy, pre-Pendulum only, reference camera).


- **Round 1-2**: .ydk load/edit/save, card search (full filter set),
  card database layer, card preview with badges, type counters, deck
  zones + rules.
- **Round 3**: light/dark theme system (registry + cfg + texture
  fallback), audio system, keyboard navigation, deck toolbar.
- **Round 4**: settings dialog (theme / wallpaper / audio / sizes /
  splitters), wallpaper system (5 types, real scene preferred), ban list
  manager + menus, card image folder picker.
- **Round 5**: custom split containers (Godot 3.x behavior port),
  wallpaper as real Panel UI nodes, ScrollContainer scrolling.
- **Round 6**: card preview animations (flip reveal starting face-down on
  the cover, restart from frame 1), initial transparency fixes
  (CardPreview / EditorWorkspace alpha 0 in the scenes).
- **Round 7**: search box popup mode (synced copy, widen button, popup
  window with in-header close button + header drag), deck container
  left-alignment fix, flip reveal polished (cover at animation START).
- **Round 8** (owner confirmed "very good"): ban filter freeze fix
  (in-memory post-filter, R1), CardPreview alpha always 0 (R2), preview
  badges alpha always 1 (R3), trim-able popup button label, pane-aware
  preview card growth (R8), `docs/` folder, `AGENTS.md` + `AGENT/`
  workspace.
- **Round 9**:
  1. Music loop fix: every loaded music stream is forced to loop
     (`AudioManager._force_music_loop`, R14) - a freshly added track
     used to play once and fall silent until the settings dialog was
     reopened (rescan), because the static audio loaders default to
     loop OFF.
  2. Multi-cdb loading (R13): the cdb folders (`res://cdb`,
     `user://cdb`) are scanned and EVERY *.cdb file is loaded,
     whatever its name - cards.cdb preferred as main, everything else
     ATTACHed and merged through structure-checked UNION ALL views
     (column-name based, so column order differences cannot corrupt
     data; corrupt / mismatched files are skipped with a warning).
     Replaced the hardcoded cards.cdb + cards-rush.cdb pair; the dead
     `switch_to_main/rush_database` functions were removed.

- **Round 10**: multi-cdb loading reworked after the owner
  hit SQLite's 10-attached-databases limit ("too many attached
  databases - max 10"). All cdb sources now merge into ONE unified
  database, `user://cdb_cache/merged.cdb`: each source is attached
  ALONE (attach, copy by column name, detach) so the limit can never
  be hit - any number of files loads. Merge order cards.cdb first
  (wins duplicate ids); structure check anchored to the standard
  ygopro column set (extras ignored, str columns optional); the merge
  is CACHED via a manifest (path/size/mtime + version) and only
  rebuilds when a file changes; corrupt caches self-heal. R13
  reworked, S1 updated.

- **Round 11**: the multi-cdb merge actually works. Fixed
  round 10's format-operator bug in `_merge_one_source` (`%` binds
  tighter than `+` - the concatenated INSERT is now parenthesized
  before formatting, with a comment documenting the trap). MERGE_VERSION
  1 -> 2 flushes every empty round-10 cache automatically on first
  start. The manifest now lists only sources that ACTUALLY merged
  (skipped files are retried next start; one-off merges never write
  it), ATTACH paths escape single quotes, and the fast path prints
  "cdb: merged cache up to date". R13/S1 updated.

- **Round 12**: the duel platform.
  1. Home menu scene (scenes/Home.tscn is the new main scene) with
     Deck Editor / Duel Server / Quit; the wallpaper layer is handed
     over to the tree root on every scene switch (S15).
  2. Duel Server setup dialog (EDOPro inspired): player + deck,
     host/join tabs, duel rules incl. format presets; everything
     persisted through duel_* AppSettings keys (S16).
  3. Duel ENGINE: ygopro-core (OCG API v11) + its Lua (compiled as
     C++) statically linked into bin/libgd_ocg.so via the
     godot-rust gdext crate rust-extension/gd_ocg; exception-guarded
     C++ shim; card db fed from the merged cdb cache; script/ lua
     scriptlib preloaded + on-demand card scripts (S17).
  4. Duel GDScript layer: DuelConstants/DuelMessages (length-prefixed
     v11 protocol + response builders), DuelState board mirror,
     DuelDriver engine loop + practice dummy (S18).
  5. Duel SCENE: same card preview + custom splitter; 3D view with
     format-aware field layout, dynamic hand separation (realtime),
     camera fit, HUD (avatars, LP bars, turn/phase), billboard phase
     buttons, hover->preview, TAG FORCE contextual card menus at the
     card position, keyboard focus (Tab/arrows/Enter), ordered
     per-card tween animations, center reveal overlay, reusable VFX
     (built-in planes + custom scene registry), summon/attack video
     mechanism with registry (no videos shipped) (S19).

- **Round 13** (delivered, checkpoint recorded late): the duel build
  actually runs on the owner's Linux/WSL - GLIBC symbol-version patch
  on bin/libgd_ocg.so (re-usable rust-extension/patch-glibc.py) and
  every GDScript analyzer/parse error from the round-12 scripts fixed
  (preload() module alias, lambda-before-arguments trap, explicit
  types on Variant inference, play_builtin typo, missing helper).

- **Round 14**: crash fix + duel modes.
  1. Crash fix: DuelView3D._stack_position accessed `tile["tile"]`
     after a failed `_zone_tiles.get(key, {})` - every deck/extra/
     grave/removed card past the first had no tile entry, so the duel
     spammed "Invalid access to property or key 'tile'" and deep
     pile cards collapsed to the field center. Empty-dict guard now,
     and deep stack cards fall back to their pile's seq-0 tile (they
     stack on the same spot, only higher) (S19).
  2. DUEL MODES in the setup dialog + driver + scene (S20): single /
     tag / self, persisted as `duel_mode` (+ `duel_partner_deck_name`
     for the tag partner deck).
     - TAG: the core's real tag-duel semantics - both teams field two
       duelists (OCG_NewCardInfo duelist 1 = partner deck), teams
       share field/LP, and MSG_TAG_SWAP (now parsed + mirrored in
       DuelState) swaps deck/hand/extra every time a team's turn
       comes; the local user controls BOTH duelists of team 0, team 1
       stays auto-played (DUEL_SIMPLE_AI only auto-answers player 1).
     - SELF: no DUEL_SIMPLE_AI flag (both sides must prompt),
       every prompt routed to the UI, both hands face-up
       (state.reveal_all), and the 3D view SWINGS to the turn
       player's side every NEW_TURN (animated orbit, perspective
       mirroring in camera fit; zone-selection flag bits are decoded
       relative to the ASKED player, matching the core's mask
       perspective).
     - HUD/status/verdict are mode-aware (team names + active
       duelist markers, self-mode side labels, tag/self verdicts).

- **Round 15** (current): wire-protocol truth pass + self-mode second
  deck + EM zones. Verified every message format against the actual
  ygopro-core master source (playerop.cpp / processor.cpp / field.cpp
  / operations.cpp / card.cpp / duel.cpp) and fixed all drift:
  1. PARSER (DuelMessages.gd): idle/battle command lists and battle
     chains use the SHORT entry (code u32, con u8, loc u8, seq u32 -
     NO position) - the round-12 parser read a `pos u32` per entry,
     overran the packet, errored `decode_u8/decode_u32 out of range`
     at the first IDLECMD and left to_bp/to_ep/can_shuffle at 0 (the
     "broken" billboard phase buttons). Same class of fix for
     SELECT_TRIBUTE (short entry + release u8), CONFIRM_CARDS (one
     player u8 + short entries; the phantom to_player is gone),
     SELECT_UNSELECT_CARD (card_ref, not card_ref+pos), CHAINING
     trigger (short form, no pos), DECK_TOP (added the trailing pos
     u32) and FIELD_DISABLED (ONE combined u32, not two). The Reader
     is now bounds-safe: a truncated packet logs ONE warning instead
     of C++ error spam and the event still flows (S18).
  2. RESPONSES (DuelMessages.gd + duel_scene.gd): card-list answers
     use the core's ProgressiveBuffer layout [i32 type 0][u32 count]
     [u32 indices] (resp_card_indices/resp_sum; the old u8-count list
     was an invalid response -> MSG_RETRY loops). select_unselect
     answers [i32 1][i32 index] (resp_unselect_card); cancel is i32
     -1 (the old "empty list = cancel" never worked); announce
     card/number answers are i32; select_sum auto-pick sends min
     indices (an empty answer always retried when min > 0).
  3. EM ZONES (duel_view_3d.gd): the shared extra-monster row is now
     modeled the way the core does - physical left = team 0's mzone
     seq 5 = team 1's seq 6 (is_location_useable conflicts 0-seq-5
     with 1-seq-6). ONE clickable tile + highlight serves both
     logical slots; zone picking resolves the click to the ASKED
     player's slot (or the far side's when only that one is
     selectable), and cards land mirrored (team 1's seq 5 renders at
     physical right). Fixes: picking an EM zone in self mode as
     player B answered with team 0's slot; team 1's EM monsters
     rendered on team 0's spot.
  4. SELF MODE SECOND DECK (server_settings_dialog.gd +
     DuelDriver.gd + duel_scene.gd): the setup dialog's second-deck
     row now also shows for self duels (caption "Opponent deck"),
     persisted per mode (`duel_opponent_deck_name` vs
     `duel_partner_deck_name`), config keys opponent_deck_name/path;
     the driver feeds it to player 1 (fallback: the same deck); the
     self-mode HUD plates show the two deck names.
  5. SCRIPTLESS CARDS (DuelDriver._drain_logs): the core's
     "CallCardFunction"(cXXX.initial_effect): attempt to call an
     error function" lines (card script not found - expected without
     a script pack) are downgraded to ONE warning per card code plus
     one hint about dropping a script pack into res://script /
     user://script; real engine errors stay push_error.

## Round 22 (resources + classic mat)

1. LAZY DOWNSCALED THUMBNAILS (ThumbnailLoader.gd + duel_view_3d.gd +
   duel_scene.gd + duel_pile_viewer.gd): a second texture pipeline -
   `get_texture_small` + `small_thumbnail_loaded` (LRU 150, 176x256,
   created from the SAME decode as the full texture) - feeds the 3D
   board meshes and the pile viewer; the full `get_texture` (LRU 250)
   stays with the deck editor grid, the card preview and the center
   reveal (which also swaps the art in asynchronously). A card's art
   is requested ONLY when its face can be seen (the viewed side's
   hand, face-up board cards) or it is about to be revealed; deck
   piles stay cover-only. Prefetch per board sync: the viewed hand,
   both extra decks and each deck's TOP 3. Start-of-duel cost drops
   from ~110 full 484x700 decodes (~150MB) to ~50 small ones (~9MB).
2. YDK-ONLY ENGINE FEED (CardDatabase.get_ocg_feed_arrays_for +
   DuelDriver._feed_card_database(parsed)): the duel feeds the core
   only the ydk decks' codes + their alias targets + every TOKEN
   card - never the whole 13k-row cdb.
3. CLIENT SHUFFLE + MIRROR (DuelDriver._shuffled/_feed_deck +
   DuelState.rebuild_deck_from_codes + driver.sync_deck_order):
   verified at the C level (mirror_feed_check): the core does NOT
   shuffle a fed deck; feeding [S1, S0, S2, ...] with seq 0..N makes
   the engine's deck list EQUAL the client's shuffled order S (back =
   top = next draw). The driver shuffles each ydk (Fisher-Yates,
   unless the "No shuffle" test-hands flag), feeds with the first two
   swapped and mirrors S. MSG_SHUFFLE_DECK / MSG_REVERSE_DECK
   mid-duel re-read the true order via a query and rebuild the
   mirror (card objects preserved by code). The manual "Shuffle
   Deck" pile-menu entry + the dummy's can_shuffle answer are
   REMOVED - nobody shuffles decks or hands manually.
4. VALID DUMMY ANSWERS (DuelDriver._respond_dummy): the dummy now
   answers EVERY select type with a verified response (zone picks
   from the enabled-flag bits, first-min card lists, greedy counters,
   position/option firsts, unselect-card...). The old default i32(-1)
   on a non-cancelable SELECT_PLACE made the core reply MSG_RETRY in
   a loop - that was the reported "select a zone -> engine freezes,
   CPU/RAM spikes" (proven with the PLACE_CANCEL harness run: -1
   storms). The existing 8-retry streak breaker stays as the net.
5. CLASSIC MAT (duel_view_3d.gd _build_field/_grid_x): square
   outlined zones (0.72, generated outline textures kept), monster
   row z=1.30, spell/trap row z=2.42, grid step 1.06, pile columns at
   x=3.42 - LEFT column: field (monster row depth), pendulum-left
   (between rows), extra (spell/trap row depth); RIGHT column:
   banished (gap side), grave (monster row), pendulum-right, deck
   (spell/trap row) - exactly the format reference images. The gap
   between the fields is only as deep as the phase bar needs. EM
   zones (MR4/MR5 presets only) would flank the phase strip at
   x=2.35; pre-Pendulum formats show none. Pile captions moved to the
   outer mat margin.
6. HAND REBUILD (duel_view_3d _process + duel_card_view
   billboard_toward): every card of a hand shares ONE rotation
   computed from the row's CENTER (yaw from the shared point, pitch
   clamped -0.85..-0.35) - the old per-card billboard yawed each
   card toward the camera individually, splaying the row AND
   overlapping the pick boxes sideways (why only some hand cards
   were clickable). Hands sit at z=3.62 / y=0.92 (inside the camera
   fit guards incl. hand height) - below the top-anchored prompt
   bar.
7. SELF-MODE VISIBILITY + TEMP ROLE (DuelDriver setup reveal_all=
   false + duel_view_3d _face_visible/_mark_pile + duel_scene): the
   far side's hand shows COVERS until the view swings there - every
   turn change (existing) and TEMPORARILY while the other side
   answers a prompt (quick effects): the view flips to the responder
   for the prompt's duration and swings back when answered
   (_clear_prompt_ui).
8. OUTSIDE-CLICK + ESC (duel_scene._input + _unhandled_key_input):
   any press not on an open popup (action panel, context menu, pile
   viewer) closes it BEFORE the 3D picking, so the same click still
   reaches the card under the cursor. Esc closes menus / viewers /
   videos and CANCELS a card selection when the select allows it;
   on zone picks it sends the cancel (the engine re-asks if it
   does not allow it).
9. Engine-side: nothing (the core binary is untouched); the
   verification harnesses live in build-ocg/hang/ (game_core,
   mirror_feed_check, place_cancel_check, feed_order_check,
   shuffle_check, deck_sync_check) - rerunnable against
   build-ocg/libocgcore.a.

## Needs checking (owner verification list for Round 15)

1. The reported parse errors are gone: start any duel - the Output
   panel must NOT show `decode_u8/decode_u32 ... p_offset` condition
   errors from DuelMessages (the idle-command lists over-read a
   position per card before), and the duel reaches its FIRST prompt.
2. Phase buttons: during your Main Phase the 3D TO BATTLE and END
   TURN buttons appear between the fields (TO BATTLE only when the
   core allows the switch - usually from your second turn, turn 1
   has no battle); in the Battle Phase TO MAIN 2 / END TURN appear.
   Clicking them advances the phase / ends the turn WITHOUT a
   "That was not a valid choice - try again" status.
3. Card actions still answer: click a hand monster -> Summon -> pick
   a zone (highlighted) -> it lands there; cancel-able pick prompts
   (Cancel button) end the select without the engine re-asking.
4. Extra monster zones (MR5 default): summon an Extra Deck monster
   (Link/Fusion etc.) - the highlighted shared row picks correctly;
   in a SELF duel, when the far side summons into an EM zone the
   monster lands on the shared row (not on your own spot).
5. SELF duel + two decks: pick Self in the setup - an "Opponent deck"
   row appears under the rules; pick a DIFFERENT deck and start: both
   plates show the two deck names, the far hand plays the other deck,
   and the choice persists (duel_opponent_deck_name). Tag mode still
   shows "Partner deck" (duel_partner_deck_name), single mode shows
   neither row.
6. Scriptless cards: without a script pack the Output panel shows at
   most ONE yellow warning per missing card ("no script for card
   cXXX - it plays without its effects") plus one script-pack hint -
   not a red error per copy; with a script pack installed no such
   warnings appear.
7. TAG duel regression: unchanged behavior from round 14 (partner
   deck row + tag swaps).

## Old verification list (Round 14, re-checked by 15)

1. The reported error is gone: start any duel - the Output panel must
   NOT show "Invalid access to property or key 'tile'" (it used to
   fire for every deck card past the first), and deep piles stack on
   their tile instead of collapsing to the field center.
2. Single duel: exactly the round-12 behavior (regression check).
3. TAG duel: pick Tag in the setup + (optionally) a partner deck;
   each team is two duelists, teams share LP; from your team's SECOND
   turn the engine announces the tag swap - the HUD says "Tag swap -
   Partner takes over", the hand/deck/extra re-render to the
   partner's, and YOUR prompts continue (you play both sides of your
   team). The opposing team stays auto-played and also swaps.
4. SELF duel: pick Self; every prompt is yours (both hands are
   face-up); at each turn change the camera swings around the field
   so the active player sits at the near side; the turn line / prompt
   bar / result banner all name the side you are playing.
5. Mode + partner deck persist between runs (duel_mode /
   duel_partner_deck_name settings keys); the mode note under the
   rules updates per mode; the partner deck row only shows for tag.

## Old verification list (Round 12, re-checked by 13)

1. Home menu: opens as the main scene; Deck Editor / Quit work; Duel
   Server opens the setup dialog; wallpapers + theme + audio still
   behave (the wallpaper follows into the editor and back).
2. Deck editor: the new Menu button (left of the header) returns to
   the Home menu; nothing else changed.
3. Duel setup: pick a deck + format; Start Duel. (Linux: the bundled
   bin/libgd_ocg.so loads; other platforms need one rust-extension/
   build.sh run - the scene shows a clear error panel if the engine
   is missing.)
4. The duel scene: hands lay out centered and compress live while
   dragging the splitter; LP bars + field tighten with the pane.
5. Practice flow: draw phase -> main phase -> click a hand card ->
   contextual menu "Summon" -> zone pick -> summon reveal + VFX ->
   TO BATTLE -> click the monster -> Attack -> target/direct attack ->
   battle damage -> END TURN; the dummy opponent passes its turns;
   deck-out or LP win shows the result banner.
6. Hover/keys: hovering any 3D card previews it (same flip as the
   editor); Tab / arrow keys move a focus highlight; Enter opens the
   card's contextual menu.
7. Piles: clicking deck / graveyard / banished / extra opens the
   viewer; entries preview on click.
8. Esc closes menus; Menu returns to Home.

## Next (candidates, not started)

- Ban filter alias awareness in SEARCH (deck rules already resolve
  alternate artworks via cdb `alias`; the search ban filter matches raw
  ids only, so alternate arts of a listed card may not match include
  filters).
- Remove / wire up dead code (SearchLoadedCards, CardImageCache,
  PreloadController) or keep as reference - decide with the owner.
- ThumbnailLoader creates ImageTexture on its worker thread; consider
  moving texture creation to the main thread for renderer safety.
- Deck grid list mode (`deck_card_list_mode`) polish if requested.
- More themes / wallpapers as content work (pure asset additions, see
  docs/themes.md + docs/wallpapers.md).

## Working notes (_temp_md)

Scratch notes for ongoing rounds live in
[`_temp_md/](_temp_md/): per-round feedback transcripts, fix lists,
experiments, anything temporary. Nothing in `_temp_md/` is authoritative
- this checkpoint and the specs/rules files are. See `_temp_md/_.md`.
