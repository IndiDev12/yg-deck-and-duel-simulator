# duel_view_3d.gd
# The 3D duel world: builds the FORMAT-DRIVEN field (monster row +
# spell/trap row of square zones; the corner columns: deck BEHIND the
# spell row with the graveyard in front of it and the BANISHED tile in
# the spell-row depth of the right column, extra deck BEHIND the spell
# row with the field zone in front of it; dedicated pendulum tiles in
# the Pendulum era, the outer spell zones double as pendulum zones in
# the Link era, extra monster zones in front of the 4th monster column
# in Link formats; 3 columns in Speed Duel), renders every board card
# as a DuelCardView, and owns the view-side mechanics:
#
#   - PILE COUNTERS: every deck / extra / grave / banished tile carries
#     a live card count; ROUND 38 - the counters AND the zone stat texts
#     (level / rank / link above, ATK / DEF below) are PROJECTED badges:
#     per frame they ride a fixed distance in front of the camera ON THE
#     VIEW RAY through their zone's projected center, so each text sits
#     exactly CENTERED over its zone through the view (no fixed-3D
#     parallax offset), and the ATK / DEF colors match the card preview
#     UI (non-active positions read darker)
#   - the PHASE BUTTONS: a custom HBox3D container sitting IN the strip
#     between the two players' fields, each button a textured BILLBOARD
#     SPRITE (Sprite3D) + Area3D picking - interactive like a regular UI
#     button; ROUND 38: the row sits nearly ON the mat (0.04 - the old
#     0.09 still read slightly floating) and the ACTIVE pill holds a
#     steady vivid tint with NO breathing scale
#   - the HAND rows: ROUND 38 - STRAIGHT rows: every card of a row shares
#     ONE rotation (the yaw from the row's center + a shared pitch), so
#     the current player's hand reads as a FLAT orthogonal strip (no
#     per-card fan / arc) while the opponent's hand stands VERTICAL with
#     the card backs square to the viewer; the rows are the custom HBox3D
#     containers (centered, compressing) and the far row's slot order is
#     PLAYER-RELATIVE (the newest card lands on THAT player's right);
#     draws deal to the row's end while the old cards slide left IN
#     PARALLEL (no shuffle but engine events)
#   - camera: the SubViewport is a WINDOW (reference-width framing);
#     ROUND 38 - the view rise dropped to 0.3 (the user's "move the 3D
#     scene down 0.5 m": the whole content sits visibly lower in frame,
#     the near hand row included) and the self-mode perspective swing is
#     INSTANT (no orbit tween - one of the jitter sources)
#   - CHAIN BADGES (ROUND 38): every live chain link shows the chains.png
#     game icon with the link's sequence number inside it, floating over
#     the handler card; the settle flash pops the resolving link
#   - DRAW / MOVE animations SPAWN AT THE SOURCE (deck top / previous
#     slot), so draws and plays read as card flights, not teleports -
#     the ONLY animations left in the 3D world (draws, card moves, and
#     the chain settle flash) per the user's no-extra-tweens rule
#   - only the TOP card of every pile is hoverable / clickable; hidden
#     information never previews
#   - hover / focus highlighting, selection glow, zone picking
#   - reveal overlay + reusable VFX playback (see duel_vfx_player.gd)
#
# The scene (Duel.tscn) hosts this under a SubViewport; the 2D HUD is a
# Control overlay in the SAME pane (life point plates, prompt bar).
class_name DuelView3D
extends Node3D

const C := preload("res://gdscripts/duel/DuelConstants.gd")

signal card_hovered(card: DuelCardView, on: bool)
signal card_clicked(card: DuelCardView)
signal zone_clicked(zone: Dictionary)
signal selection_picked(card: DuelCardView)
## A 3D billboard phase button was clicked (command ids match the
## engine's idle / battle transition commands: 6 = to battle,
## 2 = to main 2, 7 = end turn).
signal command_button_pressed(command: int)
## Card-art diagnostics: emitted once when most loaded faces fell back
## to the cover (images folder missing / wrong) - the scene turns it
## into an actionable status hint.
signal art_status(missing: int, loaded: int)

## Spacing between hand cards (card edges) before compression kicks in
## (the MAX separation - kept until the visible width runs out).
## ROUND 36: 0.1 - the user's cap ("very small about 0.1m, not more").
## The row NEVER expands past this gap (the old code accidentally used
## card_w + gap as the EDGE separation - 0.68 units, wider than the card
## itself - which read as the "expanded separation" report); a row that
## would run past its width bound compresses BELOW this instead.
const HAND_PREFERRED_GAP := 0.10
## ROUND 37: the left-to-right stacking step (world units toward the
## camera per card index). When the row compresses past zero gap the
## cards OVERLAP; each card sits this much closer to the camera than
## the card to its left, so the depth test draws every card ON TOP of
## its left neighbor - "cards on top of each other by order from left
## to right", exactly like a 2D hand row (and the pick ray hits the
## top card first). 6mm per card reads as an invisible slant.
const HAND_STACK_STEP := 0.006
## Fallback camera distance for the hand-plane width estimate (only
## used before the camera transform exists - the real close fit puts
## the hand plane only ~2 world units from the camera, so the fallback
## must match that scale or the first frame would spread the row wide).
const HAND_REF_DIST := 2.6

# ---- MAT GEOMETRY (the far field = the near field ROTATED 180 deg) ----
## Card mesh footprint: 0.63 x 0.91 (DuelCardView.CARD_W / CARD_H).
## MAIN zones (monster / spell-trap squares): side = the card's LENGTH.
const ZONE_SIDE := 0.91
## PILE / FIELD / PENDULUM zones: exactly the card's footprint.
const ZONE_PW := 0.63
const ZONE_PD := 0.91
## Small separation between every zone of the grid.
const ZONE_GAP := 0.10
## x step between the main zone tiles of a row.
const GRID_STEP := ZONE_SIDE + ZONE_GAP
## Half-width of the 5-column grid's outer edge.
const GRID_HALF := GRID_STEP * 2.0 + ZONE_SIDE * 0.5
## Pile column x distance (outside the grid + a gap).
const COL_EDGE := GRID_HALF + ZONE_GAP + ZONE_PW * 0.5
## The CENTER strip half-depth (the phase console floats over it; the
## shared extra monster zones sit inside it). The classic 5x2 mat (the
## reference screenshot) keeps the two fields CLOSE - just the slim
## strip between them; Link-era formats widen the center only as much
## as the shared extra monster zone tiles need (see _compute_rows).
const CENTER_HALF := 0.20
## Legacy zone-size aliases (colliders / highlights).
const ZONE_W := ZONE_SIDE
const ZONE_H := ZONE_SIDE
## ROUND 36: the hand row never grows wider than the side columns' INNER
## edges - the right side of the extra deck zone to the left side of the
## main deck zone (the user's bound: "should not its horizontal dimension
## exceeding right side of extra deck zone and left side of main deck").
const HAND_ROW_MAX_W := (COL_EDGE - ZONE_PW * 0.5) * 2.0

# ---- ROW DEPTHS (per-format; computed by _compute_rows at _ready) ----
## ROUND 35 layout - the user's alignment rules, matching the reference
## screenshot exactly:
##   - the RIGHT column (banished -> graveyard -> main deck) steps
##     toward the center with the SAME edge-to-edge separation as the
##     main zones, and the MAIN DECK's CENTER sits at the BACK EDGE of
##     the last spell/trap zone (the column moves clearly FORWARD - the
##     old deck corner sat a full zone-gap + half card behind it);
##   - the LEFT column (field spell + extra deck) uses that same
##     separation, moved forward so the EXTRA DECK's back edge aligns
##     with the MAIN DECK's back edge (hence ROW_EXTRA == ROW_DECK and
##     the field spell mirrors the graveyard depth);
##   - the two 5x2 grids sit CLOSE together - just the slim phase
##     strip between them, like the reference's nearly-touching grids.
var ROW_FRONT := 0.655   # banished slot (right column's front, toward the center)
var ROW_MZONE := 0.755   # monster row depth
var ROW_SZONE := 1.765   # spell/trap row depth
var ROW_GRAVE := 1.21    # graveyard depth (the field spell mirrors it)
var ROW_DECK := 2.22     # main deck depth (the extra deck mirrors it)
var ROW_FIELD := 1.21    # field spell depth (= ROW_GRAVE)
var ROW_EXTRA := 2.22    # extra deck depth (= ROW_DECK)
var HAND_Z := 2.72       # hand row z (ROUND 43: flush with the deck's back edge - closer to the field)

# ---- PHASE CONSOLE (a custom HBox3D between the two fields) ----
## ROUND 36: the pill row is the custom 3D HBox container (HBox3D)
## sitting IN the strip between the two players' fields, and every
## button is a textured BILLBOARD SPRITE (Sprite3D - the engine itself
## rotates it to face the camera, the glossy pill texture renders
## unshaded at full detail) with an Area3D collider so it is picked by
## interactions exactly like a regular UI button.
const PHASE_BTN_W := 0.66
## ROUND 44: the pills render a little bit THICKER (the user's
## "currently phases buttons are vertically thin, make them a little
## but thicker") - the theme's pill texture is a wide 620x135 strip
## (world height 0.144 at the 0.66 width), so the sprite stretches
## 1.5x vertically to ~0.22 tall and the collider follows.
const PHASE_BTN_H := 0.30
const PHASE_BTN_GAP := 0.15
const PHASE_PILL_STRETCH := 1.5
## The console's height in the center strip: ROUND 38 - the pills sit
## ALMOST ON the mat (0.04, down from 0.09 - the user's "the phase
## buttons container still floats slightly, move it down more"), their
## billboard tilt laying the pill flat into the strip like an inlay.
const PHASE_STRIP_Y := 0.04
const PHASE_TINT_BASE := Color(0.42, 0.62, 0.95, 1.0)
const PHASE_TINT_LIT := Color(0.60, 0.79, 1.0, 1.0)
## ROUND 41: the red family - the console reads RED while the OPPONENT
## (player B) holds the turn, blue while the local player does
const PHASE_TINT_BASE_RED := Color(0.90, 0.42, 0.42, 1.0)
const PHASE_TINT_LIT_RED := Color(1.0, 0.55, 0.46, 1.0)
## ROUND 30/36: the current phase's button reads AT A GLANCE - a vivid
## blue tint + a slow breathing pulse (Sprite3D has no emission; the
## tint rides the modulate so the glossy texture stays visible).
const PHASE_TINT_ACTIVE := Color(0.30, 0.62, 1.0, 1.0)
const PHASE_TINT_ACTIVE_RED := Color(0.98, 0.33, 0.28, 1.0)
## ROUND 41: the near hand row's ONE fixed recline - a straight,
## horizontal Tag-Force strip (the old camera-clamped pitch tilted the
## whole strip as the pane narrowed)
const HAND_RECLINE := -0.62

## Camera: the reference screenshot - fov 45, ~40 degrees down (the
## gentle table slope of the reference layout), look target biased
## toward the near player. ROUND 36: the SubViewport is a WINDOW, not a
## zoom driver - the framing is solved ONCE for the reference view size
## (VIEW_REF_W x VIEW_REF_H, the "custom minimum of view width"), a pane
## WIDER than the reference keeps this exact camera (the window simply
## shows more of the 3D world - no zoom in/out), and a pane NARROWER
## pushes the camera back proportionally (no zoom-out either: the field
## and the far player recede) while the NEAR hand row rides along the
## view axis so it keeps its distance from the view and its width
## shrinks with the pane. The camera also sits CAM_RISE_Y higher than
## the content without moving any of it (the near hand's bottoms crop
## below the frame edge) - see _apply_camera_pose.
const CAM_FOV := 45.0
## ROUND 44: the reference Tag-Force view looks down at roughly 50-65
## degrees (VLM analysis of the reference screenshot vs the current
## flatter 40-degree slope) - the pitch steps to 46 so the two field
## rows read more symmetric / less foreshortened like the reference.
const CAM_PITCH_DEG := 46.0
const CAM_LOOK_Z := 0.55
## ROUND 36 - the reference view size the framing is solved for (the
## CUSTOM minimum of view width, NOT the pane's actual minimum width).
const VIEW_REF_W := 1152.0
const VIEW_REF_H := 648.0
## ROUND 36 - the view sits this much higher than the content; nothing
## in the world moves (the hand rows included), so the current player's
## hand cards' bottoms read as clipped by the frame. ROUND 38: 0.8 ->
## 0.3 - the user's "move the 3D scene down 0.5 m" (still WITHOUT
## moving any content - the camera rise IS the scene's height in frame).
const CAM_RISE_Y := 0.3

## Hand row height (world y of both hand rows).
const HAND_Y := 0.72

var state: DuelState = null
var local_player := 0
## Which team's field sits at the NEAR side (bottom) of the view. Self
## mode flips this every turn so whoever plays is always in front.
var perspective := 0

var camera: Camera3D
var cards_root: Node3D
var field_root: Node3D
var fx_root: Node3D
var reveal_anchor: Node3D
var buttons_root: Node3D
var phase_console: Node3D = null
var phase_button_nodes := {}  # phase const -> {root, mesh, label, mat, area}

var vfx: DuelVfxPlayer = null
var reveal: DuelRevealOverlay = null

# state card -> view, view -> state card
var _views := {}  # Dictionary<ObjectID(actually Card object), DuelCardView>
var _zone_tiles := {}  # "%d/%d/%d" -> {tile, collider, highlight}
var _pile_badges := {}  # "%d/%d" -> Label3D (centered always-on-top counters)
## ROUND 32: per-monster-zone live texts - the LEVEL / RANK at the zone
## center and the ATK / DEF line at the zone bottom (keys "%d/%d/%d").
var _zone_level_badges := {}  # "%d/%d/%d" -> Label3D (level / rank text)
var _zone_stat_badges := {}   # "%d/%d/%d" -> Label3D (the ATK text, left of the zone)
## ROUND 41: the DEF text - its own label right of the zone (the ATK / DEF
## texts are SEPARATE, smaller, and side by side now)
var _zone_def_badges := {}
## ROUND 41: the duel settings' zone-texts toggle + the phase-texture
## cache (theme duel_vfx textures; cleared on theme change)
var _zone_texts_on := true
var _phase_tex_cache := {}
## Pile tiles with an ACTIVATABLE card inside (round 29): the engine's
## idle / battle chain list includes cards sitting in deck / extra /
## grave / banished - those piles glow so the player knows where to
## look (keys are "%d/%d" con/loc).
var _pile_active := {}
var _pile_t := 0.0
## ROUND 38: the PROJECTED badges - every pile counter and every zone
## stat text rides a fixed distance in front of the camera ON THE VIEW
## RAY through its zone's projected center, so the text sits CENTERED
## over its zone through the view projection (not at a fixed 3D offset
## above it, which reads displaced by parallax). Entries:
## {label: Label3D, world: Vector3 (zone center), dy: float (screen
## offset, fraction of the view height)}.
var _projected_badges: Array = []
## ROUND 38: the chain-link badges - the chains.png game icon + the
## link's sequence number rendered inside it, floating over the
## chain's handler card (see show_chain_badge / settle_chain_link).
var _chain_badges: Array = []
## The chains.png overlay texture (all themes; the default theme's copy
## is the fallback for custom themes without it).
const CHAIN_ICON := "res://assets/themes/default/textures/game_icons/chains.png"
var _focused_view: DuelCardView = null
var _hovered_view: DuelCardView = null
var _selectable_keys := {}  # card object -> true while selection mode
var _picked_keys: Array = []  # card objects currently in the pick set
var _zone_selection_flag := 0
var _zone_selection_count := 0
var _zone_selection_asked := -1
var _last_aspect := 0.0
## ROUND 38 - the distance the projected badges ride in front of the
## camera (on the view ray through the zone's projected center). At
## this distance the badge's tuned pixel size reads about as large as
## the old fixed-height counters did from the camera's field distance,
## and NO pile mesh can ever occlude it (it sits in front of them all).
const BADGE_DIST := 2.6
## ROUND 44 - screen offset (fraction of the view HEIGHT) from the
## zone's projected center to its LOCAL bottom edge, where the ATK /
## DEF pair sits centered (the level / rank / link text sits at the
## zone's own center - dy 0). The "local" flag on a badge flips this
## offset with the perspective so the FAR side's stats sit on ITS own
## bottom edge (the edge nearest that zone's owner).
const STAT_DY := 0.12
## Last pointer position in SubViewport coordinates (see _input).
var _last_mouse := Vector2.INF
## Last hand-plane camera depth per side (ROUND 34: detects that the
## squeeze budget moved - a camera refit / perspective swing - and
## re-solves the hand row).
var _hand_fit_depth := [0.0, 0.0]
## ROUND 36: the two hand row containers (real HBox3D nodes - one per
## side; the NEAR one rides the camera on narrower panes, keeping its
## distance from the view).
var _hand_rows: Array[HBox3D] = []
## ROUND 36: the live pane size (the SubViewport's visible rect) - the
## WINDOW whose width is compared against VIEW_REF_W (no zoom when it
## changes; only a narrower-than-reference pane recedes the camera).
var _pane_w := 0.0
var _pane_h := 0.0

## Center points used for camera fitting (mat incl. piles + hand).
const FIELD_HALF_W := COL_EDGE + ZONE_PW * 0.5 + 0.20
var FIELD_HALF_D := 3.45

## Generated outline textures (white borders - tinted by the material).
static var _outline_cache := {}
## Generated phase-pill textures (see make_pill_texture).
static var _pill_cache := {}

## Card-art fallback counters (cover = missing image).
var _art_missing := 0
var _art_loaded := 0
var _art_reported := false
## Card codes whose small texture was already requested (lazy faces).
var _face_requested := {}


