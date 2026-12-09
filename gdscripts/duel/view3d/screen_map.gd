# screen_map.gd - SubViewport-to-pane screen mapping.
# Split out of duel_view_3d.gd (single-responsibility module; the
# root DuelView3D owns the state and delegates here - see the root
# header for the overall design notes).
class_name View3DScreenMap
extends RefCounted

var view: DuelView3D


func _init(v: DuelView3D) -> void:
                view = v


# ============================================================
# SCREEN MAPPING (action panel positioning)
# ============================================================
## Position of a card in the SubViewport's pixel space.
func _screen_pos(cview: DuelCardView) -> Vector2:
                if view.camera == null:
                                return Vector2.ZERO
                return view.camera.unproject_position(cview.global_position)


## Screen position + scale to convert SubViewport pixels into the
## container's pixels (the SubViewportContainer stretches us).
func world_to_pane(cview: DuelCardView, pane_size: Vector2) -> Vector2:
                var vp := view.get_viewport()
                if vp == null:
                                return pane_size * 0.5
                var vis := vp.get_visible_rect().size
                var sp := _screen_pos(cview)
                if vis.x <= 0 or vis.y <= 0:
                                return pane_size * 0.5
                return Vector2(sp.x / vis.x * pane_size.x, sp.y / vis.y * pane_size.y)


## ROUND 38: the pane point of a card's TOP-CENTER (the hand's contextual
## action box anchors there - a box floating right above the hovered
## card, horizontally centered on it). Works for any card pose: the
## offset rides the card's own transform (its up edge), so a standing
## hand card, a lying field card and a tilted pile top all land right.
func card_top_pane(cview: DuelCardView, pane_size: Vector2) -> Vector2:
                if view.camera == null or cview == null or not is_instance_valid(cview):
                                return pane_size * 0.5
                var vp := view.get_viewport()
                if vp == null:
                                return pane_size * 0.5
                var vis := vp.get_visible_rect().size
                if vis.x <= 0 or vis.y <= 0:
                                return pane_size * 0.5
                var top := cview.to_global(Vector3(0.0, DuelCardView.CARD_H * 0.5, 0.0))
                var sp := view.camera.unproject_position(top)
                return Vector2(sp.x / vis.x * pane_size.x, sp.y / vis.y * pane_size.y)


## Pane point for a pile slot (tile position projected).
func pile_pane_point(con: int, loc: int, pane_size: Vector2) -> Vector2:
                var vp := view.get_viewport()
                if vp == null or view.camera == null:
                                return pane_size * 0.5
                var world := view._stack_position(con, loc, 0, false)
                var sp := view.camera.unproject_position(world)
                var vis := vp.get_visible_rect().size
                if vis.x <= 0 or vis.y <= 0:
                                return pane_size * 0.5
                return Vector2(sp.x / vis.x * pane_size.x, sp.y / vis.y * pane_size.y)
