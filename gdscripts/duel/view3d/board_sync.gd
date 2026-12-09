# board_sync.gd - card-view syncing from engine events, view spawning, art preloading.
# Split out of duel_view_3d.gd (single-responsibility module; the
# root DuelView3D owns the state and delegates here - see the root
# header for the overall design notes).
class_name View3DBoardSync
extends RefCounted

const C := preload("res://gdscripts/duel/DuelConstants.gd")

var view: DuelView3D


func _init(v: DuelView3D) -> void:
                view = v


# ============================================================
# BOARD SYNC
# ============================================================
## Re-renders the board after a message batch. Cards referenced by the
## batch's MOVE / DRAW events animate (arc), everything else snaps.
func sync_from_events(events: Array) -> void:
                var animating := {}
                for e in events:
                                match e["id"]:
                                                C.MSG_MOVE:
                                                                var key := _card_key_from_loc(e["to"])
                                                                if key != null:
                                                                                animating[key] = "arc"
                                                                var key_from := _card_key_from_loc(e["from"])
                                                                if key_from != null and key_from != key:
                                                                                animating[key_from] = "arc"
                                                C.MSG_DRAW:
                                                                var p := int(e["player"])
                                                                var hand_n := view.state.hand(p).size()
                                                                for i in (e["cards"] as Array).size():
                                                                                # bounds guard: the timeline runs behind the
                                                                                # state - the drawn card may have left the hand
                                                                                # again already (crash fix, round 38)
                                                                                if hand_n - 1 - i < 0:
                                                                                                continue
                                                                                var card := _state_card_at(p, C.LOCATION_HAND, hand_n - 1 - i)
                                                                                if card != null:
                                                                                                animating[card] = "arc"
                                                C.MSG_SUMMONING, C.MSG_SPSUMMONING, C.MSG_FLIPSUMMONING, C.MSG_SET:
                                                                var card2 := _state_card_at(int(e.get("con", -1)), int(e.get("loc", 0)), int(e.get("seq", 0)))
                                                                if card2 != null:
                                                                                animating[card2] = "arc"
                _sync_board(animating)


func _card_key_from_loc(loc: Dictionary) -> DuelState.Card:
                return _state_card_at(int(loc["con"]), int(loc["loc"]) & ~C.LOCATION_OVERLAY, int(loc["seq"]))


func _state_card_at(con: int, loc: int, seq: int) -> DuelState.Card:
                var card := view.state.get_card(con, loc, seq)
                return card


