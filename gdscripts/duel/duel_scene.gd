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
#   - the HUD: avatar plates + life point bars, turn / phase, the status
#     line (top) and the PHASE BUTTON BAR between the two players' fields
#     (always visible); ROUND 38: a DYNAMIC RICH TEXT line under each
#     life bar (value + the last colored change), the LP bar itself
#     snaps (no tween), and the win / lose / draw result panel is truly
#     CENTERED
#   - the hover_on-style CARD ACTION PANEL: ROUND 38 - the HAND cards'
#     box follows the HOVER (top-centered over the card, leaves with the
#     hover); field cards keep the click popup; faceup_icon.png left the
#     box (the flip_summon / face_up_def / def_set position icons)
#   - the EMBEDDED ANIMATION VIEW (ROUND 38): the standalone transparent
#     half-size viewport - the drawbridge SUMMON animation and the
#     SHOCKWAVE ECHO ACTIVATION (see duel_anim_view.gd); chain links
#     carry the chains.png icon badge with the link number + a settle
#     flash
#   - the monster POSITION prompt shows the card itself as thumbnails
#     (face-up attack / face-up defense rotated / set cover); the
#     activate-effect yes/no prompt shows the effect card's art
#   - REPLAY PLAYBACK (ROUND 38, EDOPRO-style): every duel auto-saves a
#     record (seed + flags + the fed deck lists + every response) at its
#     finish; the Home menu's Replays browser plays it back through this
#     scene with pause / 1x-2x-4x speed controls - all animations intact
#   - pile context menus (View / Shuffle) + the horizontal PILE VIEWER
#     popup with grave / banished reasons
#   - the prompt bar (TOP of the view - the bottom belongs to the hand),
#     the video cutscene player + the VFX triggers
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
## ROUND 44: THE ONE reusable duel popup (scenes/reusable_components/
## DuelPopup.tscn - duel_popup.gd). Every engine prompt UI runs through
## it: the question prompts (yes / no, options, position, the pick
## status) AND the card-list popups (select strip, chains list, pile
## activation, unselect). One instance = no popup can ever sit behind
## another popup; the old prompt bar + response popup pair duplicated
## the chrome and stacked (the round-44 "other popup behind it" report).
var popup: DuelPopup
var context_menu: DuelContextualMenu
var action_panel: DuelCardActionPanel
var pile_viewer: DuelPileViewer
var banners: DuelBannerVfx
var debug_panel: DuelDebugPanel
## ROUND 38: the EMBEDDED ANIMATION VIEW (the standalone transparent
## half-size viewport: the drawbridge summon / shockwave activate card
## animations - see duel_anim_view.gd)
var anim_view: DuelAnimView

# HUD
var hud: Control
var lp_bars := {}
var lp_labels := {}
## ROUND 38: the DYNAMIC RICH TEXT line under each life bar - the live
## LP value plus the last change (colored delta + why) in one line
var lp_rich: Array = []
var name_labels := {}
var turn_label: Label
var phase_label: Label
## ROUND 41/42: the thinking BUBBLE of each player plate - a small
## auto-hiding "I'm thinking" bubble with three animated dots that
## shows while the engine pauses awaiting THAT side's response
var _thinking_bubbles := {}
var _thinking_dots := {}
var _thinking_t := 0.0
## ROUND 41 (settings split): the duel-only settings panel
var settings_panel: DuelSettingsPanel
var status_label: Label
var result_banner: PanelContainer
var result_label: Label
## ROUND 32: the record save/discard prompt (the finish panel)
var result_save_edit: LineEdit
var record_status: Label
## ROUND 38: the save row (hidden during replay playback).
var result_save_row: HBoxContainer
var _record_discarded := false
var menu_button: Button
var local_nickname := "Player"
var opponent_nickname := "Practice Partner"
var partner_nickname := "Partner"
var duel_mode := "single"

# ---- ROUND 34: the per-side turn clock (the time-up finish state) ----
## Per-player think clock (seconds; 0 = off - set from the config's
## "time_limit"). The ACTIVE turn player's clock ticks while the duel
## runs; hitting zero ends the duel with reason 7 ("opponent timed
## out" from the winner's perspective).
var _time_limit := 0.0
var _time_left := [0.0, 0.0]
var timer_label: Label
var _ai_surrendered := false

# ---- ROUND 38: replay playback ----
## True while this duel is a REPLAY (the Home menu's Replays browser fed
## a record in): no prompts, no surrender / clocks - the recorded
## responses drive the engine, the timeline plays the animations.
var _replay_mode := false
## The replay path being played (for the HUD tag).
var _replay_path := ""
var _replay_paused := false
var _replay_speed := 1.0
var replay_speed_button: Button
var replay_pause_button: Button
var replay_label: Label

## ROUND 38: the last LP delta per side (colored rich text line).
var _lp_delta := [0, 0]
var _lp_delta_why := ["", ""]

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
var _debug_refresh_accum := 0.0
## ROUND 38: the hand's hover-toggled action box - the card whose box is
## open (the box closes when its hover ends, with a grace for moving
## the pointer INTO the box to click an action).
var _hover_action_card: DuelCardView = null
var _hover_close_gen := 0

## ROUND 44: the code of the card the player is currently ACTING with -
## set on the action-box / context-menu picks (summon / set / activate /
## attack ...) and on the engine's own SUMMONING / SET / CHAINING
## events. Every "selection card / zone to ..." prompt that follows
## carries this card's thumbnail beside its title (the user's "let card
## of that action or card that moves to zone its thumnail added in
## small size beside the title, so player doesnt forget or confused").
var _action_card_code := 0


# ============================================================
# SETUP
# ============================================================

func _ready() -> void:
		_apply_theme_panelling()
		_build_hud()
		_build_panels()
		# ROUND 41: the duel's own music context (files in
		# assets/audio/duel_music/ - see the duel settings panel)
		AudioManager.play_context("duel")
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
		# ROUND 34: attach BOTH recorders right away (they exist from the
		# driver's _init) - the console shows real state even when the
		# setup below fails, instead of rendering nothing
		if debug_panel != null:
				debug_panel.recorder = driver.debug
				debug_panel.history = driver.history

		_start_with(config)


func _start_with(config: Dictionary) -> void:
		# ROUND 38: REPLAY playback - the Home menu's Replays browser fed a
		# record; the duel rebuilds from it (same seed / decks / flags /
		# response stream) and plays through the normal timeline with
		# NO prompts, NO clocks, NO surrender
		if not config.is_empty() and not str(config.get("replay_path", "")).is_empty():
				_start_replay(str(config.get("replay_path", "")))
				return
		var err := driver.setup(config)
		if err != "":
				_show_fatal("Duel setup failed:\n%s" % err)
				return
		if not config.is_empty():
				local_nickname = str(config.get("nickname", "Player"))
		# ROUND 34: the per-side turn clock (0 = no time-up)
		_time_limit = maxf(0.0, float(int(config.get("time_limit", 0))))
		_time_left = [_time_limit, _time_limit]
		_ai_surrendered = false
		if timer_label != null:
				timer_label.text = ""
				timer_label.visible = _time_limit > 0.0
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
		_apply_duel_settings_to_view()

		# the debug console follows the driver's recorder from here on
		# (ROUND 34: attached already at driver creation - the success
		# path re-affirms it, harmless)
		if debug_panel != null:
				debug_panel.recorder = driver.debug
				debug_panel.history = driver.history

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


## ROUND 38: REPLAY PLAYBACK (EDOPRO-style): the record JSON rebuilds the
## duel exactly (seed / flags / the fed deck lists / the response
## stream) and the normal event timeline plays it - every draw, flight,
## banner and LP change animates as it happened. The engine pauses at
## each response point; _finish_timeline feeds the next recorded
## response (replay_step), so the pacing is readable and the PAUSE /
## SPEED controls work. No prompts open, no clocks tick, no surrender.
func _start_replay(path: String) -> void:
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
				_show_fatal("Replay could not be opened:\n%s" % path)
				return
		var rec_text := f.get_as_text()
		f.close()
		var rec: Variant = JSON.parse_string(rec_text)
		if rec == null or not (rec is Dictionary):
				_show_fatal("The replay file is not a valid record:\n%s" % path.get_file())
				return
		_replay_mode = true
		_replay_path = path
		_replay_paused = false
		_replay_speed = 1.0
		var err := driver.setup_replay(rec as Dictionary)
		if err != "":
				_show_fatal("Replay setup failed:\n%s" % err)
				return
		duel_mode = driver.mode
		local_nickname = "%s (replay)" % str((rec as Dictionary).get("nickname", "Player"))
		opponent_nickname = "Practice Partner"
		match duel_mode:
				C.MODE_TAG:
						opponent_nickname = "Opponent team"
				C.MODE_SELF:
						opponent_nickname = "Player B (replay)"
		view = DuelView3D.new(driver.state, driver.local_player)
		sub_viewport.add_child(view)
		_apply_duel_settings_to_view()
		if debug_panel != null:
				debug_panel.recorder = driver.debug
				debug_panel.history = driver.history
		# driver -> view / hud wiring (the timeline consumes the batches)
		driver.events_batch.connect(_on_events_batch)
		driver.duel_finished.connect(_on_duel_finished)
		driver.status_text.connect(_on_status_text)
		driver.board_tag.connect(_on_board_tag)
		# view -> scene wiring
		view.card_hovered.connect(_on_card_hovered)
		view.card_clicked.connect(_on_card_clicked)
		view.zone_clicked.connect(_on_zone_clicked)
		view.selection_picked.connect(_on_selection_picked)
		view.art_status.connect(_on_art_status)
		view.command_button_pressed.connect(_on_phase_button)
		if not CardThumbnailLoader.small_thumbnail_loaded.is_connected(_on_small_thumbnail_loaded):
				CardThumbnailLoader.small_thumbnail_loaded.connect(_on_small_thumbnail_loaded)
		_show_replay_controls()
		videos.scan()
		_on_status_text("Replay: %s" % path.get_file())
		_refresh_hud_static()
		driver.begin()


