# AudioManager.gd
# Autoload: background music + interface sound effects.
#
# Music:
#   - Built-in procedurally synthesized ambient loop (no files needed)
#   - Optional music files: drop .ogg / .mp3 / .wav into
#     res://assets/audio/music/ or user://audio/music/
#   - Track selection + volume in Settings
#   - EVERY music track is forced to loop (see _force_music_loop)
#
# SFX (mouse + keyboard feedback):
#   - Built-in procedural blips: click, hover, key, add, remove
#   - Optional overrides: <event>.ogg/.mp3/.wav in
#     res://assets/audio/sfx/ or user://audio/sfx/
#   - Every button press / hover is wired automatically
#
# Settings (persisted through AppSettings):
#   music_enabled, music_volume, music_track, sfx_enabled, sfx_volume
extends Node

const MUSIC_RES_ROOT := "res://assets/audio/music"
const MUSIC_USER_ROOT := "user://audio/music"
const SFX_RES_ROOT := "res://assets/audio/sfx"
const SFX_USER_ROOT := "user://audio/sfx"

const BUILT_IN_TRACK := "(Built-in ambient)"
const MIX_RATE := 44100

var _music_player: AudioStreamPlayer
var _sfx_players: Array[AudioStreamPlayer] = []
var _sfx_round_robin := 0

# event name -> AudioStream
var _sfx_streams: Dictionary = {}
var _music_streams: Dictionary = {}   # track name -> AudioStream

# unmodified procedural SFX (base for rescan: file overrides replace the
# built-in blips, a rescan without the file restores them)
var _sfx_builtin: Dictionary = {}

var _music_thread: Thread


func _ready() -> void:
        _music_player = AudioStreamPlayer.new()
        _music_player.name = "MusicPlayer"
        add_child(_music_player)

        for i in 10:
                var p := AudioStreamPlayer.new()
                p.name = "SfxPlayer%d" % i
                add_child(p)
                _sfx_players.append(p)

        _generate_sfx()
        _scan_sfx_overrides()
        _scan_music_files()

        # synthesize the built-in ambient loop on a worker thread so the
        # editor starts instantly; music starts once it is ready
        _music_thread = Thread.new()
        _music_thread.start(_synthesize_ambient_loop)

        # wire click / hover sounds onto every button (also future ones)
        get_tree().node_added.connect(_on_node_added)

        _apply_music_settings()
        _apply_sfx_settings()


func _exit_tree() -> void:
        if _music_thread != null and _music_thread.is_started():
                _music_thread.wait_to_finish()


# ============================================================
# PUBLIC API
# ============================================================

## Plays a UI sound effect by event name ("click", "hover", "key",
## "add", "remove"). Silently does nothing when SFX are disabled or the
## event is unknown.
func play(event: String) -> void:
        if not sfx_enabled() or not _sfx_streams.has(event):
                return
        var stream: AudioStream = _sfx_streams[event]
        var player := _sfx_players[_sfx_round_robin]
        _sfx_round_robin = (_sfx_round_robin + 1) % _sfx_players.size()
        player.stream = stream
        player.volume_db = linear_to_db(clampf(sfx_volume(), 0.0001, 1.0))
        player.play()


func get_music_tracks() -> Array[String]:
        var tracks: Array[String] = [BUILT_IN_TRACK]
        for key in _music_streams.keys():
                tracks.append(key)
        return tracks


func music_enabled() -> bool:
        return int(AppSettings.get_setting("music_enabled", 1)) == 1


func sfx_enabled() -> bool:
        return int(AppSettings.get_setting("sfx_enabled", 1)) == 1


func music_volume() -> float:
        return clampf(float(AppSettings.get_setting("music_volume", 0.35)), 0.0, 1.0)


func sfx_volume() -> float:
        return clampf(float(AppSettings.get_setting("sfx_volume", 0.5)), 0.0, 1.0)


