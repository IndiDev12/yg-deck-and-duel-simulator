# DeckEditor.gd
# Root script of the main scene. Wires the search grid, the deck panels,
# the ban list menus, the sort controls (search + deck, independent),
# the card type counters and the deck save / load tools together.
extends Control

const PANELS_PATH := "HSplitContainer/EditorWorkspace/HSplitContainer/HBoxContainer/Deck/DeckPanelsContainer"
const HEADER_PATH := "HSplitContainer/EditorWorkspace/HSplitContainer/HBoxContainer/Deck/Header"
const SEARCH_GRID_PATH := "HSplitContainer/EditorWorkspace/HSplitContainer/VBoxContainer/VSplitContainer/Search"
const SEARCH_BOX_PATH := "HSplitContainer/EditorWorkspace/HSplitContainer/VBoxContainer/VSplitContainer/Header/SearchBox"
const DECK_STATUS_PATH := "HSplitContainer/EditorWorkspace/HSplitContainer/HBoxContainer/Deck/Status/ScrollContainer/HBoxContainer"
const SEARCH_STATUS_PATH := "HSplitContainer/EditorWorkspace/HSplitContainer/VBoxContainer/Status/ScrollContainer/HBoxContainer"
const COUNTERS_PATH := "HSplitContainer/EditorWorkspace/HSplitContainer/HBoxContainer/CardsTypeCounter"
const CARD_PREVIEW_PATH := "HSplitContainer/CardPreview"

# settings popup (deck status bar "Settings" button)
const SettingsDialogScript := preload("res://gdscripts/settings_dialog.gd")
# synced copy of the search box shown inside the popup window
const SearchBoxScene := preload("res://scenes/reusable_components/search_box.tscn")

# where the search box lives when docked ("panel" mode)
enum SearchBoxMode { PANEL, POPUP }

# order must match the CardTypesBadges / CardTypesBarChart child names
const TYPE_BADGES := [
        "Effect", "EffectPendulum",
        "Normal", "NormalPendulum",
        "Ritual", "RitualPendulum",
        "Fusion", "FusionPendulum",
        "Synchro", "SynchroPendulum",
        "Xyz", "XyzPendulum",
        "Link",
        "Spell", "Trap",
]

var panels: Container
var header: Control
var search_grid: Control
var search_box: Control
var card_preview: Control

var main_count_label: Label
var extra_count_label: Label
var side_count_label: Label
var result_count_label: Label

var badge_nodes: Dictionary = {}       # type name -> CenterContainer
var badge_labels: Dictionary = {}      # type name -> Label
var bar_panels: Dictionary = {}        # type name -> Panel

# sort controls (search and deck are fully independent)
var _search_sort_key: OptionButton
var _search_sort_dir: BaseButton
var _deck_sort_key: OptionButton
var _deck_sort_dir: BaseButton

# current deck file being edited
var current_deck_name := ""
var current_deck_path := ""

# settings button + dialog
var _settings_button: Button
var _settings_dialog: Control

# search box popup mode: the docked box stays in place (hidden) and a synced
# COPY of it lives in a detached window; a wide button at the original spot
# re-opens that window
var _search_popup_window: Window
var _search_popup_box: Control
var _search_open_button: Button
var _search_popup_bg: Panel

# dragging the borderless popup window by its header
var _popup_drag_active := false
var _popup_drag_mouse := Vector2i.ZERO
var _popup_drag_origin := Vector2i.ZERO

# status bar counter labels (re-themed whenever the theme changes)
var _counter_labels: Array[Label] = []

# base UI sizes captured once at startup, before any setting is applied
var _base_icon_sizes := {}     # TextureRect -> Vector2 / Label -> int (badges bar)
var _base_atkdef_fonts := {}   # Label -> int (ATK / DEF row)


func _ready() -> void:
        panels = get_node_or_null(PANELS_PATH)
        header = get_node_or_null(HEADER_PATH)
        search_grid = get_node_or_null(SEARCH_GRID_PATH)
        search_box = get_node_or_null(SEARCH_BOX_PATH)
        card_preview = get_node_or_null(CARD_PREVIEW_PATH)

        _wire_search_grid()
        _wire_search_status()
        _wire_deck_status()
        _wire_sort_controls()
        _wire_counters()
        _wire_ban_menus()

        if header:
                if header.has_signal("deck_loaded") and not header.deck_loaded.is_connected(_on_deck_loaded):
                        header.deck_loaded.connect(_on_deck_loaded)
                if header.has_signal("new_pressed") and not header.new_pressed.is_connected(_on_new_pressed):
                        header.new_pressed.connect(_on_new_pressed)
                if header.has_signal("save_pressed") and not header.save_pressed.is_connected(_on_save_pressed):
                        header.save_pressed.connect(_on_save_pressed)
                if header.has_signal("saveas_pressed") and not header.saveas_pressed.is_connected(_on_saveas_pressed):
                        header.saveas_pressed.connect(_on_saveas_pressed)
                if header.has_signal("rename_pressed") and not header.rename_pressed.is_connected(_on_rename_pressed):
                        header.rename_pressed.connect(_on_rename_pressed)
                if header.has_signal("menu_pressed") and not header.menu_pressed.is_connected(_on_menu_pressed):
                        header.menu_pressed.connect(_on_menu_pressed)

        if panels and panels.has_signal("deck_changed") and not panels.deck_changed.is_connected(_on_deck_changed):
                panels.deck_changed.connect(_on_deck_changed)

        if BanListManager.ban_list_changed.is_connected(_on_ban_list_changed) == false:
                BanListManager.ban_list_changed.connect(_on_ban_list_changed)

        # card images folder can be changed at runtime through AppSettings
        if not AppSettings.pics_folder_changed.is_connected(_on_pics_folder_changed):
                AppSettings.pics_folder_changed.connect(_on_pics_folder_changed)

        # search result cards darken when they cannot be added anymore
        if search_grid != null and search_grid.has_method("set_availability_checker"):
                search_grid.set_availability_checker(_check_card_addable)

        # settings: capture base sizes first, then apply persisted values and
        # add the Settings button to the deck status bar
        _capture_ui_bases()
        _apply_persisted_ui_settings()
        _add_settings_button()

        # theme-driven panel transparency + contrast, refreshed on theme change
        if not ThemeManager.theme_changed.is_connected(_on_theme_changed):
                ThemeManager.theme_changed.connect(_on_theme_changed)
        _apply_theme_panelling()

        # initial counter paint
        _on_deck_changed([], [], [])


