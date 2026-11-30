# duel_pile_viewer.gd
# The pile viewer popup (reference project "check_details_popup" style):
# clicking a pile (extra deck / graveyard / banished / deck) opens ONE
# popup with the pile's cards in a HORIZONTAL SCROLLING row - each entry
# shows the card image (cover for hidden piles) and, for grave / banished
# piles, WHY the card got there (destroyed by battle / effect, sent,
# tributed, used as material ...). Hovering an entry previews the card
# in the side preview panel.
class_name DuelPileViewer
extends PanelContainer

## Emitted whenever an entry is hovered - the scene routes it to the
## card preview panel (code 0 = clear).
signal card_inspected(code: int)

const C := preload("res://gdscripts/duel/DuelConstants.gd")

const ICONS := {
        C.LOCATION_DECK: preload("res://assets/themes/default/textures/duel_vfx/deck_icon.png"),
        C.LOCATION_EXTRA: preload("res://assets/themes/default/textures/duel_vfx/extra_icon.png"),
        C.LOCATION_GRAVE: preload("res://assets/themes/default/textures/duel_vfx/grave_icon.png"),
        C.LOCATION_REMOVED: preload("res://assets/themes/default/textures/duel_vfx/removed_icon2.png"),
}

const PILE_NAMES := {
        C.LOCATION_DECK: "Deck",
        C.LOCATION_EXTRA: "Extra Deck",
        C.LOCATION_GRAVE: "Graveyard",
        C.LOCATION_REMOVED: "Banished",
}

const ART_W := 96
const ART_H := 140

var _title: Label
var _icon: TextureRect
var _row: HBoxContainer
var _scroll: ScrollContainer


func _ready() -> void:
        visible = false
        # downscaled art loads land on the entries as they arrive
        if not CardThumbnailLoader.small_thumbnail_loaded.is_connected(_on_art_loaded):
                CardThumbnailLoader.small_thumbnail_loaded.connect(_on_art_loaded)
        z_index = 55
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

        # header: pile icon + title + close
        var header := HBoxContainer.new()
        header.add_theme_constant_override("separation", 8)
        box.add_child(header)
        _icon = TextureRect.new()
        _icon.custom_minimum_size = Vector2(24, 24)
        _icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        _icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
        header.add_child(_icon)
        _title = Label.new()
        _title.add_theme_font_size_override("font_size", 16)
        _title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        header.add_child(_title)
        var close := Button.new()
        close.text = "Close"
        close.pressed.connect(func() -> void: close_viewer())
        header.add_child(close)

        # the horizontal card scroll
        _scroll = ScrollContainer.new()
        _scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
        _scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
        _scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        box.add_child(_scroll)
        _row = HBoxContainer.new()
        _row.add_theme_constant_override("separation", 10)
        _scroll.add_child(_row)


## Opens the popup for one pile. `cards` is the DuelState pile array;
## `show_faces` false renders covers (deck / opponent's extra deck);
## `reasons` true shows the "why it got here" line (grave / banished).
func open_pile(con: int, loc: int, cards: Array, owner_name: String,
                show_faces: bool, reasons: bool) -> void:
        for child in _row.get_children():
                child.queue_free()
        _icon.texture = ICONS.get(loc)
        _title.text = "%s - %s (%d)" % [PILE_NAMES.get(loc, "Pile"), owner_name, cards.size()]
        visible = true

        for card in cards:
                if card == null:
                        continue
                var entry := _make_entry(card, show_faces, reasons)
                _row.add_child(entry)

        # popup_appear: fade + settle (reference screen_vfx "popup_appear")
        modulate = Color(1, 1, 1, 0)
        var tw := create_tween()
        tw.tween_property(self, "modulate:a", 1.0, 0.14)
        await get_tree().process_frame
        # size to content: the popup EXPANDS HORIZONTALLY with its row
        # until it touches the pane's boundary (padding all around),
        # then the horizontal scroll carries the rest. The width is the
        # ROW's combined minimum size (a ScrollContainer reports a min
        # width of 0 - sizing to the popup's own size never grew it)
        var pane := get_parent_control()
        if pane != null:
                var max_w := pane.size.x - 48.0
                var content_w := _row.get_combined_minimum_size().x + 24.0 + 14.0
                custom_minimum_size = Vector2(minf(content_w, max_w), 0)
                size = Vector2(custom_minimum_size.x, 0)
                await get_tree().process_frame
                if visible:
                        position = (pane.size - size) * 0.5 + Vector2(0, -30)


func _make_entry(card, show_face: bool, with_reason: bool) -> Control:
        var entry := PanelContainer.new()
        var style := StyleBoxFlat.new()
        style.bg_color = Color(1, 1, 1, 0.04)
        style.set_corner_radius_all(4)
        style.content_margin_left = 4.0
        style.content_margin_right = 4.0
        style.content_margin_top = 4.0
        style.content_margin_bottom = 4.0
        entry.add_theme_stylebox_override("panel", style)

        var box := VBoxContainer.new()
        box.add_theme_constant_override("separation", 3)
        entry.add_child(box)

        var art := TextureRect.new()
        art.custom_minimum_size = Vector2(ART_W, ART_H)
        art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        art.stretch_mode = TextureRect.STRETCH_SCALE
        var code: int = card.code
        art.set_meta("code", code)
        if show_face:
                # the downscaled 3D texture - a pile of 40 thumbnails must
                # never decode 40 full-size images
                art.texture = CardThumbnailLoader.get_texture_small(code)
        else:
                art.texture = CardThumbnailLoader.DEFAULT_TEXTURE
        box.add_child(art)

        if with_reason:
                var reason := Label.new()
                reason.text = C.reason_text(int(card.move_reason))
                reason.add_theme_font_size_override("font_size", 10)
                reason.custom_minimum_size = Vector2(ART_W, 26)
                reason.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
                reason.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
                reason.modulate = Color(1, 1, 1, 0.72)
                box.add_child(reason)

        var inspect := func() -> void:
                if show_face and code != 0:
                        card_inspected.emit(code)
        entry.mouse_filter = Control.MOUSE_FILTER_STOP
        entry.mouse_entered.connect(inspect)
        return entry


func close_viewer() -> void:
        visible = false
        card_inspected.emit(0)


func _unhandled_input(event: InputEvent) -> void:
        if visible and event is InputEventMouseButton and event.pressed:
                close_viewer()
                get_viewport().set_input_as_handled()


func is_open() -> bool:
        return visible


## A downscaled art finished loading - swap it onto every entry that
## still shows the cover for that code.
func _on_art_loaded(code: int, texture: Texture2D) -> void:
        if texture == null or texture == CardThumbnailLoader.DEFAULT_TEXTURE:
                return
        if not visible or _row == null:
                return
        for entry in _row.get_children():
                var art := (entry as PanelContainer).find_children("*", "TextureRect", true, false)
                if art.is_empty():
                        continue
                var tex := art[0] as TextureRect
                if tex.texture == CardThumbnailLoader.DEFAULT_TEXTURE and tex.has_meta("code") \
                                and int(tex.get_meta("code")) == code:
                        tex.texture = texture