## One paced event: DRAW. ROUND 38 rework - the user's rules:
##   - the drawn cards deal from the deck pile top into the LAST slots
##     of the hand, staggered one after another (a real card flight)
##   - the OLD hand cards slide LEFT (player-relative) to their new
##     slots IN PARALLEL with the deal - the row re-opens while the new
##     cards fly in, exactly like adding a card to a physical fan
##   - nothing else shuffles: the hand order only ever changes through
##     engine events (MSG_SHUFFLE_HAND & friends own the reorder)
##   - CRASH FIX: the paced timeline runs BEHIND the state (later events
##     of the same batch are already applied when the DRAW animates), so
##     the live hand can be SHORTER than the event's card list - cards
##     that already left the hand again are skipped instead of reading
##     a negative index (the round-37 "Out of bounds get index '-2'").
func animate_draw(e: Dictionary) -> void:
                var p := int(e["player"])
                var hand: Array = view.state.zones[p][C.LOCATION_HAND]
                var drawn: int = (e["cards"] as Array).size()
                if drawn == 0:
                                return
                # ROUND 45/50: pre-warm the drawn cards' textures BEFORE the flight -
                # the BLOCKING fetch for the side whose hand renders face-up (the
                # art or the cover is in the cache before the mesh enters the
                # scene), the async request for hidden hands; ROUND 51: the layout's
                # blocking gate (_layout_hands -> _ensure_face) covers the async
                # side the moment its face turns visible (the self-mode swing /
                # the first-turn view: no hand mesh ever renders textureless).
                for entry in (e["cards"] as Array):
                                if p == view.perspective:
                                                CardThumbnailLoader.get_texture_small_blocking(int(entry.get("code", 0)))
                                else:
                                                CardThumbnailLoader.request_preload(int(entry.get("code", 0)))
                var cover_rot := DuelCardView.face_down_rotation(PI if p == 1 else 0.0)
                var deck_left: int = (view.state.zones[p][C.LOCATION_DECK] as Array).size()
                var row: HBox3D = view._hand_rows[p] if p < view._hand_rows.size() else null
                # ROUND 52: the TWO-PHASE draw - the exact order the owner asks
                # for every hand add ("animation of adding card to the hand at
                # right first, then after completing that animation the next
                # animation directly is resorting hand cards"):
                #   PHASE 1 - the new cards deal from the deck top onto the
                #   PLAYER-RELATIVE RIGHT EDGE of the RESTING row (append
                #   slots past its edge). The OLD cards do NOT move - no
                #   re-solve, no glide and above all NO pre-reserved empty
                #   slot at the destination: the round-51 "re-solve the row
                #   for the new count at once" opened a visible GAP where
                #   the card would land ("black meshes or empty space in
                #   their places before these actually drawn"). The card
                #   lands flush PAST the edge instead.
                #   PHASE 2 - the moment the LAST deal flight completes, the
                #   row RECENTERs (recenter_hand): the dynamic realtime
                #   displacement of every card to its centered slot.
                # A hand too wide to append (the width bound) takes the
                # COMPRESSION path: a full re-solve whose old-card glide
                # runs in PARALLEL with the deal (a physical fan
                # compresses as it grows - never an idle gap).
                var pre_markers := row.get_child_count() if row != null else 0
                var n_after := hand.size()
                var append_ok := true
                if row != null and pre_markers > 0:
                                var natural_w: float = (pre_markers + drawn) * DuelCardView.CARD_W \
                                                + (pre_markers + drawn - 1) * view.HAND_PREFERRED_GAP
                                if row.max_width > 0.0 and natural_w > row.max_width:
                                                append_ok = false
                if not append_ok:
                                # the compression path: full re-solve, the old cards
                                # glide to their compressed slots IN PARALLEL with
                                # the deal (realtime displacement)
                                view._refresh_hand_markers(p, n_after)
                                var old_n := maxi(n_after - drawn, 0)
                                for i in mini(old_n, hand.size()):
                                                var old_card = hand[i]
                                                if old_card == null:
                                                                continue
                                                var old_view := view._views.get(old_card) as DuelCardView
                                                if old_view == null:
                                                                # a hand card without a view is a pending /
                                                                # never-animated one - NEVER spawned here
                                                                # (spawning at the final slot was the pop-in
                                                                # / black-mesh bug; its own event owns it)
                                                                continue
                                                old_view.con = p
                                                old_view.loc = C.LOCATION_HAND
                                                old_view.seq = i
                                                # ROUND 46: a REUSED view must switch to its hand FACE
                                                # before the slide (cover fallback; the rotation stays
                                                # untouched - the slide tween owns it, no blink).
                                                var old_face := _face_visible(old_card, C.LOCATION_HAND)
                                                old_view.face_visible = old_face
                                                if old_face and old_view.face_texture == null:
                                                                var t := _blocking_face_texture(int(old_card.code))
                                                                if t != null:
                                                                                old_view.set_face_texture(t)
                                                                _ensure_face(old_view)
                                                old_view.note_face(old_face)
                                                var slot := view._hand_slot_at(p, i, n_after)
                                                if old_view.position.distance_to(slot) > 0.005:
                                                                old_view.animate_to(slot, view._hand_row_rotation(p, row), 0.22)
                                                                old_view.set_base_y(slot.y)
                # PHASE 1: the NEW cards deal from the deck top, staggered; each
                # lands past the resting row's right edge (or at its solved slot
                # on the compression path). ROUND 47: identity-based - the event
                # carries the EXACT Card objects (DuelState tags
                # them at apply time); the state runs AHEAD of the playback, so a
                # stale tail index could animate the WRONG card.
                var tagged: Array = e.get("_cards", [])
                var last_deal: DuelCardView = null
                for i in drawn:
                                var card = tagged[i] if i < tagged.size() else null
                                if card == null:
                                                continue
                                var idx := (view.state.zones[p][C.LOCATION_HAND] as Array).find(card)
                                if idx < 0:
                                                continue  # the state is ahead: the card already left again
                                var cview: DuelCardView = view._views.get(card)
                                var spawn := view._stack_position(p, C.LOCATION_DECK, 0, false)
                                spawn.y = 0.03 + mini(deck_left + i, 40) * 0.0055
                                if cview == null:
                                                cview = _spawn_view_at_pos(card, spawn, cover_rot)
                                cview.con = p
                                cview.loc = C.LOCATION_HAND
                                cview.seq = idx
                                cview.pos_flag = card.pos
                                # ROUND 46/50: a REUSED deck view gets its face applied BEFORE the
                                # deal flight starts; a face still missing art gets the BLOCKING
                                # gate (never a mesh in the scene before its texture).
                                cview.face_visible = _face_visible(card, C.LOCATION_HAND)
                                if cview.face_visible and cview.face_texture == null:
                                                var t2 := _blocking_face_texture(int(card.code))
                                                if t2 != null:
                                                                cview.set_face_texture(t2)
                                                _ensure_face(cview)
                                cview.apply_pose()
                                cview.scale = Vector3.ONE
                                var target: Vector3
                                if append_ok:
                                                # the APPEND slot - past the resting row's right edge
                                                # (an empty hand seeds the centered growth: the first
                                                # card lands where the centered row's left slot sits)
                                                target = view._hand_append_slot(p, idx, n_after,
                                                                view._hand_seed_anchor(p, n_after) if pre_markers == 0 else INF)
                                else:
                                                target = view._hand_slot_at(p, idx, n_after)
                                # ROUND 44: the flight lands at the REST row rotation (the same
                                # one the _process loop holds once the card rests) - targeting
                                # the old full-billboard euler left a visible snap at the end
                                var target_rot := view._hand_rest_rotation(p)
                                cview.animate_deal_from(spawn, cover_rot, target, target_rot, 0.4, i * 0.14)
                                cview.set_base_y(target.y)
                                last_deal = cview
                # PHASE 2: the resort / recenter rides the LAST deal flight -
                # it fires the moment that flight really completes (never a
                # floating timer, never early: see defer_flight_done). ONE
                # recenter for the whole batch - "animation for ONCE".
                if last_deal != null:
                                var fp := p
                                last_deal.defer_flight_done(func() -> void:
                                                if not is_instance_valid(view) or view.state == null:
                                                                return
                                                if fp < 0 or fp > 1:
                                                                return
                                                view.recenter_hand(fp)
                                )
                view._mark_pile(p, C.LOCATION_DECK)
                view._update_pile_badges()