# ============================================================
# SEARCH GRID  (left click = add, right click = side deck)
# ============================================================

func _wire_search_grid() -> void:
        if search_grid == null:
                return
        var flow = search_grid.get("h_flow_container")
        if flow == null or not flow is HFlowContainer:
                return
        for child in flow.get_children():
                if child.has_signal("card_clicked") and not child.card_clicked.is_connected(_on_search_card_clicked):
                        child.card_clicked.connect(_on_search_card_clicked)


func _on_search_card_clicked(card_data: Dictionary, button: int) -> void:
        if not card_data.has("id"):
                return
        if panels == null or not panels.has_method("add_card"):
                return
        if button == MOUSE_BUTTON_LEFT:
                # add to the suitable zone by game rules (main or extra deck)
                var zone: String = panels.add_card(int(card_data["id"]), false)
                if not zone.is_empty():
                        AudioManager.play("add")
        elif button == MOUSE_BUTTON_RIGHT:
                # right click adds straight to the side deck
                var zone: String = panels.add_card(int(card_data["id"]), true)
                if not zone.is_empty():
                        AudioManager.play("add")


func _check_card_addable(card_id: int) -> bool:
        if panels == null:
                return true
        return DeckRules.can_add(card_id, panels.main_ids, panels.extra_ids, panels.side_ids)


# ============================================================
# STATUS BARS
# ============================================================

func _wire_search_status() -> void:
        if search_box == null:
                return
        result_count_label = get_node_or_null(SEARCH_STATUS_PATH + "/Label2")
        if result_count_label != null:
                _apply_counter_style(result_count_label)
                result_count_label.tooltip_text = "Search results"
        if search_box.has_signal("search_finished"):
                search_box.search_finished.connect(_on_search_finished)


func _on_search_finished(card_ids: Array[int]) -> void:
        if result_count_label != null:
                result_count_label.text = str(card_ids.size())
                result_count_label.tooltip_text = "Search results: %d cards" % card_ids.size()


func _wire_deck_status() -> void:
        main_count_label = get_node_or_null(DECK_STATUS_PATH + "/HBoxContainer/Label2")
        extra_count_label = get_node_or_null(DECK_STATUS_PATH + "/HBoxContainer/Label3")
        side_count_label = get_node_or_null(DECK_STATUS_PATH + "/HBoxContainer/Label4")
        for label: Label in [main_count_label, extra_count_label, side_count_label]:
                if label != null:
                        _apply_counter_style(label)
        if main_count_label != null:
                main_count_label.tooltip_text = "Main deck (max 60)"
        if extra_count_label != null:
                extra_count_label.tooltip_text = "Extra deck (max 15)"
        if side_count_label != null:
                side_count_label.tooltip_text = "Side deck (max 15)"


## Rounded "chip" background so the bare numbers read as status counters.
## Chip + text colors follow the theme brightness so the counts never end
## up black-on-dark or white-on-light.
func _apply_counter_style(label: Label) -> void:
        if not _counter_labels.has(label):
                _counter_labels.append(label)
        var dark := ThemeManager.is_dark()
        var chip := StyleBoxFlat.new()
        chip.bg_color = Color(0.17, 0.17, 0.19, 0.85) if dark else Color(0.82, 0.80, 0.75, 0.95)
        chip.set_corner_radius_all(9)
        chip.content_margin_left = 10.0
        chip.content_margin_right = 10.0
        chip.content_margin_top = 2.0
        chip.content_margin_bottom = 2.0
        label.add_theme_stylebox_override("normal", chip)
        label.add_theme_color_override("font_color",
                        Color(0.91, 0.90, 0.89) if dark else Color(0.16, 0.15, 0.13))
        label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER


# ============================================================
# CARD TYPE COUNTERS
# ============================================================

func _wire_counters() -> void:
        var counters := get_node_or_null(COUNTERS_PATH)
        if counters == null:
                return
        counters.size_flags_vertical = Control.SIZE_EXPAND_FILL

        badge_nodes.clear()
        badge_labels.clear()
        bar_panels.clear()
        for type_name in TYPE_BADGES:
                var badge: CenterContainer = counters.get_node_or_null("CardTypesBadges/%s" % type_name)
                if badge != null:
                        badge_nodes[type_name] = badge
                        var label: Label = badge.get_node_or_null("Label")
                        if label != null:
                                badge_labels[type_name] = label
                var bar: Panel = counters.get_node_or_null("CardTypesBarChart/%s" % type_name)
                if bar != null:
                        bar_panels[type_name] = bar
                        # bars share the chart height through their stretch ratio
                        bar.size_flags_vertical = Control.SIZE_EXPAND_FILL
                        bar.custom_minimum_size.y = 0.0

        _style_type_badge_labels()


## Type badge counters sit on top of colorful icons: give the count text a
## hard contrast outline that follows the theme brightness.
func _style_type_badge_labels() -> void:
        var dark := ThemeManager.is_dark()
        for type_name in badge_labels:
                var label := badge_labels[type_name] as Label
                if label == null:
                        continue
                label.add_theme_color_override("font_color", Color.WHITE if dark else Color.BLACK)
                label.add_theme_color_override("font_outline_color", Color.BLACK if dark else Color.WHITE)


