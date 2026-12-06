# DuelState.gd
# Client-side mirror of the duel board, kept in sync from the parsed
# ocgapi message stream + card queries. The 3D view and the HUD render
# FROM this state; the driver routes every parsed event through here.
#
# Card identity across moves: (controller, location, sequence) always
# identifies exactly one board slot, so MSG_MOVE is a remove+insert on
# that slot. Zones follow the core's semantics:
#   DECK / HAND / GRAVE / REMOVED / EXTRA are compact lists (seq = index)
#   MZONE has 7 slots (5 main + 2 extra-monster) and SZONE 8 slots
#   (5 main + 2 pendulum + 1 field), as fixed arrays with null holes.
class_name DuelState
extends RefCounted

const C := preload("res://gdscripts/duel/DuelConstants.gd")

## One physical card on the board.
class Card:
		extends RefCounted
		var code: int = 0
		var owner: int = 0
		var con: int = 0
		var loc: int = C.LOCATION_DECK
		var seq: int = 0
		var pos: int = C.POS_FACEDOWN_DEFENSE
		## why the card arrived in its pile (MSG_MOVE reason bitmask;
		## graveyard / banished viewer shows it decoded - see
		## DuelConstants.reason_text)
		var move_reason: int = 0
		## ROUND 31: the card's identity is KNOWN to the viewing side even
		## while it sits in a cover pile (DECK / EXTRA / hidden hand): set
		## when the card was public before the move (a face-up card
		## returned to the deck / extra, a card sent there by a revealed
		## action) or it enters the owner's extra deck (the owner knows
		## their own extra deck content). The pile viewer renders its FACE
		## then - see DuelPileViewer.open_pile.
		var known_face: bool = false
		## the card whose action caused the pile move (sent by the effect
		## OF this card, destroyed in battle AGAINST this card, tributed
		## for the summon of this card, used as material FOR it ...). 0
		## when the game rules sent the card (hand limit ...) or the
		## cause is not trackable from the event stream.
		var cause_code: int = 0
		## live values from queries (keys are QUERY_* names, see decode helpers)
		var live: Dictionary = {}
		## ongoing per-card CLIENT HINT descriptions (CHINT_DESC_ADD
		## values, decoded on display) - the preview shows them appended
		## under the card text
		var hints: Array = []
		## overlay (xyz material) cards when this card is used as material host
		var overlay: Array[Card] = []

		func loc_key() -> String:
				return "%d/%d/%d" % [con, loc, seq]

		## Face is visible to the given player when they own the card, it is
		## face-up, the core marked it public (queries set live.is_public),
		## or the duel reveals everything (self mode: both sides are the
		## same user, so hiding either hand would only hide it from them).
		func visible_to(player: int, reveal_all := false) -> bool:
				if reveal_all:
						return true
				if con == player:
						return true
				if (pos & C.POS_FACEUP) != 0:
						return true
				return bool(live.get("is_public", false))

		func copy_ref() -> Dictionary:
				return {"code": code, "con": con, "loc": loc, "seq": seq, "pos": pos}


# ============================================================
# BOARD
# ============================================================

var local_player := 0
var flags: int = 0
var lp := [8000, 8000]
var turn_player := 0
var turn_count := 0
var phase: int = C.PHASE_DRAW
var winner := -1
var win_reason := -1
var duel_over := false
## ROUND 32: the card whose effect won the duel (an effect win) - the
## finish panel names it ("won by an effect - Exodia the Forbidden One")
var win_cause_code := 0

## Practice duel mode (C.MODE_SINGLE / C.MODE_TAG / C.MODE_SELF).
var mode := C.MODE_SINGLE
## Self mode: both sides are played by the user - every hand shows.
var reveal_all := false
## Tag mode: which of each team's two duelists is ACTIVE right now
## (flips on every MSG_TAG_SWAP; 0 = first duelist, 1 = the partner).
var active_duelist := [0, 0]

var layout := {
		"monster_zones": 5, "spell_zones": 5, "extra_monster_zones": 2,
		"pendulum_zones": 2,
}

# player -> location -> Array (lists) or fixed arrays (zones)
var zones := [{}, {}]
# the chain currently being built / resolved (for the chain overlay)
var chain: Array[Dictionary] = []

# ---------------- PLAYER STATE (avatar popup, round 29) ----------------
# Per-player CLIENT HINTS straight from the engine (MSG_PLAYER_HINT
# PHINT_DESC_ADD / REMOVE - effects with EFFECT_FLAG_CLIENT_HINT +
# PLAYER_TARGET announce ongoing restrictions like "your opponent
# cannot attack"): decodes through the card string tables.
var player_hints := [[], []]

# Per-TURN facts (reset on MSG_NEW_TURN) for the avatar state popup:
# cards drawn, normal summons, special summons, attacks declared.
var turn_draws := [0, 0]
var turn_summons := [0, 0]
var turn_spsummons := [0, 0]
var turn_attacks := [0, 0]
## The card whose effect caused the LAST draw this turn (a draw of 2+
## names it in the avatar popup; 0 = no cause tracked).
var turn_draw_code := 0