## One paced event: MOVE. The card's view spawns at the SOURCE slot
## when it had none (deck mills) and arcs to the destination; hand
## destinations fly to the card's hand slot facing the camera. ROUND 38:
## a move INTO the hand also slides the row's old cards in PARALLEL (the
## layout adjustment rides along with the flight, never after it).
func animate_move(e: Dictionary) -> void:
                var to: Dictionary = e["to"]
                var card := _card_key_from_loc(to)
                if card == null:
                                _sync_board({})
                                return
                # overlay (xyz material): park on the host card
                if (int(to["loc"]) & C.LOCATION_OVERLAY) != 0:
                                _place_overlay_material(card)
                                return
                var cview: DuelCardView = view._views.get(card)
                if cview == null:
                                cview = _spawn_view_at(card, e["from"])
                cview.con = card.con
                cview.loc = card.loc
                cview.seq = card.seq
                cview.pos_flag = card.pos
                cview.face_visible = _face_visible(card, card.loc)
                # ROUND 45: a hand arrival keeps its CURRENT rotation as the
                # flight start (apply_pose's generic hand pose snapped the
                # mid-air card for a frame); the flight lands at the ROW
                # rotation anyway (target_rot below)
                if card.loc == C.LOCATION_HAND:
                                cview.note_face(cview.face_visible)
                else:
                                cview.apply_pose()
                # ROUND 44: the art is loaded (or the cover when missing) BEFORE
                # the card enters the scene / flies - never a texture pop mid-air
                if cview.face_visible:
                                _ensure_face(cview)
                if card.loc != C.LOCATION_HAND:
                                cview.scale = Vector3.ONE
                var target: Vector3
                var target_rot: Vector3 = cview.rotation
                if card.loc == C.LOCATION_HAND:
                                # ROUND 48/50: the TWO-PHASE hand ADD (the owner: "should be
                                # animation of adding card to the hand as new card at right
                                # first, then next animation directly is resorting hand
                                # cards"):
                                #   PHASE 1 - the card flies to the APPENDED right-end slot;
                                #   the row's old cards do NOT move while it flies.
                                #   PHASE 2 - the moment the flight completes, the whole row
                                #   RECENTERs (see the defer_flight_done promise below).
                                var hand_n := (view.state.zones[card.con][C.LOCATION_HAND] as Array).size()
                                var row: HBox3D = view._hand_rows[card.con] \
                                                if card.con < view._hand_rows.size() else null
                                cview.scale = Vector3.ONE
                                # ROUND 44: land at the REST row rotation (same as the
                                # _process loop holds once the card rests)
                                target_rot = view._hand_rest_rotation(card.con)
                                # the bound check: an appended card that would run past the
                                # row's width bound takes the compression path (full
                                # re-solve + parallel glide) instead of the append
                                var append_ok := true
                                if row != null and row.get_child_count() > 0:
                                                # ROUND 48b: the bound is measured against the row's
                                                # TOTAL marker count - a seed-grown row is ALL appended
                                                # markers (child_count - appended == 0), which the old
                                                # math read as "an empty row" and let a huge hand
                                                # append past the width bound forever.
                                                var pre_n := row.get_child_count()
                                                var natural_w: float = (pre_n + 1) * DuelCardView.CARD_W \
                                                                + pre_n * view.HAND_PREFERRED_GAP
                                                if row.max_width > 0.0 and natural_w > row.max_width:
                                                                append_ok = false
                                if append_ok:
                                                # an empty hand seeds the centered growth (the first
                                                # card lands where the centered row's left slot sits)
                                                var pre_markers := row.get_child_count() if row != null else 0
                                                target = view._hand_append_slot(card.con, card.seq, hand_n,
                                                                view._hand_seed_anchor(card.con, hand_n) if pre_markers == 0 else INF)
                                else:
                                                view._refresh_hand_markers(card.con, hand_n)
                                                target = view._hand_slot_at(card.con, card.seq, hand_n)
                                                for i in hand_n:
                                                                if i == card.seq:
                                                                                continue
                                                                var other = (view.state.zones[card.con][C.LOCATION_HAND] as Array)[i]
                                                                if other == null:
                                                                                continue
                                                                var ov := view._views.get(other) as DuelCardView
                                                                if ov == null:
                                                                                continue
                                                                var slot := view._hand_slot_at(card.con, i, hand_n)
                                                                if ov.position.distance_to(slot) > 0.005:
                                                                                # ROUND 45: slide to the ROW rotation (no snap)
                                                                                ov.animate_to(slot, view._hand_row_rotation(card.con, row), 0.22)
                                                                                ov.set_base_y(slot.y)
                else:
                                target = view._stack_position(card.con, card.loc, card.seq, false)
                                # ROUND 47: a card LEAVING the hand closes the row's gap in PARALLEL
                                # with its flight (the old code only re-slid on hand ARRIVALS - the
                                # row kept the old, wider spacing until the timeline drain re-synced
                                # it, reading as a late jump)
                                var from_loc := int(e["from"]["loc"]) & ~C.LOCATION_OVERLAY
                                if from_loc == C.LOCATION_HAND and int(e["from"]["con"]) < 2:
                                                var fp := int(e["from"]["con"])
                                                var fn := (view.state.zones[fp][C.LOCATION_HAND] as Array).size()
                                                if fn > 0:
                                                                view._refresh_hand_markers(fp, fn)
                                                                for i in fn:
                                                                                var other = (view.state.zones[fp][C.LOCATION_HAND] as Array)[i]
                                                                                if other == null or other == card:
                                                                                                continue
                                                                                var ov := view._views.get(other, null) as DuelCardView
                                                                                if ov == null:
                                                                                                continue
                                                                                var oslot := view._hand_slot_at(fp, i, fn)
                                                                                if ov.position.distance_to(oslot) > 0.005:
                                                                                                ov.animate_to(oslot, view._hand_row_rotation(fp,
                                                                                                                view._hand_rows[fp] if fp < view._hand_rows.size() else null), 0.22)
                                                                                                ov.set_base_y(oslot.y)
                cview.animate_arc_to(target, target_rot, 0.42)
                cview.set_base_y(target.y)
                _update_view_flags(card, cview)
                # ROUND 52: PHASE 2 - the recenter fires the moment the
                # phase-1 flight COMPLETES, and the promise is registered
                # only AFTER the flight STARTED. The round-51 version
                # registered it first: defer_flight_done saw a RESTING card,
                # fired at once and the "resort" ran WHILE the add still
                # flew - the two-phase order never happened and the hand
                # stayed de-centered until a later event ("hand cards
                # positions ... to center cards in hand not updating").
                # Registered after the arc, the promise rides the flight
                # itself; a retarget keeps it alive (it fires at the
                # re-aimed flight's end).
                if card.loc == C.LOCATION_HAND:
                                var pcard = card
                                cview.defer_flight_done(func() -> void:
                                                if not is_instance_valid(view) or view.state == null:
                                                                return
                                                if pcard.con < 0 or pcard.con > 1:
                                                                return
                                                var hand_now: Array = view.state.zones[pcard.con][C.LOCATION_HAND]
                                                if not hand_now.has(pcard):
                                                                return  # it left the hand again already
                                                view.recenter_hand(pcard.con)
                                )
                # piles changed (source pile top / destination pile top)
                view._mark_pile(int(e["from"]["con"]), int(e["from"]["loc"]))
                view._mark_pile(card.con, card.loc)
                view._update_pile_badges()


