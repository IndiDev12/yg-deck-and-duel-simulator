# duel_popup.gd
# THE reusable duel popup control node
# (scenes/reusable_components/DuelPopup.tscn).
#
# ROUND 44 - the user's ask: "for better maintaince and early
# discovering of popup issues, make a reusable tscn as reusable
# control node of popup, that has modes based on event message, amd
# switch of collapseability, and use card cover texture to visualize
# where could be a card thumbnail(s) and how it looks".
#
# ONE component owns the CANONICAL POPUP CHROME for EVERY engine
# prompt UI. The old duel_prompt_panel.gd + duel_response_popup.gd
# duplicated this chrome, and the duplication bred the round-44 bug
# batch - the art row that leaked between prompts ("a played card's
# thumbnail stuck in any popup after, even a third thumbnail in the
# monster summon position selection"), the collapse whose EXPAND
# branch never showed the content again ("a popup when uncollapsed is
# hidding all card thumbails and conformation button"), the thumbnails
# that arrived after the popup ("card thumbnails ... sometimes
# missing") and the popups stacking behind popups. All four died with
# the merge: content is CLEARED per show, the expand restores EVERY
# sub-panel, thumbnails use the BLOCKING art fetch (the cover is the
# placeholder wherever the art is missing), and the scene runs exactly
# ONE popup instance - no popup can ever sit behind another.
#
# CANONICAL LAYOUT (top to bottom):
#       title row:  [title thumbnail (small chip)] [title] [Pass]
#                   [collapse chevron]
#       content:    the horizontal CARD STRIP or the vertical EFFECT
#                   LIST (one scroll, the inactive container detached)
#                   or the plain BUTTONS row (yes / no / options /
#                   the position prompt's thumbnail buttons)
#       note box:   the boxed hint line
#       footer:     the running count + Cancel + Confirm
#
# MODES (one per engine message family - see the Mode enum).
# COLLAPSE: the slim bar (short title + expand) parks at the view
# center; EVERYTHING else hides (title chip included); expanding
# restores it all. `allow_collapse` is the per-instance switch.
# THUMBNAILS: every thumbnail slot uses CardThumbnailLoader's BLOCKING
# fetch, so the art (or the themed card COVER when the file is
# missing) is on the entry BEFORE the popup opens - the cover
# visualizes exactly where a card thumbnail sits and how it looks.
# TITLE CHIP: set_title_art() plants the "card of that action" beside
# the title so a "selection card / zone to ..." prompt never loses
# the card the player is acting on.
class_name DuelPopup
extends PanelContainer

# ---- question-mode signals (MSG_SELECT_YESNO / EFFECTYN / OPTION /
# ---- POSITION / the pick-status flow)
signal option_picked(index: int)
signal yes_no_picked(yes: bool)
signal cancel_pressed
signal confirm_pressed
signal made_choice

# ---- card-list-mode signals (SELECT_CARD family / CHAINS / piles)
signal card_inspected(code: int)
signal selection_toggled(index: int, selected: bool)
signal selection_confirmed()
signal selection_cancel_requested()
signal activation_confirmed(index: int)
signal unselect_entry_picked(global_index: int)
signal unselect_finished()

## The popup's MODES, one per engine message family.
enum Mode {
        MODE_TEXT,         # plain question line + note
        MODE_YESNO,        # MSG_SELECT_YESNO / MSG_SELECT_EFFECTYN
        MODE_OPTION,       # MSG_SELECT_OPTION / MSG_SELECT_POSITION
        MODE_PICK_STATUS,  # board-only picks / MSG_SELECT_PLACE / DISFIELD
        MODE_SELECT,       # MSG_SELECT_CARD / TRIBUTE / SUM (thumbnail strip)
        MODE_CHAINS,       # MSG_SELECT_CHAIN (vertical effect list)
        MODE_ACTIVATE,     # the pile activation pick (one click answers)
        MODE_UNSELECT,     # MSG_SELECT_UNSELECT_CARD (multi-round release)
}

const ART_W := 132
const ART_H := 192
## The title chip: the "card of that action" thumbnail beside the title.
const CHIP_W := 54.0
const CHIP_H := 78.0

const C := preload("res://gdscripts/duel/DuelConstants.gd")
# the card-state overlay badge generator (negated / forbidden textures)
const STATE_BADGES := preload("res://gdscripts/duel/duel_state_badges.gd")

## The collapse switch (the user's "switch of collapseability"): set
## false to pin the popup open (no chevron, no slim bar).
var allow_collapse := true

var _title: Label
var _title_art: TextureRect
var _pass_button: Button
var _chevron: Button
var _collapse_bar: HBoxContainer
var _collapse_title: Label
var _expand_button: Button
var _collapsed := false
var _pass_visible := false

var _box: VBoxContainer
var _scroll: ScrollContainer
var _row: HBoxContainer
var _list: VBoxContainer
var _actions: HBoxContainer
var _note_box: PanelContainer
var _note: Label
var _note_visible := false
var _footer: HBoxContainer
var _footer_visible := false
var _count_lbl: Label
var _confirm_btn: Button
var _cancel_btn: Button

# the current mode + its placement (question modes sit TOP-CENTER like
# the old prompt bar; card-list modes sit near their anchor / centered)
var mode := Mode.MODE_TEXT
var _top_anchored := true

# SELECT mode state
var _select_mode := false
var _sel_min := 1
var _sel_max := 1
var _selected := {}          # prompt-list index -> true
var _holders := {}           # prompt-list index -> entry Control

# ACTIVATE-PICK mode state (single choice; the pick IS the answer and
# carries the entry's CHAIN INDEX into the live prompt's chains list)
var _activate_mode := false
var _activated_index := -1
var _activate_entries: Array = []

