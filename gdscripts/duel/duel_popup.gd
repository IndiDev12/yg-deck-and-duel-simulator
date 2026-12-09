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
#       title row:  [title] [Pass] [collapse chevron]   (no thumbnail)
#       content:    the horizontal CARD STRIP or the vertical EFFECT
#                   LIST (one scroll, the inactive container detached)
#                   or the plain BUTTONS row (yes / no / options /
#                   the position prompt's thumbnail buttons)
#       note box:   the boxed hint line
#       footer:     the running count + Cancel + Confirm
#
# MODES (one per engine message family - see the Mode enum).
# COLLAPSE: the slim bar (short title + expand) parks at the view
# center; EVERYTHING else hides; expanding restores it all.
# `allow_collapse` is the per-instance switch.
# THUMBNAILS: every thumbnail slot uses CardThumbnailLoader's BLOCKING
# fetch, so the art (or the themed card COVER when the file is
# missing) is on the entry BEFORE the popup opens - the cover
# visualizes exactly where a card thumbnail sits and how it looks.
# TITLE: ROUND 45 - no thumbnail chip beside the title (any mode), the
# title never trims (autowrap), every popup centers EXACTLY in the view
# (the smart positioning is retired), an empty chains list hides the
# picking section, and the gold selection frame draws ON TOP of the
# entry's click button. The scene tags each popup with its OCG API
# message type (message_type) for the bottom-corner debug circle.
#
# MODULE SPLIT (this refactor, ZERO behavior change): the behavior
# lives in the gdscripts/duel/popup/ modules (RefCounted objects
# holding a `view` back-reference to this node) - popup/modes.gd
# (mode management), popup/questions.gd (question modes),
# popup/card_lists.gd (card-list modes), popup/pick_state.gd (pick
# state), popup/entries.gd (entry widgets) and popup/layout.gd
# (collapse / placement / feedback). The ROOT keeps the class header,
# the signals, the consts, ALL member state, the virtuals (_ready
# builds the chrome once) and one-line delegators for every moved
# method, so the external API (duel_scene.gd, the tests, the .tscn)
# is EXACTLY unchanged.
class_name DuelPopup
extends PanelContainer

# ---- question-mode signals (MSG_SELECT_YESNO / EFFECTYN / OPTION /
# ---- POSITION / the pick-status flow)
signal option_picked(index: int)
signal yes_no_picked(yes: bool)
signal cancel_pressed
signal confirm_pressed
signal made_choice
## ROUND 48: a purely informational notice (the hand-reveal confirm) -
## answered ONLY by its OK button, NEVER sent to the engine.
signal notice_confirmed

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

## The title chip API is RETAINED for compatibility but the chip is
## GONE (round 45): the "card of that action" thumbnail beside the
## title never shows anymore - the response / chains / select popups
## and the non-card action prompts all render the TITLE ALONE (the
## user's round-45 rules: the "other player may respond" popup and
## every picking / non-card-action popup carry no small thumbnail
## beside the title).
const ART_W := 132
const ART_H := 192
## ROUND 52: the COMPACT strip-bar entry size - the SELECT bar popup is
## "even thinner" (one 96x140 thumbnail tall instead of 132x192; the
## card keeps the true 59:86 aspect at a smaller scale).
const COMPACT_W := 96
const COMPACT_H := 140

const C := preload("res://gdscripts/duel/DuelConstants.gd")
# the card-state overlay badge generator (negated / forbidden textures)
const STATE_BADGES := preload("res://gdscripts/duel/duel_state_badges.gd")

# ---- the behavior modules (see the MODULE SPLIT note above); the
# ---- root preloads them and hands each one a `view` = self. The
# ---- modules NEVER preload this root - they type `view` through the
# ---- global class_name only, so there is no preload cycle.
const Modes := preload("res://gdscripts/duel/popup/modes.gd")
const Questions := preload("res://gdscripts/duel/popup/questions.gd")
const CardLists := preload("res://gdscripts/duel/popup/card_lists.gd")
const PickState := preload("res://gdscripts/duel/popup/pick_state.gd")
const Entries := preload("res://gdscripts/duel/popup/entries.gd")
const Layout := preload("res://gdscripts/duel/popup/layout.gd")

var modes: Modes
var questions: Questions
var card_lists: CardLists
var pick_state: PickState
var entries: Entries
var layout: Layout

## The collapse switch (the user's "switch of collapseability"): set
## false to pin the popup open (no chevron, no slim bar).
var allow_collapse := true

var _title: Label
var _pass_button: Button
var _chevron: Button
var _collapse_bar: HBoxContainer
var _collapse_title: Label
var _expand_button: Button
var _collapsed := false
var _pass_visible := false
## ROUND 45: false while a card-list popup has NOTHING to pick (an
## empty chains list) - the picking section (scroll + footer) stays
## hidden so the popup reads as a plain question instead of a
## confusing empty selection box.
var _content_visible := true