func current_music_track() -> String:
        var track := str(AppSettings.get_setting("music_track", BUILT_IN_TRACK))
        if track != BUILT_IN_TRACK and not _music_streams.has(track):
                track = BUILT_IN_TRACK
        return track


func set_music_enabled(enabled: bool) -> void:
        AppSettings.set_setting("music_enabled", 1 if enabled else 0)
        _apply_music_settings()


func set_sfx_enabled(enabled: bool) -> void:
        AppSettings.set_setting("sfx_enabled", 1 if enabled else 0)


func set_music_volume(volume: float) -> void:
        AppSettings.set_setting("music_volume", clampf(volume, 0.0, 1.0))
        _apply_music_settings()


func set_sfx_volume(volume: float) -> void:
        AppSettings.set_setting("sfx_volume", clampf(volume, 0.0, 1.0))


func set_music_track(track_name: String) -> void:
        if track_name != BUILT_IN_TRACK and not _music_streams.has(track_name):
                return
        AppSettings.set_setting("music_track", track_name)
        _apply_music_settings()


## Registry: re-scans the music folders. New files become selectable
## tracks; a removed selected track falls back to the built-in loop.
func rescan_music() -> void:
        for key in _music_streams.keys():
                if key != BUILT_IN_TRACK:
                        _music_streams.erase(key)
        _scan_music_files()
        var track := current_music_track()
        if track != BUILT_IN_TRACK and not _music_streams.has(track):
                AppSettings.set_setting("music_track", BUILT_IN_TRACK)
        _apply_music_settings()


## Registry: re-scans the sfx folders. File overrides replace the built-in
## blips again; overrides that disappeared restore the built-in sounds.
func rescan_sfx() -> void:
        _sfx_streams = _sfx_builtin.duplicate()
        _scan_sfx_overrides()


func _apply_music_settings() -> void:
        if _music_player == null:
                return
        _music_player.volume_db = linear_to_db(clampf(music_volume(), 0.0001, 1.0))
        if not music_enabled():
                _music_player.stop()
                return
        var stream: AudioStream = null
        var track := current_music_track()
        if track == BUILT_IN_TRACK:
                stream = _music_streams.get(BUILT_IN_TRACK, null)
        else:
                stream = _music_streams.get(track, null)
        if stream == null:
                return   # built-in loop still synthesizing
        if _music_player.stream != stream:
                _music_player.stream = stream
        if not _music_player.playing:
                _music_player.play()


func _apply_sfx_settings() -> void:
        # volume is applied per play(); nothing else to do
        pass


# ============================================================
# AUTOMATIC BUTTON HOOKS
# ============================================================

func _on_node_added(node: Node) -> void:
        if node is BaseButton:
                var btn := node as BaseButton
                if not btn.pressed.is_connected(_on_button_pressed):
                        btn.pressed.connect(_on_button_pressed)
                if not btn.mouse_entered.is_connected(_on_button_hovered):
                        btn.mouse_entered.connect(_on_button_hovered)


func _on_button_pressed() -> void:
        play("click")


func _on_button_hovered() -> void:
        play("hover")


# ============================================================
# FILE DISCOVERY
# ============================================================

func _scan_sfx_overrides() -> void:
        var folders := [SFX_RES_ROOT, SFX_USER_ROOT]
        for event in ["click", "hover", "key", "add", "remove"]:
                for folder in folders:
                        var stream := _load_first_audio(folder, event)
                        if stream != null:
                                _sfx_streams[event] = stream
                                break


func _scan_music_files() -> void:
        for folder in [MUSIC_RES_ROOT, MUSIC_USER_ROOT]:
                var dir := DirAccess.open(folder)
                if dir == null:
                        continue
                dir.list_dir_begin()
                var fname := dir.get_next()
                while fname != "":
                        if not dir.current_is_dir() and fname.get_extension().to_lower() in ["ogg", "mp3", "wav"]:
                                var stream := _load_audio(folder.path_join(fname))
                                if stream != null:
                                        _force_music_loop(stream)
                                        _music_streams[fname.get_basename()] = stream
                        fname = dir.get_next()
                dir.list_dir_end()


