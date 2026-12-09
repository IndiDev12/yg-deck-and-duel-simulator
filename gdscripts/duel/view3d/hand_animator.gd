# hand_animator.gd - hand resort / marker-slot machinery + stat-row screen order.
# Split out of duel_view_3d.gd (single-responsibility module; the
# root DuelView3D owns the state and delegates here - see the root
# header for the overall design notes).
class_name View3DHandAnimator
extends RefCounted

const C := preload("res://gdscripts/duel/DuelConstants.gd")

var view: DuelView3D


func _init(v: DuelView3D) -> void:
                view = v


## ROUND 37: the left-to-right stacking step (world units toward the
## camera per card index). When the row compresses past zero gap the
## cards OVERLAP; each card sits this much closer to the camera than
## the card to its left, so the depth test draws every card ON TOP of
## its left neighbor - "cards on top of each other by order from left
## to right", exactly like a 2D hand row (and the pick ray hits the
## top card first). 6mm per card reads as an invisible slant.
const HAND_STACK_STEP := 0.006


## Fallback camera distance for the hand-plane width estimate (only
## used before the camera transform exists - the real close fit puts
## the hand plane only ~2 world units from the camera, so the fallback
## must match that scale or the first frame would spread the row wide).
const HAND_REF_DIST := 2.6


## ROUND 51: the PRIVACY-PRESERVING resort (MSG_SHUFFLE_HAND and
## every real hand reorder): a real shuffle never shows the
## permutation. The old direct glide-to-new-slot resort let players
## track every face-down card through the permutation ("the animation
## make players able to see where a card in hand even facedown hand
## cards due unsuitable sorting animation").
##   PHASE A (gather): every card glides to the row's CENTER - the
##   cards stack on one spot (each a hair closer to the camera than
##   its left neighbor) so the gathered pile is INDISTINGUISHABLE;
##   PHASE B (hold): a short beat while the pile sits stacked - the
##   engine's new order is applied underneath (the row re-solves its
##   markers; nothing visibly moves);
##   PHASE C (deal): each card flies out of the center pile to its
##   slot BY ITS ORDER, lightly staggered - the pile "deals" into the
##   row, and a viewer can no longer tell which card went where.
func resort_hand(p: int, delay := 0.0) -> void:
                var hand: Array = view.state.zones[p][C.LOCATION_HAND]
                var n := hand.size()
                if n == 0:
                                return
                _refresh_hand_markers(p, n)
                var row: HBox3D = view._hand_rows[p] if p < view._hand_rows.size() else null
                if row == null:
                                return
                var row_rot := view._hand_row_rotation(p, row)
                var step_v := _hand_stack_step(p)
                # PHASE A: gather - everything glides onto the row's center stack.
                # A card still mid-flight joins the pile when its (tiny) stagger
                # ends - the delayed take-over, never a mid-air freeze.
                # ROUND 52: a card whose presentation event has not played yet
                # (pending / timeline-ahead) has NO view and never gets one
                # here - spawning one at its slot was the pop-in / black-mesh
                # bug; its own event owns it.
                for i in n:
                                var card = hand[i]
                                if card == null:
                                                continue
                                var cview: DuelCardView = view._views.get(card, null)
                                if cview == null:
                                                if view._timeline_ahead or view._pending_hand_cards.has(card):
                                                                continue
                                                cview = view._ensure_view(card)
                                cview.con = p
                                cview.loc = C.LOCATION_HAND
                                cview.seq = i
                                cview.pos_flag = card.pos
                                # a card in the live reveal set keeps its face-up state through
                                # the resort
                                var face_up := view._face_visible(card, C.LOCATION_HAND) \
                                                or view._revealed_cards.has(card)
                                cview.face_visible = face_up
                                if face_up and cview.face_texture == null:
                                                var t := view._blocking_face_texture(int(card.code))
                                                if t != null:
                                                                cview.set_face_texture(t)
                                cview.note_face(face_up)
                                cview.scale = Vector3.ONE
                                var center := Vector3(row.position.x, row.position.y, row.position.z) \
                                                + step_v * i
                                cview.animate_shuffle_to(center, row_rot, 0.26, delay + i * 0.02)
                                cview.set_base_y(center.y)
                                view._update_view_flags(card, cview)
                # PHASE B + C: the beat while the pile sits stacked, then the
                # deal-out by order (the reorder itself happens HERE - under the
                # stack, invisibly: the row re-solves and every card takes its
                # new slot from the pile).
                # ROUND 52: the deal starts only after EVERY gather flight has
                # COMPLETED - the gather carries a per-card stagger (i * 0.02),
                # so its true end is 0.26 + (n - 1) * 0.02 after `delay`. The
                # old timer fired at delay + 0.36 flat: with more than a
                # handful of cards the last gatherers were STILL IN FLIGHT when
                # the deal re-aimed them - a viewer could track a face-down
                # card from its old slot straight to its new one ("the animation
                # make players able to see where a card in hand even facedown
                # hand cards"). The pile now fully forms BEFORE it deals.
                var fp := p
                var gather_end := delay + 0.26 + 0.02 * maxi(n - 1, 0)
                var ftimer := view.get_tree().create_timer(gather_end + 0.12)
                ftimer.timeout.connect(func() -> void:
                                if not is_instance_valid(view) or view.state == null:
                                                return
                                var hand2: Array = view.state.zones[fp][C.LOCATION_HAND]
                                var row2: HBox3D = view._hand_rows[fp] if fp < view._hand_rows.size() else null
                                if row2 == null:
                                                return
                                var n2 := hand2.size()
                                if n2 == 0:
                                                return
                                view._refresh_hand_markers(fp, n2)
                                var rot2 := view._hand_row_rotation(fp, row2)
                                for j in n2:
                                                var card2 = hand2[j]
                                                if card2 == null:
                                                                continue
                                                if not view._views.has(card2):
                                                                continue
                                                if view._pending_hand_cards.has(card2):
                                                                continue
                                                var cv: DuelCardView = view._views[card2]
                                                if not is_instance_valid(cv):
                                                                continue
                                                cv.seq = j
                                                var slot := Vector3(row2.position.x + _hand_marker_x(fp, j, n2, row2),
                                                                row2.position.y, row2.position.z) \
                                                                + _hand_stack_step(fp) * j
                                                cv.animate_shuffle_to(slot, rot2, 0.30, j * 0.045)
                                                cv.set_base_y(slot.y)
                                                view._update_view_flags(card2, cv)
                )

