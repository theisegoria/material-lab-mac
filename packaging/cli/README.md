# material-lab

Turn a photograph into an editable set of game-ready PBR texture maps, from the command line, entirely on your Mac.

`material-lab` is the free command-line companion to **Material Lab** for Mac and **Material Capture** for iPhone. It runs the same derivation engine as the apps, for batches, build pipelines and scripting.

- **One photo in, a full PBR material out.** Albedo, 16-bit height, normal, roughness and ambient occlusion, plus cavity, convexity, slope and edge masks, an optional bent normal and a packed ORM map. A 1K material takes about a tenth of a second on Apple silicon.
- **Optional learned geometry.** With your own copy of Microsoft's MoGe-2 normal estimator, `--learned` runs it on the Neural Engine and fuses it with the photo's detail, so mortar reads as recessed between bricks and grout between tiles. The model is not included: its weights are licensed for non-commercial use ([more](#learned-geometry)).
- **Seamless tiling.** `--repair-albedo auto` rebuilds the photo so it repeats on both axes, cutting along the least visible seam instead of blurring the edges.
- **48 material presets.** Start from a tuned recipe: brick, cobblestones, concrete, plaster, tile, wood planks, bark, soil, gravel, grass, denim, leather, brushed and rusted steel, copper, plastic, and industrial surfaces (painted and bare sheet metal, riveted plate, perforated sheet, grating, rubber flooring, quilted insulation, technical fabric, moulded tiles) (`--list-presets`).
- **Depth from the image, not a flat prior.** With learned geometry the relief keeps the depth the estimator saw (rivets, seams, perforations), lighting painted into the colour map is divided out of the albedo and used as a height cue instead, and ambient occlusion reaches broad valleys such as ribs and quilting.
- **Bring your own maps.** Start from a hand-painted albedo (`--authored`) and drop in your own height, normal, roughness, AO or metalness maps; Material Lab fills in the rest and keeps everything consistent.
- **Clean materials.** Remove uneven lighting (`--equalize`), physically based ambient occlusion, roughness that follows the surface's texture rather than its paint colour, relief that still reads from a few metres away (seams, fasteners, chips and dents), and metalness only when you assign it.
- **Export anywhere.** glTF, USDZ, MaterialX, Unreal, Unity (URP, Built-in and HDRP), Godot, Blender, Substance 3D, Roblox and Minecraft (LabPBR), with OpenGL or DirectX normals.
- **Built for pipelines.** One command per folder: a `material-lab.json` beside the images sets presets by file name or sidecar class, learned geometry, size and exports, so `material-lab --catalog DIR --output OUT` needs no flags. Also catalog batches with `--jobs`, JSON reports, watch folders, recipe files, and recipes saved in the Material Lab Mac app.
- **Inspect anything.** `--info`, `--contact-sheet`, `--diff` and a lit `--preview` render for any bundle.
- **Works with Claude and other agents.** `material-lab mcp` is a Model Context Protocol server: an agent can derive, look at and export materials for you.
- **Private.** No account and no network: everything happens on your Mac.

Every derived map is an estimate made from one photograph; each bundle records exactly how it was made.

## Requirements

An Apple Silicon Mac running macOS 15 Sequoia or later.

## Install

### Homebrew

```sh
brew tap theisegoria/material-lab-cli https://github.com/theisegoria/material-lab-cli
brew trust theisegoria/material-lab-cli    # Homebrew 7 asks you to trust third-party taps once
brew install material-lab
```

### Direct download

Download `material-lab-<version>-macos-arm64.tar.gz` from [Releases](https://github.com/theisegoria/material-lab-cli/releases), check it against its `.sha256`, then:

```sh
tar -xzf material-lab-1.4.0-macos-arm64.tar.gz
sudo cp -R material-lab-1.4.0-macos-arm64/{bin,share} /usr/local/
```

### From a source checkout

```sh
scripts/install_cli.sh                      # builds and installs to ~/.local (bin, share/material-lab, man page, completions)
scripts/install_cli.sh --prefix /opt/tools --test --model path/to/MoGe2Normals.mlmodelc   # --model: your own copy, optional
material-lab --version                      # CLI, derivation core, commit, and the learned model --learned will use
```

The script never runs Homebrew; it tells you when another `material-lab` comes first on your `PATH`.

Keep `bin/material-lab` and `share/material-lab/` together so `--resolution` finds its upscaler adapter. The binary is signed with a Developer ID but not yet notarized. If you downloaded the archive with a browser, macOS may refuse to run it the first time; clear the quarantine flag with `xattr -dr com.apple.quarantine material-lab-1.4.0-macos-arm64`.

## Quick start

```sh
# A brick wall, rebuilt to tile, ready for Unreal and glTF:
material-lab --input wall.jpg --output wall --label "red brick" --preset red-brick \
    --repair-albedo auto --also-export unreal,glb

# Look at the result:
material-lab --info wall.pbrmaterial
material-lab --contact-sheet wall.pbrmaterial --output wall-maps.png
material-lab --preview wall.pbrmaterial --output wall-lit.png     # on a sphere, and tiled 2 x 2

# A folder of colour maps, set up once in its material-lab.json (see "Folder recipes" below):
material-lab --catalog maps --output materials

# A whole catalog, two at a time, with a report:
material-lab --catalog catalog.json --output materials --recipe slate.json --jobs 2 --report report.json

# Derive anything dropped into a folder:
material-lab --watch ~/Inbox/textures --output ~/Materials --also-export glb

# Moss in the hollows of a stone wall (height, slope, seeded noise or a painted mask):
material-lab layer --base stone.pbrmaterial --top moss.pbrmaterial --mask height --invert --output mossy

# Seeded variants, and a 4 x 4 tile with no visible repetition:
material-lab --input mossy.pbrmaterial --variant 7 --output mossy-v7
material-lab --input mossy.pbrmaterial --large-tile 4 --output mossy-4x4

# A 4K material (the pinned Real-ESRGAN upscaler enlarges smaller photos; see docs/UPSCALE.md):
material-lab --input wall.jpg --output wall-4k --preset red-brick --resolution 4096 --upscaler-root ~/vendor/realesrgan

# Another scanner's depth map as measured form:
material-lab --input wall.jpg --output wall-scan --guide-measured depth.png --measured-depth-mm 6 --tile-metres 0.5
```

`man material-lab` documents every option.

## Learned geometry

`--learned` needs a Core ML conversion of Microsoft's MoGe-2 model. The download does not include it, because Microsoft licenses the weights under [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/), for non-commercial use only. Everything else works without it; `--learned` alone stops with an error that says the model is missing.

If you have your own copy, `--learned` looks for it at `$MATERIAL_LAB_MODEL`, then as `share/material-lab/MoGe2Normals.mlmodelc` beside `bin`, then where the Material Lab Mac app installs it. `--learned-normals MODEL` names one directly. [Learned guide normals](https://github.com/theisegoria/material-lab-mac/blob/main/docs/LEARNED_NORMALS.md) records the licence and shows how to convert the model.

```sh
material-lab --input wall.jpg --output wall --preset red-brick --learned-normals path/to/MoGe2Normals.mlmodelc
```

## Folder recipes

Put a `material-lab.json` beside the images; `--catalog DIR`, `--watch DIR` and a single `--input` in that folder all use it:

```json
{
  "defaults": {"preset": "painted-sheet-metal", "bent-normal": true,
               "repair-albedo": "auto", "tile-metres": 1, "jobs": 2, "also-export": ["glb"]},
  "rules": [
    {"match": "*riveted*", "preset": "riveted-plate"},
    {"match": "*perforated*", "preset": "perforated-sheet"},
    {"class": "fabric", "preset": "quilted-insulation"},
    {"class": "rubber", "preset": "rubber-flooring"}
  ],
  "exclude": ["*-preview.png"]
}
```

Keys are option names without the leading dashes. An optional sidecar `NAME.json` beside an image gives its `class` (matched by rules), `label`, `id`, `real_size_m`, `preset`, `metalness` and further options in a `material_lab` object; other keys are ignored. Later settings win: defaults, matching rules in order, the sidecar, then the command line. `--folder-recipe FILE` names another recipe and `--no-folder-recipe` ignores them.

## Use it from Claude (MCP)

`material-lab mcp` runs a [Model Context Protocol](https://modelcontextprotocol.io) server on standard input and output.

Claude Code:

```sh
claude mcp add material-lab -- material-lab mcp
```

Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "material-lab": { "command": "/opt/homebrew/bin/material-lab", "args": ["mcp"] }
  }
}
```

Then ask, for example: "Make a tileable material from ~/Pictures/wall.jpg, show me a lit preview, and export it for Unreal."

| Tool | What it does |
| --- | --- |
| `list_presets`, `list_formats` | the 48 material presets and the 11 export formats |
| `derive_material` | a photo (or a hand-made albedo and your own maps) to a `.pbrmaterial` bundle, with every recipe option, 4K/8K `resolution` and a measured `guide_measured` |
| `preview_material` | returns an image: every map on one sheet, or a lit render on a sphere and a 2 × 2 tiling |
| `inspect_material`, `validate_material`, `diff_materials` | recipe, provenance and measures; strict validation; comparison |
| `export_material` | any of the export formats |
| `layer_materials` | one bundle over another through a height, slope, noise or painted mask |
| `make_variant`, `large_tile` | a seeded variant; a 2 × 2 or 4 × 4 non-repeating tile |

The server never overwrites anything: an output path that already exists is refused. By default it reads any image you name and writes only inside the client's workspace folders, your home folder or a temporary folder. To confine it further, start it with `material-lab mcp --root ~/Materials` (repeatable); then every path it reads or writes must be inside those folders.

## Output

A `.pbrmaterial` bundle is a folder of PNG maps and a `manifest.json` recording the recipe, the source and map hashes, the normal convention and how every map was made. `material-lab --validate` checks it. Albedo is sRGB; normals and masks are linear; height is 16-bit.

| `--export` format | Contents |
| --- | --- |
| `glb` | glTF 2.0 binary: a textured 1 m plane with base colour, normal and ORM |
| `usdz` | UsdPreviewSurface material, for Quick Look, AR Quick Look and Reality Composer |
| `materialx` | a MaterialX `standard_surface` `.mtlx` with its textures, for Houdini, Maya, Blender, USD and Omniverse |
| `unreal` | `T_<Name>_BaseColor`, `_Normal` (DirectX), `_ORM`, `_Height` |
| `unity` | URP or Built-in: `<Name>_BaseMap`, `_Normal`, `_MetallicSmoothness` (smoothness in alpha), `_Occlusion`, `_Height` |
| `unity-hdrp` | `<Name>_BaseColor`, `_Normal`, `_MaskMap` (metallic, occlusion, detail, smoothness), `_Height` |
| `godot` | albedo, normal, ORM and height for ORMMaterial3D |
| `blender` | separate base colour, normal, roughness, occlusion, metallic and height maps |
| `substance` | `<Name>_BaseColor`, `_Normal`, `_Roughness`, `_Metallic`, `_AmbientOcclusion`, `_Height` for Substance 3D Painter and Designer |
| `roblox` | SurfaceAppearance `ColorMap`, `NormalMap`, `RoughnessMap`, `MetalnessMap` (at most 1024²) |
| `minecraft-labpbr` | a resource pack with LabPBR 1.3 colour, `_n` and `_s` textures, for Iris or OptiFine shaders |

## Licence

`material-lab` is free to use, including commercially; see [LICENSE](LICENSE). The optional MoGe-2 model is not included; Microsoft licenses its weights under CC BY-NC-SA 4.0, for non-commercial use only, and its code under MIT. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