# ---------------- CAUSE TRACKING (debug / pile reasons) ----------------
# Context that EXPLAINS pile moves, maintained from the ordered event
# stream: the latest battle's attacker, the latest chain's triggering
# card, and the material/tribute moves still waiting for the summon
# that consumes them (MSG_MOVE(tribute) arrives BEFORE the matching
# MSG_SUMMONING / MSG_SPSUMMONING, so the cause is backfilled).
var _cause_battle_code := 0
var _cause_chain_code := 0
var _cause_pending: Array = []  # [{card: Card}]

## The most recent in-place identity repair applied by _apply_move
## ({} when none) - the engine's MOVE code disagreed with the mirror's
## from-slot object, so the object's code was overwritten with the
## engine's truth. The driver surfaces this to the debug recorder.
var last_identity_repair: Dictionary = {}


func _init(duel_flags: int = 0, local: int = 0) -> void:
		flags = duel_flags
		local_player = local
		layout = C.layout_for_flags(flags)
		for p in 2:
				zones[p] = {
						C.LOCATION_DECK: [] as Array[Card],
						C.LOCATION_HAND: [] as Array[Card],
						C.LOCATION_GRAVE: [] as Array[Card],
						C.LOCATION_REMOVED: [] as Array[Card],
						C.LOCATION_EXTRA: [] as Array[Card],
						C.LOCATION_MZONE: _nulls(7),
						C.LOCATION_SZONE: _nulls(8),
				}


static func _nulls(n: int) -> Array:
		var a := []
		a.resize(n)
		a.fill(null)
		return a


# ============================================================
# ACCESS
# ============================================================

func deck_count(p: int) -> int:
		return (zones[p][C.LOCATION_DECK] as Array).size()


func hand(p: int) -> Array:
		return zones[p][C.LOCATION_HAND]


func mzone(p: int) -> Array:
		return zones[p][C.LOCATION_MZONE]


func szone(p: int) -> Array:
		return zones[p][C.LOCATION_SZONE]


func grave(p: int) -> Array:
		return zones[p][C.LOCATION_GRAVE]


func removed(p: int) -> Array:
		return zones[p][C.LOCATION_REMOVED]


func extra(p: int) -> Array:
		return zones[p][C.LOCATION_EXTRA]


func get_card(con: int, loc: int, seq: int) -> Card:
		var zone = zones[con].get(loc)
		if zone == null:
				return null
		if loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE:
				if seq >= 0 and seq < zone.size():
						return zone[seq]
				return null
		if seq >= 0 and seq < zone.size():
				return zone[seq]
		return null


func find_first(loc: int, code: int, from_con: int = -1) -> Card:
		for p in 2:
				if from_con != -1 and p != from_con:
						continue
				for card in zones[p][loc]:
						if card != null and card.code == code:
								return card
		return null


# ============================================================
# BOARD MUTATION (used by the driver when feeding decks)
# ============================================================

## Pushes a deck/extra card for a player before the duel starts
## (mirrors OCG_DuelNewCard).
func seed_deck_card(p: int, code: int, to_extra: bool) -> void:
		var card := Card.new()
		card.code = code
		card.owner = p
		card.con = p
		card.loc = C.LOCATION_EXTRA if to_extra else C.LOCATION_DECK
		card.seq = (zones[p][card.loc] as Array).size()
		# ROUND 32: NO per-card known_face on extra-deck seeds anymore -
		# "the owner knows their own extra deck" is a VIEWER rule keyed
		# on the current PERSPECTIVE (duel_scene._open_pile_viewer), not a
		# card property: marking seeds at seed time leaked the extra
		# deck's faces to the OTHER side's viewer (round 31's report:
		# A's extra deck visible to BOTH players while B's own extra
		# stayed covered for B itself).
		(zones[p][card.loc] as Array).append(card)



## Pre-start placement into ANY zone (puzzle mode): fixed zones fill the
## given slot, pile locations append. Mirrors OCG_DuelNewCard's
## (team, duelist=0, code, con, loc, seq, pos) placement.
func seed_zone_card(p: int, code: int, loc: int, seq: int, pos: int) -> void:
		var card := Card.new()
		card.code = code
		card.owner = p
		card.con = p
		card.loc = loc
		card.pos = pos
		if loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE:
				var zone: Array = zones[p][loc]
				while zone.size() <= seq:
						zone.append(null)
				card.seq = seq
				zone[seq] = card
		else:
				card.seq = (zones[p][loc] as Array).size()
				(zones[p][loc] as Array).append(card)

# ============================================================
# EVENT APPLICATION
# ============================================================