## ROUND 51: the RECENTER (an add's phase 2 / a plain re-solve): the
## row re-solves for its CURRENT count and every card GLIDES to its
## slot - no gather, no reorder (the ORDER never changes here, so
## nothing can be tracked through it). The hand-add's phase-2 resort
## fires this the moment the add's phase-1 flight completes ("then
## after completing that animation the next animation directly is
## resorting hand cards").
func recenter_hand(p: int, delay := 0.0) -> void:
                var hand: Array = view.state.zones[p][C.LOCATION_HAND]
                var n := hand.size()
                if n == 0:
                                return
                _refresh_hand_markers(p, n)
                var row: HBox3D = view._hand_rows[p] if p < view._hand_rows.size() else null
                if row == null:
                                return
                var row_rot := view._hand_row_rotation(p, row)
                for i in n:
                                var card = hand[i]
                                if card == null:
                                                continue
                                var cview: DuelCardView = view._views.get(card, null)
                                if cview == null:
                                                # ROUND 52: a card without a view is a pending /
                                                # never-animated one while the state runs ahead -
                                                # NEVER spawned here at its final slot (the pop-in
                                                # / black-mesh bug); its own event owns it.
                                                if view._timeline_ahead or view._pending_hand_cards.has(card):
                                                                continue
                                                cview = view._ensure_view(card)
                                cview.con = p
                                cview.loc = C.LOCATION_HAND
                                cview.seq = i
                                cview.pos_flag = card.pos
                                var face_up := view._face_visible(card, C.LOCATION_HAND) \
                                                or view._revealed_cards.has(card)
                                cview.face_visible = face_up
                                if face_up and cview.face_texture == null:
                                                var t := view._blocking_face_texture(int(card.code))
                                                if t != null:
                                                                cview.set_face_texture(t)
                                cview.note_face(face_up)
                                cview.scale = Vector3.ONE
                                var marker_x := _hand_marker_x(p, i, n, row)
                                var target := Vector3(row.position.x + marker_x, row.position.y, row.position.z) \
                                                + _hand_stack_step(p) * i
                                if cview.is_animating():
                                                # a card still mid-flight is re-aimed at once - a fresh tween
                                                # would KILL its flight and freeze it mid-air
                                                cview.retarget_flight(target, row_rot)
                                                cview.set_base_y(target.y)
                                                view._update_view_flags(card, cview)
                                                continue
                                if cview.position.distance_to(target) > 0.005:
                                                cview.animate_shuffle_to(target, row_rot, 0.3, delay + i * 0.045)
                                                cview.set_base_y(target.y)
                                view._update_view_flags(card, cview)

