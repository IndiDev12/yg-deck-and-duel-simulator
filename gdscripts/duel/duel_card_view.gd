# duel_card_view.gd
# The 3D representation of one duel card: a thin body + textured front
# and back quads, built from the SAME texture sources as the deck editor
# (CardThumbnailLoader card art + the themed card cover).
#
# The faces use Godot's built-in QuadMesh primitives (guaranteed
# winding + UVs) with CULL_DISABLED materials - the card art can never
# be lost to a winding/culling edge case, whichever side you look from.
# All materials are UNSHADED (direct albedo texture, no lighting) so
# the art shows at full brightness exactly like the 2D editor.
#
# Pose rules (the field is a real pre-Pendulum table):
#   - face-up cards lie with the ART facing up (front normal -> up);
#     defense positions rotate them 90 degrees in the table plane
#   - face-down cards (set cards, deck / extra piles) lie with the
#     COVER facing up - the card back texture, never the dark body
#     (the old pose only rolled the card around its own normal, which
#     left the cover pointing at the table and the dark body up)
#   - grave / banished piles are public: always art-up
#   - hand cards stand upright and FACE THE CAMERA: the view calls
#     billboard_toward() every frame; hidden hands show the cover
#
# Interactivity: `hoverable` / `clickable` gate the Area3D picking -
# buried pile cards (anything but the top card of a pile) are fully
# passive so only the top card of every pile reacts.
#
# Animation contract (project spec "Duel 3D cards"): every card owns ONE
# tween slot; a new animation cleanly replaces the running one, so card
# animations can never conflict with each other, and board relayouts can
# snap instantly (splitter drags) with `instant`.
class_name DuelCardView
extends Node3D

# NOTE: a global class name can't be used as a const VALUE in Godot's
# analyzer ("isn't a constant expression"), so the constants module is
# aliased through preload() - the canonical pattern.
const C := preload("res://gdscripts/duel/DuelConstants.gd")

## Real-world card size ratio (59x86mm) in scene units.
const CARD_W := 0.63
const CARD_H := 0.91
const CARD_T := 0.014

## Lift applied while hovered / focused.
const HOVER_LIFT := 0.09
const FOCUS_LIFT := 0.16

var code: int = 0
var con: int = 0
var loc: int = C.LOCATION_DECK
var seq: int = 0
var pos_flag: int = C.POS_FACEDOWN_DEFENSE
var face_visible := false
var selectable := false:
        set(value):
                selectable = value
                _update_highlight()

## Reacts to hover (lift + preview signal). Buried pile cards are not
## hoverable - only the top card of every pile is.
var hoverable := true:
        set(value):
                if hoverable == value:
                        return
                hoverable = value
                _apply_pickable()
## Reacts to clicks. Same rule: buried pile cards are not clickable.
var clickable := true:
        set(value):
                if clickable == value:
                        return
                clickable = value
                _apply_pickable()

## True when the local player may peek at this card's face (hover
## preview / action panel). Set by the owning view; hidden cards and
## buried pile cards are not previewable.
var preview_ok := false

signal clicked(card: DuelCardView)
signal hovered(card: DuelCardView, on: bool)

var _body: MeshInstance3D
var _front: MeshInstance3D
var _back: MeshInstance3D
var _glow: MeshInstance3D
var _area: Area3D
## The visible card body (body + faces + glow). The hover / focus lift
## moves THIS node only - the picking Area3D stays a direct child of the
## card root and never moves, so physics picking keeps the hover alive.
var _visual: Node3D
var _tween: Tween = null
var _focused := false
var _hovered := false
var _base_y := 0.0
var _select_pulse: Tween = null
## True when the current pose shows the art quad (face-up board card /
## grave pile / visible hand). Deck + extra piles always show the cover.
var _front_up := false

## Cover texture (theme aware); set by the view on creation.
var cover_texture: Texture2D = null
## The card art. Lazily assigned: deck / hidden cards stay cover-only
## until the duel actually reveals them (resource management rule).
var face_texture: Texture2D = null


func _init(card_code: int, cover: Texture2D, face: Texture2D = null) -> void:
        code = card_code
        cover_texture = cover
        face_texture = face