# UNSELECT-PICK mode state (multi-round release selection)
var _unselect_mode := false

# CHAINS list pick state (-1 = none selected yet)
var _chain_pick := -1

# positioning state (card-list modes): where to sit + which band to
# keep clear; (0,0) anchor = centered placement
var _anchor := Vector2.ZERO
var _hand_band := Rect2()
var _centered := true

# the question modes' art rows (freed on every reset - the round-44
# "stuck thumbnail" leak lived exactly here)
var _art_rows: Array = []


func _ready() -> void:
        visible = false
        z_index = 58
        mouse_filter = Control.MOUSE_FILTER_IGNORE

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
        _box = VBoxContainer.new()
        _box.add_theme_constant_override("separation", 8)
        margin.add_child(_box)

        # ---- header: title chip + title + Pass + collapse chevron ----
        var header := HBoxContainer.new()
        header.add_theme_constant_override("separation", 8)
        _box.add_child(header)

        _title_art = TextureRect.new()
        _title_art.custom_minimum_size = Vector2(CHIP_W, CHIP_H)
        _title_art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        _title_art.stretch_mode = TextureRect.STRETCH_SCALE
        _title_art.visible = false
        header.add_child(_title_art)

        _title = Label.new()
        _title.add_theme_font_size_override("font_size", 16)
        _title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _title.text = ""
        _title.clip_text = true
        _title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
        header.add_child(_title)

        _pass_button = Button.new()
        _pass_button.text = "Pass"
        _pass_button.visible = false
        _pass_button.pressed.connect(func() -> void:
                option_picked.emit(-1)
                _close()
        )
        header.add_child(_pass_button)

        _chevron = Button.new()
        _chevron.text = "\u25bc"
        _chevron.flat = true
        _chevron.focus_mode = Control.FOCUS_NONE
        _chevron.tooltip_text = "Collapse to a bar at the view center - expand again with one click"
        _chevron.pressed.connect(_toggle_collapse)
        header.add_child(_chevron)

        # ---- the collapse bar (the parked slim state) ----
        _collapse_bar = HBoxContainer.new()
        _collapse_bar.alignment = BoxContainer.ALIGNMENT_CENTER
        _collapse_bar.add_theme_constant_override("separation", 8)
        _collapse_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
        _box.add_child(_collapse_bar)
        _collapse_title = Label.new()
        _collapse_title.add_theme_font_size_override("font_size", 13)
        _collapse_title.modulate = Color(1.0, 0.9, 0.6, 0.85)
        _collapse_title.clip_text = true
        _collapse_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
        _collapse_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
        _collapse_bar.add_child(_collapse_title)
        _expand_button = Button.new()
        _expand_button.text = "\u25b2  expand"
        _expand_button.flat = true
        _expand_button.focus_mode = Control.FOCUS_NONE
        _expand_button.tooltip_text = "The response window is parked here - expand it again with one click"
        _expand_button.pressed.connect(_toggle_collapse)
        _collapse_bar.add_child(_expand_button)
        _collapse_bar.visible = false

        # ---- content slot A: the scroll (strip + list share it) ----
        _scroll = ScrollContainer.new()
        _scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
        _scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
        _box.add_child(_scroll)
        _row = HBoxContainer.new()
        _row.add_theme_constant_override("separation", 10)
        # the card thumbnails CENTER horizontally in the popup; the row
        # EXPANDS to the scroll's width and the scroll still engages when
        # the row runs past the pane
        _row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _row.alignment = BoxContainer.ALIGNMENT_CENTER
        _scroll.add_child(_row)
        _list = VBoxContainer.new()
        _list.add_theme_constant_override("separation", 8)
        _list.visible = false

        # ---- content slot B: the buttons row (question modes) ----
        _actions = HBoxContainer.new()
        _actions.add_theme_constant_override("separation", 12)
        _actions.alignment = BoxContainer.ALIGNMENT_CENTER
        _actions.mouse_filter = Control.MOUSE_FILTER_IGNORE
        _actions.visible = false
        _box.add_child(_actions)

        # ---- the note box ----
        _note_box = PanelContainer.new()
        var msg_style := StyleBoxFlat.new()
        msg_style.bg_color = Color(0.02, 0.025, 0.04, 0.55)
        msg_style.set_corner_radius_all(6)
        _note_box.add_theme_stylebox_override("panel", msg_style)
        _note_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
        _note_box.visible = false
        _box.add_child(_note_box)
        var note_margin := MarginContainer.new()
        note_margin.add_theme_constant_override("margin_left", 10)
        note_margin.add_theme_constant_override("margin_top", 4)
        note_margin.add_theme_constant_override("margin_right", 10)
        note_margin.add_theme_constant_override("margin_bottom", 4)
        note_margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
        _note_box.add_child(note_margin)
        _note = Label.new()
        _note.add_theme_font_size_override("font_size", 12)
        _note.modulate = Color(1, 1, 1, 0.62)
        note_margin.add_child(_note)

        # ---- the footer: count + Cancel + Confirm ----
        _footer = HBoxContainer.new()
        _footer.add_theme_constant_override("separation", 8)
        _footer.visible = false
        _box.add_child(_footer)
        _count_lbl = Label.new()
        _count_lbl.add_theme_font_size_override("font_size", 13)
        _count_lbl.modulate = Color(1, 0.9, 0.6)
        _count_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _footer.add_child(_count_lbl)
        _cancel_btn = Button.new()
        _cancel_btn.text = "Cancel"
        _cancel_btn.pressed.connect(func() -> void:
                if _select_mode:
                        selection_cancel_requested.emit()
                else:
                        cancel_pressed.emit()
                _close()
        )
        _footer.add_child(_cancel_btn)
        _confirm_btn = Button.new()
        _confirm_btn.text = "Confirm"
        _confirm_btn.disabled = true
        _confirm_btn.pressed.connect(_on_confirm_pressed)
        _footer.add_child(_confirm_btn)