## ROUND 47/48/49: ATK stays LEFT of DEF in SCREEN SPACE whatever the view
## (perspective swings, the duel-settings camera rig's yaw / roll). Each
## stat row's ATK and DEF labels are unprojected; when their screen order
## is wrong the row's children re-order and re-layout. The swap is
## STATELESS - the wrong screen order is the trigger, the atk index picks
## the direction. ROUND 49: the pass runs EVERY frame on EVERY row (the
## round-48 camera gate + invisible-row skip kept LATE-VISIBLE rows at the
## wrong order - a monster summoned while viewing the other player's side
## rendered ATK right of DEF). The old meta-tracked branches only fired for
## "reversed + sa<=sd" (un-flip) and "not reversed + sa>sd" (flip), so
## the row that was already REVERSED and THEN read wrong on screen
## (the swing back to the near view) matched NEITHER branch and stayed
## wrong forever ("STILL when other player's perspective view, atk and
## def field texts wrong order"). The invariant is simply: sa.x <= sd.x
## after the pass - whenever the measured order is wrong, swap; a
## correct order is a no-op (stable, no oscillation).
func _refresh_stat_row_orders() -> void:
                if view.camera == null or view._zone_stat_rows.is_empty():
                                return
                var vp := view.get_viewport()
                if vp == null:
                                return
                var vis := vp.get_visible_rect().size
                if vis.x <= 1.0 or vis.y <= 1.0:
                                return
                # ROUND 49: the pass runs EVERY frame and covers EVERY row -
                # the round-48 camera-transform gate + the invisible-row skip
                # left a row that turned visible under a STATIONARY camera (a
                # monster summoned while viewing the other player's side) at
                # its wrong order forever ("STILL when other player's
                # perspective view, atk and def field texts wrong order").
                # The check is two unprojects per row and the swap only fires
                # on a WRONG order (stateless, idempotent, no oscillation).
                for key in view._zone_stat_rows:
                                var rd: Dictionary = view._zone_stat_rows[key]
                                var row := rd.get("row", null) as HBox3D
                                var atk_l := rd.get("atk", null) as Label3D
                                var def_l := rd.get("def", null) as Label3D
                                if row == null or atk_l == null or def_l == null:
                                                continue
                                var sa := view.camera.unproject_position(atk_l.global_position)
                                var sd := view.camera.unproject_position(def_l.global_position)
                                if sa.x > sd.x:
                                                # ATK fell right of DEF on screen: the row takes the
                                                # OTHER of its two orders ([atk,/,def] <-> [def,/,atk])
                                                # - whichever produces ATK on the screen left for the
                                                # CURRENT view. Stateless: the wrong screen order is
                                                # the trigger, the atk index picks the direction.
                                                if atk_l.get_index() == 0:
                                                                # [atk, /, def] reads wrong -> [def, /, atk]
                                                                row.move_child(def_l, 0)
                                                                row.move_child(atk_l, row.get_child_count() - 1)
                                                else:
                                                                # [def, /, atk] reads wrong -> [atk, /, def]
                                                                row.move_child(atk_l, 0)
                                                                row.move_child(def_l, row.get_child_count() - 1)
                                                row.relayout()


## Deck shuffle feedback: the pile wiggles.
func play_shuffle_wiggle(p: int) -> void:
                var zone: Array = view.state.zones[p][C.LOCATION_DECK]
                for card in zone:
                                var cview: DuelCardView = view._views.get(card)
                                if cview != null and is_instance_valid(cview):
                                                cview.play_wiggle(0.4, 0.4)