## Assigns the (downscaled, 3D-sized) card art once it finished loading.
func set_face_texture(texture: Texture2D) -> void:
        if texture == null or texture == face_texture:
                return
        face_texture = texture
        refresh_face()


func _ready() -> void:
        _build_meshes()
        _build_collision()
        apply_pose()


# ============================================================
# CONSTRUCTION
# ============================================================

## Upright quad in the XY plane. normal_dir +1 faces +Z (front),
## -1 faces -Z (back). UV origin top-left. Kept for the reveal overlay
## (DuelRevealOverlay) and any custom quad need.
static func make_quad(w: float, h: float, normal_dir: int) -> ArrayMesh:
        var st := SurfaceTool.new()
        st.begin(Mesh.PRIMITIVE_TRIANGLES)
        var nrm := Vector3(0, 0, normal_dir)
        # corner positions + uvs (TL, TR, BR, BL)
        var px := [Vector2(-w, h), Vector2(w, h), Vector2(w, -h), Vector2(-w, -h)]
        var uv := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
        var idx := [2, 1, 0, 2, 0, 3] if normal_dir > 0 else [2, 0, 1, 2, 3, 0]
        for i in idx:
                st.set_normal(nrm)
                st.set_uv(uv[i])
                st.add_vertex(Vector3(px[i].x, px[i].y, 0))
        st.generate_tangents()
        return st.commit()


func _build_meshes() -> void:
        var face_w := CARD_W - 0.003
        var face_h := CARD_H - 0.003
        _visual = Node3D.new()
        _visual.name = "Visual"
        add_child(_visual)

        # body: dark edge slab (thick enough to read as a card, not a
        # paper) - UNSHADED so the scene needs no lights
        _body = MeshInstance3D.new()
        _body.name = "Body"
        var body_mesh := BoxMesh.new()
        body_mesh.size = Vector3(CARD_W, CARD_H, CARD_T)
        _body.mesh = body_mesh
        var body_mat := StandardMaterial3D.new()
        body_mat.albedo_color = Color(0.075, 0.075, 0.085)
        body_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
        _body.material_override = body_mat
        _visual.add_child(_body)

        # front face (+Z): the card art - a plain QuadMesh primitive
        _front = MeshInstance3D.new()
        _front.name = "Front"
        var front_mesh := QuadMesh.new()
        front_mesh.size = Vector2(face_w, face_h)
        _front.mesh = front_mesh
        _front.position = Vector3(0, 0, CARD_T * 0.5 + 0.001)
        _front.material_override = _make_face_mat(face_texture)
        _visual.add_child(_front)

        # back face (-Z): the themed cover - same primitive, turned
        # around (its +Z faces the back)
        _back = MeshInstance3D.new()
        _back.name = "Back"
        var back_mesh := QuadMesh.new()
        back_mesh.size = Vector2(face_w, face_h)
        _back.mesh = back_mesh
        _back.position = Vector3(0, 0, -CARD_T * 0.5 - 0.001)
        _back.rotation.y = PI
        _back.material_override = _make_face_mat(cover_texture)
        _visual.add_child(_back)

        # selection glow: slightly larger quad just above the front face;
        # unshaded, depth-test off -> always readable selection aura
        _glow = MeshInstance3D.new()
        _glow.name = "Glow"
        _glow.mesh = make_quad(CARD_W * 0.5 + 0.05, CARD_H * 0.5 + 0.05, 1)
        _glow.position = Vector3(0, 0, CARD_T * 0.5 + 0.004)
        var glow_mat := StandardMaterial3D.new()
        glow_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
        glow_mat.albedo_color = Color(1.0, 0.85, 0.25, 0.0)
        glow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
        glow_mat.no_depth_test = true
        glow_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
        _glow.material_override = glow_mat
        _visual.add_child(_glow)


func _make_face_mat(texture: Texture2D) -> StandardMaterial3D:
        var mat := StandardMaterial3D.new()
        mat.albedo_texture = texture
        mat.albedo_color = Color.WHITE
        mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
        mat.cull_mode = BaseMaterial3D.CULL_DISABLED
        mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
        if texture == null:
                mat.albedo_color = Color(0.55, 0.55, 0.5)
        return mat