func _on_deck_changed(main: Array[int], extra: Array[int], side: Array[int]) -> void:
        if panels == null or not panels.has_method("get_zone_counts"):
                return
        var counts: Dictionary = panels.get_zone_counts()

        # plain numbers only - the tooltip carries the meaning
        if main_count_label != null:
                var main_count := int(counts.get("main", 0))
                main_count_label.text = str(main_count)
                main_count_label.tooltip_text = "Main deck: %d / %d cards" % [main_count, DeckRules.MAIN_MAX]
                # orange while under the 40 card minimum, theme text color otherwise
                var col := ThemeManager.get_text_color()
                if main_count < 40:
                        col = Color(1.0, 0.62, 0.18) if ThemeManager.is_dark() else Color(0.72, 0.42, 0.03)
                main_count_label.add_theme_color_override("font_color", col)
        if extra_count_label != null:
                var extra_count := int(counts.get("extra", 0))
                extra_count_label.text = str(extra_count)
                extra_count_label.tooltip_text = "Extra deck: %d / %d cards" % [extra_count, DeckRules.EXTRA_MAX]
        if side_count_label != null:
                var side_count := int(counts.get("side", 0))
                side_count_label.text = str(side_count)
                side_count_label.tooltip_text = "Side deck: %d / %d cards" % [side_count, DeckRules.SIDE_MAX]

        _update_type_counters(main + extra)

        # deck changed -> availability of search result cards may have changed
        if search_grid != null and search_grid.has_method("refresh_availability"):
                search_grid.refresh_availability()


func _update_type_counters(deck_ids: Array) -> void:
        var counts := {}
        for type_name in TYPE_BADGES:
                counts[type_name] = 0

        for id in deck_ids:
                var data: Dictionary = CardDatabase.get_card_data(id)
                if data.is_empty():
                        continue
                var type_name := CardSorter.classify(int(data.get("type", 0)))
                if counts.has(type_name):
                        counts[type_name] = int(counts[type_name]) + 1

        for type_name in TYPE_BADGES:
                var count := int(counts.get(type_name, 0))
                var exists := count > 0

                # only types present in the deck are visible
                if badge_nodes.has(type_name):
                        (badge_nodes[type_name] as CenterContainer).visible = exists
                if badge_labels.has(type_name):
                        (badge_labels[type_name] as Label).text = str(count)
                if bar_panels.has(type_name):
                        var bar := bar_panels[type_name] as Panel
                        bar.visible = exists
                        # stretch ratio = card count: every visible bar expands to fill
                        # the chart height, proportional to its count
                        bar.size_flags_stretch_ratio = maxf(0.05, float(count))


# ============================================================
# SORT CONTROLS (search status bar + deck status bar, independent)
# ============================================================

func _wire_sort_controls() -> void:
        _search_sort_key = get_node_or_null(SEARCH_STATUS_PATH + "/Sort/Button") as OptionButton
        _search_sort_dir = _prepare_dir_button(get_node_or_null(SEARCH_STATUS_PATH + "/Sort/VerticalCheckButtonContainer/CheckButton"))
        _setup_sort_key_button(_search_sort_key)
        if _search_sort_key != null:
                _search_sort_key.item_selected.connect(func(_index: int): _on_search_sort_changed())
        if _search_sort_dir != null:
                _search_sort_dir.toggled.connect(func(_pressed: bool): _on_search_sort_changed())

        _deck_sort_key = get_node_or_null(DECK_STATUS_PATH + "/Sort/Button") as OptionButton
        _deck_sort_dir = _prepare_dir_button(get_node_or_null(DECK_STATUS_PATH + "/Sort/VerticalCheckButtonContainer/CheckButton"))
        _setup_sort_key_button(_deck_sort_key)
        if _deck_sort_key != null:
                _deck_sort_key.item_selected.connect(func(_index: int): _on_deck_sort_changed())
        if _deck_sort_dir != null:
                _deck_sort_dir.toggled.connect(func(_pressed: bool): _on_deck_sort_changed())


func _setup_sort_key_button(button: OptionButton) -> void:
        if button == null:
                return
        button.clear()
        for label in CardSorter.KEY_LABELS:
                button.add_item(label)
        button.selected = CardSorter.Key.NONE
        button.tooltip_text = "Sort by"
        # let the button fit its longest item instead of the scene's fixed width
        button.custom_minimum_size = Vector2(0, 0)
        button.expand_icon = false
        # drop the scene's hardcoded black chip so the themed (light/dark)
        # button style applies in both themes
        if button.has_theme_stylebox_override("normal"):
                button.remove_theme_stylebox_override("normal")


## Un-rotates the scene's vertical CheckButton and turns it into a plain
## Asc/Desc toggle directly inside the Sort box.
func _prepare_dir_button(button: BaseButton) -> BaseButton:
        var check := button as CheckButton
        if check == null:
                return button
        check.rotation = 0.0
        check.text = "Asc"
        check.tooltip_text = "Toggle ascending / descending"
        check.set_pressed_no_signal(false)
        # keep it keyboard reachable (status bar arrow navigation)
        check.focus_mode = Control.FOCUS_ALL

        var old_parent := check.get_parent()
        if old_parent != null:
                var sort_box := old_parent.get_parent() as Control
                if sort_box != null and sort_box != old_parent:
                        # move the toggle straight into the Sort box and drop the
                        # rotated-button container
                        check.reparent(sort_box)
                        old_parent.queue_free()
        return check


func _on_search_sort_changed() -> void:
        if search_grid == null or not search_grid.has_method("set_sort"):
                return
        var key := CardSorter.Key.NONE
        var descending := false
        if _search_sort_key != null:
                key = _search_sort_key.selected
        if _search_sort_dir != null:
                descending = _search_sort_dir.button_pressed
        search_grid.call("set_sort", key, descending)


