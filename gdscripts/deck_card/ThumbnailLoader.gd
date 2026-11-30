class_name ThumbnailLoader
extends Node

signal thumbnail_loaded(id:int, texture:Texture2D)
## Downscaled (3D mesh sized) textures - the duel board uses these.
signal small_thumbnail_loaded(id:int, texture:Texture2D)

const PICS_PATH := "/mnt/9A6CAFB86CAF8D97/Users/egycn/my_shared/my_projects/484x700"
const DEFAULT_TEXTURE := preload("res://assets/themes/default/textures/card_covers/cover.jpg")

const MAX_CACHE_SIZE := 250 # Keep memory strictly limited (full size)
## Downscaled 3D-mesh textures (176x256, ~7x smaller than full size):
## the duel board / pile viewers only ever need these.
const SMALL_W := 176
const SMALL_H := 256
const SMALL_CACHE_SIZE := 150

var _small_cache: Dictionary[int, Texture2D] = {}
var _small_order: Array[int] = []

var _cache: Dictionary[int, Texture2D] = {}
var _cache_order: Array[int] = [] # Tracks LRU (Least Recently Used)

var _load_queue: Array[int] = []
var _queue_mutex := Mutex.new()
var _thread := Thread.new()
var _thread_active := true
var _semaphore := Semaphore.new()

# Current card images folder. Can be overridden through AppSettings
# ("Images" button in the header); falls back to the original hard-coded path.
var _pics_path := PICS_PATH
var _pics_mutex := Mutex.new()

func _init() -> void:
        _thread.start(_thread_func)

func _exit_tree() -> void:
        _thread_active = false
        _semaphore.post()
        _thread.wait_to_finish()

func _ready() -> void:
        _refresh_pics_path()
        if not AppSettings.pics_folder_changed.is_connected(_on_pics_folder_changed):
                AppSettings.pics_folder_changed.connect(_on_pics_folder_changed)

func _on_pics_folder_changed(_path: String) -> void:
        _refresh_pics_path()
        # drop cached textures so the new folder's images get picked up
        _cache.clear()
        _cache_order.clear()
        _small_cache.clear()
        _small_order.clear()

func _refresh_pics_path() -> void:
        var custom := str(AppSettings.get_setting("pics_path", ""))
        var path := PICS_PATH
        if not custom.is_empty() and DirAccess.dir_exists_absolute(custom):
                path = custom
        elif not DirAccess.dir_exists_absolute(path):
                # auto-probe common fallbacks so card art "just works": a
                # pics folder inside the project or next to the executable
                for candidate in _probe_pics_paths():
                        if DirAccess.dir_exists_absolute(candidate):
                                path = candidate
                                break
        _pics_mutex.lock()
        _pics_path = path
        _pics_mutex.unlock()


## Candidate folders checked (in order) when neither the setting nor
## the default path exists. Dropping your card images into any of
## these makes every card face load without touching settings.
func _probe_pics_paths() -> PackedStringArray:
        var out := PackedStringArray()
        out.append(ProjectSettings.globalize_path("res://pics"))
        var exe_dir := OS.get_executable_path().get_base_dir()
        out.append(exe_dir.path_join("pics"))
        out.append(exe_dir.path_join("../pics"))
        return out

func get_pics_path() -> String:
        _pics_mutex.lock()
        var path := _pics_path
        _pics_mutex.unlock()
        return path

func _thread_func() -> void:
        while _thread_active:
                _semaphore.wait()
                if !_thread_active: break
                
                _queue_mutex.lock()
                var id = -1
                if _load_queue.size() > 0:
                        id = _load_queue.pop_front()
                _queue_mutex.unlock()
                
                if id != -1:
                        _load_image(id)

func _load_image(id: int) -> void:
        if _cache.has(id) and _small_cache.has(id):
                return
        
        var pics := get_pics_path()
        var path := "%s/%d.jpg" % [pics, id]
        if not FileAccess.file_exists(path):
                var alt := "%s/%d.png" % [pics, id]
                if FileAccess.file_exists(alt):
                        path = alt
        var tex: Texture2D = DEFAULT_TEXTURE
        var small: Texture2D = DEFAULT_TEXTURE
        
        if FileAccess.file_exists(path):
                var image := Image.new()
                var err := image.load(path)
                if err == OK:
                        # Generate mipmaps
                        image.generate_mipmaps()
                        tex = ImageTexture.create_from_image(image)
                        # downscaled copy for the 3D duel meshes: one
                        # decode + one upload, the small rides along free
                        var small_image := image.duplicate()
                        small_image.resize(SMALL_W, SMALL_H, Image.INTERPOLATE_LANCZOS)
                        small = ImageTexture.create_from_image(small_image)
                else:
                        push_warning("Failed to load image: %s" % path)
                        
        call_deferred("_apply_loaded_texture", id, tex, small)

func _apply_loaded_texture(id: int, texture: Texture2D, small: Texture2D) -> void:
        if not _cache.has(id) or texture != DEFAULT_TEXTURE:
                if _cache.has(id):
                        _cache_order.erase(id)
                _cache[id] = texture
                _cache_order.append(id)
                while _cache_order.size() > MAX_CACHE_SIZE:
                        var oldest_id: int = _cache_order.pop_front()
                        _cache.erase(oldest_id)
        if not _small_cache.has(id) or small != DEFAULT_TEXTURE:
                if _small_cache.has(id):
                        _small_order.erase(id)
                _small_cache[id] = small
                _small_order.append(id)
                while _small_order.size() > SMALL_CACHE_SIZE:
                        var old_small: int = _small_order.pop_front()
                        _small_cache.erase(old_small)
        
        thumbnail_loaded.emit(id, texture)
        small_thumbnail_loaded.emit(id, small)

func get_texture(id: int) -> Texture2D:
        if _cache.has(id):
                _cache_order.erase(id)
                _cache_order.append(id)
                return _cache[id]
                
        request_preload(id)
        return DEFAULT_TEXTURE

## The downscaled (3D mesh sized) texture for a card. The duel board and
## the pile viewers only ever ask for these - a full 484x700 decode
## never happens just because a card mesh showed up on the field.
func get_texture_small(id: int) -> Texture2D:
        if _small_cache.has(id):
                _small_order.erase(id)
                _small_order.append(id)
                return _small_cache[id]
        request_preload(id)
        return DEFAULT_TEXTURE

## True once the small (3D) texture is loaded (not the cover fallback).
func has_small(id: int) -> bool:
        return _small_cache.has(id)

func request_preload(id: int) -> void:
        if _cache.has(id) and _small_cache.has(id): return
        _queue_mutex.lock()
        if not _load_queue.has(id):
                _load_queue.append(id)
                _semaphore.post()
        _queue_mutex.unlock()

# CALLED BY VISUAL GRID ON SCROLL / JUMP
# Drops ALL pending loads outside the new 100-card range instantly!
func set_active_range(ids: Array[int]) -> void:
        _queue_mutex.lock()
        _load_queue.clear()
        
        # Add the new range to the queue. 
        # We iterate backwards so the first visible cards end up at the front of the queue.
        var i = ids.size() - 1
        while i >= 0:
                var id = ids[i]
                if !_cache.has(id) and not _load_queue.has(id):
                        _load_queue.push_front(id)
                        _semaphore.post()
                i -= 1
        _queue_mutex.unlock()
