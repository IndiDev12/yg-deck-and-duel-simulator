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

var state: DuelState = null
var config: Dictionary = {}
var duel = null  # OcgDuel extension instance (untyped on purpose)
var local_player := 0
var running := false
## Practice mode (C.MODE_SINGLE / MODE_TAG / MODE_SELF).
var mode := C.MODE_SINGLE

var _pending_prompt: Dictionary = {}
var _pump_guard := 0
## Consecutive MSG_RETRY cycles while answering for the practice
## dummy. A rejected dummy answer re-asks the same prompt; if this
## climbs the answer is invalid for the core's current state and the
## loop must break out instead of spinning forever (game freeze).
var _dummy_retry_streak := 0
## Card codes whose "missing script" notice was already shown (the core
## logs one error per scriptless card - expected when no script pack is
## installed, so it is downgraded to a one-time warning per card).
var _warned_scripts := {}
var _script_hint_shown := false

## True when the gd_ocg GDExtension is loaded (bin/libgd_ocg.so).
static func extension_available() -> bool:
        return ClassDB.class_exists("OcgDuel")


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

        # card database: ONLY the cards the decks actually use (plus
        # alias targets + every token) - never the whole cdb + script roots
        _feed_card_database(parsed)
        duel.set_script_roots(_script_roots())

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
        var status: int = duel.recreate(0, flags, lp, hand, draw, lp, hand, draw, false)
        if status != 0:
                return "OCG_CreateDuel failed with status %d" % status

        state = DuelState.new(flags, local_player)
        state.mode = mode
        # NO reveal_all, self mode included: hand visibility follows the
        # VIEW's perspective (the far side's hand stays hidden until the
        # view swings to that side)
        state.reveal_all = false

        var err := _load_decks(parsed, no_shuffle)
        if err != "":
                return err
        running = true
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
        42078134, 15025844, 32864, 487395,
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
        # rebuild the duel with 0 starting draws / 0 per-turn draws - a
        # puzzle starts mid-duel
        var status: int = duel.recreate(0, flags, lp, 0, 0, lp, 0, 0, false)
        if status != 0:
                return "OCG_CreateDuel failed with status %d" % status
        # the recreate built a FRESH duel - feed the card database for the
        # puzzle's own cards + the script roots again
        _feed_card_database(_puzzle_card_pool())
        duel.set_script_roots(_script_roots())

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
        return ""


## One OCG_DuelNewCard placement + its state mirror.
func _puzzle_place(team: int, code: int, loc: int, seq: int, pos: int) -> void:
        duel.new_card(team, 0, code, team, loc, seq, pos)
        state.seed_zone_card(team, code, loc, seq, pos)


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

func _load_decks(parsed: Dictionary, no_shuffle: bool) -> String:
        if mode == C.MODE_TAG:
                # TAG (2 vs 2): every TEAM fields two duelists - the first
                # plays the selected deck, the tag partner the partner deck
                # (falls back to the selected deck). Team 0 is the local
                # team (you control both of its duelists), team 1 the AI
                # team; the core swaps each team's decks with MSG_TAG_SWAP.
                var partner := parsed
                var partner_path := str(config.get("partner_deck_path", ""))
                if partner_path != "" and partner_path != str(config.get("deck_path", "")):
                        var partner_parsed := YdkParser.parse_file(partner_path)
                        if not ((partner_parsed["main"] as Array).is_empty() \
                                        and (partner_parsed["extra"] as Array).is_empty()):
                                partner = partner_parsed
                for team in 2:
                        var main := _shuffled(parsed["main"], no_shuffle)
                        _feed_deck(team, 0, main, false)
                        _seed_state_deck(team, main, false)
                        var extra := _shuffled(parsed["extra"], false)
                        _feed_deck(team, 0, extra, true)
                        var pmain := _shuffled(partner["main"], no_shuffle)
                        _feed_deck(team, 1, pmain, false)
                        var pextra := _shuffled(partner["extra"], false)
                        _feed_deck(team, 1, pextra, true)
                return ""
        # SINGLE: both sides play the selected deck. SELF: the user picks
        # a SECOND deck for the opponent side (falls back to the selected
        # deck) - two different decks make the self duel a real match.
        var oppo := parsed
        if mode == C.MODE_SELF:
                var oppo_path := str(config.get("opponent_deck_path", ""))
                if oppo_path != "" and oppo_path != str(config.get("deck_path", "")):
                        var oppo_parsed := YdkParser.parse_file(oppo_path)
                        if not ((oppo_parsed["main"] as Array).is_empty() \
                                        and (oppo_parsed["extra"] as Array).is_empty()):
                                oppo = oppo_parsed
        var main0 := _shuffled(parsed["main"], no_shuffle)
        _feed_deck(0, 0, main0, false)
        _seed_state_deck(0, main0, false)
        var extra0 := _shuffled(parsed["extra"], false)
        _feed_deck(0, 0, extra0, true)
        var main1 := _shuffled(oppo["main"], no_shuffle)
        _feed_deck(1, 0, main1, false)
        _seed_state_deck(1, main1, false)
        var extra1 := _shuffled(oppo["extra"], false)
        _feed_deck(1, 0, extra1, true)
        return ""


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



