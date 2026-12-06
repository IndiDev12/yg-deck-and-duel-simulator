# DuelDriver.gd
# Orchestrates one duel: owns the OcgDuel extension instance (created
# dynamically through ClassDB so scripts still load when the native
# binary is absent - availability is checked with extension_available()),
# feeds it the card database + lua script roots, loads the decks for the
# practice MODE (single / tag / self, see DuelConstants.MODE_*), then
# runs the engine loop: process() -> parse messages -> apply to the
# DuelState mirror -> forward everything to the view as signals.
#
# When the engine needs a response there are three cases:
#   - the LOCAL player is asked -> prompt_ready is emitted and the loop
#     pauses until one of the respond_* methods is called
#   - SELF mode -> every prompt is the user's (both sides)
#   - the opponent side (practice dummy) is asked -> auto-answered
#     (idle/battle commands pass; other selects are handled by the
#     core's DUEL_SIMPLE_AI flag, which is skipped in self mode
#     precisely because both sides must reach the UI)
class_name DuelDriver
extends Node

const C := preload("res://gdscripts/duel/DuelConstants.gd")

## Every parsed message event (already applied to the state).
signal message_event(event: Dictionary)
## A select prompt for the local player; respond via respond_*.
signal prompt_ready(prompt: Dictionary)
## Engine log lines arrived (already printed when relevant).
signal logs_logged(lines: PackedStringArray)
## The duel ended (result: {winner: int, reason: int}).
signal duel_finished(result: Dictionary)
## Free-form status line for the HUD ("opponent's turn", ...).
signal status_text(text: String)
## Board-level change tag (name + payload) for animation hooks.
signal board_tag(tag: String, data)
## One full message batch (parsed events, state already applied) - the
## 3D view syncs its card meshes from this once per engine pump.
signal events_batch(events: Array)

## The duel debug recorder (see DuelDebugRecorder) - records events,
## prompts, responses, log lines and MIRROR VERIFICATION results; the
## duel scene's debug console (F12) shows its buffer and its JSONL
## dump lands in user://debug/.
var debug: DuelDebugRecorder = null

var state: DuelState = null
var config: Dictionary = {}
var duel = null  # OcgDuel extension instance (untyped on purpose)
var local_player := 0
var running := false
## ROUND 32: the duel's human-readable history recorder (save/discard
## from the finish panel)
var history: DuelHistoryRecorder = null
## Practice mode (C.MODE_SINGLE / MODE_TAG / MODE_SELF).
var mode := C.MODE_SINGLE

var _pending_prompt: Dictionary = {}
var _pump_guard := 0
## ROUND 38: the REPLAY recording (EDOPRO-style) - the exact duel
## reconstruction set (the engine seed + flags + the exact fed deck
## lists) plus every raw response in order; it auto-saves to
## user://replays at the duel's finish and replays deterministically
## through setup_replay + replay_step (the duel scene's Home-menu
## Replays browser feeds it back in).
var _replay: Dictionary = {}
var _replay_responses: Array = []
## Replay playback state: true while the duel runs from a record (every
## engine pause feeds the next recorded response - never a live answer).
var replaying := false
## The queued recorded responses (byte arrays) of a running replay.
var _replay_steps: Array = []
## Consecutive MSG_RETRY cycles while answering for the practice
## dummy. A rejected dummy answer re-asks the same prompt; if this
## climbs the answer is invalid for the core's current state and the
## loop must break out instead of spinning forever (game freeze).
var _dummy_retry_streak := 0
## Card codes whose "missing script" notice was already shown (the core
## logs one error per scriptless card - expected when no script pack is
## installed, so it is downgraded to a one-time warning per card).
var _warned_scripts := {}
## True when the script roots hold at least one c*.lua (the EDOPro
## script pack is installed) - makes the scriptless-card message say
## "the PACK is missing this card" instead of "no pack installed".
var _script_pack_found := false

## True when the gd_ocg GDExtension is loaded (bin/libgd_ocg.so).
static func extension_available() -> bool:
		return ClassDB.class_exists("OcgDuel")


## ROUND 34: both recorders exist from the START - the debug console
## attaches them right after the driver is created, so even a FAILED
## setup (missing extension, bad deck) leaves the console showing the
## recorder state instead of a silent empty panel (the "debug and log
## panel doesnt show anything even with activated tabs" report).
func _init() -> void:
		if debug == null:
				debug = DuelDebugRecorder.new()
		if history == null:
				history = DuelHistoryRecorder.new()


# ============================================================
# SETUP
# ============================================================

## Prepares the duel from a server-settings config Dictionary (see
## ServerSettingsDialog._build_config). Returns an error string, "" on
## success.
func setup(cfg: Dictionary) -> String:
		if not extension_available():
				return "The gd_ocg extension is not loaded (bin/libgd_ocg.so missing for this platform)"
		config = cfg
		local_player = 0
		mode = C.normalize_mode(cfg.get("mode", C.MODE_SINGLE))

		duel = ClassDB.instantiate("OcgDuel")
		if duel == null:
				return "Cannot instantiate OcgDuel"
		# the debug recorder rides along every duel (cheap ring buffer;
		# the console shows it live, the JSONL dump goes to user://debug)
		# (ROUND 34: both recorders are created in _init already - a
		# failed setup keeps them attached)
		# ROUND 32: the human-readable HISTORY record (cards named by
		# name + passcode, every action / event) - saved from the
		# duel-finish panel (save with a name, or discard)
		if history == null:
				history = DuelHistoryRecorder.new()

		if mode == C.MODE_PUZZLE:
				# EDOPro-style puzzle: the field is PRE-SET through
				# OCG_DuelNewCard placements (no deck file involved) - the
				# board the pile viewers and card popups get exercised with
				# (filled extra deck, LARGE grave, stacked hand, set backrow)
				return _setup_puzzle(cfg)

		var deck_path := str(cfg.get("deck_path", ""))
		var parsed := YdkParser.parse_file(deck_path)
		if (parsed["main"] as Array).is_empty() and (parsed["extra"] as Array).is_empty():
				return "The selected deck has no cards"

		# EVERY deck the duel will feed, parsed up front: single mode
		# reuses the selected deck for both sides, self mode swaps in the
		# OPPONENT'S second deck, tag mode the PARTNER deck. The card
		# database needs them ALL - a deck that isn't fed leaves every
		# card at type 0 (monsters render and act as spell / trap cards,
		# the engine redirects its extra-deck cards into the main deck,
		# and every scripted effect is dead - the "player B cards have
		# broken identities" report).
		var opponent := parsed
		if mode == C.MODE_SELF:
				var oppo_path := str(cfg.get("opponent_deck_path", ""))
				if oppo_path != "" and oppo_path != deck_path:
						var oppo_parsed := YdkParser.parse_file(oppo_path)
						if not ((oppo_parsed["main"] as Array).is_empty() \
										and (oppo_parsed["extra"] as Array).is_empty()):
								opponent = oppo_parsed
		var partner := parsed
		if mode == C.MODE_TAG:
				var partner_path := str(cfg.get("partner_deck_path", ""))
				if partner_path != "" and partner_path != deck_path:
						var partner_parsed := YdkParser.parse_file(partner_path)
						if not ((partner_parsed["main"] as Array).is_empty() \
										and (partner_parsed["extra"] as Array).is_empty()):
								partner = partner_parsed

		# card database: ONLY the cards the decks actually use (plus
		# alias targets + every token) - never the whole cdb + script roots
		_feed_card_database([parsed, opponent, partner])
		duel.set_script_roots(_script_roots())
		_detect_script_pack()

		var format_id := str(cfg.get("format", "MR5"))
		var flags: int = C.FORMAT_FLAGS.get(format_id, C.DUEL_MODE_MR5)
		if bool(cfg.get("flag_attack_first", false)):
				flags |= C.DUEL_ATTACK_FIRST_TURN
		var no_shuffle := bool(cfg.get("flag_no_shuffle", false))
		if no_shuffle:
				flags |= C.DUEL_PSEUDO_SHUFFLE
		# practice dummy auto-answers the OPPONENT side's selects - but
		# in self mode both sides are the user, so the core must keep
		# asking for player 1's decisions too
		if mode != C.MODE_SELF:
				flags |= C.DUEL_SIMPLE_AI

		var lp := int(cfg.get("lp", 8000))
		var hand := int(cfg.get("hand", 5))
		var draw := int(cfg.get("draw", 1))
		# ROUND 38: the duel's SEED is chosen here and RECORDED (replays
		# reconstruct the exact engine RNG - coin flips, die, random
		# picks); 0 would make the extension time-randomize, which no
		# record could ever reproduce
		var duel_seed := int(cfg.get("seed", 0))
		if duel_seed == 0:
				duel_seed = (int(Time.get_unix_time_from_system()) % 2147483647) + 1
		var status: int = duel.recreate(duel_seed, flags, lp, hand, draw, lp, hand, draw, false)
		if status != 0:
				return "OCG_CreateDuel failed with status %d" % status

		state = DuelState.new(flags, local_player)
		state.mode = mode
		# NO reveal_all, self mode included: hand visibility follows the
		# VIEW's perspective (the far side's hand stays hidden until the
		# view swings to that side)
		state.reveal_all = false
		if history != null:
				history.side_names = _history_side_names()
				history.begin(cfg)
		# ROUND 38: open the replay record (puzzle duels record nothing -
		# their boards are placements, not decks)
		_replay = {
				"format": "yg-sim-replay", "version": 1,
				"date": Time.get_datetime_string_from_system(),
				"mode": mode, "flags": flags, "seed": duel_seed,
				"lp": lp, "hand": hand, "draw": draw,
				"decks": {},
		}
		_replay_responses = []

		var err := _load_decks({
						"primary": parsed, "opponent": opponent, "partner": partner,
		}, no_shuffle)
		if err != "":
				return err
		running = true
		if debug != null:
				debug.begin(cfg)
		return ""


