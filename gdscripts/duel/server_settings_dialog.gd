# server_settings_dialog.gd
# EDOPro-inspired "Duel Server" setup popup, opened from the Home menu's
# "Duel Server" button: player nickname + deck (shared by both tabs),
# the host / join connection settings (tabs) and the duel rules. Every
# value persists through AppSettings; confirming hands the whole setup
# to the caller as one config Dictionary (signal start_duel_requested).
#
# Built exactly like settings_dialog.gd: deliberately NOT a Window -
# Godot 4.6 window frames do not reliably pick up runtime theme changes,
# so this is a themed in-scene modal overlay (dim backdrop + centered
# panel) styled through the normal scene theme chain. It never gets an
# explicit theme (rule R9.3): it inherits the theme from the scene root
# (the Home menu) like every other dialog in the project.
#
# Networking is not implemented yet - the Host / Join tabs are prefilled
# and informational; Start Duel confirms an OFFLINE practice duel setup
# (the duel scene itself arrives in a later round).
class_name ServerSettingsDialog
extends Control

const C := preload("res://gdscripts/duel/DuelConstants.gd")

signal start_duel_requested(config: Dictionary)
signal cancelled

# ------------------------------------------------------------
# PERSISTED SETTINGS KEYS (AppSettings) + DEFAULTS
# ------------------------------------------------------------

const KEY_NICKNAME := "duel_nickname"
const KEY_DECK_NAME := "duel_deck_name"
const KEY_PARTNER_DECK := "duel_partner_deck_name"
const KEY_OPPONENT_DECK := "duel_opponent_deck_name"
const KEY_MODE := "duel_mode"
const KEY_HOST_PORT := "duel_host_port"
const KEY_ROOM_PASSWORD := "duel_room_password"
const KEY_JOIN_IP := "duel_join_ip"
const KEY_JOIN_PORT := "duel_join_port"
const KEY_FORMAT := "duel_format"
const KEY_LP := "duel_lp"
const KEY_HAND := "duel_hand"
const KEY_DRAW := "duel_draw"
const KEY_ATTACK_FIRST := "duel_flag_attack_first"
const KEY_NO_SHUFFLE := "duel_flag_no_shuffle"

const DEFAULT_NICKNAME := "Player"
const DEFAULT_ROOM_PASSWORD := ""
const DEFAULT_HOST_PORT := 7911
const DEFAULT_JOIN_IP := "127.0.0.1"
const DEFAULT_JOIN_PORT := 7911
const DEFAULT_FORMAT := "GOAT"
const DEFAULT_LP := 8000
const DEFAULT_HAND := 5
const DEFAULT_DRAW := 1
const DEFAULT_MODE := "single"

# format choices: [menu label, stored value] - the order is the menu
# order. EVERY duel format the core knows, each with the zone layout it
# implies (DuelConstants.FORMAT_FLAGS + layout_for_flags):
#   GOAT / MR1  - pre-Pendulum mats (no pendulum, no extra monster zones)
#   MR3         - the Pendulum era: DEDICATED pendulum zone tiles
#   MR4 / MR5   - the Link era: extra monster zones, the OUTER spell/trap
#                 zones double as the pendulum zones (no dedicated tiles)
#   SPEED       - Speed Duel: 3 columns, no pendulum / extra monster
const FORMATS := [
        ["GOAT (2005 classic)", "GOAT"],
        ["Master Rule 1 (2000, pre-Pendulum)", "MR1"],
        ["Master Rule 3 (2014, Pendulum era)", "MR3"],
        ["Master Rule 4 (2017, Link era)", "MR4"],
        ["Master Rule 5 (2020, current)", "MR5"],
        ["Speed Duel (3 zones)", "SPEED"],
]

const NO_DECKS_TEXT := "No decks found"
const NO_DECKS_TOOLTIP := "You need at least one .ydk deck"
const PANEL_WIDTH := 600.0
const CONTENT_HEIGHT := 560.0

