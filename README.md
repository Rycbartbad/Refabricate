# Refabricate

[English](README.md) | [简体中文](README.zh-CN.md)

Procedural asset library built with `wgpu` and `WGSL`.

## Gallery

**[Live Interactive Gallery](https://rycbartbad.top/Refabricate/)**

| Terrazzo Gray White | Terrazzo White Color | Terrazzo White Black |
| :---: | :---: | :---: |
| [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_gray_white.webp" width="240" alt="Terrazzo Gray White" />](shaders/materials/terrazzo/gray_white.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_white_color.webp" width="240" alt="Terrazzo White Color" />](shaders/materials/terrazzo/white_color.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_white_black.webp" width="240" alt="Terrazzo White Black" />](shaders/materials/terrazzo/white_black.wgsl) |

| Glazed Wall Tile | Matte Speckled Strip Tile | Jersey Cloth |
| :---: | :---: | :---: |
| [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/glazed_wall_tile.webp" width="240" alt="Glazed Wall Tile" />](shaders/materials/tile/glazed_wall_tile.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/matte_speckled_strip_tile.webp" width="240" alt="Matte Speckled Strip Tile" />](shaders/materials/tile/matte_speckled_strip_tile.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/jersey_cloth.webp" width="240" alt="Jersey Cloth" />](shaders/materials/fabric/jersey_cloth.wgsl) |

| Lacquered Red Handrail | | |
| :---: | :---: | :---: |
| [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/lacquered_red_handrail.webp" width="240" alt="Lacquered Red Handrail" />](shaders/materials/wood/lacquered_red_handrail.wgsl) | | |

## Structure

```text
shaders/
├── core/                         # Shared WGSL core library
│   ├── noise.wgsl                # 2D/3D hashes, continuous & tileable noise, FBM
│   └── pbr.wgsl                  # Anisotropic GGX, studio env, ACES, quaternions
├── materials/                    # Procedural materials
│   ├── terrazzo/
│   │   ├── gray_white.wgsl       # Gray base with white aggregate
│   │   ├── white_color.wgsl      # White base with colored aggregate
│   │   └── white_black.wgsl      # White base with black aggregate
│   ├── fabric/
│   │   └── jersey_cloth.wgsl     # Weft-knit jersey cloth
│   ├── tile/
│   │   ├── glazed_wall_tile.wgsl           # Glazed ceramic wall tile
│   │   └── matte_speckled_strip_tile.wgsl  # 1:4 unglazed speckled strip tile
│   └── wood/
│       └── lacquered_red_handrail.wgsl     # Red alkyd-lacquered wood handrail
├── geometry/                     # Procedural geometry
│   └── terrazzo_floor.wgsl       # Terrazzo floor bays with brass strips
├── scenes/                       # Preview scenes
│   └── preview_scene.wgsl        # Unified single-sphere MRT preview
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
- **`1` / `2` / `3`**: Switch terrazzo presets (gray-white / white-color / white-black)
- **`Space`**: Pause or resume `u.time`
- **`R`**: Reset view, zoom, time, and frame counter
- **`F5`**: Force reload shader (auto-reloads on save, including `shaders/core/`)
- **`Esc`**: Exit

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
