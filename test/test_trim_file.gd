extends Node

# End-to-end test of trim_file on a copy of the demo asset: trims, reloads, and
# proves the rebuilt frames are pixel-identical to the originals.

const Trimmer := preload("res://addons/spriteframes_atlas_trimmer/trimmer.gd")
const SRC := "res://demo/sample/hero_sprite_frames.tres"
const COPY := "res://demo/sample/_test_sprite_frames.tres"


func _ready() -> void:
	# Snapshot original frames (rendered to Images) before trimming.
	var orig: SpriteFrames = load(SRC)
	var before: Array[Image] = []
	for i in orig.get_frame_count("walk"):
		before.append(_frame_image(orig.get_frame_texture("walk", i)))

	# Copy so we don't clobber the shippable demo, then trim the copy.
	DirAccess.copy_absolute(
		ProjectSettings.globalize_path(SRC), ProjectSettings.globalize_path(COPY)
	)
	var t := Trimmer.new()
	t.gutter = 4
	var r := t.trim_file(COPY)
	print("trim_file ok=%s reason=%s src=%.3fMB packed=%.3fMB frames=%s"
		% [r.ok, r.get("reason", ""), r.get("src_mb", 0.0), r.get("packed_mb", 0.0), r.get("frames", 0)])
	assert(r.ok)

	# Reload the trimmed copy fresh and compare each frame to the original.
	var trimmed: SpriteFrames = ResourceLoader.load(COPY, "", ResourceLoader.CACHE_MODE_IGNORE)
	var has_margin := false
	var total_diff := 0
	for i in trimmed.get_frame_count("walk"):
		var tex := trimmed.get_frame_texture("walk", i)
		if tex is AtlasTexture and (tex as AtlasTexture).margin.size != Vector2.ZERO:
			has_margin = true
		total_diff += _diff(_frame_image(tex), before[i])

	print("frames carry margin: %s" % has_margin)
	print("trimmed-vs-original pixel diff: %d" % total_diff)
	print("TEST_RESULT: %s" % ("PASS (lossless)" if total_diff == 0 and has_margin else "FAIL"))

	# cleanup
	for p in [COPY, COPY.get_basename() + "_trimmed_atlas.png"]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(p))
	get_tree().quit()


func _frame_image(tex: Texture2D) -> Image:
	# Draw the AtlasTexture into a frame-sized image the way the engine would.
	var at := tex as AtlasTexture
	var fw := int(at.region.size.x + at.margin.size.x)
	var fh := int(at.region.size.y + at.margin.size.y)
	var img := Image.create(maxi(1, fw), maxi(1, fh), false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var piece := at.atlas.get_image().get_region(Rect2i(at.region))
	if piece.get_format() != Image.FORMAT_RGBA8:
		piece.convert(Image.FORMAT_RGBA8)
	img.blit_rect(piece, Rect2i(Vector2i.ZERO, piece.get_size()), Vector2i(at.margin.position))
	return img


func _diff(a: Image, b: Image) -> int:
	if a.get_size() != b.get_size():
		return 999999
	var n := 0
	for y in a.get_height():
		for x in a.get_width():
			var pa := a.get_pixel(x, y)
			var pb := b.get_pixel(x, y)
			# RGB of fully-transparent pixels is invisible (and differs only because
			# the imported original had process/fix_alpha_border applied); ignore it.
			if pa.a < 0.004 and pb.a < 0.004:
				continue
			if pa != pb:
				n += 1
	return n