# stored controls so refresh_state() can re-sync the widgets with the
# persisted settings every time the dialog opens
var _nickname_edit: LineEdit
var _deck_option: OptionButton
var _deck_paths: Array[String] = []   # option index -> deck file path
var _mode_option: OptionButton
var _partner_deck_option: OptionButton
var _partner_deck_paths: Array[String] = []   # second deck file paths
var _partner_deck_row: Control            # tag/self: the second-deck row
var _partner_deck_caption: Label          # "Partner deck" / "Opponent deck"
var _mode_note: Label                     # per-mode explanation
var _tab_container: TabContainer
var _host_port_spin: SpinBox
var _room_password_edit: LineEdit
var _join_ip_edit: LineEdit
var _join_port_spin: SpinBox
var _format_option: OptionButton
var _lp_spin: SpinBox
var _hand_spin: SpinBox
var _draw_spin: SpinBox
var _attack_first_check: CheckBox
var _no_shuffle_check: CheckBox
var _start_button: Button
var _header_note: Label               # header note (theme-aware dimming)
var _offline_note: Label              # bottom note (theme-aware dimming)


func _ready() -> void:
        # full-rect modal overlay: blocks the Home menu behind it
        set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        mouse_filter = Control.MOUSE_FILTER_STOP
        visible = false

        # dim backdrop - clicking it cancels the dialog
        var dim := ColorRect.new()
        dim.name = "DimBackdrop"
        dim.color = Color(0, 0, 0, 0.45)
        dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        dim.mouse_filter = Control.MOUSE_FILTER_STOP
        dim.gui_input.connect(_on_backdrop_input)
        add_child(dim)

        # centered dialog panel
        var center := CenterContainer.new()
        center.name = "Center"
        center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        center.mouse_filter = Control.MOUSE_FILTER_IGNORE
        add_child(center)

        var panel := PanelContainer.new()
        panel.name = "DialogPanel"
        panel.custom_minimum_size = Vector2(PANEL_WIDTH, 0)
        center.add_child(panel)

        var margin := MarginContainer.new()
        margin.name = "Margin"
        margin.add_theme_constant_override("margin_left", 16)
        margin.add_theme_constant_override("margin_top", 16)
        margin.add_theme_constant_override("margin_right", 16)
        margin.add_theme_constant_override("margin_bottom", 16)
        panel.add_child(margin)

        var box := VBoxContainer.new()
        box.name = "DialogBox"
        box.add_theme_constant_override("separation", 12)
        margin.add_child(box)

        # header row: title + right-aligned offline note
        box.add_child(_build_header())
        box.add_child(HSeparator.new())

        # scrollable content (clamped into the viewport every time it opens)
        var scroll := ScrollContainer.new()
        scroll.name = "Scroll"
        scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
        box.add_child(scroll)
        _fit_to_viewport()
        if not resized.is_connected(_fit_to_viewport):
                resized.connect(_fit_to_viewport)

        var content := VBoxContainer.new()
        content.name = "Content"
        content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        content.add_theme_constant_override("separation", 10)
        scroll.add_child(content)

        _build_player_section(content)
        _build_connection_tabs(content)
        _build_rules_section(content)
        box.add_child(_build_button_row())

        refresh_state()

        # theme reaction (tab restyle + dimmed notes), same as settings_dialog
        if not ThemeManager.theme_changed.is_connected(_on_theme_changed):
                ThemeManager.theme_changed.connect(_on_theme_changed)


func _notification(what: int) -> void:
        if what == NOTIFICATION_VISIBILITY_CHANGED and visible:
                # re-fit before showing so the dialog never opens larger than the
                # window (a clipped dialog cannot reach its own scrollbar)
                _fit_to_viewport()


func _unhandled_input(event: InputEvent) -> void:
        if visible and event is InputEventKey and event.pressed \
                        and not event.echo and event.keycode == KEY_ESCAPE:
                _cancel()
                get_viewport().set_input_as_handled()


# ============================================================
# PUBLIC API
# ============================================================

## Populates the controls from AppSettings and shows the dialog.
func open() -> void:
        refresh_state()
        visible = true
        # Start Duel is the dialog's accept button: focus it so pressing
        # Enter confirms (Cancel / Escape stay one keypress away). Without a
        # usable deck it is disabled - then the nickname field takes the
        # focus so keyboard navigation still starts somewhere.
        if not _start_button.disabled:
                _start_button.grab_focus()
        elif _nickname_edit != null:
                _nickname_edit.grab_focus()


## Hides the dialog (no signal - see _cancel / start_duel_requested).
func close() -> void:
        visible = false