func _init(duel_state: DuelState, local: int) -> void:
		state = duel_state
		local_player = local


## ROUND 35 - the format-dependent row depths (see the ROW_* var block
## for the full alignment rules). Runs before anything builds; the
## values only depend on the layout dictionary.
func _compute_rows() -> void:
		var em_zones := int(state.layout.get("extra_monster_zones", 0))
		var pendulum_dedicated := int(state.layout.get("pendulum_zones", 0)) > 0 \
						and not bool(state.layout.get("pendulum_shared", false))
		if em_zones > 0:
				# Link era: the shared extra monster tiles (0.91 deep at
				# z = 0) need one zone-gap of clearance from each grid
				ROW_MZONE = ZONE_SIDE + ZONE_GAP
		else:
				# classic mat: the monster front edge one gap past the strip
				ROW_MZONE = CENTER_HALF + ZONE_GAP + ZONE_SIDE * 0.5
		ROW_SZONE = ROW_MZONE + ZONE_SIDE * 0.5 + ZONE_GAP + ZONE_SIDE * 0.5
		# the MAIN DECK's CENTER at the BACK EDGE of the last spell/trap
		# zone (the user's alignment rule); the column then steps toward
		# the center with the main zones' edge-to-edge separation
		ROW_DECK = ROW_SZONE + ZONE_SIDE * 0.5
		ROW_GRAVE = ROW_DECK - (ZONE_PD + ZONE_GAP)
		ROW_FRONT = ROW_GRAVE - (ZONE_PD + ZONE_GAP)
		# the EXTRA DECK's back edge aligns with the main deck's back
		# edge (same center depth); the field spell mirrors the grave
		ROW_EXTRA = ROW_DECK
		ROW_FIELD = ROW_GRAVE
		if pendulum_dedicated:
				# the dedicated Pendulum era (pre-MR4) needs a 4th slot
				# in the right column (banished / grave / pendulum /
				# deck): the deck pile steps one more full slot back so
				# nothing overlaps (its pendulum tile takes the slot the
				# deck vacates - see _build_field)
				ROW_DECK = ROW_GRAVE + (ZONE_PD + ZONE_GAP) * 2.0
		# ROUND 44: the row plane steps 0.30 TOWARD the field from the
		# deck's back edge (the user's round-44 report: "still need to
		# make hand cards of players closer to field") - the strip reads
		# nearly attached to the bottom of the field like the reference
		# screenshot; the near row's shared recline leans the card tops
		# over that edge and _clip_near_hand_row parks the card BOTTOMS
		# past the frame's bottom edge.
		HAND_Z = ROW_DECK + ZONE_PD * 0.5 - 0.30
		FIELD_HALF_D = HAND_Z + 0.42


func _ready() -> void:
		_compute_rows()
		_build_world()
		_build_field()
		_layout_all(true)
		# card art that lands later must reach the 3D faces directly
		# (the scene also listens - two listeners, zero missed updates)
		if not CardThumbnailLoader.small_thumbnail_loaded.is_connected(_on_thumbnail_arrived):
				CardThumbnailLoader.small_thumbnail_loaded.connect(_on_thumbnail_arrived)
		# relayout + camera fit on every viewport resize (realtime splitter):
		# the camera refits FIRST so the hand row immediately re-solves its
		# squeeze budget against the NEW live plane distance (the _process
		# drift check catches any later camera movement as well)
		var vp := get_viewport()
		if vp != null:
				vp.size_changed.connect(func() -> void:
						_fit_camera()
						_layout_hands(true)
				)
		# ROUND 41: the phase-pill textures follow theme switches
		if not ThemeManager.theme_changed.is_connected(_on_theme_changed_tex):
				ThemeManager.theme_changed.connect(_on_theme_changed_tex)


func _on_theme_changed_tex(_theme_name: String) -> void:
		_phase_tex_cache.clear()
		for phase_const in phase_button_nodes:
				var btn := phase_button_nodes[phase_const] as Node3D
				if btn != null:
						_apply_phase_visual(btn)


# ============================================================
# OUTLINE TEXTURES (generated - no external assets needed)
# ============================================================

## A white outline square: thick border + brighter corner accents + a
## very faint fill. Tinted per zone via the material's albedo_color.
static func make_outline_texture() -> ImageTexture:
		return _outline_tex(128, 128, 7)


## ROUND 35 - the phase pills carry REAL glossy textures ("give the
## phase buttons textures", the reference strip's aqua pills): a dark
## rim RING, a light inner ring, a bright SPECULAR band under the top
## rim, a strong vertical body gradient and a shaded bottom edge; the
## pressed variant flips the gloss to the bottom edge for the inset
## look. The texture is near-white grayscale so the button's albedo
## tint colors it; `bright` scales it (hover = brighter, disabled =
## dimmer), `inset` flips the bevel. The structure is deliberately
## pronounced - the old faint two-stop gradient read as a flat fill.
static func make_pill_texture(bright := 1.0, inset := false) -> ImageTexture:
		var key := "pill3/%.3f/%s" % [bright, str(inset)]
		if _pill_cache.has(key):
				return _pill_cache[key]
		var w := 256
		var h := 96
		var radius := 40.0
		var rim := 7.0
		var img := Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
		var hx := w * 0.5
		var hy := h * 0.5
		for y in h:
				for x in w:
						# rounded-rect signed distance (pixel centers)
						var p := Vector2(x - hx + 0.5, y - hy + 0.5)
						var q := Vector2(absf(p.x) - (hx - radius),
										absf(p.y) - (hy - radius))
						var sd := Vector2(maxf(q.x, 0.0), maxf(q.y, 0.0)).length() \
										+ minf(maxf(q.x, q.y), 0.0) - radius
						if sd > 0.0:
								img.set_pixel(x, y, Color(0, 0, 0, 0))
								continue
						var t := (p.y + hy) / float(h)   # 0 top .. 1 bottom
						# glossy body gradient: bright top -> deep bottom
						var v := 0.92 - 0.38 * t
						if not inset:
								# specular band under the top rim
								if p.y < -hy + rim + 15.0:
										var g1 := clampf((p.y + hy - rim) / 15.0, 0.0, 1.0)
										v += 0.14 * (1.0 - g1)
								# shaded inner bottom edge
								if p.y > hy - rim - 10.0:
										var g2 := clampf((hy - rim - p.y) / 10.0, 0.0, 1.0)
										v -= 0.10 * (1.0 - g2)
						else:
								# pressed: the gloss flips to the bottom
								if p.y > hy - rim - 15.0:
										var g3 := clampf((hy - p.y - rim) / 15.0, 0.0, 1.0)
										v += 0.12 * (1.0 - g3)
								if p.y < -hy + rim + 10.0:
										var g4 := clampf((p.y + hy - rim) / 10.0, 0.0, 1.0)
										v -= 0.10 * (1.0 - g4)
						# light inner ring separating rim from the body
						if sd > -(rim + 3.0):
								v = 0.62
						# dark rim ring (the pill's outline)
						if sd > -rim:
								v = 0.20
						v = clampf(v * bright, 0.0, 1.0)
						img.set_pixel(x, y, Color(v, v, v, 1.0))
		var tex := ImageTexture.create_from_image(img)
		_pill_cache[key] = tex
		return tex


static func _outline_tex(w: int, h: int, border: int) -> ImageTexture:
		var key := "%d/%d/%d" % [w, h, border]
		if _outline_cache.has(key):
				return _outline_cache[key]
		var img := Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
		img.fill(Color(1, 1, 1, 0.055))
		var line := Color(1, 1, 1, 0.92)
		img.fill_rect(Rect2i(0, 0, w, border), line)
		img.fill_rect(Rect2i(0, h - border, w, border), line)
		img.fill_rect(Rect2i(0, 0, border, h), line)
		img.fill_rect(Rect2i(w - border, 0, border, h), line)
		# corner accents (deliberate playmat look)
		var accent := border + 5
		img.fill_rect(Rect2i(0, 0, accent, accent), Color(1, 1, 1, 1))
		img.fill_rect(Rect2i(w - accent, 0, accent, accent), Color(1, 1, 1, 1))
		img.fill_rect(Rect2i(0, h - accent, accent, accent), Color(1, 1, 1, 1))
		img.fill_rect(Rect2i(w - accent, h - accent, accent, accent), Color(1, 1, 1, 1))
		var tex := ImageTexture.create_from_image(img)
		_outline_cache[key] = tex
		return tex


# ============================================================
# WORLD CONSTRUCTION
# ============================================================

func _build_world() -> void:
		camera = Camera3D.new()
		camera.fov = CAM_FOV
		camera.near = 0.05
		camera.far = 120.0
		camera.current = true
		add_child(camera)

		# dark frame behind the mat (the old game's abstract background);
		# the field materials are unshaded so this is pure clear color
		var world_env := WorldEnvironment.new()
		var env := Environment.new()
		env.background_mode = Environment.BG_COLOR
		env.background_color = Color(0.045, 0.05, 0.075)
		env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		env.ambient_light_color = Color.WHITE
		env.ambient_light_energy = 1.0
		world_env.environment = env
		add_child(world_env)

		# NO lights: every material in the scene is UNSHADED direct
		# albedo texture (no PBR, no physical lighting, textures at
		# full color)

		field_root = Node3D.new()
		field_root.name = "Field"
		add_child(field_root)
		cards_root = Node3D.new()
		cards_root.name = "Cards"
		add_child(cards_root)
		fx_root = Node3D.new()
		fx_root.name = "Fx"
		add_child(fx_root)
		buttons_root = Node3D.new()
		buttons_root.name = "Buttons"
		add_child(buttons_root)
		reveal_anchor = Node3D.new()
		reveal_anchor.name = "Reveal"
		add_child(reveal_anchor)

		vfx = DuelVfxPlayer.new()
		vfx.name = "VfxPlayer"
		fx_root.add_child(vfx)

		reveal = DuelRevealOverlay.new()
		reveal.name = "RevealOverlay"
		reveal_anchor.add_child(reveal)

		# ROUND 36: both hand rows are real HBox3D containers - one per
		# side, sitting at the row planes; their slot markers solve the
		# centered / bounded / compressing row (see _layout_hands), and
		# the NEAR row RIDES the camera when the pane narrows (the row
		# keeps its distance from the view - see _update_hand_row_shift)
		for p in 2:
				var row := HBox3D.new()
				row.name = "HandRow%d" % p
				row.position = Vector3(0.0, HAND_Y, HAND_Z * (1.0 if p == 0 else -1.0))
				row.separation = HAND_PREFERRED_GAP
				cards_root.add_child(row)
				_hand_rows.append(row)


## Flat unshaded quad facing up at the given height.
func _add_mat_patch(size_w: float, size_d: float, y: float, color: Color, patch_name := "Patch") -> MeshInstance3D:
		var patch := MeshInstance3D.new()
		patch.name = patch_name
		var plane := PlaneMesh.new()
		plane.size = Vector2(size_w, size_d)
		patch.mesh = plane
		patch.position = Vector3(0, y, 0)
		var mat := StandardMaterial3D.new()
		mat.albedo_color = color
		# ROUND 43: the gray panels are FULLY TRANSPARENT (the user's
		# "make them transparent completely") - only the zone outline
		# tiles + the dark void behind them render
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		patch.material_override = mat
		field_root.add_child(patch)
		return patch


## Builds the whole field: the flat mat + one OUTLINED SQUARE PLANE per
## zone (the simple method - borders read at any zoom, nothing depends
## on a painted texture). The ZONE GRID follows the duel format
## (monster / spell row columns, corner piles, pendulum tiles in the
## Pendulum era, shared outer-spell pendulum + extra monster zones in
## the Link era, 3 columns in Speed Duel - see state.layout).
func _build_field() -> void:
		# ROUND 43: the gray VOID / MAT / CENTER-BAND panels are now
		# FULLY TRANSPARENT (alpha 0) - the 3D duel world shows only the
		# dark backdrop + the zone outline tiles (the user's "gray panels
		# .. make them transparent completely"); the patches stay in the
		# tree so any future mat texture can be dropped onto them
		_add_mat_patch(FIELD_HALF_W * 2.0 + 9.0, FIELD_HALF_D * 2.0 + 9.0, -0.06,
								Color(0.315, 0.325, 0.345, 0.0), "Void")
		_add_mat_patch(FIELD_HALF_W * 2.0 + 1.5, FIELD_HALF_D * 2.0 + 1.9, -0.002,
								Color(0.415, 0.425, 0.44, 0.0), "Mat")
		_add_mat_patch(FIELD_HALF_W * 2.0 + 1.1, (ROW_MZONE - ZONE_SIDE * 0.5) * 2.0, 0.0,
								Color(0.465, 0.475, 0.49, 0.0), "CenterBand")

		# PER-SIDE tints like the reference screenshot: YOUR zones (team 0,
		# near side) SALMON / PINK outlines, the OPPONENT's (team 1, far
		# side) RED - every zone of a side shares the side's color.
		var mine_mat := _make_zone_material(Color(0.96, 0.52, 0.5))
		var theirs_mat := _make_zone_material(Color(0.85, 0.2, 0.16))

		var mzones: int = state.layout["monster_zones"]
		var szones: int = state.layout["spell_zones"]

		# THE FORMAT MAT (per player, mirrored across the center line -
		# ROUND 35 = the reference screenshot's layout exactly:
		#   pink 5x2 main grid (monster row toward the center, spell/trap
		#   row toward the player);
		#   LEFT column  = field spell + extra deck (the orange strip) -
		#                  every column slot steps with the MAIN-ZONE
		#                  separation, the extra deck's back edge aligns
		#                  with the main deck's, the field spell mirrors
		#                  the graveyard depth (between the two rows,
		#                  like the official mat);
		#   RIGHT column = banished (front slot, toward the center) ->
		#                  graveyard -> main deck (the purple strip) -
		#                  the deck's CENTER sits at the back edge of the
		#                  last spell/trap zone.
		#   The Pendulum era fills both columns' third slot with its
		#   pendulum tiles (field spell moves to the front slot); the
		#   Link era adds the shared extra monster zones in the strip.
		var pendulum_tiles: int = state.layout.get("pendulum_zones", 0)
		var pendulum_shared: bool = state.layout.get("pendulum_shared", false)
		for p in 2:
				var side_mat := mine_mat if p == 0 else theirs_mat
				for i in mzones:
						var pos := _side_pos(p, _grid_x(i, mzones), ROW_MZONE)
						_add_zone_tile(p, C.LOCATION_MZONE, i, pos.x, pos.z, side_mat)
				for i in szones:
						var spos := _side_pos(p, _grid_x(i, szones), ROW_SZONE)
						_add_zone_tile(p, C.LOCATION_SZONE, i, spos.x, spos.z, side_mat)
				# LEFT column (orange): field spell + extra deck. The
				# 180-degree rotation places the opponent's on the
				# viewer's right. Pendulum era: field spell to the front
				# slot + its pendulum tile at the mid depth.
				var field_row := ROW_FIELD if pendulum_tiles <= 0 else ROW_FRONT
				var fpos := _side_pos(p, -COL_EDGE, field_row)
				_add_zone_tile(p, C.LOCATION_SZONE, 5, fpos.x, fpos.z, side_mat, "FIELD")
				var epos := _side_pos(p, -COL_EDGE, ROW_EXTRA)
				_add_zone_tile(p, C.LOCATION_EXTRA, 0, epos.x, epos.z, side_mat)
				# RIGHT column (purple): banished (front) -> graveyard ->
				# main deck, all stepping with the main-zone separation
				var rpos := _side_pos(p, COL_EDGE, ROW_FRONT)
				_add_zone_tile(p, C.LOCATION_REMOVED, 0, rpos.x, rpos.z, side_mat)
				var gpos := _side_pos(p, COL_EDGE, ROW_GRAVE)
				_add_zone_tile(p, C.LOCATION_GRAVE, 0, gpos.x, gpos.z, side_mat)
				var dpos := _side_pos(p, COL_EDGE, ROW_DECK)
				_add_zone_tile(p, C.LOCATION_DECK, 0, dpos.x, dpos.z, side_mat)
				# PENDULUM ERA: pendulum tiles - the left one at the column's
				# mid depth (between field spell and extra deck), the right
				# one at the slot the deck pile vacated (between graveyard
				# and deck)
				if pendulum_tiles > 0:
						var pl := _side_pos(p, -COL_EDGE, ROW_GRAVE)
						_add_zone_tile(p, C.LOCATION_SZONE, 6, pl.x, pl.z, side_mat, "P")
						var pr := _side_pos(p, COL_EDGE, ROW_GRAVE + (ZONE_PD + ZONE_GAP))
						_add_zone_tile(p, C.LOCATION_SZONE, 7, pr.x, pr.z, side_mat, "P")
				# LINK ERA: the outer spell/trap zones double as the
				# pendulum zones - a P badge beside each outer tile
				if pendulum_shared:
						var cap_l := _side_pos(p, _grid_x(0, szones) - 0.62, ROW_SZONE)
						_add_side_caption("P", cap_l.x, cap_l.z)
						var cap_r := _side_pos(p, _grid_x(szones - 1, szones) + 0.62, ROW_SZONE)
						_add_side_caption("P", cap_r.x, cap_r.z)

		# extra monster zones exist ONLY in Link formats (MR4 / MR5) -
		# each shared spot sits in the center strip IN FRONT OF the
		# fourth monster column of the side that owns the slot
		for i in int(state.layout["extra_monster_zones"]):
				_add_em_zone_tile(i)

		_build_phase_console()


