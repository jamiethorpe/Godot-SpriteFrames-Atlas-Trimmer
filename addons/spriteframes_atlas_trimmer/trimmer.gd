@tool
extends RefCounted
class_name SFAtlasTrimmer
## Losslessly trims a SpriteFrames' packed atlas to each frame's non-transparent
## bounds, then rebuilds the frames with AtlasTexture region + margin so playback,
## size and positioning are byte-for-byte identical. Padded sprite sheets (e.g.
## PVGames art, where a frame fills ~15% of its cell) shrink 50-90% in VRAM.
##
## Usage: SFAtlasTrimmer.new().trim_file("res://enemy_sprite_frames.tres")
## (in the editor, so the new atlas PNG can be re-imported).

const MAX_DIM := 8192

## A transparent border baked around every sprite so edge-sampling shaders (outline,
## drop shadow) read transparency at a frame's border instead of the neighbour.
var gutter := 4

var last_error := ""


# --- pure planning (no disk I/O) — the algorithm, unit-testable ---------------------


## Build the trimmed atlas Image + per-frame region/margin for `sf`. Returns:
##   { ok, reason, atlas: Image, entries: Array, src_px: int, packed_px: int }
## entries: [{ anim, idx, region: Rect2i, margin: Rect2i, duration: float, passthrough }]
func plan(sf: SpriteFrames) -> Dictionary:
	for anim in sf.get_animation_names():
		for i in sf.get_frame_count(anim):
			var t := sf.get_frame_texture(anim, i)
			if t is AtlasTexture and (t as AtlasTexture).margin.size != Vector2.ZERO:
				return {ok = false, reason = "already trimmed (frames carry a margin)"}

	var sources := {}  # source png path -> Image
	var content_to_cell := {}  # sha1 hex -> cell index
	var cells := []  # { crop:Image, trim:Vector2i, frame:Vector2i, gut:int, pos:Vector2i }
	var entries := []  # per frame
	var src_px := 0

	for anim in sf.get_animation_names():
		for i in sf.get_frame_count(anim):
			var dur := sf.get_frame_duration(anim, i)
			var t := sf.get_frame_texture(anim, i)
			if not (t is AtlasTexture):
				entries.append({anim = anim, idx = i, duration = dur, passthrough = t})
				continue
			var at := t as AtlasTexture
			var src := _source_image(at.atlas, sources)
			if src == null:
				return {ok = false, reason = "cannot read source image for %s" % at.atlas}
			var region := _clamp_region(Rect2i(at.region), src.get_size())
			var frame := Vector2i(region.size)
			var crop := src.get_region(region)
			var ci := _intern_cell(crop, frame, content_to_cell, cells)
			entries.append({anim = anim, idx = i, duration = dur, cell = ci})

	if cells.is_empty():
		return {ok = false, reason = "no AtlasTexture frames found to trim"}
	for path in sources:
		src_px += int((sources[path] as Image).get_width() * (sources[path] as Image).get_height())

	var page := _shelf_pack(cells)
	var atlas := Image.create(page.x, page.y, false, Image.FORMAT_RGBA8)
	atlas.fill(Color(0, 0, 0, 0))
	for c in cells:
		atlas.blit_rect(
			c.crop, Rect2i(Vector2i.ZERO, c.crop.get_size()), c.pos + Vector2i(c.gut, c.gut)
		)

	# resolve each frame's region + margin from its cell
	for e in entries:
		if e.has("passthrough"):
			continue
		var c = cells[e.cell]
		var pw: int = c.crop.get_width() + 2 * c.gut
		var ph: int = c.crop.get_height() + 2 * c.gut
		e["region"] = Rect2i(c.pos, Vector2i(pw, ph))
		e["margin"] = Rect2i(
			c.trim.x - c.gut, c.trim.y - c.gut, c.frame.x - pw, c.frame.y - ph
		)
		e.erase("cell")

	return {
		ok = true,
		reason = "",
		atlas = atlas,
		entries = entries,
		src_px = src_px,
		packed_px = page.x * page.y,
	}


# --- file application (editor) ------------------------------------------------------