## Re-reads the persisted settings into the widgets (called on every
## open so the dialog never shows stale values).
func refresh_state() -> void:
        _refresh_deck_list()
        _refresh_partner_deck_list()
        _nickname_edit.text = str(AppSettings.get_setting(KEY_NICKNAME, DEFAULT_NICKNAME))
        _host_port_spin.set_value_no_signal(float(_get_int(KEY_HOST_PORT, DEFAULT_HOST_PORT)))
        _room_password_edit.text = str(AppSettings.get_setting(KEY_ROOM_PASSWORD, DEFAULT_ROOM_PASSWORD))
        _join_ip_edit.text = str(AppSettings.get_setting(KEY_JOIN_IP, DEFAULT_JOIN_IP))
        _join_port_spin.set_value_no_signal(float(_get_int(KEY_JOIN_PORT, DEFAULT_JOIN_PORT)))
        var want_mode := C.normalize_mode(AppSettings.get_setting(KEY_MODE, DEFAULT_MODE))
        for i in _mode_option.item_count:
                if str(_mode_option.get_item_metadata(i)) == want_mode:
                        _mode_option.select(i)
                        break
        _on_mode_selected(_mode_option.selected)
        var want_format := str(AppSettings.get_setting(KEY_FORMAT, DEFAULT_FORMAT))
        for i in _format_option.item_count:
                if str(_format_option.get_item_metadata(i)) == want_format:
                        _format_option.select(i)
                        break
        _lp_spin.set_value_no_signal(float(_get_int(KEY_LP, DEFAULT_LP)))
        _hand_spin.set_value_no_signal(float(_get_int(KEY_HAND, DEFAULT_HAND)))
        _draw_spin.set_value_no_signal(float(_get_int(KEY_DRAW, DEFAULT_DRAW)))
        _attack_first_check.set_pressed_no_signal(_get_flag(KEY_ATTACK_FIRST, false))
        _no_shuffle_check.set_pressed_no_signal(_get_flag(KEY_NO_SHUFFLE, false))
        _update_start_availability()


# ============================================================
# DIALOG FLOW
# ============================================================

func _cancel() -> void:
        cancelled.emit()
        close()


func _on_start_pressed() -> void:
        if _start_button.disabled:
                return
        var config := _build_config()
        _persist_config(config)
        start_duel_requested.emit(config)
        close()


func _on_backdrop_input(event: InputEvent) -> void:
        if event is InputEventMouseButton and event.pressed \
                        and event.button_index == MOUSE_BUTTON_LEFT:
                _cancel()


func _on_refresh_decks_pressed() -> void:
        _refresh_deck_list()


func _on_theme_changed(_theme_name: String) -> void:
        # dimmed notes pick up the new palette; the TabContainer styles are
        # pulled fresh from the (already switched) theme chain
        _style_secondary_text(_header_note)
        _style_secondary_text(_offline_note)
        _style_tabs()


## Clamps the dialog panel + scroll area into the current viewport so
## every section stays reachable with the scrollbar on any window size.
## Called on build, on every open and when the window is resized.
func _fit_to_viewport() -> void:
        var panel := get_node_or_null("Center/DialogPanel") as PanelContainer
        var scroll := get_node_or_null("Center/DialogPanel/Margin/DialogBox/Scroll") as ScrollContainer
        if panel == null or scroll == null:
                return
        var avail := get_viewport_rect().size
        var width := minf(PANEL_WIDTH, maxf(360.0, avail.x - 32.0))
        var height := minf(CONTENT_HEIGHT, maxf(220.0, avail.y - 150.0))
        panel.custom_minimum_size = Vector2(width, 0)
        scroll.custom_minimum_size = Vector2(maxf(320.0, width - 72.0), height)


# ============================================================
# CONFIG BUILDING + PERSISTENCE
# ============================================================