# ============================================================
# MODE MANAGEMENT
# ============================================================

## Switches the popup's mode: resets the content, routes the
## scroll-vs-buttons content slot, the footer / pass / chevron chrome
## and the placement family. `top` = the question prompts (the old
## prompt bar's CENTER_TOP slot); otherwise the card-list placement
## (near the anchor / centered, never over the acting hand band).
func _set_mode(new_mode: Mode, top: bool) -> void:
        _clear_content()
        _reset_question_chrome()
        # a stale acting-card chip never survives into the next prompt
        # (each open_* that wants one passes its own)
        set_title_art(null)
        mode = new_mode
        _top_anchored = top
        _select_mode = new_mode == Mode.MODE_SELECT
        _activate_mode = new_mode == Mode.MODE_ACTIVATE
        _unselect_mode = new_mode == Mode.MODE_UNSELECT
        _chain_pick = -1
        _activated_index = -1
        _selected.clear()
        _holders.clear()
        _activate_entries = []
        _uncollapse()
        # the content slot: the scroll carries the card strip / list;
        # the buttons row carries the question prompts
        _use_scroll(not top)
        # question modes are click-through (the cards under the bar stay
        # clickable); card-list modes own their rect
        mouse_filter = Control.MOUSE_FILTER_IGNORE if top \
                        else Control.MOUSE_FILTER_STOP
        _chevron.visible = allow_collapse


func _reset_question_chrome() -> void:
        _confirm_btn.text = "Confirm"
        _confirm_btn.disabled = true
        _confirm_btn.visible = true
        _cancel_btn.visible = false
        _footer_visible = false
        _pass_visible = false
        _note_visible = false
        _note.text = ""


## Clears EVERYTHING both content slots can hold (the strip, the list,
## the buttons row, the question-mode art rows) - the round-44
## "stuck thumbnail" leak.
func _clear_content() -> void:
        if _row != null:
                for child in _row.get_children():
                        child.queue_free()
        if _list != null:
                for child in _list.get_children():
                        child.queue_free()
        if _actions != null:
                for child in _actions.get_children():
                        child.queue_free()
        for art_row in _art_rows:
                if is_instance_valid(art_row):
                        (art_row as Node).queue_free()
        _art_rows.clear()


## Attaches exactly ONE content slot to the box (the other is
## detached - a container's children list stays deterministic, the
## round-43 "chains list rendered empty" bug).
func _use_scroll(on: bool) -> void:
        if _box == null or _scroll == null or _actions == null:
                return
        var attach: Node = _scroll if on else _actions
        var detach: Node = _actions if on else _scroll
        if attach.get_parent() != _box:
                if attach.get_parent() != null:
                        attach.get_parent().remove_child(attach)
                _box.add_child(attach)
                # keep the canonical order: content right after the
                # collapse bar
                _box.move_child(attach, 2)
        if detach.get_parent() == _box:
                _box.remove_child(detach)
        attach.visible = true
        detach.visible = false


## Strips (row) vs lists inside the scroll: the scroll holds EXACTLY
## ONE content container at a time.
func _use_strip(strip_on: bool) -> void:
        if _scroll == null or _row == null or _list == null:
                return
        var attach: Node = _row if strip_on else _list
        var detach: Node = _list if strip_on else _row
        if attach.get_parent() != _scroll:
                if attach.get_parent() != null:
                        attach.get_parent().remove_child(attach)
                _scroll.add_child(attach)
        if detach.get_parent() == _scroll:
                _scroll.remove_child(detach)
        attach.visible = true
        detach.visible = false
        if strip_on:
                _scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
                _scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
        else:
                _scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
                _scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO


## Refreshes the visibility of every sub-panel from the live state
## (called after a mode switch AND after expanding a collapsed popup -
## the old expand branch never restored the content, which was the
## "uncollapsed popup hides all card thumbnails and confirmation
## button" bug).
func _refresh_sub_panels() -> void:
        if _collapsed:
                return
        _scroll.visible = not _top_anchored
        _actions.visible = _top_anchored
        _note_box.visible = _note_visible and not _note.text.is_empty()
        _footer.visible = _footer_visible
        _pass_button.visible = _pass_visible
        _title_art.visible = _title_art.texture != null
        _chevron.visible = allow_collapse


func _set_note(note: String) -> void:
        if note.is_empty():
                _note_visible = false
        else:
                _note.text = note
                _note_visible = true
        if not _collapsed:
                _note_box.visible = _note_visible


## The title chip: the "card of that action" thumbnail beside the title
## (small size - the player keeps eyes on what they are acting with
## through a selection / zone popup).
func set_title_art(tex: Texture2D) -> void:
        if tex == null:
                _title_art.texture = null
                _title_art.visible = false
                return
        _title_art.texture = tex
        _title_art.visible = not _collapsed


# ============================================================
# QUESTION MODES (the old prompt-bar flows)
# ============================================================

func show_text(text: String, note := "") -> void:
        _set_mode(Mode.MODE_TEXT, true)
        _title.text = text
        _set_note(note)
        visible = true
        _appear()
        _apply_placement()


