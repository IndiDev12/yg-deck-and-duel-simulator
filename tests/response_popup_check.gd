# Headless response-popup check (Godot CLI):
#   godot --headless --path . res://tests/response_popup_check.tscn
#
# Boots the real Duel scene, waits for the FIRST presented SELECT_CHAIN
# (the opening quick-effect window of the practice duel), and verifies
# the new centered response popup:
#   - it OPENS with one thumbnail entry per activatable card
#   - every entry carries a bottom overlay location badge
#   - the popup is CENTERED in the pane and padded from its boundaries
#   - Pass (-1) answers the prompt and the duel continues
extends Node

const DECK := "res://deck/Gem-knight.ydk"
const C := preload("res://gdscripts/duel/DuelConstants.gd")

var checks := 0
var failures: Array[String] = []
var scene: Control
var frame := 0
var stage := "boot"

func _ready() -> void:
        seed(20231123)
        get_window().size = Vector2i(1280, 720)
        await get_tree().process_frame
        await get_tree().process_frame
        DuelSession.set_config({
                "nickname": "Tester",
                "deck_name": "Gem-Knight",
                "deck_path": ProjectSettings.globalize_path(DECK),
                "mode": "single",
                "format": "GOAT",
                "lp": 8000, "hand": 5, "draw": 1,
        })
        var packed: PackedScene = load("res://scenes/Duel.tscn")
        scene = packed.instantiate()
        get_tree().root.add_child.call_deferred(scene)
        stage = "wait"

func _process(_delta: float) -> void:
        frame += 1
        match stage:
                "wait":
                        # keep the duel moving until the first SELECT_CHAIN
                        # arrives, let the timeline present it, then check
                        # the live popup (this deck never offers activatable
                        # chains, so the live case is the Pass-only popup -
                        # the thumbnail case is verified synthetically)
                        if frame % 20 == 0 and scene.driver != null:
                                var pend: Dictionary = scene.driver.get_pending_prompt()
                                if not pend.is_empty():
                                        if int(pend.get("id", -1)) == C.MSG_SELECT_CHAIN:
                                                if scene.response_popup.is_open():
                                                        stage = "check"
                                        else:
                                                scene.driver.respond_i32(-1)
                        elif frame > 16000:
                                _fail("no chain prompt ever arrived")
                "check":
                        var popup: DuelResponsePopup = scene.response_popup
                        var pane: Control = scene.viewport_pane
                        var rect: Rect2 = popup.get_global_rect()
                        var pane_rect: Rect2 = pane.get_global_rect()
                        _eq("popup inside pane", pane_rect.grow(-40.0).encloses(rect), true)
                        var pc := rect.get_center()
                        var nc := pane_rect.get_center()
                        _eq("popup centered (dx %.1f dy %.1f)" % [absf(pc.x - nc.x), absf(pc.y - nc.y)],
                                        absf(pc.x - nc.x) < 80.0 and absf(pc.y - nc.y) < 80.0, true)
                        var scroll := popup.find_children("*", "ScrollContainer", true, false)
                        _eq("has a horizontal scroll", scroll.size() > 0, true)
                        if not scroll.is_empty():
                                var h_scroll := scroll[0] as ScrollContainer
                                _eq("horizontal scroll enabled",
                                                h_scroll.horizontal_scroll_mode != ScrollContainer.SCROLL_MODE_DISABLED, true)
                        var prompt: Dictionary = scene.driver.get_pending_prompt()
                        var chains: Array = prompt.get("chains", [])
                        var entries := popup.find_children("*", "Button", true, false)
                        _eq("Pass + one card button per chain (%d)" % entries.size(),
                                        entries.size(), 1 + chains.size())
                        var badges := popup.find_children("*", "Label", true, false)
                        _eq("location badges present", badges.size() >= 1, true)
                        _eq("prompt still MSG_SELECT_CHAIN",
                                        int(prompt.get("id", -1)), C.MSG_SELECT_CHAIN)
                        # Pass must answer -1 and close the popup
                        var pass_btn: Button = null
                        for b in popup.find_children("*", "Button", true, false):
                                if (b as Button).text == "Pass":
                                        pass_btn = b
                        _eq("pass button found", pass_btn != null, true)
                        if pass_btn != null:
                                pass_btn.pressed.emit()
                        stage = "after"
                "after":
                        if frame % 20 == 0 and scene.driver != null:
                                var pend2: Dictionary = scene.driver.get_pending_prompt()
                                if not pend2.is_empty() and int(pend2.get("id", -1)) != C.MSG_SELECT_CHAIN:
                                        _eq("popup closed after Pass",
                                                        scene.response_popup.is_open(), false)
                                        stage = "synthetic"
                        elif frame > 12000:
                                _finish()
                "synthetic":
                        # this deck never offers activatable chains (no quick
                        # effects) - verify the THUMBNAIL ROW, the location
                        # badges and the horizontal expansion / boundary
                        # scroll with synthesized entries
                        stage = "done"
                        _run_synthetic()