## Collects the whole dialog into the config Dictionary consumed by the
## duel starter. Keys (exact): nickname, deck_name, deck_path, mode,
## partner_deck_name, partner_deck_path (tag only), opponent_deck_name,
## opponent_deck_path (self only), host, host_port, room_password,
## join_ip, join_port, format, lp, hand, draw, flag_attack_first,
## flag_no_shuffle.
func _build_config() -> Dictionary:
        var nickname := _nickname_edit.text.strip_edges()
        if nickname.is_empty():
                nickname = DEFAULT_NICKNAME
        var deck_name := _selected_deck_name()
        var deck_path := ""
        if not deck_name.is_empty():
                deck_path = _deck_paths[_deck_option.selected]
        var mode := str(_mode_option.get_item_metadata(_mode_option.selected))
        var second_name := ""
        var second_path := ""
        if _partner_deck_row.visible and _partner_deck_option != null \
                        and _partner_deck_option.selected >= 0 \
                        and _partner_deck_option.selected < _partner_deck_paths.size():
                second_name = _partner_deck_option.get_item_text(_partner_deck_option.selected)
                second_path = _partner_deck_paths[_partner_deck_option.selected]
        return {
                "nickname": nickname,
                "deck_name": deck_name,
                "deck_path": deck_path,
                "mode": mode,
                "partner_deck_name": second_name if mode == C.MODE_TAG else "",
                "partner_deck_path": second_path if mode == C.MODE_TAG else "",
                "opponent_deck_name": second_name if mode == C.MODE_SELF else "",
                "opponent_deck_path": second_path if mode == C.MODE_SELF else "",
                # the active tab decides the role: 0 = Host, 1 = Join
                "host": _tab_container.current_tab == 0,
                "host_port": int(round(_host_port_spin.value)),
                "room_password": _room_password_edit.text,
                "join_ip": _join_ip_edit.text.strip_edges(),
                "join_port": int(round(_join_port_spin.value)),
                "format": str(_format_option.get_item_metadata(_format_option.selected)),
                "lp": int(round(_lp_spin.value)),
                "hand": int(round(_hand_spin.value)),
                "draw": int(round(_draw_spin.value)),
                "flag_attack_first": _attack_first_check.button_pressed,
                "flag_no_shuffle": _no_shuffle_check.button_pressed,
        }


## Saves every key to AppSettings (the project's convention for boolean
## settings: 1 / 0 - AppSettings reloads everything as strings). The
## second deck is remembered PER MODE (partner for tag, opponent for
## self).
func _persist_config(config: Dictionary) -> void:
        AppSettings.set_setting(KEY_NICKNAME, config["nickname"])
        AppSettings.set_setting(KEY_DECK_NAME, config["deck_name"])
        AppSettings.set_setting(KEY_PARTNER_DECK, config["partner_deck_name"])
        AppSettings.set_setting(KEY_OPPONENT_DECK, config["opponent_deck_name"])
        AppSettings.set_setting(KEY_MODE, config["mode"])
        AppSettings.set_setting(KEY_HOST_PORT, config["host_port"])
        AppSettings.set_setting(KEY_ROOM_PASSWORD, config["room_password"])
        AppSettings.set_setting(KEY_JOIN_IP, config["join_ip"])
        AppSettings.set_setting(KEY_JOIN_PORT, config["join_port"])
        AppSettings.set_setting(KEY_FORMAT, config["format"])
        AppSettings.set_setting(KEY_LP, config["lp"])
        AppSettings.set_setting(KEY_HAND, config["hand"])
        AppSettings.set_setting(KEY_DRAW, config["draw"])
        AppSettings.set_setting(KEY_ATTACK_FIRST, 1 if config["flag_attack_first"] else 0)
        AppSettings.set_setting(KEY_NO_SHUFFLE, 1 if config["flag_no_shuffle"] else 0)


# ============================================================
# DECK LIST
# ============================================================

## Rebuilds the deck dropdown from the deck folder. Keeps the current
## pick (by name), then the saved pick, then falls back to the first
## deck. An empty folder shows "No decks found" and disables Start.
func _refresh_deck_list() -> void:
        if _deck_option == null:
                return
        var keep := _selected_deck_name()
        _deck_option.clear()
        _deck_paths.clear()
        var listing := YdkParser.list_decks()
        for i in listing.names.size():
                _deck_option.add_item(listing.names[i])
                _deck_paths.append(listing.paths[i])
        if _deck_option.item_count == 0:
                _deck_option.add_item(NO_DECKS_TEXT)
                _deck_option.set_item_disabled(0, true)
                _deck_option.select(0)
        else:
                var want := keep if keep != "" else str(AppSettings.get_setting(KEY_DECK_NAME, ""))
                var idx := 0
                for i in _deck_option.item_count:
                        if _deck_option.get_item_text(i) == want:
                                idx = i
                                break
                _deck_option.select(idx)
        _update_start_availability()


