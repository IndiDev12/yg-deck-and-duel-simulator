# scene/event_players.gd
# Event-player module of the Duel scene (DuelScene) - split from
# duel_scene.gd, zero behavior change. Plays one parsed engine event
# (view animations, banners, reveals, videos), holds the per-event
# pacing and drains the timeline into prompts / results.
class_name SceneEventPlayers
extends RefCounted

const C := preload("res://gdscripts/duel/DuelConstants.gd")

var view: DuelScene

func _init(v: DuelScene) -> void:
                view = v

## Plays one parsed engine event: view animations, banners, reveals.
func _play_event(e: Dictionary) -> void:
                if view.view == null or view.driver == null:
                                return
                # ROUND 46: this event PRESENTS the cards it moves into the hand -
                # they leave the pending set right now (animate_draw / animate_move
                # own them from here on)
                view.timeline._untrack_pending_hand_event(e)
                match int(e["id"]):
                                C.MSG_NEW_TURN:
                                                var p := int(e["player"])
                                                AudioManager.play_duel("turn")
                                                if view.duel_mode == C.MODE_SELF:
                                                                view.view.set_perspective(p)
                                                                view.banners.show_turn("%s'S TURN" % view._side_name(p).to_upper())
                                                elif p == view.driver.local_player:
                                                                view.banners.show_turn("YOUR TURN")
                                                else:
                                                                view.banners.show_turn("%s'S TURN" % view.opponent_nickname.to_upper())
                                                # ROUND 41: the console re-tints on the turn change
                                                # (red while the opponent holds the turn)
                                                view.hud_mod._refresh_hud_static()
                                                view.hud_mod._update_phase_bar()
                                C.MSG_NEW_PHASE:
                                                view.banners.show_phase(C.PHASE_NAMES.get(int(e["phase"]), "..."))
                                                AudioManager.play_duel("phase")
                                                view.hud_mod._refresh_hud_static()
                                                view.hud_mod._update_phase_bar()
                                C.MSG_DRAW:
                                                view.view.animate_draw(e)
                                                AudioManager.play_duel("draw")
                                C.MSG_MOVE:
                                                view.view.animate_move(e)
                                                AudioManager.play_duel("move")
                                                if int(e["reason"]) & C.REASON_DESTROY:
                                                                AudioManager.play_anim("destroy")
                                                                view.view.play_vfx(&"destroy", _view_at_loc(e["from"]))
                                                _announce_move_reason(e)
                                C.MSG_POS_CHANGE, C.MSG_SET:
                                                view.view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
                                                AudioManager.play_duel("flip")
                                                # ROUND 44: the card being placed / set is the
                                                # acting card (its thumbnail rides the prompts that
                                                # follow - position / zone selection)
                                                view._action_card_code = int(e.get("code", view._action_card_code))
                                C.MSG_SUMMONING:
                                                view.view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
                                                view._action_card_code = int(e["code"])
                                                if view._anim_view_on():
                                                                view.anim_view.play_summon(int(e["code"]))
                                                _play_video(int(e["code"]), &"summon")
                                C.MSG_SPSUMMONING:
                                                view.view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
                                                view._action_card_code = int(e["code"])
                                                if view._anim_view_on():
                                                                view.anim_view.play_summon(int(e["code"]))
                                                _play_video(int(e["code"]), &"summon")
                                C.MSG_FLIPSUMMONING:
                                                view.view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
                                                view._action_card_code = int(e["code"])
                                                if view._anim_view_on():
                                                                view.anim_view.play_summon(int(e["code"]))
                                                _play_video(int(e["code"]), &"summon")
                                C.MSG_CHAINING:
                                                # ROUND 38: the activation plays in the EMBEDDED
                                                # animation view (shockwave echo, no physical mesh
                                                # movement on the board) + the chain badge
                                                # ROUND 41: the chain overlay only marks chains of
                                                # TWO OR MORE links (a single activation is the
                                                # anim view's business alone)
                                                view._action_card_code = int(e.get("code", view._action_card_code))
                                                if view._anim_view_on():
                                                                view.anim_view.play_activate(int(e["code"]))
                                                if view.driver.state.chain.size() >= 2:
                                                                view.view.show_chain_badge(e["handler"], view.driver.state.chain.size())
                                C.MSG_CHAINED:
                                                view.view.settle_chain_link(int(e["chain_count"]))
                                C.MSG_CHAIN_SOLVED:
                                                view.view.remove_chain_badge(view.driver.state.chain.size() + 1)
                                C.MSG_CHAIN_END:
                                                view.view.clear_chain_badges()
                                C.MSG_CHAIN_NEGATED:
                                                if not view.driver.state.chain.is_empty():
                                                                AudioManager.play_anim("negate")
                                                                var link: Dictionary = view.driver.state.chain[mini(int(e["chain_count"]) - 1, view.driver.state.chain.size() - 1)]
                                                                view.view.play_vfx(&"negate", _view_at_loc(link["handler"]))
                                C.MSG_ATTACK:
                                                view.view.play_attack(e["attacker"], e["target"])
                                                AudioManager.play_anim("attack")
                                                var atk_card := view.driver.state.get_card(int(e["attacker"]["con"]), int(e["attacker"]["loc"]), int(e["attacker"]["seq"]))
                                                if atk_card != null:
                                                                _play_video(atk_card.code, &"attack")
                                C.MSG_BATTLE:
                                                view.view.play_battle_result(int(e["bd"]), int(e["bd2"]), e["attacker"], e["target"])
                                                AudioManager.play_anim("battle")
                                C.MSG_DAMAGE:
                                                view.hud_mod._note_lp_change(int(e["player"]), -int(e["amount"]), "damage")
                                                AudioManager.play_duel("lp")
                                                view.hud_mod._animate_lp()
                                C.MSG_RECOVER:
                                                view.hud_mod._note_lp_change(int(e["player"]), int(e["amount"]), "recovery")
                                                AudioManager.play_duel("lp")
                                                view.hud_mod._animate_lp()
                                C.MSG_PAY_LPCOST:
                                                view.hud_mod._note_lp_change(int(e["player"]), -int(e["amount"]), "cost")
                                                view.hud_mod._animate_lp()
                                C.MSG_LPUPDATE:
                                                # the state already applied the event - the last
                                                # RENDERED value (_lp_shown) is the pre-change LP
                                                view.hud_mod._note_lp_change(int(e["player"]),
                                                                                int(e["lp"]) - int(view._lp_shown[int(e["player"])]),
                                                                                "set")
                                                view.hud_mod._animate_lp()
                                C.MSG_SHUFFLE_DECK:
                                                view.view.play_shuffle_wiggle(int(e["player"]))
                                                AudioManager.play_duel("shuffle")
                                                if int(e["player"]) == view.driver.local_player:
                                                                view.hud_mod._on_status_text("Your deck was shuffled")
                                C.MSG_HINT:
                                                _play_hint(e)
                                C.MSG_SHUFFLE_HAND:
                                                # ROUND 47: a hand shuffle RESORTS smoothly - the state
                                                # already holds the engine's new order (the ocgapi
                                                # shuffle case); every card GLIDES to its new slot with a
                                                # small stagger + arc instead of the old whole-board
                                                # re-sync that snapped all cards at once
                                                view.view.resort_hand(int(e["player"]))
                                                AudioManager.play_duel("shuffle")
                                C.MSG_CONFIRM_CARDS:
                                                # ROUND 48: a REVEAL - hand cards flip FACE-UP toward
                                                # the viewer, a notice popup waits for the OK, then the
                                                # flip reverses and the cards return to their original
                                                # visibility (the owner's spec). Non-hand confirms get
                                                # a status line only.
                                                _play_confirm_cards(e)
                                C.MSG_SHUFFLE_EXTRA, C.MSG_SWAP_GRAVE_DECK, \
                                C.MSG_TAG_SWAP, C.MSG_REMOVE_CARDS:
                                                view.view.sync_from_events([e])
                                                AudioManager.play_duel("shuffle")
                                                if int(e["id"]) == C.MSG_TAG_SWAP:
                                                                view._on_tag_swap(int(e["player"]))
                                _:
                                                pass