## Applies one parsed event to the board. Returns an Array of change
## tags (["draw", 0] etc.) the driver can forward to the view for
## animation decisions.
func apply_event(e: Dictionary) -> Array:
		var tag := str(e["name"])
		match e["id"]:
				C.MSG_NEW_TURN:
						turn_player = e["player"]
						turn_count += 1
						_cause_battle_code = 0
						turn_draws = [0, 0]
						turn_summons = [0, 0]
						turn_spsummons = [0, 0]
						turn_attacks = [0, 0]
						turn_draw_code = 0
						return [tag, turn_player]
				C.MSG_NEW_PHASE:
						phase = e["phase"]
						return [tag, phase]
				C.MSG_DRAW:
						var drew := int((e["cards"] as Array).size())
						turn_draws[int(e["player"])] += drew
						if drew > 1 and _cause_chain_code != 0:
								# a multi-draw while a chain link is live: that
								# link's card is why the draw count is not 1
								turn_draw_code = _cause_chain_code
						return [tag, _apply_draw(e)]
				C.MSG_MOVE:
						return [tag, _apply_move(e)]
				C.MSG_POS_CHANGE:
						var card := get_card(e["con"], e["loc"], e["seq"])
						if card != null:
								card.pos = e["pos"]
						return [tag, e]
				C.MSG_SET:
						# the card was set face-down; its MOVE event precedes this
						return [tag, e]
				C.MSG_SWAP:
						_apply_swap(e)
						return [tag, e]
				C.MSG_SUMMONING, C.MSG_SPSUMMONING, C.MSG_FLIPSUMMONING:
						var card2 := get_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
						if card2 != null:
								card2.pos = int(e["pos"])
						if e["id"] == C.MSG_SPSUMMONING:
								turn_spsummons[int(e["con"])] += 1
						else:
								turn_summons[int(e["con"])] += 1
						# every pending tribute / material was consumed by
						# THIS summon - backfill their cause card
						_resolve_pending_causes(int(e["code"]))
						return [tag, e]
				C.MSG_DAMAGE:
						lp[e["player"]] = maxi(0, lp[e["player"]] - e["amount"])
						return [tag, e]
				C.MSG_RECOVER:
						lp[e["player"]] += e["amount"]
						return [tag, e]
				C.MSG_PAY_LPCOST:
						lp[e["player"]] = maxi(0, lp[e["player"]] - e["amount"])
						return [tag, e]
				C.MSG_LPUPDATE:
						lp[e["player"]] = e["lp"]
						return [tag, e]
				C.MSG_WIN:
						winner = e["player"]
						win_reason = e["reason"]
						duel_over = true
						# ROUND 32: the card whose effect WON the duel (an
						# Exodia-style effect win): the resolving chain's
						# trigger is still live at MSG_WIN
						win_cause_code = _cause_chain_code if int(e["reason"]) == 3 else 0
						return [tag, e]
				C.MSG_SHUFFLE_DECK:
						# deck order unknown anyway - nothing to reorder;
						# ROUND 31: a shuffled card's POSITION is not known
						# anymore either (the identity survives, but the
						# pile viewer must not show faces at slots)
						for c in (zones[e["player"]][C.LOCATION_DECK] as Array):
								if c != null:
										c.known_face = false
						return [tag, e["player"]]
				C.MSG_SHUFFLE_HAND, C.MSG_SHUFFLE_EXTRA:
						var loc := C.LOCATION_HAND if e["id"] == C.MSG_SHUFFLE_HAND else C.LOCATION_EXTRA
						_reorder_from_codes(e["player"], loc, e["codes"])
						return [tag, e["player"]]
				C.MSG_SWAP_GRAVE_DECK:
						var g := zones[e["player"]][C.LOCATION_GRAVE] as Array
						var dk := zones[e["player"]][C.LOCATION_DECK] as Array
						zones[e["player"]][C.LOCATION_GRAVE] = dk
						zones[e["player"]][C.LOCATION_DECK] = g
						_resequence(e["player"], C.LOCATION_GRAVE)
						_resequence(e["player"], C.LOCATION_DECK)
						return [tag, e["player"]]
				C.MSG_REVERSE_DECK:
						(zones[e.get("player", local_player)][C.LOCATION_DECK] as Array).reverse()
						return [tag]
				C.MSG_TAG_SWAP:
						_apply_tag_swap(e)
						return [tag, e]
				C.MSG_ADD_COUNTER, C.MSG_REMOVE_COUNTER:
						var cc := get_card(e["con"], e["loc"], e["seq"])
						if cc != null:
								var cur := int(cc.live.get("counter_%d" % e["counter_type"], 0))
								var delta: int = int(e["count"]) if int(e["id"]) == C.MSG_ADD_COUNTER else -int(e["count"])
								cc.live["counter_%d" % e["counter_type"]] = maxi(0, cur + delta)
						return [tag, e]
				C.MSG_BATTLE:
						# the attacker explains every BATTLE destroy that
						# follows in this battle
						var attacker := get_card(int(e["attacker"]["con"]),
										int(e["attacker"]["loc"]), int(e["attacker"]["seq"]))
						_cause_battle_code = attacker.code if attacker != null else int(e["attacker"].get("code", 0))
						return [tag, e]
				C.MSG_CHAINING:
						# the chain's triggering card explains every EFFECT
						# move resolved while this chain is live - and
						# ROUND 31: it also consumes the pending COST moves
						# that PRECEDED it (activation costs - discard /
						# tribute / banish to activate - are paid BEFORE
						# the chain link forms; they used to carry no cause
						# or the STALE previous chain's card)
						_resolve_pending_causes(int(e["code"]))
						_cause_chain_code = int(e["code"])
						chain.append(e)
						return [tag, e]
				C.MSG_CHAINED:
						return [tag, e]
				C.MSG_CHAIN_SOLVED:
						if not chain.is_empty():
								chain.pop_back()
						return [tag, e]
				C.MSG_CHAIN_END:
						chain.clear()
						# ROUND 31: the chain is fully resolved - effect
						# moves from HERE ON are not this chain's doing
						# (costs of the NEXT activation, idle-game moves);
						# without the clear the stale trigger card kept
						# getting blamed for unrelated later moves
						_cause_chain_code = 0
						return [tag, e]
				C.MSG_REMOVE_CARDS:
						for loc_ref in e["cards"]:
								_remove_at(int(loc_ref["con"]), int(loc_ref["loc"]), int(loc_ref["seq"]))
						return [tag, e]
				C.MSG_TOSS_COIN, C.MSG_TOSS_DICE:
						return [tag, e]
				C.MSG_PLAYER_HINT:
						_apply_player_hint(e)
						return [tag, e]
				C.MSG_CARD_HINT:
						_apply_card_hint(e)
						return [tag, e]
				C.MSG_ATTACK:
						turn_attacks[int(e["attacker"]["con"])] += 1
						return [tag, e]
				_:
						return [tag, e]