## ROUND 38: the replay HUD strip (center-bottom of the pane): the REPLAY
## tag, the pause / resume toggle and the speed cycle (1x / 2x / 4x).
func _show_replay_controls() -> void:
		var bar := HBoxContainer.new()
		bar.add_theme_constant_override("separation", 8)
		bar.anchor_left = 0.5
		bar.anchor_right = 0.5
		bar.anchor_top = 1.0
		bar.anchor_bottom = 1.0
		bar.alignment = BoxContainer.ALIGNMENT_CENTER
		bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		replay_label = Label.new()
		replay_label.text = "REPLAY"
		replay_label.add_theme_font_size_override("font_size", 12)
		replay_label.modulate = Color(1.0, 0.82, 0.35, 0.95)
		bar.add_child(replay_label)
		replay_pause_button = Button.new()
		replay_pause_button.text = "Pause"
		replay_pause_button.pressed.connect(func() -> void:
				_replay_paused = not _replay_paused
				replay_pause_button.text = "Resume" if _replay_paused else "Pause"
		)
		bar.add_child(replay_pause_button)
		replay_speed_button = Button.new()
		replay_speed_button.text = "Speed 1x"
		replay_speed_button.pressed.connect(func() -> void:
				_replay_speed = 2.0 if _replay_speed == 1.0 else (4.0 if _replay_speed == 2.0 else 1.0)
				replay_speed_button.text = "Speed %dx" % int(_replay_speed)
		)
		bar.add_child(replay_speed_button)
		# center the strip horizontally + sit it just above the pane's
		# bottom edge (the HBox sizes from its children)
		var ms := bar.get_combined_minimum_size()
		bar.offset_left = -ms.x * 0.5
		bar.offset_right = ms.x * 0.5
		bar.offset_top = -ms.y - 10.0
		bar.offset_bottom = -10.0
		hud.add_child(bar)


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
		# ROUND 34: the turn clock ("You 3:45 - Opp 4:12", the active side
		# bright, low clocks red) - visible only when a time limit is set
		timer_label = Label.new()
		timer_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		timer_label.add_theme_font_size_override("font_size", 12)
		timer_label.modulate = Color(1, 1, 1, 0.55)
		timer_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		timer_label.text = ""
		center.add_child(timer_label)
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

		# ROUND 32/34: SURRENDER button (top-right, left of Debug) - ends
		# the duel with the surrender finish state (the finish panel then
		# offers the record save/discard, like EDOPro). In SELF mode the
		# side whose TURN it is surrenders (playing both sides, whoever
		# is acting gives up); in practice mode it is the local player.
		var surrender_button := Button.new()
		surrender_button.text = "Surrender"
		surrender_button.tooltip_text = "Give up this duel - self mode: the side whose turn it is surrenders"
		surrender_button.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
		surrender_button.offset_left = -252.0
		surrender_button.offset_right = -168.0
		surrender_button.offset_top = 6.0
		surrender_button.offset_bottom = 34.0
		surrender_button.pressed.connect(_on_surrender_pressed)
		hud.add_child(surrender_button)

		# ROUND 41 (settings split): the DUEL SETTINGS button (top-right,
		# left of Surrender) - the duel-only options panel
		var duel_settings_button := Button.new()
		duel_settings_button.text = "Duel Settings"
		duel_settings_button.tooltip_text = "Duel-only settings: music, sounds, animation speed, zone texts, phase console"
		duel_settings_button.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
		duel_settings_button.offset_left = -360.0
		duel_settings_button.offset_right = -260.0
		duel_settings_button.offset_top = 6.0
		duel_settings_button.offset_bottom = 34.0
		duel_settings_button.pressed.connect(func() -> void:
				if settings_panel != null:
						settings_panel.open()
		)
		hud.add_child(duel_settings_button)

		# debug console button (top-right, left of Menu)
		var debug_button := Button.new()
		debug_button.text = "Debug"
		debug_button.tooltip_text = "Duel debug console [F12]: recorded events, prompts, responses, engine logs, mirror verification + JSONL dump"
		debug_button.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
		debug_button.offset_left = -160.0
		debug_button.offset_right = -100.0
		debug_button.offset_top = 6.0
		debug_button.offset_bottom = 34.0
		debug_button.pressed.connect(func() -> void: _toggle_debug_panel())
		hud.add_child(debug_button)

		# result banner (hidden). ROUND 38: TRUE centering - the
		# PRESET_CENTER + PRESET_MODE_MINSIZE pair sizes the panel to its
		# content and centers the CONTENT rect (the old plain CENTER
		# preset left the panel's top-left AT the view center, so the
		# win / lose / draw panel read off-center - the user's report)
		result_banner = PanelContainer.new()
		result_banner.set_anchors_and_offsets_preset(Control.PRESET_CENTER,
						Control.PRESET_MODE_MINSIZE)
		result_banner.pivot_offset = Vector2.ZERO
		# above every root-level overlay (debug console / settings)
		result_banner.z_index = 70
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
		# ROUND 32: the record save row (EDOPro-style: when the duel
		# finishes, ask the user to SAVE the record (rename it) or
		# DISCARD it). ROUND 38: kept as a member - replay playback hides
		# it (the replay IS the record)
		var save_row := HBoxContainer.new()
		save_row.add_theme_constant_override("separation", 8)
		vbox.add_child(save_row)
		result_save_row = save_row
		result_save_edit = LineEdit.new()
		result_save_edit.custom_minimum_size = Vector2(280, 0)
		result_save_edit.placeholder_text = "Record name"
		save_row.add_child(result_save_edit)
		var save_btn := Button.new()
		save_btn.text = "Save record"
		save_btn.pressed.connect(_on_save_record_pressed)
		save_row.add_child(save_btn)
		var discard_btn := Button.new()
		discard_btn.text = "Discard"
		discard_btn.pressed.connect(_on_discard_record_pressed)
		save_row.add_child(discard_btn)
		record_status = Label.new()
		record_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		record_status.add_theme_font_size_override("font_size", 12)
		vbox.add_child(record_status)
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
		# ROUND 44: the finish / record panel hangs on the DUEL ROOT, not
		# the 3D view's HUD - it centers over the WHOLE duel scene (the
		# user's "duel finish and record popup should be centerd in
		# overall duel tscn, not in 3d view only")
		add_child(result_banner)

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
## ROUND 29: the whole plate is CLICKABLE - it opens the player state
## popup (non-default states + reasons: cannot attack / first turn /
## draw counts ...).
func _make_plate(p: int) -> VBoxContainer:
		var plate := VBoxContainer.new()
		plate.custom_minimum_size = Vector2(190, 0)
		plate.add_theme_constant_override("separation", 2)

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
		initial.text = "Y" if p == 0 else "O"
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

		# ROUND 38: the DYNAMIC RICH TEXT line UNDER the life bar - the
		# live LP value plus the last change (colored delta + why), the
		# ONLY animation-bearing HUD element left (the bar itself snaps)
		var lp := RichTextLabel.new()
		lp.bbcode_enabled = true
		lp.fit_content = true
		lp.scroll_active = false
		lp.custom_minimum_size = Vector2(0, 16)
		lp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lp.append_text("8000 LP")
		plate.add_child(lp)
		lp_labels[p] = lp
		lp_rich.append(lp)

		# ROUND 41/42: the THINKING BUBBLE under the LP line - hidden
		# until the engine pauses awaiting THIS side's response (its
		# three dots animate in _process while it shows)
		var bubble := PanelContainer.new()
		var bstyle := StyleBoxFlat.new()
		bstyle.bg_color = Color(0.05, 0.055, 0.075, 0.92)
		bstyle.set_corner_radius_all(9)
		bstyle.set_border_width_all(1)
		bstyle.border_color = Color(1.0, 0.82, 0.35, 0.45)
		bubble.add_theme_stylebox_override("panel", bstyle)
		bubble.mouse_filter = Control.MOUSE_FILTER_IGNORE
		bubble.visible = false
		var brow := HBoxContainer.new()
		brow.add_theme_constant_override("separation", 3)
		brow.mouse_filter = Control.MOUSE_FILTER_IGNORE
		bubble.add_child(brow)
		var btxt := Label.new()
		btxt.text = "I'm thinking"
		btxt.add_theme_font_size_override("font_size", 11)
		btxt.modulate = Color(1, 1, 1, 0.75)
		brow.add_child(btxt)
		var dots: Array[Label] = []
		for di in 3:
				var dot := Label.new()
				dot.text = "\u2022"
				dot.add_theme_font_size_override("font_size", 14)
				dot.modulate = Color(1, 0.85, 0.4, 0.0)
				brow.add_child(dot)
				dots.append(dot)
		plate.add_child(bubble)
		_thinking_bubbles[p] = bubble
		_thinking_dots[p] = dots

		# ROUND 29: a transparent click layer over the whole plate opens
		# the player state popup ("let user able to click on player avatar,
		# so that shows popup of current player's non-default states")
		var click := Button.new()
		click.flat = true
		click.text = ""
		click.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		click.mouse_filter = Control.MOUSE_FILTER_STOP
		click.tooltip_text = "Player states - click for details"
		click.pressed.connect(func() -> void:
				_open_player_state_popup(p)
		)
		plate.add_child(click)
		return plate


# ============================================================
# PANELS (prompt bar, action panel, pile menu, pile viewer)
# ============================================================

func _build_panels() -> void:
		# ROUND 44: THE ONE reusable duel popup (DuelPopup.tscn). The
		# question prompts sit TOP-CENTER under the status line; the
		# card-list modes sit near their board anchor - one instance,
		# one canonical chrome, no stacking popups.
		popup = DuelPopup.new()
		viewport_pane.add_child(popup)
		popup.option_picked.connect(_on_popup_option)
		popup.yes_no_picked.connect(_on_prompt_yes_no)
		popup.cancel_pressed.connect(_on_prompt_cancel)
		popup.selection_cancel_requested.connect(_on_prompt_cancel)
		popup.confirm_pressed.connect(_on_prompt_confirm)
		popup.card_inspected.connect(_on_pile_inspect)
		popup.selection_toggled.connect(_on_popup_selection_toggled)
		popup.selection_confirmed.connect(_on_prompt_confirm)
		popup.activation_confirmed.connect(_on_pile_activation_confirmed)
		popup.unselect_entry_picked.connect(_on_unselect_entry)
		popup.unselect_finished.connect(_on_unselect_finish)

		action_panel = DuelCardActionPanel.new()
		viewport_pane.add_child(action_panel)
		action_panel.action_chosen.connect(_on_context_action)
		# ROUND 38/44: the hover box closes once the pointer leaves the
		# box itself (the grace timer keeps it alive while inside)
		action_panel.mouse_exited.connect(func() -> void:
				_schedule_action_box_close()
		)

		context_menu = DuelContextualMenu.new()
		context_menu.set_anchors_preset(Control.PRESET_TOP_LEFT)
		context_menu.action_chosen.connect(_on_context_action)
		viewport_pane.add_child(context_menu)

		pile_viewer = DuelPileViewer.new()
		viewport_pane.add_child(pile_viewer)
		pile_viewer.card_inspected.connect(_on_pile_inspect)

		banners = DuelBannerVfx.new()
		viewport_pane.add_child(banners)

		# ROUND 38: the EMBEDDED ANIMATION VIEW - the standalone
		# transparent half-size viewport over the 3D pane (drawbridge
		# summons + shockwave activations; click-through, never covering
		# the whole view). Kept under the prompt bar so popups win.
		anim_view = DuelAnimView.new()
		viewport_pane.add_child(anim_view)
		anim_view.fit(viewport_pane.size)
		viewport_pane.resized.connect(func() -> void:
				if anim_view != null and is_instance_valid(anim_view):
						anim_view.fit(viewport_pane.size)
		)

		videos = DuelVideoCutscenes.new()
		viewport_pane.add_child(videos)

		# the duel debug console (F12): live view of the recorder's
		# buffer - events, prompts, responses, engine logs and MIRROR
		# VERIFICATION results
		debug_panel = DuelDebugPanel.new()
		debug_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		debug_panel.offset_left = 24.0
		debug_panel.offset_right = -24.0
		debug_panel.offset_top = 48.0
		debug_panel.offset_bottom = -40.0
		add_child(debug_panel)

		# ROUND 41 (settings split): the DUEL SETTINGS panel - built with
		# its own children IN _ready() and only ever refreshed on an
		# explicit open() (the round-40 startup crash fired refresh_state
		# from an add_child NOTIFICATION before the children existed -
		# this panel cannot crash that way by construction)
		settings_panel = DuelSettingsPanel.new()
		settings_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		settings_panel.setting_changed.connect(_on_duel_setting_changed)
		add_child(settings_panel)