## Feeds the engine ONLY the cards the duel actually needs: every ydk
## code from all loaded decks + their alias targets + every token card
## (scripts create tokens by code). The other ~13k cdb rows are never
## fed into a duel (resource management rule).
func _feed_card_database(parsed: Dictionary) -> void:
        var codes: Array[int] = []
        var seen := {}
        for key in ["main", "extra"]:
                for code in parsed[key]:
                        if not seen.has(int(code)):
                                seen[int(code)] = true
                                codes.append(int(code))
        var arrays := CardDatabase.get_ocg_feed_arrays_for(codes)
        duel.feed_cards_batch(
                arrays["codes"], arrays["aliases"], arrays["types"], arrays["levels"],
                arrays["attributes"], arrays["races"], arrays["attacks"],
                arrays["defenses"], arrays["setcodes"]
        )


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
                if status == C.STATUS_END:
                        _finish()
                        return
                if status == C.STATUS_AWAITING:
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
        # recompute the pending prompt: last select in the batch, RETRY keeps
        # the previous one alive
        var found := {}
        for e in events:
                if _is_select(e["id"]):
                        found = e
        if not found.is_empty():
                found["retry"] = int(_pending_prompt.get("id", -1)) == int(found["id"])
                _pending_prompt = found
                # a fresh select clears the opponent retry streak (a
                # previous streak only belonged to the re-asked prompt)
                if not bool(found["retry"]):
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
                C.MSG_SHUFFLE_DECK, C.MSG_REVERSE_DECK:
                        # the deck order changed inside the engine (a
                        # shuffle / reverse effect): re-read the true
                        # order so the client mirror - and the
                        # top-of-deck prefetch - stays exact
                        sync_deck_order(int(e["player"]))
                C.MSG_NEW_TURN, C.MSG_NEW_PHASE:
                        refresh_visible()
                C.MSG_BATTLE:
                        refresh_visible()


func _finish() -> void:
        running = false
        _pending_prompt = {}
        var result := {"winner": state.winner, "reason": state.win_reason}
        status_text.emit("Duel over")
        duel_finished.emit(result)


# ============================================================
# RESPONSES (local player UI calls these)
# ============================================================