## MSG_PLAYER_HINT: PHINT_DESC_ADD puts an ongoing effect description
## onto a player (the engine's own "cannot attack" style states);
## PHINT_DESC_REMOVE drops it again. The avatar state popup lists them.
func _apply_player_hint(e: Dictionary) -> void:
		var p := int(e.get("player", 0))
		var hint_type := int(e.get("hint_type", 0))
		var value := int(e.get("value", 0))
		if p < 0 or p > 1:
				return
		var hints: Array = player_hints[p]
		if hint_type == C.PHINT_DESC_ADD:
				if not hints.has(value):
						hints.append(value)
		elif hint_type == C.PHINT_DESC_REMOVE:
				hints.erase(value)


## MSG_CARD_HINT: CHINT_DESC_ADD / REMOVE are ongoing per-card effect
## descriptions (rendered under the preview description); CHINT_TURN is
## a turn counter on the card (counted into its live values).
func _apply_card_hint(e: Dictionary) -> void:
		var loc: Dictionary = e.get("card", {})
		var card := get_card(int(loc.get("con", -1)),
						int(loc.get("loc", 0)) & ~C.LOCATION_OVERLAY, int(loc.get("seq", 0)))
		if card == null:
				return
		var hint_type := int(e.get("hint_type", 0))
		if hint_type == C.CHINT_TURN:
				card.live["turns"] = int(e.get("value", 0))
		elif hint_type == C.CHINT_DESC_ADD or hint_type == C.CHINT_DESC_REMOVE:
				var value := int(e.get("value", 0))
				if hint_type == C.CHINT_DESC_ADD:
						if not card.hints.has(value):
								card.hints.append(value)
				else:
						card.hints.erase(value)


func _apply_draw(e: Dictionary) -> Dictionary:
		var p := int(e["player"])
		var deck := zones[p][C.LOCATION_DECK] as Array
		var hand_list := zones[p][C.LOCATION_HAND] as Array
		for drawn in e["cards"]:
				var card: Card = null
				# draws always take from the deck top (list back)
				if not deck.is_empty():
						card = deck.pop_back() as Card
				else:
						card = Card.new()
						card.owner = p
				card.code = int(drawn["code"])
				card.con = p
				card.loc = C.LOCATION_HAND
				card.pos = int(drawn["pos"])
				card.seq = hand_list.size()
				hand_list.append(card)
		return e


## Tag hand-off (MSG_TAG_SWAP): the team's deck / hand / extra switch
## to the tag partner's. The message carries the hand and extra CONTENTS
## (code + position); the new deck is secret, so it is rebuilt as
## face-down placeholders - MSG_DRAW pops them and assigns the real
## codes, exactly like the seeded deck worked before the duel started.
func _apply_tag_swap(e: Dictionary) -> void:
		var p := int(e["player"])
		active_duelist[p] = 1 - active_duelist[p]
		# deck: count-only, face-down placeholders
		var deck: Array[Card] = []
		for i in int(e["main_count"]):
				var dc := Card.new()
				dc.code = 0
				dc.owner = p
				dc.con = p
				dc.loc = C.LOCATION_DECK
				dc.seq = i
				dc.pos = C.POS_FACEDOWN_ATTACK
				deck.append(dc)
		zones[p][C.LOCATION_DECK] = deck
		# hand: full contents
		var hand_list: Array[Card] = []
		for entry in (e["hand"] as Array):
				var hc := Card.new()
				hc.code = int(entry["code"])
				hc.owner = p
				hc.con = p
				hc.loc = C.LOCATION_HAND
				hc.pos = int(entry["pos"])
				hc.seq = hand_list.size()
				hand_list.append(hc)
		zones[p][C.LOCATION_HAND] = hand_list
		# extra deck: full contents
		var extra_list: Array[Card] = []
		for entry in (e["extra"] as Array):
				var ec := Card.new()
				ec.code = int(entry["code"])
				ec.owner = p
				ec.con = p
				ec.loc = C.LOCATION_EXTRA
				ec.pos = int(entry["pos"])
				ec.seq = extra_list.size()
				extra_list.append(ec)
		zones[p][C.LOCATION_EXTRA] = extra_list


