# hand_layout.gd - the HBox3D hand-row layout (centered, bounded, compressing).
# Split out of duel_view_3d.gd (single-responsibility module; the
# root DuelView3D owns the state and delegates here - see the root
# header for the overall design notes).
class_name View3DHandLayout
extends RefCounted

const C := preload("res://gdscripts/duel/DuelConstants.gd")

var view: DuelView3D


func _init(v: DuelView3D) -> void:
                view = v


# ============================================================
# HAND LAYOUT (the HBox3D container rows - centered, bounded,
# compressing)
# ============================================================
## ROUND 36: both hand rows are REAL HBox3D containers (created in
## _build_world, one per side). The row's squeeze budget is measured at
## the row's LIVE plane distance in true world units, and the cards
## never scale - true size like every other card on the table. The
## user's rules:
##   - the row's horizontal dimension never exceeds the side columns'
##     INNER edges (HAND_ROW_MAX_W: the right side of the extra deck
##     zone to the left side of the main deck zone);
##   - the edge-to-edge separation is tiny - 0.1 max (HAND_PREFERRED_GAP,
##     never expanded: the old code accidentally fed card_w + gap into
##     the gap slot, a 0.68-unit separation that read as "expanded
##     separation"); when the row would run past its bound the gap
##     compresses (below zero = overlap) - in REAL TIME while the
##     splitter slides;
##   - the row is CENTERED on the container (the HBox solves the
##     centered layout from the slot markers' box widths).
## The NEAR row (the side the perspective is on) RIDES the camera when
## the pane is narrower than the reference width (see
## _update_hand_row_shift): it keeps its distance from the view, and
## its bound shrinks with the pane (world_width at the row's plane).
func _layout_hands(instant := true) -> void:
                for p in 2:
                                var hand: Array = view.state.zones[p][C.LOCATION_HAND]
                                var row: HBox3D = null
                                if p < view._hand_rows.size():
                                                                row = view._hand_rows[p]
                                if row == null:
                                                                continue
                                # ROUND 45: while the paced timeline runs BEHIND the state, hand
                                # cards whose presentation event (a DRAW / a MOVE into the hand)
                                # has not played yet get NO view at their final slot - they would
                                # pop into the hand and teleport away when the deal starts. Only
                                # the cards that already have views are laid out until the queue
                                # drains (set_timeline_ahead(false) then catches everything up).
                                var laid: Array = []
                                for i in hand.size():
                                                                var hc = hand[i]
                                                                if hc == null:
                                                                                                continue
                                                                if view._timeline_ahead and not view._views.has(hc):
                                                                                                continue
                                                                # ROUND 46: a queued-but-unplayed hand arrival - skip it
                                                                # entirely (see _pending_hand_cards)
                                                                if view._pending_hand_cards.has(hc):
                                                                                                continue
                                                                laid.append(hc)
                                var n := laid.size()
                                # ROUND 48: the row only re-solves when its structure
                                # CHANGED - a count mismatch (a card entered through a
                                # path that did not append, or left) or an explicit
                                # relayout trigger (instant: perspective swing / refit /
                                # pane resize / drift). When the marker count already
                                # matches the hand, the CURRENT solve (centered or
                                # append-extended) stands: a drain-time layout after a
                                # regular draw keeps every card exactly where it rests
                                # ("drawing new cards by ocgapi regulary should not make
                                # resorting").
                                var marker_n := row.get_child_count()
                                # ROUND 48b: the mismatch is measured against the
                                # LAID count (the cards this pass actually places),
                                # NOT the raw hand size - a QUEUED-but-unplayed
                                # arrival (pending / ahead) is in the state hand
                                # already, and "markers != hand.size()" re-solved
                                # the row on EVERY event batch through the pacing
                                # window: the re-centering relayout slid the resting
                                # cards (the "regular draw resorts the hand" the
                                # owner reported; the drawn card's own event appends
                                # its marker a moment later anyway).
                                if instant or marker_n != n:
                                                view._refresh_hand_markers(p, n)
                                view._hand_fit_depth[p] = _plane_depth(p)
                                if n == 0:
                                                if marker_n != 0:
                                                                view._refresh_hand_markers(p, 0)
                                                continue
                                # ROUND 37: the left-to-right stacking step (toward the
                                # camera) - compressed rows stack with each card on top
                                # of its left neighbor
                                var step := view._hand_stack_step(p)
                                # ROUND 45: the resting rotation IS the row's shared rotation -
                                # the OLD code ran apply_pose() (whose generic hand pose differs
                                # from the row billboard) and the per-frame loop snapped the card
                                # right back: the "hand cards rotated then back normal in a
                                # blink" glitch. ROUND 49: the per-card rotation comes from
                                # _hand_card_rotation below (a live-reveal card rests facing
                                # the camera).
                                var marker_i := 0
                                for i in hand.size():
                                                                var card = hand[i]
                                                                if card == null:
                                                                                                continue
                                                                if view._timeline_ahead and not view._views.has(card):
                                                                                                continue
                                                                # ROUND 46: a queued-but-unplayed hand arrival never gets
                                                                # placed at its hand slot (the pop-in: "card appears in hand
                                                                # then disappear then drawing animation of it")
                                                                if view._pending_hand_cards.has(card):
                                                                                                continue
                                                                # ROUND 46 fix: the old `var view := _views[card] if
                                                                # ... else ...` ternary could NOT be type-inferred
                                                                # (Variant vs DuelCardView) - a hard PARSE ERROR that
                                                                # kept the whole duel scene from compiling. Explicit
                                                                # type + get() now.
                                                                var cview: DuelCardView = view._views.get(card, null)
                                                                if cview == null:
                                                                                cview = view._ensure_view(card)
                                                                cview.con = p
                                                                cview.loc = C.LOCATION_HAND
                                                                cview.seq = i
                                                                cview.pos_flag = card.pos
                                                                # ROUND 44/46: a card mid-deal / mid-flight owns its own tween
                                                                # toward its slot. The flight is NEVER snapped anymore (the old
                                                                # instant re-layout KILLED the deal tween mid-air and teleported
                                                                # the card into the hand); it is only RE-TARGETED when the slot
                                                                # itself moved out from under it (camera refit / perspective
                                                                # swing / pane resize re-solved the row).
                                                                var animating := cview.is_animating()
                                                                if not animating:
                                                                                                # ROUND 49: a card in the live reveal set
                                                                                                # keeps its face-up state and its
                                                                                                # faces-to-camera resting rotation
                                                                                                var face_up := view._face_visible(card, C.LOCATION_HAND) \
                                                                                                                or view._revealed_cards.has(card)
                                                                                                cview.face_visible = face_up
                                                                                                cview.note_face(face_up)
                                                                                                # ROUND 51: a face-up hand card whose art is still missing
                                                                                                # (the async-preloaded far side at the first turn, the
                                                                                                # self-mode view swing) gets the BLOCKING gate here: the
                                                                                                # art (or the themed cover) is in place BEFORE the face
                                                                                                # renders - "should not be any card mesh added to scene
                                                                                                # before loading texture before, for both players at first
                                                                                                # turn".
                                                                                                if face_up and cview.face_texture == null:
                                                                                                                view._ensure_face(cview)
                                                                                                cview.rotation = view._hand_card_rotation(p, card, row)
                                                                # ROUND 34: TRUE card size in the hand too - the same mesh
                                                                # scale as deck / field cards
                                                                cview.scale = Vector3.ONE
                                                                # ROUND 38: player-relative marker (the far row is reversed) -
                                                                # world target = the row container's plane + the solved
                                                                # centered x + the stacking step
                                                                var marker_x := view._hand_marker_x(p, marker_i, n, row)
                                                                var target := Vector3(
                                                                                                                                row.position.x + marker_x, row.position.y, row.position.z) \
                                                                                                                                + step * marker_i
                                                                if animating:
                                                                                                # ROUND 46: the flight's destination vs the freshly solved
                                                                                                # slot - only a REAL slot move re-aims the flight (a smooth
                                                                                                # retarget, never the old snap that cut deals mid-air)
                                                                                                var flight_target := cview.tween_target()
                                                                                                if flight_target != Vector3.ZERO \
                                                                                                                and flight_target.distance_to(target) > 0.05:
                                                                                                                cview.retarget_flight(target, cview.rotation)
                                                                                                cview.set_base_y(target.y)
                                                                                                marker_i += 1
                                                                                                continue
                                                                if instant or cview.position.distance_to(target) > 0.005:
                                                                                                cview.animate_to(target, cview.rotation, 0.0 if instant else 0.22, instant)
                                                                cview.set_base_y(target.y)
                                                                view._update_view_flags(card, cview)
                                                                marker_i += 1