# ============================================================
# PUZZLE SETUP (EDOPro puzzle style pre-set field)
# ============================================================

## One puzzle placement: card code, con (player), loc, seq, pos.
## The card pool uses iconic cards that exist in every cards.cdb, so
## names and thumbnails always render.
const PUZZLE_OWN_MONSTERS := [
		[89631139, 0, 2, C.POS_FACEUP_ATTACK],        # Blue-Eyes White Dragon
		[46986414, 0, 1, C.POS_FACEUP_ATTACK],        # Dark Magician
		[70781052, 0, 3, C.POS_FACEUP_DEFENSE],      # Summoned Skull (defense)
]
const PUZZLE_OWN_SPELLS := [
		[54652250, 0, 4, C.POS_FACEDOWN],            # Mystical Space Typhoon
		[303660, 0, 2, C.POS_FACEDOWN],                       # Amplifier
]
const PUZZLE_OPP_MONSTERS := [
		[74677422, 1, 2, C.POS_FACEUP_ATTACK],        # Red-Eyes Black Dragon
		[4035199, 1, 1, C.POS_FACEDOWN_DEFENSE],     # Shapesnatch (set)
]
const PUZZLE_OPP_SPELLS := [
		[111280, 1, 1, C.POS_FACEDOWN],                       # Dark Magic Expanded
]
## Hand: 6 stackable cards.
const PUZZLE_OWN_HAND := [40640057, 756652, 15025844, 54652250, 24094653, 57728570]
## Extra deck fill (15): fusions + synchros + xyz + links (iconic set).
const PUZZLE_OWN_EXTRA := [
		324483, 464362, 1516510, 43227, 1412158,
		1546123, 1561110, 1861629, 84013237, 50588353,
		1637760, 85289965, 16940215, 9047460, 1516510,
]
## The big grave (30 distinct cards) - THE pile the popup scrolling and
## horizontal expansion get tested with.
const PUZZLE_OWN_GRAVE := [
		89631139, 46986414, 70781052, 74677422, 756652, 15025844,
		40640057, 54652250, 303660, 111280, 32864, 487395, 549481,
		732302, 756652, 1184620, 1761063, 1784619, 3797883, 4035199,
		2964201, 2971090, 4179849, 4392470, 324483, 464362, 2511,
		10000, 35699, 41546,
]
const PUZZLE_OPP_GRAVE := [
		89631139, 46986414, 70781052, 74677422, 40640057, 54652250,
		56907389, 15025844, 32864, 487395,
]
const PUZZLE_OPP_HAND := [74677422, 54652250, 40640057]
const PUZZLE_OPP_EXTRA := [324483, 464362, 1516510, 43227, 1412158]

## Builds the pre-set field through OCG_DuelNewCard placements + mirrors
## every placement into the state so the board renders before the first
## prompt. Puzzle duels start mid-duel: no initial draws, no turn draws.
func _setup_puzzle(cfg: Dictionary) -> String:
		var format_id := str(cfg.get("format", "MR5"))
		var flags: int = C.FORMAT_FLAGS.get(format_id, C.DUEL_MODE_MR5)
		flags |= C.DUEL_PSEUDO_SHUFFLE
		var lp := int(cfg.get("lp", 8000))
		# FEED the card database + the script roots BEFORE recreate: the
		# extension preloads the scriptlib (constant.lua / utility.lua,
		# which DEFINES GetID) while OCG_CreateDuel runs - feeding after
		# it left every card script failing at `GetID()` with "attempt to
		# call a nil value" and the cards played without effects.
		_feed_card_database([_puzzle_card_pool()])
		duel.set_script_roots(_script_roots())
		# rebuild the duel with 0 starting draws / 0 per-turn draws - a
		# puzzle starts mid-duel
		var status: int = duel.recreate(0, flags, lp, 0, 0, lp, 0, 0, false)
		if status != 0:
				return "OCG_CreateDuel failed with status %d" % status
		# ROUND 38: puzzle duels record no replay (the board is pre-set
		# placements, not fed decks - not reconstructible this way)
		_replay = {}

		state = DuelState.new(flags, local_player)
		state.mode = mode
		state.reveal_all = false

		# local player's board (placement tuples are code, con, seq, pos)
		for m in PUZZLE_OWN_MONSTERS:
				_puzzle_place(0, int(m[0]), C.LOCATION_MZONE, int(m[2]), int(m[3]))
		for s in PUZZLE_OWN_SPELLS:
				_puzzle_place(0, int(s[0]), C.LOCATION_SZONE, int(s[2]), int(s[3]))
		for code in PUZZLE_OWN_HAND:
				_puzzle_place(0, code, C.LOCATION_HAND, 0, C.POS_FACEDOWN)
		for code in PUZZLE_OWN_EXTRA:
				_puzzle_place(0, code, C.LOCATION_EXTRA, 0, C.POS_FACEDOWN_DEFENSE)
		for code in PUZZLE_OWN_GRAVE:
				_puzzle_place(0, code, C.LOCATION_GRAVE, 0, C.POS_FACEUP)
		for i in 12:
				_puzzle_place(0, 89631139, C.LOCATION_DECK, 0, C.POS_FACEDOWN_ATTACK)
		# opponent's board (code, con, seq, pos)
		for m in PUZZLE_OPP_MONSTERS:
				_puzzle_place(1, int(m[0]), C.LOCATION_MZONE, int(m[2]), int(m[3]))
		for s in PUZZLE_OPP_SPELLS:
				_puzzle_place(1, int(s[0]), C.LOCATION_SZONE, int(s[2]), int(s[3]))
		for code in PUZZLE_OPP_HAND:
				_puzzle_place(1, code, C.LOCATION_HAND, 0, C.POS_FACEDOWN)
		for code in PUZZLE_OPP_EXTRA:
				_puzzle_place(1, code, C.LOCATION_EXTRA, 0, C.POS_FACEDOWN_DEFENSE)
		for code in PUZZLE_OPP_GRAVE:
				_puzzle_place(1, code, C.LOCATION_GRAVE, 0, C.POS_FACEUP)
		for i in 15:
				_puzzle_place(1, 74677422, C.LOCATION_DECK, 0, C.POS_FACEDOWN_ATTACK)
		running = true
		if history != null:
				history.side_names = _history_side_names()
				history.begin(cfg)
		if debug != null:
				debug.begin(cfg)
		return ""