# ROUND 45: the OCG API message this popup was opened for (set by the
# scene right before it opens the popup; e.g. "MSG_SELECT_CHAIN (16)").
# The duel scene's bottom-corner debug circle reads it on hover so a
# popup type can be named in issue reports.
var message_type := ""
## ROUND 45: the human-readable name of the current Mode (for the
## debug circle's hover text).
var mode_name := ""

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

# ROUND 45: the smart-placement state is RETIRED - every popup
# centers exactly in the view (see _apply_placement). The open_*
# signatures still accept anchor / hand_band for compatibility;
# they are ignored.

# the question modes' art rows (freed on every reset - the round-44
# "stuck thumbnail" leak lived exactly here)
var _art_rows: Array = []

# ROUND 47: the small RELATED-CARD chip beside the title (OPTION /
# SELECT prompts carry the acting card the question came from) and the
# centered BAR layout of the zone (PLACE) prompt.
var _title_chip: TextureRect = null
var _bar_row: HBoxContainer = null
var _bar_title: Label = null
var _bar_msg: Label = null
var _bar_confirm: Button = null
var _bar_mode := false
## ROUND 51/52: the SELECT strip BAR mode - the whole picking popup is
## ONE horizontal row ([compact title][the thumbnail strip][count]
## [Cancel][Confirm], all in one HBox, centered to the view); the
## header row, the note row and the footer row are hidden (see
## popup/modes.gd / popup/card_lists.gd). ROUND 52: the action chrome
## (title / count / Cancel / Confirm) sits BESIDE the thumbnails'
## scroll INSIDE the bar HBox - pinned, never scrolled away.
var _strip_bar_mode := false
var _bar_base_title := ""
var _place_picked := 0
var _place_total := 1


func _init() -> void:
		modes = Modes.new(self)
		questions = Questions.new(self)
		card_lists = CardLists.new(self)
		pick_state = PickState.new(self)
		entries = Entries.new(self)
		layout = Layout.new(self)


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

		# ---- header: title + Pass + collapse chevron ----
		var header := HBoxContainer.new()
		header.add_theme_constant_override("separation", 8)
		_box.add_child(header)

		_title = Label.new()
		_title.add_theme_font_size_override("font_size", 16)
		_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_title.text = ""
		# ROUND 47: the title EXPANDS THE POPUP HORIZONTALLY - no autowrap
		# (a wrapped title grew the popup in HEIGHT, the owner's "seems
		# title text of popup wrapped, but let instead title text able to
		# expand the popup horizontally"). Wrapping returns ONLY when the
		# one-line title is wider than the pane itself (see _center_now).
		_title.autowrap_mode = TextServer.AUTOWRAP_OFF
		_title.custom_minimum_size = Vector2(0, 0)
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

		# ---- ROUND 47: the PLACE-prompt BAR ([title + msg] left, Confirm
		# right) - one horizontal row, not a tall panel ----
		_bar_row = HBoxContainer.new()
		_bar_row.add_theme_constant_override("separation", 14)
		_bar_row.visible = false
		_box.add_child(_bar_row)
		_box.move_child(_bar_row, 2)
		var bar_info := VBoxContainer.new()
		bar_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bar_info.add_theme_constant_override("separation", 2)
		_bar_row.add_child(bar_info)
		_bar_title = Label.new()
		_bar_title.add_theme_font_size_override("font_size", 15)
		_bar_title.modulate = Color(1.0, 0.9, 0.6)
		_bar_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
		bar_info.add_child(_bar_title)
		_bar_msg = Label.new()
		_bar_msg.add_theme_font_size_override("font_size", 12)
		_bar_msg.modulate = Color(1, 1, 1, 0.66)
		_bar_msg.autowrap_mode = TextServer.AUTOWRAP_OFF
		_bar_msg.clip_text = true
		_bar_msg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		bar_info.add_child(_bar_msg)
		_bar_confirm = Button.new()
		_bar_confirm.text = "Confirm"
		_bar_confirm.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_bar_confirm.pressed.connect(func() -> void:
				confirm_pressed.emit()
				made_choice.emit()
		)
		_bar_row.add_child(_bar_confirm)

		# ROUND 47: late thumbnail art swaps straight onto the entries (the
		# strip / list entries open on the cached-or-cover fetch; the worker
		# thread lands the real art here)
		if not CardThumbnailLoader.small_thumbnail_loaded.is_connected(_on_small_thumb):
				CardThumbnailLoader.small_thumbnail_loaded.connect(_on_small_thumb)


# ============================================================
# MODE MANAGEMENT (body: popup/modes.gd)
# ============================================================

func _set_mode(new_mode: Mode, top: bool) -> void:
		modes._set_mode(new_mode, top)


func _use_scroll(scroll_on: bool) -> void:
		modes._use_scroll(scroll_on)


func _use_strip(strip_on: bool) -> void:
		modes._use_strip(strip_on)


func _refresh_sub_panels() -> void:
		modes._refresh_sub_panels()


func _set_note(note: String) -> void:
		modes._set_note(note)


func set_title_art(tex: Texture2D) -> void:
		modes.set_title_art(tex)


func set_message_type(text: String) -> void:
		modes.set_message_type(text)


