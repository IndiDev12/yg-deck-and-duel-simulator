# duel_view_3d.gd
# The 3D duel world: builds the FORMAT-DRIVEN field (monster row +
# spell/trap row of square zones; the corner columns: deck BEHIND the
# spell row with the graveyard in front of it and banished in front of
# that, extra deck BEHIND the spell row with the field zone in front of
# it; dedicated pendulum tiles in the Pendulum era, the outer spell
# zones double as pendulum zones in the Link era, extra monster zones
# in front of the 4th monster column in Link formats; 3 columns in
# Speed Duel), renders every board card as a DuelCardView, and owns the
# view-side mechanics:
#
#   - PILE COUNTERS: every deck / extra / grave / banished tile carries
#     a centered ALWAYS-ON-TOP billboard label (no depth test) with the
#     live card count - readable through the meshes whatever the pile
#     height, projected toward the camera
#   - the PHASE BUTTONS are REAL 3D BILLBOARD BUTTONS floating over
#     the center strip (pill quads + Area3D picking), no 2D layer
#   - dynamic HAND layout + per-frame BILLBOARD projection toward the
#     camera (the old game's 2D-hand look, pure 3D); the hand keeps a
#     FIXED PROJECTED SIZE (the row scales with the camera distance)
#     while the splitter slides - the field shrinks, the hand does not
#   - DRAW / MOVE animations SPAWN AT THE SOURCE (deck top / previous
#     slot), so draws and plays read as card flights, not teleports
#   - camera like the reference duel_fieldv2026.tscn (fov 45, ~53
#     degrees down, look target toward the near player) - the distance
#     re-fits iteratively so the WHOLE field incl. the near hand stays
#     in view at any pane aspect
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
const HAND_PREFERRED_GAP := 0.11
## Fraction of the visible width the hand row may occupy.
const HAND_MAX_SPAN := 0.92
## Reference camera distance for the hand row: the row (cards + gaps)
## scales with the LIVE camera distance so the hand keeps a FIXED
## PROJECTED size while the splitter moves the camera fit around. At
## this distance a hand card projects to about a sixth of the pane's
## height - the prominent, close-to-camera hand of the reference.
const HAND_REF_DIST := 6.6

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
## shared extra monster zones sit inside it).
const CENTER_HALF := 0.50
## The banished tile (front-most pile, toward the center strip).
const ROW_FRONT := CENTER_HALF + ZONE_PD * 0.5
## Monster row depth - the graveyard column aligns with it.
const ROW_MZONE := ROW_FRONT + ZONE_PD * 0.5 + ZONE_GAP + ZONE_SIDE * 0.5
## Spell/trap row depth.
const ROW_SZONE := ROW_MZONE + ZONE_SIDE * 0.5 + ZONE_GAP + ZONE_SIDE * 0.5
## The BACK CORNER column depth: main deck (right) / extra deck (left)
## sit BEHIND the spell/trap row.
const ROW_BACK := ROW_SZONE + ZONE_SIDE * 0.5 + ZONE_GAP + ZONE_PD * 0.5
## Legacy zone-size aliases (colliders / highlights).
const ZONE_W := ZONE_SIDE
const ZONE_H := ZONE_SIDE

# ---- PHASE CONSOLE (3D billboard buttons over the center strip) ----
## One floating pill row between the two fields: 6 real 3D buttons
## (quads + Area3D picking) that billboard toward the camera. The
## height keeps every mat-level click path clear (rays to the monster
## rows pass over the console, rays to the extra monster zones pass
## under it).
const PHASE_BTN_W := 0.80
const PHASE_BTN_H := 0.32
const PHASE_BTN_GAP := 0.10
const PHASE_CONSOLE_Y := 0.55
const PHASE_TINT_BASE := Color(0.5, 0.66, 0.98, 1.0)
const PHASE_TINT_LIT := Color(0.78, 0.89, 1.0, 1.0)
const PHASE_BTN_NORMAL := preload("res://assets/themes/default/textures/duel_vfx/phase_button.png")
const PHASE_BTN_HOVER := preload("res://assets/themes/default/textures/duel_vfx/phase_button_hover.png")
const PHASE_BTN_PRESSED := preload("res://assets/themes/default/textures/duel_vfx/phase_button_pressed.png")
const PHASE_BTN_DISABLED := preload("res://assets/themes/default/textures/duel_vfx/phase_button_disabled.png")

## Camera: the reference view (old duel_fieldv2026.tscn) - fov 45,
## ~53 degrees down, look target biased toward the near player.
const CAM_FOV := 45.0
const CAM_PITCH_DEG := 53.0
const CAM_LOOK_Z := 0.55