## One OCG_DuelNewCard placement + its state mirror. The mirror follows
## the core's add_card rule: a NON extra-deck monster placed into the
## extra pile is redirected by the engine into the DECK (field.cpp
## add_card) - the mirror now redirects the same way, so puzzle boards
## stay == the engine (the debug recorder's mirror verification flagged
## exactly this mismatch).
func _puzzle_place(team: int, code: int, loc: int, seq: int, pos: int) -> void:
		var real_loc := loc
		if loc == C.LOCATION_EXTRA and not _is_extra_deck_monster(code):
				real_loc = C.LOCATION_DECK
		duel.new_card(team, 0, code, team, real_loc, seq, pos)
		state.seed_zone_card(team, code, real_loc, seq, pos)


## The core's "extra deck monster" rule (field.cpp is_extra_deck_monster):
## a monster with the fusion / synchro / xyz / link marker.
func _is_extra_deck_monster(code: int) -> bool:
		# the engine's full rule (add_card allows fusion SPELLS in the
		# extra pile explicitly) - shared with the deck feed resolver
		return _engine_lists_in_extra(code)


## The puzzle's card pool in the deck-shaped dictionary the db feeder
## expects ({"main": [...], "extra": [...]}).
func _puzzle_card_pool() -> Dictionary:
		var codes := {}
		var pool := {"main": [], "extra": []}
		for group in [PUZZLE_OWN_MONSTERS, PUZZLE_OPP_MONSTERS]:
				for m in group:
						codes[int(m[0])] = true
		for group in [PUZZLE_OWN_SPELLS, PUZZLE_OPP_SPELLS]:
				for s in group:
						codes[int(s[0])] = true
		for arr in [PUZZLE_OWN_HAND, PUZZLE_OWN_EXTRA, PUZZLE_OWN_GRAVE,
						PUZZLE_OPP_HAND, PUZZLE_OPP_EXTRA, PUZZLE_OPP_GRAVE]:
				for code in arr:
						codes[int(code)] = true
		for code in codes:
				pool["main"].append(code)
		return pool

## Feeds the decks and mirrors them. The lists follow the ENGINE's
## own add_card redirect rules EXACTLY (field.cpp): an extra-deck
## monster (fusion / synchro / xyz / link) lands in the EXTRA pile
## whichever section lists it, and anything else listed in the extra
## section (main-deck monsters, spells / traps, a pendulum fed
## face-down) is redirected INTO THE MAIN DECK. The client feeds and
## mirrors the SAME resolved list, so the engine's zone == the mirror
## (the R17 verification stays zero-desync even for mis-built decks).
func _load_decks(decks: Dictionary, no_shuffle: bool) -> String:
		var parsed: Dictionary = decks["primary"]
		if mode == C.MODE_TAG:
				# TAG (2 vs 2): every TEAM fields two duelists - the first
				# plays the selected deck, the tag partner the partner deck
				# (falls back to the selected deck). Team 0 is the local
				# team (you control both of its duelists), team 1 the AI
				# team; the core swaps each team's decks with MSG_TAG_SWAP.
				var partner: Dictionary = decks["partner"]
				for team in 2:
						# duelist 0 (the ACTIVE one) mirrors into the client's
						# board; the partner deck is fed but stays a
						# placeholder in the mirror until MSG_TAG_SWAP (S20)
						_feed_and_mirror_deck(team, 0, parsed, no_shuffle, true)
						_feed_and_mirror_deck(team, 1, partner, no_shuffle, false)
				return ""
		# SINGLE: both sides play the selected deck. SELF: the user picks
		# a SECOND deck for the opponent side (falls back to the selected
		# deck) - two different decks make the self duel a real match.
		var oppo: Dictionary = decks["opponent"]
		_feed_and_mirror_deck(0, 0, parsed, no_shuffle, true)
		_feed_and_mirror_deck(1, 0, oppo, no_shuffle, true)
		return ""


## One duelist's full ydk: resolves the true per-zone lists (engine
## redirect rules), feeds the engine and seeds the client mirror with
## the SAME lists. `mirror_seed` false = feed only (tag partners stay
## placeholder in the mirror until MSG_TAG_SWAP).
func _feed_and_mirror_deck(team: int, duelist: int, deck: Dictionary,
				no_shuffle: bool, mirror_seed: bool) -> void:
		var main_list: Array = _shuffled(deck["main"], no_shuffle)
		var extra_list: Array = _shuffled(deck["extra"], false)
		var to_deck: Array = []
		var to_extra: Array = []
		# the engine resolves PER CARD: extra-deck monsters go to the
		# extra pile wherever they were listed; everything else listed
		# in the extra section lands in the MAIN deck
		for code in main_list:
				if _engine_lists_in_extra(int(code)):
						to_extra.append(code)
				else:
						to_deck.append(code)
		for code in extra_list:
				if _engine_lists_in_extra(int(code)):
						to_extra.append(code)
				else:
						to_deck.append(code)
		_feed_deck(team, duelist, to_deck, false)
		_feed_deck(team, duelist, to_extra, true)
		# ROUND 38: the replay record keeps the EXACT lists this duel fed
		# the engine (post client shuffle, pre first-two feed swap - the
		# replay re-feeds them through the same _feed_deck path)
		if not _replay.is_empty():
				_replay["decks"]["%d/%d" % [team, duelist]] = {
								"deck": to_deck.duplicate(), "extra": to_extra.duplicate(),
				}
		if not mirror_seed:
				return
		_seed_state_deck(team, to_deck, false)
		_seed_state_deck(team, to_extra, true)


## The engine's "extra deck monster" rule (field.cpp add_card +
## get_extra_deck_types): fusion / synchro / xyz / link monsters (the
## explicit TYPE_FUSION allowance covers fusion SPELL cards too).
## Cards missing from the cdb (type 0) are NEVER extra-deck material.
func _engine_lists_in_extra(code: int) -> bool:
		var data: Dictionary = CardDatabase.get_card(code)
		var card_type := int(data.get("type", 0))
		if (card_type & (C.TYPE_FUSION | C.TYPE_SYNCHRO | C.TYPE_XYZ | C.TYPE_LINK)) != 0:
				return true
		return false


