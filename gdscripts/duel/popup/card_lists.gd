# popup/card_lists.gd
# The CARD-LIST MODES module of the duel popup (split out of
# duel_popup.gd, ZERO behavior change - the old response-popup flows):
# the CHAINS thumbnail strip, the SELECT card strip, the pile
# ACTIVATION pick, the UNSELECT release pick and its compact bar, the
# open / close state queries, and the late-thumbnail art swap. All
# state lives on the DuelPopup view - the module only carries
# behavior; cross-module and root calls route through the view's
# delegators.
class_name PopupCardLists
extends RefCounted

var view: DuelPopup


func _init(v: DuelPopup) -> void:
		view = v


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
		view._set_mode(view.Mode.MODE_CHAINS, false)
		# ROUND 49: the chains list is a HORIZONTAL THUMBNAIL STRIP now -
		# ONLY the card thumbnails (the round-48 vertical rows carried a
		# name title + subtitle beside each thumbnail; the owner: "should
		# be only card's thumbnail, shouldnot be name title nor subtitle
		# beside it, so should be only at least one centered card
		# thumbnail, in hbox that in horizontal scroll in case numbe of
		# thumbnails exceed the width of the popup"). The strip centers
		# its thumbnails and scrolls horizontally past the popup width -
		# the exact SELECT-strip behavior.
		view._use_strip(true)
		view._chain_pick = -1
		# ROUND 45: an EMPTY chains list hides the whole picking section
		# (the scroll strip AND the confirm footer) - there is nothing to
		# pick, so the popup reads as a plain "may respond" window with
		# its Pass button (the user's "if doesnt actually have effect or
		# card to activate, should be section of picking card(s) be
		# hiddin where currently makes player confused"). Pass stays
		# available even when forced - with no pickable effect it is the
		# only sane answer.
		view._content_visible = not chains.is_empty()
		view._footer_visible = view._content_visible
		view._cancel_btn.visible = false
		view._pass_visible = not forced or not view._content_visible
		view.set_title_art(title_art)
		view._title.text = title if title != "" else "A card can be activated in response"
		if chains.is_empty():
				view._set_note("No cards or effects to activate" if not forced \
								else "No activatable effect - pass")
		else:
				view._set_note("This activation is forced - pick a card" if forced else "")
		view._count_lbl.text = "Forced - pick an effect, then Confirm" if forced \
						else "Pick an effect, then Confirm"
		for i in chains.size():
				# ROUND 49: the plain STRIP entry - art + state badges +
				# location strip + gold pick frame, nothing else. The
				# click routes to _pick_chain through _make_entry's
				# chains branch (a pick SELECTS, a second pick activates).
				var entry := view._make_entry(i, chains[i], side_names)
				view._row.add_child(entry)
		view._refresh_sub_panels()
		view.visible = true
		view._appear()
		view._apply_placement()