func _apply_move(e: Dictionary) -> Dictionary:
		var from: Dictionary = e["from"]
		var to: Dictionary = e["to"]
		var card := _remove_at(int(from["con"]), int(from["loc"]), int(from["seq"]))
		var expected_code := int(e["code"])
		if card == null:
				card = Card.new()
				card.owner = int(from["con"])
		elif card.code != expected_code and expected_code != 0:
				# THE ENGINE IS THE AUTHORITY on card identity: if the
				# from-slot held a different code than the message says,
				# the mirror's slot mapping drifted (e.g. a prior move
				# desynced the hand order). Repair the object in place -
				# without this the wrong card object travels on with its
				# stale code and every later pile shows the wrong card.
				last_identity_repair = {"slot": "from %d:%d:%d" % [int(from["con"]), int(from["loc"]), int(from["seq"])],
								"had": card.code, "engine": expected_code}
				card.code = expected_code
		# ROUND 31 known_face: capture whether the card was PUBLIC to the
		# viewing side BEFORE the move lands it in a cover pile (DECK /
		# EXTRA) - a face-up field card returned to the deck top, a card
		# taken from the (public) grave, ... stays KNOWN to the viewer.
		# The grave is public to BOTH sides by rule.
		var was_public := card.loc == C.LOCATION_GRAVE \
						or card.visible_to(local_player, reveal_all)
		var into_cover := int(to["loc"]) in [C.LOCATION_DECK, C.LOCATION_EXTRA, C.LOCATION_HAND]
		var card_to_overlay := (int(to["loc"]) & C.LOCATION_OVERLAY) != 0
		if card_to_overlay:
				# xyz material: hosted on the monster at (to.con, to.seq), at the
				# material index in to.pos
				var host := get_card(int(to["con"]), int(to["loc"]) & ~C.LOCATION_OVERLAY, int(to["seq"]))
				if host != null:
						card.con = int(to["con"])
						card.loc = int(to["loc"])
						card.seq = int(to["seq"])
						card.pos = int(to["pos"])
						var idx := int(to["pos"])
						while host.overlay.size() < idx:
								host.overlay.append(null)
						if idx < host.overlay.size():
								host.overlay[idx] = card
						else:
								host.overlay.append(card)
		else:
				card.con = int(to["con"])
				card.loc = int(to["loc"])
				card.pos = int(to["pos"])
				var zone = zones[card.con].get(card.loc)
				if zone == null:
						return e
				if card.loc == C.LOCATION_MZONE or card.loc == C.LOCATION_SZONE:
						# fixed slot arrays
						while zone.size() <= int(to["seq"]):
								zone.append(null)
						zone[int(to["seq"])] = card
						card.seq = int(to["seq"])
				elif card.loc == C.LOCATION_DECK or card.loc == C.LOCATION_EXTRA:
						# The engine's deck-list: index 0 = BOTTOM, back
						# = TOP (the next draw pops the back - see
						# _apply_draw). A MOVE into the deck reports the
						# card's FINAL list index in the `to` block
						# (field.cpp add_card + get_info_location):
						#   seq 0  -> put on the BOTTOM (insert at front)
						#   seq >= size-1 -> put on the TOP (append)
						# Anything else cannot be a fresh insert's result;
						# insert at the reported index to stay faithful.
						var seq_d := int(to["seq"])
						if seq_d <= 0:
								zone.push_front(card)
								card.seq = 0
						elif seq_d >= zone.size():
								card.seq = zone.size()
								zone.append(card)
						else:
								zone.insert(seq_d, card)
								card.seq = seq_d
						_resequence(card.con, card.loc)
				else:
						var seq := int(to["seq"])
						if seq >= zone.size():
								card.seq = zone.size()
								zone.append(card)
						else:
								zone.insert(seq, card)
						_resequence(card.con, card.loc)
		# a card that changed zone loses its stale live values
		card.live.clear()
		# ROUND 31 known_face: entering a cover pile - keep the identity
		# ONLY when the card was PUBLIC to both sides before the move
		# (a face-up card returned to the deck / extra top, a card taken
		# from the public grave); everything else hides (drawn to the
		# hidden hand, set from the hand, shuffled ...).
		# ROUND 32: the owner's own-extra-deck knowledge is NOT a card
		# flag - it is the viewer's perspective rule (the seed-time
		# marking showed A's extra faces to both sides and never showed
		# B its own - duel_scene._open_pile_viewer keys on the current
		# perspective instead).
		card.known_face = false
		if into_cover:
				if was_public:
						card.known_face = true
		# remember WHY the card was sent - the grave / banished popup shows
		# the decoded reason (destroyed by battle / effect, sent, tributed ...)
		# and WHO / WHAT sent it (the cause card: the chain's triggering
		# card for effect moves, the attacker for battle, the summoned
		# card for tributes / materials - see _assign_cause)
		if int(to["loc"]) == C.LOCATION_GRAVE or int(to["loc"]) == C.LOCATION_REMOVED:
				card.move_reason = int(e.get("reason", 0))
				_assign_cause(card)
		return e


