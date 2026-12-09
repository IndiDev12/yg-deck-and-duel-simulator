# popup/layout.gd
# The LAYOUT module of the duel popup (split out of duel_popup.gd,
# ZERO behavior change): the collapse-to-slim-bar flow (park at the
# view center, expand restores everything), the ROUND 45 centered
# placement (size to content, four deferred centering passes) and the
# appear fade-in. All state lives on the DuelPopup view - the module
# only carries behavior; cross-module and root calls route through
# the view's delegators.
class_name PopupLayout
extends RefCounted

var view: DuelPopup


func _init(v: DuelPopup) -> void:
		view = v


# ============================================================
# COLLAPSE (park the popup as a slim bar at the view center)
# ============================================================

func _toggle_collapse() -> void:
		if not view.allow_collapse:
				return
		view._collapsed = not view._collapsed
		_apply_collapse()


func _apply_collapse() -> void:
		if view._chevron == null or view._collapse_bar == null:
				return
		if view._collapsed:
				# EVERYTHING hides except the slim bar - title, Pass, the
				# content (thumbnails included), note, footer
				view._title.visible = false
				view._pass_button.visible = false
				view._chevron.visible = false
				view._scroll.visible = false
				view._actions.visible = false
				view._note_box.visible = false
				view._footer.visible = false
				# ROUND 47: ALL card thumbnails hide at collapse - the
				# question-mode ART ROWS (the yes/no effect card) and the
				# title chip too, not just the scroll's strip
				for art_row in view._art_rows:
						if art_row != null and is_instance_valid(art_row):
								(art_row as Control).visible = false
				if view._title_chip != null and is_instance_valid(view._title_chip):
						view._title_chip.visible = false
				if view._bar_row != null:
						view._bar_row.visible = false
				# ROUND 52: the strip bar's HBox hides with the collapse too
				# (the bar IS the popup's content in that mode; the chevron is
				# normally hidden there, this is the keyboard / safety path)
				if view._row != null and view._row.has_meta("bar_root"):
						var sb := view._row.get_meta("bar_root", null) as Control
						if sb != null and is_instance_valid(sb):
								sb.visible = false
				view._collapse_title.text = _short_title()
				view._collapse_bar.visible = true
				view._collapse_title.visible = not view._collapse_title.text.is_empty()
				view.custom_minimum_size = Vector2(0, 0)
				view.reset_size()
				# ROUND 45: direct positioning (no anchor presets - the
				# popup keeps its default anchors and is placed by
				# position/size, exactly like _apply_placement)
				var pane_c := view.get_parent_control()
				if pane_c != null:
						view.position = (pane_c.size - view.size) * 0.5
				_shrink_deferred()
		else:
				# ROUND 44 FIX: expand restores EVERYTHING the collapse
				# hid - the old response popup's expand branch only
				# brought back the title / Pass / chevron, leaving the
				# content (all thumbnails!) and the confirm footer
				# hidden forever ("a popup when uncollapsed is hidding
				# all card thumbials and conformation button")
				view._title.visible = true
				view._collapse_bar.visible = false
				view._refresh_sub_panels()
				_apply_placement()


func _uncollapse() -> void:
		if view._collapsed:
				view._collapsed = false
				_apply_collapse()


## The reset_size + centering needs the children's minimum sizes
## to have propagated - run it once more a frame later.
func _shrink_deferred() -> void:
		var doit := func() -> void:
				if not view._collapsed or not is_instance_valid(view):
						return
				view.custom_minimum_size = Vector2(0, 0)
				view.reset_size()
				var pane_c := view.get_parent_control()
				if pane_c != null:
						view.position = (pane_c.size - view.size) * 0.5
		await view.get_tree().process_frame
		doit.call_deferred()


func _short_title() -> String:
		if view._title == null:
				return ""
		var t := view._title.text
		if t.length() > 26:
				return t.substr(0, 26) + "..."
		return t


# ============================================================
# PLACEMENT
# ============================================================

## ROUND 45: EVERY popup sits EXACTLY CENTERED in the view - the old
## smart positioning (top-center question slots, near-anchor
## card-list placement, hand-band avoidance) is fully RETIRED (the
## user's "should be all popups centered at the view..remove totally
## the smart positioning"). The popup sizes to its content (width and
## height both clamped to the pane; the scroll engages past the clamp)
## and then centers on the pane. Two deferred passes let the
## children's minimum sizes propagate before the final centering.
func _apply_placement() -> void:
		if not view.visible:
				return
		var pane := view.get_parent_control()
		if pane == null:
				return
		view.custom_minimum_size = Vector2(0, 0)
		view.reset_size()
		_center_now(pane)
		_center_deferred(pane)


## Sizes the popup to its (clamped) content and centers it on the pane.
## ROUND 47: the title stays UNWRAPPED so the popup expands HORIZONTALLY
## with it; only a title line wider than the pane wraps (last resort -
## the old WORD_SMART default grew tall popups for long yes/no questions,
## the owner's "its contents only determine the popup height").
## ROUND 48: every pass ZEROES the custom minimum BEFORE measuring - the
## previous pass's custom_minimum_size used to PIN the measurement (the
## natural min could never shrink below it), so a mode switch that
## REMOVED content (the place bar hiding the chrome, a yes/no after a
## tall select) kept the OLD height forever: "popup expanded in height,
## should be tightened where its contents only determine the popup
## height". With the zero-reset the deferred passes track the natural
## min as it settles and the popup ends at its CONTENT size.
func _center_now(pane: Control) -> void:
		var max_w := pane.size.x - 48.0
		var max_h := pane.size.y - 24.0
		if view._title != null and view._title.autowrap_mode != TextServer.AUTOWRAP_OFF:
				view._title.autowrap_mode = TextServer.AUTOWRAP_OFF
		view.custom_minimum_size = Vector2(0, 0)
		var want := view.get_combined_minimum_size()
		if want.x > max_w and view._title != null:
				view._title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
				want = view.get_combined_minimum_size()
		view.custom_minimum_size = Vector2(minf(want.x, max_w), minf(want.y, max_h))
		view.size = view.custom_minimum_size
		view.position = (pane.size - view.size) * 0.5


## One frame later (children laid out, textures sized): re-solve the
## content minimum, re-clamp and re-center. A second pass two frames
## in catches late minimum-size propagation (the round-45 report:
## the selection popup's inner content box rendering collapsed).
## ROUND 48: FOUR passes - a mode switch that hides chrome / frees
## content needs a couple of container-sort round trips before the
## natural minimum settles; two passes left the popup at the stale
## tall size (the place bar measured 263px for a 63px bar).
func _center_deferred(pane: Control) -> void:
		var last := Vector2(-1.0, -1.0)
		for _i in 4:
				await view.get_tree().process_frame
				if not is_instance_valid(view) or not view.visible \
								or pane != view.get_parent_control():
						return
				_center_now(pane)
				# the min settled (two identical measurements) - done
				if view.size == last:
						break
				last = view.size


# ============================================================
# FEEDBACK
# ============================================================

## popup_appear: fade-in (reference screen_vfx "popup_appear").
func _appear() -> void:
		view.modulate = Color(1, 1, 1, 0)
		var tw := view.create_tween()
		tw.tween_property(view, "modulate:a", 1.0, 0.12)