## One paced event: POS_CHANGE / SET / SUMMONING family - refresh one
## card's pose + slot (short tween) without touching the rest.
func refresh_card(con: int, loc: int, seq: int) -> void:
                var card := _state_card_at(con, loc, seq)
                if card == null:
                                return
                var cview: DuelCardView = view._views.get(card)
                if cview == null:
                                _sync_board({})
                                return
                cview.con = card.con
                cview.loc = card.loc
                cview.seq = card.seq
                cview.pos_flag = card.pos
                cview.face_visible = _face_visible(card, card.loc)
                if card.loc == C.LOCATION_HAND:
                                # ROUND 47: a resting HAND card never re-poses through apply_pose():
                                # its generic hand rotation differs from the row billboard the
                                # per-frame loop holds, so the card visibly ROTATED then snapped
                                # back within a blink (a hand-reveal POS_CHANGE triggered exactly
                                # this path). The face alone flips; the row owns the rotation.
                                cview.note_face(cview.face_visible)
                else:
                                cview.apply_pose()
                # ROUND 44: the art is loaded (or the cover when missing) BEFORE
                # the refresh tween - never a texture pop mid-air
                if cview.face_visible:
                                _ensure_face(cview)
                if card.loc == C.LOCATION_HAND:
                                # ROUND 49: a HAND card's slot is the ROW's, and a card
                                # mid-deal / mid-resort keeps its flight - the old generic
                                # path killed the running tween and dragged the card to the
                                # board center ("seems stuck in 3d at deck mesh ... final
                                # result fixed only by new event"). Re-aim the flight at
                                # the row slot; a resting card takes the short slide.
                                var hand_n: int = (view.state.zones[card.con][C.LOCATION_HAND] as Array).size()
                                var htarget := view._hand_slot_at(card.con, clampi(card.seq, 0, maxi(hand_n - 1, 0)), maxi(hand_n, 1))
                                var row: HBox3D = view._hand_rows[card.con] if card.con < view._hand_rows.size() else null
                                var hrot := view._hand_card_rotation(card.con, card, row)
                                if cview.is_animating():
                                                cview.retarget_flight(htarget, hrot)
                                elif cview.position.distance_to(htarget) > 0.005:
                                                cview.animate_to(htarget, hrot, 0.22)
                                cview.set_base_y(htarget.y)
                                _update_view_flags(card, cview)
                                return
                var target := view._stack_position(card.con, card.loc, card.seq, false)
                if cview.position.distance_to(target) > 0.001:
                                cview.animate_to(target, cview.rotation, 0.22)
                cview.set_base_y(target.y)
                _update_view_flags(card, cview)