## Maps a NEAR-side (team 0) mat position to the given team's side:
## team 0 keeps it, team 1 is the SAME mat ROTATED 180 DEGREES about
## the table center (x -> -x, z -> -z) - a clone, never a mirror (each
## player's deck stays on their OWN right, like a real table).
func _side_pos(p: int, x: float, z: float) -> Vector3:
		if p == 0:
				return Vector3(x, 0.0, z)
		return Vector3(-x, 0.0, -z)


## Small dim caption beside a zone tile (the P badges marking the
## Link-era outer spell/trap zones as pendulum zones).
func _add_side_caption(text: String, x: float, z: float) -> void:
		var label := Label3D.new()
		label.text = text
		label.font_size = 40
		label.pixel_size = 0.0035
		label.modulate = Color(0.75, 0.78, 0.72, 0.85)
		label.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
		label.outline_size = 6
		label.position = Vector3(x, 0.012, z)
		field_root.add_child(label)


## The x position of grid column `i` out of `count` (centered).
func _grid_x(i: int, count: int) -> float:
		return (float(i) - (count - 1) * 0.5) * GRID_STEP


## Zone material: the shared white outline texture tinted per zone.
func _make_zone_material(tint: Color) -> StandardMaterial3D:
		var mat := StandardMaterial3D.new()
		mat.albedo_texture = make_outline_texture()
		mat.albedo_color = tint
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		return mat


## The outlined square plane facing up.
func _make_zone_quad(x: float, y: float, z: float, mat: StandardMaterial3D, size := Vector2(ZONE_W, ZONE_H)) -> MeshInstance3D:
		var tile := MeshInstance3D.new()
		var plane := PlaneMesh.new()
		plane.size = size
		tile.mesh = plane
		tile.position = Vector3(x, y, z)
		tile.material_override = mat
		return tile


## The tile size of one zone: the MAIN monster / spell-trap squares
## have the card's LENGTH as their side; every other zone (piles,
## field, pendulum) is exactly the card mesh's footprint.
func _zone_size(_con: int, loc: int, seq: int) -> Vector2:
		var main := (loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE) and seq <= 4
		return Vector2(ZONE_SIDE, ZONE_SIDE) if main else Vector2(ZONE_PW, ZONE_PD)


## Plain colored quad facing up (highlights).
func _make_plain_quad(x: float, y: float, z: float, size: Vector2, color: Color) -> MeshInstance3D:
		var quad := MeshInstance3D.new()
		var plane := PlaneMesh.new()
		plane.size = size
		quad.mesh = plane
		quad.position = Vector3(x, y, z)
		var mat := StandardMaterial3D.new()
		mat.albedo_color = color
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		quad.material_override = mat
		return quad


## One outlined zone plane + highlight + picking collider (+ a small
## caption for the named zones). Pile zones (deck / extra / grave /
## banished) instead carry a CENTERED, ALWAYS-ON-TOP billboard COUNTER
## (live card count - readable through the meshes whatever the pile
## height, projected toward the camera).
func _add_zone_tile(con: int, loc: int, seq: int, x: float, z: float, mat: StandardMaterial3D, caption := "") -> void:
		var zsize := _zone_size(con, loc, seq)
		var tile := _make_zone_quad(x, 0.002, z, mat, zsize)
		field_root.add_child(tile)

		# selection highlight quad (same shape, brighter, initially hidden)
		var hi := _make_plain_quad(x, 0.006, z, zsize + Vector2(0.06, 0.06),
						Color(1.0, 0.85, 0.25, 0.0))
		field_root.add_child(hi)

		# picking collider - LOW: the top stays BELOW the card
		# colliders (~0.097 high) so a card lying on the tile ALWAYS
		# wins the pick ray (Godot physics picking delivers the input to
		# the CLOSEST collider only - a taller tile collider here ate
		# every click aimed at field cards, "cannot interact with
		# field's cards"). Empty zones / pile tiles stay clickable.
		var area := Area3D.new()
		area.position = Vector3(x, 0.015, z)
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(zsize.x + 0.06, 0.03, zsize.y + 0.06)
		shape.shape = box
		area.add_child(shape)
		field_root.add_child(area)
		area.input_event.connect(func(_cam, event, _pos, _n, _s):
				if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
						zone_clicked.emit({"con": con, "loc": loc, "seq": seq})
		)

		_zone_tiles["%d/%d/%d" % [con, loc, seq]] = {
				"tile": tile, "highlight": hi, "area": area,
				"con": con, "loc": loc, "seq": seq,
				"base_tint": (mat.albedo_color as Color),
		}

		# ROUND 44: the BANISHED zone's old negate-texture plate is GONE -
		# the zone reads as a plain outline FRAME like every other zone
		# (the user's "banished/removed cards zone still has a gray fill,
		# should be just a frame just as other zones"). Negated CARDS
		# still wear their own negate badge overlay.
		if loc == C.LOCATION_DECK or loc == C.LOCATION_EXTRA \
						or loc == C.LOCATION_GRAVE or loc == C.LOCATION_REMOVED:
				# PILE COUNTER: the zone's live card count, projected to sit
				# CENTERED over the pile through the view (ROUND 38 - see
				# _update_projected_badges), drawn without depth
				# interference from the pile meshes
				var counter := Label3D.new()
				counter.text = "0"
				counter.font_size = 96
				counter.pixel_size = 0.0009
				counter.modulate = Color(1.0, 0.93, 0.6, 0.96)
				counter.outline_size = 14
				counter.outline_modulate = Color(0.05, 0.04, 0.0, 0.9)
				counter.billboard = BaseMaterial3D.BILLBOARD_ENABLED
				counter.no_depth_test = false
				counter.render_priority = 20
				counter.position = Vector3(x, 0.42, z)
				field_root.add_child(counter)
				_pile_badges["%d/%d" % [con, loc]] = counter
				_projected_badges.append({"label": counter,
								"world": Vector3(x, 0.05, z), "dy": 0.0})
				return
		if loc == C.LOCATION_MZONE and seq <= 4:
				# ROUND 38/44: the LEVEL / RANK / LINK text sits at the
				# CENTER of the zone itself and the ATK / DEF texts sit
				# side by side at the CENTER of the zone's LOCAL bottom
				# edge (the edge nearest the zone's OWNER - it flips with
				# the perspective so the far side's stats read on its own
				# bottom edge too). All are PROJECTED to sit centered over
				# the zone through the view (per-frame, see
				# _update_projected_badges). The ATK / DEF colors match
				# the card preview UI (green boosted / red reduced /
				# white untouched, non-active positions darker).
				var level_lbl := Label3D.new()
				level_lbl.text = ""
				level_lbl.font_size = 96
				level_lbl.pixel_size = 0.0008
				level_lbl.outline_size = 14
				level_lbl.outline_modulate = Color(0.03, 0.03, 0.05, 0.92)
				level_lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
				level_lbl.no_depth_test = false
				level_lbl.render_priority = 20
				level_lbl.position = Vector3(x, 0.42, z)
				level_lbl.modulate = Color(1, 1, 1, 0)
				field_root.add_child(level_lbl)
				_zone_level_badges["%d/%d/%d" % [con, loc, seq]] = level_lbl
				_projected_badges.append({"label": level_lbl,
								"world": Vector3(x, 0.05, z), "dy": 0.0,
								"con": con})
				var stat_lbl := Label3D.new()
				stat_lbl.text = ""
				stat_lbl.font_size = 96
				# ROUND 44: a little bit larger again (the user's round-44
				# "atk/def field texts should be just a little bit larger")
				stat_lbl.pixel_size = 0.00062
				stat_lbl.outline_size = 12
				stat_lbl.outline_modulate = Color(0.03, 0.03, 0.05, 0.92)
				stat_lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
				stat_lbl.no_depth_test = false
				stat_lbl.render_priority = 20
				stat_lbl.position = Vector3(x, 0.42, z)
				stat_lbl.modulate = Color(1, 1, 1, 0)
				field_root.add_child(stat_lbl)
				_zone_stat_badges["%d/%d/%d" % [con, loc, seq]] = stat_lbl
				_projected_badges.append({"label": stat_lbl,
								"world": Vector3(x, 0.05, z), "dy": STAT_DY,
								"dx": -0.032, "local": true, "con": con})
				# ROUND 41/44: the DEF text - its own label beside the ATK
				# at the zone's local bottom-edge center (ATK left, DEF
				# right of the pair)
				var def_lbl := Label3D.new()
				def_lbl.text = ""
				def_lbl.font_size = 96
				def_lbl.pixel_size = 0.00062
				def_lbl.outline_size = 12
				def_lbl.outline_modulate = Color(0.03, 0.03, 0.05, 0.92)
				def_lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
				def_lbl.no_depth_test = false
				def_lbl.render_priority = 20
				def_lbl.position = Vector3(x, 0.42, z)
				def_lbl.modulate = Color(1, 1, 1, 0)
				field_root.add_child(def_lbl)
				_zone_def_badges["%d/%d/%d" % [con, loc, seq]] = def_lbl
				_projected_badges.append({"label": def_lbl,
								"world": Vector3(x, 0.05, z), "dy": STAT_DY,
								"dx": 0.032, "local": true, "con": con})
		if caption != "":
				var label := Label3D.new()
				label.text = caption
				label.font_size = 40
				label.pixel_size = 0.0035
				label.modulate = Color(0.75, 0.78, 0.72, 0.85)
				label.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
				label.no_depth_test = false
				label.outline_size = 6
				# beside the zone, on the outer mat margin - never on a tile
				label.position = Vector3(x + (0.62 if x >= 0.0 else -0.62), 0.012, z)
				field_root.add_child(label)


## One shared extra-monster-zone spot (Link formats, MR4+): a square
## tile in the center strip IN FRONT OF the fourth monster column of
## the side that owns the slot, registered under BOTH players'
## MIRRORED logical slots (physical left = team 0's mzone
## seq 5 = team 1's seq 6 - the core's is_location_useable conflicts
## 0-seq-5 with 1-seq-6, so ONE clickable tile serves both picks).
func _add_em_zone_tile(phys: int) -> void:
		# the fourth monster column's x (grid columns are shared), the
		# physical right spot (phys 0) flanks the near side's 4th zone
		var x := _grid_x(3, int(state.layout["monster_zones"])) * (1.0 if phys == 0 else -1.0)
		var em_mat := _make_zone_material(Color(0.85, 0.7, 0.25))
		var em_size := Vector2(ZONE_SIDE, ZONE_SIDE)
		var tile := _make_zone_quad(x, 0.002, 0.0, em_mat, em_size)
		field_root.add_child(tile)
		var hi := _make_plain_quad(x, 0.006, 0.0,
										em_size + Vector2(0.06, 0.06), Color(1.0, 0.85, 0.25, 0.0))
		field_root.add_child(hi)
		var area := Area3D.new()
		area.position = Vector3(x, 0.015, 0.0)
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(em_size.x + 0.06, 0.03, em_size.y + 0.06)
		shape.shape = box
		area.add_child(shape)
		field_root.add_child(area)
		area.input_event.connect(func(_cam, event, _pos, _n, _s):
				if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
						zone_clicked.emit(_resolve_em_zone(phys))
		)
		for con in 2:
				var seq := (5 + phys) if con == 0 else (6 - phys)
				_zone_tiles["%d/%d/%d" % [con, C.LOCATION_MZONE, seq]] = {
								"tile": tile, "highlight": hi, "area": area,
								"con": con, "loc": C.LOCATION_MZONE, "seq": seq,
								"base_tint": Color(0.85, 0.7, 0.25),
								"em": true, "em_phys": phys,
				}
		var label := Label3D.new()
		label.text = "EX"
		label.font_size = 40
		label.pixel_size = 0.0035
		label.modulate = Color(0.8, 0.72, 0.45, 0.85)
		label.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
		label.outline_size = 6
		# small corner tag INSIDE the tile (the strip is fully packed)
		label.position = Vector3(x - em_size.x * 0.28, 0.012, em_size.y * 0.30)
		field_root.add_child(label)


# ============================================================
# PHASE CONSOLE (the custom HBox3D container between the fields)
# ============================================================

## ROUND 36: the phase console is the custom 3D HBox CONTAINER (HBox3D)
## sitting IN the strip between the two players' fields - not a floating
## bar above the mat. Every button is a textured BILLBOARD SPRITE
## (Sprite3D: the engine itself rotates the quad to face the camera, so
## the glossy pill texture renders unshaded and undistorted from either
## side) with an Area3D collider, hover / press / click states - picked
## by interactions exactly like a regular UI button.
## Pill order left-to-right: SP DP M1 BP M2 EP (the reference bar).
func _build_phase_console() -> void:
		phase_console = HBox3D.new()
		phase_console.name = "PhaseConsole"
		phase_console.position = Vector3(0.0, PHASE_STRIP_Y, 0.0)
		phase_console.separation = PHASE_BTN_GAP
		buttons_root.add_child(phase_console)
		var defs := [
				["SP", C.PHASE_STANDBY, -1],
				["DP", C.PHASE_DRAW, -1],
				["M1", C.PHASE_MAIN1, -1],
				["BP", C.PHASE_BATTLE, 6],
				["M2", C.PHASE_MAIN2, 2],
				["EP", C.PHASE_END, 7],
		]
		for i in defs.size():
				var btn := _make_phase_button(str(defs[i][0]), int(defs[i][2]))
				btn.set_meta("box_width", PHASE_BTN_W)
				phase_console.add_child(btn)
				phase_button_nodes[int(defs[i][1])] = btn
		phase_console.relayout()
		_order_phase_console()


## ROUND 41/43: the console reads LEFT-TO-RIGHT for the CURRENT VIEWER.
## The world +X axis runs screen-right for player A's camera but
## screen-LEFT for player B's mirrored camera, so the children order
## flips with the perspective so SP DP M1 BP M2 EP always reads
## left-to-right on screen. ROUND 43 BUGFIX: the old loop moved each
## child to ITS OWN current index - a no-op - so after flipping to
## player B and back, player A kept B's right-to-left order. The
## children are now re-ordered from the CANONICAL phase sequence every
## time (SP DP M1 BP M2 EP), reversed for perspective 1.
func _order_phase_console() -> void:
		if phase_console == null:
				return
		var canonical: Array = [C.PHASE_STANDBY, C.PHASE_DRAW, C.PHASE_MAIN1,
						C.PHASE_BATTLE, C.PHASE_MAIN2, C.PHASE_END]
		var idx := 0
		for phase_const in canonical:
				var btn := phase_button_nodes.get(phase_const) as Node3D
				if btn != null and btn.get_parent() == phase_console:
						phase_console.move_child(btn, idx)
						idx += 1
		if perspective == 1:
				# player B's camera: world +X runs screen-LEFT - flip the
				# solved row so SP still reads on the viewer's LEFT
				var kids := phase_console.get_children()
				kids.reverse()
				for i in kids.size():
						phase_console.move_child(kids[i], i)
		phase_console.relayout()


## One phase button: a textured BILLBOARD Sprite3D (the pill) + a
## billboard Label3D on top of it + an Area3D collider, all children of
## one Node3D root that the HBox3D container positions. The sprite's
## engine-level billboarding makes the pill read as a flat UI button
## facing the viewer from any camera position; the label carries its own
## billboard + no_depth_test so the text always sits readable ON the pill.
func _make_phase_button(text: String, command: int) -> Node3D:
		var btn := Node3D.new()
		btn.name = "PhaseButton_%s" % text

		var sprite := Sprite3D.new()
		sprite.name = "Sprite"
		sprite.texture = _phase_texture("phase_button")
		if sprite.texture == null:
				sprite.texture = make_pill_texture(1.0)
		# the world width is fixed (PHASE_BTN_W); the texture's own pixel
		# width sets the pixel_size (theme pills are 620-wide, the
		# generated fallback 256)
		sprite.pixel_size = PHASE_BTN_W / maxf(1.0, float((sprite.texture as Texture2D).get_width()))
		# ROUND 44: the vertical stretch that thickens the slim pill
		# texture (see PHASE_PILL_STRETCH); the label / collider sit
		# unstretched beside it
		sprite.scale = Vector3(1.0, PHASE_PILL_STRETCH, 1.0)
		sprite.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		# Sprite3D renders unshaded by default - the glossy texture
		# shows at full detail (no lighting washing it out)
		btn.add_child(sprite)

		var label := Label3D.new()
		label.name = "Label"
		label.text = text
		label.font_size = 96
		label.pixel_size = 0.0016
		label.modulate = Color(0.97, 0.98, 1.0)
		label.outline_size = 12
		label.outline_modulate = Color(0.06, 0.1, 0.18, 0.9)
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		# always readable on top of its own pill
		label.no_depth_test = true
		label.render_priority = 6
		btn.add_child(label)

		var area := Area3D.new()
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(PHASE_BTN_W + 0.06, PHASE_BTN_H + 0.06, 0.09)
		shape.shape = box
		area.add_child(shape)
		area.name = "Area"
		area.input_ray_pickable = false
		btn.add_child(area)
		# the whole button reacts as one: entering / exiting any part
		# of it highlights the pill (the area is a sibling of the sprite
		# so it never blocks the label)
		area.mouse_entered.connect(func() -> void: _on_phase_hover(btn, true))
		area.mouse_exited.connect(func() -> void: _on_phase_hover(btn, false))
		area.input_event.connect(func(_cam, event, _pos, _n, _s):
				if event is InputEventMouseButton and event.pressed \
								and event.button_index == MOUSE_BUTTON_LEFT:
						var state_d: Dictionary = btn.get_meta("state", {})
						if bool(state_d.get("enabled", false)):
								_on_phase_pressed_visual(btn)
								command_button_pressed.emit(int(state_d.get("command", -1)))
		)
		btn.set_meta("state", {"command": command, "enabled": false,
						"phase": -1, "flow": false})
		return btn