func _selected_deck_name() -> String:
        if _deck_option == null or _deck_option.selected < 0 \
                        or _deck_option.selected >= _deck_paths.size():
                return ""
        return _deck_option.get_item_text(_deck_option.selected)


## Without a deck there is nothing to duel with: Start Duel is disabled
## and its tooltip explains why. The PUZZLE mode is the exception - it
## brings its own pre-set field, no deck file needed.
func _update_start_availability() -> void:
        if _start_button == null:
                return
        var has_deck := _selected_deck_name() != ""
        var is_puzzle := _mode_option != null and _mode_option.selected >= 0 \
                        and str(_mode_option.get_item_metadata(_mode_option.selected)) == C.MODE_PUZZLE
        _start_button.disabled = not has_deck and not is_puzzle
        _start_button.tooltip_text = "Begin the duel with these settings" \
                        if has_deck or is_puzzle else NO_DECKS_TOOLTIP


# ============================================================
# DUEL MODE
# ============================================================

## Mode-specific note under the rules, plus the second-deck row (tag:
## the partner's deck, self: the OPPONENT side's deck). Called from
## refresh_state (with the persisted pick) and from the OptionButton
## signal (index of the new pick).
func _on_mode_selected(index: int) -> void:
        if _mode_option == null or index < 0 or index >= _mode_option.item_count:
                return
        var mode := str(_mode_option.get_item_metadata(index))
        _partner_deck_row.visible = mode == C.MODE_TAG or mode == C.MODE_SELF
        match mode:
                C.MODE_TAG:
                        _partner_deck_caption.text = "Partner deck"
                        _partner_deck_option.tooltip_text = "The tag partner's deck - " \
                                        + "both tag teams' second duelists play it"
                        _mode_note.text = "Tag duel: your team of two " \
                                        + "(you + a partner) against another team - " \
                                        + "each team shares one field and life points, " \
                                        + "and the duelists swap decks every time " \
                                        + "their team's turn comes. You play BOTH " \
                                        + "sides of your own team."
                        _sync_second_deck(KEY_PARTNER_DECK)
                C.MODE_SELF:
                        _partner_deck_caption.text = "Opponent deck"
                        _partner_deck_option.tooltip_text = "The deck your other " \
                                        + "self plays - pick a different deck so each " \
                                        + "side duels with its own strategy"
                        _mode_note.text = "Self duel: you play BOTH sides " \
                                        + "yourself - every decision is yours and the " \
                                        + "view switches to whoever's turn it is. Pick " \
                                        + "the opponent deck so each side plays its " \
                                        + "own strategy (defaults to the same deck)."
                        _sync_second_deck(KEY_OPPONENT_DECK)
                C.MODE_PUZZLE:
                        _mode_note.text = "Puzzle: a PRE-SET duel field " \
                                        + "(EDOPro puzzle style) - your side " \
                                        + "starts mid-duel with monsters on " \
                                        + "the field, a stacked hand, a FULL " \
                                        + "extra deck and a 30-card " \
                                        + "graveyard. No deck file needed."
                _:
                        _mode_note.text = "Single duel: the classic 1 vs 1 " \
                                        + "against the practice partner."
        _update_start_availability()


## Rebuilds the second-deck dropdown (same deck folder, used by BOTH the
## tag partner and the self-mode opponent side). The pick itself is
## re-synced per mode by _sync_second_deck after this.
func _refresh_partner_deck_list() -> void:
        if _partner_deck_option == null:
                return
        _partner_deck_option.clear()
        _partner_deck_paths.clear()
        var listing := YdkParser.list_decks()
        for i in listing.names.size():
                _partner_deck_option.add_item(listing.names[i])
                _partner_deck_paths.append(listing.paths[i])
        if _partner_deck_option.item_count == 0:
                _partner_deck_option.add_item(NO_DECKS_TEXT)
                _partner_deck_option.set_item_disabled(0, true)
                _partner_deck_option.select(0)