## SHUFFLE + MIRROR: the core does NOT shuffle a fed deck (verified at
## the C level), so the CLIENT shuffles the ydk order and feeds/mirrors
## the SAME order. The core's deck-list semantics: back = top = next
## draw; feeding seq 0..N produces the list [S1, S0, S2, ...], so the
## first two cards are swapped ON THE FEED to make the engine's list
## equal the mirror exactly (verified: draws pop the mirror's back in
## order, so the deck top - the next draws - is known to the client).
func _shuffled(codes: Array, no_shuffle: bool) -> Array:
		var out: Array = codes.duplicate()
		if no_shuffle or out.size() < 2:
				return out
		for i in range(out.size() - 1, 0, -1):
				var j := randi() % (i + 1)
				var tmp: int = out[i]
				out[i] = out[j]
				out[j] = tmp
		return out


## Pushes one (already shuffled) deck list into the engine as the given
## team's duelist (duelist 1 only lands for tag duels). `to_extra` feeds
## the extra deck (no first-two swap there - the piles render from the
## mirror, the exact extra order is cosmetic).
func _feed_deck(team: int, duelist: int, codes: Array, to_extra: bool) -> void:
		if codes.is_empty():
				return
		if not to_extra and codes.size() >= 2:
				# first-two swap so the engine's internal list == the mirror
				var swapped: Array = codes.duplicate()
				swapped[0] = codes[1]
				swapped[1] = codes[0]
				codes = swapped
		var seq := 0
		for code in codes:
				duel.new_card(team, duelist, int(code), team,
								C.LOCATION_EXTRA if to_extra else C.LOCATION_DECK, seq,
								C.POS_FACEDOWN_DEFENSE if to_extra else C.POS_FACEDOWN_ATTACK)
				seq += 1


## Mirrors the team's ACTIVE deck (duelist 0's) into the state so the
## board renders before the first prompt - the SAME order the engine
## holds (post client-shuffle), so the deck top (the next draws) is
## known to the client (thumbnail prefetch).
func _seed_state_deck(team: int, codes: Array, to_extra: bool) -> void:
		for code in codes:
				state.seed_deck_card(team, int(code), to_extra)



## Feeds the engine's card database with EVERY deck's cards (single
## feeds one, self two, tag two) - plus alias targets + every token.
## Cards UNKNOWN to the loaded cdb are collected and reported (they
## still feed with type 0: they render / act as spell cards, get no
## scripts, and extra-section entries redirect into the main deck - the
## user should know WHY their cards behave that way).
func _feed_card_database(decks: Array) -> void:
		var codes: Array[int] = []
		var seen := {}
		for deck in decks:
				for key in ["main", "extra"]:
						for code in deck[key]:
								if not seen.has(int(code)):
										seen[int(code)] = true
										codes.append(int(code))
		var arrays := CardDatabase.get_ocg_feed_arrays_for(codes)
		duel.feed_cards_batch(
				arrays["codes"], arrays["aliases"], arrays["types"], arrays["levels"],
				arrays["attributes"], arrays["races"], arrays["attacks"],
				arrays["defenses"], arrays["setcodes"]
		)
		var unknown: Array[int] = []
		for code in codes:
				if not CardDatabase.has_card(code):
						unknown.append(code)
		if not unknown.is_empty():
				var names: Array[String] = []
				for code in unknown:
						names.append("%d" % code)
				var note := "%d card(s) unknown to the card database (%s) - " \
								% [unknown.size(), ", ".join(names)] \
								+ "they play without effects and render as spell cards. " \
								+ "ROUND 32: this is usually a PASSCODE mismatch (an art / " \
								+ "texture file code or an old passcode instead of the card's " \
								+ "cdb passcode) or a card newer than the cdb - update the cdb " \
								+ "files (drop a newer cards.cdb into user://cdb) and check the " \
								+ "deck's codes against the card database."
				push_warning("[duel] " + note)
				status_text.emit(note)
				if debug != null:
						debug.record("note", "UNKNOWN CARDS (type 0 in the engine)", {
										"codes": unknown,
										"hint": "passcode mismatch or cdb out of date - see status line",
						})


func _script_roots() -> PackedStringArray:
		var roots := PackedStringArray()
		for path in ["res://script", "user://script"]:
				if DirAccess.dir_exists_absolute(path):
						roots.append(ProjectSettings.globalize_path(path))
		return roots


# ============================================================
# ENGINE LOOP
# ============================================================

## Starts the duel (initial draws + first turn) and pumps until the
## first prompt or the end.
func begin() -> void:
		if not running:
				return
		duel.start_duel()
		pump()


## Runs the engine until it needs input or ends. Safe to re-enter.
func pump() -> void:
		if not running or duel == null:
				return
		_pump_guard = 0
		var status := 1
		while true:
				# EVERY loop pass counts - not only the CONTINUE status:
				# a dummy answer that leads to another dummy prompt would
				# otherwise spin this loop forever on the main thread
				_pump_guard += 1
				if _pump_guard > 2000:
						push_error("[DuelDriver] pump guard tripped (possible engine loop)")
						status_text.emit("The duel hit an invalid state and was stopped")
						_finish()
						return
				status = duel.process()
				var buffer: PackedByteArray = duel.get_message()
				if buffer.size() > 0:
						_dispatch_messages(buffer)
				_drain_logs()
				# ROUND 37 - THE duel end: the engine NEVER returns
				# STATUS_END after a win (its turn loop restarts forever -
				# every classic client ygopro / EDOPro STOPS THE MOMENT IT
				# RECEIVES MSG_WIN, and so does the core's own duel
				# termination in a real game). The old loop only finished
				# on STATUS_END, which after MSG_WIN never arrives: deck
				# out, LP 0 and effect wins (Exodia) just kept playing
				# turns. The state marks the winner the instant MSG_WIN is
				# dispatched above - finish right there.
				if state.duel_over or state.winner >= 0:
						_finish()
						return
				if status == C.STATUS_END:
						_finish()
						return
				if status == C.STATUS_AWAITING:
						# ROUND 38: REPLAY playback - the engine's pause
						# points gate the recorded response stream; the
						# duel scene's event timeline drains between the
						# steps (replay_step feeds the next recorded
						# response). No prompts, no dummy - pure playback.
						if replaying:
								return
						var prompt := _pending_prompt
						if prompt.is_empty():
								# a select was requested but parsing missed it: bail out
								push_error("[DuelDriver] awaiting response but no prompt parsed")
								_finish()
								return
						# self mode: EVERY prompt belongs to the user (they
						# play both sides); otherwise only the local side's
						if mode == C.MODE_SELF or int(prompt.get("player", -1)) == local_player:
								refresh_visible()
								prompt_ready.emit(prompt)
								return
						# opponent side (idle/battle) - dummy answer, keep pumping
						if _dummy_retry_streak >= 8:
								# the dummy answer keeps being rejected - a
								# desynced / impossible prompt: end the duel
								# with a visible message instead of freezing
								push_error("[DuelDriver] opponent response rejected "
												+ str(_dummy_retry_streak)
												+ " times (prompt " + str(prompt.get("id", -1))
												+ ") - aborting the duel")
								status_text.emit("The duel hit an invalid state and was stopped")
								_finish()
								return
						if bool(prompt.get("retry", false)):
								_dummy_retry_streak += 1
						_respond_dummy(prompt)
						continue