## Chooses the CAUSE CARD for a card that just landed in the grave /
## banished pile from the live cause context:
##   - battle destroys name the attacker of the current battle
##   - effect moves name the live chain's triggering card
##   - COST moves: the core pays an ACTIVATION cost AFTER the consumer's
##     MSG_CHAINING (processor.cpp AddChain: step 2 writes the CHAINING,
##     step 6 runs ExecuteCost - verified against the real core), so a
##     cost move while a chain is LIVE names that chain's card; only a
##     cost paid with NO live chain (a summon-procedure cost, a
##     pre-activation EFFECT_ACTIVATE_COST) defers to the consuming
##     CHAINING / SUMMONING that follows (ROUND 32: the old unconditional
##     deferral blamed the NEXT chain's card or a LATER summon - the
##     Trade-In discard badge naming a continuous spell / the Golem
##     summoned afterwards)
##   - tributes / materials WAIT for the summon event that consumes them
##     (MSG_MOVE arrives before MSG_SUMMONING / MSG_SPSUMMONING - the
##     cause is backfilled when that event lands)
##   - rule moves (hand limit ...) carry no cause card
func _assign_cause(card: Card) -> void:
		card.cause_code = 0
		var reason := card.move_reason
		if (reason & C.REASON_BATTLE) != 0 and _cause_battle_code != 0:
				card.cause_code = _cause_battle_code
		elif (reason & C.REASON_EFFECT) != 0 and _cause_chain_code != 0:
				card.cause_code = _cause_chain_code
		if (reason & (C.REASON_RELEASE | C.REASON_SUMMON | C.REASON_MATERIAL
						| C.REASON_FUSION | C.REASON_SYNCHRO | C.REASON_XYZ
						| C.REASON_RITUAL | C.REASON_LINK)) != 0:
				# the summon / special summon that USES this card follows
				# within the same event batch - defer to it
				_cause_pending.append({"card": card})
		elif (reason & C.REASON_COST) != 0 and (reason & C.REASON_EFFECT) == 0 \
						and (reason & C.REASON_BATTLE) == 0:
				if _cause_chain_code != 0:
						# ROUND 32: the activation cost's consumer is the
						# LIVE chain's card (the engine writes its
						# MSG_CHAINING first, pays the cost after) - the
						# engine's own order, straight from processor.cpp
						card.cause_code = _cause_chain_code
				else:
						# no live chain: a procedure cost - the consuming
						# summon / pre-activation cost follows later
						_cause_pending.append({"card": card})


## The summon that consumed the pending tributes / materials landed:
## they were sent FOR this card.
func _resolve_pending_causes(summoned_code: int) -> void:
		if _cause_pending.is_empty() or summoned_code == 0:
				_cause_pending.clear()
				return
		for entry in _cause_pending:
				var card: Card = entry["card"]
				if card != null:
						card.cause_code = summoned_code
		_cause_pending.clear()


func _apply_swap(e: Dictionary) -> void:
		var c1 := get_card(int(e["card1"]["con"]), int(e["card1"]["loc"]), int(e["card1"]["seq"]))
		var c2 := get_card(int(e["card2"]["con"]), int(e["card2"]["loc"]), int(e["card2"]["seq"]))
		if c1 == null or c2 == null:
				return
		var zone1 = zones[c1.con][c1.loc]
		var zone2 = zones[c2.con][c2.loc]
		if c1.loc == C.LOCATION_MZONE or c1.loc == C.LOCATION_SZONE:
				zone1[c1.seq] = c2
		else:
				zone1[c1.seq] = c2
		if c2.loc == C.LOCATION_MZONE or c2.loc == C.LOCATION_SZONE:
				zone2[c2.seq] = c1
		else:
				zone2[c2.seq] = c1
		var old_con := c1.con
		var old_loc := c1.loc
		var old_seq := c1.seq
		c1.con = c2.con
		c1.loc = c2.loc
		c1.seq = c2.seq
		c2.con = old_con
		c2.loc = old_loc
		c2.seq = old_seq


func _remove_at(con: int, loc: int, seq: int) -> Card:
		var zone = zones[con].get(loc)
		if zone == null:
				return null
		if loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE:
				if seq < 0 or seq >= zone.size():
						return null
				var card := zone[seq] as Card
				zone[seq] = null
				return card
		if seq < 0 or seq >= zone.size():
				return null
		var card2 := zone[seq] as Card
		zone.remove_at(seq)
		_resequence(con, loc)
		return card2