## Trim the SpriteFrames at `sf_path` in place. Writes a new atlas PNG next to it,
## re-imports it, rebuilds the resource and saves. Returns a stats Dictionary
## (ok / reason / src_mb / packed_mb / atlas_path). Run from the editor.
func trim_file(sf_path: String) -> Dictionary:
	last_error = ""
	var sf := load(sf_path) as SpriteFrames
	if sf == null:
		return {ok = false, reason = "not a SpriteFrames: %s" % sf_path}
	var p := plan(sf)
	if not p.ok:
		return {ok = false, reason = p.reason}

	var atlas_path := sf_path.get_basename() + "_trimmed_atlas.png"
	var abs := ProjectSettings.globalize_path(atlas_path)
	var err := (p.atlas as Image).save_png(abs)
	if err != OK:
		return {ok = false, reason = "save_png failed (%d) -> %s" % [err, atlas_path]}

	if Engine.is_editor_hint():
		var efs := EditorInterface.get_resource_filesystem()
		efs.update_file(atlas_path)
		efs.reimport_files([atlas_path])
	# In the editor the re-imported (VRAM-compressed) atlas is referenced by path.
	# Outside the editor (or before import), fall back to an embedded texture so the
	# rewrite still works — mainly for headless testing.
	var atlas_tex := load(atlas_path) as Texture2D
	if atlas_tex == null:
		atlas_tex = ImageTexture.create_from_image(p.atlas)

	for e in p.entries:
		if e.has("passthrough"):
			continue
		var at := AtlasTexture.new()
		at.atlas = atlas_tex
		at.region = Rect2(e.region)
		at.margin = Rect2(e.margin)
		at.filter_clip = true
		sf.set_frame(e.anim, e.idx, at, e.duration)

	err = ResourceSaver.save(sf, sf_path)
	if err != OK:
		return {ok = false, reason = "ResourceSaver.save failed (%d)" % err}

	var src_mb: float = p.src_px * 4.0 / 1048576.0
	var packed_mb: float = p.packed_px * 4.0 / 1048576.0
	return {
		ok = true,
		reason = "",
		src_mb = src_mb,
		packed_mb = packed_mb,
		atlas_path = atlas_path,
		frames = p.entries.size(),
	}


# --- helpers ------------------------------------------------------------------------


func _source_image(atlas: Texture2D, cache: Dictionary) -> Image:
	if atlas == null:
		return null
	var path := atlas.resource_path
	if cache.has(path):
		return cache[path]
	# Load the LOSSLESS source file (not the compressed .ctex) so trimming never
	# re-compresses. Fall back to the texture's own image for embedded atlases.
	var img: Image = null
	if not path.is_empty() and ResourceLoader.exists(path):
		img = Image.new()
		if img.load(path) != OK:
			img = atlas.get_image()
	else:
		img = atlas.get_image()
	if img != null and img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	cache[path] = img
	return img


func _clamp_region(r: Rect2i, size: Vector2i) -> Rect2i:
	return r.intersection(Rect2i(Vector2i.ZERO, size))


func _intern_cell(crop: Image, frame: Vector2i, dedup: Dictionary, cells: Array) -> int:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA1)
	ctx.update(crop.get_data())
	var key := ctx.finish().hex_encode()
	if dedup.has(key):
		return dedup[key]
	var ci := cells.size()
	dedup[key] = ci
	var used := crop.get_used_rect()
	if used.size.x <= 0 or used.size.y <= 0:  # fully transparent
		cells.append(
			{crop = Image.create(1, 1, false, Image.FORMAT_RGBA8), trim = Vector2i.ZERO,
			frame = frame, gut = 0, pos = Vector2i.ZERO}
		)
	else:
		cells.append(
			{crop = crop.get_region(used), trim = used.position, frame = frame, gut = gutter,
			pos = Vector2i.ZERO}
		)
	return ci


func _shelf_pack(cells: Array) -> Vector2i:
	var heights := []
	for c in cells:
		heights.append(c.crop.get_height() + 2 * c.gut)
	var order := range(cells.size())
	order.sort_custom(func(a, b): return heights[a] > heights[b])
	var x := 0
	var y := 0
	var shelf_h := 0
	var w_used := 0
	for i in order:
		var c = cells[i]
		var pw: int = c.crop.get_width() + 2 * c.gut
		var ph: int = c.crop.get_height() + 2 * c.gut
		if x + pw > MAX_DIM:
			x = 0
			y += shelf_h
			shelf_h = 0
		c.pos = Vector2i(x, y)
		x += pw
		shelf_h = max(shelf_h, ph)
		w_used = max(w_used, x)
	return Vector2i(w_used, y + shelf_h)