func _sync_board(animating: Dictionary) -> void:
                # remove views of cards that left every zone without a MOVE
                # (REMOVE_CARDS / edge cases) so no orphan meshes linger
                var alive := {}
                for p in 2:
                                for loc in view.state.zones[p]:
                                                for card in view.state.zones[p][loc]:
                                                                if card != null:
                                                                                alive[card] = true
                                                                                # xyz materials live on their host, not in a zone array
                                                                                for material in card.overlay:
                                                                                                if material != null:
                                                                                                                alive[material] = true
                var orphans: Array = []
                for card in view._views:
                                if not alive.has(card):
                                                orphans.append(card)
                for card in orphans:
                                var cview := view._views[card] as DuelCardView
                                if is_instance_valid(cview):
                                                cview.queue_free()
                                view._views.erase(card)
                # refresh every zone
                for p in 2:
                                _sync_zone(p, C.LOCATION_DECK, animating)
                                _sync_zone(p, C.LOCATION_EXTRA, animating)
                                _sync_zone(p, C.LOCATION_GRAVE, animating)
                                _sync_zone(p, C.LOCATION_REMOVED, animating)
                                _sync_zone(p, C.LOCATION_MZONE, animating)
                                _sync_zone(p, C.LOCATION_SZONE, animating)
                                _sync_overlays(p)
                view._layout_hands(false)
                view._update_pile_badges()
                _prefetch_visible_faces()