## ROUND 48: one MSG_CONFIRM_CARDS event. Hand cards whose faces are
## HIDDEN to the current viewer flip face-up with a smooth rotation
## (their art is blocking-loaded first - the forced texture rule), a
## centered notice popup waits for the player's OK (the timeline HOLDS),
## then the flip animation inverts and every card returns to its
## original visibility. Cards already face-up to the viewer (own hand)
## need no animation - the reveal is a status line.
## In REPLAY mode the notice auto-confirms after a beat (no input).
func _play_confirm_cards(e: Dictionary) -> void:
                if view.view == null or not is_instance_valid(view.view) or view.driver == null or view.driver.state == null:
                                return
                var cards: Array = e.get("cards", [])
                if cards.is_empty():
                                return
                # ROUND 51: the apply-time IDENTITY list (event_apply tags the
                # exact Card objects while the state still matches this event's
                # stream position) - the reveal can never name the wrong card.
                var tagged: Array = e.get("_cards", [])
                # the HAND cards among the confirmed ones (all one side)
                var side := -1
                for ref in cards:
                                var con := int(ref.get("con", -1))
                                var loc := int(ref.get("loc", 0)) & ~C.LOCATION_OVERLAY
                                if loc == C.LOCATION_HAND:
                                                side = con
                if side < 0:
                                # a non-hand reveal (set cards / piles): say it, move on
                                var whose := view._side_name(int((cards[0] as Dictionary).get("con", 0)))
                                view.hud_mod._on_status_text("%s reveals %d card(s)" % [whose, cards.size()])
                                return
                # ROUND 51: the reveal plays for BOTH sides - the own side's
                # reveal (its hand already face-up to the viewer) turns its faces
                # to the OTHER player: the 180-degree flip ANIMATION is seen by
                # both players whichever side reveals ("should be seen by both
                # players, not just the other player"). The opponent's reveal
                # turns its faces toward the viewer as before.
                var whose_hand := view._side_name(side)
                view._reveal_hold = true
                view._reveal_side = side
                var dur := view.view.reveal_hand_cards(side, cards, tagged)
                # how many of the confirmed refs are hand cards of that side
                var reveal_n := 0
                for ref in cards:
                                if int((ref as Dictionary).get("loc", 0)) & ~C.LOCATION_OVERLAY == C.LOCATION_HAND \
                                                and int((ref as Dictionary).get("con", -1)) == side:
                                                reveal_n += 1
                var hand_total: int = (view.driver.state.zones[side][C.LOCATION_HAND] as Array).size()
                var reveal_title := "%s's hand is revealed" % whose_hand
                if reveal_n < hand_total:
                                reveal_title = "%s reveals %d card(s)" % [whose_hand, reveal_n]
                view.popup.show_notice(
                                reveal_title,
                                "Take a look - OK flips the cards back",
                                "OK")
                view.popup.set_message_type(view.prompts._popup_type_name(C.MSG_CONFIRM_CARDS))
                AudioManager.play_duel("flip")
                if view._replay_mode:
                                # scripted: no player input - confirm after a beat
                                var tw := view.get_tree().create_timer(0.6 + dur + 1.2)
                                tw.timeout.connect(_on_reveal_notice_confirmed)
                view._event_hold = maxf(view._event_hold, dur + 0.05)