func show_yes_no(text: String, note := "", art: Texture2D = null) -> void:
        _set_mode(Mode.MODE_YESNO, true)
        _title.text = text
        if art != null:
                _add_art_row(art)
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
        _apply_placement()


## Entries may carry a "texture" (+ optional "rotated" flag already
## baked into it by the caller) - such entries render as THUMBNAIL
## buttons (the monster position prompt shows the SAME card as
## face-up attack / defense-rotated / set-cover thumbnails); plain
## entries render as text buttons.
func show_buttons(text: String, buttons: Array, note := "",
                art: Texture2D = null) -> void:
        _set_mode(Mode.MODE_OPTION, true)
        _title.text = text
        if art != null:
                _add_art_row(art)
        for b in buttons:
                var tex: Texture2D = b.get("texture", null)
                if tex != null:
                        _add_thumbnail_button(b, tex)
                else:
                        _add_text_button(b)
        _set_note(note)
        visible = true
        _appear()
        _apply_placement()


## Multi-pick status ("Select 2 cards"): the running count plus the
## confirm / cancel buttons in the footer.
func show_pick_status(text: String, count: int, min_count: int,
                cancelable: bool, note := "", title_art: Texture2D = null) -> void:
        _set_mode(Mode.MODE_PICK_STATUS, true)
        _title.text = "%s  (%d/%d)" % [text, count, min_count]
        set_title_art(title_art)
        # the running count rides the TITLE (like the old prompt bar);
        # the Confirm / Cancel actions sit in the buttons row - the
        # card-list footer stays out of this mode
        _footer_visible = false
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
        _refresh_sub_panels()
        visible = true
        _apply_placement()


func hide_panel() -> void:
        _close()


## The art row above the question (the yes/no effect prompt's card) -
## TRACKED and freed with every reset (the old prompt bar leaked it:
## the round-44 "stuck thumbnail in any popup after" bug).
func _add_art_row(art: Texture2D) -> void:
        var holder := VBoxContainer.new()
        holder.alignment = BoxContainer.ALIGNMENT_CENTER
        holder.add_theme_constant_override("separation", 2)
        var rect := TextureRect.new()
        rect.texture = art
        rect.custom_minimum_size = Vector2(ART_W, ART_H)
        rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
        rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
        holder.add_child(rect)
        var row := HBoxContainer.new()
        row.alignment = BoxContainer.ALIGNMENT_CENTER
        row.mouse_filter = Control.MOUSE_FILTER_IGNORE
        row.add_child(holder)
        _box.add_child(row)
        # canonical order: the art row sits right after the collapse
        # bar (before the content slot)
        _box.move_child(row, 2)
        _art_rows.append(row)


func _add_thumbnail_button(b: Dictionary, tex: Texture2D) -> void:
        var holder := VBoxContainer.new()
        holder.add_theme_constant_override("separation", 2)
        holder.alignment = BoxContainer.ALIGNMENT_CENTER
        var btn := TextureButton.new()
        var rotated := bool(b.get("rotated", false))
        var w := ART_W if not rotated else ART_H
        var h := ART_H if not rotated else ART_W
        btn.custom_minimum_size = Vector2(w, h)
        btn.texture_normal = tex
        btn.ignore_texture_size = true
        btn.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
        btn.tooltip_text = str(b.get("label", ""))
        var idx := int(b.get("pressed_index", -1))
        btn.pressed.connect(func() -> void:
                option_picked.emit(idx)
                made_choice.emit()
        )
        holder.add_child(btn)
        var cap := Label.new()
        cap.text = str(b.get("label", ""))
        cap.add_theme_font_size_override("font_size", 11)
        cap.modulate = Color(1, 1, 1, 0.7)
        cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        holder.add_child(cap)
        _actions.add_child(holder)


func _add_text_button(b: Dictionary) -> void:
        var btn := Button.new()
        btn.text = str(b["label"])
        btn.disabled = bool(b.get("disabled", false))
        var idx := int(b.get("pressed_index", -1))
        btn.pressed.connect(func() -> void:
                option_picked.emit(idx)
                made_choice.emit()
        )
        _actions.add_child(btn)


func _add_action(label: String, handler: Callable, enabled := true) -> void:
        var btn := Button.new()
        btn.text = label
        btn.disabled = not enabled
        btn.pressed.connect(handler)
        _actions.add_child(btn)


# ============================================================
# CARD-LIST MODES (the old response-popup flows)
# ============================================================

## MSG_SELECT_CHAIN: the VERTICAL effect list - one row per
## activatable card (thumbnail left, name + location right). Click a
## row to SELECT it (gold frame + PICKED mark), then Confirm (or click
## the picked row again / press Enter) activates it; Pass stays in the
## header unless the activation is forced (the core rejects -1 then).
func open_chains(chains: Array, forced: bool, side_names: Dictionary,
                title := "", anchor := Vector2.ZERO, hand_band := Rect2(),
                title_art: Texture2D = null) -> void:
        _set_mode(Mode.MODE_CHAINS, false)
        _use_strip(false)
        _chain_pick = -1
        _footer_visible = true
        _cancel_btn.visible = false
        _pass_visible = not forced
        set_title_art(title_art)
        _title.text = title if title != "" else "A card can be activated in response"
        _set_note("This activation is forced - pick a card" if forced else "")
        _count_lbl.text = "Forced - pick an effect, then Confirm" if forced \
                        else "Pick an effect, then Confirm"
        for i in chains.size():
                var entry := _make_list_entry(i, chains[i], side_names)
                _list.add_child(entry)
        _centered = anchor == Vector2.ZERO
        _anchor = anchor
        _hand_band = hand_band
        _refresh_sub_panels()
        visible = true
        _appear()
        _apply_placement()


