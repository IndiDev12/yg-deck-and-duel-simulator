# DuelConstants.gd
# Mirror of ygopro-core's ocgapi_constants.h (OCG API v11) plus the duel
# option presets the client needs. Single source of truth for the GDScript
# duel layer - keep in sync with rust-extension/gd_ocg (which links the
# real core) and AGENT/SPECIFICATIONS.md "Duel module".
#
# The core itself is wrapped by the gd_ocg GDExtension (bin/libgd_ocg.so,
# class OcgDuel). These constants describe its wire protocol.
class_name DuelConstants
extends RefCounted

# ============================================================
# LOCATIONS
# ============================================================

const LOCATION_DECK := 0x01
const LOCATION_HAND := 0x02
const LOCATION_MZONE := 0x04
const LOCATION_SZONE := 0x08
const LOCATION_GRAVE := 0x10
const LOCATION_REMOVED := 0x20
const LOCATION_EXTRA := 0x40
const LOCATION_OVERLAY := 0x80
const LOCATION_ONFIELD := LOCATION_MZONE | LOCATION_SZONE

# ============================================================
# POSITIONS
# ============================================================

const POS_FACEUP_ATTACK := 0x1
const POS_FACEDOWN_ATTACK := 0x2
const POS_FACEUP_DEFENSE := 0x4
const POS_FACEDOWN_DEFENSE := 0x8
const POS_FACEUP := POS_FACEUP_ATTACK | POS_FACEUP_DEFENSE
const POS_FACEDOWN := POS_FACEDOWN_ATTACK | POS_FACEDOWN_DEFENSE
const POS_ATTACK := POS_FACEUP_ATTACK | POS_FACEDOWN_ATTACK
const POS_DEFENSE := POS_FACEUP_DEFENSE | POS_FACEDOWN_DEFENSE

# ============================================================
# CARD TYPES (subset used by the client)
# ============================================================

const TYPE_MONSTER := 0x1
const TYPE_SPELL := 0x2
const TYPE_TRAP := 0x4
const TYPE_NORMAL := 0x10
const TYPE_EFFECT := 0x20
const TYPE_FUSION := 0x40
const TYPE_RITUAL := 0x80
const TYPE_TRAPMONSTER := 0x100
const TYPE_TUNER := 0x1000
const TYPE_SYNCHRO := 0x2000
const TYPE_TOKEN := 0x4000
const TYPE_QUICKPLAY := 0x10000
const TYPE_CONTINUOUS := 0x20000
const TYPE_EQUIP := 0x40000
const TYPE_FIELD := 0x80000
const TYPE_COUNTER := 0x100000
const TYPE_XYZ := 0x800000
const TYPE_PENDULUM := 0x1000000
const TYPE_SPSUMMON := 0x2000000
const TYPE_LINK := 0x4000000

# ============================================================
# PHASES
# ============================================================

const PHASE_DRAW := 0x01
const PHASE_STANDBY := 0x02
const PHASE_MAIN1 := 0x04
const PHASE_BATTLE_START := 0x08
const PHASE_BATTLE_STEP := 0x10
const PHASE_DAMAGE := 0x20
const PHASE_DAMAGE_CAL := 0x40
const PHASE_BATTLE := 0x80
const PHASE_MAIN2 := 0x100
const PHASE_END := 0x200

## Human-readable phase names for the HUD.
const PHASE_NAMES := {
        PHASE_DRAW: "Draw",
        PHASE_STANDBY: "Standby",
        PHASE_MAIN1: "Main 1",
        PHASE_BATTLE_START: "Battle",
        PHASE_BATTLE_STEP: "Battle",
        PHASE_DAMAGE: "Damage",
        PHASE_DAMAGE_CAL: "Damage",
        PHASE_BATTLE: "Battle",
        PHASE_MAIN2: "Main 2",
        PHASE_END: "End",
}

# ============================================================
# QUERY FLAGS
# ============================================================

