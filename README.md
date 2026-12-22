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
├── core/                         # Shared WGSL core library (noise.wgsl, pbr.wgsl)
├── materials/                    # Procedural materials by category
│   ├── terrazzo/                 # Terrazzo stone & cement aggregates
│   ├── tile/                     # Ceramic & unglazed tiles
│   ├── fabric/                   # Knit & woven textiles
│   ├── wood/                     # Lacquered & finished wood
│   └── metal/                    # Painted & coated metals
├── geometry/                     # Procedural geometry scenes
├── scenes/                       # Unified preview scenes
└── main.wgsl                     # Default entry shader
```

## Quick Start

```powershell
# Run default material sphere (shaders/main.wgsl)
cargo run

# Run terrazzo floor scene
cargo run -- shaders/geometry/terrazzo_floor.wgsl

# Run unified preview scene
cargo run -- shaders/scenes/preview_scene.wgsl

# Run a specific material
cargo run -- shaders/materials/terrazzo/white_color.wgsl
```

## Controls

- **Left drag**: 1:1 quaternion orbit rotation (no gimbal lock)
- **Scroll wheel**: Zoom camera with distance-adaptive rotation speed
- **`1` / `2` / `3`**: Switch presets in terrazzo materials and scenes only (gray-white / white-color / white-black)
- **`Space`**: Pause or resume `u.time`
- **`R`**: Reset view, zoom, time, and frame counter
- **`F5`**: Reload the active preset (saving the entry file or any included file also triggers a reload)
- **`Esc`**: Exit

Entries marked `// @static-preview` redraw on input, window changes and file updates. Remove the marker for time-based animation. Scenes with selectable presets declare their default with `override PRESET: i32 = 0;`.

## Built-in Uniforms

```wgsl
struct Uniforms {
    resolution: vec2<f32>, // Viewport resolution in pixels
    time: f32,             // Elapsed time in seconds
    delta_time: f32,       // Frame delta time in seconds
    mouse: vec4<f32>,      // xy: cursor position, zw: drag offset
    frame: u32,            // Frame counter
    zoom: f32,             // Camera zoom (0.45 ~ 3.0)
    quat: vec4<f32>,       // Unit quaternion orientation (x, y, z, w)
};
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MITNC-1.0](LICENSE)