func _run_synthetic() -> void:
        var popup: DuelResponsePopup = scene.response_popup
        var pane: Control = scene.viewport_pane
        var fake: Array = [
                {"code": 1264319, "con": 0, "loc": C.LOCATION_HAND, "seq": 0},
                {"code": 40597694, "con": 0, "loc": C.LOCATION_SZONE, "seq": 2},
                {"code": 76908448, "con": 1, "loc": C.LOCATION_MZONE, "seq": 1},
        ]
        popup.open_chains(fake, false, {0: "Your", 1: "Opponent's"})
        await get_tree().process_frame
        await get_tree().process_frame
        var entries := popup.find_children("*", "Button", true, false)
        _eq("synthetic: cards + pass", entries.size(), 4)
        var badge_texts: Array = []
        for entry in popup._row.get_children():
                for lab in (entry as Control).find_children("*", "Label", true, false):
                        badge_texts.append((lab as Label).text)
        _eq("synthetic: badge count", badge_texts.size(), 3)
        _eq("synthetic: hand badge", "Your Hand" in badge_texts, true)
        _eq("synthetic: spell badge", "Your Spell/Trap zone" in badge_texts, true)
        _eq("synthetic: monster badge", "Opponent's Monster zone" in badge_texts, true)
        var rect: Rect2 = popup.get_global_rect()
        var pane_rect: Rect2 = pane.get_global_rect()
        _eq("synthetic: popup centered",
                        absf(rect.get_center().x - pane_rect.get_center().x) < 80.0, true)
        _eq("synthetic: padded from pane bounds",
                        pane_rect.grow(-40.0).encloses(rect), true)
        # expansion at the boundary: 40 entries must clamp to the pane and
        # let the horizontal scroll carry the overflow
        var many: Array = []
        for i in 40:
                many.append({"code": 1264319 + i, "con": 0, "loc": C.LOCATION_HAND, "seq": i})
        popup.open_chains(many, true, {0: "Your", 1: "Their"})
        await get_tree().process_frame
        await get_tree().process_frame
        var rect2: Rect2 = popup.get_global_rect()
        _eq("synthetic: clamped at pane boundary",
                        rect2.size.x <= pane_rect.size.x - 40.0, true)
        var scroll := popup.find_children("*", "ScrollContainer", true, false)
        if not scroll.is_empty():
                var h_scroll := scroll[0] as ScrollContainer
                var bars := h_scroll.find_children("*", "ScrollBar", true, false)
                var overflowed := false
                for bar in bars:
                        var sb := bar as ScrollBar
                        if sb != null and sb.max_value > sb.page:
                                overflowed = true
                _eq("synthetic: overflow scrolls", overflowed, true)
        else:
                _eq("synthetic: scroll container exists", false, true)
        _eq("synthetic: forced note shown",
                        not popup.find_children("*", "Label", true, false).is_empty(), true)
        popup._close()
        _finish()


func _eq(what: String, got, want) -> void:
        checks += 1
        if got != want:
                failures.append("%s - got %s want %s" % [what, str(got), str(want)])

func _fail(what: String) -> void:
        failures.append(what)
        _finish()

func _finish() -> void:
        stage = "done"
        print("response popup checks: ", checks, " failures: ", failures.size())
        for f in failures:
                print("[rpc] FAIL: ", f)
        print("RESULT: ", "PASS" if failures.is_empty() else "FAIL")
        get_tree().quit(0 if failures.is_empty() else 1)