## Raw response bytes - the most direct path.
func respond_bytes(bytes: PackedByteArray) -> void:
        if duel != null:
                duel.set_response(bytes)
        pump()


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
                        duel.set_response(DuelMessages.resp_command(cmd))
                C.MSG_SELECT_BATTLECMD:
                        var bcmd := 3
                        if not bool(prompt.get("to_ep", false)):
                                if bool(prompt.get("to_m2", false)):
                                        bcmd = 2
                                elif not (prompt.get("attackable", []) as Array).is_empty():
                                        bcmd = (0 << 16) | 1
                                elif not (prompt.get("chains", []) as Array).is_empty():
                                        bcmd = 0
                        duel.set_response(DuelMessages.resp_command(bcmd))
                C.MSG_SELECT_CHAIN:
                        # forced chains cannot be cancelled - take the first option
                        if bool(prompt.get("forced", false)) and not (prompt.get("chains", []) as Array).is_empty():
                                duel.set_response(DuelMessages.resp_i32(0))
                        else:
                                duel.set_response(DuelMessages.resp_i32(-1))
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
                                        duel.set_response(DuelMessages.resp_sum(solved))
                                else:
                                        push_warning("[DuelDriver] opponent SELECT_SUM unsolvable - passing")
                                        duel.set_response(DuelMessages.resp_sum(indices))
                        else:
                                duel.set_response(DuelMessages.resp_card_indices(indices))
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
                                duel.set_response(DuelMessages.resp_i32(-1))
                        else:
                                duel.set_response(DuelMessages.resp_places(picks))
                C.MSG_SELECT_POSITION:
                        var positions := int(prompt.get("positions", 0))
                        var pos_cmd := positions & C.POS_FACEUP_ATTACK
                        if pos_cmd == 0:
                                pos_cmd = positions & C.POS_FACEDOWN_DEFENSE
                        if pos_cmd == 0:
                                pos_cmd = positions & C.POS_FACEUP_DEFENSE
                        if pos_cmd == 0:
                                pos_cmd = positions & C.POS_FACEDOWN_ATTACK
                        duel.set_response(DuelMessages.resp_i32(pos_cmd if pos_cmd != 0 else C.POS_FACEUP_ATTACK))
                C.MSG_SELECT_COUNTER:
                        var counts: Array[int] = []
                        var total := int(prompt.get("count", 0))
                        var c_cards: Array = prompt.get("cards", [])
                        for i in c_cards.size():
                                var take := mini(total, int((c_cards[i] as Dictionary).get("count", 0)))
                                counts.append(take)
                                total -= take
                        duel.set_response(DuelMessages.resp_counters(counts))
                C.MSG_SELECT_UNSELECT_CARD:
                        if bool(prompt.get("finishable", false)):
                                duel.set_response(DuelMessages.resp_i32(-1))
                        else:
                                duel.set_response(DuelMessages.resp_unselect_card(0))
                C.MSG_SELECT_EFFECTYN, C.MSG_SELECT_YESNO:
                        duel.set_response(DuelMessages.resp_i32(0))
                C.MSG_SELECT_OPTION:
                        duel.set_response(DuelMessages.resp_i32(0))
                C.MSG_SORT_CHAIN, C.MSG_SORT_CARD:
                        duel.set_response(DuelMessages.resp_i32(-1))
                C.MSG_ANNOUNCE_RACE:
                        var avail := int(prompt.get("available", 1))
                        var bit := 0
                        while bit < 64 and (avail & (1 << bit)) == 0:
                                bit += 1
                        duel.set_response(DuelMessages.resp_i64(1 << bit if bit < 64 else 1))
                C.MSG_ANNOUNCE_ATTRIB:
                        var avail_a := int(prompt.get("available", 1))
                        var bit_a := 0
                        while bit_a < 32 and (avail_a & (1 << bit_a)) == 0:
                                bit_a += 1
                        duel.set_response(DuelMessages.resp_i32(1 << bit_a if bit_a < 32 else 1))
                C.MSG_ANNOUNCE_CARD, C.MSG_ANNOUNCE_NUMBER:
                        var options: Array = prompt.get("options", [])
                        duel.set_response(DuelMessages.resp_i32(int(options[0]) if not options.is_empty() else 0))
                _:
                        duel.set_response(DuelMessages.resp_i32(-1))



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
                                # ONCE per card instead of erroring for
                                # every copy / every draw
                                var code := _missing_script_code(text)
                                if not _warned_scripts.has(code):
                                        _warned_scripts[code] = true
                                        push_warning("[ocgcore] no script for card %s - "
                                                        % code
                                                        + "it plays without its effects")
                                if not _script_hint_shown:
                                        _script_hint_shown = true
                                        push_warning("[ocgcore] card scripts load from "
                                                        + "res://script / user://script - drop an "
                                                        + "EDOPro script pack (c*.lua) there to "
                                                        + "enable card effects")
                        else:
                                push_error("[ocgcore] " + text)
        logs_logged.emit(logs)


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
