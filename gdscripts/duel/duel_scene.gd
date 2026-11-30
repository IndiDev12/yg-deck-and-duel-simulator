# duel_scene.gd
# Root controller of the Duel scene (scenes/Duel.tscn).
#
# Layout (project spec "Dueling scene structure"): the SAME card preview
# as the deck editor + the SAME custom splitter; the other side of the
# splitter is the 3D view section (SubViewportContainer with the duel
# world) with the HUD overlaid on top of the 3D view.
#
# It owns:
#   - the DuelDriver (engine loop + prompts) and the DuelView3D (board)
#   - the EVENT TIMELINE: parsed engine events are played back IN ORDER
#     with small per-event holds, so the duel reads like a duel - turn
#     banners, phase banners, staggered draw deals, card flights - and
#     the prompt UI waits until the playback drained (no rigid scene)
#   - the HUD: avatar plates + life point bars, turn / phase, the
#     status line (top) and the PHASE BUTTON BAR between the two
#     players' fields (always visible)
#   - the hover_on-style CARD ACTION PANEL (summon / special summon /
#     activate / set / def-set / attack / view icon buttons at the card)
#   - pile context menus (View / Shuffle) + the horizontal PILE VIEWER
#     popup with grave / banished reasons
#   - the prompt bar (TOP of the view - the bottom belongs to the hand),
#     the video cutscene player + the reveal / VFX triggers
extends Control

const C := preload("res://gdscripts/duel/DuelConstants.gd")
const HOME_SCENE := "res://scenes/Home.tscn"

@onready var splitter: CustomSplitContainer = $Splitter
@onready var preview: PanelContainer = $Splitter/CardPreview
@onready var viewport_pane: Control = $Splitter/ViewportPane
@onready var viewport_container: SubViewportContainer = $Splitter/ViewportPane/ViewportContainer
@onready var sub_viewport: SubViewport = $Splitter/ViewportPane/ViewportContainer/DuelViewport

var driver: DuelDriver
var view: DuelView3D
var videos: DuelVideoCutscenes
var prompt_panel: DuelPromptPanel
var context_menu: DuelContextualMenu
var action_panel: DuelCardActionPanel
var pile_viewer: DuelPileViewer
var response_popup: DuelResponsePopup
var banners: DuelBannerVfx

# HUD
var hud: Control
var lp_bars := {}
var lp_labels := {}
var name_labels := {}
var turn_label: Label
var phase_label: Label
var status_label: Label
var result_banner: PanelContainer
var result_label: Label
var menu_button: Button
var local_nickname := "Player"
var opponent_nickname := "Practice Partner"
var partner_nickname := "Partner"
var duel_mode := "single"

var _lp_shown := [0, 0]
var _idle_prompt := {}      # live IDLECMD for the local player (menus)
var _battle_prompt := {}    # live BATTLECMD
var _pick_prompt := {}      # live SELECT_CARD
var _place_prompt := {}     # live SELECT_PLACE / DISFIELD
var _pick_indices: Array[int] = []
var _place_picks: Array[Dictionary] = []
## How many times the CURRENT auto-fallback prompt was auto-answered.
## A retried auto-answered prompt must never be answered the same way
## again - the core would reject it forever (MSG_RETRY loop = freeze).
var _auto_answered_count := {}
var _auto_answered_id := -1

# ---- event timeline ----
var _event_queue: Array = []
var _event_hold := 0.0
var _pending_prompt := {}   # prompt waiting for the playback to drain
var _pending_result := {}   # WIN waiting for the playback to drain
var _timeline_active := false


# ============================================================
# SETUP
# ============================================================

func _ready() -> void:
        _apply_theme_panelling()
        _build_hud()
        _build_panels()
        var config := DuelSession.take_config()
        if not config.is_empty():
                local_nickname = str(config.get("nickname", "Player"))

        if not DuelDriver.extension_available():
                _show_fatal("The duel engine (gd_ocg GDExtension) is not loaded.\n"
                                + "bin/libgd_ocg.so is missing for this platform - see "
                                + "rust-extension/_.md for how to build it.")
                return

        driver = DuelDriver.new()
        driver.name = "DuelDriver"
        add_child(driver)

        _start_with(config)


func _start_with(config: Dictionary) -> void:
        var err := driver.setup(config)
        if err != "":
                _show_fatal("Duel setup failed:\n%s" % err)
                return
        if not config.is_empty():
                local_nickname = str(config.get("nickname", "Player"))
        duel_mode = driver.mode
        match duel_mode:
                C.MODE_TAG:
                        partner_nickname = str(config.get("partner_name", "Partner"))
                        opponent_nickname = "Opponent team"
                C.MODE_SELF:
                        # both plates are the user; the deck names keep the
                        # sides distinguishable while the view flips
                        local_nickname = "%s (A)" % local_nickname
                        var oppo_deck := str(config.get("opponent_deck_name", ""))
                        opponent_nickname = "%s (B)" % (oppo_deck \
                                        if oppo_deck != "" \
                                        else str(config.get("nickname", "Player")))
                _:
                        opponent_nickname = str("Dummy (%s)" % str(config.get("deck_name", "deck")))

        view = DuelView3D.new(driver.state, driver.local_player)
        sub_viewport.add_child(view)

        # driver -> view / hud wiring (the timeline consumes the batches)
        driver.events_batch.connect(_on_events_batch)
        driver.prompt_ready.connect(_on_prompt_ready)
        driver.duel_finished.connect(_on_duel_finished)
        driver.status_text.connect(_on_status_text)
        driver.board_tag.connect(_on_board_tag)

        # view -> scene wiring
        view.card_hovered.connect(_on_card_hovered)
        view.card_clicked.connect(_on_card_clicked)
        view.zone_clicked.connect(_on_zone_clicked)
        view.selection_picked.connect(_on_selection_picked)
        view.art_status.connect(_on_art_status)
        # the 3D billboard phase buttons between the fields
        view.command_button_pressed.connect(_on_phase_button)

        # (downscaled) thumbnail loads land on the 3D faces
        if not CardThumbnailLoader.small_thumbnail_loaded.is_connected(_on_small_thumbnail_loaded):
                CardThumbnailLoader.small_thumbnail_loaded.connect(_on_small_thumbnail_loaded)

        videos.scan()
        _on_status_text("Starting the duel...")
        _refresh_hud_static()
        driver.begin()
        if duel_mode == C.MODE_SELF:
                _on_status_text("You play BOTH sides - %s starts" % _side_name(driver.state.turn_player))
        elif duel_mode == C.MODE_TAG:
                _on_status_text("Your team's turn" if driver.state.turn_player == driver.local_player
                                else "Opponent team's turn")
        else:
                _on_status_text("Your move" if driver.state.turn_player == driver.local_player
                                else "Opponent's turn")


# ============================================================
# HUD (overlaid on the 3D view - shares the pane's space)
# ============================================================