## Hand row (world z of the near / far hand) - one line per hand, in
## front of the whole near mat (the back piles included) so the hand is
## the closest thing to the camera.
const HAND_Z := ROW_BACK + ZONE_PD * 0.5 + 0.42
const HAND_Y := 0.92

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
var _focused_view: DuelCardView = null
var _hovered_view: DuelCardView = null
var _selectable_keys := {}  # card object -> true while selection mode
var _zone_selection_flag := 0
var _zone_selection_count := 0
var _zone_selection_asked := -1
var _last_aspect := 0.0
## Last pointer position in SubViewport coordinates (see _input).
var _last_mouse := Vector2.INF
## Last applied hand scale per side (fixed projected size tracking).
var _hand_scale_applied := [1.0, 1.0]

## Center points used for camera fitting (mat incl. piles + hand).
const FIELD_HALF_W := COL_EDGE + ZONE_PW * 0.5 + 0.20
const FIELD_HALF_D := HAND_Z + 0.42

## Generated outline textures (white borders - tinted by the material).
static var _outline_cache := {}

## Card-art fallback counters (cover = missing image).
var _art_missing := 0
var _art_loaded := 0
var _art_reported := false
## Card codes whose small texture was already requested (lazy faces).
var _face_requested := {}


func _init(duel_state: DuelState, local: int) -> void:
        state = duel_state
        local_player = local


func _ready() -> void:
        _build_world()
        _build_field()
        _layout_all(true)
        # card art that lands later must reach the 3D faces directly
        # (the scene also listens - two listeners, zero missed updates)
        if not CardThumbnailLoader.small_thumbnail_loaded.is_connected(_on_thumbnail_arrived):
                CardThumbnailLoader.small_thumbnail_loaded.connect(_on_thumbnail_arrived)
        # relayout + camera fit on every viewport resize (realtime splitter)
        var vp := get_viewport()
        if vp != null:
                vp.size_changed.connect(func() -> void:
                        _layout_hands(true)
                        _fit_camera()
                )


# ============================================================
# OUTLINE TEXTURES (generated - no external assets needed)
# ============================================================

## A white outline square: thick border + brighter corner accents + a
## very faint fill. Tinted per zone via the material's albedo_color.
static func make_outline_texture() -> ImageTexture:
        return _outline_tex(128, 128, 7)


## Wide flat outline used by the phase-button backings.
static func make_button_texture() -> ImageTexture:
        return _outline_tex(256, 80, 5)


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