func _on_phase_hover(btn: Node3D, on: bool) -> void:
		var state_d: Dictionary = btn.get_meta("state", {})
		state_d["hover"] = on
		btn.set_meta("state", state_d)
		_apply_phase_visual(btn)


## The pressed feedback: the inset (flipped-gloss) texture for a beat,
## then back to whatever the hover state calls for.
func _on_phase_pressed_visual(btn: Node3D) -> void:
		var state_d: Dictionary = btn.get_meta("state", {})
		state_d["pressed"] = true
		btn.set_meta("state", state_d)
		_apply_phase_visual(btn)
		var tw := create_tween()
		tw.tween_interval(0.12)
		var after := func() -> void:
				if not is_instance_valid(btn):
						return
				var sd: Dictionary = btn.get_meta("state", {})
				sd["pressed"] = false
				btn.set_meta("state", sd)
				_apply_phase_visual(btn)
		tw.tween_callback(after)


## ONE place that maps a button's state dict onto its visuals: the
## texture (the THEME's duel_vfx pill set - hover / pressed / disabled -
## with the generated pill as the no-texture fallback), the tint
## (ROUND 41: RED while the opponent holds the turn, blue while the
## local player does; active-phase vivid / enabled lit / base) and the
## label styling. The tint rides the Sprite3D's modulate - a light
## multiply that keeps the glossy texture readable.
func _apply_phase_visual(btn: Node3D) -> void:
		var state_d: Dictionary = btn.get_meta("state", {})
		var command := int(state_d.get("command", -1))
		var enabled := bool(state_d.get("enabled", false))
		var hover := bool(state_d.get("hover", false))
		var pressed := bool(state_d.get("pressed", false))
		var is_current := bool(state_d.get("current", false))
		var alpha := 1.0 if is_current else (0.85 if enabled or command < 0 else 0.38)
		# ROUND 41: the turn colors the console - player B's turn reads RED
		var red := state != null and int(state.turn_player) == 1
		var sprite := btn.get_node_or_null("Sprite") as Sprite3D
		if sprite != null:
				var tex := _phase_texture_for(hover, pressed, enabled or command < 0, command)
				if tex != null:
						sprite.texture = tex
				else:
						sprite.texture = make_pill_texture(1.0, pressed)
				# the world width stays PHASE_BTN_W whatever the texture's
				# pixel size (theme pills are 620/480 wide, the fallback
				# 256) - the height follows the texture's own aspect
				var tex_w := maxf(1.0, float((sprite.texture as Texture2D).get_width()))
				sprite.pixel_size = PHASE_BTN_W / tex_w
				var tint: Color
				if red:
						tint = PHASE_TINT_ACTIVE_RED if is_current \
										else (PHASE_TINT_LIT_RED if enabled or command < 0 else PHASE_TINT_BASE_RED)
				else:
						tint = PHASE_TINT_ACTIVE if is_current \
										else (PHASE_TINT_LIT if enabled or command < 0 else PHASE_TINT_BASE)
				sprite.modulate = Color(tint.r, tint.g, tint.b, alpha)
		var label := btn.get_node_or_null("Label") as Label3D
		if label != null:
				if is_current:
						label.modulate = Color(1.0, 1.0, 1.0, 1.0)
						label.outline_size = 20
						label.outline_modulate = Color(0.42, 0.08, 0.05, 0.95) if red \
										else Color(0.05, 0.22, 0.7, 0.95)
				else:
						label.modulate = Color(0.9, 0.93, 1.0, alpha)
						label.outline_size = 12


## ROUND 41: picks the duel_vfx pill texture for a button state (falls
## back to null -> the generated pill when the theme ships none).
func _phase_texture_for(hover: bool, pressed: bool, enabled: bool, command: int) -> Texture2D:
		var tex_name := "phase_button"
		if pressed:
				tex_name = "phase_button_pressed"
		elif hover and enabled:
				tex_name = "phase_button_hover"
		elif not enabled and command >= 0:
				tex_name = "phase_button_disabled"
		return _phase_texture(tex_name)


## ROUND 41: the theme's duel_vfx phase-pill textures (active theme
## first, default theme fallback), cached per name and re-resolved on
## theme change.
func _phase_texture(tex_name: String) -> Texture2D:
		if _phase_tex_cache.has(tex_name):
				return _phase_tex_cache[tex_name]
		var path := "res://assets/themes/%s/textures/duel_vfx/%s.png" \
						% [ThemeManager.current_theme, tex_name]
		if not ResourceLoader.exists(path):
				path = "res://assets/themes/default/textures/duel_vfx/%s.png" % tex_name
		var out: Texture2D = null
		if ResourceLoader.exists(path):
				out = load(path) as Texture2D
		_phase_tex_cache[tex_name] = out
		return out


## Console state from the scene: the current phase group, and which of
## the three transition commands (to battle / to main 2 / end turn)
## the engine currently allows. The flow pills stay solid; action
## pills light up when enabled, dim otherwise - like the old 2D bar.
func set_phase_button_states(phase: int, allow_bp: bool, allow_m2: bool, allow_ep: bool) -> void:
		for phase_const in phase_button_nodes:
				var btn := phase_button_nodes[phase_const] as Node3D
				if btn == null:
						continue
				var state_d: Dictionary = btn.get_meta("state", {})
				var command := int(state_d.get("command", -1))
				var is_current := int(phase_const) == phase
				var enabled := false
				match command:
						6: enabled = allow_bp
						2: enabled = allow_m2
						7: enabled = allow_ep
				state_d["enabled"] = enabled
				state_d["flow"] = command < 0
				state_d["current"] = is_current
				btn.set_meta("state", state_d)
				var area := btn.get_node_or_null("Area") as Area3D
				if area != null:
						area.input_ray_pickable = _phase_console_on and enabled
				_apply_phase_visual(btn)
				# ROUND 38: the ACTIVE pill stays STATIC (steady vivid tint
				# + full alpha) - the old breathing scale pulse was one of
				# the tweens the user asked gone ("no other tween/animations
				# anywhere except draw and card moves"); the tint alone
				# already reads at a glance
				btn.scale = Vector3.ONE


## ROUND 41: the duel settings' phase-console toggle. Hiding the Node3D
## stops the rendering; the pickable flags gate the ray picking.
var _phase_console_on := true


func set_phase_console_visible(on: bool) -> void:
		_phase_console_on = on
		if phase_console != null:
				phase_console.visible = on
		for phase_const in phase_button_nodes:
				var btn := phase_button_nodes[phase_const] as Node3D
				if btn == null:
						continue
				var area := btn.get_node_or_null("Area") as Area3D
				if area != null:
						var sd: Dictionary = btn.get_meta("state", {})
						area.input_ray_pickable = on and bool(sd.get("enabled", false))


## ROUND 41: the duel settings' zone-texts toggle (level / ATK / DEF
## badges over the monster zones).
func set_zone_texts_visible(on: bool) -> void:
		_zone_texts_on = on
		_update_zone_stat_badges()


## ROUND 38: the pulse loop is RETIRED (see set_phase_button_states) -
## the function only exists to reset any leftover scale safely.
func _pulse_phase_button(btn: Node3D, _on: bool) -> void:
		if btn == null:
				return
		# has_meta first: Godot 4's get_meta warns even WITH a default
		# when the key is missing (get_meta_or_null does not exist at all)
		if btn.has_meta("pulse_tween"):
				var tw: Tween = btn.get_meta("pulse_tween")
				if tw != null:
						tw.kill()
				btn.remove_meta("pulse_tween")
		btn.scale = Vector3.ONE


## EM zone click resolution: during a zone selection the pick maps to
## the ASKED player's OWN mirrored slot when it is available; if only the
## opposite side's slot at this physical spot is selectable (an effect
## placing into the other player's EM zone), emit that one.
func _resolve_em_zone(phys: int) -> Dictionary:
		var own := {"con": 0, "loc": C.LOCATION_MZONE, "seq": 5 + phys}
		var other := {"con": 1, "loc": C.LOCATION_MZONE, "seq": 6 - phys}
		if _zone_selection_count <= 0:
				return own
		var asked := _zone_selection_asked if _zone_selection_asked >= 0 else local_player
		if asked == 1:
				var swap := own
				own = other
				other = swap
		if (_zone_selection_flag & (1 << int(own["seq"]))) == 0:
				return own
		if (_zone_selection_flag & (1 << (16 + int(other["seq"])))) == 0:
				return other
		return own


# ============================================================
# BOARD SYNC
# ============================================================

## Re-renders the board after a message batch. Cards referenced by the
## batch's MOVE / DRAW events animate (arc), everything else snaps.
func sync_from_events(events: Array) -> void:
		var animating := {}
		for e in events:
				match e["id"]:
						C.MSG_MOVE:
								var key := _card_key_from_loc(e["to"])
								if key != null:
										animating[key] = "arc"
								var key_from := _card_key_from_loc(e["from"])
								if key_from != null and key_from != key:
										animating[key_from] = "arc"
						C.MSG_DRAW:
								var p := int(e["player"])
								var hand_n := state.hand(p).size()
								for i in (e["cards"] as Array).size():
										# bounds guard: the timeline runs behind the
										# state - the drawn card may have left the hand
										# again already (crash fix, round 38)
										if hand_n - 1 - i < 0:
												continue
										var card := _state_card_at(p, C.LOCATION_HAND, hand_n - 1 - i)
										if card != null:
												animating[card] = "arc"
						C.MSG_SUMMONING, C.MSG_SPSUMMONING, C.MSG_FLIPSUMMONING, C.MSG_SET:
								var card2 := _state_card_at(int(e.get("con", -1)), int(e.get("loc", 0)), int(e.get("seq", 0)))
								if card2 != null:
										animating[card2] = "arc"
		_sync_board(animating)


func _card_key_from_loc(loc: Dictionary) -> DuelState.Card:
		return _state_card_at(int(loc["con"]), int(loc["loc"]) & ~C.LOCATION_OVERLAY, int(loc["seq"]))


func _state_card_at(con: int, loc: int, seq: int) -> DuelState.Card:
		var card := state.get_card(con, loc, seq)
		return card


## One paced event: DRAW. ROUND 38 rework - the user's rules:
##   - the drawn cards deal from the deck pile top into the LAST slots
##     of the hand, staggered one after another (a real card flight)
##   - the OLD hand cards slide LEFT (player-relative) to their new
##     slots IN PARALLEL with the deal - the row re-opens while the new
##     cards fly in, exactly like adding a card to a physical fan
##   - nothing else shuffles: the hand order only ever changes through
##     engine events (MSG_SHUFFLE_HAND & friends own the reorder)
##   - CRASH FIX: the paced timeline runs BEHIND the state (later events
##     of the same batch are already applied when the DRAW animates), so
##     the live hand can be SHORTER than the event's card list - cards
##     that already left the hand again are skipped instead of reading
##     a negative index (the round-37 "Out of bounds get index '-2'").
func animate_draw(e: Dictionary) -> void:
		var p := int(e["player"])
		var hand: Array = state.zones[p][C.LOCATION_HAND]
		var drawn: int = (e["cards"] as Array).size()
		if drawn == 0:
				return
		# ROUND 38: pre-warm the drawn cards' textures BEFORE the flight
		# (the loader answers from cache or queues the async load; a
		# missing image simply stays on the cover fallback)
		for entry in (e["cards"] as Array):
				CardThumbnailLoader.request_preload(int(entry.get("code", 0)))
		var cover_rot := DuelCardView.face_down_rotation(PI if p == 1 else 0.0)
		var deck_left: int = (state.zones[p][C.LOCATION_DECK] as Array).size()
		# cards still in the hand at their post-draw slots (state-ahead
		# guard): idx >= 0 is exactly the crash fix
		var first := hand.size() - drawn
		var n_after := hand.size()
		# solve the row for the POST-draw count (the new count the layout
		# will keep) so every flight lands exactly where the card rests
		_refresh_hand_markers(p, n_after)
		# 1) OLD cards (everything below the drawn block) slide to their
		# new slots IN PARALLEL with the deal - never staggered, never
		# re-ordered (the row opens toward the player's LEFT)
		for i in mini(first, hand.size()):
				var old_card = hand[i]
				if old_card == null:
						continue
				var old_view := _views.get(old_card) as DuelCardView
				if old_view == null:
						old_view = _ensure_view(old_card)
				old_view.con = p
				old_view.loc = C.LOCATION_HAND
				old_view.seq = i
				var slot := _hand_slot_at(p, i, n_after)
				if old_view.position.distance_to(slot) > 0.005:
						old_view.animate_to(slot, old_view.rotation, 0.22)
						old_view.set_base_y(slot.y)
		# 2) the NEW cards deal from the deck top, staggered; each lands
		# on its OWN slot (the player-relative RIGHT end of the row)
		for i in drawn:
				var idx := first + i
				if idx < 0 or idx >= hand.size():
						continue  # the state is ahead: the card already left again
				var card = hand[idx]
				if card == null:
						continue
				var view: DuelCardView = _views.get(card)
				var spawn := _stack_position(p, C.LOCATION_DECK, 0, false)
				spawn.y = 0.03 + mini(deck_left + i, 40) * 0.0055
				if view == null:
						view = _spawn_view_at_pos(card, spawn, cover_rot)
				view.con = p
				view.loc = C.LOCATION_HAND
				view.seq = idx
				view.pos_flag = card.pos
				view.face_visible = _face_visible(card, C.LOCATION_HAND)
				view.apply_pose()
				view.scale = Vector3.ONE
				var target := _hand_slot_at(p, idx, n_after)
				# ROUND 44: the flight lands at the REST row rotation (the
				# same one the _process loop holds once the card rests) -
				# targeting the old full-billboard euler left a visible
				# snap at the tween's end
				var target_rot := _hand_rest_rotation(p)
				view.animate_deal_from(spawn, cover_rot, target, target_rot, 0.4, i * 0.14)
				view.set_base_y(target.y)
		_mark_pile(p, C.LOCATION_DECK)
		_update_pile_badges()


## One paced event: MOVE. The card's view spawns at the SOURCE slot
## when it had none (deck mills) and arcs to the destination; hand
## destinations fly to the card's hand slot facing the camera. ROUND 38:
## a move INTO the hand also slides the row's old cards in PARALLEL (the
## layout adjustment rides along with the flight, never after it).
func animate_move(e: Dictionary) -> void:
		var to: Dictionary = e["to"]
		var card := _card_key_from_loc(to)
		if card == null:
				_sync_board({})
				return
		# overlay (xyz material): park on the host card
		if (int(to["loc"]) & C.LOCATION_OVERLAY) != 0:
				_place_overlay_material(card)
				return
		var view: DuelCardView = _views.get(card)
		if view == null:
				view = _spawn_view_at(card, e["from"])
		view.con = card.con
		view.loc = card.loc
		view.seq = card.seq
		view.pos_flag = card.pos
		view.face_visible = _face_visible(card, card.loc)
		view.apply_pose()
		# ROUND 44: the art is loaded (or the cover when missing) BEFORE
		# the card enters the scene / flies - never a texture pop mid-air
		if view.face_visible:
				_ensure_face(view)
		if card.loc != C.LOCATION_HAND:
				view.scale = Vector3.ONE
		var target: Vector3
		var target_rot: Vector3 = view.rotation
		if card.loc == C.LOCATION_HAND:
				var hand_n := (state.zones[card.con][C.LOCATION_HAND] as Array).size()
				target = _hand_slot_at(card.con, card.seq, hand_n)
				view.scale = Vector3.ONE
				# ROUND 44: land at the REST row rotation (same as the
				# _process loop holds once the card rests)
				target_rot = _hand_rest_rotation(card.con)
				# ROUND 38: the row's OLD cards slide in PARALLEL with the
				# arrival (never staggered after it) - the player-relative
				# left shift rides along with the flight
				_refresh_hand_markers(card.con, hand_n)
				for i in hand_n:
						if i == card.seq:
								continue
						var other = (state.zones[card.con][C.LOCATION_HAND] as Array)[i]
						if other == null:
								continue
						var ov := _views.get(other) as DuelCardView
						if ov == null:
								continue
						var slot := _hand_slot_at(card.con, i, hand_n)
						if ov.position.distance_to(slot) > 0.005:
								ov.animate_to(slot, ov.rotation, 0.22)
								ov.set_base_y(slot.y)
		else:
				target = _stack_position(card.con, card.loc, card.seq, false)
		view.animate_arc_to(target, target_rot, 0.42)
		view.set_base_y(target.y)
		_update_view_flags(card, view)
		# piles changed (source pile top / destination pile top)
		_mark_pile(int(e["from"]["con"]), int(e["from"]["loc"]))
		_mark_pile(card.con, card.loc)
		_update_pile_badges()


## One paced event: POS_CHANGE / SET / SUMMONING family - refresh one
## card's pose + slot (short tween) without touching the rest.
func refresh_card(con: int, loc: int, seq: int) -> void:
		var card := _state_card_at(con, loc, seq)
		if card == null:
				return
		var view: DuelCardView = _views.get(card)
		if view == null:
				_sync_board({})
				return
		view.con = card.con
		view.loc = card.loc
		view.seq = card.seq
		view.pos_flag = card.pos
		view.face_visible = _face_visible(card, card.loc)
		view.apply_pose()
		# ROUND 44: the art is loaded (or the cover when missing) BEFORE
		# the refresh tween - never a texture pop mid-air
		if view.face_visible:
				_ensure_face(view)
		var target := _stack_position(card.con, card.loc, card.seq, false)
		if view.position.distance_to(target) > 0.001:
				view.animate_to(target, view.rotation, 0.22)
		view.set_base_y(target.y)
		_update_view_flags(card, view)


