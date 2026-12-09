# ROUND 48 verification probe - every fix of the owner's fourth
# follow-up list, checked against the LIVE duel scene:
#   1. HAND DRAW: a regular draw does NOT move the resting cards and
#      lands the new card at the player-relative RIGHT end (no resort,
#      no pre-reserved slots)
#   2. HAND ADD (two-phase): a move into the hand flies to the appended
#      right slot first (old cards frozen mid-flight), then the row
#      resorts (every card glides to its re-centered slot)
#   3. ATK/DEF order: ATK stays LEFT of DEF on screen from the near
#      view, the far view AND back (the r47 un-flip bug)
#   4. CHAINS list: the popup grows to its entries (the scroll min
#      height) - the thumbnails actually render
#   5. YES/NO (12/13): TIGHT height, the effect card is the small title
#      chip (no 192px art row)
#   6. PLACE (18): the centered bar is a compact one-liner
#   7. WIN/LOSS/DRAW: the panel's CENTER sits on the pane center
#   8. UNSELECT (26) at a field/hand tribute: NO thumbnail popup
#   9. REVEAL hand: flip-up animation + waiting notice + flip-back
#      restore
#   godot --headless --path . res://tests/r48_ui_check.tscn
extends Node

const C := preload("res://gdscripts/duel/DuelConstants.gd")

var checks := 0
var failures: Array[String] = []
var scene: Control
var view: DuelView3D
var popup: DuelPopup