const QUERY_CODE := 0x1
const QUERY_POSITION := 0x2
const QUERY_ALIAS := 0x4
const QUERY_TYPE := 0x8
const QUERY_LEVEL := 0x10
const QUERY_RANK := 0x20
const QUERY_ATTRIBUTE := 0x40
const QUERY_RACE := 0x80
const QUERY_ATTACK := 0x100
const QUERY_DEFENSE := 0x200
const QUERY_BASE_ATTACK := 0x400
const QUERY_BASE_DEFENSE := 0x800
const QUERY_REASON := 0x1000
const QUERY_REASON_CARD := 0x2000
const QUERY_EQUIP_CARD := 0x4000
const QUERY_TARGET_CARD := 0x8000
const QUERY_OVERLAY_CARD := 0x10000
const QUERY_COUNTERS := 0x20000
const QUERY_OWNER := 0x40000
const QUERY_STATUS := 0x80000
const QUERY_IS_PUBLIC := 0x100000
const QUERY_LSCALE := 0x200000
const QUERY_RSCALE := 0x400000
const QUERY_LINK := 0x800000
const QUERY_IS_HIDDEN := 0x1000000
const QUERY_COVER := 0x2000000
const QUERY_END := 0x80000000

## Flags the client requests for a card's identity + live battle values.
const QUERY_BASIC := QUERY_CODE | QUERY_POSITION | QUERY_ALIAS | QUERY_TYPE \
                | QUERY_LEVEL | QUERY_RANK | QUERY_ATTRIBUTE | QUERY_RACE \
                | QUERY_ATTACK | QUERY_DEFENSE | QUERY_OWNER | QUERY_IS_PUBLIC

## Everything the HUD / inspection needs (adds scales + link data).
const QUERY_FULL := QUERY_BASIC | QUERY_LSCALE | QUERY_RSCALE | QUERY_LINK

# ============================================================
# MESSAGES (wire ids)
# ============================================================

const MSG_RETRY := 1
const MSG_HINT := 2
const MSG_WAITING := 3
const MSG_START := 4
const MSG_WIN := 5
const MSG_UPDATE_DATA := 6
const MSG_UPDATE_CARD := 7
const MSG_REQUEST_DECK := 8
const MSG_SELECT_BATTLECMD := 10
const MSG_SELECT_IDLECMD := 11
const MSG_SELECT_EFFECTYN := 12
const MSG_SELECT_YESNO := 13
const MSG_SELECT_OPTION := 14
const MSG_SELECT_CARD := 15
const MSG_SELECT_CHAIN := 16
const MSG_SELECT_PLACE := 18
const MSG_SELECT_POSITION := 19
const MSG_SELECT_TRIBUTE := 20
const MSG_SORT_CHAIN := 21
const MSG_SELECT_COUNTER := 22
const MSG_SELECT_SUM := 23
const MSG_SELECT_DISFIELD := 24
const MSG_SORT_CARD := 25
const MSG_SELECT_UNSELECT_CARD := 26
const MSG_CONFIRM_DECKTOP := 30
const MSG_CONFIRM_CARDS := 31
const MSG_SHUFFLE_DECK := 32
const MSG_SHUFFLE_HAND := 33
const MSG_REFRESH_DECK := 34
const MSG_SWAP_GRAVE_DECK := 35
const MSG_SHUFFLE_SET_CARD := 36
const MSG_REVERSE_DECK := 37
const MSG_DECK_TOP := 38
const MSG_SHUFFLE_EXTRA := 39
const MSG_NEW_TURN := 40
const MSG_NEW_PHASE := 41
const MSG_CONFIRM_EXTRATOP := 42
const MSG_MOVE := 50
const MSG_POS_CHANGE := 53
const MSG_SET := 54
const MSG_SWAP := 55
const MSG_FIELD_DISABLED := 56
const MSG_SUMMONING := 60
const MSG_SUMMONED := 61
const MSG_SPSUMMONING := 62
const MSG_SPSUMMONED := 63
const MSG_FLIPSUMMONING := 64
const MSG_FLIPSUMMONED := 65
const MSG_CHAINING := 70
const MSG_CHAINED := 71
const MSG_CHAIN_SOLVING := 72
const MSG_CHAIN_SOLVED := 73
const MSG_CHAIN_END := 74
const MSG_CHAIN_NEGATED := 75
const MSG_CHAIN_DISABLED := 76
const MSG_CARD_SELECTED := 80
const MSG_RANDOM_SELECTED := 81
const MSG_BECOME_TARGET := 83
const MSG_DRAW := 90
const MSG_DAMAGE := 91
const MSG_RECOVER := 92
const MSG_EQUIP := 93
const MSG_LPUPDATE := 94
const MSG_UNEQUIP := 95
const MSG_CARD_TARGET := 96
const MSG_CANCEL_TARGET := 97
const MSG_PAY_LPCOST := 100
const MSG_ADD_COUNTER := 101
const MSG_REMOVE_COUNTER := 102
const MSG_ATTACK := 110
const MSG_BATTLE := 111
const MSG_ATTACK_DISABLED := 112
const MSG_DAMAGE_STEP_START := 113
const MSG_DAMAGE_STEP_END := 114
const MSG_MISSED_EFFECT := 120
const MSG_BE_CHAIN_TARGET := 121
const MSG_CREATE_RELATION := 122
const MSG_RELEASE_RELATION := 123
const MSG_TOSS_COIN := 130
const MSG_TOSS_DICE := 131
const MSG_ROCK_PAPER_SCISSORS := 132
const MSG_HAND_RES := 133
const MSG_ANNOUNCE_RACE := 140
const MSG_ANNOUNCE_ATTRIB := 141
const MSG_ANNOUNCE_CARD := 142
const MSG_ANNOUNCE_NUMBER := 143
const MSG_CARD_HINT := 160
const MSG_TAG_SWAP := 161
const MSG_RELOAD_FIELD := 162
const MSG_AI_NAME := 163
const MSG_SHOW_HINT := 164
const MSG_PLAYER_HINT := 165
const MSG_MATCH_KILL := 170
const MSG_CUSTOM_MSG := 180
const MSG_REMOVE_CARDS := 190