func _sync_board(animating: Dictionary) -> void:
		# remove views of cards that left every zone without a MOVE
		# (REMOVE_CARDS / edge cases) so no orphan meshes linger
		var alive := {}
		for p in 2:
				for loc in state.zones[p]:
						for card in state.zones[p][loc]:
								if card != null:
										alive[card] = true
										# xyz materials live on their host, not in a zone array
										for material in card.overlay:
												if material != null:
														alive[material] = true
		var orphans: Array = []
		for card in _views:
				if not alive.has(card):
						orphans.append(card)
		for card in orphans:
				var view := _views[card] as DuelCardView
				if is_instance_valid(view):
						view.queue_free()
				_views.erase(card)
		# refresh every zone
		for p in 2:
				_sync_zone(p, C.LOCATION_DECK, animating)
				_sync_zone(p, C.LOCATION_EXTRA, animating)
				_sync_zone(p, C.LOCATION_GRAVE, animating)
				_sync_zone(p, C.LOCATION_REMOVED, animating)
				_sync_zone(p, C.LOCATION_MZONE, animating)
				_sync_zone(p, C.LOCATION_SZONE, animating)
				_sync_overlays(p)
		_layout_hands(false)
		_update_pile_badges()
		_prefetch_visible_faces()


func _sync_zone(p: int, loc: int, animating: Dictionary) -> void:
		var zone = state.zones[p][loc]
		var is_fixed := loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE
		for i in zone.size():
				var card = zone[i]
				if card == null:
						continue
				var view := _ensure_view(card)
				view.con = p
				view.loc = loc
				view.seq = i
				view.pos_flag = card.pos
				var target := _stack_position(p, loc, i, is_fixed)
				var anim_kind: Variant = animating.get(card, null)
				# ROUND 44: a card mid-flight (a paced draw deal / move
				# flight NOT re-driven by this batch's events) owns its own
				# tween toward this very slot - the sync path neither
				# re-poses it (apply_pose would snap the mid-flight
				# rotation for a frame) nor re-tweens it (that killed the
				# deal mid-flight - the draw glitch: "it appears in hand
				# then disappear then drawing animation of it").
				var in_flight := anim_kind == null and view.is_animating()
				if not in_flight:
						view.face_visible = _face_visible(card, loc)
						view.refresh_face()
						view.apply_pose()
				if anim_kind == "arc":
						view.animate_arc_to(target, view.rotation, 0.4)
				elif in_flight:
						pass
				elif view.position.distance_to(target) > 0.001:
						view.animate_to(target, view.rotation, 0.18)
				view.set_base_y(target.y)
				_update_view_flags(card, view)
		# piles: only the top card reacts; buried cards are passive
		_mark_pile(p, loc)


## Places xyz material views on their host card (smaller, stacked).
func _sync_overlays(p: int) -> void:
		var zone: Array = state.zones[p][C.LOCATION_MZONE]
		for card in zone:
				if card == null or card.overlay.is_empty():
						continue
				var host_view: DuelCardView = _views.get(card)
				var base: Vector3 = host_view.position if host_view != null \
								else _stack_position(p, C.LOCATION_MZONE, card.seq, false)
				for j in card.overlay.size():
						var material = card.overlay[j]
						if material == null:
								continue
						var view := _ensure_view(material)
						view.con = material.con
						view.loc = material.loc
						view.seq = material.seq
						view.pos_flag = material.pos
						view.face_visible = true
						view.apply_pose()
						view.position = base + Vector3(0, 0.085 + j * 0.016, 0)
						view.scale = Vector3(0.62, 0.62, 0.62)
						view.set_base_y(view.position.y)
						view.hoverable = false
						view.clickable = false
						view.preview_ok = true


func _place_overlay_material(card) -> void:
		_ensure_view(card)
		_sync_overlays(card.con)


## Whether a card's FACE should be rendered on its front quad: your
## hand is face-up to you; grave + banished are public zones; deck and
## extra stacks always show the cover (face-down stacks by nature);
## FIELD cards follow ONLY their face-up / face-down position flag -
## set cards render FACE-DOWN EVEN FOR THEIR OWNER (the owner knows
## what they set; hover / focus previews it through the preview gate,
## preview_ok - not the rendered face).
func _face_visible(card, loc: int) -> bool:
		if loc == C.LOCATION_GRAVE or loc == C.LOCATION_REMOVED:
				return true
		if loc == C.LOCATION_DECK or loc == C.LOCATION_EXTRA:
				return false
		if state.reveal_all:
				return true
		if loc == C.LOCATION_HAND:
				# the viewed side's hand is face-up; the far side stays covered
				# (self mode swings the perspective every turn / every response)
				return card.con == perspective
		return (card.pos & C.POS_FACEUP) != 0


## Per-card interactivity: preview only for cards the local player may
## see (hidden hands / buried piles stay private) AND the viewer's OWN
## SET CARDS on the field (the owner knows what they set - hover /
## focus previews it even though the card renders face-down).
## ALSO restores hover/click per location: a card view REUSED from a
## buried pile slot (deck burial sets clickable=false for everything
## but the top) keeps that flag when it moves - the opening-hand bug
## where every drawn card but the first was dead to the mouse. Hand
## cards are interactive exactly when their face is visible to the
## viewer (self mode: the side the view is currently showing); field
## cards always react; pile interactivity stays owned by _mark_pile.
func _update_view_flags(card, view: DuelCardView) -> void:
		if card.loc == C.LOCATION_HAND or card.loc == C.LOCATION_MZONE \
						or card.loc == C.LOCATION_SZONE:
				if card.loc == C.LOCATION_HAND:
						var may_use := _face_visible(card, card.loc)
						view.preview_ok = may_use
						view.hoverable = may_use
						view.clickable = may_use
				else:
						# own field cards (INCLUDING own sets) preview on hover;
						# the opponent's only when face-up
						view.preview_ok = card.con == perspective \
										or (card.pos & C.POS_FACEUP) != 0
						view.hoverable = true
						view.clickable = true
		else:
				view.preview_ok = false
		# ROUND 34: hand cards carry the SHRUNK collider (the standing
		# card's full-height box formed a wall that could eat rays aimed
		# at the spell/trap row behind it) - everything else gets the
		# full-card box back
		view.set_hand_collider(view.loc == C.LOCATION_HAND)
		# live card-state overlay (negated / forbidden): the status word
		# arrives with every QUERY_FULL refresh
		view.set_state_overlay(int(card.live.get("status", 0)))


## ROUND 29 - piles holding an activatable card glow softly: the
## highlight quad of that pile tile pulses gold. Called by the scene
## whenever a new idle / battle prompt lists the activatable cards.
func set_pile_highlight(con: int, loc: int, on: bool) -> void:
		var key := "%d/%d" % [con, loc]
		if on:
				_pile_active[key] = true
		else:
				_pile_active.erase(key)
				_set_pile_glow(con, loc, 0.0)


func _set_pile_glow(con: int, loc: int, alpha: float) -> void:
		var tile: Dictionary = _zone_tiles.get("%d/%d/0" % [con, loc], {})
		var hi := tile.get("highlight") as MeshInstance3D
		if hi == null:
				return
		var mat := hi.material_override as StandardMaterial3D
		if mat == null:
				return
		mat.albedo_color = Color(1.0, 0.62, 0.2, alpha)


## Alpha of every active pile glow, animated in _process (one sin wave
## shared by all glowing piles - cheap and always in sync).
func _animate_pile_glows() -> void:
		if _pile_active.is_empty():
				return
		var alpha := 0.16 + 0.14 * absf(sin(_pile_t * 2.4))
		for key in _pile_active:
				var parts := (key as String).split("/")
				if parts.size() == 2:
						_set_pile_glow(int(parts[0]), int(parts[1]), alpha)


## Marks a pile's interactivity: ONLY the top card may be hovered /
## clicked; grave + banished tops are previewable (public), deck /
## extra tops are not (hidden even from their owner). Own extra deck
## top previews (you know your own extra deck).
func _mark_pile(p: int, loc: int) -> void:
		if loc != C.LOCATION_DECK and loc != C.LOCATION_EXTRA \
						and loc != C.LOCATION_GRAVE and loc != C.LOCATION_REMOVED:
				return
		var zone: Array = state.zones[p][loc]
		var top: int = zone.size() - 1
		for i in zone.size():
				var card = zone[i]
				if card == null:
						continue
				var view: DuelCardView = _views.get(card)
				if view == null:
						continue
				var is_top := i == top
				view.hoverable = is_top
				view.clickable = is_top
				if not is_top:
						view.preview_ok = false
				elif loc == C.LOCATION_GRAVE or loc == C.LOCATION_REMOVED:
						view.preview_ok = true  # public piles
				elif loc == C.LOCATION_EXTRA and p == perspective:
						view.preview_ok = true  # you know your own extra deck
				else:
						view.preview_ok = false  # deck tops: hidden info


## Refreshes every pile's caption: name + live count.
func _update_pile_badges() -> void:
		for key in _pile_badges:
				var parts := (key as String).split("/")
				var p := int(parts[0])
				var loc := int(parts[1])
				var zone: Array = state.zones[p].get(loc, [])
				var badge := _pile_badges[key] as Label3D
				if badge == null:
						continue
				# NUMBER ONLY: the tile caption already names the zone -
				# the badge reads "3", not "GRAVE 3"
				badge.text = str(zone.size())
		_update_zone_stat_badges()


## ROUND 38: the live LEVEL / RANK / LINK text (ABOVE) and the ATK / DEF
## line (BELOW) of every monster zone - both projected over the zone (see
## _update_projected_badges):
##   - level line: rank (xyz) dark blue, tuners yellow, LINK monsters
##     show their LINK RATING, everything else white
##   - ATK / DEF: the CARD PREVIEW UI's exact rules - boosted green /
##     reduced red / untouched near-white ("?" for unknown); the ACTIVE
##     attack position reads at full brightness, non-active (defense)
##     positions read noticeably DARKER
## Face-down zones carry no texts (their values are not public).
func _update_zone_stat_badges() -> void:
		if state == null:
				return
		if not _zone_texts_on:
				for key in _zone_stat_badges:
						var a0 := _zone_stat_badges[key] as Label3D
						var d0 := _zone_def_badges.get(key) as Label3D
						var lv0 := _zone_level_badges.get(key) as Label3D
						if a0 != null:
								a0.modulate.a = 0.0
								a0.text = ""
						if d0 != null:
								d0.modulate.a = 0.0
								d0.text = ""
						if lv0 != null:
								lv0.modulate.a = 0.0
				return
		for key in _zone_stat_badges:
				var parts := (key as String).split("/")
				if parts.size() != 3:
						continue
				var con := int(parts[0])
				var seq := int(parts[2])
				var stat_lbl := _zone_stat_badges[key] as Label3D
				var def_lbl := _zone_def_badges.get(key) as Label3D
				var level_lbl := _zone_level_badges.get(key) as Label3D
				if stat_lbl == null or level_lbl == null or def_lbl == null:
						continue
				var card = state.get_card(con, C.LOCATION_MZONE, seq)
				# ROUND 34: when the monster LEAVES the zone (or sits
				# face-down / carries no live data) ALL texts hide -
				# alpha zero AND the text cleared, so nothing lingers
				if card == null or (card.pos & C.POS_FACEUP) == 0 or card.live.is_empty():
						stat_lbl.modulate.a = 0.0
						def_lbl.modulate.a = 0.0
						level_lbl.modulate.a = 0.0
						stat_lbl.text = ""
						def_lbl.text = ""
						level_lbl.text = ""
						continue
				# ---- level / rank / link ----
				var ctype := int(card.live.get("type", 0))
				var rank := int(card.live.get("rank", 0))
				var level := int(card.live.get("level", 0))
				var is_link := (ctype & C.TYPE_LINK) != 0
				var lcolor := Color(0.93, 0.93, 0.90)          # regular: white
				if (ctype & C.TYPE_TUNER) != 0:
						lcolor = Color(0.98, 0.86, 0.22)        # tuner: yellow
				if rank > 0 and (ctype & C.TYPE_XYZ) != 0:
						level = rank
						lcolor = Color(0.30, 0.42, 0.95)        # rank: dark blue
				if is_link:
						# ROUND 38: link monsters show their LINK RATING
						# (no level / rank exists for them)
						level = int(card.live.get("link", 0))
						lcolor = Color(0.93, 0.93, 0.90)
				if level <= 0 and rank <= 0:
						level_lbl.modulate.a = 0.0
				else:
						level_lbl.text = str(level)
						level_lbl.modulate = Color(lcolor.r, lcolor.g, lcolor.b, 0.95)
				# ---- ATK / DEF (ROUND 41: SEPARATE, smaller texts - the
				# ATK sits LEFT of the zone, the DEF RIGHT; boosted green,
				# reduced red, the ACTIVE position bright and the other
				# one dimmer; "?" for unknown values, link cards carry no
				# DEF so the right slot reads "-") ----
				var atk := int(card.live.get("atk", 0))
				var atk_base := int(card.live.get("base_atk", atk))
				var defense := int(card.live.get("def", 0))
				var def_base := int(card.live.get("base_def", defense))
				stat_lbl.text = "?" if atk < 0 else str(atk)
				def_lbl.text = "-" if is_link else ("?" if defense < 0 else str(defense))
				var a_color := Color(0.93, 0.93, 0.90)
				var d_color := Color(0.93, 0.93, 0.90)
				if atk_base != 0 and atk != atk_base:
						a_color = Color(0.30, 0.85, 0.40) if atk > atk_base else Color(0.92, 0.30, 0.28)
				if def_base != 0 and defense != def_base:
						d_color = Color(0.30, 0.85, 0.40) if defense > def_base else Color(0.92, 0.30, 0.28)
				var atk_active: bool = (int(card.pos) & C.POS_ATTACK) != 0
				stat_lbl.modulate = Color(a_color.r, a_color.g, a_color.b, 1.0 if atk_active else 0.42)
				def_lbl.modulate = Color(d_color.r, d_color.g, d_color.b, 1.0 if not atk_active else 0.42)


## Deck shuffle feedback: the pile wiggles.
func play_shuffle_wiggle(p: int) -> void:
		var zone: Array = state.zones[p][C.LOCATION_DECK]
		for card in zone:
				var view: DuelCardView = _views.get(card)
				if view != null and is_instance_valid(view):
						view.play_wiggle(0.4, 0.4)


func _ensure_view(card) -> DuelCardView:
		if _views.has(card):
				return _views[card]
		var view := _spawn_view_at_pos(card, _stack_position(card.con, card.loc, card.seq, false),
						Vector3.ZERO)
		_update_view_flags(card, view)
		return view


## Creates a view for `card` positioned at the FROM slot (used by
## paced MOVE events - cards fly from where they came from).
func _spawn_view_at(card, from_loc: Dictionary) -> DuelCardView:
		var spawn := _stack_position(int(from_loc["con"]),
						int(from_loc["loc"]) & ~C.LOCATION_OVERLAY, int(from_loc["seq"]), false)
		return _spawn_view_at_pos(card, spawn, Vector3.ZERO)


func _spawn_view_at_pos(card, spawn: Vector3, spawn_rot: Vector3) -> DuelCardView:
		# NO art loading here: a card's texture is requested ONLY when its
		# face can be seen (lazy pipeline - see _ensure_face); deck piles
		# stay cover-only until the engine reveals them
		var view := DuelCardView.new(card.code, CardThumbnailLoader.DEFAULT_TEXTURE)
		cards_root.add_child(view)
		view.clicked.connect(_on_card_clicked)
		view.hovered.connect(_on_card_hovered)
		_views[card] = view
		view.position = spawn
		if spawn_rot != Vector3.ZERO:
				view.rotation = spawn_rot
		view.face_visible = _face_visible(card, card.loc)
		view.refresh_face()
		if view.face_visible:
				_ensure_face(view)
		view.apply_pose()
		return view


## Requests the (downscaled) card art for a view whose face may be seen.
## ROUND 44: this uses the BLOCKING fetch - the art (or the cover when
## the file is missing / fails to decode) is applied BEFORE the card
## mesh enters the scene or starts its transition, so a summoned /
## moved / drawn card never pops its texture in mid-animation (the
## user's "mesh added to scene before loading textures of cards,
## should first load the texture first ... before apply card
## transitions and entering the scene").
func _ensure_face(view: DuelCardView) -> void:
		if view.code == 0:
				return
		if view.face_texture != null:
				return
		if _face_requested.has(view.code):
				return
		_face_requested[view.code] = true
		var tex := CardThumbnailLoader.get_texture_small_blocking(view.code)
		if tex != CardThumbnailLoader.DEFAULT_TEXTURE:
				view.set_face_texture(tex)
				_face_requested.erase(view.code)
				_art_loaded += 1
		else:
				_art_missing += 1


## Prefetch (downscaled) art for everything that can be seen or is
## about to be revealed: the viewed side's hand, both extra decks and
## the next few cards on top of each deck (the client's shuffle mirror
## knows the true order, so the next draws are warm before they land).
func _prefetch_visible_faces() -> void:
		for p in 2:
				for card in state.zones[p][C.LOCATION_HAND]:
						if card == null:
								continue
						if _face_visible(card, C.LOCATION_HAND):
								var hv: DuelCardView = _views.get(card, null)
								if hv != null:
										_ensure_face(hv)
				# field cards the viewer can see rendered face-up (set cards
				# stay cover-rendered - the hover PREVIEW panel reads the
				# card database, not the 3D texture, so no art is needed)
				for loc in [C.LOCATION_MZONE, C.LOCATION_SZONE]:
						for card in state.zones[p][loc]:
								if card == null:
										continue
								if _face_visible(card, loc):
										var fv: DuelCardView = _views.get(card, null)
										if fv != null:
												_ensure_face(fv)
				for card in state.zones[p][C.LOCATION_EXTRA]:
						if card == null:
								continue
						var ev: DuelCardView = _views.get(card, null)
						if ev != null:
								_ensure_face(ev)
				var deck: Array = state.zones[p][C.LOCATION_DECK]
				for i in mini(3, deck.size()):
						var top: DuelState.Card = deck[deck.size() - 1 - i] as DuelState.Card
						if top != null:
								CardThumbnailLoader.get_texture_small(top.code)