## Configures the row container's live budget (the visible world width
## at the row's plane, capped by the side columns' inner edges) and
## rebuilds its slot markers for n cards; the container's own relayout()
## solves the centered, bounded row.
func _refresh_hand_markers(p: int, n: int) -> void:
                if p >= view._hand_rows.size() or view._hand_rows[p] == null:
                                return
                var row: HBox3D = view._hand_rows[p]
                var aspect := view._last_aspect if view._last_aspect > 0.0 else 1.78
                var hfov_half := atan(tan(deg_to_rad(view.CAM_FOV) * 0.5) * aspect)
                var plane_dist := HAND_REF_DIST
                if view.camera != null:
                                var depth := -view.camera.to_local(row.position).z
                                if depth > 0.05:
                                                plane_dist = depth
                var world_width := 2.0 * plane_dist * tan(hfov_half)
                row.separation = view.HAND_PREFERRED_GAP
                row.max_width = minf(view.HAND_ROW_MAX_W, world_width)
                for c in row.get_children():
                                if c is Node3D:
                                                row.remove_child(c)
                                                c.queue_free()
                # ROUND 48: a full re-solve rebuilds every marker - no appended
                # markers remain past the solved layout
                view._appended_markers[p] = 0
                for _i in n:
                                var marker := Node3D.new()
                                marker.set_meta("box_width", DuelCardView.CARD_W)
                                row.add_child(marker)
                row.relayout()


## A hand slot for index i of n - a PURE READ of the row's current
## marker solve (ROUND 48: the old version re-solved the row on every
## call, which re-centered everything - the draw path now decides
## explicitly when the row re-solves). The markers must already match
## the hand count (the draw / move / layout paths maintain them); a
## missing marker falls back to an edge extension.
func _hand_slot_at(p: int, i: int, n: int) -> Vector3:
                var row: HBox3D = null
                if p < view._hand_rows.size():
                                row = view._hand_rows[p]
                if row == null:
                                return Vector3(0.0, view.HAND_Y, view.HAND_Z * (1.0 if p == 0 else -1.0))
                var marker_i := i if p == 0 else n - 1 - i
                var solved := row.get_child_count() - int(view._appended_markers[p])
                while solved + int(view._appended_markers[p]) <= marker_i:
                                _append_hand_marker(p)
                var step := _hand_stack_step(p) * i
                var marker_x := _hand_marker_x(p, i, n, row)
                return Vector3(row.position.x + marker_x, row.position.y, row.position.z) + step


## ROUND 48: the APPEND slot - where a drawn / added card lands
## WITHOUT touching the resting row: past the current PLAYER-RELATIVE
## RIGHT edge (p == 0: beyond the last marker; p == 1: beyond the first -
## the far player's own right). Each call GROWS the row to `n_total`
## markers (written directly - no relayout, no re-center of the resting
## cards), so a multi-card draw appends its cards side by side and every
## card reads its own marker. The resting cards never move: "drawing
## new cards by ocgapi regulary should not make resorting".
func _hand_append_slot(p: int, hand_idx: int, n_total: int, seed_x := INF) -> Vector3:
                var row: HBox3D = null
                if p < view._hand_rows.size():
                                row = view._hand_rows[p]
                if row == null:
                                return Vector3(0.0, view.HAND_Y, view.HAND_Z * (1.0 if p == 0 else -1.0))
                # ROUND 48b: grow the row to n_total markers - each append
                # extends the PLAYER-RELATIVE RIGHT edge (p == 0: past the
                # last marker; p == 1: past the first). The grown markers map
                # ONE-TO-ONE onto the hand (p == 0: child == hand index;
                # p == 1: child == n-1-hand index), so the slot is a direct
                # marker read - stable for every card of the event however
                # many markers one call appended. The old "solved + k" math
                # broke on a row grown ENTIRELY by appends (the opening
                # deal's seed growth leaves appended == child_count, solved
                # == 0): the next draw read child 0 - the LEFTMOST slot -
                # and the card LANDED ON the first card while its own
                # marker slot stayed empty (the probe's deal-cuts; the
                # owner's "black meshes or empty space in their places").
                while row.get_child_count() < n_total:
                                # the seed applies to the very FIRST marker of an
                                # empty row (the centered-growth anchor) only
                                _append_hand_marker(p,
                                                seed_x if row.get_child_count() == 0 else INF)
                var mi := hand_idx if p == 0 else row.get_child_count() - 1 - hand_idx
                mi = clampi(mi, 0, row.get_child_count() - 1)
                var marker := row.get_child(mi) as Node3D
                var x := marker.position.x if marker != null else 0.0
                # the depth step: the card rides at its ARRAY index so a
                # compressed overlap still stacks it on top of its left
                # neighbor (the same step _hand_slot_at gives the index)
                var step := _hand_stack_step(p) * maxi(hand_idx, 0)
                return Vector3(row.position.x + x, row.position.y, row.position.z) + step