# ============================================================
# QUESTION MODES (the old prompt-bar flows; body: popup/questions.gd)
# ============================================================

func show_text(text: String, note := "") -> void:
		questions.show_text(text, note)


func show_yes_no(text: String, note := "", art: Texture2D = null) -> void:
		questions.show_yes_no(text, note, art)


func show_buttons(text: String, buttons: Array, note := "",
				art: Texture2D = null) -> void:
		questions.show_buttons(text, buttons, note, art)


func show_place_bar(text: String, note := "", total := 1) -> void:
		questions.show_place_bar(text, note, total)


func update_place_count(picked: int, total: int) -> void:
		questions.update_place_count(picked, total)


func show_pick_status(text: String, count: int, min_count: int,
				cancelable: bool, note := "", title_art: Texture2D = null) -> void:
		questions.show_pick_status(text, count, min_count, cancelable,
						note, title_art)


func show_notice(text: String, note := "", button := "OK") -> void:
		questions.show_notice(text, note, button)


func hide_panel() -> void:
		questions.hide_panel()


# ============================================================
# CARD-LIST MODES (the old response-popup flows; body:
# popup/card_lists.gd)
# ============================================================

func open_chains(chains: Array, forced: bool, side_names: Dictionary,
				title := "", anchor := Vector2.ZERO, hand_band := Rect2(),
				title_art: Texture2D = null) -> void:
		card_lists.open_chains(chains, forced, side_names, title, anchor,
						hand_band, title_art)


func open_select(cards: Array, min_n: int, max_n: int, cancelable: bool,
				side_names: Dictionary, title := "",
				anchor := Vector2.ZERO, hand_band := Rect2(), note := "",
				title_art: Texture2D = null) -> void:
		card_lists.open_select(cards, min_n, max_n, cancelable,
						side_names, title, anchor, hand_band, note,
						title_art)


func open_activation_pick(entries: Array, title := "", note := "",
				title_art: Texture2D = null) -> void:
		card_lists.open_activation_pick(entries, title, note, title_art)


func open_unselect_pick(entries: Array, min_n: int, max_n: int,
				can_finish: bool, title := "", note := "",
				title_art: Texture2D = null) -> void:
		card_lists.open_unselect_pick(entries, min_n, max_n, can_finish,
						title, note, title_art)


## ROUND 48: MSG_SELECT_UNSELECT_CARD at a REGULAR tribute (the owner:
## "shown at regular two monsters tribute summon.. just let it not
## shown as no need to show cards thumbnails selection popup for
## tributing cards from fields and hands"). When the min equals the max
## the thumbnail popup NEVER opens - the glowing board cards ARE the
## pick UI and the engine stops re-asking once the exact count is
## picked. When the range is open (min < max - release up to N) a
## compact centered BAR (the place-bar design, no thumbnails) carries
## the running count + the Finish button.
var _unselect_bar_mode := false
var _unselect_bar_base := ""
var _unselect_min := 0
var _unselect_max := 0


func show_unselect_bar(text: String, picked: int, min_n: int, max_n: int,
				note := "") -> void:
		card_lists.show_unselect_bar(text, picked, min_n, max_n, note)


func update_unselect_bar(picked: int) -> void:
		card_lists.update_unselect_bar(picked)


func _reset_bar_kinds() -> void:
		card_lists._reset_bar_kinds()


func is_open() -> bool:
		return card_lists.is_open()


func activated_index() -> int:
		return card_lists.activated_index()


func _close() -> void:
		card_lists._close()


func _on_small_thumb(code: int, tex: Texture2D) -> void:
		card_lists._on_small_thumb(code, tex)


# ============================================================
# PICK STATE (body: popup/pick_state.gd)
# ============================================================

func set_entry_selected(index: int, selected: bool) -> void:
		pick_state.set_entry_selected(index, selected)


func selected_indices() -> Array:
		return pick_state.selected_indices()


func _toggle(index: int) -> void:
		pick_state._toggle(index)


func _pick_chain(index: int) -> void:
		pick_state._pick_chain(index)


func _refresh_activate_chrome() -> void:
		pick_state._refresh_activate_chrome()


func _refresh_select_chrome() -> void:
		pick_state._refresh_select_chrome()


func _on_confirm_pressed() -> void:
		pick_state._on_confirm_pressed()


# ============================================================
# ENTRIES (body: popup/entries.gd)
# ============================================================

func _make_entry(index: int, ref: Dictionary, side_names: Dictionary) -> Control:
		return entries._make_entry(index, ref, side_names)


# ============================================================
# COLLAPSE (park the popup as a slim bar at the view center;
# body: popup/layout.gd)
# ============================================================

func _toggle_collapse() -> void:
		layout._toggle_collapse()


func _uncollapse() -> void:
		layout._uncollapse()


# ============================================================
# PLACEMENT (body: popup/layout.gd)
# ============================================================

func _apply_placement() -> void:
		layout._apply_placement()


# ============================================================
# FEEDBACK (body: popup/layout.gd)
# ============================================================

func _appear() -> void:
		layout._appear()