## Unsaved second-deck picks of THIS dialog session, per mode key (the
## tag partner's and the self opponent's deck keep separate memories
## while toggling modes, on top of the persisted settings).
var _second_deck_picks := {}


## Re-picks the second-deck dropdown for one mode's saved key (tag:
## partner deck, self: opponent deck): the session pick, else the saved
## pick, else the same deck as the main pick, else the first deck.
func _sync_second_deck(key: String) -> void:
        if _partner_deck_option == null or _partner_deck_option.item_count == 0:
                return
        var want := str(_second_deck_picks.get(key, ""))
        if want == "" or want == NO_DECKS_TEXT:
                want = str(AppSettings.get_setting(key, ""))
        if want == "":
                # default: the same deck as the main pick
                want = _selected_deck_name()
        var idx := 0
        for i in _partner_deck_option.item_count:
                if _partner_deck_option.get_item_text(i) == want:
                        idx = i
                        break
        _partner_deck_option.select(idx)


## Remembers an interactive second-deck pick for the current mode's key.
func _on_second_deck_selected(_index: int) -> void:
        if _mode_option == null or _mode_option.selected < 0:
                return
        var mode := str(_mode_option.get_item_metadata(_mode_option.selected))
        var key := KEY_PARTNER_DECK if mode == C.MODE_TAG else KEY_OPPONENT_DECK
        _second_deck_picks[key] = _selected_deck_name_of(_partner_deck_option, _partner_deck_paths)


## Current text of one deck dropdown ("" while unset/disabled).
func _selected_deck_name_of(option: OptionButton, paths: Array) -> String:
        if option.selected < 0 or option.selected >= paths.size():
                return ""
        return option.get_item_text(option.selected)


# ============================================================
# SECTION BUILDERS
# ============================================================

func _build_header() -> HBoxContainer:
        var header := HBoxContainer.new()
        header.name = "Header"
        var title := Label.new()
        title.text = "Duel Setup"
        title.add_theme_font_size_override("font_size", 20)
        header.add_child(title)
        var spacer := Control.new()
        spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        header.add_child(spacer)
        _header_note = Label.new()
        _header_note.text = "Offline practice - networking arrives later"
        _header_note.add_theme_font_size_override("font_size", 12)
        _style_secondary_text(_header_note)
        header.add_child(_header_note)
        return header


## Shared player fields (they used to live inside the Host tab, but
## both tabs need them - they sit above the TabContainer instead).
func _build_player_section(box: VBoxContainer) -> void:
        _add_section_title(box, "Player")
        var grid := _make_grid()
        box.add_child(grid)

        _nickname_edit = LineEdit.new()
        _nickname_edit.custom_minimum_size = Vector2(150, 0)
        _nickname_edit.tooltip_text = "Your player name"
        grid.add_child(_make_caption("Nickname"))
        grid.add_child(_nickname_edit)

        var deck_row := HBoxContainer.new()
        deck_row.add_theme_constant_override("separation", 8)
        _deck_option = OptionButton.new()
        _deck_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _deck_option.tooltip_text = "Decks from the deck folder"
        deck_row.add_child(_deck_option)
        var refresh := Button.new()
        refresh.text = "Refresh"
        refresh.tooltip_text = "Re-list the decks in the deck folder"
        refresh.pressed.connect(_on_refresh_decks_pressed)
        deck_row.add_child(refresh)
        grid.add_child(_make_caption("Deck"))
        grid.add_child(deck_row)