const MSG_NAMES := {
        MSG_RETRY: "RETRY", MSG_HINT: "HINT", MSG_WAITING: "WAITING",
        MSG_START: "START", MSG_WIN: "WIN", MSG_SELECT_BATTLECMD: "SELECT_BATTLECMD",
        MSG_SELECT_IDLECMD: "SELECT_IDLECMD", MSG_SELECT_EFFECTYN: "SELECT_EFFECTYN",
        MSG_SELECT_YESNO: "SELECT_YESNO", MSG_SELECT_OPTION: "SELECT_OPTION",
        MSG_SELECT_CARD: "SELECT_CARD", MSG_SELECT_CHAIN: "SELECT_CHAIN",
        MSG_SELECT_PLACE: "SELECT_PLACE", MSG_SELECT_POSITION: "SELECT_POSITION",
        MSG_SELECT_TRIBUTE: "SELECT_TRIBUTE", MSG_SELECT_COUNTER: "SELECT_COUNTER",
        MSG_SELECT_SUM: "SELECT_SUM", MSG_SELECT_DISFIELD: "SELECT_DISFIELD",
        MSG_SELECT_UNSELECT_CARD: "SELECT_UNSELECT_CARD",
        MSG_CONFIRM_CARDS: "CONFIRM_CARDS", MSG_SHUFFLE_DECK: "SHUFFLE_DECK",
        MSG_SHUFFLE_HAND: "SHUFFLE_HAND", MSG_SHUFFLE_EXTRA: "SHUFFLE_EXTRA",
        MSG_NEW_TURN: "NEW_TURN", MSG_NEW_PHASE: "NEW_PHASE", MSG_MOVE: "MOVE",
        MSG_POS_CHANGE: "POS_CHANGE", MSG_SET: "SET", MSG_SWAP: "SWAP",
        MSG_SUMMONING: "SUMMONING", MSG_SUMMONED: "SUMMONED",
        MSG_SPSUMMONING: "SPSUMMONING", MSG_SPSUMMONED: "SPSUMMONED",
        MSG_FLIPSUMMONING: "FLIPSUMMONING", MSG_FLIPSUMMONED: "FLIPSUMMONED",
        MSG_CHAINING: "CHAINING", MSG_CHAINED: "CHAINED",
        MSG_CHAIN_SOLVING: "CHAIN_SOLVING", MSG_CHAIN_SOLVED: "CHAIN_SOLVED",
        MSG_CHAIN_END: "CHAIN_END", MSG_CHAIN_NEGATED: "CHAIN_NEGATED",
        MSG_CHAIN_DISABLED: "CHAIN_DISABLED", MSG_CARD_SELECTED: "CARD_SELECTED",
        MSG_RANDOM_SELECTED: "RANDOM_SELECTED", MSG_BECOME_TARGET: "BECOME_TARGET",
        MSG_DRAW: "DRAW", MSG_DAMAGE: "DAMAGE", MSG_RECOVER: "RECOVER",
        MSG_EQUIP: "EQUIP", MSG_LPUPDATE: "LPUPDATE", MSG_UNEQUIP: "UNEQUIP",
        MSG_CARD_TARGET: "CARD_TARGET", MSG_CANCEL_TARGET: "CANCEL_TARGET",
        MSG_PAY_LPCOST: "PAY_LPCOST", MSG_ADD_COUNTER: "ADD_COUNTER",
        MSG_REMOVE_COUNTER: "REMOVE_COUNTER", MSG_ATTACK: "ATTACK",
        MSG_BATTLE: "BATTLE", MSG_ATTACK_DISABLED: "ATTACK_DISABLED",
        MSG_DAMAGE_STEP_START: "DAMAGE_STEP_START", MSG_DAMAGE_STEP_END: "DAMAGE_STEP_END",
        MSG_TOSS_COIN: "TOSS_COIN", MSG_TOSS_DICE: "TOSS_DICE",
        MSG_ANNOUNCE_RACE: "ANNOUNCE_RACE", MSG_ANNOUNCE_ATTRIB: "ANNOUNCE_ATTRIB",
        MSG_ANNOUNCE_CARD: "ANNOUNCE_CARD", MSG_ANNOUNCE_NUMBER: "ANNOUNCE_NUMBER",
        MSG_TAG_SWAP: "TAG_SWAP", MSG_RELOAD_FIELD: "RELOAD_FIELD",
        MSG_SHOW_HINT: "SHOW_HINT", MSG_PLAYER_HINT: "PLAYER_HINT",
        MSG_MATCH_KILL: "MATCH_KILL", MSG_REMOVE_CARDS: "REMOVE_CARDS",
}

