# DuelMessages.gd
# Wire-protocol parser for the ocgapi (ygopro-core v11) message stream.
#
# The core produces a byte buffer per OcgDuel.process() call: a sequence of
# LENGTH-PREFIXED packets, each one `[u32 size][u8 msg id][payload...]`.
# This parser turns that buffer into an Array of event Dictionaries the
# duel view / driver can consume (see DuelConstants.MSG_* for the ids and
# AGENT/SPECIFICATIONS.md "Duel message wire format" for the full spec).
#
# All integers are LITTLE ENDIAN, exactly as the core writes them.
class_name DuelMessages
extends RefCounted

const C := preload("res://gdscripts/duel/DuelConstants.gd")

# ============================================================
# READER
# ============================================================

## Sequential little-endian reader over a PackedByteArray slice.
## Bounds-safe: reads past the end clamp to the buffer and log ONE
## warning per packet (a truncated event still flows on with zeros,
## so one drifted message can never spam C++ errors or kill a duel).
class Reader:
        var buf: PackedByteArray
        var pos: int = 0
        var truncated := false

        func _init(buffer: PackedByteArray, start: int = 0) -> void:
                buf = buffer
                pos = start

        func remaining() -> int:
                return buf.size() - pos

        func _take(n: int) -> int:
                if pos + n > buf.size():
                        truncated = true
                        n = buf.size() - pos
                var at := pos
                pos += n
                return at

        func u8() -> int:
                var at := _take(1)
                return buf.decode_u8(at) if at >= 0 and at + 1 <= buf.size() else 0

        func i8() -> int:
                var at := _take(1)
                return buf.decode_s8(at) if at >= 0 and at + 1 <= buf.size() else 0

        func u16() -> int:
                var at := _take(2)
                return buf.decode_u16(at) if at >= 0 and at + 2 <= buf.size() else 0

        func i16() -> int:
                var at := _take(2)
                return buf.decode_s16(at) if at >= 0 and at + 2 <= buf.size() else 0

        func u32() -> int:
                var at := _take(4)
                return buf.decode_u32(at) if at >= 0 and at + 4 <= buf.size() else 0

        func i32() -> int:
                var at := _take(4)
                return buf.decode_s32(at) if at >= 0 and at + 4 <= buf.size() else 0

        func u64() -> int:
                var at := _take(8)
                return buf.decode_s64(at) if at >= 0 and at + 8 <= buf.size() else 0

        ## A card location: u8 con, u8 loc, u32 seq, u32 pos (the core's
        ## loc_info struct - used by MOVE, SELECT_CARD, CHAINING handler,
        ## ATTACK targets...).
        func loc_info() -> Dictionary:
                return {
                        "con": u8(),
                        "loc": u8(),
                        "seq": u32(),
                        "pos": u32(),
                }

        ## One entry of the select-card style lists: u32 code + loc_info
        ## (SELECT_CARD / SELECT_UNSELECT_CARD / SELECT_CHAIN entries).
        func card_ref() -> Dictionary:
                var d := {"code": u32()}
                d.merge(loc_info())
                return d

        ## The SHORT command-list entry the core writes inside
        ## MSG_SELECT_IDLECMD / MSG_SELECT_BATTLECMD lists:
        ## u32 code, u8 con, u8 loc, u32 seq (no position - the core
        ## writes these field-by-field, not as loc_info).
        func cmd_ref() -> Dictionary:
                return {
                        "code": u32(),
                        "con": u8(),
                        "loc": u8(),
                        "seq": u32(),
                }

        ## The REPOSITION list entry inside MSG_SELECT_IDLECMD: the
        ## core writes u32 code, u8 con, u8 loc, **u8 seq** (7 bytes -
        ## NOT the 10-byte cmd_ref; a wrong size desyncs the rest of
        ## the idle prompt: phase flags then read garbage and every
        ## dummy response gets MSG_RETRY'd forever, freezing the game).
        func repos_ref() -> Dictionary:
                return {
                        "code": u32(),
                        "con": u8(),
                        "loc": u8(),
                        "seq": u8(),
                }


# ============================================================
# PARSE
# ============================================================