func _build_hud() -> void:
        hud = Control.new()
        hud.name = "Hud"
        hud.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
        viewport_pane.add_child(hud)

        # top bar: opponent plate | turn/phase | player plate
        var top := HBoxContainer.new()
        top.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
        top.offset_left = 8.0
        top.offset_right = -8.0
        top.offset_top = 6.0
        top.mouse_filter = Control.MOUSE_FILTER_IGNORE
        top.add_theme_constant_override("separation", 12)
        hud.add_child(top)

        top.add_child(_make_plate(1))
        var center := VBoxContainer.new()
        center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        center.alignment = BoxContainer.ALIGNMENT_CENTER
        center.mouse_filter = Control.MOUSE_FILTER_IGNORE
        top.add_child(center)
        turn_label = Label.new()
        turn_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        turn_label.add_theme_font_size_override("font_size", 16)
        turn_label.text = "Turn 1"
        center.add_child(turn_label)
        phase_label = Label.new()
        phase_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        phase_label.add_theme_font_size_override("font_size", 13)
        phase_label.modulate = Color(1, 1, 1, 0.7)
        phase_label.text = "Draw"
        center.add_child(phase_label)
        top.add_child(_make_plate(0))

        status_label = Label.new()
        status_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
        status_label.offset_top = 44.0
        status_label.offset_left = 8.0
        status_label.offset_right = -8.0
        status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        status_label.add_theme_font_size_override("font_size", 14)
        status_label.modulate = Color(1, 1, 1, 0.75)
        status_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
        status_label.text = ""
        hud.add_child(status_label)

        # menu button (top-right)
        menu_button = Button.new()
        menu_button.text = "Menu"
        menu_button.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
        menu_button.offset_left = -92.0
        menu_button.offset_right = -8.0
        menu_button.offset_top = 6.0
        menu_button.offset_bottom = 34.0
        menu_button.pressed.connect(_on_menu_pressed)
        hud.add_child(menu_button)

        # result banner (hidden)
        result_banner = PanelContainer.new()
        result_banner.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
        result_banner.visible = false
        var margin := MarginContainer.new()
        margin.add_theme_constant_override("margin_left", 24)
        margin.add_theme_constant_override("margin_top", 16)
        margin.add_theme_constant_override("margin_right", 24)
        margin.add_theme_constant_override("margin_bottom", 16)
        result_banner.add_child(margin)
        var vbox := VBoxContainer.new()
        vbox.add_theme_constant_override("separation", 10)
        margin.add_child(vbox)
        result_label = Label.new()
        result_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        result_label.add_theme_font_size_override("font_size", 22)
        vbox.add_child(result_label)
        var row := HBoxContainer.new()
        row.alignment = BoxContainer.ALIGNMENT_CENTER
        row.add_theme_constant_override("separation", 10)
        vbox.add_child(row)
        var back_btn := Button.new()
        back_btn.text = "Back to Menu"
        back_btn.pressed.connect(_goto_menu)
        row.add_child(back_btn)
        var close_btn := Button.new()
        close_btn.text = "Close"
        close_btn.pressed.connect(func() -> void: result_banner.visible = false)
        row.add_child(close_btn)
        hud.add_child(result_banner)

## The PHASE BUTTONS are the 3D BILLBOARD CONSOLE between the two
## players' fields now (duel_view_3d.gd: one floating pill row - SP /
## DP / M1 / BP / M2 / EP - real 3D buttons with Area3D picking, facing
## the camera). The current phase is lit, BP / M2 / EP click through
## the engine's idle / battle prompts exactly when allowed.
##
## Phase transitions from the console / the B / M / E keys. The command must
## match the LIVE prompt (idle vs battle select); "to end phase" is
## command 7 from idle but 3 from battle.
func _on_phase_button(command: int) -> void:
        if driver == null:
                return
        match command:
                6:
                        if _idle_prompt.is_empty():
                                return
                        driver.respond_command(6)
                2:
                        if _battle_prompt.is_empty():
                                return
                        driver.respond_command(2)
                7:
                        if not _battle_prompt.is_empty():
                                driver.respond_command(3)
                        elif not _idle_prompt.is_empty():
                                driver.respond_command(7)
                        else:
                                return
                _:
                        return
        _clear_prompt_ui()


## One player plate: avatar circle + name + life point bar (a progress
## bar expanded in width, exactly the spec's suggestion) + LP number.
func _make_plate(p: int) -> VBoxContainer:
        var plate := VBoxContainer.new()
        plate.custom_minimum_size = Vector2(190, 0)
        plate.add_theme_constant_override("separation", 2)
        plate.mouse_filter = Control.MOUSE_FILTER_IGNORE

        var header := HBoxContainer.new()
        header.add_theme_constant_override("separation", 8)
        header.mouse_filter = Control.MOUSE_FILTER_IGNORE
        plate.add_child(header)

        # avatar: circle with the initial
        var avatar := PanelContainer.new()
        avatar.custom_minimum_size = Vector2(30, 30)
        var style := StyleBoxFlat.new()
        style.bg_color = Color(0.75, 0.6, 0.18) if p == 0 else Color(0.45, 0.2, 0.5)
        style.set_corner_radius_all(15)
        avatar.add_theme_stylebox_override("panel", style)
        var initial := Label.new()
        initial.text = "Y"
        initial.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        initial.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
        initial.add_theme_font_size_override("font_size", 15)
        avatar.add_child(initial)
        header.add_child(avatar)

        name_labels[p] = Label.new()
        (name_labels[p] as Label).text = "Player" if p == 0 else "Opponent"
        (name_labels[p] as Label).add_theme_font_size_override("font_size", 14)
        (name_labels[p] as Label).size_flags_horizontal = Control.SIZE_EXPAND_FILL
        header.add_child(name_labels[p])

        var bar := ProgressBar.new()
        bar.min_value = 0
        bar.max_value = 8000
        bar.value = 8000
        bar.show_percentage = false
        bar.custom_minimum_size = Vector2(0, 14)
        bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        plate.add_child(bar)
        lp_bars[p] = bar

        var lp := Label.new()
        lp.text = "8000 LP"
        lp.add_theme_font_size_override("font_size", 12)
        lp.modulate = Color(1, 1, 1, 0.75)
        plate.add_child(lp)
        lp_labels[p] = lp
        return plate


# ============================================================
# PANELS (prompt bar, action panel, pile menu, pile viewer)
# ============================================================

func _build_panels() -> void:
        # prompt bar: TOP of the view, right under the status line - the
        # bottom of the view belongs to the hand cards (no conflicts)
        prompt_panel = DuelPromptPanel.new()
        prompt_panel.set_anchors_preset(Control.PRESET_CENTER_TOP)
        prompt_panel.offset_left = -320.0
        prompt_panel.offset_right = 320.0
        prompt_panel.offset_top = 66.0
        prompt_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
        viewport_pane.add_child(prompt_panel)
        prompt_panel.option_picked.connect(_on_prompt_option)
        prompt_panel.yes_no_picked.connect(_on_prompt_yes_no)
        prompt_panel.cancel_pressed.connect(_on_prompt_cancel)
        prompt_panel.confirm_pressed.connect(_on_prompt_confirm)

        action_panel = DuelCardActionPanel.new()
        viewport_pane.add_child(action_panel)
        action_panel.action_chosen.connect(_on_context_action)

        context_menu = DuelContextualMenu.new()
        context_menu.set_anchors_preset(Control.PRESET_TOP_LEFT)
        context_menu.action_chosen.connect(_on_context_action)
        viewport_pane.add_child(context_menu)

        pile_viewer = DuelPileViewer.new()
        viewport_pane.add_child(pile_viewer)
        pile_viewer.card_inspected.connect(_on_pile_inspect)

        response_popup = DuelResponsePopup.new()
        viewport_pane.add_child(response_popup)
        response_popup.option_picked.connect(_on_response_popup_pick)
        response_popup.card_inspected.connect(_on_pile_inspect)

        banners = DuelBannerVfx.new()
        viewport_pane.add_child(banners)

        videos = DuelVideoCutscenes.new()
        viewport_pane.add_child(videos)