## ROUND 41: applies the persisted duel settings (zone texts, phase
## console, animation speed) to the fresh 3D view.
func _apply_duel_settings_to_view() -> void:
		if view == null:
				return
		view.set_zone_texts_visible(int(AppSettings.get_setting("duel_zone_texts", 1)) == 1)
		view.set_phase_console_visible(int(AppSettings.get_setting("duel_phase_console", 1)) == 1)


## ROUND 41: a duel setting flipped in the panel - apply the live effect.
func _on_duel_setting_changed(key: String, _value) -> void:
		match key:
				"duel_zone_texts":
						if view != null:
								view.set_zone_texts_visible(int(AppSettings.get_setting("duel_zone_texts", 1)) == 1)
				"duel_phase_console":
						if view != null:
								view.set_phase_console_visible(int(AppSettings.get_setting("duel_phase_console", 1)) == 1)
				_:
						pass


## ROUND 41: the playback-speed factor of the duel settings (Instant /
## Fast / Normal / Slow -> 0 / 0.55 / 1 / 1.6).
func _anim_speed_factor() -> float:
		match clampi(int(AppSettings.get_setting("duel_anim_speed", 2)), 0, 3):
				0: return 0.0
				1: return 0.55
				3: return 1.6
		return 1.0


## ROUND 41: the embedded animation view's on/off setting.
func _anim_view_on() -> bool:
		return int(AppSettings.get_setting("duel_anim_view", 1)) == 1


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
		_maybe_ai_surrender()


## ROUND 34: the practice opponent can SURRENDER - the exact "other
## player surrenders" finish state. Once its LP is at or below a
## quarter of the starting LP AND it controls no monsters, it concedes
## (the same hopeless-board heuristic EDOPro bots use). ROUND 38: never
## during replay playback (the record owns the duel).
func _maybe_ai_surrender() -> void:
		if _replay_mode or _ai_surrendered or driver == null or not driver.running:
				return
		if driver.mode != C.MODE_SINGLE:
				return
		var opp := 1 - driver.local_player
		var start_lp := int(driver.config.get("lp", 8000))
		if start_lp <= 0 or int(driver.state.lp[opp]) > start_lp * 0.25:
				return
		if not (driver.state.zones[opp][C.LOCATION_MZONE] as Array).is_empty():
				return
		_ai_surrendered = true
		_on_status_text("%s surrenders - a hopeless board" % opponent_nickname)
		driver.surrender(opp)


## The turn clock HUD line ("You 3:45 - Opp 4:12" - the active side
## bright, a clock under 30 seconds red).
func _refresh_timer_label() -> void:
		if timer_label == null:
				return
		if _time_limit <= 0.0:
				timer_label.text = ""
				return
		var active := int(driver.state.turn_player) if driver != null \
						and driver.state != null else -1
		var parts: Array[String] = []
		for p in 2:
				var secs := int(ceilf(float(_time_left[p])))
				var txt := "%d:%02d" % [int(secs / 60), secs % 60]
				if p == active:
						txt = "[%s]" % txt
				parts.append(txt)
		timer_label.text = "%s  %s  -  %s" % [_short_side(0), parts[0], parts[1]]
		var low := float(_time_left[active]) < 30.0 if active in [0, 1] else false
		timer_label.modulate = Color(1.0, 0.35, 0.3, 0.9) if low else Color(1, 1, 1, 0.55)


func _short_side(p: int) -> String:
		if duel_mode == C.MODE_SELF:
				return "A" if p == 0 else "B"
		return "You" if p == driver.local_player else "Opp"


## ROUND 34: a side's clock ran out - the TIME-UP finish state.
func _on_time_up(loser: int) -> void:
		if driver == null or not driver.running:
				return
		_on_status_text("Time up - %s ran out of time" % _side_name(loser))
		driver.finish_timeout(loser)


func _process(delta: float) -> void:
		# the debug console refreshes itself while open (twice a second
		# is plenty for a human scanning it)
		if debug_panel != null and debug_panel.visible:
				_debug_refresh_accum += delta
				if _debug_refresh_accum >= 0.5:
						_debug_refresh_accum = 0.0
						debug_panel.refresh()
		# ROUND 34: the per-side turn clock - the ACTIVE side's clock
		# ticks while the duel runs; zero finishes with reason 7
		# (ROUND 38: replays never tick a clock)
		if not _replay_mode and driver != null and driver.running and driver.state != null \
						and _time_limit > 0.0:
				var active := int(driver.state.turn_player)
				if active in [0, 1]:
						_time_left[active] = maxf(0.0, float(_time_left[active]) - delta)
						_refresh_timer_label()
						if float(_time_left[active]) <= 0.0:
								_on_time_up(active)
		# ROUND 38: a PAUSED replay holds the timeline (nothing pops)
		if _replay_mode and _replay_paused:
				return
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
		# ROUND 41/42: the ACTIVE side's thinking-bubble dots tick (a
		# left-to-right wave, ~0.9s period)
		if not _thinking_bubbles.is_empty():
				_thinking_t += delta
				for p in 2:
						var bub := _thinking_bubbles.get(p) as PanelContainer
						if bub == null or not bub.visible:
								continue
						var dots: Array = _thinking_dots.get(p, [])
						for di in dots.size():
								var ph := fposmod(_thinking_t * 0.9 - float(di) * 0.22, 1.0)
								var a := clampf((sin(ph * TAU) * 0.5 + 0.5) * 1.4, 0.0, 1.0)
								(dots[di] as Label).modulate = Color(1.0, 0.85, 0.4, a)


## Plays one parsed engine event: view animations, banners, reveals.
func _play_event(e: Dictionary) -> void:
		if view == null or driver == null:
				return
		match int(e["id"]):
				C.MSG_NEW_TURN:
						var p := int(e["player"])
						AudioManager.play_duel("turn")
						if duel_mode == C.MODE_SELF:
								view.set_perspective(p)
								banners.show_turn("%s'S TURN" % _side_name(p).to_upper())
						elif p == driver.local_player:
								banners.show_turn("YOUR TURN")
						else:
								banners.show_turn("%s'S TURN" % opponent_nickname.to_upper())
						# ROUND 41: the console re-tints on the turn change
						# (red while the opponent holds the turn)
						_refresh_hud_static()
						_update_phase_bar()
				C.MSG_NEW_PHASE:
						banners.show_phase(C.PHASE_NAMES.get(int(e["phase"]), "..."))
						AudioManager.play_duel("phase")
						_refresh_hud_static()
						_update_phase_bar()
				C.MSG_DRAW:
						view.animate_draw(e)
						AudioManager.play_duel("draw")
				C.MSG_MOVE:
						view.animate_move(e)
						AudioManager.play_duel("move")
						if int(e["reason"]) & C.REASON_DESTROY:
								AudioManager.play_anim("destroy")
								view.play_vfx(&"destroy", _view_at_loc(e["from"]))
						_announce_move_reason(e)
				C.MSG_POS_CHANGE, C.MSG_SET:
						view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
						AudioManager.play_duel("flip")
						# ROUND 44: the card being placed / set is the
						# acting card (its thumbnail rides the prompts that
						# follow - position / zone selection)
						_action_card_code = int(e.get("code", _action_card_code))
				C.MSG_SUMMONING:
						view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
						_action_card_code = int(e["code"])
						if _anim_view_on():
								anim_view.play_summon(int(e["code"]))
						_play_video(int(e["code"]), &"summon")
				C.MSG_SPSUMMONING:
						view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
						_action_card_code = int(e["code"])
						if _anim_view_on():
								anim_view.play_summon(int(e["code"]))
						_play_video(int(e["code"]), &"summon")
				C.MSG_FLIPSUMMONING:
						view.refresh_card(int(e["con"]), int(e["loc"]), int(e["seq"]))
						_action_card_code = int(e["code"])
						if _anim_view_on():
								anim_view.play_summon(int(e["code"]))
						_play_video(int(e["code"]), &"summon")
				C.MSG_CHAINING:
						# ROUND 38: the activation plays in the EMBEDDED
						# animation view (shockwave echo, no physical mesh
						# movement on the board) + the chain badge
						# ROUND 41: the chain overlay only marks chains of
						# TWO OR MORE links (a single activation is the
						# anim view's business alone)
						_action_card_code = int(e.get("code", _action_card_code))
						if _anim_view_on():
								anim_view.play_activate(int(e["code"]))
						if driver.state.chain.size() >= 2:
								view.show_chain_badge(e["handler"], driver.state.chain.size())
				C.MSG_CHAINED:
						view.settle_chain_link(int(e["chain_count"]))
				C.MSG_CHAIN_SOLVED:
						view.remove_chain_badge(driver.state.chain.size() + 1)
				C.MSG_CHAIN_END:
						view.clear_chain_badges()
				C.MSG_CHAIN_NEGATED:
						if not driver.state.chain.is_empty():
								AudioManager.play_anim("negate")
								var link: Dictionary = driver.state.chain[mini(int(e["chain_count"]) - 1, driver.state.chain.size() - 1)]
								view.play_vfx(&"negate", _view_at_loc(link["handler"]))
				C.MSG_ATTACK:
						view.play_attack(e["attacker"], e["target"])
						AudioManager.play_anim("attack")
						var atk_card := driver.state.get_card(int(e["attacker"]["con"]), int(e["attacker"]["loc"]), int(e["attacker"]["seq"]))
						if atk_card != null:
								_play_video(atk_card.code, &"attack")
				C.MSG_BATTLE:
						view.play_battle_result(int(e["bd"]), int(e["bd2"]), e["attacker"], e["target"])
						AudioManager.play_anim("battle")
				C.MSG_DAMAGE:
						_note_lp_change(int(e["player"]), -int(e["amount"]), "damage")
						AudioManager.play_duel("lp")
						_animate_lp()
				C.MSG_RECOVER:
						_note_lp_change(int(e["player"]), int(e["amount"]), "recovery")
						AudioManager.play_duel("lp")
						_animate_lp()
				C.MSG_PAY_LPCOST:
						_note_lp_change(int(e["player"]), -int(e["amount"]), "cost")
						_animate_lp()
				C.MSG_LPUPDATE:
						# the state already applied the event - the last
						# RENDERED value (_lp_shown) is the pre-change LP
						_note_lp_change(int(e["player"]),
										int(e["lp"]) - int(_lp_shown[int(e["player"])]),
										"set")
						_animate_lp()
				C.MSG_SHUFFLE_DECK:
						view.play_shuffle_wiggle(int(e["player"]))
						AudioManager.play_duel("shuffle")
						if int(e["player"]) == driver.local_player:
								_on_status_text("Your deck was shuffled")
				C.MSG_HINT:
						_play_hint(e)
				C.MSG_SHUFFLE_HAND, C.MSG_SHUFFLE_EXTRA, C.MSG_SWAP_GRAVE_DECK, \
				C.MSG_TAG_SWAP, C.MSG_REMOVE_CARDS:
						view.sync_from_events([e])
						AudioManager.play_duel("shuffle")
						if int(e["id"]) == C.MSG_TAG_SWAP:
								_on_tag_swap(int(e["player"]))
				_:
						pass