# ============================================================
# DUEL OPTIONS (flags)
# ============================================================

const DUEL_ATTACK_FIRST_TURN := 0x02
const DUEL_USE_TRAPS_IN_NEW_CHAIN := 0x04
const DUEL_6_STEP_BATTLE_STEP := 0x08
const DUEL_PSEUDO_SHUFFLE := 0x10
const DUEL_TRIGGER_WHEN_PRIVATE_KNOWLEDGE := 0x20
const DUEL_SIMPLE_AI := 0x40
const DUEL_OCG_OBSOLETE_IGNITION := 0x100
const DUEL_1ST_TURN_DRAW := 0x200
const DUEL_1_FACEUP_FIELD := 0x400
const DUEL_PZONE := 0x800
const DUEL_SEPARATE_PZONE := 0x1000
const DUEL_EMZONE := 0x2000
const DUEL_FSX_MMZONE := 0x4000
const DUEL_TRAP_MONSTERS_NOT_USE_ZONE := 0x8000
const DUEL_RETURN_TO_DECK_TRIGGERS := 0x10000
const DUEL_TRIGGER_ONLY_IN_LOCATION := 0x20000
const DUEL_SPSUMMON_ONCE_OLD_NEGATE := 0x40000
const DUEL_CANNOT_SUMMON_OATH_OLD := 0x80000
const DUEL_NO_STANDBY_PHASE := 0x100000
const DUEL_NO_MAIN_PHASE_2 := 0x200000
const DUEL_3_COLUMNS_FIELD := 0x400000
const DUEL_DRAW_UNTIL_5 := 0x800000
const DUEL_NO_HAND_LIMIT := 0x1000000
const DUEL_UNLIMITED_SUMMONS := 0x2000000
const DUEL_INVERTED_QUICK_PRIORITY := 0x4000000
const DUEL_EQUIP_NOT_SENT_IF_MISSING_TARGET := 0x8000000
const DUEL_0_ATK_DESTROYED := 0x10000000
const DUEL_STORE_ATTACK_REPLAYS := 0x20000000
const DUEL_SINGLE_CHAIN_IN_DAMAGE_SUBSTEP := 0x40000000
const DUEL_CAN_REPOS_IF_NON_SUMPLAYER := 0x80000000
const DUEL_TCG_SEGOC_NONPUBLIC := 0x100000000
const DUEL_TCG_SEGOC_FIRSTTRIGGER := 0x200000000
const DUEL_TCG_FAST_EFFECT_IGNITION := 0x400000000
const DUEL_EXTRA_DECK_RITUAL := 0x800000000
const DUEL_NORMAL_SUMMON_FACEUP_DEF := 0x1000000000

