@tool
extends VBoxContainer
## Editor dock for the SpriteFrames Atlas Trimmer. Select one or more
## *_sprite_frames.tres in the FileSystem dock, set a gutter, and Trim.

const Trimmer := preload("res://addons/spriteframes_atlas_trimmer/trimmer.gd")

var _gutter: SpinBox
var _log: RichTextLabel


func _init() -> void:
	name = "Atlas Trimmer"


func _ready() -> void:
	add_theme_constant_override("separation", 6)

	var title := Label.new()
	title.text = "SpriteFrames Atlas Trimmer"
	title.add_theme_font_size_override("font_size", 15)
	add_child(title)

	var help := Label.new()
	help.text = (
		"Select SpriteFrames (.tres) in the FileSystem dock, then Trim. Lossless: "
		+ "atlases shrink to non-transparent bounds; frames are rebuilt with region+margin."
	)
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(help)

	var row := HBoxContainer.new()
	add_child(row)
	var glabel := Label.new()
	glabel.text = "Gutter (px):"
	glabel.tooltip_text = (
		"Transparent border around each sprite so edge-sampling shaders (outline,"
		+ " drop shadow) don't read the neighbour. Use >= the largest such radius."
	)
	row.add_child(glabel)
	_gutter = SpinBox.new()
	_gutter.min_value = 0
	_gutter.max_value = 32
	_gutter.value = 4
	row.add_child(_gutter)

	var trim_btn := Button.new()
	trim_btn.text = "Trim Selected SpriteFrames"
	trim_btn.pressed.connect(_on_trim_selected)
	add_child(trim_btn)

	var clear_btn := Button.new()
	clear_btn.text = "Clear log"
	clear_btn.pressed.connect(func() -> void: _log.clear())
	add_child(clear_btn)

	_log = RichTextLabel.new()
	_log.bbcode_enabled = true
	_log.scroll_following = true
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log.custom_minimum_size = Vector2(0, 160)
	add_child(_log)
	_line("[i]Ready. Select SpriteFrames and press Trim.[/i]")


func _on_trim_selected() -> void:
	var paths := EditorInterface.get_selected_paths()
	var targets: Array[String] = []
	for p in paths:
		targets.append_array(_collect_sprite_frames(p))
	if targets.is_empty():
		_line("[color=orange]No SpriteFrames .tres selected in the FileSystem dock.[/color]")
		return

	var gutter := int(_gutter.value)
	var total_src := 0.0
	var total_new := 0.0
	for path in targets:
		var t := Trimmer.new()
		t.gutter = gutter
		var r := t.trim_file(path)
		if not r.ok:
			_line("[color=orange]skip[/color] %s — %s" % [path.get_file(), r.reason])
			continue
		total_src += r.src_mb
		total_new += r.packed_mb
		_line(
			"[color=lime]trimmed[/color] %s — %d frames, ~%.1f → ~%.1f MB (uncompressed)"
			% [path.get_file(), r.frames, r.src_mb, r.packed_mb]
		)
	if total_src > 0.0:
		_line(
			"[b]Total: ~%.0f → ~%.0f MB uncompressed (%.0f%%). Compressed VRAM ~= /4.[/b]"
			% [total_src, total_new, 100.0 * total_new / total_src]
		)
	EditorInterface.get_resource_filesystem().scan()


# Accept a .tres directly, or scan a folder for *_sprite_frames.tres.
func _collect_sprite_frames(path: String) -> Array[String]:
	var out: Array[String] = []
	if path.ends_with(".tres"):
		if load(path) is SpriteFrames:
			out.append(path)
	elif path.ends_with("/"):
		var dir := DirAccess.open(path)
		if dir != null:
			for f in dir.get_files():
				if f.ends_with("_sprite_frames.tres"):
					var full := path + f
					if load(full) is SpriteFrames:
						out.append(full)
	return out


func _line(bb: String) -> void:
	_log.append_text(bb + "\n")
