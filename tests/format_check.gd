# Headless format-layout check (Godot CLI):
#   godot --headless --path . res://tests/FormatCheck.tscn
#
# Boots the real Duel scene once per offered format and verifies the
# FORMAT-DRIVEN 3D ZONE GRID:
#   - monster / spell rows: 5 columns (3 in Speed Duel)
#   - left column:  field zone at the monster row depth, extra deck at
#     the BACK corner (behind the spell row), pendulum-left tile at the
#     spell row depth (Pendulum era only)
#   - right column: banished toward the center, graveyard at the monster
#     row depth, pendulum-right tile (Pendulum era only), deck at the
#     BACK corner
#   - Link formats: shared extra monster zones IN FRONT of the 4th
#     monster column (registered under both sides' mirrored slots), no
#     dedicated pendulum tiles
#   - the phase console (6 real 3D billboard buttons) and the centered
#     always-on-top pile counters exist in every format
extends Node

const DECK := "res://deck/Gem-knight.ydk"
const FORMATS := ["GOAT", "MR1", "MR3", "MR4", "MR5", "SPEED"]
const C := preload("res://gdscripts/duel/DuelConstants.gd")

var checks := 0
var failures: Array[String] = []

func _ready() -> void:
        seed(20231123)
        get_window().size = Vector2i(1280, 720)
        await get_tree().process_frame
        await get_tree().process_frame
        for fmt in FORMATS:
                await _boot_and_check(fmt)
        print("format checks: ", checks, " failures: ", failures.size())
        for f in failures:
                print("[fc] FAIL: ", f)
        print("RESULT: ", "PASS" if failures.is_empty() else "FAIL")
        await get_tree().process_frame
        get_tree().quit(0 if failures.is_empty() else 1)


func _boot_and_check(fmt: String) -> void:
        print("[fc] === format ", fmt, " ===")
        DuelSession.set_config({
                "nickname": "Tester",
                "deck_name": "Gem-Knight",
                "deck_path": ProjectSettings.globalize_path(DECK),
                "mode": "single",
                "format": fmt,
                "lp": 8000, "hand": 5, "draw": 1,
        })
        var packed: PackedScene = load("res://scenes/Duel.tscn")
        var scene: Control = packed.instantiate()
        get_tree().root.add_child.call_deferred(scene)
        await get_tree().process_frame
        await get_tree().process_frame
        await get_tree().process_frame
        await get_tree().process_frame
        var view: DuelView3D = scene.view
        if view == null or scene.driver == null:
                failures.append("%s: scene did not start" % fmt)
                scene.queue_free()
                return
        var layout: Dictionary = view.state.layout
        var cols := int(layout.get("monster_zones", 5))
        var pendulum := bool(layout.get("pendulum_zones", 0) > 0)
        var shared_pz := bool(layout.get("pendulum_shared", false))
        var emz := int(layout.get("extra_monster_zones", 0))

        _eq(fmt, "columns", cols, 3 if fmt == "SPEED" else 5)
        _eq(fmt, "pendulum tiles (layout)", int(layout.get("pendulum_zones", 0)),
                        2 if fmt == "MR3" else 0)
        _eq(fmt, "shared outer spell pendulum", int(shared_pz),
                        1 if fmt in ["MR4", "MR5"] else 0)
        _eq(fmt, "extra monster zones", emz, 2 if fmt in ["MR4", "MR5"] else 0)

        for p in 2:
                for i in cols:
                        _tile(view, fmt, "mzone %d" % i, p, C.LOCATION_MZONE, i, true)
                        _tile(view, fmt, "szone %d" % i, p, C.LOCATION_SZONE, i, true)
                _tile(view, fmt, "field zone", p, C.LOCATION_SZONE, 5, true)
                _tile(view, fmt, "extra pile", p, C.LOCATION_EXTRA, 0, true)
                _tile(view, fmt, "graveyard", p, C.LOCATION_GRAVE, 0, true)
                _tile(view, fmt, "deck pile", p, C.LOCATION_DECK, 0, true)
                _tile(view, fmt, "banished", p, C.LOCATION_REMOVED, 0, true)
                _tile(view, fmt, "pendulum-left", p, C.LOCATION_SZONE, 6, pendulum)
                _tile(view, fmt, "pendulum-right", p, C.LOCATION_SZONE, 7, pendulum)
                # the BACK corner piles sit BEHIND the spell row (|z| >
                # ROW_SZONE + half a zone), the graveyard IN FRONT of the
                # deck, the banished pile in front of the graveyard
                _z(fmt, "deck behind row", view, p, C.LOCATION_DECK, 3.20)
                _z(fmt, "extra behind row", view, p, C.LOCATION_EXTRA, 3.20)
                _z(fmt, "grave in front of deck", view, p, C.LOCATION_GRAVE, 1.30)
                _z(fmt, "banish in front of grave", view, p, C.LOCATION_REMOVED, 0.72)
                _z(fmt, "field at monster row depth", view, p, C.LOCATION_SZONE, 1.30, 5)
                if pendulum:
                        _z(fmt, "pendulum-left between field+extra", view, p,
                                        C.LOCATION_SZONE, 2.42, 6)
                        _z(fmt, "pendulum-right between grave+deck", view, p,
                                        C.LOCATION_SZONE, 2.42, 7)

        # LINK formats: the shared extra monster tiles sit IN FRONT of the
        # 4th monster column (x = the 4th column's x), registered under
        # BOTH sides' mirrored slots
        if emz > 0:
                var x4 := (3.0 - (cols - 1) * 0.5) * 1.06
                for con in 2:
                        for seq in [5, 6]:
                                var t: Dictionary = view._zone_tiles.get(
                                                "%d/%d/%d" % [con, C.LOCATION_MZONE, seq], {})
                                _eq(fmt, "em tile %d/%d present" % [con, seq],
                                                int(t.is_empty()), 0)
                                if not t.is_empty():
                                        var pos: Vector3 = (t["tile"] as MeshInstance3D).position
                                        _eq(fmt, "em tile %d at 4th column" % con,
                                                        absf(absf(pos.x) - x4) < 0.01, true)
                                        _eq(fmt, "em tile %d on center strip" % con,
                                                        absf(pos.z) < 0.01, true)
        else:
                for con in 2:
                        for seq in [5, 6]:
                                var t2: Dictionary = view._zone_tiles.get(
                                                "%d/%d/%d" % [con, C.LOCATION_MZONE, seq], {})
                                _eq(fmt, "no em tile %d/%d" % [con, seq],
                                                int(t2.is_empty()), 1)

        # the 3D phase console + the pile counters exist in every format
        _eq(fmt, "phase console built", int(view.phase_console != null), 1)
        _eq(fmt, "phase button count", view.phase_button_nodes.size(), 6)
        _eq(fmt, "pile counter count", view._pile_badges.size(), 8)
        for key in view._pile_badges:
                var badge: Label3D = view._pile_badges[key]
                _eq(fmt, "counter depth-test off", int(badge.no_depth_test), 1)
                _eq(fmt, "counter billboarded",
                                int(badge.billboard == BaseMaterial3D.BILLBOARD_ENABLED), 1)
                var zone: Array = view.state.zones[int((key as String).split("/")[0])] \
                                [int((key as String).split("/")[1])]
                _eq(fmt, "counter text live", badge.text.ends_with(str(zone.size())), true)
        scene.driver.shutdown()
        scene.queue_free()
        await get_tree().process_frame
        await get_tree().process_frame