func _ready() -> void:
        print("[r48] probe ready")
        seed(20231126)
        get_window().size = Vector2i(1280, 720)
        for _i in 3:
                await get_tree().process_frame
        DuelSession.set_config({
                "nickname": "R48Check",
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
                print("[r48] FAIL: no view/popup")
                get_tree().quit(1)
                return
        # let the opening deal + first prompt settle
        for _i in 90:
                await get_tree().process_frame
        await _check_draw_no_resort()
        await _check_add_two_phase()
        await _check_stat_order()
        await _check_chains_list()
        await _check_yesno_tight()
        await _check_place_bar()
        await _check_unselect_board_only()
        await _check_reveal()
        await _check_result_banner()
        print("r48 checks: ", checks, " failures: ", failures.size())
        for f in failures:
                print("[r48] FAIL: ", f)
        print("RESULT: ", "PASS" if failures.is_empty() else "FAIL")
        get_tree().quit(0 if failures.is_empty() else 1)


func _eq(what: String, got, want) -> void:
        checks += 1
        var ok: bool = got == want
        if typeof(got) == typeof(1.0) and typeof(want) == typeof(1.0):
                ok = absf(got - want) < 0.001
        print("[r48] ", "ok  " if ok else "FAIL", " - ", what, " (got ", got, ")")
        if not ok:
                failures.append(what)


func _hand_views(p: int) -> Array:
        var out: Array = []
        for card in (scene.driver.state.zones[p][C.LOCATION_HAND] as Array):
                if card == null:
                        continue
                var v: DuelCardView = view._views.get(card, null)
                if v != null and is_instance_valid(v):
                                out.append(v)
        return out


## 1. the draw: resting cards frozen, the new card at the right end
func _check_draw_no_resort() -> void:
        var state = scene.driver.state
        var hand0: Array = state.zones[0][C.LOCATION_HAND]
        var deck0: Array = state.zones[0][C.LOCATION_DECK]
        # shrink the hand to TWO resting cards (the rest go back on the
        # deck) so the probe's draw can NEVER hit the row's compression
        # path - the no-resort semantics are what this check measures
        while hand0.size() > 2:
                        var moved_card = hand0.pop_back()
                        moved_card.loc = C.LOCATION_DECK
                        moved_card.seq = deck0.size()
                        deck0.append(moved_card)
                        var mv: DuelCardView = view._views.get(moved_card, null)
                        if mv != null:
                                        mv.queue_free()
                                        view._views.erase(moved_card)
        view.resort_hand(0)
        # wait until the resort's ease-out tail FULLY settles (the final
        # percents of the tween read as "movement" otherwise)
        for _i in 160:
                        await get_tree().process_frame
                        var any_anim := false
                        for card in hand0:
                                        var av: DuelCardView = view._views.get(card, null)
                                        if av != null and av.is_animating():
                                                        any_anim = true
                                        break
                        if not any_anim and _i > 30:
                                        break
        var n_before := hand0.size()
        if n_before < 2:
                _eq("draw: hand has resting cards to watch", true, false)
                return
        var before := {}
        for card in hand0:
                var v: DuelCardView = view._views.get(card, null)
                if v != null:
                                before[card] = v.position
        # synthetically deal ONE card from the deck into the hand (the
        # exact state the MSG_DRAW apply leaves behind), then play the
        # draw presentation the way the timeline does
        var deck: Array = state.zones[0][C.LOCATION_DECK]
        if deck.is_empty():
                _eq("draw: deck not empty", true, false)
                return
        var card = deck.pop_back()
        card.code = 7902349  # a known code (Gem-Knight garnet)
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
        # mid-flight (0.2s in): the OLD cards must not have moved
        for _i in 13:
                await get_tree().process_frame
        var frozen := true
        for old_card in before:
                var v: DuelCardView = view._views.get(old_card, null)
                if v == null or (before[old_card] as Vector3).distance_to(v.position) > 0.01:
                                frozen = false
                                print("[r48]   moved: before=", before[old_card], " now=", v.position,
                                                " animating=", v.is_animating() if v != null else "-",
                                                " seq=", old_card.seq)
        _eq("draw: resting cards frozen during the deal", frozen, true)
        # wait out the flight + hold, then check the new card sits at the
        # RIGHT end (x greater than every old card) and the old cards
        # STILL have not moved
        for _i in 40:
                await get_tree().process_frame
        var max_old_x := -INF
        for old_card in before:
                var v: DuelCardView = view._views.get(old_card, null)
                if v != null:
                                max_old_x = maxf(max_old_x, v.position.x)
        var nv: DuelCardView = view._views.get(card, null)
        _eq("draw: new card at the right end", nv != null and nv.position.x > max_old_x, true)
        var frozen_after := true
        for old_card in before:
                var v2: DuelCardView = view._views.get(old_card, null)
                if v2 == null or (before[old_card] as Vector3).distance_to(v2.position) > 0.02:
                                frozen_after = false
        _eq("draw: no resort after a regular draw", frozen_after, true)
        # cleanup: put the card back on the deck (the probe's synthetic
        # state must not poison the later checks)
        hand0.erase(card)
        deck.append(card)
        card.loc = C.LOCATION_DECK
        view._pending_hand_cards[card] = true
        var cv: DuelCardView = view._views.get(card, null)
        if cv != null:
                cv.queue_free()
                view._views.erase(card)


## 2. the add: phase 1 lands appended right, phase 2 resorts the row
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
        # mid-flight: the old cards frozen, the flight targets the appended
        # right slot (past the current right edge)
        for _i in 13:
                await get_tree().process_frame
        var frozen := true
        for old_card in before:
                var v: DuelCardView = view._views.get(old_card, null)
                if v == null or (before[old_card] as Vector3).distance_to(v.position) > 0.01:
                                frozen = false
        _eq("add: old cards frozen while the card flies (phase 1)", frozen, true)
        # let the resort land (flight 0.42 + delay + stagger + 0.3)
        for _i in 80:
                await get_tree().process_frame
        var moved := false
        for old_card in before:
                var v: DuelCardView = view._views.get(old_card, null)
                if v != null and (before[old_card] as Vector3).distance_to(v.position) > 0.02:
                                moved = true
        _eq("add: the resort glide ran (phase 2)", moved, true)
        # cleanup
        hand0.erase(card)
        deck.append(card)
        card.loc = C.LOCATION_DECK
        var cv: DuelCardView = view._views.get(card, null)
        if cv != null:
                cv.queue_free()
                view._views.erase(card)


## 3. the ATK/DEF screen order from BOTH perspectives (and back)
func _check_stat_order() -> void:
        var state = scene.driver.state
        for con in 2:
                var card = DuelState.Card.new()
                card.code = 89631139
                card.con = con
                card.loc = C.LOCATION_MZONE
                card.seq = 1
                card.pos = C.POS_FACEUP_ATTACK
                card.live = {"atk": 3000, "base_atk": 3000, "def": 2500,
                                "base_def": 2500, "type": 33, "level": 8,
                                "race": 8192, "attribute": 1}
                (state.zones[con][C.LOCATION_MZONE] as Array)[1] = card
        view.sync_from_events([])
        for _i in 4:
                await get_tree().process_frame
        _check_rows("near view", 0)
        view.set_perspective(1)
        for _i in 8:
                await get_tree().process_frame
        _check_rows("far view", 1)
        view.set_perspective(0)
        for _i in 8:
                await get_tree().process_frame
        _check_rows("back to near view (the r47 un-flip bug)", 0)
        for con in 2:
                (state.zones[con][C.LOCATION_MZONE] as Array)[1] = null
        view.sync_from_events([])


func _check_rows(label: String, _persp: int) -> void:
        for con in 2:
                var key := "%d/%d/%d" % [con, C.LOCATION_MZONE, 1]
                var rd: Dictionary = view._zone_stat_rows.get(key, {})
                var atk_l := rd.get("atk", null) as Label3D
                var def_l := rd.get("def", null) as Label3D
                if atk_l == null or def_l == null:
                                _eq("%s con=%d: stat row exists" % [label, con], true, false)
                                continue
                var sa := view.camera.unproject_position(atk_l.global_position)
                var sd := view.camera.unproject_position(def_l.global_position)
                _eq("%s con=%d: ATK left of DEF on screen" % [label, con], sa.x < sd.x, true)


## 4. the CHAINS list grows the popup (the entries render)
func _check_chains_list() -> void:
        var prompt := {
                "id": 16, "player": 0, "forced": false,
                "chains": [
                        {"code": 33396948, "con": 0, "loc": 4, "seq": 0, "desc": 0, "mode": 0},
                        {"code": 7902349, "con": 1, "loc": 4, "seq": 1, "desc": 0, "mode": 0},
                ],
        }
        scene._present_prompt(prompt)
        for _i in 6:
                await get_tree().process_frame
        _eq("chains: popup open", popup.is_open(), true)
        # ROUND 49: the chains picking section is the horizontal THUMBNAIL
        # STRIP - only card thumbnails (no name / subtitle rows), centered,
        # horizontally scrolling past the popup width
        _eq("chains: entries in the strip", popup._row.get_child_count(), 2)
        _eq("chains: the strip renders", popup._row.visible and popup._scroll.visible, true)
        var thumbs := 0
        for entry in popup._row.get_children():
                for tr in (entry as Control).find_children("*", "TextureRect", true, false):
                        if (tr as TextureRect).has_meta("code"):
                                        thumbs += 1
        _eq("chains: two card thumbnails", thumbs >= 2, true)
        _eq("chains: no leftover list entries", popup._list.get_child_count(), 0)
        popup._close()


## 5. the yes/no prompts are TIGHT with the small chip
func _check_yesno_tight() -> void:
        var prompt := {"id": 12, "player": 0, "code": 33396948,
                        "card": {"con": 0, "loc": 4, "seq": 0}, "desc": 0}
        scene._action_card_code = 33396948
        scene._present_prompt(prompt)
        for _i in 6:
                await get_tree().process_frame
        _eq("yes/no: no big art row", popup._art_rows.size(), 0)
        _eq("yes/no: the effect card is the small title chip",
                        popup._title_chip != null, true)
        _eq("yes/no: tight height (<= 160px)", popup.size.y <= 160.0, true)
        scene._action_card_code = 0
        popup._close()
        # the plain YESNO (13) is tight as well
        scene._present_prompt({"id": 13, "player": 0, "desc": 0})
        for _i in 6:
                await get_tree().process_frame
        _eq("yes/no (13): tight height (<= 160px)", popup.size.y <= 160.0, true)
        popup._close()


## 6. the PLACE bar is a compact one-liner
func _check_place_bar() -> void:
        scene._present_prompt({"id": 18, "player": 0, "count": 1, "flag": 31})
        for _i in 6:
                await get_tree().process_frame
        _eq("place: bar mode", popup._bar_mode, true)
        _eq("place: compact height (<= 120px)", popup.size.y <= 120.0, true)
        _eq("place: bar row wider than tall", popup.size.x > popup.size.y, true)
        scene._place_prompt = {}
        popup._close()


## 7. the tribute unselect prompt: board cards only -> NO popup
func _check_unselect_board_only() -> void:
        var state = scene.driver.state
        # two face-up monsters on the field + one hand card (a regular
        # two-monster tribute's selectable set)
        var cards := []
        for seq in 2:
                        var card = DuelState.Card.new()
                        card.code = 89631139
                        card.con = 0
                        card.loc = C.LOCATION_MZONE
                        card.seq = seq
                        card.pos = C.POS_FACEUP_ATTACK
                        (state.zones[0][C.LOCATION_MZONE] as Array)[seq] = card
                        cards.append({"code": card.code, "con": 0,
                                        "loc": C.LOCATION_MZONE, "seq": seq})
        view.sync_from_events([])
        for _i in 3:
                        await get_tree().process_frame
        scene._present_unselect_prompt({
                        "id": 26, "player": 0, "min": 2, "max": 2,
                        "finishable": false, "cancelable": false,
                        "cards": cards, "unselect_cards": []})
        for _i in 4:
                await get_tree().process_frame
        _eq("unselect tribute: NO popup opened", popup.is_open(), false)
        _eq("unselect tribute: board glow active (selectable set)",
                        not view._selectable_keys.is_empty(), true)
        # cleanup
        scene._unselect_prompt = {}
        scene._unselect_entries = []
        view.clear_selection()
        for seq in 2:
                        (state.zones[0][C.LOCATION_MZONE] as Array)[seq] = null
        # a pile-based unselect still opens the thumbnail popup
        scene._present_unselect_prompt({
                        "id": 26, "player": 0, "min": 1, "max": 1,
                        "finishable": false, "cancelable": false,
                        "cards": [{"code": 33396948, "con": 0,
                                        "loc": C.LOCATION_GRAVE, "seq": 0}],
                        "unselect_cards": []})
        for _i in 4:
                await get_tree().process_frame
        _eq("unselect pile pick: the thumbnail popup still opens",
                        popup.is_open(), true)
        scene._unselect_prompt = {}
        scene._unselect_entries = []
        popup._close()


## 8. the reveal: flip up, wait, flip back
func _check_reveal() -> void:
        var state = scene.driver.state
        # three cards in the FAR hand (hidden covers to the viewer)
        var far_cards := []
        for i in 3:
                        var card = DuelState.Card.new()
                        card.code = 7902349
                        card.con = 1
                        card.loc = C.LOCATION_HAND
                        card.seq = i
                        card.pos = C.POS_FACEUP_ATTACK
                        (state.zones[1][C.LOCATION_HAND] as Array).append(card)
                        far_cards.append(card)
        view.sync_from_events([])
        for _i in 3:
                await get_tree().process_frame
        scene._play_confirm_cards({"id": 31, "player": 0, "cards": [
                        {"code": 7902349, "con": 1, "loc": C.LOCATION_HAND, "seq": 0},
                        {"code": 7902349, "con": 1, "loc": C.LOCATION_HAND, "seq": 1},
                        {"code": 7902349, "con": 1, "loc": C.LOCATION_HAND, "seq": 2}]})
        for _i in 25:
                await get_tree().process_frame
        _eq("reveal: the timeline holds", scene._reveal_hold, true)
        _eq("reveal: the notice popup waits", popup.is_open(), true)
        # ROUND 49: the reveal set holds the CONFIRMED cards (the
        # selective reveal) - all three were confirmed here
        var in_set := true
        for card in far_cards:
                        if not view._revealed_cards.has(card):
                                        in_set = false
        _eq("reveal: the confirmed cards are in the reveal set", in_set, true)
        var faces_up := true
        for card in far_cards:
                        var v: DuelCardView = view._views.get(card, null)
                        if v == null or not v._front_up:
                                        faces_up = false
        _eq("reveal: the revealed cards render their faces", faces_up, true)
        scene._on_reveal_notice_confirmed()
        for _i in 30:
                await get_tree().process_frame
        _eq("reveal: hold released after the OK", scene._reveal_hold, false)
        _eq("reveal: the reveal set is freed", view._revealed_cards.is_empty(), true)
        var faces_restored := true
        for card in far_cards:
                        var v: DuelCardView = view._views.get(card, null)
                        if v != null and v._front_up:
                                        faces_restored = false
        _eq("reveal: original visibility restored", faces_restored, true)
        # cleanup
        for card in far_cards:
                        (state.zones[1][C.LOCATION_HAND] as Array).erase(card)
                        var v: DuelCardView = view._views.get(card, null)
                        if v != null:
                                        v.queue_free()
                                        view._views.erase(card)


## 9. the win/loss/draw panel centers on the pane
func _check_result_banner() -> void:
        scene._show_result({"winner": 0, "reason": 1})
        for _i in 8:
                await get_tree().process_frame
        var rect: Rect2 = scene.result_banner.get_global_rect()
        var pane_rect: Rect2 = scene.viewport_pane.get_global_rect()
        var off := (rect.get_center() - pane_rect.get_center()).length()
        _eq("result: panel center on the pane center (<10px)", off < 10.0, true)
        scene.result_banner.visible = false
