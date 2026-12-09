# ROUND 52 verification probe - the fixes of the owner's round-5 list,
# checked against the LIVE duel scene:
#   1. OPTION VBOX: the text-option prompt renders as a VBOX of buttons
#      inside a VERTICAL SCROLL, centered vertically - and above all it
#      OPENS AT ALL (the round-51 `view._use_scroll` runtime crash at
#      questions.gd:78 aborted the popup and hung the duel)
#   2. OPTION THUMBNAILS: the position-style prompt (image options)
#      keeps the horizontal buttons row
#   3. SELECT STRIP BAR: the card-picking popup is ONE thin HBox row
#      ([title][thumbnail strip's scroll][count][Cancel][Confirm]),
#      compact 96x140 thumbnails, the chrome PINNED (never scrolled
#      away), the count / confirm gating live, and the whole bar dies
#      with the mode switch (no leak into the next popup)
#   4. DRAW TWO-PHASE: the drawn card lands past the row's RIGHT edge
#      (no pre-reserved empty slot / placeholder), the old cards stay
#      frozen during the flight, and the moment the flight completes
#      the RECENTER runs - the row ends centered
#   5. ADD TWO-PHASE: the same order for a move into the hand
#      (phase-1 append right, phase-2 resort directly after)
#   6. SHUFFLE RESORT: the privacy resort gathers EVERY card onto the
#      center pile BEFORE it deals (the deal never re-aims a card that
#      is still flying to the pile - the position leak), and the row
#      ends centered with every card at its own slot
#   godot --headless --path . res://tests/r52_ui_check.tscn
extends Node

const C := preload("res://gdscripts/duel/DuelConstants.gd")

var checks := 0
var failures: Array[String] = []
var scene: Control
var view: DuelView3D
var popup: DuelPopup


func _ready() -> void:
        print("[r52] probe ready")
        seed(20241209)
        get_window().size = Vector2i(1280, 720)
        for _i in 3:
                await get_tree().process_frame
        DuelSession.set_config({
                        "nickname": "R52Check",
                        "deck_name": "Gem-Knight",
                        "deck_path": ProjectSettings.globalize_path("res://deck/Gem-knight.ydk"),
                        "mode": "single",
                        "format": "GOAT",
                        "lp": 8000,
                        "hand": 5,
                        "draw": 1,
        })
        var packed: PackedScene = load("res://scenes/Duel.tscn")
        scene = packed.instantiate()
        get_tree().root.add_child.call_deferred(scene)
        for _i in 5:
                await get_tree().process_frame
        view = scene.view
        popup = scene.popup
        if view == null or popup == null:
                print("[r52] FAIL: no view/popup")
                get_tree().quit(1)
                return
        for _i in 120:
                await get_tree().process_frame
        _check_option_vbox()
        _check_option_thumbnails()
        _check_select_strip_bar()
        await _wait_hand_rest()
        await _check_draw_two_phase()
        await _check_add_two_phase()
        await _check_shuffle_resort()
        print("r52 checks: ", checks, " failures: ", failures.size())
        for f in failures:
                print("[r52] FAIL: ", f)
        print("RESULT: ", "PASS" if failures.is_empty() else "FAIL")
        get_tree().quit(0 if failures.is_empty() else 1)


func _eq(what: String, got, want) -> void:
        checks += 1
        var ok: bool = got == want
        if typeof(got) == typeof(1.0) and typeof(want) == typeof(1.0):
                ok = absf(got - want) < 0.25
        print("[r52] ", "ok  " if ok else "FAIL", " - ", what, " (got ", got, ")")
        if not ok:
                failures.append(what)


## Wait until no hand card of either side is animating (the opening deal
## settled), with a frame cap.
func _wait_hand_rest() -> void:
        for _i in 240:
                var any_anim := false
                for p in 2:
                        for card in (view.state.zones[p][C.LOCATION_HAND] as Array):
                                var v: DuelCardView = view._views.get(card, null)
                                if v != null and v.is_animating():
                                                any_anim = true
                                                break
                        if any_anim:
                                break
                if not any_anim:
                        break
                await get_tree().process_frame
        for _i in 10:
                await get_tree().process_frame


