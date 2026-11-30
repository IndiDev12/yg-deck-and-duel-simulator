# Duels

How duels are set up and played from the Home menu: the menu, the
setup dialog, the ocgapi duel engine (the `gd_ocg` Rust GDExtension
wrapping ygopro-core) and the 3D duel scene. Networking arrives later
(see [round18.md](round18.md) for the engine fixes,
[round19.md](round19.md) for the outlined-zone field / phase strip /
menu rework, and "What comes next" at the bottom).

## 1. The Home menu

The Home menu is the app's start screen:

- **Deck Editor** - opens the deck editor (everything described in
  [usage.md](usage.md)).
- **Duel Server** - opens the duel setup dialog (below).
- **Quit** - closes the app.

The wallpaper, theme, music and interface sounds are the same systems
as inside the editor (see [themes.md](themes.md) and
[wallpapers.md](wallpapers.md)) - the editor's Settings dialog remains
the place to change them.

## 2. The Duel Server dialog

An EDOPro-style duel setup window. Every field is remembered between
runs.

- **Player**
  - **Nickname** - your player name (default `Player`).
  - **Deck** - one of your `.ydk` decks from the deck folder (see
    [configuration.md](configuration.md)); **Refresh** re-lists the
    folder. Without at least one deck the dropdown shows
    "No decks found" and **Start Duel** stays disabled.
- **Host / Join tabs** - how the duel is connected:
  - *Host*: the port to host on and an optional room password.
  - *Join*: the server IP and port to connect to.
  - The ACTIVE tab decides the role of the confirmed setup (host or
    join) - nickname and deck are shared by both tabs.
- **Duel Rules**
  - **Duel mode** - how the practice duel is laid out (see below):
    *Single Duel (1 vs 1)*, *Tag Duel (2 vs 2 teams)* or *Self Duel
    (play both sides)*.
  - **Partner deck** - (tag duels) the deck your tag partner plays;
    both teams' second duelists use it. Defaults to the same deck as
    yours.
  - **Opponent deck** - (self duels) the deck your other self plays
    on the far side - pick a different deck and each side duels with
    its own strategy. Defaults to the same deck as yours.
  - **Format** - pre-Pendulum rule sets only (project rule): *GOAT
    (2005 classic)*, *Master Rule 1 (2000)* or *Master Rule 3 (2011,
    pre-Pendulum)*. The field is the classic 5 monster / 5 spell zone
    layout WITHOUT extra monster or pendulum zones.
  - **Life points**, **Starting hand**, **Draw per turn**.
  - **First turn attack allowed** and **No shuffle (test hands)**
    rule flags.

**Start Duel** saves every field and hands the whole setup to the duel
starter. **Cancel**, the Escape key or clicking the dark backdrop close
the dialog without saving.

### Persisted settings keys (user://settings.cfg)

Plain `key=value` lines, like every other setting (see
[configuration.md](configuration.md) section 6).

| Setting             | Key                      | Default    |
|---------------------|--------------------------|------------|
| Nickname            | `duel_nickname`          | `Player`   |
| Deck name           | `duel_deck_name`         | first deck |
| Partner deck        | `duel_partner_deck_name` | same deck  |
| Opponent deck       | `duel_opponent_deck_name`| same deck  |
| Duel mode           | `duel_mode`              | `single`   |
| Host port           | `duel_host_port`         | `7911`     |
| Room password       | `duel_room_password`     | *(empty)*  |
| Join IP             | `duel_join_ip`           | `127.0.0.1`|
| Join port           | `duel_join_port`         | `7911`     |
| Format              | `duel_format`            | `GOAT`     |
| Life points         | `duel_lp`                | `8000`     |
| Starting hand       | `duel_hand`              | `5`        |
| Draw per turn       | `duel_draw`              | `1`        |
| First turn attack   | `duel_flag_attack_first` | `0`        |
| No shuffle          | `duel_flag_no_shuffle`   | `0`        |