## Flat unshaded quad facing up at the given height.
func _add_mat_patch(size_w: float, size_d: float, y: float, color: Color, name := "Patch") -> MeshInstance3D:
        var patch := MeshInstance3D.new()
        patch.name = name
        var plane := PlaneMesh.new()
        plane.size = Vector2(size_w, size_d)
        patch.mesh = plane
        patch.position = Vector3(0, y, 0)
        var mat := StandardMaterial3D.new()
        mat.albedo_color = color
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
        # the void behind the mat (medium gray, the reference screenshot's
        # flat backdrop; the zone fills sit dark charcoal on top of it)
        _add_mat_patch(FIELD_HALF_W * 2.0 + 9.0, FIELD_HALF_D * 2.0 + 9.0, -0.06,
                                Color(0.315, 0.325, 0.345), "Void")
        # the mat itself (two-tone: the center strip between the fields
        # sits slightly lighter, like the old game's mid band) - the strip
        # is only as deep as the PHASE BUTTON row needs
        _add_mat_patch(FIELD_HALF_W * 2.0 + 1.5, FIELD_HALF_D * 2.0 + 1.9, -0.002,
                                Color(0.415, 0.425, 0.44), "Mat")
        _add_mat_patch(FIELD_HALF_W * 2.0 + 1.1, 1.35, 0.0,
                                Color(0.465, 0.475, 0.49), "CenterBand")

        # PER-SIDE tints like the reference screenshot: YOUR zones (team 0,
        # near side) SALMON / PINK outlines, the OPPONENT's (team 1, far
        # side) RED - every zone of a side shares the side's color.
        var mine_mat := _make_zone_material(Color(0.96, 0.52, 0.5))
        var theirs_mat := _make_zone_material(Color(0.85, 0.2, 0.16))

        var mzones: int = state.layout["monster_zones"]
        var szones: int = state.layout["spell_zones"]

        # THE FORMAT MAT (per player, mirrored across the center line):
        #   monster row + spell/trap row of SQUARE zones (5 columns, or
        #   3 in Speed Duel);
        #   LEFT column  = field zone (monster row depth - in FRONT of
        #                  the extra deck), pendulum-left tile (spell row
        #                  depth - BETWEEN field + extra deck, Pendulum
        #                  era only), extra deck (the BACK corner,
        #                  behind the spell/trap row);
        #   RIGHT column = banished (toward the center - in front of the
        #                  graveyard), graveyard (monster row depth - in
        #                  FRONT of the deck), pendulum-right tile (spell
        #                  row depth - BETWEEN graveyard + deck,
        #                  Pendulum era only), deck (the BACK corner,
        #                  behind the last spell/trap zone)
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
                # the player's OWN left column: field zone (monster row
                # depth) + extra deck (the back corner) - the 180-degree
                # rotation places the opponent's on the viewer's right
                var fpos := _side_pos(p, -COL_EDGE, ROW_MZONE)
                _add_zone_tile(p, C.LOCATION_SZONE, 5, fpos.x, fpos.z, side_mat, "FIELD")
                var epos := _side_pos(p, -COL_EDGE, ROW_BACK)
                _add_zone_tile(p, C.LOCATION_EXTRA, 0, epos.x, epos.z, side_mat)
                # the player's OWN right column: graveyard (monster row
                # depth, in front of the deck), deck (the back corner),
                # banished (in front of the grave, toward the center)
                var gpos := _side_pos(p, COL_EDGE, ROW_MZONE)
                _add_zone_tile(p, C.LOCATION_GRAVE, 0, gpos.x, gpos.z, side_mat)
                var dpos := _side_pos(p, COL_EDGE, ROW_BACK)
                _add_zone_tile(p, C.LOCATION_DECK, 0, dpos.x, dpos.z, side_mat)
                var rpos := _side_pos(p, COL_EDGE, ROW_FRONT)
                _add_zone_tile(p, C.LOCATION_REMOVED, 0, rpos.x, rpos.z, side_mat)
                # PENDULUM ERA: dedicated pendulum tiles at the spell row
                # depth - left between the field zone and extra deck,
                # right between the graveyard and the deck
                if pendulum_tiles > 0:
                        var pl := _side_pos(p, -COL_EDGE, ROW_SZONE)
                        _add_zone_tile(p, C.LOCATION_SZONE, 6, pl.x, pl.z, side_mat, "P")
                        var pr := _side_pos(p, COL_EDGE, ROW_SZONE)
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
func _zone_size(con: int, loc: int, seq: int) -> Vector2:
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

        # picking collider
        var area := Area3D.new()
        area.position = Vector3(x, 0.05, z)
        var shape := CollisionShape3D.new()
        var box := BoxShape3D.new()
        box.size = Vector3(zsize.x + 0.06, 0.12, zsize.y + 0.06)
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

        if loc == C.LOCATION_DECK or loc == C.LOCATION_EXTRA \
                        or loc == C.LOCATION_GRAVE or loc == C.LOCATION_REMOVED:
                # PILE COUNTER: the zone's live card count, at the zone
                # CENTER, projected toward the camera (full billboard) and
                # drawn WITHOUT depth test + a high render priority - it
                # stays readable THROUGH the pile meshes whatever their
                # height, like a holographic stack counter
                var counter := Label3D.new()
                counter.text = "0"
                counter.font_size = 96
                counter.pixel_size = 0.0022
                counter.modulate = Color(1.0, 0.93, 0.6, 0.96)
                counter.outline_size = 14
                counter.outline_modulate = Color(0.05, 0.04, 0.0, 0.9)
                counter.billboard = BaseMaterial3D.BILLBOARD_ENABLED
                # DEPTH-TESTED: the badge floats ABOVE the tallest possible
                # pile so the pile meshes below never occlude it (the count
                # reads through the stack from any angle), while the STANDING
                # hand cards do occlude it like any physical object
                counter.no_depth_test = false
                counter.render_priority = 20
                counter.position = Vector3(x, 0.42, z)
                field_root.add_child(counter)
                _pile_badges["%d/%d" % [con, loc]] = counter
                return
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
        area.position = Vector3(x, 0.05, 0.0)
        var shape := CollisionShape3D.new()
        var box := BoxShape3D.new()
        box.size = Vector3(em_size.x + 0.06, 0.12, em_size.y + 0.06)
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
# PHASE CONSOLE (3D billboard buttons between the fields)
# ============================================================

