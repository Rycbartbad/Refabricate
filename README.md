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

# Export a box: size, time, geometry and texture density (defaults: sphere 1)
cargo run --bin export_8k -- --material shaders/materials/tile/glazed_wall_tile.wgsl preview/tile.ppm 1024 0 box 1.5
```

## Custom geometry

Only files in `scenes/` are runnable scenes. `// #material` in `scenes/preview.wgsl` selects the default material; `--material` replaces it. For custom meshes, expand one `materials/` module per pipeline and append [examples/mesh.wgsl](examples/mesh.wgsl) or your own shaders. Expand `// #include` before compilation.

Call `material_input(position, normal, eye - position, light_direction)` in uniform fragment control flow to compute gradients. All quantities are in object space; do not normalize positions. Alternatively construct `MaterialInput` with explicit gradients. `evaluate_material(input, default_material_params())` returns linear unlit surface data. Transform normals by the inverse transpose for nonuniform scales, re-orthogonalize tangents and apply lighting and tone mapping separately.

[MaterialParams](shaders/core/material.wgsl) defaults to positive `scale=1`, zero `offset`, white linear `tint`, `roughness_bias=0` and `normal_strength=1`. The mapping is `position * scale + offset`; higher scale increases density.

The three terrazzo modules need no textures. For the other five, first run `fs_bake` with a fullscreen triangle passing upward-positive UV at location 0. Generate mipmaps for its three `rgba8unorm` outputs. Bind those textures at group 0 bindings 1, 3 and 4 respectively, with a filtering repeat sampler at binding 2. See [native baking](src/lib.rs).

## Built-in Uniforms

```wgsl
struct Uniforms {
    resolution: vec2<f32>, // Viewport resolution in pixels
    time: f32,             // Elapsed time in seconds
    delta_time: f32,       // Frame delta time in seconds
    mouse: vec4<f32>,      // xy: cursor position, zw: drag offset
    frame: u32,            // Frame counter
    zoom: f32,             // Camera zoom (0.45 ~ 3.0)
    geometry: u32,         // Material previews: 0 sphere, 1 box
    material_scale: f32,   // Positive texture density (default 1)
    quat: vec4<f32>,       // Unit quaternion orientation (x, y, z, w)
};
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MITNC-1.0](LICENSE)