func _on_deck_sort_changed() -> void:
        if panels == null or not panels.has_method("sort_deck"):
                return
        var key := CardSorter.Key.NONE
        var descending := false
        if _deck_sort_key != null:
                key = _deck_sort_key.selected
        if _deck_sort_dir != null:
                descending = _deck_sort_dir.button_pressed
        panels.sort_deck(key, descending)


# ============================================================
# BAN LIST MENUS
# ============================================================

func _wire_ban_menus() -> void:
        for node_path in [
                DECK_STATUS_PATH + "/MenuButton2",
                SEARCH_STATUS_PATH + "/MenuButton2",
        ]:
                var menu := get_node_or_null(node_path) as MenuButton
                if menu == null:
                        continue
                _populate_ban_menu(menu)

        # apply the persisted list to the menus once at startup
        _on_ban_list_changed(BanListManager.current_list)


func _populate_ban_menu(menu: MenuButton) -> void:
        var popup := menu.get_popup()
        popup.clear()
        popup.add_radio_check_item("(No ban list)")
        for list_name in BanListManager.available_lists:
                popup.add_radio_check_item(list_name)
        _update_ban_menu_checks(menu)
        if not popup.id_pressed.is_connected(_on_ban_menu_id_pressed):
                popup.id_pressed.connect(_on_ban_menu_id_pressed.bind(menu))


func _on_ban_menu_id_pressed(id: int, menu: MenuButton) -> void:
        var list_name := ""
        if id > 0 and id - 1 < BanListManager.available_lists.size():
                list_name = BanListManager.available_lists[id - 1]
        BanListManager.set_current_list(list_name)


func _on_ban_list_changed(list_name: String) -> void:
        # refresh every menu's checkmarks
        for node_path in [
                DECK_STATUS_PATH + "/MenuButton2",
                SEARCH_STATUS_PATH + "/MenuButton2",
        ]:
                var menu := get_node_or_null(node_path) as MenuButton
                if menu != null:
                        _update_ban_menu_checks(menu)

        # refresh badges on deck grids + search grid
        if panels != null and panels.has_method("refresh_ban_tags"):
                panels.refresh_ban_tags()
        _refresh_search_grid_tags()

        # ban limits changed -> availability of search result cards changed
        if search_grid != null and search_grid.has_method("refresh_availability"):
                search_grid.refresh_availability()

        # re-run the search so ban list filters apply to the results
        if search_box != null and search_box.has_method("refresh_search"):
                search_box.call("refresh_search")


func _update_ban_menu_checks(menu: MenuButton) -> void:
        var popup := menu.get_popup()
        var current := BanListManager.current_list
        for i in popup.item_count:
                var item_text := popup.get_item_text(i)
                var is_current := (i == 0 and current == "") or (item_text == current and current != "")
                popup.set_item_checked(i, is_current)


func _refresh_search_grid_tags() -> void:
        if search_grid == null:
                return
        var flow = search_grid.get("h_flow_container")
        if flow == null or not flow is HFlowContainer:
                return
        for child in flow.get_children():
                if child.has_method("refresh_ban_tag"):
                        child.refresh_ban_tag()


# ============================================================
# CARD IMAGES FOLDER
# ============================================================

func _on_pics_folder_changed(_path: String) -> void:
        _refresh_all_thumbnails()


## Re-applies card data on every grid so textures reload from the new folder.
func _refresh_all_thumbnails() -> void:
        if panels != null and panels.has_method("load_deck") and panels.has_method("get_deck"):
                panels.load_deck(panels.get_deck())
        if search_grid != null and search_grid.has_method("_refresh_card_data"):
                search_grid.call("_refresh_card_data")


# ============================================================
# SETTINGS (deck status bar button + popup)
# ============================================================

func _add_settings_button() -> void:
        var status_box := get_node_or_null(DECK_STATUS_PATH) as HBoxContainer
        if status_box == null:
                return
        _settings_button = Button.new()
        _settings_button.text = "Settings"
        _settings_button.tooltip_text = "Editor settings: theme, splitters, UI sizes, search box mode"
        _settings_button.pressed.connect(_on_settings_pressed)
        status_box.add_child(_settings_button)


## The dialog is built lazily on first open: a hidden Window sitting in the
## tree the whole time would (with embedded subwindows) intercept the input
## of everything behind it, and it is dead weight otherwise.
func _on_settings_pressed() -> void:
        if _settings_dialog == null or not is_instance_valid(_settings_dialog):
                _settings_dialog = SettingsDialogScript.new(self)
                add_child(_settings_dialog)
        # the dialog is a themed in-scene overlay (see settings_dialog.gd);
        # open() re-syncs the widgets and rebuilds the theme / wallpaper /
        # music registries so files dropped in while running are picked up
        if _settings_dialog.has_method("open"):
                _settings_dialog.call("open")
        else:
                _settings_dialog.visible = true


# ------------------------------------------------------------
# UI SIZE BASES + APPLY FUNCTIONS
# ------------------------------------------------------------

## Captures the default sizes of every scalable preview element so settings
## can be applied relative to them (no compounding on repeated changes).
func _capture_ui_bases() -> void:
        if card_preview == null:
                return
        var badges := card_preview.get_node_or_null("PreviewContainer/HBoxContainer/ScrollContainer/CardProperiesBadgesBar")
        if badges != null:
                _capture_size_tree(badges)
        var img := card_preview.get_node_or_null("PreviewContainer/HBoxContainer/CardPreviewTexture") as TextureRect
        if img != null:
                _base_icon_sizes[img] = img.custom_minimum_size
        var atkdef := card_preview.get_node_or_null("PreviewContainer/CardInfo/HeaderPanel/CardProperties/MonsterAtkDef")
        if atkdef != null:
                _capture_font_tree(atkdef)