## Host / Join tabs. The active tab decides the "host" role of the
## confirmed config; the fields themselves are informational until the
## network layer arrives.
func _build_connection_tabs(box: VBoxContainer) -> void:
        _tab_container = TabContainer.new()
        box.add_child(_tab_container)

        var host_wrap := MarginContainer.new()
        host_wrap.name = "Host"
        host_wrap.add_theme_constant_override("margin_left", 8)
        host_wrap.add_theme_constant_override("margin_top", 8)
        host_wrap.add_theme_constant_override("margin_right", 8)
        host_wrap.add_theme_constant_override("margin_bottom", 8)
        _tab_container.add_child(host_wrap)
        var host_grid := _make_grid()
        host_wrap.add_child(host_grid)
        _host_port_spin = _make_spin(1024.0, 65535.0, 1.0,
                        float(_get_int(KEY_HOST_PORT, DEFAULT_HOST_PORT)))
        host_grid.add_child(_make_caption("Port"))
        host_grid.add_child(_host_port_spin)
        _room_password_edit = LineEdit.new()
        _room_password_edit.custom_minimum_size = Vector2(150, 0)
        _room_password_edit.tooltip_text = "Password guests must enter to join your room"
        host_grid.add_child(_make_caption("Room password"))
        host_grid.add_child(_room_password_edit)

        var join_wrap := MarginContainer.new()
        join_wrap.name = "Join"
        join_wrap.add_theme_constant_override("margin_left", 8)
        join_wrap.add_theme_constant_override("margin_top", 8)
        join_wrap.add_theme_constant_override("margin_right", 8)
        join_wrap.add_theme_constant_override("margin_bottom", 8)
        _tab_container.add_child(join_wrap)
        var join_grid := _make_grid()
        join_wrap.add_child(join_grid)
        _join_ip_edit = LineEdit.new()
        _join_ip_edit.custom_minimum_size = Vector2(150, 0)
        _join_ip_edit.tooltip_text = "Address of the server to connect to"
        join_grid.add_child(_make_caption("Server IP"))
        join_grid.add_child(_join_ip_edit)
        _join_port_spin = _make_spin(1024.0, 65535.0, 1.0,
                        float(_get_int(KEY_JOIN_PORT, DEFAULT_JOIN_PORT)))
        join_grid.add_child(_make_caption("Port"))
        join_grid.add_child(_join_port_spin)

        _style_tabs()


func _build_rules_section(box: VBoxContainer) -> void:
        _add_section_title(box, "Duel Rules")
        var grid := _make_grid()
        box.add_child(grid)

        _mode_option = OptionButton.new()
        for entry in C.MODE_LABELS:
                _mode_option.add_item(str(entry[0]))
                _mode_option.set_item_metadata(_mode_option.item_count - 1, str(entry[1]))
        _mode_option.tooltip_text = "How the practice duel is laid out"
        _mode_option.item_selected.connect(_on_mode_selected)
        grid.add_child(_make_caption("Duel mode"))
        grid.add_child(_mode_option)

        _format_option = OptionButton.new()
        for entry in FORMATS:
                _format_option.add_item(str(entry[0]))
                _format_option.set_item_metadata(_format_option.item_count - 1, str(entry[1]))
        _format_option.tooltip_text = "Master rule version the duel follows"
        grid.add_child(_make_caption("Format"))
        grid.add_child(_format_option)

        _lp_spin = _make_spin(1.0, 999999.0, 500.0, float(_get_int(KEY_LP, DEFAULT_LP)))
        grid.add_child(_make_caption("Life points"))
        grid.add_child(_lp_spin)

        _hand_spin = _make_spin(0.0, 15.0, 1.0, float(_get_int(KEY_HAND, DEFAULT_HAND)))
        grid.add_child(_make_caption("Starting hand"))
        grid.add_child(_hand_spin)

        _draw_spin = _make_spin(0.0, 15.0, 1.0, float(_get_int(KEY_DRAW, DEFAULT_DRAW)))
        grid.add_child(_make_caption("Draw per turn"))
        grid.add_child(_draw_spin)

        _attack_first_check = CheckBox.new()
        _attack_first_check.text = "First turn attack allowed"
        grid.add_child(_attack_first_check)

        _no_shuffle_check = CheckBox.new()
        _no_shuffle_check.text = "No shuffle (test hands)"
        grid.add_child(_no_shuffle_check)

        # second deck row - tag: the partner's deck, self: the opponent
        # side's deck (its own line under the grid, so it can show/hide
        # without disturbing the grid's cell pairing)
        _partner_deck_row = HBoxContainer.new()
        _partner_deck_row.add_theme_constant_override("separation", 8)
        _partner_deck_caption = Label.new()
        _partner_deck_caption.text = "Partner deck"
        _partner_deck_row.add_child(_partner_deck_caption)
        _partner_deck_option = OptionButton.new()
        _partner_deck_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _partner_deck_option.tooltip_text = "The tag partner's deck - " \
                        + "both tag teams' second duelists play it"
        _partner_deck_option.item_selected.connect(_on_second_deck_selected)
        _partner_deck_row.add_child(_partner_deck_option)
        _partner_deck_row.visible = false
        box.add_child(_partner_deck_row)

        _mode_note = Label.new()
        _mode_note.add_theme_font_size_override("font_size", 12)
        _mode_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        _style_secondary_text(_mode_note)
        box.add_child(_mode_note)

        _offline_note = Label.new()
        _offline_note.text = "Networking arrives in a later round - " \
                        + "Start begins an offline practice duel."
        _offline_note.add_theme_font_size_override("font_size", 12)
        _offline_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        _style_secondary_text(_offline_note)
        box.add_child(_offline_note)