## Format presets - exact mirrors of the core's DUEL_MODE_* macros
## (composed from the named flags above so they can never drift).
const DUEL_MODE_MR1 := DUEL_OCG_OBSOLETE_IGNITION | DUEL_1ST_TURN_DRAW \
                | DUEL_1_FACEUP_FIELD | DUEL_SPSUMMON_ONCE_OLD_NEGATE \
                | DUEL_RETURN_TO_DECK_TRIGGERS | DUEL_CANNOT_SUMMON_OATH_OLD
const DUEL_MODE_MR3 := DUEL_PZONE | DUEL_SEPARATE_PZONE \
                | DUEL_SPSUMMON_ONCE_OLD_NEGATE | DUEL_RETURN_TO_DECK_TRIGGERS \
                | DUEL_CANNOT_SUMMON_OATH_OLD
const DUEL_MODE_MR4 := DUEL_PZONE | DUEL_EMZONE \
                | DUEL_SPSUMMON_ONCE_OLD_NEGATE | DUEL_RETURN_TO_DECK_TRIGGERS \
                | DUEL_CANNOT_SUMMON_OATH_OLD
const DUEL_MODE_MR5 := DUEL_PZONE | DUEL_EMZONE | DUEL_FSX_MMZONE \
                | DUEL_TRAP_MONSTERS_NOT_USE_ZONE | DUEL_TRIGGER_ONLY_IN_LOCATION
const DUEL_MODE_GOAT := DUEL_MODE_MR1 | DUEL_TCG_FAST_EFFECT_IGNITION \
                | DUEL_USE_TRAPS_IN_NEW_CHAIN | DUEL_6_STEP_BATTLE_STEP \
                | DUEL_TRIGGER_WHEN_PRIVATE_KNOWLEDGE \
                | DUEL_EQUIP_NOT_SENT_IF_MISSING_TARGET | DUEL_0_ATK_DESTROYED \
                | DUEL_STORE_ATTACK_REPLAYS | DUEL_SINGLE_CHAIN_IN_DAMAGE_SUBSTEP \
                | DUEL_CAN_REPOS_IF_NON_SUMPLAYER | DUEL_TCG_SEGOC_NONPUBLIC \
                | DUEL_TCG_SEGOC_FIRSTTRIGGER
const DUEL_MODE_SPEED := DUEL_3_COLUMNS_FIELD | DUEL_NO_MAIN_PHASE_2 \
                | DUEL_TRAP_MONSTERS_NOT_USE_ZONE | DUEL_TRIGGER_ONLY_IN_LOCATION
const DUEL_MODE_RUSH := DUEL_3_COLUMNS_FIELD | DUEL_NO_MAIN_PHASE_2 \
                | DUEL_NO_STANDBY_PHASE | DUEL_1ST_TURN_DRAW \
                | DUEL_INVERTED_QUICK_PRIORITY | DUEL_DRAW_UNTIL_5 \
                | DUEL_NO_HAND_LIMIT | DUEL_UNLIMITED_SUMMONS \
                | DUEL_TRAP_MONSTERS_NOT_USE_ZONE | DUEL_TRIGGER_ONLY_IN_LOCATION \
                | DUEL_EXTRA_DECK_RITUAL