func _capture_size_tree(node: Node) -> void:
        if node is TextureRect:
                _base_icon_sizes[node] = (node as TextureRect).custom_minimum_size
        elif node is Label:
                _base_icon_sizes[node] = (node as Label).get_theme_font_size("font_size")
        for child in node.get_children():
                _capture_size_tree(child)


func _capture_font_tree(node: Node) -> void:
        if node is Label:
                _base_atkdef_fonts[node] = (node as Label).get_theme_font_size("font_size")
        for child in node.get_children():
                _capture_font_tree(child)


## Applies every persisted UI setting (called once at startup).
func _apply_persisted_ui_settings() -> void:
        _apply_preview_text_size(int(AppSettings.get_setting("ui_preview_text_size", 18)))
        _apply_preview_icons_scale(float(AppSettings.get_setting("ui_preview_icons_scale", 1.0)))
        _apply_card_scale(float(AppSettings.get_setting("ui_card_scale", 1.0)))
        _apply_splitters_locked(int(AppSettings.get_setting("splitters_locked", 0)) == 1)
        if int(AppSettings.get_setting("search_box_mode", SearchBoxMode.PANEL)) == SearchBoxMode.POPUP:
                # let the scene finish building before detaching the search box
                call_deferred("_set_search_box_mode", SearchBoxMode.POPUP)


## Preview text size (font px) for card name, description and ATK/DEF row.
func _apply_preview_text_size(size_px: int) -> void:
        if card_preview == null:
                return
        size_px = clampi(size_px, 8, 48)
        var name_label := card_preview.get_node_or_null("PreviewContainer/CardInfo/HeaderPanel/CardProperties/CardName") as RichTextLabel
        if name_label != null:
                name_label.add_theme_font_size_override("normal_font_size", size_px)
        var desc_label := card_preview.get_node_or_null("PreviewContainer/CardInfo/CardDescription/ScrollContainer/RichTextLabel") as RichTextLabel
        if desc_label != null:
                desc_label.add_theme_font_size_override("normal_font_size", size_px)
        var ratio := float(size_px) / 18.0
        for key in _base_atkdef_fonts:
                var label := key as Label
                if label == null:
                        continue
                var base: int = _base_atkdef_fonts[key]
                label.add_theme_font_size_override("font_size", maxi(8, int(round(float(base) * ratio))))


## Preview icons / textures / numbers scale (badges bar + preview card image).
func _apply_preview_icons_scale(scale: float) -> void:
        if card_preview == null:
                return
        scale = clampf(scale, 0.5, 3.0)
        for key in _base_icon_sizes:
                var base_val: Variant = _base_icon_sizes[key]
                if base_val is Vector2:
                        var tex := key as TextureRect
                        if tex != null:
                                tex.custom_minimum_size = (base_val as Vector2) * scale
                else:
                        var label := key as Label
                        if label != null:
                                label.add_theme_font_size_override("font_size", maxi(8, int(round(float(base_val) * scale))))


## Card thumbnail scale for every grid (deck panels + search results).
func _apply_card_scale(scale: float) -> void:
        scale = clampf(scale, 0.5, 2.0)
        var new_size := Vector2(48.0, 70.0) * scale
        if panels != null:
                for grid_name in ["MainDeckCardsGrid", "ExtraCardsGrid", "SideDeckCardsGrid"]:
                        var zone_panel := panels.get_node_or_null(grid_name)
                        if zone_panel == null:
                                continue
                        for grid_variant in _find_flow_grids(zone_panel):
                                var grid := grid_variant as HFlowContainer
                                if grid == null:
                                        continue
                                if grid is SpreadFlowContainer:
                                        (grid as SpreadFlowContainer).item_size = new_size
                                for card in grid.get_children():
                                        if card is Control:
                                                (card as Control).custom_minimum_size = new_size
        if search_grid != null:
                var flow = search_grid.get("h_flow_container")
                if flow != null:
                        for card in flow.get_children():
                                if card is Control:
                                        (card as Control).custom_minimum_size = new_size


func _find_flow_grids(node: Node) -> Array:
        var grids: Array = []
        for child in node.get_children():
                if child is HFlowContainer:
                        grids.append(child)
                grids.append_array(_find_flow_grids(child))
        return grids


# ------------------------------------------------------------
# THEME PANELLING (panel transparency + contrast refresh)
# ------------------------------------------------------------

# panels that get the theme's self_modulate alpha so the wallpaper shines
# through them (theme.cfg: panel_alpha)
const _THEME_PANEL_PATHS := [
        "HSplitContainer/EditorWorkspace/HSplitContainer/HBoxContainer/Deck/Header",
        "HSplitContainer/EditorWorkspace/HSplitContainer/HBoxContainer/Deck/Status",
        "HSplitContainer/EditorWorkspace/HSplitContainer/HBoxContainer/Deck/DeckPanelsContainer/MainDeckCardsGrid",
        "HSplitContainer/EditorWorkspace/HSplitContainer/HBoxContainer/Deck/DeckPanelsContainer/ExtraCardsGrid",
        "HSplitContainer/EditorWorkspace/HSplitContainer/HBoxContainer/Deck/DeckPanelsContainer/SideDeckCardsGrid",
        "HSplitContainer/EditorWorkspace/HSplitContainer/VBoxContainer/VSplitContainer/Search",
        "HSplitContainer/EditorWorkspace/HSplitContainer/VBoxContainer/VSplitContainer/Header/SearchBox",
        "HSplitContainer/EditorWorkspace/HSplitContainer/VBoxContainer/Status",
]


func _on_theme_changed(_theme_name: String) -> void:
        _apply_theme_panelling()
        _refresh_counter_theme()
        _style_type_badge_labels()
        _style_popup_background()