## A card moved to a public pile: say WHY (and by WHICH card) on the
## status line - every case gets a message (hand limit, fusion material,
## tribute, battle, cost, effect, game rules ...) straight from the
## engine's REASON bits + the tracked cause card.
func _announce_move_reason(e: Dictionary) -> void:
		var to: Dictionary = e["to"]
		var loc := int(to.get("loc", 0)) & ~C.LOCATION_OVERLAY
		if loc != C.LOCATION_GRAVE and loc != C.LOCATION_REMOVED:
				return
		var card_name := _card_name(int(e.get("code", 0)))
		var pile := "graveyard" if loc == C.LOCATION_GRAVE else "banished zone"
		var whose := _side_name(int(to.get("con", 0)))
		# the state already applied the MOVE - read the tracked cause card
		# (the chain's effect card, the battle attacker, the summoned
		# card that used tributes / materials)
		var cause_name := ""
		if driver != null and driver.state != null:
				var card = driver.state.get_card(int(to.get("con", 0)), loc,
								int(to.get("seq", 0)))
				if card != null and int(card.cause_code) != 0:
						cause_name = _card_name(int(card.cause_code))
		_on_status_text("%s was sent to %s's %s - %s" % [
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
								_last_select_hint = text
				2:  # HINT_MESSAGE - an engine message line
						var msg := CardDatabase.decode_description(value)
						if not msg.is_empty():
								_on_status_text(msg)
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
						base = 0.28 + 0.12 * ((e["cards"] as Array).size() - 1)
				C.MSG_MOVE: base = 0.3
				C.MSG_SUMMONING, C.MSG_SPSUMMONING, C.MSG_FLIPSUMMONING: base = 0.45
				C.MSG_CHAINING: base = 0.4
				C.MSG_ATTACK: base = 0.45
				C.MSG_BATTLE: base = 0.4
				C.MSG_SHUFFLE_DECK: base = 0.35
				C.MSG_DAMAGE, C.MSG_RECOVER, C.MSG_PAY_LPCOST, C.MSG_LPUPDATE: base = 0.2
				_: base = 0.04
		if _replay_mode:
				return base / _replay_speed
		# ROUND 41: the duel settings' playback speed (Instant = 0: every
		# event plays back-to-back with no holds)
		return base * _anim_speed_factor()


## The queue drained: catch the board up, then present whatever was
## waiting for the playback (prompt UI / duel result). ROUND 38: in
## REPLAY mode the next recorded response feeds the engine here (the
## playback pulse - the recorded responses drive the whole duel).
func _finish_timeline() -> void:
		_timeline_active = false
		if view != null and is_instance_valid(view):
				view.sync_from_events([])
		_refresh_hud_static()
		_update_phase_bar()
		if _replay_mode:
				if driver != null and driver.running:
						if not _replay_paused:
								driver.replay_step()
						return
				# the replay ran to its end - the result panel takes over
		if not _pending_result.is_empty():
				var result := _pending_result
				_pending_result = {}
				_show_result(result)
		elif not _pending_prompt.is_empty():
				var prompt := _pending_prompt
				_pending_prompt = {}
				_present_prompt(prompt)


func _on_board_tag(tag: String, _data) -> void:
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
		if _player_state_popup != null and is_instance_valid(_player_state_popup) \
						and not _click_in_control(_player_state_popup, pos):
				_player_state_popup.queue_free()
				_player_state_popup = null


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
		_unselect_prompt = {}
		_unselect_entries = []
		_unselect_pick_glow = []
		_pick_indices = []
		_place_picks = []
		_clear_pile_highlights()
		if view != null:
				view.clear_selection()
		# a stale select popup never survives into the next prompt (a
		# driver-level answer - auto-play, retries - skips _clear_prompt_ui)
		if popup != null and is_instance_valid(popup) and popup.is_open():
				popup._close()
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


		# ROUND 44: the SELF-MODE view swing moved into _present_prompt
		# (below) - it now runs only once the event timeline DRAINED, and
		# NEVER for prompts that auto-answer without UI (the empty-chain
		# auto-pass included: swinging to a responder with nothing to do
		# and straight back read as a blink - "annoying behavior where
		# view switch in a blinks, so if no available effects/action can
		# other player to do, should not make switching the view").


func _present_prompt(prompt: Dictionary) -> void:
		# ROUND 41/42: the thinking BUBBLE rides the plate of the side the
		# engine awaits (auto-answered kinds and replays show none)
		if _replay_mode or _is_auto_answered_kind(int(prompt.get("id", -1))):
				_set_thinking(-1, false)
		else:
				_set_thinking(int(prompt.get("player", 0)), true)
		# ROUND 44: the SELF-MODE view swing lives HERE (the timeline has
		# drained - no mid-animation flips). It only swings when the
		# prompt actually OPENS UI for a side that is not on view: the
		# empty-chain auto-pass below never swings (the old eager swing
		# in _on_prompt_ready ran while events still played and swung for
		# every auto-passed chain window - the blink report).
		if duel_mode == C.MODE_SELF and view != null and driver != null \
						and driver.state != null:
				var opens_ui := true
				if int(prompt.get("id", -1)) == C.MSG_SELECT_CHAIN \
								and (prompt.get("chains", []) as Array).is_empty() \
								and not bool(prompt.get("forced", false)):
						#_will_open_ui = false
						opens_ui = false
				elif _is_auto_answered_kind(int(prompt.get("id", -1))):
						#_will_open_ui = false
						opens_ui = false
				if opens_ui:
						var responder := int(prompt.get("player", 0))
						var turn_player := driver.state.turn_player
						if responder != turn_player and view.perspective != responder:
								view.set_perspective(responder)
								_on_status_text("%s may respond - showing their side" % _side_name(responder))
						elif responder == turn_player and view.perspective != turn_player:
								view.set_perspective(turn_player)
		match int(prompt["id"]):
				C.MSG_SELECT_IDLECMD:
						_idle_prompt = prompt
						popup.hide_panel()
						_update_phase_bar()
						_update_pile_highlights()
						var lead := _prompt_side_label(prompt)
						_on_status_text(lead + " - click a card for actions. "
										+ "The phase buttons sit between the fields (B / M / E keys).")
				C.MSG_SELECT_BATTLECMD:
						_battle_prompt = prompt
						popup.hide_panel()
						_update_phase_bar()
						_update_pile_highlights()
						var lead_b := _prompt_side_label(prompt)
						_on_status_text(lead_b + " - click your monster to attack. "
										+ "E ends the turn.")
				C.MSG_SELECT_YESNO:
						popup.show_yes_no(_desc_question(prompt), "Yes = 1 / No = 0")
				C.MSG_SELECT_EFFECTYN:
						var code := int(prompt.get("code", 0))
						var effectyn_q := _desc_question(prompt)
						if effectyn_q.is_empty():
								effectyn_q = "Use the effect of %s?" % _card_name(code)
						# ROUND 38: the effect prompt shows the EFFECT CARD's
						# thumbnail above the question (art requested first -
						# the cover is the fallback)
						# ROUND 44: the blocking fetch - the art (or the
						# cover) is on the prompt before it shows
						popup.show_yes_no(effectyn_q, "Yes = 1 / No = 0",
										CardThumbnailLoader.get_texture_small_blocking(code))
				C.MSG_SELECT_OPTION:
						var opts: Array = prompt["options"]
						var buttons := []
						for i in opts.size():
								var label := CardDatabase.decode_description(int(opts[i]),
												int(prompt.get("code", 0)))
								if label.is_empty():
										label = "Option %d" % (i + 1)
								buttons.append({"label": label, "pressed_index": i})
						var opt_header := _select_hint_text()
						if opt_header.is_empty():
								opt_header = "Select an option:"
						popup.show_buttons(opt_header, buttons,
										_hint_note(prompt))
				C.MSG_SELECT_CHAIN:
						var chains: Array = prompt.get("chains", [])
						# ROUND 30: an empty chain list is the engine's "no
						# responses available" pass window - auto-pass it
						# instead of opening a popup with nothing but a Pass
						# button (the battle-resolve "a lot of 'A/B player
						# may respond'" flood: each attack step asks BOTH
						# players; with nothing to respond with the answer
						# is always Pass).
						if chains.is_empty() and not bool(prompt.get("forced", false)):
								_on_status_text("%s has no responses - passing" % _side_name(int(prompt.get("player", 0))))
								driver.respond_i32(-1)
								return
						_show_chain_prompt(prompt)
				C.MSG_SELECT_UNSELECT_CARD:
						# ROUND 30: the multi-round release selection (ritual
						# tributes, kaiju-style releases ...) is picked BY THE
						# PLAYER, one card per round: click a card to pick it
						# (already-picked cards toggle back off), Finish ends
						# the selection. The old auto-answer picked the first
						# monsters left to right and the false-retry flag could
						# stop the duel on its second round (prompt 26).
						_present_unselect_prompt(prompt)
				C.MSG_SELECT_CARD, C.MSG_SELECT_TRIBUTE, C.MSG_SELECT_SUM:
						# ROUND 29: tribute summons and synchro/xyz
						# materials are picked BY THE PLAYER (the old
						# auto-answer chose the first monsters left to
						# right) - the same glow / popup / Confirm flow a
						# SELECT_CARD pick uses
						_pick_prompt = prompt
						if view != null:
								view.set_selectable_cards(prompt["cards"])
						_open_select_popup(prompt)
						_update_pick_panel()
				C.MSG_SELECT_PLACE, C.MSG_SELECT_DISFIELD:
						_place_prompt = prompt
						if view != null:
								# the disabled-flag bitmask is built from the ASKED
								# player's perspective - self mode must pass that player
								view.set_zone_selection(int(prompt["flag"]), int(prompt["count"]), int(prompt["player"]))
						var count := int(prompt["count"])
						var place_header := _select_hint_text()
						if place_header.is_empty():
								place_header = "Pick %s zone(s)" % (str(count) if count > 1 else "a")
						# ROUND 44: the "selection zone to ..." prompt
						# carries the ACTING CARD's thumbnail beside the
						# title (the player never loses the card they are
						# placing)
						popup.show_pick_status(place_header,
										0, count, false,
										"Click a highlighted zone - Esc tries to cancel",
										_action_card_art())
				C.MSG_SELECT_POSITION:
						_show_position_prompt(prompt)
				_:
						_auto_fallback_prompt(prompt)
						# auto-answered prompts never opened UI - return the
						# view to the turn player immediately (self mode)
						_restore_turn_perspective()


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
		# live card-state badges (negated / forbidden) ride on the
		# entries - the engine's status word per card
		_inject_card_states(chains)
		popup.open_chains(chains, bool(prompt.get("forced", false)), side_names, title,
						Vector2.ZERO, _acting_hand_band(), _action_card_art())


## Adds the live card-state word (status) onto every entry ref of a
## select / chain list so the popup thumbnails can badge negated /
## forbidden cards (round 29).
func _inject_card_states(refs: Array) -> void:
		if driver == null or driver.state == null:
				return
		for ref in refs:
				var r: Dictionary = ref
				if r is Dictionary and not r.has("status"):
						var card := driver.state.get_card(int(r.get("con", -1)),
										int(r.get("loc", 0)) & ~C.LOCATION_OVERLAY, int(r.get("seq", 0)))
						r["status"] = int(card.live.get("status", 0)) if card != null else 0


## ROUND 29 - piles holding activatable cards glow: whenever an idle /
## battle prompt is live, the engine's chain list says WHERE the
## activatable cards sit - deck / extra / grave / banished piles pulse
## gold so the player knows where to look.
func _update_pile_highlights() -> void:
		if view == null or driver == null or driver.state == null:
				return
		var prompt := {}
		if not _idle_prompt.is_empty():
				prompt = _idle_prompt
		elif not _battle_prompt.is_empty():
				prompt = _battle_prompt
		var chains: Array = prompt.get("chains", [])
		for p in 2:
				for loc in [C.LOCATION_DECK, C.LOCATION_EXTRA, C.LOCATION_GRAVE, C.LOCATION_REMOVED]:
						var on := false
						for ref in chains:
								if int(ref.get("con", -1)) == p \
												and (int(ref.get("loc", 0)) & ~C.LOCATION_OVERLAY) == loc:
										on = true
										break
						view.set_pile_highlight(p, loc, on)


func _clear_pile_highlights() -> void:
		if view == null:
				return
		for p in 2:
				for loc in [C.LOCATION_DECK, C.LOCATION_EXTRA, C.LOCATION_GRAVE, C.LOCATION_REMOVED]:
						view.set_pile_highlight(p, loc, false)


## ROUND 38: the monster POSITION prompt shows the SAME CARD as
## thumbnails - face-up attack (art upright), face-up defense (art
## rotated 90 right), set (cover) and set-attack (cover) - one thumbnail
## per offered position, the image IS the option (the caption names it).
func _show_position_prompt(prompt: Dictionary) -> void:
		var code := int(prompt["code"])
		var positions := int(prompt["positions"])
		var buttons: Array = []
		if positions & C.POS_FACEUP_ATTACK:
				buttons.append(_position_button("Face-up Attack", C.POS_FACEUP_ATTACK,
								_position_texture(code, true, false), false))
		if positions & C.POS_FACEUP_DEFENSE:
				buttons.append(_position_button("Face-up Defense", C.POS_FACEUP_DEFENSE,
								_position_texture(code, true, true), true))
		if positions & C.POS_FACEDOWN_DEFENSE:
				buttons.append(_position_button("Set (Defense)", C.POS_FACEDOWN_DEFENSE,
								_position_texture(code, false, true), true))
		if positions & C.POS_FACEDOWN_ATTACK:
				buttons.append(_position_button("Set (Attack)", C.POS_FACEDOWN_ATTACK,
								_position_texture(code, false, false), false))
		popup.show_buttons("Choose the position of %s:" % _card_name(code), buttons)


## One position entry: the thumbnail texture (rotated 90 right for the
## defense poses - the card reads sideways like a real defense position).
func _position_button(label: String, pos: int, tex: Texture2D, rotated: bool) -> Dictionary:
		return {"label": label, "pressed_index": pos, "texture": tex, "rotated": rotated}


## The position thumbnail: the card's art (face-up) or the cover
## (face-down), rotated 90 clockwise for defense positions. ROUND 44:
## the BLOCKING small fetch - the art (or the cover when the file is
## missing) is on the prompt before it shows.
func _position_texture(code: int, face_up: bool, rotated: bool) -> Texture2D:
		var src: Texture2D = CardThumbnailLoader.get_texture_small_blocking(code) if face_up \
						else CardThumbnailLoader.DEFAULT_TEXTURE
		if not rotated or src == null:
				return src
		var img := src.get_image()
		if img == null:
				return src
		img.rotate_90(CLOCKWISE)
		return ImageTexture.create_from_image(img)


## True for prompt ids the scene AUTO-ANSWERS without any UI (see
## _auto_fallback_prompt) - used to skip the self-mode view swing for
## them (nothing to show on the other side). ROUND 29 removed
## SELECT_TRIBUTE / SELECT_SUM from this list (the player picks them
## now); ROUND 30 removed SELECT_UNSELECT_CARD (a player pick flow now,
## see _present_unselect_prompt).
func _is_auto_answered_kind(pid: int) -> bool:
		return pid in [
						C.MSG_SELECT_COUNTER,
						C.MSG_SORT_CHAIN, C.MSG_SORT_CARD,
						C.MSG_ANNOUNCE_RACE, C.MSG_ANNOUNCE_ATTRIB,
						C.MSG_ANNOUNCE_CARD, C.MSG_ANNOUNCE_NUMBER,
		]


## Self-mode view guard: after an auto-answered prompt, land the view
## back on the turn player's side.
func _restore_turn_perspective() -> void:
		if duel_mode == C.MODE_SELF and view != null and driver != null \
						and driver.state != null \
						and view.perspective != driver.state.turn_player:
				view.set_perspective(driver.state.turn_player)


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
						# ROUND 30: normally handled by the player-driven
						# _present_unselect_prompt flow. This fallback only
						# fires outside UI context (e.g. a retried prompt
						# landing while no board UI could open): answer the
						# first selectable card, and on a REAL retry fall
						# through to the stop guard above - never escalate
						# into a cancel-storm.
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


# ---- popup answers ----

## The popup picked an option / an activatable effect (index) or Pass
## (-1) - the question prompts and the chains list answer identically
## (one int32 response), so ONE handler serves both (ROUND 44 merge of
## _on_prompt_option + _on_response_popup_pick - they were identical).
func _on_popup_option(index: int) -> void:
		AudioManager.play_duel("select")
		driver.respond_i32(index)
		_clear_prompt_ui()


func _on_prompt_yes_no(yes: bool) -> void:
		AudioManager.play_duel("select")
		driver.respond_i32(1 if yes else 0)
		_clear_prompt_ui()


func _on_prompt_cancel() -> void:
		# -1 is the core's real "cancel the select" answer (accepted
		# whenever the select is cancelable or min == 0)
		AudioManager.play_duel("cancel")
		driver.respond_i32(-1)
		_clear_prompt_ui()


func _on_prompt_confirm() -> void:
		AudioManager.play_duel("confirm")
		if not _pick_prompt.is_empty():
				if int(_pick_prompt["id"]) == C.MSG_SELECT_SUM:
						driver.respond_sum(_pick_indices)
				else:
						driver.respond_card_indices(_pick_indices)
		elif not _place_prompt.is_empty():
				driver.respond_places(_place_picks)
		_clear_prompt_ui()


func _clear_prompt_ui() -> void:
		_idle_prompt = {}
		_battle_prompt = {}
		_pick_prompt = {}
		_place_prompt = {}
		_unselect_prompt = {}
		_unselect_entries = []
		_unselect_pick_glow = []
		_pick_indices = []
		_place_picks = []
		_last_select_hint = ""
		# ROUND 41/42: answered - the thinking bubbles go out
		_set_thinking(-1, false)
		if popup != null and is_instance_valid(popup):
				popup.hide_panel()
		_clear_pile_highlights()
		# ROUND 38: the hover action box never survives a prompt change
		# (the actions belong to the OLD prompt)
		_close_action_box()
		if popup != null and is_instance_valid(popup) and popup.is_open():
				popup._close()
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
		# ROUND 44: when the thumbnail STRIP popup carries the pick (its
		# own footer holds the count + Confirm), the status bar never
		# opens behind it - the popup IS the pick UI (the old
		# prompt-bar + response-popup stack was the "other popup behind
		# it" report). Only the board-only picks (glow flow) show the
		# pick-status form.
		if popup != null and is_instance_valid(popup) and popup.is_open() \
						and popup.mode in [DuelPopup.Mode.MODE_SELECT,
										DuelPopup.Mode.MODE_UNSELECT,
										DuelPopup.Mode.MODE_ACTIVATE,
										DuelPopup.Mode.MODE_CHAINS]:
				return
		var note := "Click highlighted cards; click again to unselect"
		if int(_pick_prompt["min"]) == 0 and int(_pick_prompt["max"]) == 1:
				note = "Click a target - Confirm without picking = direct attack"
		var header := _select_hint_text()
		var pid := int(_pick_prompt["id"])
		if pid == C.MSG_SELECT_TRIBUTE:
				if header.is_empty():
						header = "Select tribute(s)"
				note = "Pick the monsters to tribute - Confirm summons"
		elif pid == C.MSG_SELECT_SUM:
				if header.is_empty():
						header = "Select material(s)"
				# live sum validation: the Confirm button stays enabled
				# only while the core would accept the current pick set
				var sum_state: Dictionary = DuelMessages.validate_sum(_pick_prompt, _pick_indices)
				note = str(sum_state.get("note", "")) \
								+ (" - Confirm summons/special summons" if bool(sum_state.get("valid", false)) else "")
				if header.is_empty():
						header = "Select material(s)"
		if header.is_empty():
				header = "Select cards"
		popup.show_pick_status(
						header,
						_pick_indices.size(),
						int(_pick_prompt["min"]),
						bool(_pick_prompt["cancelable"]),
						note,
						_action_card_art()
		)


## ROUND 28 - the SELECT_CARD thumbnail popup: opens whenever the pick
## set contains cards that CANNOT be clicked on the 3D board - deck /
## grave / extra deck / banished cards, or the far side's hand. Those
## are exactly the selects the 3D glow flow alone cannot answer ("when
## asking for a selection from deck or grave ... cannot select deck
## cards directly"). Pure field / own-hand picks keep the glow flow
## (the popup would only duplicate it). The popup sits NEAR the
## selectable cards' own board spot (a pile's tile / the hand strip)
## and never covers the acting player's hand.
func _open_select_popup(prompt: Dictionary) -> void:
		if popup == null or not is_instance_valid(popup) or view == null:
				return
		var cards: Array = prompt["cards"]
		if cards.is_empty():
				return
		# ROUND 44: the ATTACK-TARGET select (the engine's "Select an
		# attack target" hint) never opens the popup - the targets are
		# the opponent's glowing, clickable field cards; clicking them
		# on the 3D board IS the pick ("why popup shown to select attack
		# a card?..remove it").
		if _select_hint_text().to_lower().contains("attack target"):
				return
		_inject_card_states(cards)
		var pane_size := viewport_pane.size
		var needs_popup := false
		var anchor_sum := Vector2.ZERO
		for ref in cards:
				var con := int(ref.get("con", 0))
				var loc := int(ref.get("loc", 0)) & ~C.LOCATION_OVERLAY
				if loc in [C.LOCATION_DECK, C.LOCATION_GRAVE,
								C.LOCATION_REMOVED, C.LOCATION_EXTRA]:
						needs_popup = true
				elif loc == C.LOCATION_HAND and con != view.perspective:
						needs_popup = true
				if loc == C.LOCATION_HAND:
						# hands have no zone tile - anchor on the hand band
						# (bottom strip for the near side, top for the far)
						if con == view.perspective:
								anchor_sum += Vector2(pane_size.x * 0.5, pane_size.y * 0.88)
						else:
								anchor_sum += Vector2(pane_size.x * 0.5, pane_size.y * 0.12)
				else:
						anchor_sum += view.pile_pane_point(con, loc, pane_size)
		if not needs_popup:
				return
		var anchor := anchor_sum / float(cards.size())
		var title := _select_hint_text()
		if title.is_empty():
				title = "Select cards"
		var responder := int(prompt.get("player", 0))
		var who := _side_name(responder)
		if duel_mode == C.MODE_SELF:
				title = "%s: %s" % [who, title]
		popup.open_select(
						cards,
						int(prompt.get("min", 1)),
						int(prompt.get("max", 1)),
						bool(prompt.get("cancelable", false)),
						_chain_side_names(),
						title,
						anchor,
						_acting_hand_band(),
						"Click thumbnails to pick - Confirm sends; the 3D board picks the same cards",
						_action_card_art()
		)


## ROUND 30 - the multi-round release selection (SELECT_UNSELECT_CARD):
## ritual tributes, kaiju-style releases ... The core asks ONE card at a
## time: pick (click a selectable card) -> it re-asks with that card
## moved to the picked list (click it again to take it back out); the
## Finish button (or Esc) ends the selection when the core allows it.
## One combined list (select cards first, then already-picked cards) is
## exactly how the core indexes the [1][index] answer.
var _unselect_prompt := {}
var _unselect_entries: Array = []
var _unselect_pick_glow: Array = []   # board-glow subset (select cards)


func _present_unselect_prompt(prompt: Dictionary) -> void:
		_unselect_prompt = prompt
		var cards: Array = prompt.get("cards", [])
		var picked: Array = prompt.get("unselect_cards", [])
		_unselect_entries = cards.duplicate(true)
		for i in picked.size():
				var e: Dictionary = (picked[i] as Dictionary).duplicate()
				e["picked"] = true
				_unselect_entries.append(e)
		_inject_card_states(_unselect_entries)
		# the still-selectable cards glow on the board (picking a glowing
		# card answers the round); picked cards sit at their place and
		# answer from the popup (or the board glow below)
		_unselect_pick_glow = _unselect_entries
		if view != null:
				view.set_selectable_cards(_unselect_pick_glow)
		var min_n := int(prompt.get("min", 0))
		var max_n := int(prompt.get("max", 0))
		var can_finish: bool = bool(prompt.get("finishable", false)) \
						or bool(prompt.get("cancelable", false))
		var header := _select_hint_text()
		if header.is_empty():
				header = "Select cards to tribute / release"
		var note := "Click a card to pick it - picked cards click back off"
		if can_finish:
				note += ". Finish when ready"
		# ROUND 44: the ONE popup carries the whole flow - its strip (the
		# thumbnails) IS the pick UI; no pick-status bar stacks behind it
		if popup != null and is_instance_valid(popup):
				var responder := int(prompt.get("player", 0))
				var title := header
				if duel_mode == C.MODE_SELF:
						title = "%s: %s" % [_side_name(responder), header]
				popup.open_unselect_pick(
								_unselect_entries, min_n, max_n, can_finish,
								title,
								note,
								_action_card_art())


## One unselect round answered from either the 3D board glow or the
## popup: [1][global index] - the engine toggles that card and re-asks.
func _on_unselect_entry(global_index: int) -> void:
		if _unselect_prompt.is_empty():
				return
		_clear_prompt_ui()
		driver.respond_bytes(DuelMessages.resp_unselect_card(global_index))


## Finish / cancel the unselect selection: -1 (the core accepts it
## when finishable or cancelable).
func _on_unselect_finish() -> void:
		if _unselect_prompt.is_empty():
				return
		_clear_prompt_ui()
		driver.respond_i32(-1)


## ROUND 44: the acting card's small thumbnail for the popup title chip
## (null when none is being acted on). Uses the BLOCKING art fetch - the
## art (or the cover) is ready before the prompt shows.
func _action_card_art() -> Texture2D:
		if _action_card_code == 0:
				return null
		return CardThumbnailLoader.get_texture_small_blocking(_action_card_code)


## The acting player's hand band in pane space (the BOTTOM strip after
## the view swing): popups must never cover it ("popup of selection ...
## covering its hand cards, so not able to select hand cards").
func _acting_hand_band() -> Rect2:
		var pane := viewport_pane.size
		# the near hand occupies the bottom ~quarter of the pane
		return Rect2(pane.x * 0.18, pane.y * 0.76, pane.x * 0.64, pane.y * 0.24)


## Popup entry toggled - mirror it into the pick set + the 3D picked glow.
func _on_popup_selection_toggled(index: int, selected: bool) -> void:
		if _pick_prompt.is_empty():
				return
		var max_n := int(_pick_prompt["max"])
		if selected:
				if index not in _pick_indices and _pick_indices.size() < max_n:
						_pick_indices.append(index)
		else:
				_pick_indices.erase(index)
		_mirror_picked_on_board()
		_update_pick_panel()


## One pick toggle from EITHER the 3D board or the popup - a single
## shared path (min / max / auto-confirm rules live here).
func _toggle_pick_index(index: int) -> void:
		if _pick_prompt.is_empty():
				return
		var max_n := int(_pick_prompt["max"])
		var was := index in _pick_indices
		if was:
				_pick_indices.erase(index)
		else:
				if _pick_indices.size() >= max_n:
						return
				_pick_indices.append(index)
		if popup != null and is_instance_valid(popup) \
						and popup.is_open():
				popup.set_entry_selected(index, not was)
		_mirror_picked_on_board()
		_update_pick_panel()
		if _pick_indices.size() == max_n and max_n == int(_pick_prompt["min"]):
				_on_prompt_confirm()


func _mirror_picked_on_board() -> void:
		if view == null or _pick_prompt.is_empty():
				return
		var cards: Array = _pick_prompt["cards"]
		var refs: Array = []
		for idx in _pick_indices:
				if idx >= 0 and idx < cards.size():
						refs.append(cards[idx])
		view.set_picked_cards(refs)


# ============================================================
# PROMPT TEXT (decoded descriptions / select hints)
# ============================================================

## The latest HINT_SELECTMSG decoded through the card string tables
## ("Select cards to destroy", ...) - the engine sends it right before
## the select it explains.
var _last_select_hint := ""

## Decoded question text for a YESNO / EFFECTYN / OPTION prompt (the
## prompt's own `desc` number, with the card's name substituted).
func _desc_question(prompt: Dictionary) -> String:
		var desc := int(prompt.get("desc", 0))
		if desc == 0:
				return ""
		return CardDatabase.decode_description(desc, int(prompt.get("code", 0)))

## The tracked HINT_SELECTMSG text (cleared when the prompt it
## explains was answered).
func _select_hint_text() -> String:
		return _last_select_hint

## A note line for option buttons: what to do + whose decision it is.
func _hint_note(prompt: Dictionary) -> String:
		return "%s's decision - pick the option you want" \
						% _side_name(int(prompt.get("player", 0)))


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
		if card == null or not is_instance_valid(card):
				return
		if on:
				# hidden cards are never peeked at (only the top card of public
				# piles and visible hand / board cards preview)
				if card.preview_ok:
						_show_in_preview_card(card)
				# ROUND 44: the contextual action box follows the HOVER for
				# the HAND and FIELD cards (monster / spell zones) - it
				# appears TOP-CENTERED over the card and leaves with the
				# hover (a grace keeps it open while the pointer travels
				# INTO it to click an action). It is NEVER click-toggled
				# anymore (the user's "in any options box in general,
				# should not visibility toggled by click"), it carries NO
				# card thumbnail and its height is FIXED (the icon row
				# only). Pile tops keep their click context menu.
				if not _replay_mode and card.loc in [C.LOCATION_HAND,
								C.LOCATION_MZONE, C.LOCATION_SZONE]:
						_open_action_box(card)
				return
		# hover OFF: the box closes after the grace unless the
		# pointer is INSIDE the box (moving up into it to click)
		if _hover_action_card == card:
				_schedule_action_box_close()


## ROUND 38/44: opens (or refreshes) the hover action box at the card's
## TOP-CENTER. Only the engine's currently-allowed actions are offered
## (the same list for hand and field cards - the idle / battle prompt's
## own lists); no framed card image anywhere.
func _open_action_box(card: DuelCardView) -> void:
		var actions := _build_card_actions(card)
		if actions.is_empty():
				_close_action_box()
				return
		_hover_close_gen += 1  # cancels any pending grace close
		var pos := view.card_top_pane(card, viewport_pane.size)
		action_panel.open(card, actions, pos)
		_hover_action_card = card


## The grace close: 0.25 s later the box closes UNLESS a newer hover
## re-opened it (the generation counter) or the pointer sits INSIDE the
## box (traveling up from the card to click an action).
func _schedule_action_box_close() -> void:
		_hover_close_gen += 1
		var gen := _hover_close_gen
		get_tree().create_timer(0.25).timeout.connect(func() -> void:
				if gen != _hover_close_gen:
						return  # canceled: the card was hovered again
				if action_panel != null and action_panel.is_open() \
								and _pointer_in(action_panel):
						# the pointer rests IN the box: keep it open,
						# re-arm so leaving the box closes it
						_schedule_action_box_close()
						return
				_close_action_box()
		)


## True when the window pointer currently sits inside the control.
func _pointer_in(control: Control) -> bool:
		var rect := control.get_global_rect()
		return rect.has_point(control.get_global_mouse_position())


func _close_action_box() -> void:
		_hover_action_card = null
		if action_panel != null and action_panel.is_open():
				action_panel.close()


## Preview with LIVE duel values (round 29): hovering / focusing a duel
## card merges the database row with the engine's live query values so
## ATK / DEF / level / race / attribute / type changes show on the
## preview with their color rules (green / red / dark).
func _show_in_preview_card(v: DuelCardView) -> void:
		var data := CardDatabase.get_card(v.code)
		if data.is_empty():
				data = {"id": v.code, "name": "Card %d" % v.code, "desc": "", "type": 0,
								"attribute": 0, "race": 0, "level": 0, "atk": 0, "def": 0}
		var live := {}
		if driver != null and driver.state != null:
				var card := driver.state.get_card(v.con, v.loc, v.seq)
				if card != null and not card.live.is_empty():
						live = card.live.duplicate()
						live["hints"] = card.hints.duplicate()
						# ROUND 32: where the card physically SITS - the
						# preview needs it to know a trap is currently
						# summoned AS a monster (trap monsters keep the
						# trap type bit while standing in a monster zone:
						# Silhouhatte Trick / Embodiment of Apophis) and to
						# render the counter badges from the live counters
						live["loc"] = v.loc
						live["pos"] = card.pos
		preview.update_preview(data, live)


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
		# the multi-round release selection: a click IS the answer
		if not _unselect_prompt.is_empty():
				var gi := _find_card_ref_index(_unselect_entries, card.con, card.loc,
								card.seq, card.code)
				if gi >= 0:
						_on_unselect_entry(gi)
				return
		# pile top card: same menu as the pile tile
		if card.loc in [C.LOCATION_DECK, C.LOCATION_GRAVE, C.LOCATION_REMOVED, C.LOCATION_EXTRA]:
				var pos := view.world_to_pane(card, viewport_pane.size)
				_open_pile_menu(card.con, card.loc, pos)
				return
		# ROUND 44: the contextual box is HOVER-driven for EVERY card
		# (hand + field) - a click no longer toggles it ("in any options
		# box in general, should not visibility toggled by click"); the
		# pick / selection flows above are the only remaining click
		# actions on cards.
		return


func _on_selection_picked(card: DuelCardView) -> void:
		if _pick_prompt.is_empty() or view == null:
				return
		var cards: Array = _pick_prompt["cards"]
		var idx := _find_card_ref_index(cards, card.con, card.loc, card.seq, card.code)
		if idx == -1:
				return
		_toggle_pick_index(idx)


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
				popup.show_pick_status("Pick %s zone(s)" % count, _place_picks.size(), count, false,
								"", _action_card_art())


## A (downscaled) 3D card art finished loading - land it on the meshes.
func _on_small_thumbnail_loaded(code: int, texture: Texture2D) -> void:
		if view != null:
				view.on_small_thumbnail_loaded(code, texture)


# ============================================================
# CARD ACTION PANEL (hover_on style) + PILE MENUS
# ============================================================

## Available commands for a card, derived from the LIVE prompt
## straight out of the driver (never a stale copy - the engine is the
## single source of what is allowed right now). Includes the FULL idle
## command set: summon, special summon (extra deck), set monster, set
## spell/trap, reposition, activate - plus attack in battle phase.
## ROUND 38: the "View" action is RETIRED (its faceup_icon left the
## action box per the user's request - hovering previews the card), and
## "Change position" carries the flip-summon icon.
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
								"repos", "Change position", prompt.get("repositionable", []), card))
				actions.append_array(_actions_from_list("activate", "Activate",
								"activate", "Activate effect", prompt.get("chains", []), card))
		elif pid == C.MSG_SELECT_BATTLECMD:
				actions.append_array(_actions_from_list("attack", "Attack",
								"attack", "Attack", prompt.get("attackable", []), card))
				actions.append_array(_actions_from_list("activate_battle", "Activate",
								"activate", "Activate effect", prompt.get("chains", []), card))
		# ROUND 38: no "View" action anymore (faceup_icon.png left the
		# box; hovering previews the card through the preview panel)
		return actions