## World position of a slot. Stacks get tiny per-card height offsets so
## piles read as piles without exploding the depth.
##
## Tiles only exist for the first slot of every pile (deck/extra/grave/
## removed) and for the fixed mzone/szone slots, so a lookup CAN come
## back empty: deep stack cards fall back to their pile's seq-0 tile
## (they sit on the same spot, only higher).
func _stack_position(p: int, loc: int, seq: int, _is_fixed: bool) -> Vector3:
		var tile: Dictionary = _zone_tiles.get("%d/%d/%d" % [p, loc, seq], {})
		var x := 0.0
		var z := 0.0
		if not tile.is_empty():
				var tile_node := tile["tile"] as MeshInstance3D
				if tile_node != null:
						x = tile_node.position.x
						z = tile_node.position.z
		elif loc == C.LOCATION_DECK or loc == C.LOCATION_EXTRA \
						or loc == C.LOCATION_GRAVE or loc == C.LOCATION_REMOVED:
				# deep stack card: sit on the pile's seq-0 tile
				var pile: Dictionary = _zone_tiles.get("%d/%d/%d" % [p, loc, 0], {})
				if not pile.is_empty():
						var pile_node := pile["tile"] as MeshInstance3D
						if pile_node != null:
								x = pile_node.position.x
								z = pile_node.position.z
		else:
				match loc:
						C.LOCATION_MZONE:
								if seq >= 5:
										# shared extra monster row, mirrored: team 0's seq 5
										# is the physical LEFT spot, team 1's the RIGHT
										x = _grid_x(3, int(state.layout["monster_zones"])) \
														* (1.0 if (seq == 5) == (p == 0) else -1.0)
										z = 0.0
								else:
										var mp := _side_pos(p, _grid_x(clampi(seq, 0, 4),
														int(state.layout["monster_zones"])), ROW_MZONE)
										x = mp.x
										z = mp.z
						C.LOCATION_SZONE:
								# field zone (seq 5) + pendulum zones (seq 6/7):
								# ROUND 35 - the field zone mirrors the
								# graveyard depth (the Pendulum era moves it
								# to the front slot), the pendulum tiles
								# take the columns' mid slots; in LINK
								# formats the pendulum slots live on the
								# OUTER spell/trap tiles instead
								var shared_pz := bool(state.layout.get("pendulum_shared", false))
								var pendulum_era := int(state.layout.get("pendulum_zones", 0)) > 0
								var sx: float
								var sz: float
								match seq:
										5:
												sx = -COL_EDGE
												sz = ROW_FRONT if pendulum_era else ROW_FIELD
										6:
												sx = _grid_x(0, int(state.layout["spell_zones"])) if shared_pz else -COL_EDGE
												sz = ROW_SZONE if shared_pz else ROW_GRAVE
										7:
												sx = _grid_x(int(state.layout["spell_zones"]) - 1,
																int(state.layout["spell_zones"])) if shared_pz else COL_EDGE
												sz = ROW_SZONE if shared_pz else ROW_GRAVE + (ZONE_PD + ZONE_GAP)
										_:
												sx = _grid_x(clampi(seq, 0, 4), int(state.layout["spell_zones"]))
												sz = ROW_SZONE
								var sp := _side_pos(p, sx, sz)
								x = sp.x
								z = sp.z
						_:
								x = 0.0
								z = 0.0
		var stack_y := 0.0
		if loc == C.LOCATION_DECK or loc == C.LOCATION_EXTRA or loc == C.LOCATION_GRAVE or loc == C.LOCATION_REMOVED:
				stack_y = mini(seq, 40) * 0.0055
		return Vector3(x, 0.03 + stack_y, z)


## Configures the row container's live budget (the visible world width
## at the row's plane, capped by the side columns' inner edges) and
## rebuilds its slot markers for n cards; the container's own relayout()
## solves the centered, bounded row.
func _refresh_hand_markers(p: int, n: int) -> void:
		if p >= _hand_rows.size() or _hand_rows[p] == null:
				return
		var row: HBox3D = _hand_rows[p]
		var aspect := _last_aspect if _last_aspect > 0.0 else 1.78
		var hfov_half := atan(tan(deg_to_rad(CAM_FOV) * 0.5) * aspect)
		var plane_dist := HAND_REF_DIST
		if camera != null:
				var depth := -camera.to_local(row.position).z
				if depth > 0.05:
						plane_dist = depth
		var world_width := 2.0 * plane_dist * tan(hfov_half)
		row.separation = HAND_PREFERRED_GAP
		row.max_width = minf(HAND_ROW_MAX_W, world_width)
		for c in row.get_children():
				if c is Node3D:
						row.remove_child(c)
						c.queue_free()
		for _i in n:
				var marker := Node3D.new()
				marker.set_meta("box_width", DuelCardView.CARD_W)
				row.add_child(marker)
		row.relayout()


## A PROSPECTIVE slot (for draws / moves: the card HAS landed in the
## state array by the time these run, but the view has not been placed
## yet) - solved through the row's REAL HBox3D container so the
## animation flies to the exact slot the layout will keep (ROUND 37:
## the slot also carries the card's left-to-right stacking offset
## toward the camera, so a flight lands exactly where the card rests).
## ROUND 38: PLAYER-RELATIVE slots - the far side's row is REVERSED, so
## hand index 0 is always the player's LEFT card and the newest card
## (the end of the hand array) lands on that player's RIGHT side.
func _hand_slot_at(p: int, i: int, n: int) -> Vector3:
		var row: HBox3D = null
		if p < _hand_rows.size():
				row = _hand_rows[p]
		if row == null:
				return Vector3(0.0, HAND_Y, HAND_Z * (1.0 if p == 0 else -1.0))
		_refresh_hand_markers(p, n)
		var step := _hand_stack_step(p) * i
		var marker_x := _hand_marker_x(p, i, n, row)
		return Vector3(row.position.x + marker_x, row.position.y, row.position.z) + step


## ROUND 38: the row-local x of hand index i - PLAYER-RELATIVE. Both
## HBox3D rows lay children left-to-right along world +X; the FAR
## player (p == 1) sits across the table, so their left-to-right runs
## along world -X: their hand indices map to the row's markers in
## REVERSED order (the newest card - the end of the hand array - sits on
## that player's RIGHT, not the near viewer's right).
func _hand_marker_x(p: int, i: int, n: int, row: HBox3D) -> float:
		if row == null or n <= 0:
				return 0.0
		var mi := i if p == 0 else n - 1 - i
		if mi < 0 or mi >= row.get_child_count():
				return 0.0
		var marker := row.get_child(mi) as Node3D
		if marker == null:
				return 0.0
		return marker.position.x


## ROUND 37: the per-index stacking step toward the camera (see
## HAND_STACK_STEP) - card i sits `i` steps closer to the view, so a
## compressed row stacks left-to-right with each card on top of its
## left neighbor.
func _hand_stack_step(p: int) -> Vector3:
		if camera == null or p >= _hand_rows.size() or _hand_rows[p] == null:
				return Vector3.ZERO
		var d := camera.global_position - _hand_rows[p].position
		if d.length_squared() < 0.0001:
				return Vector3.ZERO
		return d.normalized() * HAND_STACK_STEP


# ============================================================
# HAND LAYOUT (the HBox3D container rows - centered, bounded,
# compressing)
# ============================================================

## ROUND 36: both hand rows are REAL HBox3D containers (created in
## _build_world, one per side). The row's squeeze budget is measured at
## the row's LIVE plane distance in true world units, and the cards
## never scale - true size like every other card on the table. The
## user's rules:
##   - the row's horizontal dimension never exceeds the side columns'
##     INNER edges (HAND_ROW_MAX_W: the right side of the extra deck
##     zone to the left side of the main deck zone);
##   - the edge-to-edge separation is tiny - 0.1 max (HAND_PREFERRED_GAP,
##     never expanded: the old code accidentally fed card_w + gap into
##     the gap slot, a 0.68-unit separation that read as "expanded
##     separation"); when the row would run past its bound the gap
##     compresses (below zero = overlap) - in REAL TIME while the
##     splitter slides;
##   - the row is CENTERED on the container (the HBox solves the
##     centered layout from the slot markers' box widths).
## The NEAR row (the side the perspective is on) RIDES the camera when
## the pane is narrower than the reference width (see
## _update_hand_row_shift): it keeps its distance from the view, and
## its bound shrinks with the pane (world_width at the row's plane).
func _layout_hands(instant := true) -> void:
		for p in 2:
				var hand: Array = state.zones[p][C.LOCATION_HAND]
				var n := hand.size()
				var row: HBox3D = null
				if p < _hand_rows.size():
						row = _hand_rows[p]
				if row == null:
						continue
				# the row container's live budget + slot markers (the
				# container's relayout solves the centered row)
				_refresh_hand_markers(p, n)
				_hand_fit_depth[p] = _plane_depth(p)
				if n == 0:
						continue
				# ROUND 37: the left-to-right stacking step (toward the
				# camera) - compressed rows stack with each card on top
				# of its left neighbor
				var step := _hand_stack_step(p)
				for i in n:
						var card = hand[i]
						if card == null:
								continue
						var view := _ensure_view(card)
						view.con = p
						view.loc = C.LOCATION_HAND
						view.seq = i
						view.pos_flag = card.pos
						# ROUND 44: a card mid-deal / mid-flight owns its
						# own tween toward this very slot (animate_draw /
						# animate_move solved it from the same state) - the
						# sync path neither re-poses (apply_pose would snap
						# the mid-flight rotation for a frame) nor re-tweens
						# it (that cut the deal short - the draw glitch).
						# Snap ONLY on instant relayouts (camera refits /
						# pane resizes / view switches).
						var animating := view.is_animating()
						if not animating:
								view.face_visible = _face_visible(card, C.LOCATION_HAND)
								view.refresh_face()
								view.apply_pose()
						# ROUND 34: TRUE card size in the hand too - the
						# same mesh scale as deck / field cards
						view.scale = Vector3.ONE
						# ROUND 38: player-relative marker (the far row is
						# reversed) - world target = the row container's
						# plane + the solved centered x + the stacking step
						var marker_x := _hand_marker_x(p, i, n, row)
						var target := Vector3(
										row.position.x + marker_x, row.position.y, row.position.z) \
										+ step * i
						if animating and not instant:
								view.set_base_y(target.y)
								continue
						if instant or view.position.distance_to(target) > 0.005:
								view.animate_to(target, view.rotation, 0.0 if instant else 0.22, instant)
						view.set_base_y(target.y)
						_update_view_flags(card, view)


## Camera-space depth of one hand row's center - used to detect that
## the squeeze budget changed (camera refits, perspective swings). The
## live ROW position is the reference (the near row rides the camera).
func _plane_depth(p: int) -> float:
		if camera == null or p >= _hand_rows.size():
				return 0.0
		return -camera.to_local(_hand_rows[p].position).z


func _layout_all(instant := true) -> void:
		_sync_board({})
		_fit_camera()
		_layout_hands(instant)


# ============================================================
# CAMERA FIT + PERSPECTIVE (self mode view switching)
# ============================================================

## The camera state for the current perspective: position + look target.
## fov 45, ~40 degrees down (the reference screenshot's sloped table
## view), look target biased toward the near player. Perspective 0 sits
## on +Z (team 0 near), perspective 1 on -Z.
## ROUND 35: the base fit is WIDTH-DRIVEN (the mat's side columns fill
## the pane edge to edge; the guard set only keeps the COLUMN CORNERS
## and the two hand rows' TOP edges inside - the near hand may hang past
## the bottom edge like the reference screenshot's cropped hand strip).
## ROUND 36: the framing is solved at the REFERENCE aspect (VIEW_REF_W
## x VIEW_REF_H) and the returned pose does NOT depend on the live pane
## size except one rule - a pane NARROWER than VIEW_REF_W dollies the
## camera back proportionally (the field and the far player recede, no
## zoom), while the near hand row rides along (_update_hand_row_shift)
## so it keeps its distance from the view and its width shrinks with
## the pane. A pane WIDER than the reference keeps the same camera -
## the window just shows more of the 3D world.
func _camera_state() -> Dictionary:
		var z_sign := 1.0 if perspective == 0 else -1.0
		var look := Vector3(0, 0, CAM_LOOK_Z * z_sign)
		var pitch := deg_to_rad(CAM_PITCH_DEG)
		var dir := Vector3(0, sin(pitch), cos(pitch) * z_sign).normalized()
		var vfov_half := deg_to_rad(CAM_FOV) * 0.5
		# solve ONCE at the reference aspect (the WINDOW framing)
		var ref_aspect := VIEW_REF_W / VIEW_REF_H
		var hfov_half := atan(tan(vfov_half) * ref_aspect)
		# start from the width fit (columns at ~98.5% of the reference
		# pane), then grow only until the guards fit
		var x_out := COL_EDGE + ZONE_PW * 0.5 + 0.04
		var dist := x_out / (tan(hfov_half) * 0.985) if hfov_half > 0.001 else 12.0
		dist = _fit_distance(look, dir, dist, ref_aspect, vfov_half)
		var base_dist := dist
		# a NARROWER pane recedes the camera (the field stays fully
		# framed, just farther); a wider pane keeps this exact framing
		if _pane_w > 0.0 and _pane_w < VIEW_REF_W:
				dist = base_dist * VIEW_REF_W / _pane_w
		return {"position": look + dir * dist, "look": look, "dist": dist,
						"base_dist": base_dist, "dir": dir}


## Grows the camera distance until every guard point fits - the column
## corners in x (edge-to-edge framing), and the two hand rows' TOP
## edges in y. The near hand's BOTTOM edge is deliberately UNGUARDED so
## it can crop past the bottom of the pane like the reference; the far
## hand may clip a hair at the very top (the reference crops there
## too), the near hand's tops must stay fully visible.
func _fit_distance(look: Vector3, dir: Vector3, start_dist: float,
				aspect: float, vfov_half: float) -> float:
		var z_sign := 1.0 if perspective == 0 else -1.0
		# true-size hand row half-width (6 cards + gaps / 2)
		var hand_half := 2.05
		var deck_back := ROW_DECK + ZONE_PD * 0.5 + 0.05
		var col_x := COL_EDGE + 0.36
		# [point, y-limit]: x must stay within 0.985 everywhere; the
		# per-point y limits are the clipping policies above
		var guards := [
				[Vector3(col_x, 0.1, deck_back * z_sign), 0.99],
				[Vector3(-col_x, 0.1, deck_back * z_sign), 0.99],
				[Vector3(col_x, 0.1, -deck_back * z_sign), 0.99],
				[Vector3(-col_x, 0.1, -deck_back * z_sign), 0.99],
				[Vector3(hand_half, HAND_Y + 0.45, HAND_Z * z_sign), 0.99],
				[Vector3(-hand_half, HAND_Y + 0.45, HAND_Z * z_sign), 0.99],
				[Vector3(hand_half, HAND_Y + 0.45, -HAND_Z * z_sign), 1.03],
				[Vector3(-hand_half, HAND_Y + 0.45, -HAND_Z * z_sign), 1.03],
		]
		var dist := start_dist
		for _i in 240:
				var cam_pos := look + dir * dist
				var xf := Transform3D(Basis.looking_at(-dir, Vector3.UP), cam_pos)
				var inv := xf.affine_inverse()
				var fits := true
				for g in guards:
						var local: Vector3 = inv * (g[0] as Vector3)
						var depth: float = -local.z
						if depth <= 0.05:
								fits = false
								break
						var ndc_x: float = local.x / (depth * tan(vfov_half) * aspect)
						var ndc_y: float = local.y / (depth * tan(vfov_half))
						if absf(ndc_x) > 0.985 or absf(ndc_y) > float(g[1]):
								fits = false
								break
				if fits:
						break
				dist += 0.1
		return dist


## Applies a solved camera pose: aims the camera at the look target,
## THEN lifts the whole view CAM_RISE_Y up the world axis. The rise is
## a pure translation applied AFTER aiming - no content moves (the
## hand rows included), so everything sits LOWER in the frame: the
## current player's hand cards' bottoms read as clipped by the frame.
func _apply_camera_pose(cam: Dictionary) -> void:
		if camera == null:
				return
		camera.position = cam["position"] as Vector3
		camera.look_at(cam["look"] as Vector3, Vector3.UP)
		camera.position += Vector3(0.0, CAM_RISE_Y, 0.0)


## ROUND 36: the NEAR hand row rides the camera's dolly: when a
## narrower pane pushes the camera back, the row on the perspective
## side moves along the SAME view axis by the same delta (it keeps its
## exact distance from the view while the field and the far player
## recede). The far row is content - it stays put and recedes with the
## field. A pane at least as wide as the reference keeps both at base.
func _update_hand_row_shift(cam: Dictionary) -> void:
		if _hand_rows.size() < 2:
				return
		var delta := maxf(0.0, float(cam["dist"]) - float(cam["base_dist"]))
		var shift: Vector3 = (cam["dir"] as Vector3) * delta
		for p in 2:
				var base := Vector3(0.0, HAND_Y, HAND_Z * (1.0 if p == 0 else -1.0))
				# only the row on the VIEW side follows the camera
				_hand_rows[p].position = base + (shift if p == perspective else Vector3.ZERO)