func _load_first_audio(folder: String, stem: String) -> AudioStream:
        var dir := DirAccess.open(folder)
        if dir == null:
                return null
        for ext in ["ogg", "mp3", "wav"]:
                var path := folder.path_join("%s.%s" % [stem, ext])
                if FileAccess.file_exists(path):
                        var stream := _load_audio(path)
                        if stream != null:
                                return stream
        return null


## Loads an audio file - imported project files via ResourceLoader, loose
## user:// files through the per-format static loaders.
func _load_audio(path: String) -> AudioStream:
        if ResourceLoader.exists(path):
                var res := ResourceLoader.load(path)
                if res is AudioStream:
                        return res
        match path.get_extension().to_lower():
                "ogg":
                        return AudioStreamOggVorbis.load_from_file(path)
                "mp3":
                        return AudioStreamMP3.load_from_file(path)
                "wav":
                        return AudioStreamWAV.load_from_file(path)
        return null


## Background music never stops: force the loop flag onto every loaded
## MUSIC stream, for every format. The static loaders (load_from_file)
## default to loop OFF, and an imported resource only carries a loop flag
## when the import options happen to set one - without this, a freshly
## added track played once and fell silent until the next rescan. SFX are
## never looped (they stay one-shot blips).
func _force_music_loop(stream: AudioStream) -> void:
        if stream is AudioStreamOggVorbis:
                (stream as AudioStreamOggVorbis).loop = true
        elif stream is AudioStreamMP3:
                (stream as AudioStreamMP3).loop = true
        elif stream is AudioStreamWAV:
                var wav := stream as AudioStreamWAV
                if wav.loop_mode == AudioStreamWAV.LOOP_DISABLED:
                        wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
                        wav.loop_begin = 0
                        wav.loop_end = _wav_frame_count(wav)


## Sample-frame count of a WAV stream (loop_end is in sample frames), so
## files without embedded loop points loop over their whole length.
func _wav_frame_count(wav: AudioStreamWAV) -> int:
        if wav.format == AudioStreamWAV.FORMAT_IMA_ADPCM:
                # two 4-bit samples packed per byte
                return (wav.data.size() * 2) / (2 if wav.stereo else 1)
        var bytes_per_frame := 2   # FORMAT_16_BITS
        if wav.format == AudioStreamWAV.FORMAT_8_BITS:
                bytes_per_frame = 1
        if wav.stereo:
                bytes_per_frame *= 2
        return wav.data.size() / bytes_per_frame


# ============================================================
# PROCEDURAL SYNTHESIS
# ============================================================

## Short interface blips, generated once at startup (tiny, instant).
func _generate_sfx() -> void:
        _sfx_streams["click"] = _blip(0.05, 1400.0, 900.0, 0.5, 0.002)
        _sfx_streams["hover"] = _blip(0.022, 1900.0, 1700.0, 0.16, 0.001)
        _sfx_streams["key"] = _blip(0.03, 980.0, 860.0, 0.28, 0.0015)
        _sfx_streams["add"] = _two_tone(0.07, 660.0, 990.0, 0.4)
        _sfx_streams["remove"] = _two_tone(0.07, 620.0, 370.0, 0.4)
        _sfx_builtin = _sfx_streams.duplicate()


## One sine sweep with an exponential decay envelope.
func _blip(duration: float, f_from: float, f_to: float, gain: float, decay: float) -> AudioStreamWAV:
        var n := int(duration * MIX_RATE)
        var data := PackedByteArray()
        data.resize(n * 2)
        for i in n:
                var t := float(i) / MIX_RATE
                var phase_progress := float(i) / maxf(1.0, float(n - 1))
                var freq := lerpf(f_from, f_to, phase_progress)
                var env := exp(-t / maxf(0.0001, decay))
                var s := sin(TAU * freq * t) * env * gain
                var v := int(clampf(s, -1.0, 1.0) * 32767.0)
                data.encode_s16(i * 2, v)
        return _wav_from_mono(data)


