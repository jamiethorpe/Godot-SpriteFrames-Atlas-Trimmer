extends Node

# Headless validation of the trim algorithm: build a synthetic padded SpriteFrames,
# plan the trim, and prove every reconstructed frame (region placed back at its
# margin) is pixel-identical to the original — i.e. the trim is lossless.

const Trimmer := preload("res://addons/spriteframes_atlas_trimmer/trimmer.gd")

const CELL := 200
const SPRITES := [
	# color, content size, offset within the cell (lots of transparent padding)
	[Color(1, 0, 0, 1), Vector2i(40, 80), Vector2i(50, 60)],
	[Color(0, 1, 0, 1), Vector2i(60, 50), Vector2i(30, 20)],
	[Color(0, 0, 1, 1), Vector2i(30, 30), Vector2i(100, 100)],
	[Color(1, 1, 0, 1), Vector2i(90, 20), Vector2i(20, 150)],
]


func _ready() -> void:
	var src := Image.create(CELL * SPRITES.size(), CELL, false, Image.FORMAT_RGBA8)
	src.fill(Color(0, 0, 0, 0))
	for i in SPRITES.size():
		var col: Color = SPRITES[i][0]
		var sz: Vector2i = SPRITES[i][1]
		var off: Vector2i = SPRITES[i][2]
		var block := Image.create(sz.x, sz.y, false, Image.FORMAT_RGBA8)
		block.fill(col)
		src.blit_rect(block, Rect2i(Vector2i.ZERO, sz), Vector2i(i * CELL, 0) + off)

	var atlas_tex := ImageTexture.create_from_image(src)
	var sf := SpriteFrames.new()
	sf.add_animation("default")
	sf.remove_frame("default", 0)  # ensure empty
	for i in SPRITES.size():
		var at := AtlasTexture.new()
		at.atlas = atlas_tex
		at.region = Rect2(i * CELL, 0, CELL, CELL)
		sf.add_frame("default", at, 1.0)

	var t := Trimmer.new()
	t.gutter = 4
	var p := t.plan(sf)
	assert(p.ok, "plan failed: %s" % p.get("reason", ""))

	var trimmed: Image = p.atlas
	var src_px := src.get_width() * src.get_height()
	var new_px := trimmed.get_width() * trimmed.get_height()
	print(
		"atlas %dx%d (%d px) -> %dx%d (%d px)  = %.0f%% of original"
		% [
			src.get_width(), src.get_height(), src_px,
			trimmed.get_width(), trimmed.get_height(), new_px,
			100.0 * new_px / src_px
		]
	)

	# Reconstruct each frame from the trimmed atlas + region + margin, compare to original.
	var total_diff := 0
	for e in p.entries:
		var region: Rect2i = e.region
		var margin: Rect2i = e.margin
		var frame := Rect2i(region.size.x + margin.size.x, region.size.y + margin.size.y, 0, 0)
		var fw := region.size.x + margin.size.x
		var fh := region.size.y + margin.size.y
		var recon := Image.create(fw, fh, false, Image.FORMAT_RGBA8)
		recon.fill(Color(0, 0, 0, 0))
		var piece := trimmed.get_region(region)
		recon.blit_rect(piece, Rect2i(Vector2i.ZERO, piece.get_size()), margin.position)
		var original := src.get_region(Rect2i(e.idx * CELL, 0, CELL, CELL))
		total_diff += _diff(recon, original)

	print("reconstructed-vs-original pixel diff: %d" % total_diff)
	print("TEST_RESULT: %s" % ("PASS (lossless)" if total_diff == 0 else "FAIL"))
	get_tree().quit()


func _diff(a: Image, b: Image) -> int:
	if a.get_size() != b.get_size():
		return 999999
	var n := 0
	for y in a.get_height():
		for x in a.get_width():
			if a.get_pixel(x, y) != b.get_pixel(x, y):
				n += 1
	return n