## MSG_SELECT_CARD / TRIBUTE / SUM: the horizontal card strip - every
## selectable card as a thumbnail (pile cards included), click to
## toggle the pick (min / max / cancelable respected), Confirm sends.
func open_select(cards: Array, min_n: int, max_n: int, cancelable: bool,
				side_names: Dictionary, title := "",
				anchor := Vector2.ZERO, hand_band := Rect2(), note := "",
				title_art: Texture2D = null) -> void:
		view._set_mode(view.Mode.MODE_SELECT, false)
		view._use_strip(true)
		# ROUND 51/52: the ONE-ROW THIN BAR - "let popups of picking field
		# cards even thinner, all its items in hbox and centered to
		# view": the compact title, the thumbnail strip and the running
		# count + Cancel + Confirm all sit in the ONE bar HBox (no
		# header row, no note row, no footer row, NO sub-vbox - the
		# popup's height is exactly one COMPACT 96x140 thumbnail).
		# ROUND 52 fixes the round-51 regressions:
		#   - the thumbnails' scroll had NO width driver (the popup
		#     collapsed into a narrow sliver - "u broke thumbnails"):
		#     the scroll now carries a content-derived MIN WIDTH,
		#     clamped to the pane's edge;
		#   - the title / count / Cancel / Confirm rode INSIDE the
		#     scroll (they scrolled away with the strip): they are
		#     PINNED in the bar, only the thumbnails scroll.
		view._strip_bar_mode = true
		view._sel_min = maxi(1, min_n)
		view._sel_max = maxi(view._sel_min, max_n)
		view.set_title_art(title_art)
		view._footer_visible = false
		view._cancel_btn.visible = false
		view._set_note("")
		for i in cards.size():
				var holder := view._make_entry(i, cards[i], side_names)
				view._row.add_child(holder)
		# ---- the ONE bar HBox: [title] [thumbs' scroll] [count] [Cancel] [Confirm]
		var bar := HBoxContainer.new()
		bar.alignment = BoxContainer.ALIGNMENT_CENTER
		bar.add_theme_constant_override("separation", 10)
		var bar_title := Label.new()
		bar_title.text = title if title != "" else "Select cards"
		bar_title.add_theme_font_size_override("font_size", 13)
		bar_title.modulate = Color(1.0, 0.9, 0.6, 0.9)
		bar_title.clip_text = true
		bar_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		bar_title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		bar_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
		if not note.is_empty():
				bar_title.tooltip_text = note
		bar.add_child(bar_title)
		# the shared scroll (holding the thumbnail strip) moves INTO the
		# bar - only the THUMBNAILS scroll; the chrome stays pinned
		if view._scroll.get_parent() != null:
				view._scroll.get_parent().remove_child(view._scroll)
		bar.add_child(view._scroll)
		var bar_count := Label.new()
		bar_count.add_theme_font_size_override("font_size", 13)
		bar_count.modulate = Color(1.0, 0.9, 0.6)
		bar_count.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		bar_count.mouse_filter = Control.MOUSE_FILTER_IGNORE
		bar.add_child(bar_count)
		view._row.set_meta("bar_count", bar_count)
		if cancelable:
				var bar_cancel := Button.new()
				bar_cancel.text = "Cancel"
				bar_cancel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				bar_cancel.pressed.connect(func() -> void:
						view.selection_cancel_requested.emit()
						view._close()
				)
				bar.add_child(bar_cancel)
		var bar_confirm := Button.new()
		bar_confirm.text = "Confirm"
		bar_confirm.disabled = true
		bar_confirm.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		bar_confirm.pressed.connect(func() -> void:
				view._on_confirm_pressed()
		)
		bar.add_child(bar_confirm)
		view._row.set_meta("bar_confirm", bar_confirm)
		view._row.set_meta("bar_root", bar)
		# the scroll's MIN WIDTH: the whole strip when it fits, else the
		# pane's width MINUS the pinned chrome (title + count + Cancel +
		# Confirm + margins) - the horizontal scroll engages past it and
		# the bar itself never overflows the pane
		var pane := view.get_parent_control()
		var avail := (pane.size.x - 64.0) if pane != null else 1140.0
		var chrome_w := 150.0 + 64.0 + (96.0 if cancelable else 0.0) + 104.0
		var thumbs_w := float(cards.size()) * (view.COMPACT_W + 10.0) - 10.0
		view._scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		view._scroll.custom_minimum_size = Vector2(
						clampf(thumbs_w, 96.0, maxf(avail - chrome_w, 192.0)), 0.0)
		# the bar replaces the content slot in the popup's box
		view._box.add_child(bar)
		view._box.move_child(bar, 2)
		view._refresh_select_chrome()
		view._refresh_sub_panels()
		view.visible = true
		view._appear()
		view._apply_placement()


## The pile activation pick (from a pile's context menu): ONE PICK IS
## THE ANSWER - clicking a thumbnail confirms the activation
## immediately. `entries` carry the index into the live prompt's
## chains list under `chain_index` - that is what the answer emits.
func open_activation_pick(entries: Array, title := "", note := "",
				title_art: Texture2D = null) -> void:
		view._set_mode(view.Mode.MODE_ACTIVATE, false)
		view._use_strip(true)
		view._activate_entries = entries
		view.set_title_art(title_art)
		view._title.text = title if title != "" else "Activate a card"
		view._footer_visible = true
		view._cancel_btn.visible = true
		view._set_note(note)
		for i in entries.size():
				var holder := view._make_entry(i, entries[i], {})
				view._row.add_child(holder)
		view._refresh_activate_chrome()
		view._refresh_sub_panels()
		view.visible = true
		view._appear()
		view._apply_placement()