func _build_collision() -> void:
        _area = Area3D.new()
        var shape := CollisionShape3D.new()
        var box := BoxShape3D.new()
        box.size = Vector3(CARD_W * 1.05, CARD_H * 1.05, CARD_T + 0.12)
        shape.shape = box
        _area.add_child(shape)
        add_child(_area)
        _area.input_event.connect(_on_area_input)
        _area.mouse_entered.connect(func(): _emit_hovered(true))
        _area.mouse_exited.connect(func(): _emit_hovered(false))


## Hand cards STAND between the camera and the near field rows - a
## full-height collider formed a wall that swallowed mouse rays aimed
## at the spell/trap row and the piles ("the zone click does nothing").
## In the hand the collider covers only the LOWER part of the card
## (where a held card is naturally clicked); everywhere else the full
## card stays clickable. The SHAPE is resized (never the Area3D scale -
## the physics engine does not support non-uniform node scaling).
func set_hand_collider(hand: bool) -> void:
        if _area == null or _area.get_child_count() == 0:
                return
        var box := (_area.get_child(0) as CollisionShape3D).shape as BoxShape3D
        if box == null:
                return
        if hand:
                box.size = Vector3(CARD_W * 1.05, CARD_H * 0.58, CARD_T + 0.12)
                _area.position = Vector3(0.0, -CARD_H * 0.21, 0.0)
        else:
                box.size = Vector3(CARD_W * 1.05, CARD_H * 1.05, CARD_T + 0.12)
                _area.position = Vector3.ZERO


## The Area3D is pickable only while the card may react to the pointer;
## buried pile cards turn picking off so the pile's TOP card owns it.
func _apply_pickable() -> void:
        if _area == null:
                return
        _area.input_ray_pickable = hoverable or clickable
        if not hoverable and _hovered:
                _emit_hovered(false)


func _emit_hovered(on: bool) -> void:
        if on and not hoverable:
                return
        _hovered = on and hoverable
        hovered.emit(self, on and hoverable)


func _on_area_input(_camera: Camera3D, event: InputEvent, _pos: Vector3, _normal: Vector3, _shape: int) -> void:
        if not clickable:
                return
        if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
                clicked.emit(self)


# ============================================================
# POSE
# ============================================================

## Flat, ART up: front normal (+Z) points at the sky. `yaw` spins the
## card in the table plane (reading orientation + defense rotation).
static func face_up_rotation(yaw: float) -> Vector3:
        return Vector3(-PI / 2.0, yaw, 0.0)


## Flat, COVER up: back normal (-Z) points at the sky. Used by set
## cards and the deck / extra piles - the card back is the only thing
## the table ever sees. (The old pose rolled the card PI around its
## own normal, which leaves the cover pointing DOWN - the piles read
## as dark slabs from above.)
static func face_down_rotation(yaw: float) -> Vector3:
        return Vector3(PI / 2.0, yaw, 0.0)


## Field orientation from the card's state. Face-up cards show the art,
## face-down cards show the cover, defense rotates 90 degrees, and each
## player's cards read from their own side of the table.
static func board_rotation(pos_flag: int, visible: bool, owner_con: int) -> Vector3:
        var yaw := PI if owner_con == 1 else 0.0
        if not visible or (pos_flag & C.POS_FACEUP) == 0:
                if (pos_flag & C.POS_DEFENSE) != 0:
                        yaw += PI / 2.0
                return face_down_rotation(yaw)
        if (pos_flag & C.POS_DEFENSE) != 0:
                yaw += PI / 2.0
        return face_up_rotation(yaw)


## Hand pose without a camera reference (fallback / tween start).
static func hand_rotation(visible: bool) -> Vector3:
        return Vector3(-0.35, 0.0 if visible else PI, 0.0)


## Hand pose: standing, leaning back a touch, FRONT toward the camera
## when the face is visible - the cover toward the camera otherwise.
static func hand_rotation_toward(cam_global: Vector3, card_global: Vector3, visible: bool) -> Vector3:
        var to_cam := cam_global - card_global
        to_cam.y = 0.0
        if to_cam.length_squared() < 0.0001:
                to_cam = Vector3(0.0, 0.0, 1.0)
        var yaw := atan2(to_cam.x, to_cam.z)
        if not visible:
                yaw += PI
        return Vector3(-0.42, yaw, 0.0)