func _apply_theme_panelling() -> void:
        if not ThemeManager.theme_changed.is_connected(_on_theme_changed):
                ThemeManager.theme_changed.connect(_on_theme_changed)
        preview.self_modulate = Color(1, 1, 1, 0)


func _on_theme_changed(_theme_name: String) -> void:
        preview.self_modulate = Color(1, 1, 1, 0)


func _show_fatal(message: String) -> void:
        var panel := PanelContainer.new()
        panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
        var margin := MarginContainer.new()
        margin.add_theme_constant_override("margin_left", 24)
        margin.add_theme_constant_override("margin_top", 20)
        margin.add_theme_constant_override("margin_right", 24)
        margin.add_theme_constant_override("margin_bottom", 20)
        panel.add_child(margin)
        var box := VBoxContainer.new()
        box.add_theme_constant_override("separation", 12)
        margin.add_child(box)
        var label := Label.new()
        label.text = message
        label.custom_minimum_size = Vector2(360, 0)
        label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        box.add_child(label)
        var back := Button.new()
        back.text = "Back to Menu"
        back.pressed.connect(_goto_menu)
        box.add_child(back)
        add_child(panel)
        _on_status_text("Duel unavailable")


# ============================================================
# EVENT TIMELINE (the paced playback - the duel FLOWS)
# ============================================================

## Every parsed event batch lands here (state already applied by the
## driver). The events are PLAYED BACK in order with small holds so
## the duel reads like a duel; the prompt UI waits for the drain.
func _on_events_batch(events: Array) -> void:
        _event_queue.append_array(events.duplicate())


func _process(delta: float) -> void:
        if _event_hold > 0.0:
                _event_hold -= delta
                if _event_hold > 0.0:
                        return
        if not _event_queue.is_empty():
                _timeline_active = true
                var e: Dictionary = _event_queue.pop_front()
                _play_event(e)
                _event_hold = _event_delay(e)
                return
        if _timeline_active:
                # the queue drained AND the last event's hold elapsed
                _finish_timeline()


## Plays one parsed engine event: view animations, banners, reveals.
func _play_event(e: Dictionary) -> void:
        if view == null or driver == null:
                return
        match int(e["id"]):
                C.MSG_NEW_TURN:
                        var p := int(e["player"])
                        if duel_mode == C.MODE_SELF:
                                view.set_perspective(p)
                                banners.show_turn("%s'S TURN" % _side_name(p).to_upper())
                        elif p == driver.local_player:
                                banners.show_turn("YOUR TURN")
                        else:
                                banners.show_turn("%s'S TURN" % opponent_nickname.to_upper())
                        _refresh_hud_static()
                C.MSG_NEW_PHASE:
                        banners.show_phase(C.PHASE_NAMES.get(int(e["phase"]), "..."))
                        _refresh_hud_static()
                        _update_phase_bar()
                C.MSG_DRAW:
                        view.animate_draw(e)
                C.MSG_MOVE:
                        view.animate_move(e)
                        if int(e["reason"]) & C.REASON_DESTROY:
                                view.play_vfx(&"destroy", _view_at_loc(e["from"]))
                        _announce_move_reason(e)
                C.MSG_POS_CHANGE, C.MSG_SET:
                        view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
                C.MSG_SUMMONING:
                        view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
                        view.show_reveal(int(e["code"]), &"summon")
                        view.play_vfx(&"summon", _view_at(e))
                        _play_video(int(e["code"]), &"summon")
                C.MSG_SPSUMMONING:
                        view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
                        view.show_reveal(int(e["code"]), &"summon")
                        view.play_vfx(&"summon", _view_at(e))
                        _play_video(int(e["code"]), &"summon")
                C.MSG_FLIPSUMMONING:
                        view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
                        view.show_reveal(int(e["code"]), &"flip")
                        view.play_vfx(&"summon", _view_at(e))
                        _play_video(int(e["code"]), &"summon")
                C.MSG_CHAINING:
                        view.show_reveal(int(e["code"]), &"activate")
                        view.play_vfx(&"activate", _view_at_loc(e["handler"]))
                C.MSG_CHAIN_NEGATED:
                        if not driver.state.chain.is_empty():
                                var link: Dictionary = driver.state.chain[mini(int(e["chain_count"]) - 1, driver.state.chain.size() - 1)]
                                view.play_vfx(&"negate", _view_at_loc(link["handler"]))
                C.MSG_ATTACK:
                        view.play_attack(e["attacker"], e["target"])
                        var atk_card := driver.state.get_card(int(e["attacker"]["con"]), int(e["attacker"]["loc"]), int(e["attacker"]["seq"]))
                        if atk_card != null:
                                _play_video(atk_card.code, &"attack")
                C.MSG_BATTLE:
                        view.play_battle_result(int(e["bd"]), int(e["bd2"]), e["attacker"], e["target"])
                C.MSG_DAMAGE, C.MSG_RECOVER, C.MSG_PAY_LPCOST, C.MSG_LPUPDATE:
                        _animate_lp()
                C.MSG_SHUFFLE_DECK:
                        view.play_shuffle_wiggle(int(e["player"]))
                        if int(e["player"]) == driver.local_player:
                                _on_status_text("Your deck was shuffled")
                C.MSG_SHUFFLE_HAND, C.MSG_SHUFFLE_EXTRA, C.MSG_SWAP_GRAVE_DECK, \
                C.MSG_TAG_SWAP, C.MSG_REMOVE_CARDS:
                        view.sync_from_events([e])
                        if int(e["id"]) == C.MSG_TAG_SWAP:
                                _on_tag_swap(int(e["player"]))
                _:
                        pass


## A card moved to a public pile: say WHY on the status line - every
## case gets a message (hand limit, fusion material, tribute, battle,
## cost, effect, game rules ...) straight from the engine's REASON bits.
func _announce_move_reason(e: Dictionary) -> void:
        var to: Dictionary = e["to"]
        var loc := int(to.get("loc", 0)) & ~C.LOCATION_OVERLAY
        if loc != C.LOCATION_GRAVE and loc != C.LOCATION_REMOVED:
                return
        var card_name := _card_name(int(e.get("code", 0)))
        var pile := "graveyard" if loc == C.LOCATION_GRAVE else "banished zone"
        var whose := _side_name(int(to.get("con", 0)))
        _on_status_text("%s was sent to %s's %s - %s" % [
                card_name, whose, pile, C.reason_text(int(e.get("reason", 0))),
        ])


## How long the timeline holds after one event (seconds) - the pacing
## of the duel flow.
func _event_delay(e: Dictionary) -> float:
        match int(e["id"]):
                C.MSG_NEW_TURN: return 1.0
                C.MSG_NEW_PHASE: return 0.65
                C.MSG_DRAW:
                        return 0.28 + 0.12 * ((e["cards"] as Array).size() - 1)
                C.MSG_MOVE: return 0.3
                C.MSG_SUMMONING, C.MSG_SPSUMMONING, C.MSG_FLIPSUMMONING: return 0.45
                C.MSG_CHAINING: return 0.4
                C.MSG_ATTACK: return 0.45
                C.MSG_BATTLE: return 0.4
                C.MSG_SHUFFLE_DECK: return 0.35
                C.MSG_DAMAGE, C.MSG_RECOVER, C.MSG_PAY_LPCOST, C.MSG_LPUPDATE: return 0.2
                _: return 0.04