## Applies the window-driven camera fit for the current pane size (see
## _camera_state: the framing is solved at the reference aspect; only
## a pane NARROWER than the reference recedes the camera - a wider pane
## keeps the exact same camera and simply shows more world).
func _fit_camera() -> void:
		var vp := get_viewport()
		if vp == null or camera == null:
				return
		var vis := vp.get_visible_rect().size
		if vis.x <= 1.0 or vis.y <= 1.0:
				return
		_pane_w = vis.x
		_pane_h = vis.y
		_last_aspect = vis.x / vis.y
		var cam := _camera_state()
		_apply_camera_pose(cam)
		_update_hand_row_shift(cam)
		# ROUND 43: the clip pass parks the near row so the card BOTTOMS
		# crop past the frame's bottom edge (the user's reference view)
		_clip_near_hand_row()


## ROUND 43: the NEAR hand row's bottom-clip pass. The row rides the
## camera (shift) at its field-flush plane; this then solves the row's
## WORLD HEIGHT so the current player's hand cards' BOTTOM edges sit
## ~6% of the view height PAST the frame's bottom edge (the "bottom
## part of hand cards clipped by the view frame" the reference view
## shows). It also clears the pile counters of the deck / extra zones
## from overlapping the row on screen (the counters stay inside their
## own zones again). One Newton iteration on the projected bottom edge.
## ROUND 44 BUGFIXES:
##   - the old `Basis(euler)` constructor call resolved to Godot 4.6's
##     AXIS-ANGLE overload (the stack traces' "The axis Vector3 ...
##     must be normalized" - set_axis_angle rejected the un-normalized
##     euler vector and left an IDENTITY basis, so the bottom edge was
##     measured straight DOWN in world space); the pass now builds the
##     billboard basis directly with Basis.looking_at - no euler
##     round-trip at all.
##   - the old world-y clamp [0.10, HAND_Y+0.35] was written for the
##     BASE row height, but on narrow panes the row RIDES the camera and
##     sits far HIGHER in world y - the clamp dragged it violently DOWN
##     ("hand cards going behind cam or going down when compressing the
##     3d view"). The drop itself is now bounded (the row never sinks
##     more than its own card height below its riding position, so it
##     stays FIXED relative to the view camera whatever the pane).
func _clip_near_hand_row() -> void:
		if camera == null or _hand_rows.size() < 2:
				return
		var vp := get_viewport()
		if vp == null:
				return
		var vis := vp.get_visible_rect().size
		if vis.x <= 1.0 or vis.y <= 1.0:
				return
		var row := _hand_rows[perspective] as HBox3D
		if row == null:
				return
		var depth := -camera.to_local(row.position).z
		if depth <= 0.05:
				return
		# the row-center card's DOWN axis in world space, from the row's
		# ACTUAL resting rotation (_hand_row_rotation - the shared
		# straight-strip pose the cards hold): built with Basis.from_euler,
		# never through the `Basis(euler)` constructor (Godot 4.6 binds
		# that call to the AXIS-ANGLE overload and rejects the un-normalized
		# euler vector - the "The axis ... must be normalized" errors)
		var row_rot := _hand_row_rotation(perspective, row)
		var basis := Basis.from_euler(row_rot)
		var bottom := row.position + basis * Vector3(0.0, -DuelCardView.CARD_H * 0.5, 0.0)
		var sp := camera.unproject_position(bottom)
		var target_y := vis.y * 1.06
		if sp.y >= target_y:
				return  # already cropped far enough
		# world units per screen pixel at the row's depth (vertical)
		var px_per_unit := vis.y / (2.0 * depth * tan(deg_to_rad(CAM_FOV) * 0.5))
		var dy := (target_y - sp.y) / maxf(px_per_unit, 0.0001)
		# bound the drop to the card's own height - the row keeps its
		# camera-relative position (stable under pane compression) and
		# only ever sinks past its riding pose by the crop amount
		dy = clampf(dy, 0.0, DuelCardView.CARD_H * 1.2)
		row.position.y -= dy


## SELF MODE: swings the view around so the given team's field ends up
## at the near side. ROUND 38: the swing is INSTANT - the old orbit
## tween animated the WHOLE camera (the scene, the far hand's visibility
## and the view read as jitter per the user's no-extra-tweens rule; the
## only animations left in the 3D world are draws and card moves).
## ROUND 44: the hand rows re-layout INSTANTLY too (snap, no tween) -
## the mirrored re-slotting on a view switch played as a weird cross
## flight animation ("self duel mode's switch views, hand cards makes
## wierd animation..remove it").
func set_perspective(p: int, _animate := true) -> void:
		p = clampi(p, 0, 1)
		if p == perspective:
				return
		perspective = p
		# ROUND 41: the phase console re-orders for the new viewer
		_order_phase_console()
		if camera == null:
				_layout_hands(true)
				return
		var cam := _camera_state()
		# the row that rides the camera swaps sides with the perspective;
		# pose FIRST, then the shift + the clip, then the row layout
		_apply_camera_pose(cam)
		_update_hand_row_shift(cam)
		_clip_near_hand_row()
		_layout_hands(true)
		_update_projected_badges()


# ============================================================
# SELECTION MODES
# ============================================================

## SELECT_CARD style: highlight exactly the given cards (refs are
## {con, loc, seq} dictionaries).
func set_selectable_cards(refs: Array) -> void:
		clear_selection()
		# zone tiles stop picking while CARDS are the pick targets: a
		# tile collider under a field card would eat its click ray (the
		# tiles sit lower, but a direct hit on a covered card still
		# passes through the card's collider first only when the tile
		# is not pickable - keep the pick unambiguous)
		_set_tile_picking(false)
		for ref in refs:
				var card := state.get_card(int(ref["con"]), int(ref["loc"]), int(ref["seq"]))
				if card != null and _views.has(card):
						var view := _views[card] as DuelCardView
						view.selectable = true
						_selectable_keys[card] = true


## SELECT_PLACE / SELECT_DISFIELD: highlight the pickable zones from
## the core's disabled-flag bitmask (bit set = zone NOT selectable).
## Layout: bits 0-4 the ASKED player's mzone, 8-12 their szone, 16-31
## the OTHER side's zones - the core builds the mask from the
## perspective of the player answering the select, so `for_player`
## must be that prompt's player (defaults to the local player).
func set_zone_selection(flag: int, count: int, for_player: int = -1) -> void:
		clear_selection()
		var asked := for_player if for_player >= 0 else local_player
		_zone_selection_flag = flag
		_zone_selection_count = count
		_zone_selection_asked = asked
		_set_all_card_picking(false)
		for key in _zone_tiles:
				var tile: Dictionary = _zone_tiles[key]
				var con: int = tile["con"]
				var loc: int = tile["loc"]
				var seq: int = tile["seq"]
				if loc != C.LOCATION_MZONE and loc != C.LOCATION_SZONE:
						continue
				if seq > 4:
						continue  # field / pendulum slots are never place targets
				var bit := seq if loc == C.LOCATION_MZONE else 8 + seq
				if con != asked:
						bit += 16
				var disabled := (flag & (1 << bit)) != 0
				if not disabled:
						_highlight_tile(tile, true)
				tile["selectable"] = not disabled
		# extra monster zones: each physical spot carries both players'
		# MIRRORED slots - it lights up when either of them is pickable
		# for the ASKED player, and both logical entries stay pickable
		# so the click resolver can map to whoever's slot is available
		for phys in int(state.layout["extra_monster_zones"]):
				var any_pickable := false
				for con in 2:
						var seq_e := (5 + phys) if con == 0 else (6 - phys)
						var tile_e: Dictionary = _zone_tiles.get(
										"%d/%d/%d" % [con, C.LOCATION_MZONE, seq_e], {})
						if tile_e.is_empty():
								continue
						var bit_e := seq_e if con == asked else 16 + seq_e
						var disabled_e := (flag & (1 << bit_e)) != 0
						tile_e["selectable"] = not disabled_e
						if not disabled_e:
								any_pickable = true
				if any_pickable:
						var spot: Dictionary = _zone_tiles.get(
										"0/%d/%d" % [C.LOCATION_MZONE, 5 + phys], {})
						if not spot.is_empty():
								_highlight_tile(spot, true)


## Sets or clears one zone tile's highlight quad.
func _highlight_tile(tile: Dictionary, on: bool) -> void:
		var hi := tile["highlight"] as MeshInstance3D
		if hi == null:
				return
		var mat := hi.material_override as StandardMaterial3D
		if mat != null:
				mat.albedo_color = Color(1.0, 0.85, 0.25, 0.30) if on \
								else Color(1, 1, 1, 0)


func is_zone_picking() -> bool:
		return _zone_selection_count > 0


func _consume_zone_pick() -> void:
		# single-pick zones auto-clear after one response
		if _zone_selection_count <= 1:
				clear_selection()


func clear_selection() -> void:
		for card in _selectable_keys:
				if _views.has(card):
						var v := _views[card] as DuelCardView
						v.selectable = false
						v.picked = false
		_selectable_keys.clear()
		_picked_keys.clear()
		_zone_selection_flag = 0
		_zone_selection_count = 0
		for key in _zone_tiles:
				var tile: Dictionary = _zone_tiles[key]
				_highlight_tile(tile, false)
				tile["selectable"] = false
		_set_tile_picking(true)
		_set_all_card_picking(true)


## Marks the PICKED subset of a live SELECT_CARD selection (refs from the
## same prompt's card list): steady bright gold on the 3D board, in sync
## with the select popup's thumbnails (round 28).
func set_picked_cards(refs: Array) -> void:
		for card in _picked_keys:
				if _views.has(card):
						(_views[card] as DuelCardView).picked = false
		_picked_keys.clear()
		for ref in refs:
				var card := state.get_card(int(ref["con"]), int(ref["loc"]), int(ref["seq"]))
				if card != null and _views.has(card):
						(_views[card] as DuelCardView).picked = true
						_picked_keys.append(card)


## All zone tiles pickable or not (see set_selectable_cards).
func _set_tile_picking(pickable: bool) -> void:
		for key in _zone_tiles:
				var tile: Dictionary = _zone_tiles[key]
				var area := tile.get("area") as Area3D
				if area != null:
						area.input_ray_pickable = pickable


## While a ZONE selection is active the hand cards AND the lying
## field / pile-top cards stop picking: the pick ray must reach the
## zone TILES - a standing hand card in front of a near zone, or a
## field card lying ON a selectable zone, would otherwise swallow the
## click (Godot physics picking delivers the input to the CLOSEST
## collider only). Restoring re-derives every card's flags from the
## state (the same per-location rules as _update_view_flags /
## _mark_pile).
func _set_all_card_picking(enabled: bool) -> void:
		if not enabled:
				for card in _views:
						var view: DuelCardView = _views[card]
						if is_instance_valid(view):
								view.hoverable = false
								view.clickable = false
				return
		for card in _views:
				var view: DuelCardView = _views[card]
				if is_instance_valid(view):
						_update_view_flags(card, view)
		for p in 2:
				for loc in [C.LOCATION_DECK, C.LOCATION_EXTRA, C.LOCATION_GRAVE,
								C.LOCATION_REMOVED]:
						_mark_pile(p, loc)


## (superseded by _set_all_card_picking - kept for reference history in
## the docs; zone selection now disables ALL card picking)


# ============================================================
# INPUT ROUTING
# ============================================================

func _on_card_hovered(card: DuelCardView, on: bool) -> void:
		# Godot re-casts the pick ray every physics frame; when the ray
		# grazes the collider's edge (the hand cards lean back, so a
		# cursor on the card's face projects right at the box's top
		# face) alternate frames miss and fire a bogus mouse_exited -
		# the hover flickered on/off and the preview never stayed up.
		# An exit for the card that is STILL under the pointer (manual
		# ray says so) is ignored; a real exit (cursor moved off) passes.
		if not on and card != null and card == _hovered_view \
						and _card_under_mouse(card):
				return
		if _hovered_view != null and _hovered_view != card:
				_hovered_view.set_hover(false)
		_hovered_view = card if on else null
		if card != null:
				card.set_hover(on)
		card_hovered.emit(card, on)


## True when the pointer ray (camera through the mouse position) hits
## exactly this card's picking collider.
func _card_under_mouse(card: DuelCardView) -> bool:
		if camera == null or card == null or not is_instance_valid(card):
				return false
		var area: Area3D = card._area
		if area == null or not area.input_ray_pickable:
				return false
		var vp := get_viewport()
		if vp == null:
				return false
		var mpos := _last_mouse if _last_mouse != Vector2.INF else vp.get_mouse_position()
		if not vp.get_visible_rect().has_point(mpos):
				return false
		var space := get_world_3d().direct_space_state
		if space == null:
				return false
		var from := camera.project_ray_origin(mpos)
		var dir := camera.project_ray_normal(mpos)
		var rq := PhysicsRayQueryParameters3D.create(from, from + dir * 80.0)
		rq.collide_with_areas = true
		rq.collide_with_bodies = false
		var hit := space.intersect_ray(rq)
		if hit.is_empty():
				return false
		return hit.get("collider") == area


## Tracks the pointer in the SubViewport's own coordinates (the
## positions the SubViewportContainer forwards) - the reliable source
## for the hover-verification ray.
func _input(event: InputEvent) -> void:
		if event is InputEventMouse:
				_last_mouse = (event as InputEventMouse).position


func _on_card_clicked(card: DuelCardView) -> void:
		if _selectable_keys.has(_state_card_of(card)):
				selection_picked.emit(card)
				return
		card_clicked.emit(card)


func _state_card_of(view: DuelCardView):
		for card in _views:
				if _views[card] == view:
						return card
		return null


## True when the zone at this position is selectable (zone picking).
func zone_pickable(con: int, loc: int, seq: int) -> bool:
		var tile: Dictionary = _zone_tiles.get("%d/%d/%d" % [con, loc, seq], {})
		return bool(tile.get("selectable", false))


## True while a card selection (SELECT_CARD) is active.
func is_card_picking() -> bool:
		return not _selectable_keys.is_empty()


## Every frame: ROUND 38 -
##   - STRAIGHT HAND ROWS: every card of a hand row shares ONE rotation
##     (the yaw from the row's CENTER + a shared pitch) instead of the
##     per-card billboards - the current player's hand reads as a FLAT
##     ORTHOGONAL strip (no arc / fan), and the opponent's hand stands
##     VERTICAL with the card backs square to the viewer (the per-card
##     yaw could never face the current player perfectly anyway, and it
##     fanned the row);
##   - the hand rows RE-SOLVE their squeeze whenever the hand plane's
##     camera depth drifts (splitter drags, perspective swings);
##   - the PROJECTED badges (pile counters + zone stat texts) re-project
##     onto their zones' view-ray positions;
##   - the reveal overlay stays anchored in the CENTER of the view.
func _process(delta: float) -> void:
		if camera == null or state == null:
				return
		# activatable-pile glows (round 29): one shared slow pulse
		if not _pile_active.is_empty():
				_pile_t += delta
				_animate_pile_glows()
		for p in 2:
				# ROUND 34: the squeeze budget is measured at the hand
				# plane's live camera depth - a perspective swing (or any
				# camera refit) changes it, so a drift re-solves the row
				# (true-size cards: no projected-size scaling anymore)
				var depth := _plane_depth(p)
				if absf(depth - float(_hand_fit_depth[p])) > 0.12:
						_hand_fit_depth[p] = depth
						_layout_hands(true)
		# ROUND 38/44: the ONE shared rotation per hand row (STRAIGHT
		# rows - the user's report killed the per-card full billboard:
		# facing EVERY card at the camera from its own position fanned
		# the row into an ARC). Both rows now share ONE rotation:
		#   - the row the perspective is ON (the player's own, face-up
		#     cards): the yaw from the row's CENTER plus the fixed
		#     HAND_RECLINE - a flat orthogonal Tag-Force strip that is
		#     itself billboarded toward the current view (the row as a
		#     unit faces the viewer, so both players' hand rows billboard
		#     to the CURRENT player's respective view);
		#   - the FAR row (the opponent's, cover to the viewer): the yaw
		#     from its center + PI so every back faces the viewer SQUARELY,
		#     standing tall - also one shared rotation (billboard row).
		# Cards mid-animation (draw deals / flights) are LEFT ALONE: the
		# per-frame assignment would fight their tween's rotation slerp
		# (the "hand cards rotated then back normal in a blink" glitch).
		for p in 2:
				if p >= _hand_rows.size() or _hand_rows[p] == null:
						continue
				var row := _hand_rows[p] as HBox3D
				var row_rot := _hand_row_rotation(p, row)
				for card in state.zones[p][C.LOCATION_HAND]:
						if card == null:
								continue
						var view: DuelCardView = _views.get(card, null)
						if view != null and view.loc == C.LOCATION_HAND \
										and not view.is_animating():
								view.rotation = row_rot
		# ROUND 38: the projected badges ride the view rays through their
		# zones' projected centers (centered over the zone, not over a
		# fixed 3D offset)
		_update_projected_badges()
		# keep the reveal overlay in front of the camera (it follows
		# every camera fit change)
		if reveal_anchor != null and camera != null:
				var forward := -camera.global_transform.basis.z
				reveal_anchor.global_position = camera.global_position + forward * 3.4
				reveal_anchor.look_at(camera.global_position, Vector3.UP)