## ROUND 48: ONE marker appended at the player-relative right edge of
## the CURRENT solve - the marker's x extends the row by (sep + CARD_W)
## past the current edge and every existing marker keeps its position
## (NO relayout / re-center: the row's uncentered state is BY DESIGN
## until the next full re-solve - an exit, an add's resort, a shuffle or
## a relayout event).
## ROUND 48: the SEED anchor - when an EMPTY row starts receiving cards
## (the opening deal / the first add), the first appended card starts at
## the slot the CENTERED row of n would give the player-relative LEFT
## card (p == 0) / the RIGHT card (p == 1), so the row grows toward the
## player's right and ends exactly centered - no pre-reserved slots, no
## re-centering movement, just the growth.
func _hand_seed_anchor(p: int, n: int) -> float:
                if n <= 1:
                                return 0.0
                var row: HBox3D = null
                if p < view._hand_rows.size():
                                row = view._hand_rows[p]
                var bound := row.max_width if row != null else 0.0
                var sep := view.HAND_PREFERRED_GAP
                var total := n * DuelCardView.CARD_W + (n - 1) * sep
                if bound > 0.0 and total > bound:
                                sep = (bound - n * DuelCardView.CARD_W) / float(n - 1)
                                total = n * DuelCardView.CARD_W + (n - 1) * sep
                if p == 0:
                                return -total * 0.5 + DuelCardView.CARD_W * 0.5
                return total * 0.5 - DuelCardView.CARD_W * 0.5


func _append_hand_marker(p: int, seed_x := INF) -> float:
                var row: HBox3D = null
                if p < view._hand_rows.size():
                                row = view._hand_rows[p]
                if row == null:
                                return 0.0
                var marker := Node3D.new()
                marker.set_meta("box_width", DuelCardView.CARD_W)
                var kids: Array[Node] = []
                for child in row.get_children():
                                if child is Node3D and is_instance_valid(child):
                                                kids.append(child)
                var sep := view.HAND_PREFERRED_GAP
                if kids.size() >= 2:
                                # the live edge-to-edge separation of the current solve
                                # (p == 0 reads the rightmost pair, p == 1 the leftmost)
                                if p == 0:
                                                sep = (kids[kids.size() - 1].position as Vector3).x \
                                                                - (kids[kids.size() - 2].position as Vector3).x \
                                                                - DuelCardView.CARD_W
                                else:
                                                sep = (kids[1].position as Vector3).x \
                                                                - (kids[0].position as Vector3).x \
                                                                - DuelCardView.CARD_W
                sep = clampf(sep, 0.0, view.HAND_PREFERRED_GAP)
                var x := 0.0
                if kids.size() == 0:
                                # an empty row: the SEED anchor (the centered-growth
                                # start) or the row center when none was given
                                x = seed_x if seed_x != INF else 0.0
                elif p == 0:
                                x = (kids[kids.size() - 1].position as Vector3).x \
                                                + DuelCardView.CARD_W + sep
                else:
                                x = (kids[0].position as Vector3).x \
                                                - DuelCardView.CARD_W - sep
                marker.position = Vector3(x, 0.0, 0.0)
                row.add_child(marker)
                if p == 1:
                                # the far player's newest card rides the FIRST marker
                                row.move_child(marker, 0)
                view._appended_markers[p] = int(view._appended_markers[p]) + 1
                return x


## ROUND 38: the row-local x of hand index i - PLAYER-RELATIVE. Both
## HBox3D rows lay children left-to-right along world +X; the FAR
## player (p == 1) sits across the table, so their left-to-right runs
## along world -X: their hand indices map to the row's markers in
## REVERSED order (the newest card - the end of the hand array - sits on
## that player's RIGHT, not the near viewer's right).
func _hand_marker_x(p: int, i: int, n: int, row: HBox3D) -> float:
                if row == null or n <= 0:
                                return 0.0
                var mi := i if p == 0 else n - 1 - i
                if mi < 0 or mi >= row.get_child_count():
                                return 0.0
                var marker := row.get_child(mi) as Node3D
                if marker == null:
                                return 0.0
                return marker.position.x


## ROUND 37: the per-index stacking step toward the camera (see
## HAND_STACK_STEP) - card i sits `i` steps closer to the view, so a
## compressed row stacks left-to-right with each card on top of its
## left neighbor.
func _hand_stack_step(p: int) -> Vector3:
                if view.camera == null or p >= view._hand_rows.size() or view._hand_rows[p] == null:
                                return Vector3.ZERO
                var d := view.camera.global_position - view._hand_rows[p].position
                if d.length_squared() < 0.0001:
                                return Vector3.ZERO
                return d.normalized() * HAND_STACK_STEP