## Format id (from the server settings dialog) -> flags preset.
const FORMAT_FLAGS := {
        "MR5": DUEL_MODE_MR5,
        "MR4": DUEL_MODE_MR4,
        "MR3": DUEL_MODE_MR3,
        "MR1": DUEL_MODE_MR1,
        "GOAT": DUEL_MODE_GOAT,
        "SPEED": DUEL_MODE_SPEED,
        "RUSH": DUEL_MODE_RUSH,
}

## Client-side field layout per format: monster zone count (main, excludes
## the 2 shared extra monster zones), spell/trap zone count, extra monster
## zones present, DEDICATED pendulum zone tiles present (the pendulum-era
## mats), and pendulum_shared (the LINK-era rules: the leftmost / rightmost
## spell/trap zones double as the pendulum zones - no dedicated tiles).
## Derived from DUEL_MODE flags - keep in sync with the core's zone
## semantics.
static func layout_for_flags(flags: int) -> Dictionary:
        var three_cols := (flags & DUEL_3_COLUMNS_FIELD) != 0
        var pzone := (flags & DUEL_PZONE) != 0
        var separate_pzone := (flags & DUEL_SEPARATE_PZONE) != 0
        return {
                "monster_zones": 3 if three_cols else 5,
                "spell_zones": 3 if three_cols else 5,
                "extra_monster_zones": 2 if (flags & DUEL_EMZONE) != 0 and not three_cols else 0,
                # dedicated pendulum TILES only in the pendulum-era rules
                # (PZONE + SEPARATE_PZONE, e.g. MR3 2014-2017)
                "pendulum_zones": 2 if pzone and separate_pzone else 0,
                # link-era rules (MR4 / MR5): the outer spell/trap zones
                # double as the pendulum zones
                "pendulum_shared": pzone and not separate_pzone,
        }

# ============================================================
# DUEL MODES (team layout of the practice duel)
# ============================================================

## 1 vs 1 - the classic duel, one deck each side.
const MODE_SINGLE := "single"
## Tag duel - a team of two against another team of two (Tag Force
## style): each TEAM shares one field + life points; the team's two
## duelists alternate every time the team's turn comes around (the
## core signals the hand-off with MSG_TAG_SWAP).
const MODE_TAG := "tag"
## Self duel - the user plays BOTH sides of a 1 vs 1: every prompt is
## theirs and the view flips to whoever's turn it is.
const MODE_SELF := "self"
## Puzzle - a PRE-SET field (EDOPro puzzle style): the local player
## starts mid-duel with monsters on the field, a large grave, a filled
## extra deck and a stacked hand - the board the pile viewers and the
## card popups get really exercised with.
const MODE_PUZZLE := "puzzle"

## Mode ids (from the server settings dialog config "mode").
const MODES := [MODE_SINGLE, MODE_TAG, MODE_SELF, MODE_PUZZLE]

## Menu labels for the mode selector, in menu order.
const MODE_LABELS := [
        ["Single Duel (1 vs 1)", MODE_SINGLE],
        ["Tag Duel (2 vs 2 teams)", MODE_TAG],
        ["Self Duel (play both sides)", MODE_SELF],
        ["Puzzle (pre-set field, big piles)", MODE_PUZZLE],
]

## True when the mode is one of the known ids (unknown -> single).
static func normalize_mode(mode: Variant) -> String:
        var m := str(mode)
        return m if m in MODES else MODE_SINGLE


# ============================================================
# WIN REASONS (subset)
# ============================================================

const WIN_REASONS := {
        0: "", 1: "opponent's deck ran out", 2: "LP dropped to 0",
        3: "won by an effect", 4: "surrendered", 5: "failed to draw",
        6: "timeout loss", 7: "opponent timed out",
}

# ============================================================
# MOVE REASONS (MSG_MOVE reason bitmask, card.cpp / operations.cpp)
# ============================================================