## MSG_SELECT_CARD / TRIBUTE / SUM: the horizontal card strip - every
## selectable card as a thumbnail (pile cards included), click to
## toggle the pick (min / max / cancelable respected), Confirm sends.
func open_select(cards: Array, min_n: int, max_n: int, cancelable: bool,
                side_names: Dictionary, title := "",
                anchor := Vector2.ZERO, hand_band := Rect2(), note := "",
                title_art: Texture2D = null) -> void:
        _set_mode(Mode.MODE_SELECT, false)
        _use_strip(true)
        _sel_min = maxi(1, min_n)
        _sel_max = maxi(_sel_min, max_n)
        set_title_art(title_art)
        _title.text = title if title != "" else "Select cards"
        _footer_visible = true
        _cancel_btn.visible = cancelable
        _set_note(note)
        for i in cards.size():
                var holder := _make_entry(i, cards[i], side_names)
                _row.add_child(holder)
        _centered = anchor == Vector2.ZERO
        _anchor = anchor
        _hand_band = hand_band
        _refresh_select_chrome()
        _refresh_sub_panels()
        visible = true
        _appear()
        _apply_placement()


## The pile activation pick (from a pile's context menu): ONE PICK IS
## THE ANSWER - clicking a thumbnail confirms the activation
## immediately. `entries` carry the index into the live prompt's
## chains list under `chain_index` - that is what the answer emits.
func open_activation_pick(entries: Array, title := "", note := "",
                title_art: Texture2D = null) -> void:
        _set_mode(Mode.MODE_ACTIVATE, false)
        _use_strip(true)
        _activate_entries = entries
        set_title_art(title_art)
        _title.text = title if title != "" else "Activate a card"
        _footer_visible = true
        _cancel_btn.visible = true
        _set_note(note)
        for i in entries.size():
                var holder := _make_entry(i, entries[i], {})
                _row.add_child(holder)
        _centered = true
        _anchor = Vector2.ZERO
        _hand_band = Rect2()
        _refresh_activate_chrome()
        _refresh_sub_panels()
        visible = true
        _appear()
        _apply_placement()


## MSG_SELECT_UNSELECT_CARD (the multi-round release selection: ritual
## tributes etc.): one thumbnail per selectable OR already-picked
## card; clicking ANY thumbnail answers that round immediately. The
## Finish button appears when the core would accept ending it.
func open_unselect_pick(entries: Array, min_n: int, max_n: int,
                can_finish: bool, title := "", note := "",
                title_art: Texture2D = null) -> void:
        _set_mode(Mode.MODE_UNSELECT, false)
        _use_strip(true)
        set_title_art(title_art)
        _title.text = title if title != "" else "Select cards to tribute / release"
        _footer_visible = true
        _confirm_btn.text = "Finish"
        _confirm_btn.visible = can_finish
        _confirm_btn.disabled = false
        _cancel_btn.visible = false
        var picked_n := 0
        for e in entries:
                if bool((e as Dictionary).get("picked", false)):
                        picked_n += 1
        _count_lbl.text = "%d picked - %s" % [picked_n,
                        ("need %d, up to %d" % [min_n, max_n]) if min_n > 0 else ("up to %d" % max_n)]
        _set_note(note)
        for i in entries.size():
                var holder := _make_entry(i, entries[i], {})
                _row.add_child(holder)
        _centered = true
        _anchor = Vector2.ZERO
        _hand_band = Rect2()
        _refresh_sub_panels()
        visible = true
        _appear()
        _apply_placement()


func is_open() -> bool:
        return visible


func activated_index() -> int:
        return _activated_index


func _close() -> void:
        visible = false
        _chain_pick = -1
        card_inspected.emit(0)


# ============================================================
# PICK STATE
# ============================================================

## SELECT mode: force an entry's picked state (the 3D board click
## toggled it - the popup mirrors).
func set_entry_selected(index: int, selected: bool) -> void:
        if not _select_mode:
                return
        if selected:
                _selected[index] = true
        else:
                _selected.erase(index)
        _refresh_entry(index)
        _refresh_select_chrome()


func selected_indices() -> Array:
        var out: Array = []
        for k in _selected:
                out.append(int(k))
        out.sort()
        return out


func _toggle(index: int) -> void:
        if _unselect_mode:
                # one card per round: the click IS the answer (pick or
                # un-pick) - the engine re-asks with updated lists
                unselect_entry_picked.emit(index)
                _close()
                return
        if _activate_mode:
                # ONE pick IS the confirmation - the answer carries the
                # entry's CHAIN INDEX into the live prompt's chains list
                if index >= 0 and index < _activate_entries.size():
                        var entry: Dictionary = _activate_entries[index]
                        _activated_index = index
                        activation_confirmed.emit(int(entry.get("chain_index", index)))
                        _close()
                return
        if not _select_mode:
                return
        if _selected.has(index):
                _selected.erase(index)
                selection_toggled.emit(index, false)
        else:
                if _selected.size() >= _sel_max:
                        return
                _selected[index] = true
                selection_toggled.emit(index, true)
        _refresh_entry(index)
        _refresh_select_chrome()
        if _selected.size() == _sel_max and _sel_max == _sel_min:
                # exact fill auto-confirms (same rule as the 3D flow)
                selection_confirmed.emit()
                _close()


## The CHAINS list's pick state - a row click SELECTS the effect (gold
## frame + PICKED mark, the footer's Confirm enables); a SECOND click
## on the selected row (or Confirm) activates it.
func _pick_chain(index: int) -> void:
        if _chain_pick == index:
                option_picked.emit(_chain_pick)
                _close()
                return
        _chain_pick = index
        _refresh_chain_chrome()