## 1. the OPTION vbox (this very check crashed the game in round 51:
##    show_buttons -> view._use_scroll -> "Nonexistent function")
func _check_option_vbox() -> void:
        popup.show_buttons("Select an option:", [
                        {"label": "Draw a card", "pressed_index": 0},
                        {"label": "Destroy a card", "pressed_index": 1},
                        {"label": "Special summon", "pressed_index": 2},
                        {"label": "Set the card", "pressed_index": 3},
        ], "probe note")
        _eq("option: the popup OPENED (no _use_scroll crash)", popup.visible, true)
        _eq("option: rendered through the scroll",
                        popup._scroll.get_parent() == popup._box, true)
        _eq("option: the buttons row is detached",
                        popup._actions.get_parent() != popup._box, true)
        _eq("option: the buttons live in the VBOX list",
                        popup._list.get_parent() == popup._scroll
                                        and popup._list.get_child_count() == 4, true)
        _eq("option: the list centers vertically",
                        popup._list.alignment == BoxContainer.ALIGNMENT_CENTER, true)
        _eq("option: the scroll is height-capped (vertical scroll past it)",
                        popup._scroll.custom_minimum_size.y <= 248.0
                                        and popup._scroll.custom_minimum_size.y >= 92.0, true)
        _eq("option: the first button answers index 0",
                        (popup._list.get_child(0) as Button).text == "Draw a card", true)
        popup._close()


## 2. the position-style OPTION (image options) keeps the HBox row
func _check_option_thumbnails() -> void:
        var tex: Texture2D = CardThumbnailLoader.DEFAULT_TEXTURE
        popup.show_buttons("Choose the position:", [
                        {"label": "Face-up Attack", "pressed_index": 1, "texture": tex},
                        {"label": "Set (Defense)", "pressed_index": 8, "texture": tex, "rotated": true},
        ])
        _eq("option thumbs: the buttons row carries the options",
                        popup._actions.get_parent() == popup._box
                                        and popup._actions.get_child_count() == 2, true)
        popup._close()


## 3. the SELECT strip bar: one thin HBox row, pinned chrome, compact thumbs
func _check_select_strip_bar() -> void:
        var cards := []
        for i in 4:
                        cards.append({"code": 7902349, "con": 0,
                                        "loc": C.LOCATION_MZONE, "seq": i, "status": 0})
        popup.open_select(cards, 1, 2, true, {0: "Your"}, "Select cards")
        _eq("select bar: the strip-bar mode is on", popup._strip_bar_mode, true)
        var bar: Control = popup._row.get_meta("bar_root", null)
        _eq("select bar: the ONE bar HBox exists", bar != null and bar is HBoxContainer, true)
        if bar == null:
                popup._close()
                return
        _eq("select bar: only the thumbnails scroll (the scroll rides INSIDE the bar)",
                        popup._scroll.get_parent() == bar, true)
        # [title][scroll][count][Cancel][Confirm] - the chrome is PINNED
        _eq("select bar: the bar is one row (title, scroll, count, cancel, confirm)",
                        bar.get_child_count() == 5, true)
        var first_holder: Control = popup._row.get_child(0)
        _eq("select bar: COMPACT 96x140 thumbnails (the thin bar)",
                        first_holder.custom_minimum_size.x == DuelPopup.COMPACT_W
                        and first_holder.custom_minimum_size.y == DuelPopup.COMPACT_H, true)
        _eq("select bar: the scroll has a real width (no sliver popup)",
                        popup._scroll.custom_minimum_size.x >= 192.0, true)
        # the live count + confirm gating (one pick of min 1)
        popup._toggle(1)
        var bar_count: Label = popup._row.get_meta("bar_count", null)
        var bar_confirm: Button = popup._row.get_meta("bar_confirm", null)
        _eq("select bar: the inline count updates",
                        bar_count != null and bar_count.text != "", true)
        _eq("select bar: the inline confirm wakes at the minimum",
                        bar_confirm != null and not bar_confirm.disabled, true)
        popup._close()
        # the bar dies with the mode switch - nothing leaks into the next popup
        popup.show_yes_no("Proceed?", "")
        _eq("select bar: the bar is gone after the mode switch",
                        not popup._row.has_meta("bar_root"), true)
        _eq("select bar: the scroll is back in the popup box",
                        popup._scroll.get_parent() == popup._box, true)
        popup._close()