## Builds the floating phase console: six REAL 3D BUTTONS (pill quads
## with Area3D picking) that billboard toward the camera every frame -
## the phase bar is an actual part of the 3D scene now, not a 2D layer.
## Pill order left-to-right: SP DP M1 BP M2 EP (the reference bar).
func _build_phase_console() -> void:
        phase_console = Node3D.new()
        phase_console.name = "PhaseConsole"
        phase_console.position = Vector3(0, PHASE_CONSOLE_Y, 0)
        buttons_root.add_child(phase_console)
        var defs := [
                ["SP", C.PHASE_STANDBY, -1],
                ["DP", C.PHASE_DRAW, -1],
                ["M1", C.PHASE_MAIN1, -1],
                ["BP", C.PHASE_BATTLE, 6],
                ["M2", C.PHASE_MAIN2, 2],
                ["EP", C.PHASE_END, 7],
        ]
        var step := PHASE_BTN_W + PHASE_BTN_GAP
        for i in defs.size():
                var btn := _make_phase_button(str(defs[i][0]), int(defs[i][2]))
                # the console's look_at aims its -Z at the camera, so its
                # LOCAL +X reads as screen-LEFT: negate the offsets to get
                # the reference left-to-right order SP DP M1 BP M2 EP
                btn.position = Vector3(-(float(i) - (defs.size() - 1) * 0.5) * step, 0, 0)
                phase_console.add_child(btn)
                phase_button_nodes[int(defs[i][1])] = btn


## One billboard phase button: quad mesh (pill texture) + Label3D + an
## Area3D collider, all children of one Node3D the console rotates
## toward the camera every frame.
func _make_phase_button(text: String, command: int) -> Node3D:
        var btn := Node3D.new()
        btn.name = "PhaseButton_%s" % text

        var quad := MeshInstance3D.new()
        var plane := PlaneMesh.new()
        plane.size = Vector2(PHASE_BTN_W, PHASE_BTN_H)
        quad.mesh = plane
        # look_at aims the node's -Z at the camera - flip the quad so
        # its front (+Z) faces the viewer
        quad.rotation.y = PI
        var mat := StandardMaterial3D.new()
        mat.albedo_texture = PHASE_BTN_NORMAL
        mat.albedo_color = PHASE_TINT_BASE
        mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
        mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
        mat.cull_mode = BaseMaterial3D.CULL_DISABLED
        quad.material_override = mat
        btn.add_child(quad)

        var label := Label3D.new()
        label.text = text
        label.font_size = 96
        label.pixel_size = 0.0022
        label.modulate = Color(0.97, 0.98, 1.0)
        label.outline_size = 12
        label.outline_modulate = Color(0.06, 0.1, 0.18, 0.9)
        label.no_depth_test = true
        label.render_priority = 6
        label.billboard = BaseMaterial3D.BILLBOARD_DISABLED
        # front of the flipped quad (the node's -Z side)
        label.position = Vector3(0, 0, -0.012)
        label.rotation.y = PI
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
        # of it highlights the pill (the area is a sibling of the quads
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
        if not bool(state_d.get("enabled", false)):
                return
        var quad := btn.get_child(0) as MeshInstance3D
        if quad == null:
                return
        var mat := quad.material_override as StandardMaterial3D
        if mat != null:
                mat.albedo_texture = PHASE_BTN_HOVER if on else PHASE_BTN_NORMAL


func _on_phase_pressed_visual(btn: Node3D) -> void:
        var quad := btn.get_child(0) as MeshInstance3D
        if quad == null:
                return
        var mat := quad.material_override as StandardMaterial3D
        if mat == null:
                return
        mat.albedo_texture = PHASE_BTN_PRESSED
        var tw := create_tween()
        var after := func() -> void:
                var state_d: Dictionary = btn.get_meta("state", {})
                mat.albedo_texture = PHASE_BTN_NORMAL if not bool(state_d.get("hover", false)) \
                                else PHASE_BTN_HOVER
        tw.tween_interval(0.12)
        tw.tween_callback(after)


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
                btn.set_meta("state", state_d)
                var quad := btn.get_child(0) as MeshInstance3D
                var label := btn.get_child(1) as Label3D
                var alpha := 0.92 if is_current else (0.8 if enabled or command < 0 else 0.38)
                var tint := PHASE_TINT_LIT if is_current else PHASE_TINT_BASE
                if quad != null:
                        var mat := quad.material_override as StandardMaterial3D
                        if mat != null:
                                mat.albedo_texture = PHASE_BTN_DISABLED if not enabled and command >= 0 \
                                                else PHASE_BTN_NORMAL
                                mat.albedo_color = Color(tint.r, tint.g, tint.b, alpha)
                var area := btn.get_node_or_null("Area") as Area3D
                if area != null:
                        area.input_ray_pickable = enabled
                if label != null:
                        label.modulate = Color(0.97, 0.98, 1.0, alpha)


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
                                for i in (e["cards"] as Array).size():
                                        var card := _state_card_at(p, C.LOCATION_HAND, state.hand(p).size() - 1 - i)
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