## Splits the process buffer into fully parsed event Dictionaries.
## Unknown / not-yet-mapped messages are returned as {id, size, name}
## without a payload - the driver decides how to treat them.
static func parse(buffer: PackedByteArray) -> Array[Dictionary]:
        var events: Array[Dictionary] = []
        var r := Reader.new(buffer)
        while r.remaining() >= 4:
                var size := r.u32()
                if size < 1 or r.remaining() < size:
                        push_warning("[DuelMessages] malformed packet (size %d, %d bytes left)" % [size, r.remaining()])
                        break
                var msg := Reader.new(buffer, r.pos)
                r.pos += size
                var event := _parse_one(msg, size)
                if msg.truncated:
                        push_warning("[DuelMessages] %s packet truncated at %d/%d bytes - "
                                        % [str(event.get("name", "message")) if event != null else "?",
                                                msg.pos, msg.buf.size()]
                                        + "event data may be incomplete")
                if event != null:
                        events.append(event)
        return events


static func _parse_one(r: Reader, size: int) -> Dictionary:
        var id := r.u8()
        var d := {"id": id, "name": C.MSG_NAMES.get(id, "MSG_%d" % id)}
        match id:
                C.MSG_RETRY, C.MSG_WAITING, C.MSG_SUMMONED, C.MSG_SPSUMMONED, \
                C.MSG_FLIPSUMMONED, C.MSG_CHAIN_END, C.MSG_CHAIN_SOLVING, \
                C.MSG_ATTACK_DISABLED, C.MSG_DAMAGE_STEP_START, \
                C.MSG_DAMAGE_STEP_END, C.MSG_REVERSE_DECK, C.MSG_START:
                        pass
                C.MSG_HINT:
                        d["hint_type"] = r.u8()
                        d["player"] = r.u8()
                        d["value"] = r.u64()
                C.MSG_NEW_TURN:
                        d["player"] = r.u8()
                C.MSG_NEW_PHASE:
                        d["phase"] = r.u16()
                C.MSG_DRAW:
                        d["player"] = r.u8()
                        d["cards"] = _draw_list(r)
                C.MSG_MOVE:
                        d["code"] = r.u32()
                        d["from"] = r.loc_info()
                        d["to"] = r.loc_info()
                        d["reason"] = r.u32()
                C.MSG_POS_CHANGE:
                        d["code"] = r.u32()
                        d["con"] = r.u8()
                        d["loc"] = r.u8()
                        d["seq"] = r.u8()
                        d["prev_pos"] = r.u8()
                        d["pos"] = r.u8()
                C.MSG_SET:
                        d["code"] = r.u32()
                        d.merge(_strip_loc(r.loc_info()))
                C.MSG_SWAP:
                        d["code1"] = r.u32()
                        d["card1"] = r.loc_info()
                        d["code2"] = r.u32()
                        d["card2"] = r.loc_info()
                C.MSG_SUMMONING, C.MSG_SPSUMMONING, C.MSG_FLIPSUMMONING:
                        d["code"] = r.u32()
                        d.merge(_strip_loc(r.loc_info()))
                C.MSG_CHAINING:
                        # handler = loc_info, trigger = SHORT form
                        # (u8 con, u8 loc, u32 seq - no position)
                        d["code"] = r.u32()
                        d["handler"] = r.loc_info()
                        d["trigger"] = {
                                "con": r.u8(),
                                "loc": r.u8(),
                                "seq": r.u32(),
                        }
                        d["desc"] = r.u64()
                        d["chain_count"] = r.u32()
                C.MSG_CHAINED, C.MSG_CHAIN_SOLVED, C.MSG_CHAIN_NEGATED, \
                C.MSG_CHAIN_DISABLED:
                        d["chain_count"] = r.u8()
                C.MSG_CARD_SELECTED:
                        d["cards"] = _loc_count_list(r)
                C.MSG_RANDOM_SELECTED:
                        d["player"] = r.u8()
                        d["cards"] = _loc_count_list(r)
                C.MSG_BECOME_TARGET, C.MSG_BE_CHAIN_TARGET:
                        d["cards"] = _loc_count_list(r)
                C.MSG_DAMAGE, C.MSG_RECOVER, C.MSG_PAY_LPCOST:
                        d["player"] = r.u8()
                        d["amount"] = r.i32()
                C.MSG_LPUPDATE:
                        d["player"] = r.u8()
                        d["lp"] = r.i32()
                C.MSG_EQUIP, C.MSG_UNEQUIP, C.MSG_CARD_TARGET, C.MSG_CANCEL_TARGET, \
                C.MSG_CREATE_RELATION, C.MSG_RELEASE_RELATION:
                        d["card"] = r.loc_info()
                        d["target"] = r.loc_info()
                C.MSG_ATTACK:
                        d["attacker"] = r.loc_info()
                        d["target"] = r.loc_info()
                C.MSG_BATTLE:
                        d["attacker"] = r.loc_info()
                        d["aa"] = r.u32()
                        d["ad"] = r.u32()
                        d["bd"] = r.u8()
                        d["target"] = r.loc_info()
                        d["da"] = r.u32()
                        d["dd"] = r.u32()
                        d["bd2"] = r.u8()
                C.MSG_WIN:
                        d["player"] = r.u8()
                        d["reason"] = r.u8()
                C.MSG_SHUFFLE_DECK, C.MSG_REFRESH_DECK, C.MSG_SWAP_GRAVE_DECK:
                        d["player"] = r.u8()
                C.MSG_TAG_SWAP:
                        # tag hand-off: the team's deck/hand/extra switch to
                        # the tag partner's (field.cpp tag_swap): counts +
                        # hand/extra contents; the deck itself stays secret.
                        d["player"] = r.u8()
                        d["main_count"] = r.u32()
                        d["extra_count"] = r.u32()
                        d["extra_p_count"] = r.u32()
                        d["hand_count"] = r.u32()
                        d["deck_top"] = r.u32()
                        var hand_cards: Array[Dictionary] = []
                        var nh := int(d["hand_count"])
                        for i in nh:
                                hand_cards.append({"code": r.u32(), "pos": r.u32()})
                        d["hand"] = hand_cards
                        var extra_cards: Array[Dictionary] = []
                        var ne := int(d["extra_count"])
                        for i in ne:
                                extra_cards.append({"code": r.u32(), "pos": r.u32()})
                        d["extra"] = extra_cards
                C.MSG_SHUFFLE_HAND, C.MSG_SHUFFLE_EXTRA:
                        d["player"] = r.u8()
                        var codes: Array[int] = []
                        var n := r.u32()
                        for i in n:
                                codes.append(r.u32())
                        d["codes"] = codes
                C.MSG_DECK_TOP:
                        d["player"] = r.u8()
                        d["seq"] = r.u32()
                        d["code"] = r.u32()
                        d["pos"] = r.u32()
                C.MSG_CONFIRM_CARDS:
                        # player = the one who SEES the cards, then u32 count
                        # of short entries (code, con, loc, seq).
                        d["player"] = r.u8()
                        var cards: Array[Dictionary] = []
                        var n2 := r.u32()
                        for i in n2:
                                cards.append(r.cmd_ref())
                        d["cards"] = cards
                C.MSG_TOSS_COIN:
                        d["player"] = r.u8()
                        d["results"] = _u8_list(r)
                C.MSG_TOSS_DICE:
                        d["player"] = r.u8()
                        d["results"] = _u8_list(r)
                C.MSG_ADD_COUNTER, C.MSG_REMOVE_COUNTER:
                        d["counter_type"] = r.u16()
                        d["con"] = r.u8()
                        d["loc"] = r.u8()
                        d["seq"] = r.u8()
                        d["count"] = r.u16()
                C.MSG_CARD_HINT:
                        d["card"] = r.loc_info()
                        d["hint_type"] = r.u8()
                        d["value"] = r.u64()
                C.MSG_PLAYER_HINT:
                        d["player"] = r.u8()
                        d["hint_type"] = r.u8()
                        d["value"] = r.u64()
                C.MSG_SHOW_HINT:
                        # legacy free-text hint: player, u32 length, bytes
                        d["player"] = r.u8()
                        var len_ := r.u32()
                        d["text"] = r.buf.slice(r.pos, r.pos + len_).get_string_from_utf8()
                        r.pos += len_
                C.MSG_MISSED_EFFECT:
                        d["card"] = r.loc_info()
                        d["code"] = r.u32()
                C.MSG_MATCH_KILL:
                        d["code"] = r.u32()
                C.MSG_FIELD_DISABLED:
                        # ONE u32: player 0's disabled zone mask in the low
                        # 16 bits, player 1's in the high 16
                        d["flag"] = r.u32()
                C.MSG_REMOVE_CARDS:
                        d["cards"] = _loc_count_list(r)
                C.MSG_ANNOUNCE_RACE:
                        d["player"] = r.u8()
                        d["count"] = r.u8()
                        d["available"] = r.u64()
                C.MSG_ANNOUNCE_ATTRIB:
                        d["player"] = r.u8()
                        d["count"] = r.u8()
                        d["available"] = r.u32()
                C.MSG_ANNOUNCE_CARD, C.MSG_ANNOUNCE_NUMBER:
                        d["player"] = r.u8()
                        var opts: Array[int] = []
                        var n3 := r.u8()
                        for i in n3:
                                opts.append(r.u64())
                        d["options"] = opts
                # ------------- selects (need a response) -------------
                C.MSG_SELECT_BATTLECMD:
                        _parse_battle_cmd(r, d)
                C.MSG_SELECT_IDLECMD:
                        _parse_idle_cmd(r, d)
                C.MSG_SELECT_EFFECTYN:
                        d["player"] = r.u8()
                        d["code"] = r.u32()
                        d["card"] = r.loc_info()
                        d["desc"] = r.u64()
                C.MSG_SELECT_YESNO:
                        d["player"] = r.u8()
                        d["desc"] = r.u64()
                C.MSG_SELECT_OPTION:
                        d["player"] = r.u8()
                        var options: Array[int] = []
                        var n4 := r.u8()
                        for i in n4:
                                options.append(r.u64())
                        d["options"] = options
                C.MSG_SELECT_CARD:
                        d["player"] = r.u8()
                        d["cancelable"] = r.u8() != 0
                        d["min"] = r.u32()
                        d["max"] = r.u32()
                        d["cards"] = _card_count_list(r)
                C.MSG_SELECT_TRIBUTE:
                        d["player"] = r.u8()
                        d["cancelable"] = r.u8() != 0
                        d["min"] = r.u32()
                        d["max"] = r.u32()
                        var cards2: Array[Dictionary] = []
                        var n5 := r.u32()
                        for i in n5:
                                # short entry + u8 release_param
                                var cr := r.cmd_ref()
                                cr["release_param"] = r.u8()
                                cards2.append(cr)
                        d["cards"] = cards2
                C.MSG_SELECT_CHAIN:
                        d["player"] = r.u8()
                        d["spe_count"] = r.u8()
                        d["forced"] = r.u8() != 0
                        d["hint_timing"] = r.u32()
                        d["hint_timing_other"] = r.u32()
                        var chains: Array[Dictionary] = []
                        var n6 := r.u32()
                        for i in n6:
                                var ch := r.card_ref()
                                ch["desc"] = r.u64()
                                ch["mode"] = r.u8()
                                chains.append(ch)
                        d["chains"] = chains
                C.MSG_SELECT_PLACE, C.MSG_SELECT_DISFIELD:
                        d["player"] = r.u8()
                        d["count"] = r.u8()
                        d["flag"] = r.u32()
                C.MSG_SELECT_POSITION:
                        d["player"] = r.u8()
                        d["code"] = r.u32()
                        d["positions"] = r.u8()
                C.MSG_SELECT_COUNTER:
                        d["player"] = r.u8()
                        d["counter_type"] = r.u16()
                        d["count"] = r.u16()
                        var cards3: Array[Dictionary] = []
                        var n7 := r.u32()
                        for i in n7:
                                var cc := {"code": r.u32(), "con": r.u8(), "loc": r.u8(), "seq": r.u8()}
                                cc["count"] = r.u16()
                                cards3.append(cc)
                        d["cards"] = cards3
                C.MSG_SELECT_SUM:
                        d["player"] = r.u8()
                        d["select_mode"] = r.u8()
                        d["acc"] = r.u32()
                        d["min"] = r.u32()
                        d["max"] = r.u32()
                        var must: Array[Dictionary] = []
                        var nm := r.u32()
                        for i in nm:
                                var mc := r.card_ref()
                                mc["sum_param"] = r.u32()
                                must.append(mc)
                        d["must_select"] = must
                        d["cards"] = _card_count_list(r)
                        for card in d["cards"]:
                                card["sum_param"] = r.u32()
                C.MSG_SELECT_UNSELECT_CARD:
                        d["player"] = r.u8()
                        d["finishable"] = r.u8() != 0
                        d["cancelable"] = r.u8() != 0
                        d["min"] = r.u32()
                        d["max"] = r.u32()
                        d["cards"] = _card_count_list(r)
                        d["unselect_cards"] = _card_count_list(r)
                C.MSG_SORT_CHAIN, C.MSG_SORT_CARD:
                        d["player"] = r.u8()
                        var cards4: Array[Dictionary] = []
                        var n8 := r.u32()
                        for i in n8:
                                cards4.append({"code": r.u32(), "con": r.u8(), "loc": r.u32(), "seq": r.u32()})
                        d["cards"] = cards4
                _:
                        # unmapped: keep raw payload size so the driver can warn
                        d["payload_size"] = size - 1
        return d