func _actions_from_list(action_id: String, label: String, icon: String,
				tooltip: String, refs: Array, card: DuelCardView) -> Array:
		var out: Array = []
		for i in refs.size():
				var ref: Dictionary = refs[i]
				if _ref_matches_card(ref, card):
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


## Match an engine card reference (idlecmd list entry, select list
## entry) to a clicked card view. The slot (con, loc, seq) is the
## primary key; ROUND 28 also accepts a same-controller same-location
## CODE match as a fallback so a drifted mirror slot never attaches
## one card's actions to another card (the reported "trap shows the
## summon action of the monster next to it"). The engine's code is
## authoritative and identical cards share actions either way.
func _ref_matches_card(ref: Dictionary, card: DuelCardView) -> bool:
		if int(ref.get("con", -1)) == card.con and int(ref.get("loc", -1)) == card.loc \
						and int(ref.get("seq", -1)) == card.seq:
				return true
		var ref_code := int(ref.get("code", 0))
		var card_code: int = card.code
		return ref_code != 0 and card_code != 0 and ref_code == card_code \
						and int(ref.get("con", -1)) == card.con and int(ref.get("loc", -1)) == card.loc


## Index of the {con, loc, seq} card reference inside a parsed select
## list, -1 when the clicked card is not part of that list. Falls back
## to a same-controller same-location CODE match (mirror drift guard -
## answering with the engine's list index for the RIGHT card).
func _find_card_ref_index(refs: Array, con: int, loc: int, seq: int, code: int = 0) -> int:
		for i in refs.size():
				var ref: Dictionary = refs[i]
				if int(ref.get("con", -1)) == con and int(ref.get("loc", -1)) == loc \
								and int(ref.get("seq", -1)) == seq:
						return i
		if code != 0:
				for i in refs.size():
						var ref2: Dictionary = refs[i]
						if int(ref2.get("code", 0)) == code and int(ref2.get("con", -1)) == con \
										and int(ref2.get("loc", -1)) == loc:
								return i
		return -1


