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

## Max page dimension; content past this spills to extra atlas pages. 8192 is safe on
## every current target GPU (iOS Metal allows 16384).
var max_dim := 8192

## A transparent border baked around every sprite so edge-sampling shaders (outline,
## drop shadow) read transparency at a frame's border instead of the neighbour.
var gutter := 4

var last_error := ""


# --- pure planning (no disk I/O) — the algorithm, unit-testable ---------------------


## Build the trimmed atlas page(s) + per-frame region/margin for `sf`. Returns:
##   { ok, reason, atlases: Array[Image], entries: Array, src_px: int, packed_px: int }
## entries: [{ anim, idx, region: Rect2i, margin: Rect2i, page: int, duration, passthrough }]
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

	var page_count := _shelf_pack(cells)
	var atlases: Array[Image] = []
	var packed_px := 0
	for pg in page_count:
		var pw_max := 1
		var ph_max := 1
		for c in cells:
			if c.page == pg:
				pw_max = maxi(pw_max, c.pos.x + c.crop.get_width() + 2 * c.gut)
				ph_max = maxi(ph_max, c.pos.y + c.crop.get_height() + 2 * c.gut)
		var img := Image.create(pw_max, ph_max, false, Image.FORMAT_RGBA8)
		img.fill(Color(0, 0, 0, 0))
		for c in cells:
			if c.page == pg:
				img.blit_rect(
					c.crop, Rect2i(Vector2i.ZERO, c.crop.get_size()), c.pos + Vector2i(c.gut, c.gut)
				)
		atlases.append(img)
		packed_px += pw_max * ph_max

	# resolve each frame's region + margin (+ atlas page) from its cell
	for e in entries:
		if e.has("passthrough"):
			continue
		var c = cells[e.cell]
		var pw: int = c.crop.get_width() + 2 * c.gut
		var ph: int = c.crop.get_height() + 2 * c.gut
		e["region"] = Rect2i(c.pos, Vector2i(pw, ph))
		e["margin"] = Rect2i(c.trim.x - c.gut, c.trim.y - c.gut, c.frame.x - pw, c.frame.y - ph)
		e["page"] = c.page
		e.erase("cell")

	return {
		ok = true,
		reason = "",
		atlases = atlases,
		entries = entries,
		src_px = src_px,
		packed_px = packed_px,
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

	var base := sf_path.get_basename()
	var atlas_paths: Array[String] = []
	for pg in (p.atlases as Array).size():
		var apath := base + "_trimmed_atlas.png"
		if pg > 0:
			apath = base + "_trimmed_atlas_%d.png" % (pg + 1)
		var err := (p.atlases[pg] as Image).save_png(ProjectSettings.globalize_path(apath))
		if err != OK:
			return {ok = false, reason = "save_png failed (%d) -> %s" % [err, apath]}
		atlas_paths.append(apath)

	if Engine.is_editor_hint():
		var efs := EditorInterface.get_resource_filesystem()
		for apath in atlas_paths:
			efs.update_file(apath)
		efs.reimport_files(atlas_paths)

	# In the editor the re-imported (VRAM-compressed) atlases are referenced by path.
	# Outside the editor (or before import), fall back to an embedded texture so the
	# rewrite still works — mainly for headless testing.
	var page_textures: Array[Texture2D] = []
	for pg in atlas_paths.size():
		var tex := load(atlas_paths[pg]) as Texture2D
		if tex == null:
			tex = ImageTexture.create_from_image(p.atlases[pg])
		page_textures.append(tex)

	for e in p.entries:
		if e.has("passthrough"):
			continue
		var at := AtlasTexture.new()
		at.atlas = page_textures[e.page]
		at.region = Rect2(e.region)
		at.margin = Rect2(e.margin)
		at.filter_clip = true
		sf.set_frame(e.anim, e.idx, at, e.duration)

	var save_err := ResourceSaver.save(sf, sf_path)
	if save_err != OK:
		return {ok = false, reason = "ResourceSaver.save failed (%d)" % save_err}

	var src_mb: float = p.src_px * 4.0 / 1048576.0
	var packed_mb: float = p.packed_px * 4.0 / 1048576.0
	return {
		ok = true,
		reason = "",
		src_mb = src_mb,
		packed_mb = packed_mb,
		atlas_paths = atlas_paths,
		pages = atlas_paths.size(),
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
			frame = frame, gut = 0, pos = Vector2i.ZERO, page = 0}
		)
	else:
		cells.append(
			{crop = crop.get_region(used), trim = used.position, frame = frame, gut = gutter,
			pos = Vector2i.ZERO, page = 0}
		)
	return ci


## Shelf-pack cells, spilling to extra pages past MAX_DIM. Sets cell.pos + cell.page;
## returns the page count.
func _shelf_pack(cells: Array) -> int:
	var heights := []
	for c in cells:
		heights.append(c.crop.get_height() + 2 * c.gut)
	var order := range(cells.size())
	order.sort_custom(func(a, b): return heights[a] > heights[b])
	var page := 0
	var x := 0
	var y := 0
	var shelf_h := 0
	for i in order:
		var c = cells[i]
		var pw: int = c.crop.get_width() + 2 * c.gut
		var ph: int = c.crop.get_height() + 2 * c.gut
		if x + pw > max_dim:  # next shelf
			x = 0
			y += shelf_h
			shelf_h = 0
		if y + ph > max_dim:  # doesn't fit this page -> start a new page
			page += 1
			x = 0
			y = 0
			shelf_h = 0
		c.pos = Vector2i(x, y)
		c.page = page
		x += pw
		shelf_h = max(shelf_h, ph)
	return page + 1