func _refresh_chain_chrome() -> void:
        for i in _list.get_child_count():
                var row := _list.get_child(i)
                var frame := row.get_meta("sel_frame", null) as Control
                if frame != null:
                        frame.visible = i == _chain_pick
                var mark := row.get_meta("sel_mark", null) as Control
                if mark != null:
                        mark.visible = i == _chain_pick
        _confirm_btn.disabled = _chain_pick < 0
        if _chain_pick >= 0:
                _count_lbl.text = "Effect picked - Confirm activates it"
        else:
                _count_lbl.text = "Pick an effect, then Confirm"


func _refresh_activate_chrome() -> void:
        if not _activate_mode:
                return
        _count_lbl.text = "%d picked - Confirm activates it" \
                        % (1 if _activated_index >= 0 else 0)
        _confirm_btn.disabled = _activated_index < 0


func _refresh_select_chrome() -> void:
        if not _select_mode:
                return
        _count_lbl.text = "%d / %d picked (need %d)" % [_selected.size(), _sel_max, _sel_min]
        _confirm_btn.disabled = _selected.size() < _sel_min


func _refresh_entry(index: int) -> void:
        var holder := _holders.get(index) as Control
        if holder == null:
                return
        var sel := _selected.has(index) \
                        or (_activate_mode and _activated_index == index)
        var frame := holder.get_meta("sel_frame", null) as Control
        if frame != null:
                frame.visible = sel
        var mark := holder.get_meta("sel_mark", null) as Control
        if mark != null:
                mark.visible = sel


## The shared confirm button: one handler routes every mode's answer.
func _on_confirm_pressed() -> void:
        if _unselect_mode:
                unselect_finished.emit()
        elif _activate_mode:
                # normally the pick already auto-confirmed - this is the
                # explicit / keyboard path
                if _activated_index >= 0 and _activated_index < _activate_entries.size():
                        var e: Dictionary = _activate_entries[_activated_index]
                        activation_confirmed.emit(int(e.get("chain_index", _activated_index)))
        elif mode == Mode.MODE_CHAINS:
                if _chain_pick >= 0:
                        option_picked.emit(_chain_pick)
        elif _select_mode:
                selection_confirmed.emit()
        _close()


# ============================================================
# ENTRIES
# ============================================================

## One selectable card for the STRIP: the art with a LOCATION BADGE
## overlaying the bottom of the thumbnail plus the card-state badges
## (negated / forbidden) centered on the art. In SELECT mode the
## thumbnail toggles the pick with a gold frame; in ACTIVATE /
## UNSELECT mode the click IS the answer.
func _make_entry(index: int, ref: Dictionary, side_names: Dictionary) -> Control:
        var code := int(ref.get("code", 0))
        var con := int(ref.get("con", 0))
        var loc := int(ref.get("loc", 0)) & ~C.LOCATION_OVERLAY
        var badge_text := "%s %s" % [str(side_names.get(con, "Their")),
                        C.location_name(loc)]

        var holder := Control.new()
        holder.custom_minimum_size = Vector2(ART_W, ART_H)

        var art := TextureRect.new()
        art.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        art.stretch_mode = TextureRect.STRETCH_SCALE
        # ROUND 44: the BLOCKING fetch - the art (or the cover when the
        # file is missing / fails) is on the entry before the popup
        # shows; no thumbnail ever arrives late
        art.texture = CardThumbnailLoader.get_texture_small_blocking(code)
        art.set_meta("code", code)
        holder.add_child(art)

        # card-state badges: ONE badge centered over the art at
        # thumbnail scale; extra badges stack in a column below the first
        var status := int(ref.get("status", 0))
        var state_badges := STATE_BADGES.badges_for_status(status)
        var by := 0.0
        for sb in state_badges:
                var icon := TextureRect.new()
                icon.texture = sb["texture"]
                icon.custom_minimum_size = Vector2(48, 48)
                icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
                icon.stretch_mode = TextureRect.STRETCH_SCALE
                icon.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
                icon.position = Vector2((ART_W - 48.0) * 0.5, (ART_H - 48.0) * 0.5 + by)
                icon.tooltip_text = str(sb.get("tooltip", ""))
                icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
                holder.add_child(icon)
                by += 54.0

        # the overlay badge at the BOTTOM of the thumbnail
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

        # the gold pick frame + a small check mark, hidden until picked
        var frame := _make_selection_frame()
        holder.add_child(frame)
        holder.set_meta("sel_frame", frame)
        var mark := Label.new()
        mark.text = "PICKED"
        mark.add_theme_font_size_override("font_size", 11)
        mark.modulate = Color(1.0, 0.82, 0.35)
        mark.visible = false
        mark.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
        mark.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        holder.add_child(mark)
        holder.set_meta("sel_mark", mark)

        var btn := Button.new()
        btn.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        btn.flat = true
        var tip_lbl := "Pick %s (%s)" % [_card_name(code), badge_text]
        if _activate_mode:
                tip_lbl = "Activate %s (%s)" % [_card_name(code), badge_text]
        elif _unselect_mode:
                if bool(ref.get("picked", false)):
                        tip_lbl = "Take %s back (%s)" % [_card_name(code), badge_text]
                else:
                        tip_lbl = "Tribute / release %s (%s)" % [_card_name(code), badge_text]
        btn.tooltip_text = tip_lbl
        btn.pressed.connect(func() -> void:
                _toggle(index)
        )
        btn.mouse_entered.connect(func() -> void:
                if code != 0:
                        card_inspected.emit(code)
        )
        holder.add_child(btn)
        if _select_mode or _activate_mode or _unselect_mode:
                _holders[index] = holder
        # UNSELECT mode: already-picked entries render picked from the
        # start (gold frame + PICKED mark) - one click takes them back
        if _unselect_mode and bool(ref.get("picked", false)):
                frame.visible = true
                mark.visible = true
                mark.text = "PICKED - click to remove"
        return holder


