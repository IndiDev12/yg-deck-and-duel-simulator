# home_menu.gd
# Root script of the Home main menu (scenes/Home.tscn): the game title,
# the three navigation buttons (Deck Editor / Duel Server / Quit) and
# the version footer.
#
# The wallpaper layer is attached at runtime by the WallpaperManager
# autoload as the FIRST child of this root (exactly like the DeckEditor
# root - no setup needed here), and every button click / hover sound is
# hooked automatically by the AudioManager autoload.
extends Control

const DECK_EDITOR_SCENE := "res://scenes/DeckEditor.tscn"
# the duel scene is prepared for the next round - until it exists the
# Start Duel confirmation just prints the config and warns
const DUEL_SCENE := "res://scenes/Duel.tscn"

# duel setup popup (instanced on first use, kept alive for re-opening)
const ServerSettingsDialogScene := preload("res://scenes/duel/ServerSettingsDialog.tscn")

@onready var menu_panel: PanelContainer = $Center/MenuPanel
@onready var title_label: Label = $Center/MenuPanel/Margin/Menu/Title
@onready var subtitle_label: Label = $Center/MenuPanel/Margin/Menu/Subtitle
@onready var deck_editor_button: Button = $Center/MenuPanel/Margin/Menu/Buttons/DeckEditor
@onready var duel_server_button: Button = $Center/MenuPanel/Margin/Menu/Buttons/DuelServer
@onready var quit_button: Button = $Center/MenuPanel/Margin/Menu/Buttons/Quit
@onready var version_label: Label = $Version

var _server_dialog: ServerSettingsDialog


func _ready() -> void:
        deck_editor_button.pressed.connect(_on_deck_editor_pressed)
        duel_server_button.pressed.connect(_on_duel_server_pressed)
        quit_button.pressed.connect(_on_quit_pressed)

        # theme-driven panel transparency + contrast, refreshed on theme
        # change (minimal Home version of DeckEditor._apply_theme_panelling)
        if not ThemeManager.theme_changed.is_connected(_on_theme_changed):
                ThemeManager.theme_changed.connect(_on_theme_changed)
        _apply_theme_panelling()
        # ThemeManager applies the SAVED theme to the scene root one frame
        # after startup (without emitting theme_changed) - restyle once more
        # afterwards so the accent / dimmed colors match the active theme,
        # not the default theme baked into this scene
        await get_tree().process_frame
        _apply_theme_panelling()


# ============================================================
# BUTTONS
# ============================================================

func _on_deck_editor_pressed() -> void:
        _preserve_wallpaper_layer()
        get_tree().change_scene_to_file(DECK_EDITOR_SCENE)


func _on_duel_server_pressed() -> void:
        if _server_dialog == null or not is_instance_valid(_server_dialog):
                var inst := ServerSettingsDialogScene.instantiate() as ServerSettingsDialog
                if inst != null:
                        _server_dialog = inst
                        _server_dialog.start_duel_requested.connect(_on_start_duel)
                        add_child(_server_dialog)
        if _server_dialog != null:
                _server_dialog.open()


## Confirmed duel setup: hand it to the duel scene through the static
## session holder and switch (Escape / Cancel never reach this - the
## dialog handles them).
func _on_start_duel(config: Dictionary) -> void:
        DuelSession.set_config(config)
        _preserve_wallpaper_layer()
        if ResourceLoader.exists(DUEL_SCENE):
                get_tree().change_scene_to_file(DUEL_SCENE)
        else:
                # parenthesized before % - the format operator binds tighter than
                # + (project rule R13.3's trap)
                push_warning(("[Home] duel scene '%s' does not exist yet "
                                + "(it arrives with the duel round)") % [DUEL_SCENE])


func _on_quit_pressed() -> void:
        get_tree().quit()


# ============================================================
# WALLPAPER HAND-OFF
# ============================================================

## The WallpaperManager autoload attaches its layer ONCE, to the scene
## root that was current at startup, and never re-attaches it. Left as
## a child of this root it would be freed by the scene switch, leaving
## the next scene without a background (and the manager with a dangling
## layer reference - later wallpaper / dim changes would fail). Park
## the layer on the tree root, in front of nothing and behind every
## scene: it survives switches and keeps working, since the manager
## rebuilds its content in place.
func _preserve_wallpaper_layer() -> void:
        var layer := get_node_or_null("WallpaperLayer") as Control
        if layer == null or not is_instance_valid(layer):
                return
        layer.reparent(get_tree().root)
        get_tree().root.move_child(layer, 0)


# ============================================================
# THEME STYLING
# ============================================================

func _on_theme_changed(_theme_name: String) -> void:
        _apply_theme_panelling()


## Minimal Home version of DeckEditor._apply_theme_panelling: the menu
## panel gets the theme's panel_alpha so the wallpaper shines through
## it, the title picks up the theme's accent color and the subtitle /
## version labels are dimmed per theme brightness.
func _apply_theme_panelling() -> void:
        var panel_alpha := ThemeManager.get_theme_cfg_value("panel_alpha", 1.0)
        menu_panel.self_modulate = Color(1, 1, 1, panel_alpha)
        title_label.add_theme_color_override("font_color", _accent_color())
        _style_secondary_text(subtitle_label)
        _style_secondary_text(version_label)


## The theme's primary accent: the gold of the Button hover border (the
## highlight color of both shipped themes), read through the normal
## theme chain so it follows the active theme.
func _accent_color() -> Color:
        var sb := get_theme_stylebox("hover", "Button")
        if sb is StyleBoxFlat:
                var border := (sb as StyleBoxFlat).border_color
                if border.a > 0.1:
                        return Color(border.r, border.g, border.b, 1.0)
        return Color(1.0, 0.85, 0.2, 1.0) if ThemeManager.is_dark() \
                        else Color(0.72, 0.55, 0.05, 1.0)


## Dimmed secondary text, per theme brightness (settings_dialog.gd).
func _style_secondary_text(label: Label) -> void:
        if label == null:
                return
        var dark := ThemeManager.is_dark()
        label.add_theme_color_override("font_color",
                        Color(1, 1, 1, 0.55) if dark else Color(0.12, 0.11, 0.09, 0.62))