## 4. the DRAW: phase 1 appends right (old cards frozen, no reserved
## slot), phase 2 re-centers the row the moment the deal completes
func _check_draw_two_phase() -> void:
        var state = scene.driver.state
        var hand0: Array = state.zones[0][C.LOCATION_HAND]
        var before := {}
        for card in hand0:
                var v: DuelCardView = view._views.get(card, null)
                if v != null:
                                before[card] = v.position
        var deck: Array = state.zones[0][C.LOCATION_DECK]
        if deck.is_empty() or hand0.is_empty():
                _eq("draw: enough cards", true, false)
                return
        var card = deck.pop_back()
        card.code = 7902349
        card.con = 0
        card.loc = C.LOCATION_HAND
        card.pos = C.POS_FACEUP_ATTACK
        card.seq = hand0.size()
        hand0.append(card)
        var ev := {"id": C.MSG_DRAW, "player": 0,
                        "cards": [{"code": card.code, "pos": card.pos}],
                        "_cards": [card]}
        view._pending_hand_cards.erase(card)
        view.animate_draw(ev)
        # mid-flight (~0.2s in): the OLD cards must not have moved - and
        # no empty slot ever opened inside the row (the new card flies to
        # a slot PAST the right edge, so the resting row is untouched)
        for _i in 13:
                await get_tree().process_frame
        var frozen := true
        for old_card in before:
                var v: DuelCardView = view._views.get(old_card, null)
                if v == null or (before[old_card] as Vector3).distance_to(v.position) > 0.01:
                                frozen = false
        _eq("draw: old cards frozen during the deal (no reserved slot)", frozen, true)
        var nv: DuelCardView = view._views.get(card, null)
        var max_old_x := -INF
        for old_card in before:
                var v2: DuelCardView = view._views.get(old_card, null)
                if v2 != null:
                                max_old_x = maxf(max_old_x, v2.position.x)
        _eq("draw: the new card flies PAST the right edge",
                        nv != null and nv.position.x > max_old_x, true)
        # the flight completes -> the RECENTER runs directly after
        for _i in 75:
                await get_tree().process_frame
        var moved := false
        for old_card in before:
                var v3: DuelCardView = view._views.get(old_card, null)
                if v3 != null and (before[old_card] as Vector3).distance_to(v3.position) > 0.02:
                                moved = true
        _eq("draw: the recenter ran right after the deal (phase 2)", moved, true)
        _eq("draw: the row ends CENTERED", _row_centered(0), true)
        # cleanup
        hand0.erase(card)
        deck.append(card)
        card.loc = C.LOCATION_DECK
        var cv: DuelCardView = view._views.get(card, null)
        if cv != null:
                cv.queue_free()
                view._views.erase(card)


