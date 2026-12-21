# Refabricate

A lightweight procedural asset library built with `wgpu` and `WGSL`, crafted from real-world manufacturing processes and physics. Features `// #include` module reuse, multi-target PBR baking, live hot-reload, quaternion orbit controls (no gimbal lock), and 2K/8K GPU export.

一个基于 `wgpu` 与 `WGSL` 的轻量级程序化资源库，从**真实物理与制造工艺**出发构筑材质、几何与场景，支持 `// #include` 模块复用、MRT 多通道 PBR 贴图烘焙、保存自动热重载、四元数无万向锁交互与 2K/8K GPU 导出。

## Gallery / 在线画廊

**[Live Interactive Gallery / 浏览交互式材质画廊](http://rycbartbad.top/Refabricate/)**

| Terrazzo Gray White / 水磨石 灰底白石 | Terrazzo White Color / 水磨石 白底彩石 | Terrazzo White Black / 水磨石 白底黑石 |
| :---: | :---: | :---: |
| [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_gray_white.webp" width="240" alt="Terrazzo Gray White" />](shaders/materials/terrazzo/gray_white.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_white_color.webp" width="240" alt="Terrazzo White Color" />](shaders/materials/terrazzo/white_color.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_white_black.webp" width="240" alt="Terrazzo White Black" />](shaders/materials/terrazzo/white_black.wgsl) |

| Glazed Wall Tile / 纯色釉面墙砖 | Matte Speckled Strip Tile / 哑光灰麻点条形砖 | Jersey Cloth / 佳积布 |
| :---: | :---: | :---: |
| [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/glazed_wall_tile.webp" width="240" alt="Glazed Wall Tile" />](shaders/materials/tile/glazed_wall_tile.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/matte_speckled_strip_tile.webp" width="240" alt="Matte Speckled Strip Tile" />](shaders/materials/tile/matte_speckled_strip_tile.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/jersey_cloth.webp" width="240" alt="Jersey Cloth" />](shaders/materials/fabric/jersey_cloth.wgsl) |

## Structure / 目录结构

```text
shaders/
├── core/                         # Shared WGSL core library / 公共 WGSL 核心库
│   ├── noise.wgsl                # 2D/3D hashes, continuous & tileable noise, FBM / 哈希、噪声与 FBM
│   └── pbr.wgsl                  # Anisotropic GGX, studio env, ACES, quaternions / 光照、色调映射与四元数
├── materials/                    # Procedural materials / 程序化材质库
│   ├── terrazzo/
│   │   ├── gray_white.wgsl       # Gray base with white aggregate / 灰底白石水磨石
│   │   ├── white_color.wgsl      # White base with colored aggregate / 白底彩石水磨石
│   │   └── white_black.wgsl      # White base with black aggregate / 白底黑石水磨石
│   ├── fabric/
│   │   └── jersey_cloth.wgsl     # Weft-knit jersey cloth / 佳积布（连续纬编线圈场、微尘与磨损）
│   └── tile/
│       ├── glazed_wall_tile.wgsl           # Glazed ceramic wall tile / 纯色釉面墙砖
│       └── matte_speckled_strip_tile.wgsl  # 1:4 unglazed speckled strip tile / 哑光灰麻点条形砖
├── geometry/                     # Procedural geometry / 程序化几何与建筑构件
│   └── terrazzo_floor.wgsl       # Terrazzo floor bays with brass strips / 水磨石分格地面与黄铜分隔条
├── scenes/                       # Preview scenes / 通用预览场景
│   └── preview_scene.wgsl        # Unified single-sphere MRT preview / 统一单材质球 MRT 预览场景
└── main.wgsl                     # Default entry shader / 默认入口
```

## Quick Start / 快速开始

```powershell
# Run default material sphere / 运行默认材质球 (shaders/main.wgsl)
cargo run

# Run terrazzo floor scene / 运行水磨石地面建模场景
cargo run -- shaders/geometry/terrazzo_floor.wgsl

# Run unified preview scene / 运行通用预览场景
cargo run -- shaders/scenes/preview_scene.wgsl

# Run a specific material / 运行指定材质
cargo run -- shaders/materials/terrazzo/white_color.wgsl
```

## Controls / 交互与快捷键

- **Left drag / 鼠标左键拖动**: 1:1 quaternion orbit rotation (no gimbal lock) / 四元数 1:1 跟手旋转（无万向锁）
- **Scroll wheel / 鼠标滚轮**: Zoom camera with distance-adaptive rotation speed / 缩放视角（转速随缩放距离自适应）
- **`1` / `2` / `3`**: Switch terrazzo presets (gray-white / white-color / white-black) / 实时切换灰底白石、白底彩石、白底黑石预设
- **`Space`**: Pause or resume `u.time` / 暂停或恢复时间
- **`R`**: Reset view, zoom, time, and frame counter / 重置视角、缩放、时间与帧数
- **`F5`**: Force reload shader (auto-reloads on save, including `shaders/core/`) / 手动强制重载（保存文件及修改核心库会自动热重载）
- **`Esc`**: Exit / 退出程序

## Built-in Uniforms / 内置 Uniforms

```wgsl
struct Uniforms {
    resolution: vec2<f32>, // Viewport resolution in pixels / 窗口分辨率 (像素)
    time: f32,             // Elapsed time in seconds / 运行时间 (秒)
    delta_time: f32,       // Frame delta time in seconds / 当前帧耗时 (秒)
    mouse: vec4<f32>,      // xy: cursor position, zw: drag offset / xy: 光标位置, zw: 累计左键拖动偏移
    frame: u32,            // Frame counter / 帧计数器
    zoom: f32,             // Camera zoom (0.45 ~ 3.0) / 滚轮缩放系数
    quat: vec4<f32>,       // Unit quaternion orientation (x, y, z, w) / 单位四元数姿态
};
```

## License / 开源协议

[MIT](LICENSE)