## Two sequential tones (rising = add, falling = remove).
func _two_tone(half_len: float, f1: float, f2: float, gain: float) -> AudioStreamWAV:
        var half := int(half_len * MIX_RATE)
        var n := half * 2
        var data := PackedByteArray()
        data.resize(n * 2)
        for i in n:
                var t := float(i) / MIX_RATE
                var freq := f1 if i < half else f2
                var local_t := t if i < half else t - half_len
                var env := exp(-local_t / (half_len * 0.6)) * (1.0 if i < half else 0.9)
                var s := sin(TAU * freq * t) * env * gain
                var v := int(clampf(s, -1.0, 1.0) * 32767.0)
                data.encode_s16(i * 2, v)
        return _wav_from_mono(data)


func _wav_from_mono(data: PackedByteArray) -> AudioStreamWAV:
        var wav := AudioStreamWAV.new()
        wav.format = AudioStreamWAV.FORMAT_16_BITS
        wav.mix_rate = MIX_RATE
        wav.stereo = false
        wav.data = data
        return wav


## Slow ambient pad loop: four detuned sine voices over a soft sub bass,
## moving through a dark chord progression with gentle crossfades and a
## breathing LFO. Runs on a worker thread and registers itself when done.
func _synthesize_ambient_loop() -> void:
        var rate := 22050
        var chord_len := 6.0
        # Am - F - C - G (mellow, slightly melancholic)
        var chords := [
                [110.0, 164.81, 220.0, 261.63],        # A2 E3 A3 C4
                [87.31, 130.81, 174.61, 220.0],        # F2 C3 F3 A3
                [130.81, 196.0, 261.63, 329.63],       # C3 G3 C4 E4
                [98.0, 146.83, 196.0, 246.94],         # G2 D3 G3 B3
        ]
        var n := int(chord_len * 4.0 * rate)
        var data := PackedByteArray()
        data.resize(n * 2)

        for i in n:
                var t := float(i) / rate
                var chord_idx := int(t / chord_len) % chords.size()
                var chord_t := fmod(t, chord_len)
                var chord: Array = chords[chord_idx]

                # gentle crossfade envelope per chord
                var env := 1.0
                if chord_t < 1.2:
                        env = chord_t / 1.2
                elif chord_t > chord_len - 1.2:
                        env = (chord_len - chord_t) / 1.2
                env = clampf(env, 0.0, 1.0)

                # breathing LFO
                var lfo := 0.85 + 0.15 * sin(TAU * 0.05 * t)

                var s := 0.0
                for voice in 4:
                        var f: float = chord[voice]
                        # main + slightly detuned copy for chorus width
                        s += sin(TAU * f * t) * 0.20
                        s += sin(TAU * f * 1.003 * t + 0.7) * 0.11
                # soft sub bass on the chord root
                var root: float = chord[0] * 0.5
                s += sin(TAU * root * t) * 0.22

                s *= env * lfo * 0.16
                var v := int(clampf(s, -1.0, 1.0) * 32767.0)
                data.encode_s16(i * 2, v)

        var wav := AudioStreamWAV.new()
        wav.format = AudioStreamWAV.FORMAT_16_BITS
        wav.mix_rate = rate
        wav.stereo = false
        wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
        wav.loop_begin = 0
        wav.loop_end = n
        wav.data = data

        # hand the result back to the main thread
        call_deferred("_register_builtin_music", wav)


func _register_builtin_music(wav: AudioStreamWAV) -> void:
        _music_streams[BUILT_IN_TRACK] = wav
        if _music_thread != null and _music_thread.is_started():
                _music_thread.wait_to_finish()
        # the user may have enabled music before the loop was ready
        _apply_music_settings()