## Applies the per-theme panel transparency (theme.cfg alphas) through
## self_modulate: deck + search panels and the card description get the
## theme's alpha values so the wallpaper shines through them.
## FIXED PROJECT RULES (not themeable, see AGENT/RULES.md):
##   - the CardPreview panel itself is ALWAYS fully transparent (alpha 0)
##   - the preview properties badges are ALWAYS fully opaque (alpha 1)
func _apply_theme_panelling() -> void:
        var panel_alpha := ThemeManager.get_theme_cfg_value("panel_alpha", 1.0)
        var desc_alpha := ThemeManager.get_theme_cfg_value("desc_alpha", 1.0)
        for path in _THEME_PANEL_PATHS:
                var panel := get_node_or_null(path) as Control
                if panel != null:
                        panel.self_modulate = Color(1, 1, 1, panel_alpha)
        if card_preview != null:
                # ALWAYS invisible: only the badges / header / description
                # inside the preview show, the panel background never does
                (card_preview as Control).self_modulate = Color(1, 1, 1, 0.0)
                # the badges bar is a plain container - the alpha rule is
                # applied to it AND its badge panels so every badge stays
                # fully opaque in every theme
                var badges := card_preview.get_node_or_null("PreviewContainer/HBoxContainer/ScrollContainer/CardProperiesBadgesBar") as Control
                if badges != null:
                        badges.self_modulate = Color(1, 1, 1, 1.0)
                        for child in badges.get_children():
                                var badge_panel := child as Control
                                if badge_panel != null:
                                        badge_panel.self_modulate = Color(1, 1, 1, 1.0)
                var desc_panel := card_preview.get_node_or_null("PreviewContainer/CardInfo/CardDescription") as Control
                if desc_panel != null:
                        desc_panel.self_modulate = Color(1, 1, 1, desc_alpha)


## Re-applies the counter chips + count colors after a theme switch.
func _refresh_counter_theme() -> void:
        for label in _counter_labels:
                if label != null and is_instance_valid(label):
                        _apply_counter_style(label)
        _on_deck_changed([], [], [])



# ------------------------------------------------------------
# PANEL SPLITTERS + SEARCH BOX MODE
# ------------------------------------------------------------

## Locks / unlocks the sliding splitters. The two horizontal splitters
## (preview | workspace, deck | search) are CustomSplitContainer nodes, the
## search-box one is a built-in VSplitContainer - both react to their
## mouse_filter, so locking simply disables their input.
func _apply_splitters_locked(locked: bool) -> void:
        for path in [
                "HSplitContainer",
                "HSplitContainer/EditorWorkspace/HSplitContainer",
                "HSplitContainer/EditorWorkspace/HSplitContainer/VBoxContainer/VSplitContainer",
        ]:
                var splitter := get_node_or_null(path) as Control
                if splitter != null:
                        splitter.mouse_filter = Control.MOUSE_FILTER_IGNORE if locked else Control.MOUSE_FILTER_STOP


## Search box mode: docked panel (default) or detached popup window.
## The docked search box ALWAYS stays in the scene (hidden while the popup
## mode is active). The popup window shows a synced COPY of the search box
## inside a vertical ScrollContainer, and a wide button at the original
## place re-opens that window.
func _set_search_box_mode(mode: int) -> void:
        if search_box == null:
                return
        AppSettings.set_setting("search_box_mode", mode)
        if mode == SearchBoxMode.POPUP:
                _build_search_popup()
                if _search_popup_box != null:
                        _sync_search_state(_search_popup_box, search_box)
                search_box.visible = false
                _update_search_open_button(true)
                if _search_popup_window != null:
                        _search_popup_window.popup_centered()
        else:
                # bring whatever was configured in the popup back to the docked box
                if _search_popup_box != null:
                        _sync_search_state(search_box, _search_popup_box)
                if _search_popup_window != null:
                        _search_popup_window.hide()
                _update_search_open_button(false)
                search_box.visible = true
                if search_box.has_method("refresh_search"):
                        search_box.call("refresh_search")


## Copies the full filter state (text, toggles, tri-states, options, folds)
## from one search box to the other. Setters are signal-free, so syncing
## never re-triggers searches on its own.
func _sync_search_state(target: Control, source: Control) -> void:
        if target == null or source == null:
                return
        if not target.has_method("apply_state") or not source.has_method("capture_state"):
                return
        target.call("apply_state", source.call("capture_state"))


