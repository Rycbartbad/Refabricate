# Refabricate

[English](README.md) | [简体中文](README.zh-CN.md)

Procedural asset library built with `wgpu` and `WGSL`.

## Gallery

**[Browse all assets in the Live Interactive Gallery →](https://rycbartbad.top/Refabricate/)**

Featured selection (full catalog & real-time WebGPU 3D preview available in the live gallery):

<table>
  <tr>
    <td align="center" width="33%">
      <a href="shaders/materials/terrazzo/gray_white.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_gray_white.webp" width="240" alt="Terrazzo Gray White" />
      </a><br />
      <b>Terrazzo Gray White</b>
    </td>
    <td align="center" width="33%">
      <a href="shaders/materials/terrazzo/white_color.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_white_color.webp" width="240" alt="Terrazzo White Color" />
      </a><br />
      <b>Terrazzo White Color</b>
    </td>
    <td align="center" width="33%">
      <a href="shaders/materials/tile/glazed_wall_tile.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/glazed_wall_tile.webp" width="240" alt="Glazed Wall Tile" />
      </a><br />
      <b>Glazed Wall Tile</b>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <a href="shaders/materials/tile/matte_speckled_strip_tile.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/matte_speckled_strip_tile.webp" width="240" alt="Matte Speckled Strip Tile" />
      </a><br />
      <b>Matte Speckled Strip Tile</b>
    </td>
    <td align="center" width="33%">
      <a href="shaders/materials/fabric/jersey_cloth.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/jersey_cloth.webp" width="240" alt="Jersey Cloth" />
      </a><br />
      <b>Jersey Cloth</b>
    </td>
    <td align="center" width="33%">
      <a href="shaders/materials/wood/lacquered_red_handrail.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/lacquered_red_handrail.webp" width="240" alt="Lacquered Red Handrail" />
      </a><br />
      <b>Lacquered Red Handrail</b>
    </td>
  </tr>
</table>

## Structure

```text
shaders/
├── core/
│   ├── noise.wgsl
│   ├── pbr.wgsl
│   ├── triplanar.wgsl
│   ├── material.wgsl
│   ├── transforms.wgsl
│   └── bake.wgsl
├── lighting/
│   └── studio.wgsl
├── materials/
│   ├── fabric/
│   ├── metal/
│   ├── wood/
│   ├── tile/
│   └── terrazzo/
├── geometry/
│   ├── sphere.wgsl
│   ├── box.wgsl
│   └── floor.wgsl
└── scenes/
    ├── preview.wgsl
    └── terrazzo_floor.wgsl
```

## Quick Start

```powershell
# Run default material sphere (shaders/scenes/preview.wgsl)
cargo run

# Run terrazzo floor scene
cargo run -- shaders/scenes/terrazzo_floor.wgsl

# Run unified preview scene
cargo run -- shaders/scenes/preview.wgsl

# Run a specific material
cargo run -- --material shaders/materials/terrazzo/white_color.wgsl

# Export a box: resolution, time, geometry, density and lighting
cargo run --bin export_8k -- --material shaders/materials/tile/glazed_wall_tile.wgsl preview/tile.ppm 1024 0 box 1 neutral
```

## Metric dimensions and validation

Use meters for object positions and `offset`, and meters per pixel for `dx` and `dy`. Apply model scale before sampling and express directions in the resulting frame. Multiply millimeter positions by `0.001`. The dimensionless density `scale` defaults to `1`; `2` halves the pitch. The sphere diameter and cube edge length are both 600 mm. Camera zoom does not change these dimensions.

These are design targets, not measurements from physical samples:

| Material | Nominal dimensions |
| --- | --- |
| Glazed / matte tile | Pitch including grout 300 × 150 / 240 × 60 mm, joint width 3 / 7 mm |
| Jersey | 1 mm stitch pitch, 96 mm bake repeat |
| Lacquered wood / black paint | 300 / 150 mm bake repeat, not coating thickness |
| All terrazzo presets | Preview and floor sample the same [3D presets](shaders/materials/terrazzo/_presets.wgsl) with [aggregate cell pitches](shaders/materials/terrazzo/_scale.wgsl) of about 3.9–10 mm, not cut chip diameters |

`studio` retains the material-specific display lighting. `neutral` and `raking` share a white light, intensity and shading model; only incidence changes. Cycle rigs with `L` in the viewer. Run `cargo test --bin export_8k metric_previews -- --ignored --nocapture` on a GPU to compare surface channels across three lights on both shapes and check surface positions and grout pitch. Set `MATERIAL_PREVIEW_DIR` to keep the comparison renders.

## Custom geometry

Only files in `scenes/` are runnable scenes. `// #material` in `scenes/preview.wgsl` selects the default material; `--material` replaces it. For custom meshes, expand one `materials/` module per pipeline and append [examples/mesh.wgsl](examples/mesh.wgsl) or your own shaders. Expand `// #include` before compilation.

Call `material_input(position, normal, eye - position, light_direction)` in uniform fragment control flow to compute gradients. All quantities are in object space; do not normalize positions. Alternatively construct `MaterialInput` with explicit gradients. `evaluate_material(input, default_material_params())` returns linear unlit surface data. Transform normals by the inverse transpose for nonuniform scales, re-orthogonalize tangents and apply lighting and tone mapping separately.

[MaterialParams](shaders/core/material.wgsl) defaults to positive `scale=1`, zero `offset`, white linear `tint`, `roughness_bias=0` and `normal_strength=1`. The mapping is `position * scale + offset`; higher scale increases density.

All eight previews run `fs_bake` with a fullscreen triangle passing upward-positive UV at location 0. Generate mipmaps for its three `rgba8unorm` outputs. Bind those textures at group 0 bindings 1, 3 and 4 respectively, with a filtering repeat sampler at binding 2. See [native baking](src/lib.rs).

Terrazzo and hammered black paint bake to padded 3 × 2 surface atlases. Both preview passes use the same `SURFACE_BOX` and `SURFACE_SCALE` overrides. Changing shape or density requires a new bake; camera, rigid rotation and lighting changes reuse the atlas. Scale and offset are bake inputs, not sampling adjustments.

For arbitrary meshes use [terrazzo_mesh.wgsl](examples/terrazzo_mesh.wgsl) or [black_paint_mesh.wgsl](examples/black_paint_mesh.wgsl) for the corresponding material. Supply non-overlapping UVs at location 3. Run `vs_uv`/`fs_uv` without culling, dilate chart borders into padding before generating mipmaps, then draw with `vs_mesh`/`fs_mesh`. Re-bake when object-space positions, normals or UVs change.

## Built-in Uniforms

```wgsl
struct Uniforms {
    resolution: vec2<f32>, // Viewport resolution in pixels
    time: f32,             // Elapsed time in seconds
    delta_time: f32,       // Frame delta time in seconds
    mouse: vec4<f32>,      // xy: cursor position, zw: drag offset
    frame: u32,            // Frame counter
    zoom: f32,             // Camera zoom (0.45 ~ 3.0)
    preview_flags: u32,    // Bit 0: box; 8–15: lighting; 16–23: inspection channel
    material_scale: f32,   // Positive texture density (default 1)
    quat: vec4<f32>,       // Unit quaternion orientation (x, y, z, w)
};
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MITNC-1.0](LICENSE)