func _sync_zone(p: int, loc: int, animating: Dictionary) -> void:
                var zone = view.state.zones[p][loc]
                var is_fixed := loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE
                for i in zone.size():
                                var card = zone[i]
                                if card == null:
                                                continue
                                var cview := _ensure_view(card)
                                cview.con = p
                                cview.loc = loc
                                cview.seq = i
                                cview.pos_flag = card.pos
                                var target := view._stack_position(p, loc, i, is_fixed)
                                var anim_kind: Variant = animating.get(card, null)
                                # ROUND 44: a card mid-flight (a paced draw deal / move
                                # flight NOT re-driven by this batch's events) owns its own
                                # tween toward this very slot - the sync path neither
                                # re-poses it (apply_pose would snap the mid-flight
                                # rotation for a frame) nor re-tweens it (that killed the
                                # deal mid-flight - the draw glitch: "it appears in hand
                                # then disappear then drawing animation of it").
                                var in_flight := anim_kind == null and cview.is_animating()
                                if not in_flight:
                                                cview.face_visible = _face_visible(card, loc)
                                                # ROUND 45: the art loads (or the cover falls back) BEFORE
                                                # the refresh tween - a face-up card never pops its
                                                # texture after entering the scene (the same rule the
                                                # paced paths follow)
                                                if cview.face_visible:
                                                                _ensure_face(cview)
                                                cview.refresh_face()
                                                cview.apply_pose()
                                if anim_kind == "arc":
                                                cview.animate_arc_to(target, cview.rotation, 0.4)
                                elif in_flight:
                                                pass
                                elif cview.position.distance_to(target) > 0.001:
                                                cview.animate_to(target, cview.rotation, 0.18)
                                cview.set_base_y(target.y)
                                _update_view_flags(card, cview)
                # piles: only the top card reacts; buried cards are passive
                view._mark_pile(p, loc)


## Places xyz material views on their host card (smaller, stacked).
func _sync_overlays(p: int) -> void:
                var zone: Array = view.state.zones[p][C.LOCATION_MZONE]
                for card in zone:
                                if card == null or card.overlay.is_empty():
                                                continue
                                var host_view: DuelCardView = view._views.get(card)
                                var base: Vector3 = host_view.position if host_view != null \
                                                                else view._stack_position(p, C.LOCATION_MZONE, card.seq, false)
                                for j in card.overlay.size():
                                                var material = card.overlay[j]
                                                if material == null:
                                                                continue
                                                var cview := _ensure_view(material)
                                                cview.con = material.con
                                                cview.loc = material.loc
                                                cview.seq = material.seq
                                                cview.pos_flag = material.pos
                                                cview.face_visible = true
                                                # ROUND 46: the overlay material's art loads BEFORE the pose -
                                                # the small stacked card shows its art (or the cover fallback),
                                                # never a gray quad
                                                if cview.face_texture == null:
                                                                _ensure_face(cview)
                                                cview.apply_pose()
                                                cview.position = base + Vector3(0, 0.085 + j * 0.016, 0)
                                                cview.scale = Vector3(0.62, 0.62, 0.62)
                                                cview.set_base_y(cview.position.y)
                                                cview.hoverable = false
                                                cview.clickable = false
                                                cview.preview_ok = true