## Pile pose (grave / removed): flat, art up toward its owner.
static func pile_rotation(owner_con: int) -> Vector3:
        return face_up_rotation(PI if owner_con == 1 else 0.0)


## Stack pose (deck / extra): flat, cover up - the piles are hidden
## information even for their owner.
static func stack_rotation() -> Vector3:
        return face_down_rotation(PI)


func apply_pose() -> void:
        match loc:
                C.LOCATION_HAND:
                        rotation = hand_rotation(face_visible)
                        _front_up = face_visible
                C.LOCATION_MZONE, C.LOCATION_SZONE:
                        rotation = board_rotation(pos_flag, face_visible, con)
                        _front_up = face_visible and (pos_flag & C.POS_FACEUP) != 0
                C.LOCATION_DECK, C.LOCATION_EXTRA:
                        # hidden information: always cover up, art never up
                        rotation = stack_rotation()
                        _front_up = false
                _:
                        # grave / banished: public piles, always art up
                        rotation = pile_rotation(con)
                        _front_up = true
        refresh_face()


## Billboard projection toward the camera (the "2D hand" look of the
## old game, in pure 3D): yaw fully around so the card face points at
## the view, pitch softened so the hand still reads as held cards.
## `origin` (optional): compute the yaw from a SHARED point instead of
## the card's own position - every card of the hand then gets the EXACT
## SAME rotation (one uniform row, no per-card splay). `pitch_override`
## (optional): a shared recline angle - BOTH hands use the near row's
## angle, so the opponent's hand stands up like the player's instead of
## lying almost flat (the far row's raw camera angle is much steeper).
func billboard_toward(cam_pos: Vector3, origin := Vector3.INF, pitch_override := INF) -> void:
        if loc != C.LOCATION_HAND:
                return
        if origin == Vector3.INF:
                origin = global_position
        var d := cam_pos - origin
        if d.length_squared() < 0.0001:
                return
        d = d.normalized()
        var yaw := atan2(d.x, d.z)
        if not face_visible:
                # face-down hand: show the COVER (back quad) to the camera
                yaw += PI
        # recline between ~20 and ~49 degrees: the face projects toward
        # the view like a billboard while still reading as a held hand
        var pitch := pitch_override if pitch_override != INF \
                        else clampf(-asin(clampf(d.y, -1.0, 1.0)), -0.85, -0.35)
        rotation = Vector3(pitch, yaw, 0.0)


## Updates textures + quad visibility after pose / visibility changed.
func refresh_face() -> void:
        if _front == null:
                return
        var mat := _front.material_override as StandardMaterial3D
        if mat == null:
                return
        if _front_up:
                if face_texture != null:
                        mat.albedo_texture = face_texture
                        mat.albedo_color = Color.WHITE
        _front.visible = _front_up


# ============================================================
# ANIMATION (single slot per card - ordered, conflict free)
# ============================================================

## Animates to a target transform; replaces any running animation so a
## card's animations never conflict (project spec). `instant` snaps
## (realtime relayouts like splitter drags).
func animate_to(target_pos: Vector3, target_rot: Vector3, duration := 0.28, instant := false) -> void:
        if instant:
                if _tween != null and _tween.is_valid():
                        _tween.kill()
                position = target_pos
                rotation = target_rot
                return
        _start_move_tween(target_pos, target_rot, duration, 0.0)


func animate_arc_to(target_pos: Vector3, target_rot: Vector3, duration := 0.45) -> void:
        _start_move_tween(target_pos, target_rot, duration, 0.8)


## Draw-style deal: from `spawn_pos` to the target with a delay
## (staggered per card) - the movement starts after the delay.
func animate_deal_from(spawn_pos: Vector3, spawn_rot: Vector3, target_pos: Vector3,
                target_rot: Vector3, duration := 0.42, delay := 0.0) -> void:
        if _tween != null and _tween.is_valid():
                _tween.kill()
        position = spawn_pos
        rotation = spawn_rot
        _base_y = target_pos.y
        _start_move_tween(target_pos, target_rot, duration, 0.55, delay)


