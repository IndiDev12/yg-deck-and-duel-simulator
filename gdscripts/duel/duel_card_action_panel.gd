# duel_card_action_panel.gd
# The TAG FORCE / reference-project "hover_on" style card action panel:
# clicking a 3D card opens a compact panel AT THE CARD's projected
# position - a row of ACTION ICON BUTTONS (normal summon, special
# summon, activate, set, defense set, attack, view - the reference
# project's hover_on/options TextureButtons) above the card's framed
# image. Only the actions the engine currently allows are offered;
# "View" is always available for visible cards.
class_name DuelCardActionPanel
extends PanelContainer

signal action_chosen(action_id: String, card: DuelCardView)
signal dismissed

const ICON_SIZE := 42
const ART_W := 92
const ART_H := 134
const FRAME_W := 100
const FRAME_H := 143

const ICONS := {
        "summon": preload("res://assets/themes/default/textures/duel_vfx/s.png"),
        "summon_hover": preload("res://assets/themes/default/textures/duel_vfx/s_hover.png"),
        "summon_pressed": preload("res://assets/themes/default/textures/duel_vfx/s_pressed.png"),
        "spsummon": preload("res://assets/themes/default/textures/duel_vfx/sp.png"),
        "spsummon_hover": preload("res://assets/themes/default/textures/duel_vfx/sp_hover.png"),
        "spsummon_pressed": preload("res://assets/themes/default/textures/duel_vfx/sp_pressed.png"),
        "activate": preload("res://assets/themes/default/textures/duel_vfx/activate.png"),
        "activate_hover": preload("res://assets/themes/default/textures/duel_vfx/activate_hover.png"),
        "activate_pressed": preload("res://assets/themes/default/textures/duel_vfx/activate_pressed.png"),
        "set": preload("res://assets/themes/default/textures/duel_vfx/set.png"),
        "set_hover": preload("res://assets/themes/default/textures/duel_vfx/set_hover.png"),
        "set_pressed": preload("res://assets/themes/default/textures/duel_vfx/set_pressed.png"),
        "defset": preload("res://assets/themes/default/textures/duel_vfx/def_set.png"),
        "defset_hover": preload("res://assets/themes/default/textures/duel_vfx/def_set_hover.png"),
        "defset_pressed": preload("res://assets/themes/default/textures/duel_vfx/def_set_pressed.png"),
        "attack": preload("res://assets/themes/default/textures/duel_vfx/atk_icon.png"),
        "view": preload("res://assets/themes/default/textures/duel_vfx/faceup_icon.png"),
}

const FRAME_TEXTURE := preload("res://assets/themes/default/textures/duel_vfx/card_frame.png")

var _options: HBoxContainer
var _art_holder: Control
var _art: TextureRect
var _name_label: Label
var _card: DuelCardView = null
var _pane: Control = null


func _ready() -> void:
        visible = false
        z_index = 60
        mouse_filter = Control.MOUSE_FILTER_STOP

        var style := StyleBoxFlat.new()
        style.bg_color = Color(0.04, 0.045, 0.06, 0.88)
        style.set_corner_radius_all(6)
        style.set_border_width_all(1)
        style.border_color = Color(1.0, 0.82, 0.35, 0.55)
        add_theme_stylebox_override("panel", style)

        var margin := MarginContainer.new()
        margin.add_theme_constant_override("margin_left", 8)
        margin.add_theme_constant_override("margin_top", 6)
        margin.add_theme_constant_override("margin_right", 8)
        margin.add_theme_constant_override("margin_bottom", 6)
        add_child(margin)
        var box := VBoxContainer.new()
        box.add_theme_constant_override("separation", 6)
        margin.add_child(box)

        _options = HBoxContainer.new()
        _options.add_theme_constant_override("separation", 8)
        _options.alignment = BoxContainer.ALIGNMENT_CENTER
        box.add_child(_options)

        # framed card image (the reference project's hover_on frame + art)
        _art_holder = Control.new()
        _art_holder.custom_minimum_size = Vector2(FRAME_W, FRAME_H)
        box.add_child(_art_holder)
        var frame := TextureRect.new()
        frame.texture = FRAME_TEXTURE
        frame.modulate = Color(0.65, 0.86, 1.0)
        frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        frame.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        frame.stretch_mode = TextureRect.STRETCH_SCALE
        _art_holder.add_child(frame)
        _art = TextureRect.new()
        _art.position = Vector2(4, 6)
        _art.size = Vector2(ART_W, ART_H)
        _art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        _art.stretch_mode = TextureRect.STRETCH_SCALE
        _art_holder.add_child(_art)

        _name_label = Label.new()
        _name_label.add_theme_font_size_override("font_size", 12)
        _name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        _name_label.custom_minimum_size = Vector2(FRAME_W, 0)
        box.add_child(_name_label)

        gui_input.connect(func(event: InputEvent) -> void:
                if event is InputEventMouseButton and event.pressed:
                        accept_event()
        )