The stored format values are `GOAT` / `MR1` / `MR3` (pre-Pendulum
sets only - the newer MR4/MR5 ids stay known to the engine but are no
longer offered); the duel mode values are `single` / `tag` / `self`;
the boolean flags are stored as `1` / `0`.

## 3. Duel modes

**Single (1 vs 1)** - the classic duel: you on the near field, the
practice dummy on the far field. Every prompt is yours; the opponent
side is auto-played (its forced decisions pass, its simple selects are
answered by the engine's simple-AI flag).

**Tag (2 vs 2)** - TAG FORCE style team duel: your team (you + a
partner) against another team of two. Each TEAM shares one field and
one life point pool, and each team's duelists hand their decks over
every time the team's turn comes around - the engine announces the
hand-off (`MSG_TAG_SWAP`), the board re-renders the swapped deck /
hand / extra, and the HUD says who is now playing ("Tag swap - Partner
takes over for your team"). You control BOTH duelists of your own
team; the opposing team stays auto-played. Deck setup: your deck for
each team's first duelist, the **Partner deck** for each team's second
duelist (so both teams are "you + partner" symmetrical - pick two
different decks for a real mirror match).

**Self (play both sides)** - you play BOTH players of a 1 vs 1:
every prompt is yours (both hands stay face-up), and at every turn
change the CAMERA SWINGS around the field so the side whose turn it
is sits at the near side. The HUD's turn line and prompt bar always
say which side you are currently playing ("Player (A)'s turn"), and
the plates show the two DECK names so you always know which side
you are looking at. Pick an **Opponent deck** and the two sides play
genuinely different decks (falls back to your own deck when left on
the default).

## 4. The duel scene (offline practice)

**Start Duel** opens the duel scene. The duel engine is the real
ocgapi (ygopro-core v11, the EDOPro core) compiled into the project
and wrapped by the Rust GDExtension in `rust-extension/` - card lua
scripts load from `script/` (see `script/_.md`).

Scene layout (reference: the old Godot 3.5.x dueling field project /
`duel_fieldv2026.tscn`):

- **Left pane** - the SAME card preview you know from the deck
  editor, behind the same draggable splitter.
- **Right pane** - the 3D view: your field at the bottom, the
  opponent's at the top, decks / extra / graveyard / banished piles
  at the sides (each pile tile with its name + live COUNT badge), both
  players' hands at the bottom / top edge - every hand card FACES THE
  CAMERA every frame - every card of a hand sharing ONE rotation
  computed from the row's CENTER (one uniform line, no per-card
  splay). In SELF duels the far side's hand stays COVERED until the
  view swings there: every turn change, and temporarily while the
  other side answers a quick-effect prompt.
  The HUD overlays the 3D view: player plates with life point bars,
  turn + phase, the status line (top) and the PHASE BUTTON BAR.
- **Camera** like the reference project: fov 45, ~53 degrees down,
  look target biased toward the near player - and the distance
  re-fits on every pane resize so the WHOLE field (far edge, both
  pile rows and the near hand) always stays in view.
- Every zone is an **outlined SQUARE plane** (0.72 units) in the
  FORMAT-DRIVEN arrangement (all mirrored across the center line):
  - the monster row and the spell/trap row of square zones - **5
    columns, or 3 in Speed Duel**;
  - **left corner column**: the FIELD zone at the monster row depth
    (in front of the extra deck), the EXTRA DECK pile at the BACK
    corner (behind the spell/trap row), and - Pendulum era only - the
    LEFT PENDULUM tile at the spell row depth (between the field zone
    and the extra deck);
  - **right corner column**: the DECK pile at the BACK corner (behind
    the last spell/trap zone), the GRAVEYARD at the monster row depth
    (in front of the deck), the BANISHED pile one step further toward
    the center (in front of the graveyard), and - Pendulum era only -
    the RIGHT PENDULUM tile at the spell row depth (between the
    graveyard and the deck);
  - **Link formats (MR4 / MR5)**: the two shared EXTRA MONSTER zones
    sit in the center strip IN FRONT OF the fourth monster column of
    each side, and the OUTER spell/trap zones double as the pendulum
    zones (marked with a P badge - no dedicated pendulum tiles);
  - the gap between the two fields holds only the floating phase
    console.
- Every deck / extra / graveyard / banished tile carries a centered
  **ALWAYS-ON-TOP stack counter** - a billboarded label with the live
  card count drawn WITHOUT the depth test, above every mesh: readable
  through the pile whatever its height, projected toward the camera
  like a holographic counter.
- **Resources**: board card meshes use DOWNSCALED art (176x256, the
  new `ThumbnailLoader.get_texture_small` pipeline); a card's art is
  requested only when it can be seen or is about to be revealed
  (viewed hand + both extra decks + each deck's top 3 are
  prefetched). Deck piles stay cover-only until revealed. The
  engine is fed ONLY the ydk decks' cards (+ alias targets + every
  token) - never the whole cdb.