## Pile context: NOT a card list - "View ..." (plus "Activate" when
## the live idle / battle prompt lists activatable cards sitting in THIS
## pile - round 29: the glowing piles open straight into the activation
## popup). Then the popup shows the horizontal card scroll.
func _open_pile_menu(con: int, loc: int, pos: Vector2) -> void:
		if driver == null:
				return
		var pile_name: String = {
						C.LOCATION_DECK: "Deck", C.LOCATION_GRAVE: "Graveyard",
						C.LOCATION_REMOVED: "Banished", C.LOCATION_EXTRA: "Extra deck",
		}.get(loc, "Pile")
		var count: int = (driver.state.zones[con][loc] as Array).size()
		var side := opponent_nickname if con == 1 else local_nickname
		var entries: Array = []
		var activatables := _pile_activatables(con, loc)
		if not activatables.is_empty():
				entries.append({"id": "activate_pile", "label": "Activate (%d)" % activatables.size(),
								"tooltip": "Activate one of the activatable cards in this pile"})
		entries.append({"id": "view_pile", "label": "View %s (%d)" % [pile_name, count]})
		context_menu.open({"con": con, "loc": loc}, entries, pos,
						"%s - %s" % [pile_name, side])


## The activatable chain entries of the LIVE idle / battle prompt that
## sit in one pile: [{code, con, loc, seq, chain_index, status}].
func _pile_activatables(con: int, loc: int) -> Array:
		if driver == null or driver.state == null:
				return []
		var prompt := {}
		if not _idle_prompt.is_empty():
				prompt = _idle_prompt
		elif not _battle_prompt.is_empty():
				prompt = _battle_prompt
		if prompt.is_empty():
				return []
		var chains: Array = prompt.get("chains", [])
		var out: Array = []
		for i in chains.size():
				var ref: Dictionary = chains[i]
				if int(ref.get("con", -1)) == con \
								and (int(ref.get("loc", 0)) & ~C.LOCATION_OVERLAY) == loc:
						var entry: Dictionary = ref.duplicate()
						entry["chain_index"] = i
						out.append(entry)
		return out