## Rebuilds one player's deck mirror from the ENGINE's true order (the
## front-to-back code list a query returned; back = top = next draw).
## Card OBJECTS are preserved wherever a code matches an existing
## mirror card, so the 3D views and animations survive the resync.
func rebuild_deck_from_codes(p: int, codes: Array) -> void:
		var pool: Array = (zones[p][C.LOCATION_DECK] as Array).duplicate()
		var rebuilt: Array[Card] = []
		for code in codes:
				var found: Card = null
				for i in pool.size():
						var cand: Card = pool[i] as Card
						if cand != null and cand.code == int(code):
								found = cand
								pool[i] = null
								break
				if found == null:
						found = Card.new()
						found.code = int(code)
						found.owner = p
						found.con = p
						found.loc = C.LOCATION_DECK
						found.pos = C.POS_FACEDOWN_ATTACK
				found.con = p
				found.loc = C.LOCATION_DECK
				found.seq = rebuilt.size()
				rebuilt.append(found)
		zones[p][C.LOCATION_DECK] = rebuilt


func _resequence(con: int, loc: int) -> void:
		var zone = zones[con][loc]
		for i in zone.size():
				if zone[i] != null:
						(zone[i] as Card).seq = i


## MIRROR SELF-HEAL (round 28): rebuilds ANY zone from the engine's
## authoritative code list so a drifted mirror never poisons card
## identities (wrong object at a slot = wrong actions, wrong pile
## thumbnails). List zones reorder their existing Card objects by code
## (identical cards are interchangeable); fixed-slot zones (MZONE /
## SZONE) get per-slot code corrections from the slot-indexed decode.
## `infos` is DuelState.decode_location output: [{code:...} or null per
## slot]. Placeholder code-0 cards never desync (they match anything),
## so this only ever runs on a REAL mismatch.
func resync_zone_from_engine(p: int, loc: int, infos: Array) -> void:
		var zone: Array = zones[p][loc]
		if loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE:
				while zone.size() < infos.size():
						zone.append(null)
				for i in infos.size():
						var info = infos[i]
						if info == null:
								if zone[i] != null:
										zone[i] = null
								continue
						var card := zone[i] as Card
						if card == null:
								card = Card.new()
								card.owner = p
								card.con = p
								card.loc = loc
								card.seq = i
								zone[i] = card
						if info.has("code"):
								card.code = int(info["code"])
		else:
				# compact list zone: reorder by code, keep objects
				var codes: Array = []
				for info in infos:
						codes.append(int(info.get("code", 0)) if info != null else 0)
				_reorder_from_codes(p, loc, codes)


func _reorder_from_codes(p: int, loc: int, codes: Array) -> void:
		var zone := zones[p][loc] as Array
		var pool := zone.duplicate()
		var rebuilt: Array = []
		for code in codes:
				var found := false
				for i in pool.size():
						if pool[i] != null and (pool[i] as Card).code == int(code):
								rebuilt.append(pool[i])
								pool[i] = null
								found = true
								break
				if not found:
						# unknown card object (shouldn't happen) - synthesize
						var card := Card.new()
						card.code = int(code)
						card.owner = p
						card.con = p
						card.loc = loc
						rebuilt.append(card)
		# keep any leftovers (codes list should cover everything)
		for leftover in pool:
				if leftover != null:
						rebuilt.append(leftover)
		zones[p][loc] = rebuilt
		_resequence(p, loc)


# ============================================================
# QUERY DECODING (buffers straight from OcgDuel)
# ============================================================