## One paced event: DRAW. Cards deal from the deck pile top into their
## hand slots, staggered one after another (spawn at the deck top - no
## more cards popping straight into the hand).
func animate_draw(e: Dictionary) -> void:
        var p := int(e["player"])
        var hand: Array = state.zones[p][C.LOCATION_HAND]
        var drawn: int = (e["cards"] as Array).size()
        if drawn == 0:
                return
        var params := _hand_params(p, hand.size())
        var cover_rot := DuelCardView.face_down_rotation(PI if p == 1 else 0.0)
        var deck_left: int = (state.zones[p][C.LOCATION_DECK] as Array).size()
        for i in drawn:
                var idx := hand.size() - drawn + i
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
                var s_draw := float(params.get("scale", 1.0))
                view.scale = Vector3(s_draw, s_draw, s_draw)
                var target := _hand_slot(idx, params)
                var target_rot := DuelCardView.hand_rotation_toward(
                                camera.global_position, target, view.face_visible)
                view.animate_deal_from(spawn, cover_rot, target, target_rot, 0.4, i * 0.14)
                view.set_base_y(target.y)
        _mark_pile(p, C.LOCATION_DECK)
        _update_pile_badges()


## One paced event: MOVE. The card's view spawns at the SOURCE slot
## when it had none (deck mills) and arcs to the destination; hand
## destinations fly to the card's hand slot facing the camera.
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
        if card.loc != C.LOCATION_HAND:
                view.scale = Vector3.ONE
        var target: Vector3
        var target_rot: Vector3 = view.rotation
        if card.loc == C.LOCATION_HAND:
                var params := _hand_params(card.con, (state.zones[card.con][C.LOCATION_HAND] as Array).size())
                target = _hand_slot(card.seq, params)
                var s_move := float(params.get("scale", 1.0))
                view.scale = Vector3(s_move, s_move, s_move)
                target_rot = DuelCardView.hand_rotation_toward(
                                camera.global_position, target, view.face_visible)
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
                view.face_visible = _face_visible(card, loc)
                view.refresh_face()
                view.apply_pose()
                var target := _stack_position(p, loc, i, is_fixed)
                var anim_kind: Variant = animating.get(card, null)
                if anim_kind == "arc":
                        view.animate_arc_to(target, view.rotation, 0.4)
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
## field cards follow their face-up / face-down position flag.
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
        return card.visible_to(perspective, state.reveal_all)


## Per-card interactivity: preview only for cards the local player may
## see (hidden hands / set cards / buried piles stay private).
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
                view.preview_ok = _face_visible(card, card.loc)
                if card.loc == C.LOCATION_HAND:
                        var may_use := _face_visible(card, card.loc)
                        view.hoverable = may_use
                        view.clickable = may_use
                else:
                        view.hoverable = true
                        view.clickable = true
        else:
                view.preview_ok = false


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
## The texture pops in through on_small_thumbnail_loaded when ready.
func _ensure_face(view: DuelCardView) -> void:
        if view.code == 0:
                return
        if view.face_texture != null:
                return
        if _face_requested.has(view.code):
                return
        _face_requested[view.code] = true
        var tex := CardThumbnailLoader.get_texture_small(view.code)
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
func _stack_position(p: int, loc: int, seq: int, is_fixed: bool) -> Vector3:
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
                                # field zone (seq 5) + pendulum zones (seq 6/7): the
                                # corner-column positions (field at the monster row
                                # depth, pendulums at the spell row depth between the
                                # piles); in LINK formats the pendulum slots live on
                                # the OUTER spell/trap tiles instead
                                var shared_pz := bool(state.layout.get("pendulum_shared", false))
                                var sx: float
                                var sz: float
                                match seq:
                                        5:
                                                sx = -COL_EDGE
                                                sz = ROW_MZONE
                                        6:
                                                sx = _grid_x(0, int(state.layout["spell_zones"])) if shared_pz else -COL_EDGE
                                                sz = ROW_SZONE
                                        7:
                                                sx = _grid_x(int(state.layout["spell_zones"]) - 1,
                                                                int(state.layout["spell_zones"])) if shared_pz else COL_EDGE
                                                sz = ROW_SZONE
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


# ============================================================
# HAND LAYOUT (dynamic separation, central alignment)
# ============================================================