# ============================================================
# BIG SELECT PARSERS
# ============================================================

## MSG_SELECT_BATTLECMD: activatable chains, attackable monsters,
## to-M2 / to-EP availability. Chain entries are the SHORT command
## form + desc + mode; attackable entries carry an u8 sequence and a
## direct-attack flag (exactly how the core writes them).
static func _parse_battle_cmd(r: Reader, d: Dictionary) -> void:
        d["player"] = r.u8()
        var chains: Array[Dictionary] = []
        var n := r.u32()
        for i in n:
                var ch := r.cmd_ref()
                ch["desc"] = r.u64()
                ch["mode"] = r.u8()
                chains.append(ch)
        d["chains"] = chains
        var attackable: Array[Dictionary] = []
        var n2 := r.u32()
        for i in n2:
                var cr := {"code": r.u32(), "con": r.u8(), "loc": r.u8(), "seq": r.u8()}
                cr["direct"] = r.u8() != 0
                attackable.append(cr)
        d["attackable"] = attackable
        d["to_m2"] = r.u8() != 0
        d["to_ep"] = r.u8() != 0


## MSG_SELECT_IDLECMD: the five idle command lists (SHORT entries -
## code, con, loc, seq), the activatable chains (+ desc, mode) and
## the to-battle / to-end / can-shuffle phase buttons.
static func _parse_idle_cmd(r: Reader, d: Dictionary) -> void:
        d["player"] = r.u8()
        d["summonable"] = _cmd_count_list(r)
        d["spsummonable"] = _cmd_count_list(r)
        # reposition entries are the SHORT 7-byte form (u8 seq!) - see
        # Reader.repos_ref; using cmd_ref here desyncs the packet
        d["repositionable"] = _repos_count_list(r)
        d["msetable"] = _cmd_count_list(r)
        d["ssetable"] = _cmd_count_list(r)
        var chains: Array[Dictionary] = []
        var n := r.u32()
        for i in n:
                var ch := r.cmd_ref()
                ch["desc"] = r.u64()
                ch["mode"] = r.u8()
                chains.append(ch)
        d["chains"] = chains
        d["to_bp"] = r.u8() != 0
        d["to_ep"] = r.u8() != 0
        d["can_shuffle"] = r.u8() != 0


