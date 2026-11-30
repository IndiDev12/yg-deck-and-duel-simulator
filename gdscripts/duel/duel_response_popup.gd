# duel_response_popup.gd
# The "A card can be activated in response" popup (SELECT_CHAIN):
# CENTERED like the other popups, showing ONE THUMBNAIL per activatable
# card with an overlay BADGE at the bottom of each thumbnail telling
# WHERE that card is (its location + side), plus the Pass button (the
# core's chain answer: the entry index, or -1 to pass).
#
# Sizing rule (all thumbnail popups): the popup EXPANDS HORIZONTALLY
# with its content; once it touches the view's horizontal boundaries
# (with padding around it), the horizontal scroll engages.
class_name DuelResponsePopup
extends PanelContainer

## An activatable card was picked (its index in the chain list; -1 =
## Pass was pressed).
signal option_picked(index: int)
## An entry is hovered - the scene routes it to the card preview.
signal card_inspected(code: int)

const ART_W := 96
const ART_H := 140

const C := preload("res://gdscripts/duel/DuelConstants.gd")

var _title: Label
var _scroll: ScrollContainer
var _row: HBoxContainer
var _note: Label

## popup_appear: fade-in (reference screen_vfx "popup_appear").
func _appear() -> void:
        modulate = Color(1, 1, 1, 0)
        var tw := create_tween()
        tw.tween_property(self, "modulate:a", 1.0, 0.12)


func _ready() -> void:
        visible = false
        z_index = 58
        mouse_filter = Control.MOUSE_FILTER_STOP

        var style := StyleBoxFlat.new()
        style.bg_color = Color(0.04, 0.045, 0.06, 0.92)
        style.set_corner_radius_all(8)
        style.set_border_width_all(1)
        style.border_color = Color(1.0, 0.82, 0.35, 0.6)
        add_theme_stylebox_override("panel", style)

        var margin := MarginContainer.new()
        margin.add_theme_constant_override("margin_left", 12)
        margin.add_theme_constant_override("margin_top", 10)
        margin.add_theme_constant_override("margin_right", 12)
        margin.add_theme_constant_override("margin_bottom", 10)
        add_child(margin)
        var box := VBoxContainer.new()
        box.add_theme_constant_override("separation", 8)
        margin.add_child(box)

        # header: title + Pass
        var header := HBoxContainer.new()
        header.add_theme_constant_override("separation", 8)
        box.add_child(header)
        _title = Label.new()
        _title.add_theme_font_size_override("font_size", 16)
        _title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _title.text = "A card can be activated in response"
        header.add_child(_title)
        var pass_btn := Button.new()
        pass_btn.text = "Pass"
        pass_btn.pressed.connect(func() -> void:
                option_picked.emit(-1)
                _close()
        )
        header.add_child(pass_btn)

        # the horizontal thumbnail strip (scroll engages at the boundary)
        _scroll = ScrollContainer.new()
        _scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
        _scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
        box.add_child(_scroll)
        _row = HBoxContainer.new()
        _row.add_theme_constant_override("separation", 10)
        _scroll.add_child(_row)

        _note = Label.new()
        _note.add_theme_font_size_override("font_size", 12)
        _note.modulate = Color(1, 1, 1, 0.55)
        _note.visible = false
        box.add_child(_note)

        # downscaled art loads land on the entries as they arrive
        if not CardThumbnailLoader.small_thumbnail_loaded.is_connected(_on_art_loaded):
                CardThumbnailLoader.small_thumbnail_loaded.connect(_on_art_loaded)