## ROUND 48: the reveal notice's OK - flip the cards back (the inverting
## animation), hold the timeline for the flip, then resume the playback.
func _on_reveal_notice_confirmed() -> void:
                if not view._reveal_hold:
                                return
                view._reveal_hold = false
                if view.view == null or not is_instance_valid(view.view):
                                return
                var dur := view.view.unreveal_hand_cards(view._reveal_side)
                view._reveal_side = -1
                AudioManager.play_duel("flip")
                if view.popup != null and is_instance_valid(view.popup) and view.popup.is_open():
                                view.popup._close()
                view._event_hold = maxf(view._event_hold, dur + 0.2)


## A card moved to a public pile: say WHY (and by WHICH card) on the
## status line - every case gets a message (hand limit, fusion material,
## tribute, battle, cost, effect, game rules ...) straight from the
## engine's REASON bits + the tracked cause card.
func _announce_move_reason(e: Dictionary) -> void:
                var to: Dictionary = e["to"]
                var loc := int(to.get("loc", 0)) & ~C.LOCATION_OVERLAY
                if loc != C.LOCATION_GRAVE and loc != C.LOCATION_REMOVED:
                                return
                var card_name := view.hud_mod._card_name(int(e.get("code", 0)))
                var pile := "graveyard" if loc == C.LOCATION_GRAVE else "banished zone"
                var whose := view._side_name(int(to.get("con", 0)))
                # the state already applied the MOVE - read the tracked cause card
                # (the chain's effect card, the battle attacker, the summoned
                # card that used tributes / materials)
                var cause_name := ""
                if view.driver != null and view.driver.state != null:
                                var card = view.driver.state.get_card(int(to.get("con", 0)), loc,
                                                                int(to.get("seq", 0)))
                                if card != null and int(card.cause_code) != 0:
                                                cause_name = view.hud_mod._card_name(int(card.cause_code))
                view.hud_mod._on_status_text("%s was sent to %s's %s - %s" % [
                                                card_name, whose, pile,
                                                C.reason_text_full(int(e.get("reason", 0)), cause_name),
                ])