## The pile activation popup's Confirm: answer the live idle / battle
## prompt with the picked chain entry (idle: command 5; battle:
## command 0 - the same codes the action panel uses).
func _on_pile_activation_confirmed(chain_index: int) -> void:
		if chain_index < 0:
				return
		if not _idle_prompt.is_empty():
				driver.respond_command(5, chain_index)
		elif not _battle_prompt.is_empty():
				driver.respond_command(0, chain_index)
		else:
				return
		_clear_prompt_ui()


## Opens the activation popup for one pile (context menu entry).
func _open_pile_activation(con: int, loc: int) -> void:
		if popup == null or not is_instance_valid(popup):
				return
		var activatables := _pile_activatables(con, loc)
		if activatables.is_empty():
				return
		_inject_card_states(activatables)
		var pile_name: String = {
						C.LOCATION_DECK: "deck", C.LOCATION_GRAVE: "graveyard",
						C.LOCATION_REMOVED: "banished zone", C.LOCATION_EXTRA: "extra deck",
		}.get(loc, "pile")
		var whose := _side_name(con)
		popup.open_activation_pick(activatables,
						"Activate from %s's %s" % [whose, pile_name],
						"Pick ONE card - it activates immediately")


func _on_context_action(action_id: String, card) -> void:
		if action_id == "view":
				if card is DuelCardView:
						_show_in_preview((card as DuelCardView).code)
				return
		if action_id == "view_pile":
				_open_pile_viewer(int(card["con"]), int(card["loc"]))
				return
		if action_id == "activate_pile":
				_open_pile_activation(int(card["con"]), int(card["loc"]))
				return
		var parts := action_id.split(":")
		if parts.size() != 2:
				return
		# ROUND 44: the acting card rides along - the "selection ... to
		# ..." popups that follow this action carry its thumbnail beside
		# their title (the player never loses the card they are acting on)
		if card is DuelCardView:
				_action_card_code = (card as DuelCardView).code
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
		# owner (known_face still reveals the cards whose identity the
		# engine showed us); the extra deck is known to whoever's
		# perspective is ACTIVE right now (round 32: keyed on
		# view.perspective, not local_player - in self mode the view
		# swings between sides and each side knows ITS OWN extra deck,
		# not the far side's: A's extra must not show faces to B, and
		# B's own extra must show faces to B)
		var show_faces := loc == C.LOCATION_GRAVE or loc == C.LOCATION_REMOVED \
						or (loc == C.LOCATION_EXTRA and con == view.perspective)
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