## Decodes one card query block: (u16 size, u32 flag, payload)* until
## QUERY_END. Returns {} for an empty buffer.
static func decode_card_block(buf: PackedByteArray, start: int = 0) -> Dictionary:
		var out := {}
		var pos := start
		while pos + 6 <= buf.size():
				var tuple_size := buf.decode_u16(pos)
				pos += 2
				if pos + 4 > buf.size():
						break
				var flag := buf.decode_u32(pos)
				pos += 4
				var payload := tuple_size - 4
				match flag:
						C.QUERY_CODE: out["code"] = _u32(buf, pos); pos += 4
						C.QUERY_POSITION: out["pos"] = _u32(buf, pos); pos += 4
						C.QUERY_ALIAS: out["alias"] = _u32(buf, pos); pos += 4
						C.QUERY_TYPE: out["type"] = _u32(buf, pos); pos += 4
						C.QUERY_LEVEL: out["level"] = _u32(buf, pos); pos += 4
						C.QUERY_RANK: out["rank"] = _u32(buf, pos); pos += 4
						C.QUERY_ATTRIBUTE: out["attribute"] = _u32(buf, pos); pos += 4
						C.QUERY_RACE: out["race"] = _s64(buf, pos); pos += 8
						C.QUERY_ATTACK: out["atk"] = _s32(buf, pos); pos += 4
						C.QUERY_DEFENSE: out["def"] = _s32(buf, pos); pos += 4
						C.QUERY_BASE_ATTACK: out["base_atk"] = _s32(buf, pos); pos += 4
						C.QUERY_BASE_DEFENSE: out["base_def"] = _s32(buf, pos); pos += 4
						C.QUERY_REASON: out["reason"] = _u32(buf, pos); pos += 4
						C.QUERY_COVER: out["cover"] = _u32(buf, pos); pos += 4
						C.QUERY_LSCALE: out["lscale"] = _u32(buf, pos); pos += 4
						C.QUERY_RSCALE: out["rscale"] = _u32(buf, pos); pos += 4
						C.QUERY_OWNER: out["owner"] = buf.decode_u8(pos); pos += 1
						C.QUERY_STATUS: out["status"] = _u32(buf, pos); pos += 4
						C.QUERY_IS_PUBLIC: out["is_public"] = buf.decode_u8(pos) != 0; pos += 1
						C.QUERY_IS_HIDDEN: out["is_hidden"] = buf.decode_u8(pos) != 0; pos += 1
						C.QUERY_LINK:
								out["link"] = _u32(buf, pos)
								out["link_marker"] = _u32(buf, pos + 4)
								pos += 8
						C.QUERY_REASON_CARD, C.QUERY_EQUIP_CARD:
								# u8 con, u8 loc, u32 seq, u32 pos (or a zero block)
								out["ref"] = {
										"con": buf.decode_u8(pos), "loc": buf.decode_u8(pos + 1),
										"seq": _u32(buf, pos + 2), "pos": _u32(buf, pos + 6),
								}
								pos += 10
						C.QUERY_TARGET_CARD:
								# counts read off the wire are CLAMPED to what
								# the remaining bytes can hold - a drifted count
								# must never turn into a billion-iteration loop
								var n := _clamp_count(_u32(buf, pos), 10, buf.size() - pos - 4)
								pos += 4
								var targets: Array[Dictionary] = []
								for i in n:
										targets.append({
												"con": buf.decode_u8(pos), "loc": buf.decode_u8(pos + 1),
												"seq": _u32(buf, pos + 2), "pos": _u32(buf, pos + 6),
										})
										pos += 10
								out["targets"] = targets
						C.QUERY_OVERLAY_CARD:
								var n2 := _clamp_count(_u32(buf, pos), 4, buf.size() - pos - 4)
								pos += 4
								var codes: Array[int] = []
								for i in n2:
										codes.append(_u32(buf, pos)); pos += 4
								out["overlay"] = codes
						C.QUERY_COUNTERS:
								var n3 := _clamp_count(_u32(buf, pos), 4, buf.size() - pos - 4)
								pos += 4
								var counters: Array[Dictionary] = []
								for i in n3:
										var packed := _u32(buf, pos); pos += 4
										counters.append({
												"type": packed & 0xFFFF,
												"count": (packed >> 16) & 0xFFFF,
										})
								out["counters"] = counters
						C.QUERY_END:
								return out
						_:
								# unknown tuple: skip its payload, but NEVER
								# move backwards (a corrupt length would loop
								# the parser forever - the reported freeze)
								pos += maxi(payload, 0)
		return out


## Clamps a wire-read element count to what the remaining buffer bytes
## can actually hold (each element is at least `entry_size` bytes).
static func _clamp_count(n: int, entry_size: int, remaining: int) -> int:
		return clampi(n, 0, int(maxi(0, remaining) / maxf(1, entry_size)))


## Decodes a location query: u32 total size, then per-card blocks
## (a lone u16 zero marks an empty fixed slot). Returns an Array with
## one entry per slot/card (null for empty slots, else the decoded dict).
static func decode_location(buf: PackedByteArray) -> Array:
		var out: Array = []
		var pos := 4  # skip the total size header
		while pos < buf.size():
				if pos + 2 > buf.size():
						break
				var first := buf.decode_u16(pos)
				if first == 0:
						out.append(null)
						pos += 2
						continue
				# decode_card_block re-reads the u16; advance PAST the
				# block - _advance_block returns a SIZE (the old code
				# ASSIGNED it to pos, jumping to a garbage offset and
				# looping the walk forever: the engine freeze)
				var block_len := _advance_block(buf, pos)
				out.append(decode_card_block(buf, pos))
				if block_len <= 0:
						break
				pos += block_len
		return out


## Returns how many bytes the card block starting at pos occupies.
static func _advance_block(buf: PackedByteArray, pos: int) -> int:
		var cursor := pos
		while cursor + 6 <= buf.size():
				var tuple_size := buf.decode_u16(cursor)
				var flag := buf.decode_u32(cursor + 2)
				# a tuple is at least [u16 len][u32 flag] - anything less is
				# a corrupt stream; skip the minimum so the walk ALWAYS
				# moves forward and can never spin
				cursor += 2 + maxi(tuple_size, 4)
				if flag == C.QUERY_END:
						break
		return cursor - pos


static func _u32(buf: PackedByteArray, pos: int) -> int:
		return buf.decode_u32(pos) if pos + 4 <= buf.size() else 0


static func _s32(buf: PackedByteArray, pos: int) -> int:
		return buf.decode_s32(pos) if pos + 4 <= buf.size() else 0


static func _s64(buf: PackedByteArray, pos: int) -> int:
		return buf.decode_s64(pos) if pos + 8 <= buf.size() else 0