## The queue drained: catch the board up, then present whatever was
## waiting for the playback (prompt UI / duel result).
func _finish_timeline() -> void:
        _timeline_active = false
        if view != null and is_instance_valid(view):
                view.sync_from_events([])
        _refresh_hud_static()
        _update_phase_bar()
        if not _pending_result.is_empty():
                var result := _pending_result
                _pending_result = {}
                _show_result(result)
        elif not _pending_prompt.is_empty():
                var prompt := _pending_prompt
                _pending_prompt = {}
                _present_prompt(prompt)


func _on_board_tag(tag: String, data) -> void:
        if tag in ["NEW_TURN", "NEW_PHASE"]:
                _refresh_hud_static()
                _update_phase_bar()


func _view_at(e: Dictionary) -> DuelCardView:
        return _view_at_loc(e)


func _view_at_loc(loc: Dictionary) -> DuelCardView:
        if view == null or driver == null:
                return null
        var card := driver.state.get_card(int(loc["con"]), int(loc["loc"]) & ~C.LOCATION_OVERLAY, int(loc["seq"]))
        if card == null:
                return null
        return view.view_of_card(card)


func _play_video(code: int, kind: StringName) -> void:
        if videos != null and videos.has_video(code, kind):
                videos.play(code, kind)


# ============================================================
# PROMPTS (presented once the timeline drained)
# ============================================================

## Outside-click popup closing: ANY press that does not land on an open
## popup closes it (context menu, action panel, pile viewer). Runs in
## _input - BEFORE the GUI / 3D physics picking - so the same click that
## closes a popup still reaches the card under the cursor (opening the
## next menu), exactly like the classic duel field.
func _input(event: InputEvent) -> void:
        if not (event is InputEventMouseButton and event.pressed):
                return
        var pos: Vector2 = (event as InputEventMouseButton).position
        if context_menu != null and context_menu.is_open() \
                        and not _click_in_control(context_menu, pos):
                context_menu._close()
        if action_panel != null and action_panel.is_open() \
                        and not _click_in_control(action_panel, pos):
                action_panel.close()
        if pile_viewer != null and is_instance_valid(pile_viewer) and pile_viewer.is_open() \
                        and not _click_in_control(pile_viewer, pos):
                pile_viewer.close_viewer()


## True when the window-space press position lands inside the control.
func _click_in_control(control: Control, window_pos: Vector2) -> bool:
        var rect := control.get_global_rect()
        return window_pos.x >= rect.position.x and window_pos.y >= rect.position.y \
                        and window_pos.x <= rect.end.x and window_pos.y <= rect.end.y


func _on_prompt_ready(prompt: Dictionary) -> void:
        _idle_prompt = {}
        _battle_prompt = {}
        _pick_prompt = {}
        _place_prompt = {}
        _pick_indices = []
        _place_picks = []
        if view != null:
                view.clear_selection()
        # track auto-answers per prompt instance: a NEW prompt resets the
        # counter; a retried prompt escalates (see _auto_fallback_prompt)
        if not bool(prompt.get("retry", false)):
                _auto_answered_count = {}
                _auto_answered_id = -1
        if prompt.get("retry", false):
                _on_status_text("That was not a valid choice - try again")
        # hold the UI until the played-back events drained
        _pending_prompt = prompt
        if not _timeline_active and _event_queue.is_empty() and _event_hold <= 0.0:
                var p := _pending_prompt
                _pending_prompt = {}
                _present_prompt(p)


        # SELF MODE temporary role: while an OPPONENT-side prompt is open (a
        # quick effect outside their turn), the view swings to that side so
        # its cards are visible - until they finish answering, then the view
        # swings back to the turn player (see _clear_prompt_ui)
        if duel_mode == C.MODE_SELF and view != null and driver != null \
                        and driver.state != null:
                var responder := int(prompt.get("player", 0))
                var turn_player := driver.state.turn_player
                if responder != turn_player and view.perspective != responder:
                        view.set_perspective(responder)
                        _on_status_text("%s may respond - showing their side" % _side_name(responder))
                elif responder == turn_player and view.perspective != turn_player:
                        view.set_perspective(turn_player)


func _present_prompt(prompt: Dictionary) -> void:
        match int(prompt["id"]):
                C.MSG_SELECT_IDLECMD:
                        _idle_prompt = prompt
                        prompt_panel.hide_panel()
                        _update_phase_bar()
                        var lead := _prompt_side_label(prompt)
                        _on_status_text(lead + " - click a card for actions. "
                                        + "The phase buttons sit between the fields (B / M / E keys).")
                C.MSG_SELECT_BATTLECMD:
                        _battle_prompt = prompt
                        prompt_panel.hide_panel()
                        _update_phase_bar()
                        var lead_b := _prompt_side_label(prompt)
                        _on_status_text(lead_b + " - click your monster to attack. "
                                        + "E ends the turn.")
                C.MSG_SELECT_YESNO:
                        prompt_panel.show_yes_no("Yes or No?")
                C.MSG_SELECT_EFFECTYN:
                        var code := int(prompt.get("code", 0))
                        prompt_panel.show_yes_no("Use the effect of %s?" % _card_name(code))
                C.MSG_SELECT_OPTION:
                        var opts: Array = prompt["options"]
                        var buttons := []
                        for i in opts.size():
                                buttons.append({"label": "Option %d" % (i + 1), "pressed_index": i})
                        prompt_panel.show_buttons("Select an option:", buttons,
                                        "Effect descriptions arrive with the card string tables (later round)")
                C.MSG_SELECT_CHAIN:
                        _show_chain_prompt(prompt)
                C.MSG_SELECT_CARD:
                        _pick_prompt = prompt
                        if view != null:
                                view.set_selectable_cards(prompt["cards"])
                        _update_pick_panel()
                C.MSG_SELECT_PLACE, C.MSG_SELECT_DISFIELD:
                        _place_prompt = prompt
                        if view != null:
                                # the disabled-flag bitmask is built from the ASKED
                                # player's perspective - self mode must pass that player
                                view.set_zone_selection(int(prompt["flag"]), int(prompt["count"]), int(prompt["player"]))
                        var count := int(prompt["count"])
                        prompt_panel.show_pick_status("Pick %s zone(s)" % (count if count > 1 else "a"),
                                        0, count, false, "Click a highlighted zone - Esc tries to cancel")
                C.MSG_SELECT_POSITION:
                        _show_position_prompt(prompt)
                _:
                        _auto_fallback_prompt(prompt)


## Short side labels for the response popup's location badges (whose
## hand / field the activatable card is on).
func _chain_side_names() -> Dictionary:
        if duel_mode == C.MODE_SELF:
                return {0: "A's", 1: "B's"}
        return {0: "Your", 1: "Opponent's"}