## Hand layout parameters (HBox-of-controls behavior): preferred
## separation (the MAX separation) kept until the visible width runs
## out, then the row compresses (below zero = overlap) - in REAL TIME
## while the splitter slides. The budget is measured at the REFERENCE
## camera distance and every slot is scaled by the LIVE
## distance / reference ratio, so the hand row keeps a FIXED PROJECTED
## size whatever the camera fit is doing (the field shrinks on a tight
## pane - the hand does not).
func _hand_params(p: int, n: int) -> Dictionary:
        var aspect := 1.78
        var vp := get_viewport()
        if vp != null and camera != null:
                var vis_size := vp.get_visible_rect().size
                if vis_size.x > 1.0 and vis_size.y > 0.0:
                        aspect = vis_size.x / vis_size.y
        var hfov_half := atan(tan(deg_to_rad(CAM_FOV) * 0.5) * aspect)
        var world_width := 2.0 * HAND_REF_DIST * tan(hfov_half)
        var card_w := DuelCardView.CARD_W
        var preferred := card_w + HAND_PREFERRED_GAP
        var span_budget := world_width * HAND_MAX_SPAN
        var sep := preferred
        if n > 1:
                var needed := n * card_w + (n - 1) * HAND_PREFERRED_GAP
                if needed > span_budget:
                        # compress: separation may go negative (overlap)
                        sep = (span_budget - n * card_w) / maxf(1.0, n - 1.0)
                        sep = maxf(sep, -card_w * 0.86)
        var total := card_w * n + sep * (n - 1)
        return {
                "start_x": -total * 0.5 + card_w * 0.5, "sep": sep,
                "z": HAND_Z * (1.0 if p == 0 else -1.0),
                "y": HAND_Y,
                "scale": _hand_scale(p),
        }


## Live scale of one hand's row: the camera-space DEPTH of the row's
## center over the reference distance - applied to card sizes AND slot
## spacing alike, the hand's PROJECTED size stays fixed while the
## splitter moves the camera fit. (Depth, not euclidean distance: the
## camera is pitched ~53 degrees down, and the view width at a point
## grows with its camera-space depth - using the euclidean distance
## over-scaled the row until its outer cards fell off-screen.)
func _hand_scale(p: int) -> float:
        if camera == null:
                return 1.0
        var center := Vector3(0.0, HAND_Y, HAND_Z * (1.0 if p == 0 else -1.0))
        var depth := -camera.to_local(center).z
        if depth <= 0.05:
                return 1.0
        return clampf(depth / HAND_REF_DIST, 0.55, 2.2)


func _hand_slot(i: int, params: Dictionary) -> Vector3:
        var s := float(params.get("scale", 1.0))
        return Vector3(
                        (float(params["start_x"]) + i * (DuelCardView.CARD_W + float(params["sep"]))) * s,
                        float(params["y"]), float(params["z"]))


## Lays out both hands (the _process loop re-projects them toward the
## camera every frame - see billboard_toward - and re-applies the
## projected-size scale whenever the camera distance drifts).
func _layout_hands(instant := true) -> void:
        for p in 2:
                var hand: Array = state.zones[p][C.LOCATION_HAND]
                var n := hand.size()
                if n == 0:
                        continue
                var params := _hand_params(p, n)
                var s := float(params.get("scale", 1.0))
                _hand_scale_applied[p] = s
                for i in n:
                        var card = hand[i]
                        if card == null:
                                continue
                        var view := _ensure_view(card)
                        view.con = p
                        view.loc = C.LOCATION_HAND
                        view.seq = i
                        view.pos_flag = card.pos
                        view.face_visible = _face_visible(card, C.LOCATION_HAND)
                        view.refresh_face()
                        view.apply_pose()
                        # fixed PROJECTED size: the card scales with the
                        # camera distance (the row center stays put)
                        view.scale = Vector3(s, s, s)
                        var target := _hand_slot(i, params)
                        if instant or view.position.distance_to(target) > 0.001:
                                view.animate_to(target, view.rotation, 0.0 if instant else 0.22, instant)
                        view.set_base_y(target.y)
                        _update_view_flags(card, view)


func _layout_all(instant := true) -> void:
        _sync_board({})
        _layout_hands(instant)
        _fit_camera()


# ============================================================
# CAMERA FIT + PERSPECTIVE (self mode view switching)
# ============================================================

## The camera state for the current perspective: position + look target.
## The view matches the reference project's camera (fov 45, ~53 degrees
## down, look target biased toward the near player). Perspective 0 sits
## on +Z (team 0 near), perspective 1 on -Z.
func _camera_state() -> Dictionary:
        var z_sign := 1.0 if perspective == 0 else -1.0
        var look := Vector3(0, 0, CAM_LOOK_Z * z_sign)
        var pitch := deg_to_rad(CAM_PITCH_DEG)
        var dir := Vector3(0, sin(pitch), cos(pitch) * z_sign).normalized()
        var aspect := _last_aspect if _last_aspect > 0.0 else 1.78
        var vfov_half := deg_to_rad(CAM_FOV) * 0.5
        var hfov_half := atan(tan(vfov_half) * aspect)
        # start from the width fit, then grow until every guard point fits
        var dist := FIELD_HALF_W / tan(hfov_half) if hfov_half > 0.001 else 12.0
        dist = maxf(dist, 8.0)
        dist = _fit_distance(look, dir, dist, aspect, vfov_half)
        return {"position": look + dir * dist, "look": look, "dist": dist}