## One HINT message: SELECTMSG texts become the header of the select
## they precede; MESSAGE texts reach the status line; OPSELECTED /
## others are logged only (the engine hint stream is debug-visible in
## the F12 console).
func _play_hint(e: Dictionary) -> void:
                var htype := int(e.get("hint_type", 0))
                var value := int(e.get("value", 0))
                match htype:
                                3:  # HINT_SELECTMSG - decodes through the string tables
                                                var text := CardDatabase.decode_description(value)
                                                if not text.is_empty():
                                                                view._last_select_hint = text
                                2:  # HINT_MESSAGE - an engine message line
                                                var msg := CardDatabase.decode_description(value)
                                                if not msg.is_empty():
                                                                view.hud_mod._on_status_text(msg)
                                _:
                                                pass


## How long the timeline holds after one event (seconds) - the pacing
## of the duel flow. ROUND 38: replays divide the hold by the replay
## speed (1x / 2x / 4x).
func _event_delay(e: Dictionary) -> float:
                var base := 0.04
                match int(e["id"]):
                                C.MSG_NEW_TURN: base = 1.0
                                C.MSG_NEW_PHASE: base = 0.65
                                C.MSG_DRAW:
                                                # ROUND 49/52: the hold covers the REAL two-phase
                                                # deal - each card starts 0.14s after the last and
                                                # its flight runs 0.4s; the moment the LAST flight
                                                # completes the phase-2 RECENTER runs (0.3s + a
                                                # 0.045s stagger per card). The hold must cover
                                                # BOTH phases or the next event cuts the recenter
                                                # mid-glide (the "displacement not updating"
                                                # report).
                                                var dr_n := (e["cards"] as Array).size()
                                                base = 0.14 * (dr_n - 1) + 0.4 + 0.02 \
                                                                + 0.3 + 0.045 * maxi(dr_n - 1, 0) + 0.15
                                C.MSG_MOVE:
                                                # ROUND 49: a move INTO the hand runs the two-phase
                                                # add - a 0.42s flight, then the resort glide
                                                # (0.3s + a 0.045s stagger per card) - the hold
                                                # must cover the whole sequence or the next event
                                                # freezes the new card at its spawn ("stuck in 3d
                                                # at deck mesh"). Any other move is the plain
                                                # 0.42s arc.
                                                var to_loc := int(e.get("to", {}).get("loc", 0)) & ~C.LOCATION_OVERLAY
                                                if to_loc == C.LOCATION_HAND:
                                                                var hn: int = 0
                                                                if view.driver != null and view.driver.state != null:
                                                                                hn = (view.driver.state.zones[int(e["to"]["con"])][C.LOCATION_HAND] as Array).size()
                                                                base = 0.42 + 0.02 + 0.3 + 0.045 * maxi(hn - 1, 0) + 0.18
                                                else:
                                                                base = 0.45
                                C.MSG_SUMMONING, C.MSG_SPSUMMONING, C.MSG_FLIPSUMMONING: base = 0.45
                                C.MSG_CHAINING: base = 0.4
                                C.MSG_ATTACK: base = 0.45
                                C.MSG_BATTLE: base = 0.4
                                C.MSG_SHUFFLE_DECK: base = 0.35
                                C.MSG_SHUFFLE_HAND:
                                                # ROUND 51/52: the 3-phase privacy resort - the
                                                # gather (0.26 + a 0.02 stagger per card), the
                                                # stacked beat (0.12), the deal-out (0.30 + a
                                                # 0.045 stagger per card). The hold covers the
                                                # whole sequence or the next event cuts the
                                                # resort mid-deal.
                                                var sh_n := 0
                                                if view.driver != null and view.driver.state != null:
                                                                sh_n = (view.driver.state.zones[int(e["player"])][C.LOCATION_HAND] as Array).size()
                                                base = 0.26 + 0.02 * maxi(sh_n - 1, 0) + 0.12 \
                                                                + 0.30 + 0.045 * maxi(sh_n - 1, 0) + 0.15
                                C.MSG_CONFIRM_CARDS:
                                                # ROUND 51: the reveal flip (0.45) plays before anything else;
                                                # the notice itself holds the timeline until the OK
                                                base = 0.5
                                C.MSG_DAMAGE, C.MSG_RECOVER, C.MSG_PAY_LPCOST, C.MSG_LPUPDATE: base = 0.2
                                _: base = 0.04
                if view._replay_mode:
                                return base / view._replay_speed
                # ROUND 41: the duel settings' playback speed (Instant = 0: every
                # event plays back-to-back with no holds)
                return base * view._anim_speed_factor()