## Lead-in for the status line: whose main/battle phase it is.
func _prompt_side_label(prompt: Dictionary) -> String:
        if duel_mode == C.MODE_SELF:
                return "%s's turn" % _side_name(int(prompt.get("player", 0)))
        return "Your main phase" if int(prompt.get("id", 0)) == C.MSG_SELECT_IDLECMD \
                        else "Battle phase"


func _show_chain_prompt(prompt: Dictionary) -> void:
        # the centered response popup: one thumbnail per activatable card
        # with a location badge at the bottom, plus Pass. The title names
        # the RESPONDING side (self mode: both sides are the user's - the
        # window belongs to the side the engine asked, which is not
        # always the turn player; trigger effects of that side are legal
        # here even when they are not quick effects)
        var chains: Array = prompt["chains"]
        var side_names := _chain_side_names()
        var responder := int(prompt.get("player", 0))
        var who := _side_name(responder)
        var title := "%s may respond" % who if duel_mode == C.MODE_SELF \
                        else "A card can be activated in response"
        if bool(prompt.get("forced", false)):
                title = "%s - the activation is forced" % who
        response_popup.open_chains(chains, bool(prompt.get("forced", false)), side_names, title)


func _show_position_prompt(prompt: Dictionary) -> void:
        var buttons: Array = []
        var positions := int(prompt["positions"])
        if positions & C.POS_FACEUP_ATTACK:
                buttons.append({"label": "Face-up Attack", "pressed_index": C.POS_FACEUP_ATTACK})
        if positions & C.POS_FACEUP_DEFENSE:
                buttons.append({"label": "Face-up Defense", "pressed_index": C.POS_FACEUP_DEFENSE})
        if positions & C.POS_FACEDOWN_ATTACK:
                buttons.append({"label": "Set (Attack)", "pressed_index": C.POS_FACEDOWN_ATTACK})
        if positions & C.POS_FACEDOWN_DEFENSE:
                buttons.append({"label": "Set (Defense)", "pressed_index": C.POS_FACEDOWN_DEFENSE})
        prompt_panel.show_buttons("Choose the position of %s:" % _card_name(int(prompt["code"])), buttons)


## Advanced selects without dedicated UI yet: auto-answered so the
## duel keeps flowing (documented in docs/duels.md). The responses
## use the core's real wire formats - a malformed byte here would
## make the core reply MSG_RETRY and loop the engine. A RETRIED
## auto-answered prompt escalates: cancel once, then stop the duel
## cleanly (never re-send the same rejected answer - that freezes).
func _auto_fallback_prompt(prompt: Dictionary) -> void:
        var pid := int(prompt["id"])
        if _auto_answered_id != pid:
                _auto_answered_id = pid
                _auto_answered_count = {}
        var tries := int(_auto_answered_count.get(pid, 0))
        if bool(prompt.get("retry", false)) and tries > 0:
                # the previous auto answer was rejected: try to CANCEL the
                # select; if that is not allowed either, stop the duel with
                # a visible message instead of freezing the game
                if tries == 1:
                        _auto_answered_count[pid] = tries + 1
                        driver.respond_i32(-1)
                        _on_status_text("An automatic choice was invalid - the select was cancelled")
                        return
                push_error("[duel] auto-fallback answer rejected twice - stopping the duel")
                _on_status_text("The duel hit an invalid automatic choice and was stopped")
                driver.shutdown()
                _show_fatal("The duel was stopped: an automatic choice for a select prompt "
                                + "was rejected by the engine twice (prompt %d)." % pid)
                return
        _auto_answered_count[pid] = tries + 1
        match pid:
                C.MSG_SELECT_TRIBUTE:
                        var n := mini(int(prompt["min"]), (prompt["cards"] as Array).size())
                        var indices: Array[int] = []
                        for i in n:
                                indices.append(i)
                        driver.respond_card_indices(indices)
                        _on_status_text("Tributes were chosen automatically")
                C.MSG_SELECT_SUM:
                        # pick optional cards whose sum_params (with the
                        # must-select cards) can hit the target acc - the
                        # core verifies an exact multi-choice sum
                        var solved := _solve_select_sum(prompt)
                        if not solved.is_empty():
                                driver.respond_sum(solved)
                                _on_status_text("Synchro/XYZ material was auto-picked (simple mode)")
                        else:
                                # no exact combination found: send min picks
                                # ONCE (the retry path escalates on rejection)
                                var sum_n := mini(int(prompt["min"]), (prompt["cards"] as Array).size())
                                var sum_indices: Array[int] = []
                                for i in sum_n:
                                        sum_indices.append(i)
                                driver.respond_sum(sum_indices)
                                _on_status_text("Synchro/XYZ material was auto-picked (simple mode)")
                C.MSG_SELECT_COUNTER:
                        var counts: Array[int] = []
                        var total := int(prompt["count"])
                        var cards: Array = prompt["cards"]
                        for i in cards.size():
                                var take := mini(total, int(cards[i].get("count", 0)))
                                counts.append(take)
                                total -= take
                        driver.respond_counters(counts)
                        _on_status_text("Counters were distributed automatically")
                C.MSG_SORT_CHAIN, C.MSG_SORT_CARD:
                        driver.respond_i32(-1)
                C.MSG_SELECT_UNSELECT_CARD:
                        # one card per round: [i32 1][i32 index]; -1 finishes
                        # or cancels when that is allowed
                        if bool(prompt.get("finishable", false)):
                                driver.respond_i32(-1)
                        else:
                                driver.respond_bytes(DuelMessages.resp_unselect_card(0))
                        _on_status_text("An unselect prompt was auto-answered")
                C.MSG_ANNOUNCE_RACE:
                        var available := int(prompt["available"])
                        var bit := 0
                        while bit < 64 and (available & (1 << bit)) == 0:
                                bit += 1
                        driver.respond_bytes(DuelMessages.resp_i64(1 << bit if bit < 64 else 1))
                        _on_status_text("A race was announced automatically")
                C.MSG_ANNOUNCE_ATTRIB:
                        var available_a := int(prompt["available"])
                        var bit_a := 0
                        while bit_a < 32 and (available_a & (1 << bit_a)) == 0:
                                bit_a += 1
                        driver.respond_bytes(DuelMessages.resp_i32(1 << bit_a if bit_a < 32 else 1))
                        _on_status_text("An attribute was announced automatically")
                C.MSG_ANNOUNCE_CARD, C.MSG_ANNOUNCE_NUMBER:
                        # the core reads the answer as ONE int32 card code /
                        # number
                        var options: Array = prompt["options"]
                        driver.respond_i32(int(options[0]) if not options.is_empty() else 0)
                        _on_status_text("A declaration was made automatically")
                _:
                        driver.respond_i32(-1)


## Solves a SELECT_SUM prompt the way the core validates it: every card
## (must-select + picked optional) contributes param&0xFFFF or
## param>>16, the running sum must stay positive and the LAST card
## must land exactly on acc (see select_sum_check1 in ygopro-core).
## Returns the picked OPTIONAL indices, [] when no combination works.
func _solve_select_sum(prompt: Dictionary) -> Array[int]:
        # the FULL combination solver (must-selects + every optional
        # subset with its o1/o2 words, exact-sum or K-greater) lives in
        # DuelMessages.solve_sum - a "first k cards" guess fails the
        # core's sum check and escalates into a cancel/stop
        var solved: Array = DuelMessages.solve_sum(prompt)
        var out: Array[int] = []
        for i in solved:
                out.append(int(i))
        return out