func _place_overlay_material(card) -> void:
                _ensure_view(card)
                _sync_overlays(card.con)


## Whether a card's FACE should be rendered on its front quad: your
## hand is face-up to you; grave + banished are public zones; deck and
## extra stacks always show the cover (face-down stacks by nature);
## FIELD cards follow ONLY their face-up / face-down position flag -
## set cards render FACE-DOWN EVEN FOR THEIR OWNER (the owner knows
## what they set; hover / focus previews it through the preview gate,
## preview_ok - not the rendered face).
func _face_visible(card, loc: int) -> bool:
                if loc == C.LOCATION_GRAVE or loc == C.LOCATION_REMOVED:
                                return true
                if loc == C.LOCATION_DECK or loc == C.LOCATION_EXTRA:
                                return false
                if view.state.reveal_all:
                                return true
                if loc == C.LOCATION_HAND:
                                # the viewed side's hand is face-up; the far side stays covered
                                # (self mode swings the perspective every turn / every response)
                                return card.con == view.perspective
                return (card.pos & C.POS_FACEUP) != 0


## Per-card interactivity: preview only for cards the local player may
## see (hidden hands / buried piles stay private) AND the viewer's OWN
## SET CARDS on the field (the owner knows what they set - hover /
## focus previews it even though the card renders face-down).
## ALSO restores hover/click per location: a card view REUSED from a
## buried pile slot (deck burial sets clickable=false for everything
## but the top) keeps that flag when it moves - the opening-hand bug
## where every drawn card but the first was dead to the mouse. Hand
## cards are interactive exactly when their face is visible to the
## viewer (self mode: the side the view is currently showing); field
## cards always react; pile interactivity stays owned by _mark_pile.
func _update_view_flags(card, cview: DuelCardView) -> void:
                if card.loc == C.LOCATION_HAND or card.loc == C.LOCATION_MZONE \
                                                or card.loc == C.LOCATION_SZONE:
                                if card.loc == C.LOCATION_HAND:
                                                # ROUND 49: a card in the LIVE reveal set is
                                                # hoverable / previewable (the viewer may look
                                                # at it while the reveal notice waits)
                                                var may_use := _face_visible(card, card.loc) \
                                                                or view._revealed_cards.has(card)
                                                cview.preview_ok = may_use
                                                cview.hoverable = may_use
                                                cview.clickable = may_use
                                else:
                                                # own field cards (INCLUDING own sets) preview on hover;
                                                # the opponent's only when face-up
                                                cview.preview_ok = card.con == view.perspective \
                                                                                or (card.pos & C.POS_FACEUP) != 0
                                                cview.hoverable = true
                                                cview.clickable = true
                else:
                                cview.preview_ok = false
                # ROUND 34: hand cards carry the SHRUNK collider (the standing
                # card's full-height box formed a wall that could eat rays aimed
                # at the spell/trap row behind it) - everything else gets the
                # full-card box back
                cview.set_hand_collider(cview.loc == C.LOCATION_HAND)
                # live card-state overlay (negated / forbidden): the status word
                # arrives with every QUERY_FULL refresh
                cview.set_state_overlay(int(card.live.get("status", 0)))


func _ensure_view(card) -> DuelCardView:
                if view._views.has(card):
                                return view._views[card]
                var cview := _spawn_view_at_pos(card, view._stack_position(card.con, card.loc, card.seq, false),
                                                Vector3.ZERO)
                _update_view_flags(card, cview)
                return cview


## Creates a view for `card` positioned at the FROM slot (used by
## paced MOVE events - cards fly from where they came from).
func _spawn_view_at(card, from_loc: Dictionary) -> DuelCardView:
                var spawn := view._stack_position(int(from_loc["con"]),
                                                int(from_loc["loc"]) & ~C.LOCATION_OVERLAY, int(from_loc["seq"]), false)
                return _spawn_view_at_pos(card, spawn, Vector3.ZERO)