func _dispatch_messages(buffer: PackedByteArray) -> void:
		var events := DuelMessages.parse(buffer)
		for e in events:
				var tag_data := state.apply_event(e)
				_after_event(e)
				message_event.emit(e)
				# forward board tags the view can animate on
				if tag_data is Array and not tag_data.is_empty():
						board_tag.emit(str(tag_data[0]), tag_data)
		# one board sync per batch
		events_batch.emit(events)
		# debug: record the batch + verify the client mirror against the
		# engine's own zone lists (the differential that catches cards
		# ending up on the wrong side / wrong slot)
		# (ROUND 38: the human-readable HISTORY record is live-duel only -
		# a replay is already the record)
		if history != null and not replaying:
				history.record_events(events, state)
		if debug != null:
				debug.record_events(events, state)
				debug.note_context(state.turn_count, state.phase)
				if not state.last_identity_repair.is_empty():
						# the engine's MOVE code overruled a drifted
						# mirror slot - recorded so the JSONL shows the
						# exact repair (slot, had, engine)
						debug.record("note", "IDENTITY REPAIRED %s - was %d, engine says %d" % [
										str(state.last_identity_repair.get("slot", "?")),
										int(state.last_identity_repair.get("had", 0)),
										int(state.last_identity_repair.get("engine", 0)),
						], state.last_identity_repair.duplicate())
						state.last_identity_repair = {}
				debug.verify_mirror(self)
		# recompute the pending prompt: last select in the batch, RETRY keeps
		# the previous one alive
		var found := {}
		for e in events:
				if _is_select(e["id"]):
						found = e
						if debug != null:
								debug.record_prompt(e)
		if not found.is_empty():
				# ROUND 30 - the false-retry bug: a select in the batch is a
				# FRESH prompt, ALWAYS. Marking it "retry" just because its id
				# matched the previous prompt turned the engine's legitimate
				# multi-round selects (SELECT_UNSELECT_CARD asks once per
				# picked card, SELECT_CHAIN asks both players in sequence)
				# into "That was not a valid choice - try again" storms and
				# could stop the duel via the auto-fallback escalation.
				# Only an actual MSG_RETRY event means a rejected answer.
				found["retry"] = false
				_pending_prompt = found
				# a fresh select clears the opponent retry streak (a
				# previous streak only belonged to the re-asked prompt)
				_dummy_retry_streak = 0
		elif not events.is_empty() and events.any(func(e): return e["id"] == C.MSG_RETRY):
				# core rejected a response: same prompt still pending
				if not _pending_prompt.is_empty():
						_pending_prompt["retry"] = true



func _after_event(e: Dictionary) -> void:
		# keep live values of freshly placed cards current (summon reveals,
		# chain activations, position changes)
		match e["id"]:
				C.MSG_SUMMONING, C.MSG_SPSUMMONING, C.MSG_FLIPSUMMONING:
						refresh_card_live(int(e["con"]), int(e["loc"]), int(e["seq"]))
				C.MSG_POS_CHANGE:
						refresh_card_live(int(e["con"]), int(e["loc"]), int(e["seq"]))
				C.MSG_ADD_COUNTER, C.MSG_REMOVE_COUNTER:
						# ROUND 32: a counter changed - the next live query
						# carries the new counters list (QUERY_COUNTERS is
						# part of QUERY_FULL now) so the preview's counter
						# badges stay truthful
						refresh_card_live(int(e["con"]), int(e["loc"]), int(e["seq"]))
				C.MSG_SHUFFLE_DECK, C.MSG_REVERSE_DECK:
						# the deck order changed inside the engine (a
						# shuffle / reverse effect): re-read the true
						# order so the client mirror - and the
						# top-of-deck prefetch - stays exact
						sync_deck_order(int(e["player"]))
				C.MSG_NEW_TURN, C.MSG_NEW_PHASE:
						if e["id"] == C.MSG_NEW_TURN:
								# ROUND 31: the dummy's once-per-turn chain
								# budget resets (SIMPLE_AI semantics)
								_dummy_chained = false
						refresh_visible()
				C.MSG_BATTLE:
						refresh_visible()


func _finish() -> void:
		running = false
		_pending_prompt = {}
		var result := {"winner": state.winner, "reason": state.win_reason,
						"win_cause": state.win_cause_code}
		status_text.emit("Duel over")
		if history != null and not replaying:
				history.finish(result)
		if debug != null:
				debug.finish(result)
		_save_replay(result)
		duel_finished.emit(result)


# ============================================================
# ROUND 38: REPLAYS (record + deterministic playback)
# ============================================================

## Auto-saves the duel's replay at the finish (user://replays, one JSON
## per duel - the EDOPro model: the exact seed + flags + the fed deck
## lists + every recorded response in order reconstruct the duel
## deterministically; the Home menu's Replays browser plays them back).
func _save_replay(result: Dictionary) -> void:
		if _replay.is_empty() or replaying:
				return
		if (_replay.get("decks", {}) as Dictionary).is_empty():
				return  # puzzle / deck-less duels record nothing
		_replay["responses"] = _replay_responses.duplicate()
		_replay["result"] = {"winner": int(result["winner"]),
						"reason": int(result["reason"])}
		_replay["nickname"] = str(config.get("nickname", "Player"))
		var dir := "user://replays"
		DirAccess.make_dir_recursive_absolute(dir)
		var fname := "replay-%s.json" % Time.get_datetime_string_from_system().replace(":", "-")
		var f := FileAccess.open(dir.path_join(fname), FileAccess.WRITE)
		if f == null:
				push_warning("[DuelDriver] could not save the replay record")
				_replay.clear()
				return
		f.store_string(JSON.stringify(_replay, "\t"))
		f.close()
		_replay.clear()
		status_text.emit("Replay saved (%s)" % fname)


## Rebuilds the duel FROM a replay record: the exact seed + flags +
## deck lists are re-fed (no shuffle - the recorded order IS the duel)
## and the recorded responses queue up as the playback script. The
## duel scene then plays the normal event timeline; every engine pause
## advances through replay_step().
func setup_replay(rec: Dictionary) -> String:
		if not extension_available():
				return "The gd_ocg extension is not loaded (bin/libgd_ocg.so missing for this platform)"
		var decks: Dictionary = rec.get("decks", {})
		if decks.is_empty():
				return "The replay record has no deck data"
		replaying = true
		config = rec
		local_player = 0
		mode = C.normalize_mode(rec.get("mode", C.MODE_SINGLE))

		duel = ClassDB.instantiate("OcgDuel")
		if duel == null:
				return "Cannot instantiate OcgDuel"

		# the card database needs every deck's cards (the SAME cdb the
		# record was made with)
		var pool_main: Array = []
		var pool_extra: Array = []
		for key in decks:
				pool_main.append_array((decks[key] as Dictionary).get("deck", []))
				pool_extra.append_array((decks[key] as Dictionary).get("extra", []))
		_feed_card_database([{"main": pool_main, "extra": pool_extra}])
		duel.set_script_roots(_script_roots())
		_detect_script_pack()

		var flags := int(rec.get("flags", C.DUEL_MODE_MR5))
		var lp := int(rec.get("lp", 8000))
		var hand := int(rec.get("hand", 5))
		var draw := int(rec.get("draw", 1))
		var status: int = duel.recreate(int(rec.get("seed", 1)), flags,
						lp, hand, draw, lp, hand, draw, false)
		if status != 0:
				return "OCG_CreateDuel failed with status %d" % status

		state = DuelState.new(flags, local_player)
		state.mode = mode
		state.reveal_all = false
		_replay = {}
		_replay_responses = []

		# re-feed the recorded decks EXACTLY (the first-two feed swap is
		# part of _feed_deck itself, so the engine's lists rebuild 1:1)
		for key in decks:
				var parts := str(key).split("/")
				if parts.size() != 2:
						continue
				var team := int(parts[0])
				var duelist := int(parts[1])
				var dk: Dictionary = decks[key]
				_feed_deck(team, duelist, dk.get("deck", []), false)
				_feed_deck(team, duelist, dk.get("extra", []), true)
				if duelist == 0:
						_seed_state_deck(team, dk.get("deck", []), false)
						_seed_state_deck(team, dk.get("extra", []), true)

		# the recorded responses, as the playback queue
		_replay_steps = []
		for h in (rec.get("responses", []) as Array):
				_replay_steps.append(_bytes_from_hex(str(h)))
		running = true
		return ""