# ============================================================
# SMALL LIST HELPERS
# ============================================================

static func _draw_list(r: Reader) -> Array[Dictionary]:
        var cards: Array[Dictionary] = []
        var n := r.u32()
        for i in n:
                cards.append({"code": r.u32(), "pos": r.u32()})
        return cards


static func _u8_list(r: Reader) -> Array[int]:
        var out: Array[int] = []
        var n := r.u8()
        for i in n:
                out.append(r.u8())
        return out


## u32 count followed by that many SHORT command-list entries
## (code, con, loc, seq).
static func _cmd_count_list(r: Reader) -> Array[Dictionary]:
        var cards: Array[Dictionary] = []
        var n := r.u32()
        for i in n:
                cards.append(r.cmd_ref())
        return cards


## u32 count followed by that many SHORT reposition entries (u8 seq).
static func _repos_count_list(r: Reader) -> Array[Dictionary]:
        var cards: Array[Dictionary] = []
        var n := r.u32()
        for i in n:
                cards.append(r.repos_ref())
        return cards


## u32 count followed by that many card_refs (code + loc_info).
static func _card_count_list(r: Reader) -> Array[Dictionary]:
        var cards: Array[Dictionary] = []
        var n := r.u32()
        for i in n:
                cards.append(r.card_ref())
        return cards


