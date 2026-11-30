# duel_prompt_panel.gd
# The prompt bar (TAG FORCE style), anchored at the TOP of the 3D
# view (the bottom belongs to the hand cards): renders the current
# engine select as compact buttons - yes/no, options, chain
# activations, confirm/cancel for card + zone picks, position
# choices. The Duel scene decides what each signal means for the
# pending prompt.
#
# Advanced selects (tribute sums, counters, sort, announces) are
# auto-answered by the driver with a status note - dedicated UI for
# them is a later round (see docs/duels.md "What comes next").
class_name DuelPromptPanel
extends PanelContainer

signal option_picked(index: int)
signal yes_no_picked(yes: bool)
signal cancel_pressed
signal confirm_pressed
signal made_choice

var _label: Label
var _actions: HBoxContainer
var _note: Label


func _ready() -> void:
        var margin := MarginContainer.new()
        margin.add_theme_constant_override("margin_left", 14)
        margin.add_theme_constant_override("margin_top", 8)
        margin.add_theme_constant_override("margin_right", 14)
        margin.add_theme_constant_override("margin_bottom", 8)
        margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
        add_child(margin)
        var box := VBoxContainer.new()
        box.add_theme_constant_override("separation", 4)
        box.mouse_filter = Control.MOUSE_FILTER_IGNORE
        margin.add_child(box)

        _label = Label.new()
        _label.add_theme_font_size_override("font_size", 15)
        box.add_child(_label)

        _actions = HBoxContainer.new()
        _actions.add_theme_constant_override("separation", 10)
        _actions.mouse_filter = Control.MOUSE_FILTER_IGNORE
        box.add_child(_actions)

        _note = Label.new()
        _note.add_theme_font_size_override("font_size", 12)
        _note.modulate = Color(1, 1, 1, 0.55)
        _note.visible = false
        box.add_child(_note)

        visible = false
        custom_minimum_size = Vector2(0, 0)
        # CLICK-THROUGH bar: the panel background must NOT eat mouse events -
        # it overlays the 3D view, and a STOP/PASS filter here made the cards
        # underneath unclickable. The Buttons inside still receive clicks
        # (gui picking descends into children of an IGNORE control); only
        # the empty background passes through.
        mouse_filter = Control.MOUSE_FILTER_IGNORE
        var style := StyleBoxFlat.new()
        style.bg_color = Color(0.04, 0.045, 0.06, 0.88)
        style.set_corner_radius_all(8)
        style.set_border_width_all(1)
        style.border_color = Color(1.0, 0.82, 0.35, 0.55)
        add_theme_stylebox_override("panel", style)


## popup_appear: quick fade-in (reference screen_vfx "popup_appear").
func _appear() -> void:
        modulate = Color(1, 1, 1, 0)
        var tw := create_tween()
        tw.tween_property(self, "modulate:a", 1.0, 0.12)


# ============================================================
# BUILDERS
# ============================================================

func show_text(text: String, note := "") -> void:
        _reset()
        _label.text = text
        _set_note(note)
        visible = true
        _appear()


func show_buttons(text: String, buttons: Array, note := "") -> void:
        # buttons: [{label, pressed_index, disabled}]
        _reset()
        _label.text = text
        for b in buttons:
                var btn := Button.new()
                btn.text = str(b["label"])
                btn.disabled = bool(b.get("disabled", false))
                var idx := int(b.get("pressed_index", -1))
                btn.pressed.connect(func() -> void:
                        option_picked.emit(idx)
                        made_choice.emit()
                )
                _actions.add_child(btn)
        _set_note(note)
        visible = true
        _appear()


func show_yes_no(text: String, note := "") -> void:
        _reset()
        _label.text = text
        _add_action("Yes", func() -> void:
                yes_no_picked.emit(true)
                made_choice.emit()
        )
        _add_action("No", func() -> void:
                yes_no_picked.emit(false)
                made_choice.emit()
        )
        _set_note(note)
        visible = true
        _appear()


## Multi-pick status ("Select 2 cards"): shows the running count plus
## confirm / cancel availability.
func show_pick_status(text: String, count: int, min_count: int, cancelable: bool, note := "") -> void:
        _label.text = "%s  (%d/%d)" % [text, count, min_count]
        for child in _actions.get_children():
                child.queue_free()
        _add_action("Confirm", func() -> void:
                confirm_pressed.emit()
                made_choice.emit()
        , count >= min_count)
        if cancelable:
                _add_action("Cancel", func() -> void:
                        cancel_pressed.emit()
                        made_choice.emit()
                )
        _set_note(note)
        visible = true


func hide_panel() -> void:
        visible = false


func _reset() -> void:
        for child in _actions.get_children():
                child.queue_free()
        _label.text = ""
        _note.visible = false


func _add_action(label: String, handler: Callable, enabled := true) -> void:
        var btn := Button.new()
        btn.text = label
        btn.disabled = not enabled
        btn.pressed.connect(handler)
        _actions.add_child(btn)


func _set_note(note: String) -> void:
        if note.is_empty():
                _note.visible = false
                return
        _note.text = note
        _note.visible = true