## ROUND 41/42: shows / hides one side's thinking bubble (the engine
## awaits that side's response).
func _set_thinking(p: int, on: bool) -> void:
		for side in 2:
				var bub := _thinking_bubbles.get(side) as PanelContainer
				if bub == null:
						continue
				if side == p and on:
						bub.visible = true
						continue
				bub.visible = false
				var dots: Array = _thinking_dots.get(side, [])
				for dot in dots:
						(dot as Label).modulate = Color(1, 0.85, 0.4, 0.0)


## ROUND 38: the LP plate refresh - NO tween (the user's no-extra-tweens
## rule): the bar snaps to the live value. ROUND 41/42: the rich delta
## line is RETIRED - the plate keeps a plain LP number (the last change
## rides the per-event sounds + the banner instead).
func _animate_lp() -> void:
		if driver == null or driver.state == null:
				return
		for p in 2:
				var target: int = driver.state.lp[p]
				var bar := lp_bars[p] as ProgressBar
				bar.value = float(target)
				var label := lp_labels[p] as RichTextLabel
				if label == null:
						continue
				label.clear()
				label.append_text("%d LP" % target)
				_lp_shown[p] = target


## ROUND 38: records one LP change for the rich line (the why text rides
## the message kind). Called from _play_event's LP family.
func _note_lp_change(p: int, delta: int, why: String) -> void:
		_lp_delta[p] = delta
		_lp_delta_why[p] = why


func _on_status_text(text: String) -> void:
		if status_label != null:
				status_label.text = text


# ============================================================
# PLAYER STATE POPUP (round 29 - avatar click)
# ============================================================

var _player_state_popup: PanelContainer


## ROUND 29: the plate / avatar click opens the player's NON-DEFAULT
## states with reasons: first-turn attack ban (duel rule), draw count
## this turn (with the causing card), summons used, attacks declared,
## the engine's own player hints (PHINT_DESC - "cannot attack" style
## ongoing restrictions) and the negated / forbidden field cards.
func _open_player_state_popup(p: int) -> void:
		if driver == null or driver.state == null:
				return
		if _player_state_popup != null and is_instance_valid(_player_state_popup):
				_player_state_popup.queue_free()
				_player_state_popup = null
		var s := driver.state
		var lines: Array[String] = []

		# turn / phase framing
		var turn_line := "%s's turn" % _side_name(s.turn_player) if s.turn_player == p \
						else "Waiting - it is %s's turn" % _side_name(s.turn_player)
		lines.append(turn_line + " - " + C.PHASE_NAMES.get(s.phase, "...")
						+ " (turn %d)" % (int(s.turn_count / 2.0) + 1))

		# first turn: no attacks unless the duel allows attack-first
		if s.turn_count == 1 and s.turn_player == p \
						and (s.flags & C.DUEL_ATTACK_FIRST_TURN) == 0:
				lines.append("Cannot attack - it is the FIRST TURN of the duel (duel rule)")

		# draw count this turn (default = 1)
		if s.turn_draws[p] != 1:
				var reason := " (normally 1 per turn)"
				if int(s.turn_draw_code) != 0:
						reason = " - by %s" % _card_name(int(s.turn_draw_code))
				lines.append("Normal draw count this turn: %d%s" % [s.turn_draws[p], reason])

		# summons
		if s.turn_summons[p] > 0:
				lines.append("Normal Summon already used this turn (duel rule)")
		if s.turn_spsummons[p] > 0:
				lines.append("Special summons this turn: %d" % s.turn_spsummons[p])

		# attacks
		if s.turn_attacks[p] > 0:
				lines.append("Attacks declared this turn: %d" % s.turn_attacks[p])

		# engine player hints (ongoing restrictions from card effects)
		for value in s.player_hints[p]:
				var hint_text := CardDatabase.decode_description(int(value))
				if not hint_text.is_empty():
						lines.append("\u2022 " + hint_text)

		# negated / forbidden cards among the player's field cards
		for loc_f in [C.LOCATION_MZONE, C.LOCATION_SZONE]:
				for card in s.zones[p][loc_f]:
						if card == null:
								continue
						var status := int(card.live.get("status", 0))
						if (status & C.STATUS_DISABLED) != 0:
								lines.append("%s - its effects are negated" % _card_name(card.code))
						elif (status & C.STATUS_FORBIDDEN) != 0:
								lines.append("%s - cannot be used" % _card_name(card.code))

		if lines.size() == 1:
				lines.append("No non-default states - everything is normal")

		# build the popup panel near the plate (p=1 = top-left, p=0 top-right)
		var popup := PanelContainer.new()
		var style := StyleBoxFlat.new()
		style.bg_color = Color(0.04, 0.045, 0.06, 0.94)
		style.set_corner_radius_all(8)
		style.set_border_width_all(1)
		style.border_color = Color(1.0, 0.82, 0.35, 0.6)
		popup.add_theme_stylebox_override("panel", style)
		popup.z_index = 60
		var margin := MarginContainer.new()
		margin.add_theme_constant_override("margin_left", 14)
		margin.add_theme_constant_override("margin_top", 12)
		margin.add_theme_constant_override("margin_right", 14)
		margin.add_theme_constant_override("margin_bottom", 12)
		popup.add_child(margin)
		var box := VBoxContainer.new()
		box.add_theme_constant_override("separation", 4)
		margin.add_child(box)
		var title := Label.new()
		title.text = "%s - states" % _plate_name(p)
		title.add_theme_font_size_override("font_size", 15)
		title.modulate = Color(1.0, 0.9, 0.6)
		box.add_child(title)
		for line in lines:
				var lbl := Label.new()
				lbl.text = line
				lbl.add_theme_font_size_override("font_size", 12)
				lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
				lbl.custom_minimum_size = Vector2(280, 0)
				box.add_child(lbl)
		var close_btn := Button.new()
		close_btn.text = "Close"
		close_btn.pressed.connect(func() -> void:
				popup.queue_free()
				_player_state_popup = null
		)
		box.add_child(close_btn)
		popup.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT if p == 0 else Control.PRESET_TOP_LEFT)
		popup.offset_left = -330.0 if p == 0 else 10.0
		popup.offset_right = -10.0 if p == 0 else 330.0
		popup.offset_top = 44.0
		popup.grow_horizontal = Control.GROW_DIRECTION_BEGIN if p == 0 else Control.GROW_DIRECTION_END
		viewport_pane.add_child(popup)
		_player_state_popup = popup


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
		# ROUND 41: the win / lose stingers
		if verdict != "It's a draw":
				AudioManager.play_duel("win" if result["winner"] == driver.local_player else "lose")
		var reason_text: String = C.WIN_REASONS.get(int(result["reason"]), "")
		# ROUND 34: an explicit DRAW state - the engine's draw verdict
		# (winner 2 / level duel) keeps the "It's a draw" verdict and
		# gets its own reason text instead of an empty one
		if int(result["winner"]) == 2 and reason_text.is_empty():
				reason_text = "the duel ended in a draw"
		# ROUND 32: an effect win NAMES the winning card (Exodia-style)
		var win_cause := int(result.get("win_cause", 0))
		if int(result["reason"]) == 3 and win_cause != 0:
				reason_text += " - %s" % _card_name(win_cause)
		var lp_line := ""
		if driver != null and driver.state != null:
				lp_line = "Final LP - %s: %d, %s: %d" % [
								local_nickname, int(driver.state.lp[0]),
								opponent_nickname, int(driver.state.lp[1])]
		result_label.text = "%s\n%s\n%s" % [verdict, reason_text, lp_line]
		# ROUND 38: replay playback hides the record save row (the replay
		# IS the record - nothing to save)
		if result_save_row != null:
				result_save_row.visible = not _replay_mode
				record_status.visible = not _replay_mode
		if _replay_mode:
				result_label.text = "%s\n%s\n%s\nREPLAY FINISHED" % [verdict, reason_text, lp_line]
		# the EDOPro-style record prompt: save (rename) or discard
		_record_discarded = false
		result_save_edit.text = ""
		result_save_edit.placeholder_text = "Duel record %s" % Time.get_datetime_string_from_system().replace(":", "-")
		record_status.text = "Save the duel record (every action, cards by name and passcode) or discard it."
		result_banner.visible = true


## ROUND 32 - the record save/discard prompt handlers.
func _on_save_record_pressed() -> void:
		if driver == null or driver.history == null:
				record_status.text = "No record available for this duel."
				return
		var rec_name := result_save_edit.text.strip_edges()
		if rec_name.is_empty():
				rec_name = result_save_edit.placeholder_text
		var path: String = driver.history.save_as(rec_name)
		if path.is_empty():
				record_status.text = "Saving the record failed."
		else:
				record_status.text = "Record saved: %s (user://history)" % path.get_file()


func _on_discard_record_pressed() -> void:
		_record_discarded = true
		record_status.text = "Record discarded."


# ============================================================
# INPUT (keyboard focus + transitions, menus)
# ============================================================

## ROUND 32 - surrender: end the duel now with the surrender finish
## state (the finish panel then offers the record save/discard).
## ROUND 38: replays cannot surrender - the record owns the duel.
func _on_surrender_pressed() -> void:
		if _replay_mode:
				return
		if driver == null or not driver.running:
				return
		driver.surrender()


## Shows / hides the duel debug console (also the top-right Debug
## button).
func _toggle_debug_panel() -> void:
		if debug_panel == null:
				return
		debug_panel.toggle()


## Keyboard routing through _unhandled_input (NOT _unhandled_key_input:
## that one only fires along the GUI FOCUS chain - with no control
## focused, NONE of the duel keys reached the scene: F12 never opened
## the debug console, Tab / arrows / Enter / B / M / E / Esc were all
## dead until some 2D button happened to be clicked first).
func _unhandled_input(event: InputEvent) -> void:
		if event is InputEventKey and event.pressed and not event.echo \
						and event.keycode == KEY_F12:
				_toggle_debug_panel()
				get_viewport().set_input_as_handled()
				return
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
								elif not _unselect_prompt.is_empty():
										# release selection: -1 finishes when the core
										# allows it (finishable / cancelable)
										if bool(_unselect_prompt.get("finishable", false)) \
														or bool(_unselect_prompt.get("cancelable", false)):
												driver.respond_i32(-1)
												_clear_prompt_ui()
										else:
												_on_status_text("Pick a card first - this selection cannot be cancelled")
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
		# ROUND 41: back to the menu's own music context
		AudioManager.play_context("main_menu")
		# keep the wallpaper layer alive across the scene switch (same
		# pattern as the Home menu)
		var layer := get_node_or_null("WallpaperLayer") as Control
		if layer != null and is_instance_valid(layer):
				layer.reparent(get_tree().root)
				get_tree().root.move_child(layer, 0)
		get_tree().change_scene_to_file(HOME_SCENE)