## The queue drained: catch the board up, then present whatever was
## waiting for the playback (prompt UI / duel result). ROUND 38: in
## REPLAY mode the next recorded response feeds the engine here (the
## playback pulse - the recorded responses drive the whole duel).
func _finish_timeline() -> void:
                view._timeline_active = false
                if view.view != null and is_instance_valid(view.view):
                                # ROUND 45: the playback caught up with the state - hand
                                # cards may get views again (any card whose event never
                                # animated lands now)
                                view.view.set_timeline_ahead(false)
                                # ROUND 46: the queue drained - every presentation event
                                # played, no hand card stays pending (safety net: a card
                                # whose event never animated lands through the sync below)
                                view.timeline._clear_pending_hand_cards()
                                view.view.sync_from_events([])
                view.hud_mod._refresh_hud_static()
                view.hud_mod._update_phase_bar()
                if view._replay_mode:
                                if view.driver != null and view.driver.running:
                                                if not view._replay_paused:
                                                                view.driver.replay_step()
                                                return
                                # the replay ran to its end - the result panel takes over
                if not view._pending_result.is_empty():
                                var result := view._pending_result
                                view._pending_result = {}
                                view.player_popup._show_result(result)
                elif not view._pending_prompt.is_empty():
                                var prompt := view._pending_prompt
                                view._pending_prompt = {}
                                view.prompts._present_prompt(prompt)


func _on_board_tag(tag: String, _data) -> void:
                if tag in ["NEW_TURN", "NEW_PHASE"]:
                                view.hud_mod._refresh_hud_static()
                                view.hud_mod._update_phase_bar()


func _view_at(e: Dictionary) -> DuelCardView:
                return _view_at_loc(e)


func _view_at_loc(loc: Dictionary) -> DuelCardView:
                if view.view == null or view.driver == null:
                                return null
                var card := view.driver.state.get_card(int(loc["con"]), int(loc["loc"]) & ~C.LOCATION_OVERLAY, int(loc["seq"]))
                if card == null:
                                return null
                return view.view.view_of_card(card)


func _play_video(code: int, kind: StringName) -> void:
                if view.videos != null and view.videos.has_video(code, kind):
                                view.videos.play(code, kind)