## Feeds the NEXT recorded response into the engine and pumps (the
## replay's playback pulse - the duel scene calls this once its event
## timeline has drained). Returns false when the record is exhausted.
func replay_step() -> bool:
		if not replaying or not running or duel == null:
				return false
		if _replay_steps.is_empty():
				return false
		var bytes: PackedByteArray = _replay_steps.pop_front()
		duel.set_response(bytes)
		pump()
		return true


## True while more recorded responses remain (the scene's replay
## controls can tell "finished" from "waiting for the next step").
func replay_has_steps() -> bool:
		return replaying and not _replay_steps.is_empty()


## ROUND 32/34 - SURRENDER: a side gives up. There is no engine API for
## it (the ocgapi surface has no end/quit) - the client stops the duel
## and reports the finish state with the surrender reason, the same way
## a deck-out / LP-0 / effect win arrives.
## ROUND 34: `who` names the surrendering SIDE (defaults: self mode ->
## the side whose turn it is; practice -> the local player; the
## practice opponent can also be made to surrender, which is exactly
## the "surrendering of the other player" finish state).
func surrender(who := -1) -> void:
		if not running or duel == null:
				return
		var loser := who
		if loser < 0 or loser > 1:
				loser = state.turn_player if mode == C.MODE_SELF else local_player
		state.winner = 1 - loser
		state.win_reason = 4
		state.duel_over = true
		_finish()


## ROUND 34 - TIME-UP: a side's clock ran out. Same client-side finish
## path as surrender (no engine API for it), reason 7 - "opponent timed
## out" from the winner's perspective.
func finish_timeout(loser: int) -> void:
		if not running or duel == null:
				return
		if loser < 0 or loser > 1:
				return
		state.winner = 1 - loser
		state.win_reason = 7
		state.duel_over = true
		status_text.emit("Time up")
		_finish()


## Side labels for the history record ("You" vs the opponent's seat).
func _history_side_names() -> Array:
		if mode == C.MODE_SELF:
				return ["Player A (you)", "Player B (you)"]
		return ["You", "Opponent"]


# ============================================================
# RESPONSES (local player UI calls these)
# ============================================================

## Raw response bytes - the most direct path. ROUND 38: every response
## of a live duel is RECORDED (the replay's response stream); replay
## playback itself never lands here (it feeds recorded bytes straight
## into the engine through replay_step).
func respond_bytes(bytes: PackedByteArray) -> void:
		if replaying:
				return
		if duel != null:
				_set_engine(bytes)
				if debug != null:
						debug.record_response(_pending_prompt, {
										"bytes": bytes.size(),
										"hex": bytes.slice(0, 16).hex_encode(),
						})
		pump()


## ROUND 38: the ONE chokepoint every engine response goes through -
## live duels RECORD the bytes (the replay's response stream, both the
## local player's answers and the practice dummy's) before handing them
## to the engine; replay playback never routes through it (it feeds the
## recorded bytes directly, without re-recording).
func _set_engine(bytes: PackedByteArray) -> void:
		if duel == null:
				return
		_record_response(bytes)
		duel.set_response(bytes)


## ROUND 38: one recorded response (hex) - recorded while a live duel
## runs (never during replay playback).
func _record_response(bytes: PackedByteArray) -> void:
		if replaying or _replay.is_empty():
				return
		_replay_responses.append(bytes.hex_encode())


## ROUND 38: decodes one recorded hex response back into bytes.
static func _bytes_from_hex(h: String) -> PackedByteArray:
		var out := PackedByteArray()
		if h.length() % 2 != 0:
				return out
		for i in range(0, h.length() - 1, 2):
				out.append(h.substr(i, 2).hex_to_int())
		return out


func respond_command(command: int, index: int = 0) -> void:
		respond_bytes(DuelMessages.resp_command(command, index))


func respond_i32(value: int) -> void:
		respond_bytes(DuelMessages.resp_i32(value))


func respond_cancel() -> void:
		respond_i32(-1)


func respond_card_indices(indices: Array) -> void:
		respond_bytes(DuelMessages.resp_card_indices(indices))


func respond_places(picks: Array) -> void:
		respond_bytes(DuelMessages.resp_places(picks))


func respond_counters(counts: Array) -> void:
		respond_bytes(DuelMessages.resp_counters(counts))


func respond_sum(indices: Array) -> void:
		respond_bytes(DuelMessages.resp_sum(indices))


# ============================================================
# DUMMY OPPONENT (practice mode, non-local prompts)
# ============================================================

## DUMMY OPPONENT (practice mode, non-local prompts). Every select gets
## a VALID response - an invalid one (e.g. i32 -1 on a non-cancelable
## zone pick) makes the core reply MSG_RETRY in a loop (the reported
## zone-pick freeze: CPU/RAM storm until the streak breaker fires). The
## response formats were verified against the core with the game_core
## harness (36k+ responses, zero retries). The dummy NEVER shuffles
## (nobody shuffles decks or hands manually).
## ROUND 31: the dummy now USES its optional effects like the core's own
## DUEL_SIMPLE_AI does (SelectEffectYesNo / SelectYesNo answered YES,
## and the first chain entry taken once per turn instead of always
## passing) - the practice opponent's on-summon / ignition triggers
## actually resolve now instead of silently declining everything.
var _dummy_chained := false