const REASON_DESTROY := 0x1
const REASON_RELEASE := 0x2
const REASON_SUMMON := 0x4
const REASON_COST := 0x8
const REASON_DAMAGE := 0x10
const REASON_EFFECT := 0x20
const REASON_BATTLE := 0x40
const REASON_DISCARD := 0x80
const REASON_FUSION := 0x100
const REASON_SYNCHRO := 0x200
const REASON_RITUAL := 0x400
const REASON_XYZ := 0x800
const REASON_REPLACED := 0x1000
const REASON_DRAW := 0x2000
const REASON_REDIRECT := 0x4000
const REASON_RETURN := 0x8000
const REASON_LINK := 0x10000
## Sent by the game RULES themselves (hand limit, deck-out, ruling
## effects) - always composed with a cause bit (e.g. RULE|DISCARD is
## the end-of-turn hand limit discard).
const REASON_RULE := 0x20000
## Used as material (the EDOPro core's dedicated material bit).
const REASON_MATERIAL := 0x40000
## Sent because control changed hands (change-of-control moves).
const REASON_CONTROL := 0x80000

## Human-readable reason for a card in the graveyard / banished pile,
## decoded from a MSG_MOVE reason bitmask ("sent here because ...").
## EVERY bit the ocgapi reports is covered - hand-limit discards read
## "Discarded (hand limit)" (RULE|DISCARD), materials read their
## specific kind, rule-sent cards read "by the game rules", and so on;
## the order below is the priority (most specific cause first).
static func reason_text(reason: int) -> String:
        if reason == 0:
                return "Sent"
        var rule := (reason & REASON_RULE) != 0
        var destroy := (reason & REASON_DESTROY) != 0
        var battle := (reason & REASON_BATTLE) != 0
        var discard := (reason & REASON_DISCARD) != 0
        var cost := (reason & REASON_COST) != 0
        var release := (reason & REASON_RELEASE) != 0
        var summon := (reason & REASON_SUMMON) != 0
        var effect := (reason & REASON_EFFECT) != 0
        var material := (reason & (REASON_MATERIAL | REASON_FUSION | REASON_SYNCHRO \
                        | REASON_XYZ | REASON_RITUAL | REASON_LINK)) != 0
        if destroy:
                if battle:
                        return "Destroyed by battle"
                if effect:
                        return "Destroyed by an effect"
                if rule:
                        return "Destroyed by the game rules"
                return "Destroyed"
        if battle:
                return "Lost in battle"
        if discard:
                if rule:
                        return "Discarded (hand limit)"
                if cost:
                        return "Discarded as a cost"
                if effect:
                        return "Discarded by an effect"
                return "Discarded"
        if release:
                if cost:
                        return "Tributed as a cost"
                if summon:
                        return "Tributed for a Summon"
                if effect:
                        return "Tributed by an effect"
                return "Tributed"
        if material:
                if (reason & REASON_FUSION) != 0:
                        return "Used as Fusion Material"
                if (reason & REASON_SYNCHRO) != 0:
                        return "Used as Synchro Material"
                if (reason & REASON_XYZ) != 0:
                        return "Used as Xyz Material"
                if (reason & REASON_RITUAL) != 0:
                        return "Used as Ritual Material"
                if (reason & REASON_LINK) != 0:
                        return "Used as Link Material"
                return "Used as material"
        if (reason & REASON_DRAW) != 0:
                return "Drawn"
        if (reason & REASON_RETURN) != 0:
                return "Returned"
        if (reason & REASON_REPLACED) != 0:
                return "Replaced"
        if (reason & REASON_REDIRECT) != 0:
                return "Redirected"
        if (reason & REASON_CONTROL) != 0:
                return "Control changed"
        if (reason & REASON_DAMAGE) != 0:
                return "Sent (damage)"
        if cost:
                return "Sent as a cost"
        if rule:
                return "Sent by the game rules"
        if effect:
                return "Sent by an effect"
        return "Sent"

# ============================================================
# MISC
# ============================================================

## Short zone label for badges (which pile / zone a card lives in).
static func location_name(loc: int) -> String:
        match loc:
                LOCATION_HAND: return "Hand"
                LOCATION_MZONE: return "Monster zone"
                LOCATION_SZONE: return "Spell/Trap zone"
                LOCATION_GRAVE: return "Graveyard"
                LOCATION_REMOVED: return "Banished"
                LOCATION_DECK: return "Deck"
                LOCATION_EXTRA: return "Extra deck"
        return "Field"

## OCG_DUEL_STATUS_* values returned by OcgDuel.process().
const STATUS_END := 0
const STATUS_AWAITING := 1
const STATUS_CONTINUE := 2