func _spawn_view_at_pos(card, spawn: Vector3, spawn_rot: Vector3) -> DuelCardView:
                # ROUND 46: the face art is loaded (BLOCKING; the themed cover is
                # the fallback) BEFORE the mesh enters the scene - the card is
                # BUILT with its art already applied, so no transition can ever
                # play over a gray / late-popping texture (the user's "mesh added
                # to scene before loading textures"). Hidden faces (deck / extra
                # piles / the far hand) stay cover-only - the lazy pipeline kept.
                var want_face := _face_visible(card, card.loc)
                var face_tex: Texture2D = null
                if want_face:
                                face_tex = _blocking_face_texture(int(card.code))
                var cview := DuelCardView.new(card.code, CardThumbnailLoader.DEFAULT_TEXTURE, face_tex)
                view.cards_root.add_child(cview)
                cview.clicked.connect(view._on_card_clicked)
                cview.hovered.connect(view._on_card_hovered)
                view._views[card] = cview
                cview.position = spawn
                if spawn_rot != Vector3.ZERO:
                                cview.rotation = spawn_rot
                cview.face_visible = want_face
                cview.refresh_face()
                cview.apply_pose()
                return cview


## ROUND 46: the BLOCKING art fetch for a card that is ABOUT to enter
## the scene / start a transition - called before the mesh is built so
## the material carries the art from the first frame. Returns null
## when the art is missing / fails to decode (the caller then keeps
## face_texture null and the themed cover renders as the face-up
## fallback - see DuelCardView.refresh_face).
func _blocking_face_texture(code: int) -> Texture2D:
                if code == 0:
                                return null
                var tex := CardThumbnailLoader.get_texture_small_blocking(code)
                if tex == CardThumbnailLoader.DEFAULT_TEXTURE:
                                view._art_missing += 1
                                # missing art: mark as requested so the sync path does not
                                # hammer the disk for the same missing file all duel long
                                if not view._face_requested.has(code):
                                                view._face_requested[code] = true
                                return null
                view._art_loaded += 1
                return tex


## Requests the (downscaled) card art for a view whose face may be seen.
## ROUND 44: this uses the BLOCKING fetch - the art (or the cover when
## the file is missing / fails to decode) is applied BEFORE the card
## mesh enters the scene or starts its transition, so a summoned /
## moved / drawn card never pops its texture in mid-animation (the
## user's "mesh added to scene before loading textures of cards,
## should first load the texture first ... before apply card
## transitions and entering the scene").
func _ensure_face(cview: DuelCardView) -> void:
                if cview.code == 0:
                                return
                if cview.face_texture != null:
                                return
                if view._face_requested.has(cview.code):
                                return
                view._face_requested[cview.code] = true
                var tex := CardThumbnailLoader.get_texture_small_blocking(cview.code)
                if tex != CardThumbnailLoader.DEFAULT_TEXTURE:
                                cview.set_face_texture(tex)
                                view._face_requested.erase(cview.code)
                                view._art_loaded += 1
                else:
                                view._art_missing += 1


## Prefetch (downscaled) art for everything that can be seen or is
## about to be revealed: the viewed side's hand, both extra decks and
## the next few cards on top of each deck (the client's shuffle mirror
## knows the true order, so the next draws are warm before they land).
func _prefetch_visible_faces() -> void:
                for p in 2:
                                for card in view.state.zones[p][C.LOCATION_HAND]:
                                                if card == null:
                                                                continue
                                                if _face_visible(card, C.LOCATION_HAND):
                                                                var hv: DuelCardView = view._views.get(card, null)
                                                                if hv != null:
                                                                                _ensure_face(hv)
                                # field cards the viewer can see rendered face-up (set cards
                                # stay cover-rendered - the hover PREVIEW panel reads the
                                # card database, not the 3D texture, so no art is needed)
                                for loc in [C.LOCATION_MZONE, C.LOCATION_SZONE]:
                                                for card in view.state.zones[p][loc]:
                                                                if card == null:
                                                                                continue
                                                                if _face_visible(card, loc):
                                                                                var fv: DuelCardView = view._views.get(card, null)
                                                                                if fv != null:
                                                                                                _ensure_face(fv)
                                for card in view.state.zones[p][C.LOCATION_EXTRA]:
                                                if card == null:
                                                                continue
                                                var ev: DuelCardView = view._views.get(card, null)
                                                if ev != null:
                                                                _ensure_face(ev)
                                var deck: Array = view.state.zones[p][C.LOCATION_DECK]
                                for i in mini(3, deck.size()):
                                                var top: DuelState.Card = deck[deck.size() - 1 - i] as DuelState.Card
                                                if top != null:
                                                                CardThumbnailLoader.get_texture_small(top.code)