func _respond_dummy(prompt: Dictionary) -> void:
		match int(prompt["id"]):
				C.MSG_SELECT_IDLECMD:
						var cmd := 7
						if not bool(prompt.get("to_ep", false)):
								if bool(prompt.get("to_bp", false)):
										cmd = 6
								elif not (prompt.get("summonable", []) as Array).is_empty():
										cmd = 0
								elif not (prompt.get("chains", []) as Array).is_empty():
										cmd = 5
						_set_engine(DuelMessages.resp_command(cmd))
				C.MSG_SELECT_BATTLECMD:
						var bcmd := 3
						if not bool(prompt.get("to_ep", false)):
								if bool(prompt.get("to_m2", false)):
										bcmd = 2
								elif not (prompt.get("attackable", []) as Array).is_empty():
										bcmd = (0 << 16) | 1
								elif not (prompt.get("chains", []) as Array).is_empty():
										bcmd = 0
						_set_engine(DuelMessages.resp_command(bcmd))
				C.MSG_SELECT_CHAIN:
						# ROUND 31 (SIMPLE_AI semantics): forced windows take
						# the first option; a free window takes the first
						# chain entry ONCE per turn (the dummy actually USES
						# its quick effects / trigger responses now) and
						# passes afterwards; an empty window passes
						var chains: Array = prompt.get("chains", [])
						if chains.is_empty():
								_set_engine(DuelMessages.resp_i32(-1))
						elif bool(prompt.get("forced", false)):
								_set_engine(DuelMessages.resp_i32(0))
						elif not _dummy_chained:
								_dummy_chained = true
								_set_engine(DuelMessages.resp_i32(0))
						else:
								_set_engine(DuelMessages.resp_i32(-1))
				C.MSG_SELECT_CARD, C.MSG_SELECT_TRIBUTE, C.MSG_SELECT_SUM:
						# first min cards of the selectable list
						var cards: Array = prompt.get("cards", [])
						var n := mini(int(prompt.get("min", 0)), cards.size())
						var indices: Array[int] = []
						for i in n:
								indices.append(i)
						if int(prompt["id"]) == C.MSG_SELECT_SUM:
								# the core VALIDATES the material sum - a blind
								# pick would be rejected; solve a legal selection
								# (DuelMessages.solve_sum: exact sum + K-greater)
								var solved: Array = DuelMessages.solve_sum(prompt)
								if not solved.is_empty() or cards.is_empty():
										_set_engine(DuelMessages.resp_sum(solved))
								else:
										push_warning("[DuelDriver] opponent SELECT_SUM unsolvable - passing")
										_set_engine(DuelMessages.resp_sum(indices))
						else:
								_set_engine(DuelMessages.resp_card_indices(indices))
				C.MSG_SELECT_PLACE, C.MSG_SELECT_DISFIELD:
						# pick the first ENABLED zones from the ASKED player's
						# perspective (bit set = disabled; 0-6 asked mzone, 8-15
						# asked szone, +16 the other side)
						var asked := int(prompt.get("player", 1))
						var flag := int(prompt.get("flag", 0))
						var picks: Array = []
						for region in 4:
								if picks.size() >= int(prompt.get("count", 1)):
										break
								var loc := C.LOCATION_MZONE if region % 2 == 0 else C.LOCATION_SZONE
								var max_seq := 7 if region % 2 == 0 else 8
								var con := asked if region < 2 else 1 - asked
								for seq in max_seq:
										if picks.size() >= int(prompt.get("count", 1)):
												break
										var bit := seq if loc == C.LOCATION_MZONE else 8 + seq
										if con != asked:
												bit += 16
										if (flag & (1 << bit)) == 0:
												picks.append({"con": con, "loc": loc, "seq": seq})
						if picks.is_empty():
								push_warning("[DuelDriver] dummy found no enabled zone - passing")
								_set_engine(DuelMessages.resp_i32(-1))
						else:
								_set_engine(DuelMessages.resp_places(picks))
				C.MSG_SELECT_POSITION:
						var positions := int(prompt.get("positions", 0))
						var pos_cmd := positions & C.POS_FACEUP_ATTACK
						if pos_cmd == 0:
								pos_cmd = positions & C.POS_FACEDOWN_DEFENSE
						if pos_cmd == 0:
								pos_cmd = positions & C.POS_FACEUP_DEFENSE
						if pos_cmd == 0:
								pos_cmd = positions & C.POS_FACEDOWN_ATTACK
						_set_engine(DuelMessages.resp_i32(pos_cmd if pos_cmd != 0 else C.POS_FACEUP_ATTACK))
				C.MSG_SELECT_COUNTER:
						var counts: Array[int] = []
						var total := int(prompt.get("count", 0))
						var c_cards: Array = prompt.get("cards", [])
						for i in c_cards.size():
								var take := mini(total, int((c_cards[i] as Dictionary).get("count", 0)))
								counts.append(take)
								total -= take
						_set_engine(DuelMessages.resp_counters(counts))
				C.MSG_SELECT_UNSELECT_CARD:
						if bool(prompt.get("finishable", false)):
								_set_engine(DuelMessages.resp_i32(-1))
						else:
								_set_engine(DuelMessages.resp_unselect_card(0))
				C.MSG_SELECT_EFFECTYN, C.MSG_SELECT_YESNO:
						# ROUND 31: the core's own DUEL_SIMPLE_AI answers YES
						# (1) - the dummy's optional trigger effects
						# ("when summoned...", "if this card is drawn...")
						# actually fire in practice duels now
						_set_engine(DuelMessages.resp_i32(1))
				C.MSG_SELECT_OPTION:
						_set_engine(DuelMessages.resp_i32(0))
				C.MSG_SORT_CHAIN, C.MSG_SORT_CARD:
						_set_engine(DuelMessages.resp_i32(-1))
				C.MSG_ANNOUNCE_RACE:
						var avail := int(prompt.get("available", 1))
						var bit := 0
						while bit < 64 and (avail & (1 << bit)) == 0:
								bit += 1
						_set_engine(DuelMessages.resp_i64(1 << bit if bit < 64 else 1))
				C.MSG_ANNOUNCE_ATTRIB:
						var avail_a := int(prompt.get("available", 1))
						var bit_a := 0
						while bit_a < 32 and (avail_a & (1 << bit_a)) == 0:
								bit_a += 1
						_set_engine(DuelMessages.resp_i32(1 << bit_a if bit_a < 32 else 1))
				C.MSG_ANNOUNCE_CARD, C.MSG_ANNOUNCE_NUMBER:
						var options: Array = prompt.get("options", [])
						_set_engine(DuelMessages.resp_i32(int(options[0]) if not options.is_empty() else 0))
				_:
						_set_engine(DuelMessages.resp_i32(-1))



# ============================================================
# QUERIES / LIVE VALUES
# ============================================================

## Re-reads one player's true DECK order from the engine (a query over
## the core's deck list; back = top = next draw) and rebuilds the state
## mirror - card objects are preserved by code, so 3D views survive.
func sync_deck_order(p: int) -> void:
		if duel == null or state == null:
				return
		var block: PackedByteArray = duel.query_location(p, C.LOCATION_DECK, C.QUERY_CODE)
		if block.size() < 4:
				return
		var decoded: Array = DuelState.decode_location(block)
		var codes: Array = []
		for entry in decoded:
				if entry == null:
						continue
				codes.append(int((entry as Dictionary).get("code", 0)))
		state.rebuild_deck_from_codes(p, codes)


## MIRROR SELF-HEAL (round 28): resyncs one player's zone straight from
## the engine's authoritative query so a drifted mirror never poisons
## card identities. Called by the debug verifier whenever a zone's codes
## disagree. Returns true when the zone was resynced.
func heal_zone(p: int, loc: int) -> bool:
		if duel == null or state == null:
				return false
		var block: PackedByteArray = duel.query_location(p, loc, C.QUERY_CODE)
		if block.size() < 4:
				return false
		var decoded: Array = DuelState.decode_location(block)
		if decoded.is_empty():
				return false
		state.resync_zone_from_engine(p, loc, decoded)
		return true


## Updates a single card's live values from the engine.
func refresh_card_live(con: int, loc: int, seq: int) -> void:
		if duel == null or state == null:
				return
		if loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE:
				var host = state.zones[con][loc]
				if seq >= host.size() or host[seq] == null:
						return
		var block: PackedByteArray = duel.query_card(con, loc, seq, 0, C.QUERY_FULL)
		if block.size() < 6:
				return
		var decoded: Dictionary = DuelState.decode_card_block(block)
		var card := state.get_card(con, loc, seq)
		if card != null:
				card.live.merge(decoded, true)
				if decoded.has("pos"):
						card.pos = int(decoded["pos"])


## Refreshes every visible zone (both players' M/S zones + the hand(s)
## the user can act on - BOTH hands in self mode) so the HUD / preview
## always show current ATK/DEF and positions.
func refresh_visible() -> void:
		if duel == null or state == null:
				return
		for p in 2:
				_refresh_zone(p, C.LOCATION_MZONE)
				_refresh_zone(p, C.LOCATION_SZONE)
		if mode == C.MODE_SELF:
				# the user plays both sides - both hands are "local"
				_refresh_zone(0, C.LOCATION_HAND)
				_refresh_zone(1, C.LOCATION_HAND)
		else:
				_refresh_zone(local_player, C.LOCATION_HAND)