## Memoized select_sum_check1 equivalent: can the param list from
## from_i on consume exactly `remaining`?
func _select_sum_feasible(params: Array[int], from_i: int, remaining: int, cache: Dictionary) -> bool:
        var key := (from_i << 20) | (remaining & 0xFFFFF)
        if cache.has(key):
                return bool(cache[key])
        var ok := false
        if remaining != 0 and from_i < params.size():
                var p := int(params[from_i])
                var o1 := p & 0xFFFF
                var o2 := p >> 16
                if from_i == params.size() - 1:
                        ok = remaining == o1 or remaining == o2
                else:
                        if remaining > o1 and _select_sum_feasible(params, from_i + 1, remaining - o1, cache):
                                ok = true
                        elif o2 > 0 and remaining > o2 and _select_sum_feasible(params, from_i + 1, remaining - o2, cache):
                                ok = true
        cache[key] = ok
        return ok


# ---- prompt panel answers ----

func _on_prompt_option(index: int) -> void:
        driver.respond_i32(index)
        _clear_prompt_ui()


## The response popup picked an activatable card (index) or Pass (-1).
func _on_response_popup_pick(index: int) -> void:
        driver.respond_i32(index)
        _clear_prompt_ui()


func _on_prompt_yes_no(yes: bool) -> void:
        driver.respond_i32(1 if yes else 0)
        _clear_prompt_ui()


func _on_prompt_cancel() -> void:
        # -1 is the core's real "cancel the select" answer (accepted
        # whenever the select is cancelable or min == 0)
        driver.respond_i32(-1)
        _clear_prompt_ui()


func _on_prompt_confirm() -> void:
        if not _pick_prompt.is_empty():
                driver.respond_card_indices(_pick_indices)
        elif not _place_prompt.is_empty():
                driver.respond_places(_place_picks)
        _clear_prompt_ui()


func _clear_prompt_ui() -> void:
        _idle_prompt = {}
        _battle_prompt = {}
        _pick_prompt = {}
        _place_prompt = {}
        _pick_indices = []
        _place_picks = []
        prompt_panel.hide_panel()
        if response_popup != null and is_instance_valid(response_popup) \
                        and response_popup.is_open():
                response_popup._close()
        if view != null:
                view.clear_selection()
        _update_phase_bar()
        # self mode: the temporary responder role ends - swing back to
        # the turn player's side
        if duel_mode == C.MODE_SELF and view != null and driver != null \
                        and driver.state != null \
                        and view.perspective != driver.state.turn_player:
                view.set_perspective(driver.state.turn_player)


func _update_pick_panel() -> void:
        if _pick_prompt.is_empty():
                return
        var note := "Click highlighted cards; click again to unselect"
        if int(_pick_prompt["min"]) == 0 and int(_pick_prompt["max"]) == 1:
                note = "Click a target - Confirm without picking = direct attack"
        prompt_panel.show_pick_status(
                        "Select cards",
                        _pick_indices.size(),
                        int(_pick_prompt["min"]),
                        bool(_pick_prompt["cancelable"]),
                        note
        )


# ============================================================
# DUEL MODE HELPERS
# ============================================================

## Short name of one side (team) for turn lines and status texts.
func _side_name(p: int) -> String:
        if duel_mode == C.MODE_TAG:
                if p == driver.local_player:
                        return "Your team (%s)" % ("you" \
                                        if driver.state.active_duelist[p] == 0 else partner_nickname)
                return "Opponent team (%s)" % ("A" \
                                if driver.state.active_duelist[p] == 0 else "B")
        return local_nickname if p == 0 else opponent_nickname


## HUD plate label for one side (team).
func _plate_name(p: int) -> String:
        if duel_mode == C.MODE_TAG:
                if p == driver.local_player:
                        return "%s & %s" % [local_nickname, partner_nickname]
                return "Opponents A & B"
        return local_nickname if p == 0 else opponent_nickname


## TAG: the team's duelists just swapped decks (MSG_TAG_SWAP).
func _on_tag_swap(p: int) -> void:
        if duel_mode != C.MODE_TAG:
                return
        _refresh_hud_static()
        if p == driver.local_player:
                _on_status_text("Tag swap - %s takes over for your team" % partner_nickname)
        else:
                _on_status_text("Tag swap - the opposing team switched duelists")


# ============================================================
# VIEW -> SCENE (hover, clicks, picks)
# ============================================================

func _on_card_hovered(card: DuelCardView, on: bool) -> void:
        if card == null or not on:
                return
        # hidden cards are never peeked at (only the top card of public
        # piles and visible hand / board cards preview)
        if not card.preview_ok:
                return
        _show_in_preview(card.code)


func _show_in_preview(code: int) -> void:
        var data := CardDatabase.get_card(code)
        if data.is_empty():
                data = {"id": code, "name": "Card %d" % code, "desc": "", "type": 0,
                                "attribute": 0, "race": 0, "level": 0, "atk": 0, "def": 0}
        preview.update_preview(data)


func _on_card_clicked(card: DuelCardView) -> void:
        # card picking mode takes precedence
        if not _pick_prompt.is_empty():
                _on_selection_picked(card)
                return
        # pile top card: same menu as the pile tile
        if card.loc in [C.LOCATION_DECK, C.LOCATION_GRAVE, C.LOCATION_REMOVED, C.LOCATION_EXTRA]:
                var pos := view.world_to_pane(card, viewport_pane.size)
                _open_pile_menu(card.con, card.loc, pos)
                return
        if action_panel.is_open():
                action_panel.close()
        # no engine actions and not visible: nothing to do
        var actions := _build_card_actions(card)
        if actions.is_empty():
                return
        var screen := view.world_to_pane(card, viewport_pane.size)
        # a HAND card's contextual box needs NO card preview/thumbnail -
        # the hand is right there; only the action icons open
        action_panel.open(card, actions, card.preview_ok, screen,
                        card.loc != C.LOCATION_HAND)


func _on_selection_picked(card: DuelCardView) -> void:
        if _pick_prompt.is_empty() or view == null:
                return
        var cards: Array = _pick_prompt["cards"]
        var idx := _find_card_ref_index(cards, card.con, card.loc, card.seq)
        if idx == -1:
                return
        var max_n := int(_pick_prompt["max"])
        if idx in _pick_indices:
                _pick_indices.erase(idx)
        else:
                if _pick_indices.size() >= max_n:
                        return
                _pick_indices.append(idx)
        _update_pick_panel()
        if _pick_indices.size() == max_n and max_n == int(_pick_prompt["min"]):
                _on_prompt_confirm()


func _on_zone_clicked(zone: Dictionary) -> void:
        if _place_prompt.is_empty() or view == null:
                # not picking a zone: piles get a context menu
                if zone["loc"] in [C.LOCATION_DECK, C.LOCATION_GRAVE, C.LOCATION_REMOVED, C.LOCATION_EXTRA]:
                        var pos := view.pile_pane_point(int(zone["con"]), int(zone["loc"]), viewport_pane.size)
                        _open_pile_menu(int(zone["con"]), int(zone["loc"]), pos)
                return
        if not view.zone_pickable(int(zone["con"]), int(zone["loc"]), int(zone["seq"])):
                return
        var count := int(_place_prompt["count"])
        _place_picks.append({"con": int(zone["con"]), "loc": int(zone["loc"]), "seq": int(zone["seq"])})
        if _place_picks.size() >= count:
                driver.respond_places(_place_picks)
                _clear_prompt_ui()
        else:
                prompt_panel.show_pick_status("Pick %s zone(s)" % count, _place_picks.size(), count, false)