## actions: [{id: String, label: String, icon: String, icon_hover: String,
## icon_pressed: String, tooltip: String}]; `show_face` decides whether the
## card image shows the art or the cover; `show_preview` false (hand
## cards) drops the framed card image + name entirely - the contextual
## hand box is just the action icon row (the hand is right there).
func open(card: DuelCardView, actions: Array, show_face: bool, screen_pos: Vector2,
                show_preview := true) -> void:
        _card = card
        for child in _options.get_children():
                child.queue_free()
        for action in actions:
                var btn := TextureButton.new()
                btn.custom_minimum_size = Vector2(ICON_SIZE, ICON_SIZE)
                btn.texture_normal = ICONS.get(str(action.get("icon", "view")), ICONS["view"])
                btn.texture_hover = ICONS.get(str(action.get("icon_hover", "")), btn.texture_normal)
                btn.texture_pressed = ICONS.get(str(action.get("icon_pressed", "")), btn.texture_normal)
                btn.ignore_texture_size = true
                btn.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
                btn.tooltip_text = str(action.get("tooltip", action.get("label", "")))
                var action_id := str(action.get("id", ""))
                btn.pressed.connect(func() -> void:
                        action_chosen.emit(action_id, _card)
                        _close()
                )
                _options.add_child(btn)
        _art.texture = card.face_texture if show_face else card.cover_texture
        _name_label.text = str(action_get_name(card.code, show_face))
        _art_holder.visible = show_preview
        _name_label.visible = show_preview
        visible = true
        _pane = get_parent_control()
        # popup_appear: fade + settle scale (reference screen_vfx "popup_appear")
        modulate = Color(1, 1, 1, 0)
        scale = Vector2(0.86, 0.86)
        var tw := create_tween()
        tw.set_parallel(true)
        tw.tween_property(self, "modulate:a", 1.0, 0.12)
        tw.tween_property(self, "scale", Vector2(1, 1), 0.16) \
                        .set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
        await get_tree().process_frame
        _position_near(screen_pos)


func action_get_name(code: int, show_face: bool) -> String:
        if not show_face:
                return "Set card"
        var data := CardDatabase.get_card(code)
        if data.is_empty():
                return "Card %d" % code
        return str(data.get("name", "Card %d" % code))


## Positions the panel just right-above the card's screen position,
## clamped inside the pane.
func _position_near(screen_pos: Vector2) -> void:
        if _pane == null:
                return
        var pane_size := _pane.size
        var menu_size := size
        var pos := Vector2(
                        screen_pos.x + 14.0,
                        screen_pos.y - menu_size.y * 0.55
        )
        pos.x = clampf(pos.x, 4.0, maxf(4.0, pane_size.x - menu_size.x - 4.0))
        pos.y = clampf(pos.y, 4.0, maxf(4.0, pane_size.y - menu_size.y - 4.0))
        position = pos


func _close() -> void:
        visible = false
        dismissed.emit()


func close() -> void:
        _close()


func _unhandled_input(event: InputEvent) -> void:
        if visible and event is InputEventMouseButton and event.pressed:
                _close()
                get_viewport().set_input_as_handled()


func is_open() -> bool:
        return visible