- **Shuffle**: the CLIENT shuffles each ydk before feeding and
  mirrors the SAME order into the engine (verified at the C level:
  the core never shuffles a fed deck, so the mirror is exact and
  the deck top - the next draws - is known for prefetch). Shuffle /
  reverse effects re-read the true order via a query. NOBODY
  shuffles decks or hands manually.

The duel FLOW is played back like a duel (no rigid scene): every
parsed engine event runs through the event timeline in order, with
small holds between the steps -

- **Turn changes** show the big "YOUR TURN" / "OPPONENT'S TURN"
  banner (blue / red color flashes - the reference `turn_change`)
- **Phase changes** show the phase name banner zooming in (the
  reference `phase_change`)
- **Draws** deal card by card from the deck pile into the hand
  (staggered flight tweens; the cards SPAWN at the deck top)
- **Moves** arc from the source slot to the destination (mill,
  tribute, grave, banish ...) - new cards spawn at their SOURCE slot
- the prompt UI (action panel, yes/no, picks) only appears once the
  playback drained

The **phase buttons** are real 3D BILLBOARD BUTTONS floating between
the two players' fields (no 2D layer): a console of six pill quads -
DP / SP / M1 / BP / M2 / EP with the reference project's button
textures - that faces the camera from either side (self mode swings
the view every turn) and is picked through real 3D physics (hover
highlights the pill, clicking drives the engine). The current phase
is lit; BP / M2 / EP are clickable exactly when the engine allows
the switch, the rest of the time they show the flow dimmed.
Keyboard: B / M / E.

Responsive behavior (try dragging the splitter!):

- the hand keeps its MAX separation until the 3D pane runs out of
  space, then the separation shrinks in real time - all the way into
  overlapping cards (HBox-of-controls behavior)
- the hand keeps a FIXED PROJECTED size: the row (cards + gaps) is
  measured at a reference camera distance and scaled with the LIVE
  distance, so while the pane narrows and the camera pulls back (the
  FIELD gets smaller) your hand cards stay exactly the same size on
  screen
- the life point bars share the pane's width, so they tighten with it
- the camera pulls back so the WHOLE field incl. your hand always
  fits

Interacting with cards:

- **Hover** a 3D card (or move the keyboard focus onto it) - the card
  preview shows it, exactly like in the deck editor. Hidden cards
  NEVER preview: face-down set cards, the opponent's hand and
  anything but the TOP card of a pile stay private.
- **Click** a card - the reference `hover_on`-style ACTION PANEL opens
  AT THE CARD: a row of action ICON buttons (normal summon / special
  summon / activate / set / defense set / attack / view - only the
  actions the engine currently allows) plus the card's framed image.
  A HAND card's contextual box opens WITHOUT the preview (the hand is
  right there) - just the action icons.