## u32 count followed by that many bare locations.
static func _loc_count_list(r: Reader) -> Array[Dictionary]:
        var out: Array[Dictionary] = []
        var n := r.u32()
        for i in n:
                out.append(r.loc_info())
        return out


static func _strip_loc(loc: Dictionary) -> Dictionary:
        return {"con": loc["con"], "loc": loc["loc"], "seq": loc["seq"], "pos": loc["pos"]}


# ============================================================
# RESPONSE BUILDERS (core expects little-endian raw bytes)
# ============================================================
#
# Card-list responses follow the core's ProgressiveBuffer layout
# (field.cpp parse_response_cards): [i32 0 = u32 indices][u32 count]
# followed by the indices as u32s. -1 (i32) cancels when the select
# allows it; type 1/2 variants (u16/u8 indices) exist but u32 is the
# safe universal form.

## int32 response: the (index << 16) | command form used by the
## idle / battle command selects and simple option picks.
static func resp_command(command: int, index: int = 0) -> PackedByteArray:
        var b := PackedByteArray()
        b.resize(4)
        b.encode_s32(0, (index << 16) | command)
        return b

## int32 response: a plain value (yes/no, option index, position).
static func resp_i32(value: int) -> PackedByteArray:
        var b := PackedByteArray()
        b.resize(4)
        b.encode_s32(0, value)
        return b