## Camera-space depth of one hand row's center - used to detect that
## the squeeze budget changed (camera refits, perspective swings). The
## live ROW position is the reference (the near row rides the camera).
func _plane_depth(p: int) -> float:
                if view.camera == null or p >= view._hand_rows.size():
                                return 0.0
                return -view.camera.to_local(view._hand_rows[p].position).z


## ROUND 45: the scene toggles this around every event batch - true
## while the paced playback queue still holds events (the state is
## already ahead of the view). When it flips back to false the hand
## rows re-layout instantly so any card whose event never animated
## still lands correctly (the safety net).
## ROUND 46: the scene pushes the set of hand cards whose presentation
## event (draw / move-into-hand) is still queued. _layout_hands skips
## them until their event plays (then animate_draw / animate_move own
## the card), so nothing ever pre-places a not-yet-drawn card.
func set_pending_hand_cards(pending: Dictionary) -> void:
                view._pending_hand_cards = pending


func set_timeline_ahead(ahead: bool) -> void:
                if view._timeline_ahead == ahead:
                                return
                view._timeline_ahead = ahead
                if not ahead:
                                # non-instant: mid-flight deals keep their tweens; the
                                # cards that never animated land with a short slide
                                _layout_hands(false)


func _layout_all(instant := true) -> void:
                view._sync_board({})
                view._fit_camera()
                _layout_hands(instant)