## ROUND 43: the FULL-BILLBOARD Euler that points a card's FRONT (+Z)
## straight at the view: the card's plane ends perpendicular to the ray
## from the camera through its position, so the projection draws it
## undistorted (the "perfect billboard" the user asked to solve through
## the view projection, not fixed 3D coordinates).
func _billboard_euler(cam_pos: Vector3, card_pos: Vector3) -> Vector3:
		var fwd := cam_pos - card_pos
		if fwd.length_squared() < 0.0001:
				return Vector3.ZERO
		fwd = fwd.normalized()
		# Basis.looking_at makes -Z point along the given direction - the
		# card's front is +Z, so feed it the REVERSED direction
		if absf(fwd.dot(Vector3.UP)) > 0.995:
				return Vector3(-fwd.y * PI * 0.5, 0.0, 0.0)
		return Basis.looking_at(-fwd, Vector3.UP).get_euler()


## ROUND 38: the ONE shared rotation of a hand row - STRAIGHT rows:
##   - the row the perspective is ON (the player's own, face-up cards):
##     the yaw from the row's CENTER plus a comfortable shared recline
##     (clamped reading angle) - a flat orthogonal Tag-Force strip; the
##     ROW as a unit billboards toward the current viewer
##   - the FAR row (the opponent's, cover to the viewer): the yaw from
##     its center + PI so every back faces the viewer SQUARELY, and a
##     near-VERTICAL standing pitch (the cards stand tall like a real
##     held hand across the table)
## ROUND 44: both rows share ONE rotation (straight horizontal strips -
## the per-card billboard fanned the near row into an arc).
func _hand_row_rotation(p: int, row: HBox3D) -> Vector3:
		var d := cam_to_row(p, row)
		d.y = 0.0
		if d.length_squared() < 0.0001:
				d = Vector3(0.0, 0.0, 1.0 if p == 0 else -1.0)
		var yaw := atan2(d.x, d.z)
		if p == perspective:
				# ROUND 41: the near row is a STRAIGHT HORIZONTAL strip -
				# ONE fixed comfortable recline shared by the whole row
				# (the camera-clamped pitch used to tilt the strip as the
				# pane narrowed); the row itself sits lower and closer to
				# the field, so the card bottoms clip the frame edge
				return Vector3(HAND_RECLINE, yaw, 0.0)
		# the opponent's row: backs square to the viewer, standing tall
		return Vector3(-0.16, yaw + PI, 0.0)


func cam_to_row(p: int, row: HBox3D) -> Vector3:
		if row == null or camera == null:
				return Vector3(0.0, 0.0, 1.0)
		return camera.global_position - row.position


## ROUND 44: the rotation a hand card RESTS at (the _process loop's
## shared row rotation) - the paced draw / move flights target this so
## they land exactly where the resting pose holds (no end-of-tween
## rotation snap).
func _hand_rest_rotation(p: int) -> Vector3:
		if p < _hand_rows.size() and _hand_rows[p] != null:
				return _hand_row_rotation(p, _hand_rows[p])
		return DuelCardView.hand_rotation(p == perspective)


## ROUND 38: places every projected badge on the VIEW RAY through its
## zone's projected center (+ its screen offset). The label rides a
## fixed distance (BADGE_DIST) in front of the camera, so the text lands
## exactly centered over its zone in the image whatever the camera pose
## - and no pile mesh can ever occlude it (it sits in front of them all
## along the same ray). Hidden badges are skipped (cheap and stable).
## ROUND 44: a badge carrying "local" (the monster zones' ATK / DEF
## pair) sits at the zone's LOCAL bottom edge - the dy flips with the
## perspective (near side: below the zone center; the far side's own
## bottom edge reads ABOVE its center through the flipped view).
func _update_projected_badges() -> void:
		if camera == null:
				return
		var vp := get_viewport()
		if vp == null:
				return
		var vis := vp.get_visible_rect().size
		if vis.x <= 1.0 or vis.y <= 1.0:
				return
		var cam_origin := camera.global_position
		for b in _projected_badges:
				var label := b["label"] as Label3D
				if label == null or not is_instance_valid(label):
						continue
				if label.modulate.a <= 0.01:
						continue  # hidden badge: leave it parked
				var sp := camera.unproject_position(b["world"] as Vector3)
				var dy := float(b.get("dy", 0.0))
				if bool(b.get("local", false)):
						# the zone's LOCAL bottom edge flips with the view
						dy *= 1.0 if int(b.get("con", perspective)) == perspective else -1.0
				sp.y += dy * vis.y
				# ROUND 41: the horizontal offset (the separate ATK / DEF
				# texts ride left / right of the zone center)
				sp.x += float(b.get("dx", 0.0)) * vis.x
				# keep the text inside the view frame (never off-pane)
				sp = Vector2(clampf(sp.x, 20.0, vis.x - 20.0),
								clampf(sp.y, 20.0, vis.y - 20.0))
				var ray := camera.project_ray_normal(sp)
				label.global_position = cam_origin + ray * BADGE_DIST


## ROUND 38: the CHAIN-LINK BADGE - the chains.png game icon with the
## link's sequence number rendered INSIDE it, floating over the chain's
## handler card (billboarded through the material + no depth test, so it
## stays readable over the card whatever the pose). One badge per live
## chain link; the settle / removal flow is settle_chain_link /
## clear_chain_badges.
func show_chain_badge(loc: Dictionary, link: int) -> void:
		var con := int(loc.get("con", 0))
		var l := int(loc.get("loc", 0)) & ~C.LOCATION_OVERLAY
		var seq := int(loc.get("seq", 0))
		var card := _state_card_at(con, l, seq)
		var anchor := Vector3.ZERO
		var view: DuelCardView = null
		if card != null and _views.has(card):
				view = _views[card] as DuelCardView
				anchor = view.global_position
		else:
				anchor = _stack_position(con, l, seq, false)
		var root := Node3D.new()
		root.name = "ChainBadge%d" % link
		fx_root.add_child(root)
		# ROUND 41: the chain overlay is FLATTENED onto the handler card
		# and scaled like the negate zone plate (no billboard tumble as
		# the camera moves - the badge lies on the zone plane, the WHITE
		# order number reads from any angle)
		var icon := MeshInstance3D.new()
		var quad := QuadMesh.new()
		quad.size = Vector2(0.85, 0.85)
		icon.mesh = quad
		var mat := StandardMaterial3D.new()
		mat.albedo_texture = load(_chain_icon_path())
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.albedo_color = Color(1.0, 0.96, 0.8, 0.92)
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		mat.no_depth_test = true
		# render order on the MATERIAL (MeshInstance3D has no
		# render_priority in Godot 4 - node assignment is a script
		# error); 24 keeps the icon over the chain card
		mat.render_priority = 24
		icon.material_override = mat
		# flattened onto the zone plane, like the negate overlay
		icon.rotation = Vector3(-PI / 2.0, 0.0, 0.0)
		root.add_child(icon)
		var num := Label3D.new()
		num.text = str(link)
		num.font_size = 96
		num.pixel_size = 0.0014
		num.modulate = Color(1.0, 1.0, 1.0, 0.98)
		num.outline_size = 10
		num.outline_modulate = Color(0.05, 0.04, 0.02, 0.9)
		num.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		num.no_depth_test = true
		num.render_priority = 25
		root.add_child(num)
		root.global_position = anchor + Vector3(0.0, 0.06, 0.0)
		_chain_badges.append({"root": root, "icon": icon, "label": num,
						"link": link, "card": card, "view": view})


## The chains icon of the ACTIVE theme (fallback: the default theme's
## copy - every theme folder carries it from round 38 on).
func _chain_icon_path() -> String:
		var themed := "res://assets/themes/%s/textures/game_icons/chains.png" \
						% ThemeManager.current_theme
		if ResourceLoader.exists(themed):
				return themed
		return CHAIN_ICON


## The CHAIN SETTLE effect (ROUND 38): the resolving link's badge pops
## (a scale pulse + a white flash on the handler card) - the chain link
## visibly resolves before its badge leaves.
func settle_chain_link(link: int) -> void:
		for b in _chain_badges:
				if int(b.get("link", 0)) != link:
						continue
				var root := b["root"] as Node3D
				if root == null or not is_instance_valid(root):
						continue
				var icon := b["icon"] as MeshInstance3D
				var mat: StandardMaterial3D = null
				if icon != null:
						mat = icon.material_override as StandardMaterial3D
				var tw := create_tween()
				tw.set_parallel(true)
				tw.tween_property(root, "scale", Vector3(1.35, 1.35, 1.0), 0.12) \
								.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
				if mat != null:
						tw.tween_property(mat, "albedo_color", Color(1.0, 1.0, 1.0, 1.0), 0.12)
				tw.chain().tween_property(root, "scale", Vector3.ONE, 0.18) \
								.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
				var v: DuelCardView = b.get("view")
				if v != null and is_instance_valid(v):
						v.flash(Color(1.0, 0.95, 0.7))


## Removes ONE link's badge (MSG_CHAIN_SOLVED: the last link resolved).
func remove_chain_badge(link: int) -> void:
		for i in range(_chain_badges.size() - 1, -1, -1):
				var b: Dictionary = _chain_badges[i]
				if int(b.get("link", 0)) != link:
						continue
				var root := b["root"] as Node3D
				if root != null and is_instance_valid(root):
						root.queue_free()
				_chain_badges.remove_at(i)


## Clears every chain badge (MSG_CHAIN_END - the whole chain resolved).
func clear_chain_badges() -> void:
		for b in _chain_badges:
				var root := b["root"] as Node3D
				if root != null and is_instance_valid(root):
						root.queue_free()
		_chain_badges.clear()


# ============================================================
# FOCUS (keyboard navigation)
# ============================================================

## All focusable card views in reading order.
func _focusable_views() -> Array:
		var out: Array = []
		for p in 2:
				for card in state.zones[p][C.LOCATION_HAND]:
						if card != null and _views.has(card) and _face_visible(card, C.LOCATION_HAND):
								out.append(_views[card])
				for loc in [C.LOCATION_MZONE, C.LOCATION_SZONE]:
						for card in state.zones[p][loc]:
								if card != null and _views.has(card):
										out.append(_views[card])
		return out


func focus_next() -> void:
		var views := _focusable_views()
		if views.is_empty():
				return
		var idx := 0
		if _focused_view != null and is_instance_valid(_focused_view):
				idx = (views.find(_focused_view) + 1) % views.size()
		set_focus(views[idx])


func focus_previous() -> void:
		var views := _focusable_views()
		if views.is_empty():
				return
		var idx := views.size() - 1
		if _focused_view != null and is_instance_valid(_focused_view):
				idx = (views.find(_focused_view) - 1 + views.size()) % views.size()
		set_focus(views[idx])


## Moves the focus in a screen direction (arrow keys): picks the
## closest candidate with a clear directional alignment.
func focus_direction(dir_screen: Vector2) -> void:
		var views := _focusable_views()
		if views.is_empty():
				return
		var origin := Vector2.ZERO
		if _focused_view != null and is_instance_valid(_focused_view) and camera != null:
				origin = _screen_pos(_focused_view)
		var best: DuelCardView = null
		var best_score := -INF
		for v in views:
				var sp := _screen_pos(v)
				var delta := sp - origin
				if delta.length() < 8.0:
						continue
				var dir := delta.normalized()
				var align := dir.dot(dir_screen.normalized())
				if align > 0.45:
						var score := align * 800.0 - delta.length()
						if score > best_score:
								best_score = score
								best = v
		if best != null:
				set_focus(best)


func set_focus(view: DuelCardView) -> void:
		if _focused_view != null and is_instance_valid(_focused_view):
				_focused_view.set_focus(false)
		_focused_view = view
		if view != null:
				view.set_focus(true)
				card_hovered.emit(view, true)


func get_focused() -> DuelCardView:
		return _focused_view


## Simulates a click on the focused card (Enter key).
func trigger_focused() -> void:
		if _focused_view != null and is_instance_valid(_focused_view):
				_on_card_clicked(_focused_view)


# ============================================================
# SCREEN MAPPING (action panel positioning)
# ============================================================

## Position of a card in the SubViewport's pixel space.
func _screen_pos(view: DuelCardView) -> Vector2:
		if camera == null:
				return Vector2.ZERO
		return camera.unproject_position(view.global_position)


## Screen position + scale to convert SubViewport pixels into the
## container's pixels (the SubViewportContainer stretches us).
func world_to_pane(view: DuelCardView, pane_size: Vector2) -> Vector2:
		var vp := get_viewport()
		if vp == null:
				return pane_size * 0.5
		var vis := vp.get_visible_rect().size
		var sp := _screen_pos(view)
		if vis.x <= 0 or vis.y <= 0:
				return pane_size * 0.5
		return Vector2(sp.x / vis.x * pane_size.x, sp.y / vis.y * pane_size.y)


## ROUND 38: the pane point of a card's TOP-CENTER (the hand's contextual
## action box anchors there - a box floating right above the hovered
## card, horizontally centered on it). Works for any card pose: the
## offset rides the card's own transform (its up edge), so a standing
## hand card, a lying field card and a tilted pile top all land right.
func card_top_pane(view: DuelCardView, pane_size: Vector2) -> Vector2:
		if camera == null or view == null or not is_instance_valid(view):
				return pane_size * 0.5
		var vp := get_viewport()
		if vp == null:
				return pane_size * 0.5
		var vis := vp.get_visible_rect().size
		if vis.x <= 0 or vis.y <= 0:
				return pane_size * 0.5
		var top := view.to_global(Vector3(0.0, DuelCardView.CARD_H * 0.5, 0.0))
		var sp := camera.unproject_position(top)
		return Vector2(sp.x / vis.x * pane_size.x, sp.y / vis.y * pane_size.y)


## Pane point for a pile slot (tile position projected).
func pile_pane_point(con: int, loc: int, pane_size: Vector2) -> Vector2:
		var vp := get_viewport()
		if vp == null or camera == null:
				return pane_size * 0.5
		var world := _stack_position(con, loc, 0, false)
		var sp := camera.unproject_position(world)
		var vis := vp.get_visible_rect().size
		if vis.x <= 0 or vis.y <= 0:
				return pane_size * 0.5
		return Vector2(sp.x / vis.x * pane_size.x, sp.y / vis.y * pane_size.y)


# ============================================================
# ANIMATION HOOKS (from the scene on board tags)
# ============================================================

func play_vfx(event: StringName, card: DuelCardView) -> void:
		if vfx != null and card != null:
				vfx.play_on_card(event, card.global_position, card.rotation)


func show_reveal(code: int, kind: StringName) -> void:
		if reveal != null:
				reveal.show_card(code, kind)


## Attack lunge: the attacker jumps toward the target and back.
func play_attack(attacker: Dictionary, target: Dictionary) -> void:
		var atk_card := state.get_card(int(attacker["con"]), int(attacker["loc"]), int(attacker["seq"]))
		if atk_card == null or not _views.has(atk_card):
				return
		var atk_view := _views[atk_card] as DuelCardView
		var start := atk_view.position
		var aim := start
		var tgt_card := state.get_card(int(target["con"]), int(target["loc"]) & ~C.LOCATION_OVERLAY, int(target["seq"]))
		if tgt_card != null and _views.has(tgt_card):
				var tv := _views[tgt_card] as DuelCardView
				aim = start.lerp(tv.position, 0.55) + Vector3(0, 0.6, 0)
		else:
				aim = start + Vector3(0, 0.8, -1.6 if atk_card.con == 0 else 1.6)
		var tw := create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN)
		tw.tween_property(atk_view, "position", aim, 0.16)
		tw.tween_interval(0.08)
		tw.tween_property(atk_view, "position", start, 0.3).set_ease(Tween.EASE_OUT)
		tw.finished.connect(func():
				if not atk_view.is_animating():
						atk_view.position = start
		)
		atk_view.set_base_y(start.y)


## Battle result flash on the cards (destroyed markers come from BATTLE).
func play_battle_result(bd_attacker: int, bd_target: int, attacker: Dictionary, target: Dictionary) -> void:
		var atk_card := state.get_card(int(attacker["con"]), int(attacker["loc"]), int(attacker["seq"]))
		if bd_attacker != 0 and atk_card != null and _views.has(atk_card):
				play_vfx(&"destroy", _views[atk_card])
		if bd_target != 0 and not target.is_empty():
				var tgt_card := state.get_card(int(target["con"]), int(target["loc"]) & ~C.LOCATION_OVERLAY, int(target["seq"]))
				if tgt_card != null and _views.has(tgt_card):
						play_vfx(&"destroy", _views[tgt_card])


# ============================================================
# CARD ART LOADING
# ============================================================

## Direct listener on the thumbnail loader: applies the texture to
## every matching view AND tracks how many codes fell back to the
## cover (missing image files) for the one-time art_status hint.
func _on_thumbnail_arrived(card_code: int, texture: Texture2D) -> void:
		if texture == null or texture == CardThumbnailLoader.DEFAULT_TEXTURE:
				_art_missing += 1
		else:
				_art_loaded += 1
		if not _art_reported and _art_missing + _art_loaded >= 8:
				_art_reported = true
				if _art_missing > _art_loaded:
						art_status.emit(_art_missing, _art_loaded)
		on_small_thumbnail_loaded(card_code, texture)


## Updates a card's face texture once its (downscaled) art finished
## loading (the lazy thumbnail pipeline).
func on_small_thumbnail_loaded(card_code: int, texture: Texture2D) -> void:
		if texture == null or texture == CardThumbnailLoader.DEFAULT_TEXTURE:
				return
		for card in _views:
				var view := _views[card] as DuelCardView
				if view.code == card_code:
						view.face_texture = texture
						view.refresh_face()


## The currently hovered card view (for the preview panel).
func get_hovered() -> DuelCardView:
		return _hovered_view


## View lookup from a state card.
func view_of_card(card) -> DuelCardView:
		return _views.get(card) if _views.has(card) else null