func _build_search_popup() -> void:
        if _search_popup_window != null:
                return
        _search_popup_window = Window.new()
        _search_popup_window.title = "Card Search"
        _search_popup_window.size = Vector2i(760, 640)
        # borderless: the native window frame keeps Godot's default gray
        # palette and its close button sits ABOVE the popup content ("upper
        # out of it"). The themed in-content header below replaces the frame,
        # and its close button lives INSIDE the header.
        _search_popup_window.borderless = true
        # closing the window just hides it - the placeholder button stays
        # so it can be re-opened; only the settings switch back to panel mode
        _search_popup_window.close_requested.connect(func():
                _search_popup_window.hide()
        )
        add_child(_search_popup_window)

        # solid themed backdrop: a borderless window has no frame, and the
        # (translucent) theme panels would show the desktop through the popup
        _search_popup_bg = Panel.new()
        _search_popup_bg.name = "PopupBackground"
        _search_popup_bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        _search_popup_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
        _search_popup_window.add_child(_search_popup_bg)
        _style_popup_background()

        # a plain Window does not lay its children out: the content box must
        # anchor itself to the window's content rect or it stays at size 0
        # (an empty popup). The copy sits in this vertical scroll so the
        # whole filter panel is reachable even in a small window.
        var box := VBoxContainer.new()
        box.name = "PopupBox"
        box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        box.offset_left = 10.0
        box.offset_top = 10.0
        box.offset_right = -10.0
        box.offset_bottom = -10.0
        box.add_theme_constant_override("separation", 8)
        _search_popup_bg.add_child(box)

        # popup header: title on the left, the close button INSIDE it on the
        # right. The header also doubles as the grip that drags the
        # borderless window around the screen.
        var header := PanelContainer.new()
        header.name = "Header"
        header.mouse_default_cursor_shape = Control.CURSOR_MOVE
        var header_row := HBoxContainer.new()
        header_row.add_theme_constant_override("separation", 10)
        var title := Label.new()
        title.name = "Title"
        title.text = "Card Search"
        title.add_theme_font_size_override("font_size", 16)
        header_row.add_child(title)
        var spacer := Control.new()
        spacer.name = "Spacer"
        spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
        header_row.add_child(spacer)
        var close_btn := Button.new()
        close_btn.name = "CloseButton"
        close_btn.text = "Close"
        close_btn.tooltip_text = "Hide the card search window"
        close_btn.pressed.connect(func():
                _search_popup_window.hide()
        )
        header_row.add_child(close_btn)
        header.add_child(header_row)
        box.add_child(header)

        var scroll := ScrollContainer.new()
        scroll.name = "ScrollContainer"
        scroll.follow_focus = true
        scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
        scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
        box.add_child(scroll)

        _search_popup_box = SearchBoxScene.instantiate()
        _search_popup_box.name = "SearchBoxPopupCopy"
        _search_popup_box.custom_minimum_size = Vector2(560, 0)
        scroll.add_child(_search_popup_box)

        # the copy drives the exact same result pipeline as the docked box
        if _search_popup_box.has_signal("search_finished"):
                _search_popup_box.search_finished.connect(_on_search_finished)
                _search_popup_box.search_finished.connect(_on_popup_search_finished)
        # every change in the popup mirrors into the docked box so both stay
        # in sync (the docked one is hidden, but its state is the source of
        # truth when switching back to panel mode)
        if _search_popup_box.has_signal("state_changed_by_user"):
                _search_popup_box.state_changed_by_user.connect(func():
                        _sync_search_state(search_box, _search_popup_box)
                )

        _wire_popup_header_drag(header)


## Solid backdrop color for the borderless popup window: follows the theme's
## panel color but stays fully opaque, so the desktop never shows through
## the popup. Re-applied whenever the theme changes.
func _style_popup_background() -> void:
        if _search_popup_bg == null:
                return
        var c := ThemeManager.get_panel_bg_color()
        var style := StyleBoxFlat.new()
        style.bg_color = Color(c.r, c.g, c.b, 1.0)
        style.border_width_left = 1
        style.border_width_top = 1
        style.border_width_right = 1
        style.border_width_bottom = 1
        style.border_color = Color(1, 1, 1, 0.06) if ThemeManager.is_dark() \
                        else Color(0, 0, 0, 0.10)
        _search_popup_bg.add_theme_stylebox_override("panel", style)


## A borderless window has no native title bar, so the popup header doubles
## as the window grip: press and drag anywhere on the header (its buttons
## keep their own clicks) to move the popup window around the screen.
func _wire_popup_header_drag(header: Control) -> void:
        header.gui_input.connect(func(event: InputEvent) -> void:
                if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
                        if event.pressed:
                                _popup_drag_active = true
                                _popup_drag_mouse = DisplayServer.mouse_get_position()
                                _popup_drag_origin = _search_popup_window.position
                        else:
                                _popup_drag_active = false
                elif event is InputEventMouseMotion and _popup_drag_active:
                        var mouse := DisplayServer.mouse_get_position()
                        _search_popup_window.position = _popup_drag_origin \
                                        + (mouse - _popup_drag_mouse)
        )


func _on_popup_search_finished(card_ids: Array[int]) -> void:
        if search_grid != null and search_grid.has_method("_on_search_box_search_finished"):
                search_grid.call("_on_search_box_search_finished", card_ids)


## Copy of a texture scaled so its longest side is max_px (the theme icons
## are 512px and would explode the button's minimum size).
func _scaled_icon(tex: Texture2D, max_px: int) -> Texture2D:
        if tex == null or (tex.get_width() <= max_px and tex.get_height() <= max_px):
                return tex
        var img := tex.get_image()
        if img.is_compressed():
                img.decompress()
        var scale := minf(float(max_px) / float(img.get_width()), float(max_px) / float(img.get_height()))
        img.resize(maxi(1, int(img.get_width() * scale)), maxi(1, int(img.get_height() * scale)),
                        Image.INTERPOLATE_LANCZOS)
        return ImageTexture.create_from_image(img)


## Shows / hides the wide button that occupies the search box's original
## place while the search box lives in its detached popup window.
func _update_search_open_button(popup_mode: bool) -> void:
        var header := search_box.get_parent() if search_box != null else null
        if header == null:
                return
        if popup_mode:
                if _search_open_button == null:
                        _search_open_button = Button.new()
                        _search_open_button.text = "Card Search"
                        _search_open_button.tooltip_text = "Open the detached card search window"
                        # trim-able text: when the search column gets narrow
                        # the label shrinks with an ellipsis instead of
                        # overflowing the button (same mechanism the ban /
                        # OT filter buttons use in the search box)
                        _search_open_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
                        var icon := ThemeManager.get_icon("format-list-text")
                        if icon != null:
                                _search_open_button.icon = _scaled_icon(icon, 20)
                        _search_open_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
                        _search_open_button.pressed.connect(_on_search_open_pressed)
                        header.add_child(_search_open_button)
                _search_open_button.visible = true
        else:
                if _search_open_button != null:
                        _search_open_button.visible = false


func _on_search_open_pressed() -> void:
        if _search_popup_window != null:
                _search_popup_window.popup_centered()


# ============================================================
# DECK FILE OPERATIONS
# ============================================================

func _on_deck_loaded(deck_data: Dictionary) -> void:
        current_deck_name = str(deck_data.get("name", ""))
        current_deck_path = str(deck_data.get("path", ""))