## One effect-selection row of the CHAINS list: the card THUMBNAIL at
## the left (uniform size, with the location strip and the state
## badges) and the card name + owner/location lines at the right, all
## center-aligned. The row click SELECTS the effect (gold frame +
## PICKED mark) and the footer's CONFIRM button (or a second click on
## the picked row) activates it.
func _make_list_entry(index: int, ref: Dictionary, side_names: Dictionary) -> Control:
        var code := int(ref.get("code", 0))
        var con := int(ref.get("con", 0))
        var loc := int(ref.get("loc", 0)) & ~C.LOCATION_OVERLAY
        var badge_text := "%s %s" % [str(side_names.get(con, "Their")),
                        C.location_name(loc)]

        # the outer plain Control: its FULL-RECT anchors children (the
        # content HBox + the click button) are NOT container-managed, so
        # the button genuinely covers the whole row
        var outer := Control.new()
        outer.custom_minimum_size = Vector2(430.0, ART_H)
        var hbox := HBoxContainer.new()
        hbox.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        hbox.add_theme_constant_override("separation", 12)
        hbox.alignment = BoxContainer.ALIGNMENT_CENTER
        outer.add_child(hbox)

        # the thumbnail (with the location strip, like the strip entries)
        var holder := Control.new()
        holder.custom_minimum_size = Vector2(ART_W, ART_H)
        var art := TextureRect.new()
        art.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        art.stretch_mode = TextureRect.STRETCH_SCALE
        art.texture = CardThumbnailLoader.get_texture_small_blocking(code)
        art.set_meta("code", code)
        holder.add_child(art)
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
        hbox.add_child(holder)

        # the name + owner/location block at the right
        var text_box := VBoxContainer.new()
        text_box.alignment = BoxContainer.ALIGNMENT_CENTER
        text_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        var name_lbl := Label.new()
        name_lbl.text = _card_name(code)
        name_lbl.add_theme_font_size_override("font_size", 14)
        name_lbl.clip_text = true
        name_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
        text_box.add_child(name_lbl)
        var loc_lbl := Label.new()
        loc_lbl.text = badge_text
        loc_lbl.add_theme_font_size_override("font_size", 11)
        loc_lbl.modulate = Color(1, 1, 1, 0.55)
        text_box.add_child(loc_lbl)
        hbox.add_child(text_box)

        # the gold pick frame + PICKED mark on the row
        var frame := _make_selection_frame()
        outer.add_child(frame)
        outer.set_meta("sel_frame", frame)
        var mark := Label.new()
        mark.text = "PICKED - Confirm to activate"
        mark.add_theme_font_size_override("font_size", 11)
        mark.modulate = Color(1.0, 0.82, 0.35)
        mark.visible = false
        mark.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
        mark.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        outer.add_child(mark)
        outer.set_meta("sel_mark", mark)

        # the whole row is the option: hover inspects, click SELECTS
        var btn := Button.new()
        btn.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        btn.flat = true
        btn.tooltip_text = "Activate %s (%s)" % [_card_name(code), badge_text]
        btn.pressed.connect(func() -> void:
                _pick_chain(index)
        )
        btn.mouse_entered.connect(func() -> void:
                if code != 0:
                        card_inspected.emit(code)
        )
        outer.add_child(btn)
        return outer


func _make_selection_frame() -> Control:
        var panel := PanelContainer.new()
        var style := StyleBoxFlat.new()
        style.bg_color = Color(1.0, 0.82, 0.35, 0.0)
        style.set_border_width_all(3)
        style.set_corner_radius_all(8)
        style.border_color = Color(1.0, 0.82, 0.35, 0.95)
        panel.add_theme_stylebox_override("panel", style)
        panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
        panel.visible = false
        panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        return panel


func _card_name(code: int) -> String:
        var data := CardDatabase.get_card(code)
        if data.is_empty():
                return "Card %d" % code
        return str(data.get("name", "Card %d" % code))


# ============================================================
# COLLAPSE (park the popup as a slim bar at the view center)
# ============================================================

func _toggle_collapse() -> void:
        if not allow_collapse:
                return
        _collapsed = not _collapsed
        _apply_collapse()


func _apply_collapse() -> void:
        if _chevron == null or _collapse_bar == null:
                return
        if _collapsed:
                # EVERYTHING hides except the slim bar - title, chip,
                # Pass, the content (thumbnails included), note, footer
                _title.visible = false
                _title_art.visible = false
                _pass_button.visible = false
                _chevron.visible = false
                _scroll.visible = false
                _actions.visible = false
                _note_box.visible = false
                _footer.visible = false
                _collapse_title.text = _short_title()
                _collapse_bar.visible = true
                _collapse_title.visible = not _collapse_title.text.is_empty()
                custom_minimum_size = Vector2(0, 0)
                reset_size()
                set_anchors_and_offsets_preset(Control.PRESET_CENTER,
                                Control.PRESET_MODE_MINSIZE)
                _shrink_deferred()
        else:
                # ROUND 44 FIX: expand restores EVERYTHING the collapse
                # hid - the old response popup's expand branch only
                # brought back the title / Pass / chevron, leaving the
                # content (all thumbnails!) and the confirm footer
                # hidden forever ("a popup when uncollapsed is hidding
                # all card thumbails and conformation button")
                _title.visible = true
                _collapse_bar.visible = false
                _refresh_sub_panels()
                _apply_placement()