- **Click** a pile (tile or top card) - the pile menu offers
  **View ...** and opens the pile viewer popup: ONE HORIZONTAL
  SCROLLING ROW of card images (downscaled 3D art, lazy - a
  40-card pile never decodes 40 full images); grave / banished
  entries each show
  WHY the card got there, decoded from the ocgapi's reason bitmask -
  EVERY reported case reads its own message: destroyed by battle /
  by an effect / by the game rules, discarded (hand limit) / as a
  cost / by an effect, tributed for a Summon / as a cost / by an
  effect, used as Fusion / Synchro / Xyz / Ritual / Link material,
  drawn, returned, replaced, redirected, control changed, sent by
  damage, by the game rules, by an effect ... Hovering an entry
  previews it. Decks show covers only (hidden information), your own
  extra deck shows its faces. The popup EXPANDS HORIZONTALLY with its
  content and, once it touches the pane's boundary (with padding),
  the horizontal scroll carries the rest.
- **Outside click** - ANY press that does not land on an open popup
  (action panel, context menu, pile viewer) closes it, and the same
  click still reaches the card under the cursor
- **"A card can be activated in response"** - the CENTERED response
  popup: one THUMBNAIL per activatable card, each carrying an overlay
  BADGE at the bottom of the thumbnail telling WHERE that card is
  (whose hand / field / graveyard ...), plus the Pass button. Forced
  activations show the note instead of Pass. It expands horizontally
  with its content like the pile viewer.
- **Keyboard** - Tab / Shift+Tab cycle the card focus, the arrow keys
  move it spatially, Enter opens the action panel of the focused
  card, Escape closes menus / viewers / skips videos and CANCELS a
  card selection whenever the engine allows it (zone picks: Esc
  sends the cancel - the engine re-asks if it does not allow it)

Visual feedback:

- summons / activations show the big card reveal in the center of the
  3D view (cover flip, TAG FORCE style)
- summon / activate / destroy / negate / attack flashes play on the
  cards (simple colored planes for now - drop your own
  `scenes/duel/vfx/custom/<event>.tscn` to override them, see
  `scenes/duel/vfx/_.md`)
- summon / attack VIDEOS: drop `<passcode>-summon.ogv` /
  `<passcode>-attack.ogv` into `videos/` (see `videos/_.md`) - no
  videos ship with the project

The practice opponent: your dummy partner passes its turns (its other
decisions are auto-answered by the engine's simple-AI flag). Advanced
prompts (tribute sums, counters, declarations) are auto-answered with
a status note for now - dedicated UI for them is a later round. In
tag duels the opposing team plays the same way; in self duels there
is no opponent - you answer everything.

Card scripts: the engine loads `c<passcode>.lua` card scripts on
demand, searching the script ROOT first and then every one-level
sub-folder of `res://script` and `user://script` (EDOPro pack layout:
`script/official/`, `script/goat/`, `script/non-official/`, ...). The
pack's `constant.lua` / `utility.lua` / `proc_*.lua` family stays at
the ROOT of `script/` (only root helper files are preloaded - one
shared scriptlib, sub-folders contribute only card scripts). Without
a script pack a card still duels fine - it simply plays without its
scripted effects - and the missing script is reported once per card
as a warning ("no script for card cXXXX - it plays without its
effects"). Drop a full EDOPro-style script pack into one of those
folders (either flattened or with its sub-folders) to enable card
effects.

Robustness (fixed round 18): the idle-prompt parser now reads the
core's reposition list with the correct 7-byte entry (a 10-byte read
desynced the packet, garbled the phase flags and could lock the duel
into an endless MSG_RETRY loop - the "start duel freezes" bug).
Every automatic answer is additionally retry-safe: a rejected auto /
dummy answer escalates (cancel once, then stop the duel with a
visible message) instead of re-sending the same rejected response
forever, and SELECT_SUM prompts are solved with an exact subset-sum
search (the core validates an exact level match).

## 5. What comes next

- Networking (the Host / Join tabs become live: rooms, real opponents)
- Dedicated UI for the advanced prompts (tribute / synchro / xyz
  material selection, counter distribution, race / attribute / card
  declarations)
- Effect description strings for option prompts (the core sends
  description ids; a string table maps them)
- Opponent AI beyond the practice dummy
- Replays / match handling (side deck between games)