## Opens the popup for a parsed MSG_SELECT_CHAIN prompt.
## `chains` entries: {code, con, loc, seq, ...}; `side_names` maps the
## controller (0/1) to a short owner label ("You" / "Opponent" ...).
## `title` (optional) names the responding side.
func open_chains(chains: Array, forced: bool, side_names: Dictionary, title := "") -> void:
        for child in _row.get_children():
                child.queue_free()
        _note.visible = forced
        if forced:
                _note.text = "This activation is forced"
        _title.text = title if title != "" else "A card can be activated in response"
        visible = true
        _appear()
        for i in chains.size():
                _row.add_child(_make_entry(i, chains[i], side_names))
        await get_tree().process_frame
        _fit_to_pane()


func is_open() -> bool:
        return visible


func _close() -> void:
        visible = false
        card_inspected.emit(0)


## One activatable card: the art with a LOCATION BADGE overlaying the
## bottom of the thumbnail (where the card is right now).
func _make_entry(index: int, chain: Dictionary, side_names: Dictionary) -> Control:
        var code := int(chain.get("code", 0))
        var con := int(chain.get("con", 0))
        var loc := int(chain.get("loc", 0)) & ~C.LOCATION_OVERLAY
        var badge_text := "%s %s" % [str(side_names.get(con, "Their")),
                        C.location_name(loc)]

        var holder := Control.new()
        holder.custom_minimum_size = Vector2(ART_W, ART_H)

        var art := TextureRect.new()
        art.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        art.stretch_mode = TextureRect.STRETCH_SCALE
        art.texture = CardThumbnailLoader.get_texture_small(code)
        art.set_meta("code", code)
        holder.add_child(art)

        # the overlay badge at the BOTTOM of the thumbnail: a dark strip
        # + the location text on top of the art
        var strip := ColorRect.new()
        strip.color = Color(0.03, 0.035, 0.05, 0.82)
        strip.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
        strip.offset_top = -22.0
        holder.add_child(strip)
        var badge := Label.new()
        badge.text = badge_text
        badge.add_theme_font_size_override("font_size", 11)
        badge.modulate = Color(1.0, 0.9, 0.6)
        badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        badge.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
        badge.clip_text = true
        badge.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
        badge.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
        badge.offset_top = -22.0
        holder.add_child(badge)

        var btn := Button.new()
        btn.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        btn.flat = true
        btn.tooltip_text = "Activate %s (%s)" % [_card_name(code), badge_text]
        btn.pressed.connect(func() -> void:
                option_picked.emit(index)
                _close()
        )
        btn.mouse_entered.connect(func() -> void:
                if code != 0:
                        card_inspected.emit(code)
        )
        holder.add_child(btn)
        return holder


func _card_name(code: int) -> String:
        var data := CardDatabase.get_card(code)
        if data.is_empty():
                return "Card %d" % code
        return str(data.get("name", "Card %d" % code))


## Expand horizontally with the content; once the pane's horizontal
## boundary (with padding) is touched, clamp there and let the
## horizontal scroll carry the rest. The width comes from the ROW's
## combined minimum size - a ScrollContainer reports a min width of 0,
## so sizing to the popup's own size collapsed it to the header and hid
## the thumbnails behind a scrollbar ("it forgets to show the cards").
func _fit_to_pane() -> void:
        if not visible:
                return
        var pane := get_parent_control()
        if pane == null:
                return
        var max_w := pane.size.x - 48.0
        # row content + panel margins + scrollbar allowance
        var content_w := _row.get_combined_minimum_size().x + 24.0 + 14.0
        custom_minimum_size = Vector2(minf(content_w, max_w), 0)
        size = Vector2(custom_minimum_size.x, 0)
        await get_tree().process_frame
        if not visible:
                return
        position = (pane.size - size) * 0.5 + Vector2(0, -20)


## A downscaled art finished loading - swap it onto the entries that
## still show the cover for that code.
func _on_art_loaded(code: int, texture: Texture2D) -> void:
        if texture == null or not visible or _row == null:
                return
        for entry in _row.get_children():
                for tex in (entry as Control).find_children("*", "TextureRect", true, false):
                        if tex.has_meta("code") and int(tex.get_meta("code")) == code:
                                tex.texture = texture