func _build_button_row() -> HBoxContainer:
        var row := HBoxContainer.new()
        row.name = "ButtonRow"
        row.alignment = BoxContainer.ALIGNMENT_END
        row.add_theme_constant_override("separation", 8)
        var cancel := Button.new()
        cancel.text = "Cancel"
        cancel.pressed.connect(_cancel)
        row.add_child(cancel)
        _start_button = Button.new()
        _start_button.text = "Start Duel"
        _start_button.pressed.connect(_on_start_pressed)
        row.add_child(_start_button)
        return row


# ============================================================
# SMALL HELPERS (settings_dialog.gd style)
# ============================================================

func _add_section_title(box: VBoxContainer, title: String) -> void:
        var label := Label.new()
        label.text = title
        label.add_theme_font_size_override("font_size", 16)
        box.add_child(label)
        box.add_child(HSeparator.new())


func _make_caption(text: String) -> Label:
        var label := Label.new()
        label.text = text
        label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        return label


## Two-column caption/field grid, h separation 16, v separation 8.
func _make_grid() -> GridContainer:
        var grid := GridContainer.new()
        grid.columns = 2
        grid.add_theme_constant_override("h_separation", 16)
        grid.add_theme_constant_override("v_separation", 8)
        return grid


func _make_spin(min_value: float, max_value: float, step: float, value: float) -> SpinBox:
        var spin := SpinBox.new()
        spin.min_value = min_value
        spin.max_value = max_value
        spin.step = step
        spin.value = value
        spin.custom_minimum_size = Vector2(110, 0)
        return spin


## The theme carries no TabContainer styles, so the tabs borrow the
## Button / Panel styles of the ACTIVE theme (pulled through the normal
## theme chain) - they follow every theme and are re-pulled on change.
func _style_tabs() -> void:
        if _tab_container == null:
                return
        _tab_container.add_theme_stylebox_override("panel", get_theme_stylebox("panel", "Panel"))
        _tab_container.add_theme_stylebox_override("tab_selected", get_theme_stylebox("pressed", "Button"))
        _tab_container.add_theme_stylebox_override("tab_unselected", get_theme_stylebox("normal", "Button"))
        _tab_container.add_theme_stylebox_override("tab_hovered", get_theme_stylebox("hover", "Button"))
        _tab_container.add_theme_color_override("font_selected_color",
                        get_theme_color("font_pressed_color", "Button"))
        _tab_container.add_theme_color_override("font_unselected_color",
                        get_theme_color("font_color", "Button"))
        _tab_container.add_theme_color_override("font_hovered_color",
                        get_theme_color("font_hover_color", "Button"))


## Dimmed secondary text, per theme brightness: translucent white on
## dark themes, translucent black on light ones (settings_dialog.gd).
func _style_secondary_text(label: Label) -> void:
        if label == null:
                return
        var dark := ThemeManager.is_dark()
        label.add_theme_color_override("font_color",
                        Color(1, 1, 1, 0.55) if dark else Color(0.12, 0.11, 0.09, 0.62))


## Int setting that also accepts the string form it becomes after an
## AppSettings reload.
func _get_int(key: String, default_value: int) -> int:
        var raw := str(AppSettings.get_setting(key, default_value))
        return int(raw) if raw.is_valid_int() else default_value


## Boolean setting stored as 1 / 0 (the project's convention) that also
## accepts bools and strings after a reload.
func _get_flag(key: String, default_value: bool) -> bool:
        var raw = AppSettings.get_setting(key, null)
        if raw == null:
                return default_value
        if typeof(raw) == TYPE_BOOL:
                return bool(raw)
        return str(raw).to_lower() in ["1", "true", "yes"]