## int64 response (announce race style answers).
static func resp_i64(value: int) -> PackedByteArray:
        var b := PackedByteArray()
        b.resize(8)
        b.encode_s64(0, value)
        return b

## Card-list response: [i32 0][u32 count][u32 indices...]. An EMPTY
## list is a valid "confirm without picks" (min == 0 selects, e.g.
## direct attack); use resp_i32(-1) to CANCEL a cancelable select.
static func resp_card_indices(indices: Array) -> PackedByteArray:
        var b := PackedByteArray()
        b.resize(8)
        b.encode_s32(0, 0)
        b.encode_u32(4, indices.size())
        for idx in indices:
                b.resize(b.size() + 4)
                b.encode_u32(b.size() - 4, int(idx))
        return b

## select_unselect_card response: [i32 1][i32 global index] - one
## card per round (index over select_cards + unselect_cards).
static func resp_unselect_card(index: int) -> PackedByteArray:
        var b := PackedByteArray()
        b.resize(8)
        b.encode_s32(0, 1)
        b.encode_s32(4, index)
        return b

## Zone response for select_place / select_disfield: for every pick a
## triple (owner 0/1, LOCATION_*, sequence).
static func resp_places(picks: Array) -> PackedByteArray:
        var b := PackedByteArray()
        for pick in picks:
                b.append(int(pick["con"]))
                b.append(int(pick["loc"]))
                b.append(int(pick["seq"]))
        return b

## Counter distribution response: u16 per card (select_counter).
static func resp_counters(counts: Array) -> PackedByteArray:
        var b := PackedByteArray()
        for c in counts:
                b.encode_u16(b.size(), int(c))
        return b

## select_sum response: same card-list layout as select_card (the
## indices cover the OPTIONAL selectable list - must-select cards are
## always included by the core itself).
static func resp_sum(indices: Array) -> PackedByteArray:
        return resp_card_indices(indices)