func _refresh_zone(p: int, loc: int) -> void:
		var block: PackedByteArray = duel.query_location(p, loc, C.QUERY_FULL)
		if block.size() < 4:
				return
		var decoded: Array = DuelState.decode_location(block)
		var zone = state.zones[p][loc]
		for i in mini(decoded.size(), zone.size()):
				var info = decoded[i]
				if info == null:
						if loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE:
								zone[i] = null
						continue
				var card: DuelState.Card
				if loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE:
						card = zone[i]
				elif i < zone.size():
						card = zone[i]
				else:
						continue
				if card == null:
						# unknown card object (e.g. token) - synthesize
						card = DuelState.Card.new()
						card.owner = p
						card.con = p
						card.loc = loc
						card.seq = i
						if not (loc == C.LOCATION_MZONE or loc == C.LOCATION_SZONE):
								while zone.size() <= i:
										zone.append(null)
								zone[i] = card
						else:
								zone[i] = card
				card.live.merge(info, true)
				if info.has("pos"):
						card.pos = int(info["pos"])
				if info.has("code"):
						card.code = int(info["code"])


# ============================================================
# HELPERS
# ============================================================

## The select currently waiting for the local player ({} when none).
func get_pending_prompt() -> Dictionary:
		return _pending_prompt.duplicate()


func _is_select(id: int) -> bool:
		return id in [
				C.MSG_SELECT_BATTLECMD, C.MSG_SELECT_IDLECMD, C.MSG_SELECT_EFFECTYN,
				C.MSG_SELECT_YESNO, C.MSG_SELECT_OPTION, C.MSG_SELECT_CARD,
				C.MSG_SELECT_CHAIN, C.MSG_SELECT_PLACE, C.MSG_SELECT_POSITION,
				C.MSG_SELECT_TRIBUTE, C.MSG_SELECT_COUNTER, C.MSG_SELECT_SUM,
				C.MSG_SELECT_DISFIELD, C.MSG_SELECT_UNSELECT_CARD,
				C.MSG_SORT_CHAIN, C.MSG_SORT_CARD,
				C.MSG_ANNOUNCE_RACE, C.MSG_ANNOUNCE_ATTRIB, C.MSG_ANNOUNCE_CARD,
				C.MSG_ANNOUNCE_NUMBER,
		]


func _drain_logs() -> void:
		if duel == null:
				return
		var logs: PackedStringArray = duel.drain_logs()
		if logs == null or logs.size() == 0:
				return
		if debug != null:
				debug.record_logs(logs)
		for line in logs:
				var tab := line.find("\t")
				var type := line.substr(0, tab).to_int() if tab > 0 else 0
				var text := line.substr(tab + 1) if tab >= 0 else line
				if type == 0:  # OCG_LOG_TYPE_ERROR
						if _is_missing_script_log(text):
								# the core reports a scriptless card as
								# "CallCardFunction"(cXXX.initial_effect):
								# attempt to call an error function - the
								# duel itself is unaffected (the card plays
								# without its scripted effects), so say so
								# ONCE per card with an actionable reason
								# (round 28: WHICH kind of miss it is - no
								# script exists for this card at all vs the
								# installed pack missing it).
								# ROUND 30: card code 0 is the engine's
								# internal TEMP CARD - suppress entirely
								# (it is not actionable noise).
								var code_s := _missing_script_code(text)
								var code := code_s.to_int() if code_s.is_valid_int() else 0
								if code == 0:
										continue
								if not _warned_scripts.has(code):
										_warned_scripts[code] = true
										push_warning("[ocgcore] " + _script_miss_explanation(code))
										status_text.emit(_script_miss_explanation(code))
						else:
								push_error("[ocgcore] " + text)
		logs_logged.emit(logs)


## Human, actionable explanation for ONE scriptless card (named, and
## classified: Rush / prerelease / custom cards have NO official
## scripts anywhere; official cards mean the pack is missing them).
## ROUND 32: also says which passcode the engine actually looked up -
## alternate-art cards (cdb alias within ±10, the core's own rule in
## interpreter.cpp register_card) run their ALIAS's script, so a miss
## reports the alias; prerelease cards say their pre-release/ script
## layout so the passcode differences (card art / cdb / script
## passcodes can all differ) become diagnosable in the logs.
func _script_miss_explanation(code: int) -> String:
		var data := CardDatabase.get_card(code)
		var name := str(data.get("name", ""))
		if name.is_empty():
				name = "card %d" % code
		var ot := int(data.get("ot", 0))
		var alias := int(data.get("alias", 0))
		var looked_up := "c%d.lua" % code
		if alias != 0 and alias != code and absi(alias - code) < 10:
				looked_up = "c%d.lua (its alternate-art base c%d.lua)" % [alias, code]
		if code >= 160000000:
				return ("no script for %s (%d - the engine looks for %s) - a Rush Duel "
								+ "card: no OCG script exists for it, it plays without its effects") \
								% [name, code, looked_up]
		if (ot & 0x100) != 0:
				return ("no script for %s (%d - the engine looks for %s in the pack's "
								+ "pre-release/ folder) - a prerelease card: its script is not in "
								+ "the EDOPro pack yet (or your pack snapshot predates it), it "
								+ "plays without its effects") % [name, code, looked_up]
		if not _script_pack_found:
				return ("no script for %s (%d - the engine looks for %s) - no script pack is "
								+ "installed: drop an EDOPro script pack (c*.lua) into "
								+ "user://script to enable card effects") % [name, code, looked_up]
		if data.is_empty():
				return ("no script for card %d (unknown to the card database) - it plays "
								+ "without effects; update the cdb files") % code
		return ("no script for %s (%d - the engine looks for %s) - the EDOPro script pack "
								+ "ships no script for this card (unscripted card - the pack itself "
								+ "has no c*.lua for it, or your pack snapshot is older than the "
								+ "card); it plays without its effects") % [name, code, looked_up]


## True when the configured script roots hold at least one c*.lua
## (flat or one level deep, the same layouts the engine scans) - lets
## the scriptless-card message say "the PACK is missing this card"
## instead of "no pack installed".
func _detect_script_pack() -> void:
		_script_pack_found = false
		for root in _script_roots():
				var dir := DirAccess.open(root)
				if dir == null:
						continue
				if _dir_has_card_scripts(dir):
						_script_pack_found = true
						return
				# one level of sub-folders (pack layout: official/, goat/, ...)
				var subs := dir.get_directories()
				for sub in subs:
						var sub_dir := DirAccess.open(root.path_join(sub))
						if sub_dir != null and _dir_has_card_scripts(sub_dir):
								_script_pack_found = true
								return


func _dir_has_card_scripts(dir: DirAccess) -> bool:
		dir.list_dir_begin()
		var fname := dir.get_next()
		while fname != "":
				if fname.begins_with("c") and fname.ends_with(".lua") \
								and fname.substr(1).is_valid_int():
						dir.list_dir_end()
						return true
				fname = dir.get_next()
		dir.list_dir_end()
		return false


## True when a core error line is the "card script missing" pattern.
func _is_missing_script_log(text: String) -> bool:
		return text.contains("attempt to call an error function") \
						and text.contains("initial_effect")


## The card code out of a "CallCardFunction"(c83257450.initial_effect)
## line ("c83257450"), "" when the pattern does not match.
func _missing_script_code(text: String) -> String:
		var start := text.find("(c")
		if start < 0:
				return ""
		var end_ := text.find(".", start)
		if end_ < 0:
				return ""
		return text.substr(start + 1, end_ - start - 1)


## Tears the duel down (kept around for the rematch button later).
func shutdown() -> void:
		if duel != null:
				duel.destroy()
				duel = null
		running = false
