# SpriteFrames Atlas Trimmer

A Godot 4 editor plugin that **losslessly** shrinks the texture memory of
`SpriteFrames` animations by trimming their atlas to each frame's non-transparent
bounds. Especially effective on **[PVGames](https://pvgames.itch.io/) art** and any
sprite sheet where each frame is a large fixed-size cell that the character only
partly fills.

Typical result: **50–90% less VRAM per animation, with zero visual change.**

> ⚠️ **AI-generated.** This plugin was written **entirely by an AI** (Anthropic's
> Claude). It ships with automated tests that verify the result is lossless
> (pixel-identical, including across multiple atlas pages), and it was used to cut a
> real shipping game's character/monster texture memory by ~80% — so it has produced
> good results. But it has **not had broad human review**. Treat it like any
> third-party tool: **run it on a copy of your assets, keep your originals in version
> control, and review the code before relying on it in production.**

## The problem

Sprite sheets are usually packed as fixed-size cells sized for the *largest* frame
(a wide attack swing, a big spell). A walking or idle frame then fills only a small
fraction of its cell — often **~15%** for a humanoid — and the rest is transparent
padding. That's fine on disk (PNG compresses empty space away), but in **VRAM** the
GPU stores textures at a fixed rate (BC7/ASTC ≈ 1 byte/pixel), so **every
transparent pixel costs the same as a real one.** A single geared character or a few
large monsters can then blow past a mobile device's per-app memory budget.

## What it does

For a selected `SpriteFrames`, the plugin:

1. Trims every unique frame to its **alpha bounding box** (drops the transparent
   padding), de-duplicating identical frames.
2. Packs the trimmed sprites tightly into a new atlas.
3. Rebuilds each frame as an `AtlasTexture` whose **`region`** points at the trimmed
   pixels and whose **`margin`** re-expands it to the *exact original frame size and
   offset*.

Because the `margin` restores each frame's original footprint, **playback timing,
size, positioning, and multi-layer/paperdoll alignment are byte-for-byte
identical** — the trim is invisible. It's the same idea Diablo II-era engines used
(sparse per-frame sprite storage), done with stock Godot resources.

A small transparent **gutter** (default 4 px) is baked around each sprite so
edge-sampling shaders (outline/highlight, drop shadow) read transparency at a
frame's border instead of the neighbouring packed sprite.

## Install

- **Asset Library:** search for "SpriteFrames Atlas Trimmer", download, and enable it
  in *Project → Project Settings → Plugins*.
- **Manual:** copy `addons/spriteframes_atlas_trimmer/` into your project's
  `addons/` folder and enable the plugin.

## Usage

1. Enable the plugin. An **"Atlas Trimmer"** dock appears (bottom-right by default).
2. In the **FileSystem** dock, select one or more `*_sprite_frames.tres` (or a
   folder — it'll find the `SpriteFrames` inside).
3. Set the **Gutter** if needed (see below), then click **Trim Selected
   SpriteFrames**.
4. The plugin writes a `<name>_trimmed_atlas.png` next to each resource, re-imports
   it, rewrites the `SpriteFrames`, and logs the savings.

Commit the rewritten `.tres` and the new atlas PNG(s) like any other asset. Running
again is safe — an already-trimmed resource (its frames carry a `margin`) is
skipped. To re-trim, restore the original `.tres`/atlas from version control first.

### Gutter

The gutter is the transparent border kept around each sprite. It must be **≥ the
largest distance any shader samples from a pixel** on these frames:

- Outline / selection-highlight shaders: usually 1–3 px.
- Blur / drop-shadow shaders: their kernel radius (e.g. 4 px).

If you don't apply neighbour-sampling shaders to these sprites, `0` gives the
smallest atlas. When in doubt, `4` is a safe default.

## Demo

`demo/sample/` contains a padded `hero_sprite_frames.tres` you can trim to see it
work. `test/` has headless validation scenes that prove the result is
pixel-identical (`test_trimmer.gd`, `test_trim_file.gd`).

## Notes & limits

- Godot **4.x** (developed on 4.6).
- Works on `SpriteFrames` whose frames are `AtlasTexture`s over a shared source
  image. Frames that aren't `AtlasTexture`s are passed through untouched.
- It reads the **lossless source** of the atlas, so it never re-compresses your art;
  Godot re-imports the trimmed atlas with your project's normal texture settings.
- The savings are in **VRAM / runtime memory**. On-disk size changes little (PNG
  already compressed the empty space).
- Very large frame sets spill to extra atlas pages (`_trimmed_atlas_2.png`, …) so no
  single page exceeds the GPU limit (`max_dim`, default 8192).

## License

MIT — see [LICENSE](LICENSE).