## SELECT_SUM solver - picks a legal material selection for the core's
## `select_sum_check1` walk (playerop.cpp): every chosen card
## contributes its sum_param low word (or the high word when present),
## the total must consume `acc` EXACTLY (max > 0 variant, count within
## [min, max]), or satisfy the K-greater bounds (max == 0 variant:
## max-total >= acc and min-total minus the smallest min < acc).
## Returns the picked INDICES into the optional list, or an empty
## array when the prompt cannot be satisfied (the caller must then
## abort instead of answering garbage - a bad answer would RETRY-loop).
static func solve_sum(prompt: Dictionary) -> Array:
        var must: Array = prompt.get("must_select", [])
        var cards: Array = prompt.get("cards", [])
        var acc: int = int(prompt.get("acc", 0))
        var min_n: int = int(prompt.get("min", 1))
        var max_n: int = int(prompt.get("max", 1))
        var k_greater := max_n == 0
        if k_greater:
                max_n = maxi(min_n, cards.size())
        # must-select cards always contribute - their flexible value
        # (high word when present) matters too, so they join the search
        # as forced picks.
        var forced: Array = []
        for i in must.size():
                forced.append(int((must[i] as Dictionary).get("sum_param", 0)))
        var values: Array = []
        for i in cards.size():
                values.append(int((cards[i] as Dictionary).get("sum_param", 0)))
        if k_greater:
                return _solve_k_greater(forced, values, acc, min_n, max_n)
        return _solve_exact(forced, values, acc, min_n, max_n)


## One card's (low, high) contribution words; high only counts > 0.
static func _sum_words(param: int) -> Array:
        var lo: int = param & 0xffff
        var hi: int = param >> 16
        return [lo, hi] if hi > 0 else [lo]


## Exact-sum variant: DFS over forced (must pick) + optional cards,
## each contributing one of its words; total must equal acc and the
## optional pick count must stay within [min_n, max_n].
static func _solve_exact(forced: Array, values: Array, acc: int, min_n: int, max_n: int) -> Array:
        # start from the must-selects: any of their word choices
        var combos := [0]
        for param in forced:
                var words := _sum_words(int(param))
                var next: Array = []
                for base in combos:
                        for w in words:
                                next.append(int(base) + w)
                combos = next
        # optional picks: bounded depth-first over the value list
        var n := values.size()
        for target in combos:
                var best := _exact_dfs(values, 0, n, target, min_n, max_n, [])
                if not best.is_empty():
                        return best
                # empty selection can still be legal when everything is
                # covered by musts and min == 0
                if target == 0 and min_n == 0:
                        return []
        return []


static func _exact_dfs(values: Array, idx: int, n: int, target: int, min_n: int, max_n: int, picked: Array) -> Array:
        if target == 0 and picked.size() >= min_n and picked.size() <= max_n:
                return picked.duplicate()
        if idx >= n or target < 0 or picked.size() >= max_n:
                return []
        # prune: even taking every remaining value (max word) cannot reach
        var remaining_max := 0
        for j in range(idx, n):
                var words := _sum_words(int(values[j]))
                remaining_max += int(words[words.size() - 1])
        if remaining_max < target:
                return []
        # skip this card
        var skip := _exact_dfs(values, idx + 1, n, target, min_n, max_n, picked)
        if not skip.is_empty():
                return skip
        # take this card with each of its words
        for w in _sum_words(int(values[idx])):
                picked.append(idx)
                var res := _exact_dfs(values, idx + 1, n, target - int(w), min_n, max_n, picked)
                if not res.is_empty():
                        return res
                picked.pop_back()
        return []


## K-greater variant (max == 0): the selection's max-total must reach
## acc while its min-total (minus the smallest min) stays below - take
## the biggest max-values first, then trim.
static func _solve_k_greater(forced: Array, values: Array, acc: int, min_n: int, max_n: int) -> Array:
        var order: Array = []
        for i in values.size():
                var words := _sum_words(int(values[i]))
                order.append([int(words[words.size() - 1]), int(words[0]), i])
        order.sort_custom(func(a, b): return a[0] > b[0])
        var picked: Array = []
        var mx := 0
        var mn_total := 0
        var mn_smallest := 1 << 30
        for param in forced:
                var words := _sum_words(int(param))
                mx += int(words[words.size() - 1])
                var ms := int(words[0])
                mn_total += ms
                mn_smallest = mini(mn_smallest, ms)
        for entry in order:
                if picked.size() >= max_n:
                        break
                if mx >= acc and mn_total - mn_smallest < acc:
                        break
                picked.append(int(entry[2]))
                mx += int(entry[0])
                mn_total += int(entry[1])
                mn_smallest = mini(mn_smallest, int(entry[1]))
        if mx >= acc and mn_total - mn_smallest < acc and picked.size() >= min_n:
                return picked
        return []