func _start_move_tween(target_pos: Vector3, target_rot: Vector3, duration: float,
                arc_height: float, delay := 0.0) -> void:
        if _tween != null and _tween.is_valid():
                _tween.kill()
        var start_pos := position
        var start_rot := rotation
        var mid := start_pos.lerp(target_pos, 0.5) + Vector3(0, arc_height, 0)
        # shortest-path rotation
        var start_q := Quaternion.from_euler(start_rot)
        var end_q := Quaternion.from_euler(target_rot)
        _tween = create_tween()
        if delay > 0.0:
                _tween.tween_interval(delay)
        _tween.set_trans(Tween.TRANS_CUBIC)
        _tween.set_ease(Tween.EASE_OUT)
        # quadratic bezier for the arc, slerp for the rotation. The lambda
        # is assigned to a variable first: passing it inline with trailing
        # call arguments is a documented parser pitfall.
        var step := func(t: float) -> void:
                var a := start_pos.lerp(mid, t)
                var b := mid.lerp(target_pos, t)
                position = a.lerp(b, t)
                var q := start_q.slerp(end_q, t)
                rotation = q.get_euler()
        _tween.tween_method(step, 0.0, 1.0, duration)
        _tween.finished.connect(func() -> void:
                position = target_pos
                rotation = target_rot
        )


func set_hover(on: bool) -> void:
        _hovered = on
        _apply_lift()


func set_focus(on: bool) -> void:
        _focused = on
        _apply_lift()


func _apply_lift() -> void:
        var lift := 0.0
        if _focused:
                lift = FOCUS_LIFT
        elif _hovered:
                lift = HOVER_LIFT
        # write transforms ONLY on an actual change: re-writing the same
        # position still fires a transform notification, the Area3D
        # re-syncs and Godot's physics picking drops the hover (the
        # enter -> exit flicker that killed the hover preview)
        if _tween == null or not _tween.is_valid():
                if not is_equal_approx(position.y, _base_y):
                        position.y = _base_y
        # the LIFT moves the visible card body ONLY - never the picking
        # collider: moving the Area3D while the pointer rests on it makes
        # Godot's physics picking drop the hover (enter -> exit flicker,
        # and the preview never stayed up)
        if _visual != null and not is_equal_approx(_visual.position.y, lift):
                _visual.position.y = lift


## Registers the resting height of the card (set by the layout).
func set_base_y(y: float) -> void:
        _base_y = y
        _apply_lift()


func is_animating() -> bool:
        return _tween != null and _tween.is_valid()


# ============================================================
# HIGHLIGHT
# ============================================================

func _update_highlight() -> void:
        var mat := _glow.material_override as StandardMaterial3D
        if _select_pulse != null and _select_pulse.is_valid():
                _select_pulse.kill()
        if selectable:
                mat.albedo_color = Color(1.0, 0.85, 0.25, 0.45)
                _select_pulse = create_tween().set_loops()
                _select_pulse.tween_property(mat, "albedo_color:a", 0.15, 0.45).set_trans(Tween.TRANS_SINE)
                _select_pulse.tween_property(mat, "albedo_color:a", 0.55, 0.45).set_trans(Tween.TRANS_SINE)
        else:
                mat.albedo_color = Color(1.0, 1.0, 1.0, 0.0)


## One-shot color flash (used by VFX hooks).
func flash(color: Color) -> void:
        var mat := _glow.material_override as StandardMaterial3D
        if _select_pulse != null and _select_pulse.is_valid():
                _select_pulse.kill()
        mat.albedo_color = Color(color.r, color.g, color.b, 0.8)
        var tw := create_tween()
        tw.tween_property(mat, "albedo_color:a", 0.0, 0.5).set_trans(Tween.TRANS_QUAD)
        tw.tween_callback(func():
                if selectable:
                        _update_highlight()
        )


## Brief pile wiggle (deck shuffle feedback): rotates the card around
## its up axis and back. Never interrupts a real movement animation.
func play_wiggle(strength := 0.35, duration := 0.5) -> void:
        if _tween != null and _tween.is_valid():
                return
        var tw := create_tween().set_loops(2)
        tw.tween_property(self, "rotation:y", rotation.y + strength, duration * 0.25) \
                        .set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
        tw.tween_property(self, "rotation:y", rotation.y - strength * 0.6, duration * 0.25) \
                        .set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
        tw.tween_property(self, "rotation:y", rotation.y, duration * 0.25) \
                        .set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