## Home menu button: hand the wallpaper layer over to the tree root
## (it survives scene switches that way) and open the Home scene.
func _on_menu_pressed() -> void:
        var layer := get_node_or_null("WallpaperLayer") as Control
        if layer != null and is_instance_valid(layer):
                layer.reparent(get_tree().root)
                get_tree().root.move_child(layer, 0)
        get_tree().change_scene_to_file("res://scenes/Home.tscn")


func _on_new_pressed() -> void:
        current_deck_name = ""
        current_deck_path = ""
        if panels != null and panels.has_method("clear_deck"):
                panels.clear_deck()
        # reset the deck selector back to the placeholder entry
        if header != null:
                var selector: OptionButton = header.get("select_decks")
                if selector != null:
                        selector.select(0)


func _on_save_pressed() -> void:
        if current_deck_path.is_empty():
                _on_saveas_pressed()
                return
        _save_to(current_deck_path, current_deck_name)


func _on_saveas_pressed() -> void:
        var default_name := current_deck_name if current_deck_name != "" else "new deck"
        _prompt_deck_name("Save deck as", default_name, func(deck_name: String):
                var path := YdkParser.get_deck_dir().path_join("%s.ydk" % deck_name)
                if FileAccess.file_exists(path):
                        _confirm_overwrite(deck_name, path)
                else:
                        _save_to(path, deck_name)
        )


func _confirm_overwrite(deck_name: String, path: String) -> void:
        # in-scene themed modal (Window frames do not follow the theme)
        var overlay := _build_modal_panel("Overwrite deck?")
        var vbox: VBoxContainer = overlay.get_meta("content")

        var text := Label.new()
        text.text = "'%s' already exists.\nOverwrite?" % deck_name
        text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
        vbox.add_child(text)

        var buttons := HBoxContainer.new()
        buttons.alignment = BoxContainer.ALIGNMENT_CENTER
        var cancel := Button.new()
        cancel.text = "Cancel"
        cancel.pressed.connect(func():
                overlay.queue_free()
        )
        var ok := Button.new()
        ok.text = "Overwrite"
        ok.pressed.connect(func():
                _save_to(path, deck_name)
                overlay.queue_free()
        )
        buttons.add_child(cancel)
        buttons.add_child(ok)
        vbox.add_child(buttons)
        add_child(overlay)
        ok.grab_focus()


func _save_to(path: String, deck_name: String) -> void:
        if panels == null or not panels.has_method("get_deck"):
                return
        var deck: Dictionary = panels.get_deck()
        if YdkParser.save_file(path, deck["main"], deck["extra"], deck["side"]):
                current_deck_path = path
                current_deck_name = deck_name
                # decks_changed already refreshed the list; keep the saved deck selected
                if header != null and header.has_method("select_deck_by_name"):
                        header.call("select_deck_by_name", deck_name)


func _on_rename_pressed() -> void:
        if current_deck_path.is_empty():
                _on_saveas_pressed()
                return
        _prompt_deck_name("Rename deck", current_deck_name, func(deck_name: String):
                var new_path := YdkParser.rename_deck(current_deck_path, deck_name)
                if not new_path.is_empty():
                        current_deck_path = new_path
                        current_deck_name = deck_name
                        if header != null and header.has_method("select_deck_by_name"):
                                header.call("select_deck_by_name", deck_name)
        )


## Small themed "enter a name" modal. Calls on_ok with the sanitized name.
func _prompt_deck_name(title: String, current: String, on_ok: Callable) -> void:
        var overlay := _build_modal_panel(title)
        var vbox: VBoxContainer = overlay.get_meta("content")

        var label := Label.new()
        label.text = "Deck name:"
        vbox.add_child(label)
        var edit := LineEdit.new()
        edit.text = current
        edit.custom_minimum_size.x = 220
        vbox.add_child(edit)

        var buttons := HBoxContainer.new()
        buttons.alignment = BoxContainer.ALIGNMENT_CENTER
        var cancel := Button.new()
        cancel.text = "Cancel"
        cancel.pressed.connect(func():
                overlay.queue_free()
        )
        var ok := Button.new()
        ok.text = "OK"
        ok.pressed.connect(func():
                var deck_name := YdkParser.sanitize_name(edit.text)
                if not deck_name.is_empty():
                        on_ok.call(deck_name)
                overlay.queue_free()
        )
        buttons.add_child(cancel)
        buttons.add_child(ok)
        vbox.add_child(buttons)
        edit.text_submitted.connect(func(_t: String): ok.pressed.emit())
        add_child(overlay)
        edit.grab_focus()
        edit.select_all()


## Builds a themed in-scene modal: full-rect dim backdrop (click to close)
## with a centered panel whose content VBox is stored under the meta
## "content". Used by the deck name prompt and the overwrite confirm.
func _build_modal_panel(title: String) -> Control:
        var overlay := Control.new()
        overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        overlay.mouse_filter = Control.MOUSE_FILTER_STOP

        var dim := ColorRect.new()
        dim.color = Color(0, 0, 0, 0.45)
        dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        dim.mouse_filter = Control.MOUSE_FILTER_STOP
        overlay.add_child(dim)

        var center := CenterContainer.new()
        center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        center.mouse_filter = Control.MOUSE_FILTER_IGNORE
        overlay.add_child(center)

        var panel := PanelContainer.new()
        panel.custom_minimum_size = Vector2(340, 0)
        center.add_child(panel)

        var vbox := VBoxContainer.new()
        vbox.add_theme_constant_override("separation", 10)
        panel.add_child(vbox)

        var title_label := Label.new()
        title_label.text = title
        title_label.add_theme_font_size_override("font_size", 18)
        vbox.add_child(title_label)
        vbox.add_child(HSeparator.new())
        overlay.set_meta("content", vbox)
        return overlay