## 5. the ADD (a move into the hand): the same two-phase order
func _check_add_two_phase() -> void:
        var state = scene.driver.state
        var hand0: Array = state.zones[0][C.LOCATION_HAND]
        var before := {}
        for card in hand0:
                var v: DuelCardView = view._views.get(card, null)
                if v != null:
                                before[card] = v.position
        var deck: Array = state.zones[0][C.LOCATION_DECK]
        if deck.is_empty() or hand0.is_empty():
                _eq("add: enough cards", true, false)
                return
        var card = deck.pop_back()
        card.code = 7902349
        card.con = 0
        card.loc = C.LOCATION_HAND
        card.pos = C.POS_FACEUP_ATTACK
        card.seq = hand0.size()
        hand0.append(card)
        var ev := {"id": C.MSG_MOVE, "player": 0, "code": card.code,
                        "from": {"con": 0, "loc": C.LOCATION_DECK, "seq": 0, "pos": 0},
                        "to": {"con": 0, "loc": C.LOCATION_HAND, "seq": card.seq,
                                        "pos": card.pos},
                        "reason": 0, "_card": card}
        view._pending_hand_cards.erase(card)
        view.animate_move(ev)
        for _i in 13:
                await get_tree().process_frame
        var frozen := true
        for old_card in before:
                var v: DuelCardView = view._views.get(old_card, null)
                if v == null or (before[old_card] as Vector3).distance_to(v.position) > 0.01:
                                frozen = false
        _eq("add: old cards frozen while the card flies (phase 1)", frozen, true)
        for _i in 80:
                await get_tree().process_frame
        var moved := false
        for old_card in before:
                var v2: DuelCardView = view._views.get(old_card, null)
                if v2 != null and (before[old_card] as Vector3).distance_to(v2.position) > 0.02:
                                moved = true
        _eq("add: the resort glide ran (phase 2)", moved, true)
        _eq("add: the row ends CENTERED", _row_centered(0), true)
        # cleanup
        hand0.erase(card)
        deck.append(card)
        card.loc = C.LOCATION_DECK
        var cv: DuelCardView = view._views.get(card, null)
        if cv != null:
                cv.queue_free()
                view._views.erase(card)


## 6. the SHUFFLE resort: every card gathers onto the center pile BEFORE
## the deal starts (a card still flying to the pile must never be
## re-aimed at its new slot - that was the position leak), then the pile
## deals out by order and the row ends centered
func _check_shuffle_resort() -> void:
        var state = scene.driver.state
        var hand0: Array = state.zones[0][C.LOCATION_HAND]
        if hand0.size() < 3:
                _eq("shuffle: enough cards", true, false)
                return
        # reverse the order (a real reorder), then play the resort
        hand0.reverse()
        for i in hand0.size():
                        (hand0[i]).seq = i
        view.resort_hand(0)
        var row: HBox3D = view._hand_rows[0]
        var cx: float = row.position.x
        # late in the GATHER / into the HOLD (t = 0.40s: gather ends at
        # 0.26 + 0.02*(n-1), the deal starts 0.12 later): every card must
        # be ON the center pile - none already dealt out to its slot
        for _i in 24:
                await get_tree().process_frame
        var any_dealt_early := false
        for card in hand0:
                var v: DuelCardView = view._views.get(card, null)
                if v == null:
                                continue
                if absf(v.position.x - cx) > 0.45:
                                any_dealt_early = true
        _eq("shuffle: the pile fully forms before the deal (no early deal-out)",
                        not any_dealt_early, true)
        # let the deal finish, then the row must be centered with every
        # card at a DISTINCT slot by its order
        for _i in 110:
                await get_tree().process_frame
        _eq("shuffle: the row ends CENTERED", _row_centered(0), true)
        var xs: Array = []
        for i in hand0.size():
                        var card = hand0[i]
                        var v: DuelCardView = view._views.get(card, null)
                        if v != null:
                                        xs.append(v.position.x)
        var distinct := true
        for a in xs.size():
                        for b in range(a + 1, xs.size()):
                                        if absf(xs[a] - xs[b]) < 0.05:
                                                        distinct = false
        _eq("shuffle: every card sits at its OWN slot (dealt by order)", distinct, true)
        # restore the original order (the probe must not poison the state)
        hand0.reverse()
        for i in hand0.size():
                        (hand0[i]).seq = i


## The hand row's horizontal spread is centered on the row container
## (the "displacement to right/left to CENTER cards" invariant).
func _row_centered(p: int) -> bool:
        var hand: Array = view.state.zones[p][C.LOCATION_HAND]
        var row: HBox3D = view._hand_rows[p] if p < view._hand_rows.size() else null
        if row == null or hand.is_empty():
                        return false
        var min_x := INF
        var max_x := -INF
        for card in hand:
                var v: DuelCardView = view._views.get(card, null)
                if v == null:
                                continue
                min_x = minf(min_x, v.position.x)
                max_x = maxf(max_x, v.position.x)
        if min_x > max_x:
                        return false
        return absf((min_x + max_x) * 0.5 - row.position.x) < 0.45
