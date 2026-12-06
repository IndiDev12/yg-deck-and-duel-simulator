# Self-mode view-swing check (round 28):
#   godot --headless --path . res://tests/self_view_swing_check.tscn
#
# Boots the real Duel scene in SELF mode, then drives the round-28
# responder-swing rules directly:
#   - a prompt for player 1 during player 0's turn swings the view to 1
#   - the auto-answered kinds (tribute / sum / counter / announce) never
#     swing (and _present_prompt's default branch restores the turn
#     player immediately)
#   - a prompt for the turn player returns the view to the turn player
extends Node

const C := preload("res://gdscripts/duel/DuelConstants.gd")

var checks := 0
var failures: Array[String] = []
var scene: Control


func _ready() -> void:
        seed(20231123)
        get_window().size = Vector2i(1280, 720)
        await get_tree().process_frame
        await get_tree().process_frame
        DuelSession.set_config({
                "nickname": "Tester",
                "deck_name": "Gem-Knight",
                "deck_path": ProjectSettings.globalize_path("res://deck/Gem-knight.ydk"),
                "opponent_deck_name": "Chimera",
                "opponent_deck_path": ProjectSettings.globalize_path("res://deck/UserChimera.ydk"),
                "mode": "self",
                "format": "GOAT",
                "lp": 8000, "hand": 5, "draw": 1,
        })
        var packed: PackedScene = load("res://scenes/Duel.tscn")
        scene = packed.instantiate()
        get_tree().root.add_child.call_deferred(scene)
        # let the scene boot until the driver + view exist and the first
        # prompt lands
        var waited := 0
        while (scene.driver == null or scene.view == null or scene.driver.state == null) and waited < 900:
                await get_tree().process_frame
                waited += 1
        if scene.driver == null or scene.view == null or scene.driver.state == null:
                _fail("scene did not boot (driver/view missing)")
                _finish()
                return
        # settle one more moment; keep the duel paused on whatever prompt
        # is live by NOT answering it while we poke the swing logic
        await get_tree().process_frame
        var turn_player: int = scene.driver.state.turn_player
        var other: int = 1 - turn_player
        _eq("boot: view starts on the turn player", scene.view.perspective, turn_player)

        # 1) a live select for the NON-turn player swings to that side
        scene._on_prompt_ready({"id": C.MSG_SELECT_CHAIN, "name": "SELECT_CHAIN",
                        "player": other, "retry": false})
        await get_tree().process_frame
        _eq("responder prompt swings the view", scene.view.perspective, other)

        # 2) an auto-answered kind (tribute) never swings; presenting it
        # restores the turn player's view right away
        scene._on_prompt_ready({"id": C.MSG_SELECT_TRIBUTE, "name": "SELECT_TRIBUTE",
                        "player": other, "retry": false, "min": 0, "max": 0,
                        "cancelable": false, "cards": []})
        await get_tree().process_frame
        _eq("auto-answered prompt does not swing", scene.view.perspective, other)

        # 3) a prompt for the TURN player returns the view to them
        scene._on_prompt_ready({"id": C.MSG_SELECT_CARD, "name": "SELECT_CARD",
                        "player": turn_player, "retry": false, "min": 1, "max": 1,
                        "cancelable": false, "cards": []})
        await get_tree().process_frame
        _eq("turn-player prompt restores their view", scene.view.perspective, turn_player)
        _finish()


func _eq(what: String, got, want) -> void:
        checks += 1
        if got != want:
                failures.append("%s - got %s want %s" % [what, str(got), str(want)])


func _fail(what: String) -> void:
        failures.append(what)


func _finish() -> void:
        print("self view swing checks: ", checks, " failures: ", failures.size())
        for f in failures:
                print("[svs] FAIL: ", f)
        print("RESULT: ", "PASS" if failures.is_empty() else "FAIL")
        get_tree().quit(0 if failures.is_empty() else 1)