func _uncollapse() -> void:
        if _collapsed:
                _collapsed = false
                _apply_collapse()


## The reset_size + center preset needs the children's minimum sizes
## to have propagated - run it once more a frame later.
func _shrink_deferred() -> void:
        var doit := func() -> void:
                if not _collapsed or not is_instance_valid(self):
                        return
                custom_minimum_size = Vector2(0, 0)
                reset_size()
                set_anchors_and_offsets_preset(Control.PRESET_CENTER,
                                Control.PRESET_MODE_MINSIZE)
        await get_tree().process_frame
        doit.call_deferred()


func _short_title() -> String:
        if _title == null:
                return ""
        var t := _title.text
        if t.length() > 26:
                return t.substr(0, 26) + "..."
        return t


# ============================================================
# PLACEMENT
# ============================================================

## Sizes + places the popup for its current mode. Question modes sit
## TOP-CENTER (the old prompt bar slot under the status line);
## card-list modes size to their content (the row / list min width,
## capped at the pane) and sit NEAR the anchor (never over the acting
## player's hand band, always fully inside the pane) or centered.
func _apply_placement() -> void:
        if not visible:
                return
        var pane := get_parent_control()
        if pane == null:
                return
        custom_minimum_size = Vector2(0, 0)
        if _top_anchored:
                reset_size()
                set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP,
                                Control.PRESET_MODE_MINSIZE)
                grow_horizontal = Control.GROW_DIRECTION_BOTH
                offset_top = 66.0
                _shrink_top_deferred()
                return
        # card-list modes: expand with the content, clamped at the pane
        var max_w := pane.size.x - 48.0
        if _list.get_parent() == _scroll:
                # LIST mode: the width hugs the list rows (capped at the
                # pane), the height hugs the rows capped with scroll
                var list_w := _list.get_combined_minimum_size().x + 24.0 + 14.0
                var max_h := maxf(160.0, pane.size.y - 148.0)
                var list_h := minf(_list.get_combined_minimum_size().y + 84.0, max_h)
                custom_minimum_size = Vector2(minf(maxf(list_w, 340.0), max_w), list_h)
                size = custom_minimum_size
        else:
                # ROW content + panel margins + scrollbar allowance
                var content_w := _row.get_combined_minimum_size().x + 24.0 + 14.0
                custom_minimum_size = Vector2(minf(content_w, max_w), 0)
                size = Vector2(custom_minimum_size.x, 0)
        _place_deferred(pane)


## Waits for the children's minimum sizes, then positions (centered /
## near-anchor). Two frames - the size then the position.
func _place_deferred(pane: Control) -> void:
        await get_tree().process_frame
        if not visible or pane != get_parent_control():
                return
        if _centered:
                position = (pane.size - size) * 0.5 + Vector2(0, -20)
                _push_off_hand_band(pane)
        else:
                position = _smart_position(pane)


func _shrink_top_deferred() -> void:
        await get_tree().process_frame
        if not is_instance_valid(self) or not visible or _top_anchored != true:
                return
        custom_minimum_size = Vector2(0, 0)
        reset_size()
        set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP,
                        Control.PRESET_MODE_MINSIZE)
        offset_top = 66.0


## Near-anchor placement: try to sit the popup by the anchor (below it
## when the anchor is in the top half of the pane, above it otherwise),
## then resolve overlaps with the acting player's hand band and the
## pane edges. Everything stays fully inside the pane with an 8px
## margin.
func _smart_position(pane: Control) -> Vector2:
        var pane_size := pane.size
        var margin := 8.0
        var pos := Vector2(_anchor.x - size.x * 0.5, _anchor.y + 46.0)
        if _anchor.y > pane_size.y * 0.5:
                # anchor sits low (near the hand / bottom piles): place
                # the popup ABOVE the anchor so it never covers it
                pos = Vector2(_anchor.x - size.x * 0.5, _anchor.y - size.y - 46.0)
        pos.x = clampf(pos.x, margin, pane_size.x - size.x - margin)
        pos.y = clampf(pos.y, margin, pane_size.y - size.y - margin)
        # keep the acting player's hand strip clear
        if _hand_band.has_area():
                var rect := Rect2(pos, size)
                if rect.intersects(_hand_band):
                        var above := _hand_band.position.y - size.y - margin
                        if above >= margin:
                                pos.y = above
                        else:
                                pos.y = margin
                                var room := _hand_band.position.y - margin
                                if size.y <= room:
                                        pos.y = margin + maxf(0.0, _hand_band.position.y - margin - size.y)
        pos.x = clampf(pos.x, margin, pane_size.x - size.x - margin)
        pos.y = clampf(pos.y, margin, maxf(margin, pane_size.y - size.y - margin))
        return pos


## Centered placement variant: if the centered rect covers the hand
## band, slide it up until it clears (or hits the pane top).
func _push_off_hand_band(pane: Control) -> void:
        if not _hand_band.has_area():
                return
        var rect := Rect2(position, size)
        if rect.intersects(_hand_band):
                var margin := 8.0
                var above := _hand_band.position.y - size.y - margin
                position = Vector2(position.x, clampf(above, margin,
                                pane.size.y - size.y - margin))


# ============================================================
# FEEDBACK
# ============================================================

## popup_appear: fade-in (reference screen_vfx "popup_appear").
func _appear() -> void:
        modulate = Color(1, 1, 1, 0)
        var tw := create_tween()
        tw.tween_property(self, "modulate:a", 1.0, 0.12)