## Grows the camera distance until every guard point (far field edge,
## both pile rows, the near hand) stays inside the frustum - the whole
## field is ALWAYS in view, whatever the pane aspect is.
func _fit_distance(look: Vector3, dir: Vector3, start_dist: float,
                aspect: float, vfov_half: float) -> float:
        var z_sign := 1.0 if perspective == 0 else -1.0
        var hand_half := 5.5  # half-width of a full hand row at the live scale
        var guards: Array[Vector3] = [
                Vector3(0, 0, -(FIELD_HALF_D + 0.3) * z_sign),
                Vector3(FIELD_HALF_W, 0.1, -ROW_SZONE * z_sign),
                Vector3(-FIELD_HALF_W, 0.1, -ROW_SZONE * z_sign),
                Vector3(FIELD_HALF_W, 0.1, ROW_SZONE * z_sign),
                Vector3(-FIELD_HALF_W, 0.1, ROW_SZONE * z_sign),
                # the BACK corner piles (deck / extra deck behind the row)
                Vector3(COL_EDGE + 0.38, 0.1, -ROW_BACK * z_sign),
                Vector3(-COL_EDGE - 0.38, 0.1, -ROW_BACK * z_sign),
                Vector3(COL_EDGE + 0.38, 0.1, ROW_BACK * z_sign),
                Vector3(-COL_EDGE - 0.38, 0.1, ROW_BACK * z_sign),
                # the near hand (top edge with the projected-size scale)
                Vector3(hand_half, HAND_Y + 1.05, HAND_Z * z_sign),
                Vector3(-hand_half, HAND_Y + 1.05, HAND_Z * z_sign),
                # ... and its BOTTOM edge with a margin (the card origins
                # project lower than the tops - without this guard the hand
                # hung off the bottom of the pane)
                Vector3(hand_half, -0.95, HAND_Z * z_sign),
                Vector3(-hand_half, -0.95, HAND_Z * z_sign),
                # the FAR hand stands up as well (shared recline): keep its
                # top edge inside the view too
                Vector3(hand_half, HAND_Y + 1.05, -HAND_Z * z_sign),
                Vector3(-hand_half, HAND_Y + 1.05, -HAND_Z * z_sign),
        ]
        var dist := start_dist
        for _i in 220:
                var cam_pos := look + dir * dist
                var xf := Transform3D(Basis.looking_at(-dir, Vector3.UP), cam_pos)
                var inv := xf.affine_inverse()
                var fits := true
                for g: Vector3 in guards:
                        var local: Vector3 = inv * g
                        var depth: float = -local.z
                        if depth <= 0.05:
                                fits = false
                                break
                        var ndc_x: float = local.x / (depth * tan(vfov_half) * aspect)
                        var ndc_y: float = local.y / (depth * tan(vfov_half))
                        if absf(ndc_x) > 0.97 or absf(ndc_y) > 0.97:
                                fits = false
                                break
                if fits:
                        break
                dist += 0.15
        return dist


## Fits the camera so the whole field (incl. the near hand) stays
## visible; a narrower pane pushes the camera back.
func _fit_camera() -> void:
        var vp := get_viewport()
        if vp == null or camera == null:
                return
        var vis := vp.get_visible_rect().size
        if vis.x <= 1.0 or vis.y <= 1.0:
                return
        _last_aspect = vis.x / vis.y
        var cam := _camera_state()
        camera.position = cam["position"] as Vector3
        camera.look_at(cam["look"] as Vector3, Vector3.UP)


## SELF MODE: swings the view around so the given team's field ends up
## at the near side - an orbit tween (the camera lifts mid-swing), so
## the switch reads as one deliberate move, not a teleport.
func set_perspective(p: int, animate := true) -> void:
        p = clampi(p, 0, 1)
        if p == perspective:
                return
        perspective = p
        _layout_hands(false)
        if camera == null:
                return
        var cam := _camera_state()
        if not animate:
                camera.position = cam["position"] as Vector3
                camera.look_at(cam["look"] as Vector3, Vector3.UP)
                return
        var start_pos := camera.position
        var start_basis := camera.global_transform.basis.orthonormalized()
        # compute the end rotation without disturbing the live camera:
        # park the end pose, read it off, then restore the start pose
        var saved := camera.transform
        camera.position = cam["position"] as Vector3
        camera.look_at(cam["look"] as Vector3, Vector3.UP)
        var end_basis := camera.global_transform.basis.orthonormalized()
        var end_pos: Vector3 = camera.position
        camera.transform = saved
        var lift := float(cam["dist"]) * 0.22
        var update := func(w: float) -> void:
                var pos := start_pos.lerp(end_pos, w)
                pos.y += sin(w * PI) * lift
                camera.position = pos
                var xf := camera.transform
                xf.basis = start_basis.slerp(end_basis, w)
                camera.transform = xf
        var tw := create_tween()
        tw.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN_OUT)
        tw.tween_method(update, 0.0, 1.0, 0.6)