## A (downscaled) 3D card art finished loading - land it on the meshes.
func _on_small_thumbnail_loaded(code: int, texture: Texture2D) -> void:
        if view != null:
                view.on_small_thumbnail_loaded(code, texture)


# ============================================================
# CARD ACTION PANEL (hover_on style) + PILE MENUS
# ============================================================

## Available commands for a clicked card, derived from the LIVE prompt
## straight out of the driver (never a stale copy - the engine is the
## single source of what is allowed right now). Includes the FULL idle
## command set: summon, special summon (extra deck), set monster, set
## spell/trap, reposition, activate - plus attack in battle phase.
## "View" only for cards you may actually see.
func _build_card_actions(card: DuelCardView) -> Array:
        var actions: Array = []
        var prompt := driver.get_pending_prompt() if driver != null else {}
        if prompt.is_empty() and not _idle_prompt.is_empty():
                prompt = _idle_prompt
        elif prompt.is_empty() and not _battle_prompt.is_empty():
                prompt = _battle_prompt
        var pid := int(prompt.get("id", -1))
        if pid == C.MSG_SELECT_IDLECMD:
                actions.append_array(_actions_from_list("summon", "Normal Summon",
                                "summon", "Normal Summon", prompt.get("summonable", []), card))
                actions.append_array(_actions_from_list("spsummon", "Special Summon",
                                "spsummon", "Special Summon", prompt.get("spsummonable", []), card))
                actions.append_array(_actions_from_list("mset", "Set monster",
                                "defset", "Set monster (face-down Defense)", prompt.get("msetable", []), card))
                actions.append_array(_actions_from_list("sset", "Set card",
                                "set", "Set spell / trap", prompt.get("ssetable", []), card))
                actions.append_array(_actions_from_list("repos", "Change position",
                                "defset", "Change position", prompt.get("repositionable", []), card))
                actions.append_array(_actions_from_list("activate", "Activate",
                                "activate", "Activate effect", prompt.get("chains", []), card))
        elif pid == C.MSG_SELECT_BATTLECMD:
                actions.append_array(_actions_from_list("attack", "Attack",
                                "attack", "Attack", prompt.get("attackable", []), card))
                actions.append_array(_actions_from_list("activate_battle", "Activate",
                                "activate", "Activate effect", prompt.get("chains", []), card))
        if card.preview_ok:
                actions.append({"id": "view", "label": "View", "icon": "view",
                                "tooltip": "View card"})
        return actions


func _actions_from_list(action_id: String, label: String, icon: String,
                tooltip: String, refs: Array, card: DuelCardView) -> Array:
        var out: Array = []
        for i in refs.size():
                var ref: Dictionary = refs[i]
                if int(ref["con"]) == card.con and int(ref["loc"]) == card.loc and int(ref["seq"]) == card.seq:
                        out.append({
                                        "id": "%s:%d" % [action_id, i],
                                        "label": label,
                                        "icon": icon,
                                        "icon_hover": "%s_hover" % icon,
                                        "icon_pressed": "%s_pressed" % icon,
                                        "tooltip": tooltip,
                        })
                        break  # one icon per action kind (first entry)
        return out


## Index of the {con, loc, seq} card reference inside a parsed select
## list, -1 when the clicked card is not part of that list.
func _find_card_ref_index(refs: Array, con: int, loc: int, seq: int) -> int:
        for i in refs.size():
                var ref: Dictionary = refs[i]
                if int(ref.get("con", -1)) == con and int(ref.get("loc", -1)) == loc \
                                and int(ref.get("seq", -1)) == seq:
                        return i
        return -1


## Pile context: NOT a card list - "View ..." (plus "Shuffle Deck" for
## your own deck while your Main Phase allows it), then the popup shows
## the horizontal card scroll.
func _open_pile_menu(con: int, loc: int, pos: Vector2) -> void:
        if driver == null:
                return
        var pile_name: String = {
                        C.LOCATION_DECK: "Deck", C.LOCATION_GRAVE: "Graveyard",
                        C.LOCATION_REMOVED: "Banished", C.LOCATION_EXTRA: "Extra deck",
        }.get(loc, "Pile")
        var count: int = (driver.state.zones[con][loc] as Array).size()
        var side := opponent_nickname if con == 1 else local_nickname
        # NO manual shuffle: decks are shuffled by the CLIENT before the
        # duel feeds them (the mirror knows the true order); nobody
        # shuffles decks or hands mid-duel (owner rule)
        var entries: Array = []
        entries.append({"id": "view_pile", "label": "View %s (%d)" % [pile_name, count]})
        context_menu.open({"con": con, "loc": loc}, entries, pos,
                        "%s - %s" % [pile_name, side])


func _on_context_action(action_id: String, card) -> void:
        if action_id == "view":
                if card is DuelCardView:
                        _show_in_preview((card as DuelCardView).code)
                return
        if action_id == "view_pile":
                _open_pile_viewer(int(card["con"]), int(card["loc"]))
                return
        var parts := action_id.split(":")
        if parts.size() != 2:
                return
        var kind := parts[0]
        var index := int(parts[1])
        match kind:
                "summon": driver.respond_command(0, index)
                "spsummon": driver.respond_command(1, index)
                "mset": driver.respond_command(3, index)
                "sset": driver.respond_command(4, index)
                "repos": driver.respond_command(2, index)
                "activate": driver.respond_command(5, index)
                "attack": driver.respond_command(1, index)
                "activate_battle": driver.respond_command(0, index)
        _clear_prompt_ui()


func _open_pile_viewer(con: int, loc: int) -> void:
        if driver == null:
                return
        var cards: Array = driver.state.zones[con][loc]
        # grave + banished are public; the deck is hidden even from its
        # owner; your own extra deck you know
        var show_faces := loc == C.LOCATION_GRAVE or loc == C.LOCATION_REMOVED \
                        or (loc == C.LOCATION_EXTRA and con == driver.local_player)
        var reasons := loc == C.LOCATION_GRAVE or loc == C.LOCATION_REMOVED
        var owner_name := opponent_nickname if con == 1 else local_nickname
        pile_viewer.open_pile(con, loc, cards, owner_name, show_faces, reasons)


func _on_pile_inspect(code: int) -> void:
        if code != 0:
                _show_in_preview(code)


## Card-art diagnostics from the view: most faces fell back to the
## cover = the images folder is missing / not configured. Say it once,
## with the fix (the deck editor's Settings dialog owns the folder).
func _on_art_status(missing: int, _loaded: int) -> void:
        var text := "Card art not found for %d cards (cover shown instead) - set your images folder in the editor's Settings (Images button)" % missing
        _on_status_text(text)


# ============================================================
# HUD STATE
# ============================================================

func _card_name(code: int) -> String:
        var data := CardDatabase.get_card(code)
        if data.is_empty():
                return "Card %d" % code
        return str(data.get("name", "Card %d" % code))