## MSG_SELECT_UNSELECT_CARD (the multi-round release selection: ritual
## tributes etc.): one thumbnail per selectable OR already-picked
## card; clicking ANY thumbnail answers that round immediately. The
## Finish button appears when the core would accept ending it.
func open_unselect_pick(entries: Array, min_n: int, max_n: int,
				can_finish: bool, title := "", note := "",
				title_art: Texture2D = null) -> void:
		view._set_mode(view.Mode.MODE_UNSELECT, false)
		view._use_strip(true)
		view.set_title_art(title_art)
		view._title.text = title if title != "" else "Select cards to tribute / release"
		view._footer_visible = true
		view._confirm_btn.text = "Finish"
		view._confirm_btn.visible = can_finish
		view._confirm_btn.disabled = false
		view._cancel_btn.visible = false
		var picked_n := 0
		for e in entries:
				if bool((e as Dictionary).get("picked", false)):
						picked_n += 1
		view._count_lbl.text = "%d picked - %s" % [picked_n,
						("need %d, up to %d" % [min_n, max_n]) if min_n > 0 else ("up to %d" % max_n)]
		view._set_note(note)
		for i in entries.size():
				var holder := view._make_entry(i, entries[i], {})
				view._row.add_child(holder)
		view._refresh_sub_panels()
		view.visible = true
		view._appear()
		view._apply_placement()


func show_unselect_bar(text: String, picked: int, min_n: int, max_n: int,
				note := "") -> void:
		view._set_mode(view.Mode.MODE_PICK_STATUS, true)
		view._bar_mode = true
		view._unselect_bar_mode = true
		view._unselect_bar_base = text
		view._unselect_min = min_n
		view._unselect_max = max_n
		view._bar_confirm.text = "Finish"
		view._bar_title.text = "%s  (%d picked - need %d, up to %d)" % [text, picked, min_n, max_n]
		view._bar_msg.text = note
		view._refresh_sub_panels()
		view.visible = true
		view._appear()
		view._apply_placement()


## ROUND 48: the unselect BAR's live count (a board pick / un-pick
## landed).
func update_unselect_bar(picked: int) -> void:
		if not view._unselect_bar_mode:
				return
		view._bar_title.text = "%s  (%d picked - need %d, up to %d)" % [
						view._unselect_bar_base, picked, view._unselect_min, view._unselect_max]
		view._bar_confirm.disabled = picked < view._unselect_min


## ROUND 48: the bar is a different popup each open - reset the mode
## flag with the content (set in _set_mode via _clear_content would be
## too early; the open_* functions own their flags).
func _reset_bar_kinds() -> void:
		view._unselect_bar_mode = false


func is_open() -> bool:
		return view.visible


func activated_index() -> int:
		return view._activated_index


func _close() -> void:
		view.visible = false
		view._chain_pick = -1
		view.message_type = ""
		view.card_inspected.emit(0)


## ROUND 47: a thumbnail's art landed from the loader's worker thread -
## swap it onto every entry that still shows a cover for that code (the
## strip and the chains list entries; the pile viewer owns its own).
## Covers (missing art) never swap.
func _on_small_thumb(code: int, tex: Texture2D) -> void:
		if tex == null or tex == CardThumbnailLoader.DEFAULT_TEXTURE:
				return
		if not view.is_visible_in_tree():
				return
		for child in view._row.get_children():
				_apply_late_thumb(child, code, tex)
		for child in view._list.get_children():
				_apply_late_thumb(child, code, tex)


func _apply_late_thumb(root: Control, code: int, tex: Texture2D) -> void:
		for rect in root.find_children("*", "TextureRect", true, false):
				if rect.has_meta("code") and int(rect.get_meta("code")) == code:
						rect.texture = tex