# ============================================================
# SELECTION MODES
# ============================================================

## SELECT_CARD style: highlight exactly the given cards (refs are
## {con, loc, seq} dictionaries).
func set_selectable_cards(refs: Array) -> void:
        clear_selection()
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
        _set_hand_picking(false)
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
                        (_views[card] as DuelCardView).selectable = false
        _selectable_keys.clear()
        _zone_selection_flag = 0
        _zone_selection_count = 0
        for key in _zone_tiles:
                var tile: Dictionary = _zone_tiles[key]
                _highlight_tile(tile, false)
                tile["selectable"] = false
        _set_hand_picking(true)


## While a ZONE selection is active the hand cards stop picking: the
## standing hand sits between the camera and the near rows, and a pick
## ray that clips a hand card never reaches the zone tile (the click
## then does nothing at all - the "zone select freezes the duel" bug).
func _set_hand_picking(enabled: bool) -> void:
        for p in 2:
                for card in state.zones[p][C.LOCATION_HAND]:
                        if card == null:
                                continue
                        var view: DuelCardView = _views.get(card, null)
                        if view != null and view.loc == C.LOCATION_HAND:
                                var may := enabled and _face_visible(card, C.LOCATION_HAND)
                                view.hoverable = may
                                view.clickable = may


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


## Every frame: hand cards re-project toward the camera (billboard
## style, the old game's 2D-hand look), the hand rows re-apply the
## FIXED-PROJECTED-SIZE scale whenever the camera distance drifts
## (splitter drags, perspective swings), the 3D phase console faces
## the camera, and the reveal overlay stays anchored in the CENTER of
## the view.
func _process(_delta: float) -> void:
        if camera == null or state == null:
                return
        var cam_pos := camera.global_position
        # ONE shared recline for BOTH hands (taken from the row on the
        # perspective side): the far hand used to derive its pitch from
        # its own, much steeper camera angle and ended up almost lying
        # flat - with the shared angle it stands like the near hand
        var near_center := Vector3(0.0, HAND_Y, HAND_Z * (1.0 if perspective == 0 else -1.0))
        var to_cam := cam_pos - near_center
        var shared_pitch := -0.42
        if to_cam.length_squared() > 0.0001:
                shared_pitch = clampf(-asin(clampf(to_cam.normalized().y, -1.0, 1.0)), -0.85, -0.35)
        for p in 2:
                # every card of a hand shares ONE rotation (computed from the
                # row's CENTER, not each card's own position): one uniform row
                # on one line - no per-card splay - exactly like the reference
                var center := Vector3(0.0, HAND_Y, HAND_Z * (1.0 if p == 0 else -1.0))
                # fixed projected size: while the camera distance changes
                # (pane resize / perspective swing) the row scales live
                var s := _hand_scale(p)
                if absf(s - float(_hand_scale_applied[p])) > 0.006:
                        _hand_scale_applied[p] = s
                        var params := _hand_params(p, (state.zones[p][C.LOCATION_HAND] as Array).size())
                        var i2 := 0
                        for card in state.zones[p][C.LOCATION_HAND]:
                                if card == null:
                                        i2 += 1
                                        continue
                                var hv: DuelCardView = _views.get(card, null)
                                if hv != null and hv.loc == C.LOCATION_HAND:
                                        hv.scale = Vector3(s, s, s)
                                        if not hv.is_animating():
                                                hv.position = _hand_slot(i2, params)
                                i2 += 1
                for card in state.zones[p][C.LOCATION_HAND]:
                        if card == null:
                                continue
                        var view: DuelCardView = _views.get(card, null)
                        if view != null and view.loc == C.LOCATION_HAND:
                                view.billboard_toward(cam_pos, center, shared_pitch)
        # the phase console is a real 3D billboard: it faces the camera
        # from either side (self mode swings the view every turn)
        if phase_console != null and is_instance_valid(phase_console):
                phase_console.look_at(cam_pos, Vector3.UP)
        # keep the reveal overlay in front of the camera (it follows
        # every camera fit change)
        if reveal_anchor != null and camera != null:
                var forward := -camera.global_transform.basis.z
                reveal_anchor.global_position = camera.global_position + forward * 3.4
                reveal_anchor.look_at(camera.global_position, Vector3.UP)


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
