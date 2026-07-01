extends Node

# Headless validation of the trim algorithm: build a synthetic padded SpriteFrames,
# plan the trim, and prove every reconstructed frame (region placed back at its
# margin) is pixel-identical to the original — including across multiple atlas pages.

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
	var ok := true
	ok = _run("single page", 8192, 1) and ok
	ok = _run("multi page ", 100, 2) and ok  # tiny max_dim forces the pack to spill
	print("TEST_RESULT: %s" % ("PASS (lossless)" if ok else "FAIL"))
	get_tree().quit()


func _run(label: String, max_dim: int, min_pages: int) -> bool:
	var src := Image.create(CELL * SPRITES.size(), CELL, false, Image.FORMAT_RGBA8)
	src.fill(Color(0, 0, 0, 0))
	for i in SPRITES.size():
		var block := Image.create(SPRITES[i][1].x, SPRITES[i][1].y, false, Image.FORMAT_RGBA8)
		block.fill(SPRITES[i][0])
		src.blit_rect(block, Rect2i(Vector2i.ZERO, SPRITES[i][1]), Vector2i(i * CELL, 0) + SPRITES[i][2])

	var atlas_tex := ImageTexture.create_from_image(src)
	var sf := SpriteFrames.new()
	sf.add_animation("default")
	sf.remove_frame("default", 0)
	for i in SPRITES.size():
		var at := AtlasTexture.new()
		at.atlas = atlas_tex
		at.region = Rect2(i * CELL, 0, CELL, CELL)
		sf.add_frame("default", at, 1.0)

	var t := Trimmer.new()
	t.gutter = 4
	t.max_dim = max_dim
	var p := t.plan(sf)
	assert(p.ok, "plan failed: %s" % p.get("reason", ""))

	var atlases: Array = p.atlases
	var new_px := 0
	for a in atlases:
		new_px += a.get_width() * a.get_height()
	var src_px := src.get_width() * src.get_height()

	var total_diff := 0
	for e in p.entries:
		var region: Rect2i = e.region
		var margin: Rect2i = e.margin
		var recon := Image.create(
			region.size.x + margin.size.x, region.size.y + margin.size.y, false, Image.FORMAT_RGBA8
		)
		recon.fill(Color(0, 0, 0, 0))
		var piece: Image = atlases[e.page].get_region(region)
		recon.blit_rect(piece, Rect2i(Vector2i.ZERO, piece.get_size()), margin.position)
		total_diff += _diff(recon, src.get_region(Rect2i(e.idx * CELL, 0, CELL, CELL)))

	var pages_ok := atlases.size() >= min_pages
	var diff_ok := total_diff == 0
	print(
		"[%s] %d px -> %d px (%.0f%%), %d page(s) (>=%d? %s), diff=%d %s"
		% [
			label, src_px, new_px, 100.0 * new_px / src_px, atlases.size(), min_pages, pages_ok,
			total_diff, ("OK" if pages_ok and diff_ok else "FAIL")
		]
	)
	return pages_ok and diff_ok


func _diff(a: Image, b: Image) -> int:
	if a.get_size() != b.get_size():
		return 999999
	var n := 0
	for y in a.get_height():
		for x in a.get_width():
			if a.get_pixel(x, y) != b.get_pixel(x, y):
				n += 1
	return n