func _tile(view: DuelView3D, fmt: String, what: String, p: int, loc: int, seq: int, expect: bool) -> void:
        var t: Dictionary = view._zone_tiles.get("%d/%d/%d" % [p, loc, seq], {})
        _eq(fmt, "%s tile present" % what, int(not t.is_empty()), int(expect))


func _z(fmt: String, what: String, view: DuelView3D, p: int, loc: int,
                expect_z: float, seq := 0) -> void:
        var t: Dictionary = view._zone_tiles.get("%d/%d/%d" % [p, loc, seq], {})
        if t.is_empty():
                failures.append("%s: %s tile missing" % [fmt, what])
                checks += 1
                return
        var pos: Vector3 = (t["tile"] as MeshInstance3D).position
        var want := Vector3(0, 0, expect_z) * (1.0 if p == 0 else -1.0)
        _eq(fmt, "%s (z=%.2f want %.2f)" % [what, pos.z, want.z],
                        absf(pos.z - want.z) < 0.02, true)
        _eq(fmt, "%s x side" % what, pos.x, -3.42 if loc == C.LOCATION_EXTRA
                        or (loc == C.LOCATION_SZONE and seq == 5)
                        or (loc == C.LOCATION_SZONE and seq == 6) else 3.42, 0.01)


func _eq(fmt: String, what: String, got, want, tol := -1.0) -> void:
        checks += 1
        var ok: bool
        if tol >= 0.0:
                ok = absf(float(got) - float(want)) <= tol
        else:
                ok = got == want
        if not ok:
                failures.append("%s: %s - got %s want %s" % [fmt, what, str(got), str(want)])
        elif int(OS.get_environment("FC_VERBOSE")) != 0:
                print("[fc] ok: ", fmt, " ", what)