func _refresh_hud_static() -> void:
        if driver == null or driver.state == null:
                return
        var s := driver.state
        turn_label.text = "Turn %d - %s" % [int(s.turn_count / 2.0) + 1,
                        _side_name(s.turn_player)]
        phase_label.text = C.PHASE_NAMES.get(s.phase, "...")
        (name_labels[0] as Label).text = _plate_name(0)
        (name_labels[1] as Label).text = _plate_name(1)
        for p in 2:
                (lp_bars[p] as ProgressBar).max_value = maxf(1.0, float(driver.config.get("lp", 8000)))
                _animate_lp()
        # highlight whoever's turn it is (self mode: the active side the
        # camera just flipped to; tag: the whole active team)
        for p in 2:
                var label := name_labels[p] as Label
                label.modulate = Color(1.0, 0.88, 0.45, 1.0) if p == s.turn_player \
                                else Color(1, 1, 1, 0.6)


## Phase console state: the current phase lit, the engine-allowed
## transitions enabled - all on the 3D BILLBOARD BUTTONS now.
func _update_phase_bar() -> void:
        if driver == null or driver.state == null or view == null:
                return
        var s := driver.state
        var my_idle := not _idle_prompt.is_empty()
        var my_battle := not _battle_prompt.is_empty()
        view.set_phase_button_states(
                        _phase_group(s.phase),
                        my_idle and bool(_idle_prompt.get("to_bp", false)),
                        my_battle and bool(_battle_prompt.get("to_m2", false)),
                        (my_idle and bool(_idle_prompt.get("to_ep", false))) \
                                        or (my_battle and bool(_battle_prompt.get("to_ep", false))))


## Maps the core's fine-grained phase consts onto the bar's 6 groups.
func _phase_group(phase: int) -> int:
        match phase:
                C.PHASE_DRAW: return C.PHASE_DRAW
                C.PHASE_STANDBY: return C.PHASE_STANDBY
                C.PHASE_MAIN1: return C.PHASE_MAIN1
                C.PHASE_BATTLE_START, C.PHASE_BATTLE_STEP, C.PHASE_DAMAGE, \
                C.PHASE_DAMAGE_CAL, C.PHASE_BATTLE:
                        return C.PHASE_BATTLE
                C.PHASE_MAIN2: return C.PHASE_MAIN2
                C.PHASE_END: return C.PHASE_END
        return C.PHASE_MAIN1


func _animate_lp() -> void:
        if driver == null or driver.state == null:
                return
        for p in 2:
                var target: int = driver.state.lp[p]
                var bar := lp_bars[p] as ProgressBar
                var label := lp_labels[p] as Label
                var tween := bar.create_tween()
                tween.set_trans(Tween.TRANS_QUAD)
                tween.set_ease(Tween.EASE_OUT)
                var shown: float = float(_lp_shown[p])
                # the lambda is assigned first: trailing call arguments after
                # an inline multi-line lambda are a documented parser pitfall
                var display := func(v: float) -> void:
                        bar.value = v
                        label.text = "%d LP" % int(round(v))
                tween.tween_method(display, shown, float(target), 0.5)
                _lp_shown[p] = target


func _on_status_text(text: String) -> void:
        status_label.text = text


func _on_duel_finished(result: Dictionary) -> void:
        _clear_prompt_ui()
        # present once the played-back events drained
        _pending_result = result
        if not _timeline_active and _event_queue.is_empty() and _event_hold <= 0.0:
                var r := _pending_result
                _pending_result = {}
                _show_result(r)


func _show_result(result: Dictionary) -> void:
        var verdict := "It's a draw"
        match duel_mode:
                C.MODE_TAG:
                        if result["winner"] == driver.local_player:
                                verdict = "Your team won!"
                        elif result["winner"] == 1 - driver.local_player:
                                verdict = "Your team lost"
                C.MODE_SELF:
                        if int(result["winner"]) in [0, 1]:
                                verdict = "%s wins" % _side_name(int(result["winner"]))
                _:
                        if result["winner"] == driver.local_player:
                                verdict = "You won!"
                        elif result["winner"] == 1 - driver.local_player:
                                verdict = "You lost"
        result_label.text = "%s\n%s" % [verdict, C.WIN_REASONS.get(int(result["reason"]), "")]
        result_banner.visible = true


# ============================================================
# INPUT (keyboard focus + transitions, menus)
# ============================================================

func _unhandled_key_input(event: InputEvent) -> void:
        if view == null or not is_instance_valid(view):
                return
        if event is InputEventKey and event.pressed and not event.echo:
                match event.keycode:
                        KEY_TAB:
                                if event.shift_pressed:
                                        view.focus_previous()
                                else:
                                        view.focus_next()
                                accept_event()
                        KEY_ENTER, KEY_KP_ENTER:
                                view.trigger_focused()
                                accept_event()
                        KEY_LEFT:
                                view.focus_direction(Vector2(-1, 0))
                                accept_event()
                        KEY_RIGHT:
                                view.focus_direction(Vector2(1, 0))
                                accept_event()
                        KEY_UP:
                                view.focus_direction(Vector2(0, -1))
                                accept_event()
                        KEY_DOWN:
                                view.focus_direction(Vector2(0, 1))
                                accept_event()
                        KEY_ESCAPE:
                                if action_panel != null and action_panel.is_open():
                                        action_panel.close()
                                elif pile_viewer != null and pile_viewer.is_open():
                                        pile_viewer.close_viewer()
                                elif context_menu.is_open():
                                        context_menu._close()
                                elif videos != null and videos.is_playing():
                                        videos.stop()
                                elif not _pick_prompt.is_empty():
                                        # cancelable card picks answer -1; forced ones say so
                                        if bool(_pick_prompt.get("cancelable", false)):
                                                driver.respond_i32(-1)
                                                _clear_prompt_ui()
                                        else:
                                                _on_status_text("This selection cannot be cancelled")
                                elif not _place_prompt.is_empty():
                                        # zone picks: the core accepts -1 only when the
                                        # select is cancelable - otherwise it re-asks once
                                        driver.respond_i32(-1)
                                        _on_status_text("Trying to cancel the zone selection...")
                                accept_event()
                        KEY_B:
                                # phase shortcuts: B = to battle, M = to main 2,
                                # E = end turn (same rules as the phase bar)
                                if not _idle_prompt.is_empty() and bool(_idle_prompt.get("to_bp", false)):
                                        _on_phase_button(6)
                                        accept_event()
                        KEY_M:
                                if not _battle_prompt.is_empty() and bool(_battle_prompt.get("to_m2", false)):
                                        _on_phase_button(2)
                                        accept_event()
                        KEY_E:
                                if not _idle_prompt.is_empty() and bool(_idle_prompt.get("to_ep", false)):
                                        _on_phase_button(7)
                                        accept_event()
                                elif not _battle_prompt.is_empty() and bool(_battle_prompt.get("to_ep", false)):
                                        _on_phase_button(7)
                                        accept_event()


# ============================================================
# NAVIGATION
# ============================================================

func _on_menu_pressed() -> void:
        if driver != null:
                driver.shutdown()
        _goto_menu()


func _goto_menu() -> void:
        # keep the wallpaper layer alive across the scene switch (same
        # pattern as the Home menu)
        var layer := get_node_or_null("WallpaperLayer") as Control
        if layer != null and is_instance_valid(layer):
                layer.reparent(get_tree().root)
                get_tree().root.move_child(layer, 0)
        get_tree().change_scene_to_file(HOME_SCENE)
