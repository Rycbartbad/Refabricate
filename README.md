# Refabricate

一个基于 `wgpu` + `WGSL` 的轻量级程序化资源库。坚持从**真实物理与制造工艺**出发构筑材质、几何与场景，支持 `// #include` 模块复用、MRT 多通道 PBR 贴图烘焙、保存自动热重载、四元数无万向锁交互与 2K/8K GPU 导出。

## 在线画廊

**[浏览交互式材质画廊 → https://rycbartbad.github.io/Refabricate/](https://rycbartbad.github.io/Refabricate/)**

> 预览图（WebP，共约 556 KB）独立托管在 `gh-pages` 分支，保证 `git clone` 仓库本身足够轻量。

| 水磨石 · 灰底白石 | 水磨石 · 白底彩石 | 水磨石 · 白底黑石 |
| :---: | :---: | :---: |
| [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_gray_white.webp" width="240" alt="Terrazzo Gray White" />](shaders/materials/terrazzo/gray_white.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_white_color.webp" width="240" alt="Terrazzo White Color" />](shaders/materials/terrazzo/white_color.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_white_black.webp" width="240" alt="Terrazzo White Black" />](shaders/materials/terrazzo/white_black.wgsl) |

| 纯色釉面墙砖 | 哑光灰麻点条形砖 | 佳积布 |
| :---: | :---: | :---: |
| [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/glazed_wall_tile.webp" width="240" alt="Glazed Wall Tile" />](shaders/materials/tile/glazed_wall_tile.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/matte_speckled_strip_tile.webp" width="240" alt="Matte Speckled Strip Tile" />](shaders/materials/tile/matte_speckled_strip_tile.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/jersey_cloth.webp" width="240" alt="Jersey Cloth" />](shaders/materials/fabric/jersey_cloth.wgsl) |

## 目录结构

```text
shaders/
├── core/                         # 公共 WGSL 核心库
│   ├── noise.wgsl                # 2D/3D Hash、连续/周期无缝噪声、FBM
│   └── pbr.wgsl                  # 各向异性 GGX、影棚环境、ACES、四元数旋转
├── materials/                    # 程序化材质库（真 3D 体积与工艺模拟材质）
│   ├── terrazzo/
│   │   ├── gray_white.wgsl       # 灰底白石水磨石
│   │   ├── white_color.wgsl      # 白底彩石水磨石
│   │   └── white_black.wgsl      # 白底黑石水磨石
│   ├── fabric/
│   │   └── jersey_cloth.wgsl     # 佳积布（连续纬编线圈场、微尘与磨损）
│   └── tile/
│       ├── glazed_wall_tile.wgsl           # 纯色釉面墙砖（窑变波浪、细白水泥缝、轻微使用痕迹）
│       └── matte_speckled_strip_tile.wgsl  # 哑光灰色通体麻点条形砖（1:4、铁矿麻点、灰水泥勾缝）
├── geometry/                     # 程序化几何 / 建筑构件
│   └── terrazzo_floor.wgsl       # 水磨石分格地面 + 黄铜分隔条 + 世界空间多尺度脏污
├── scenes/                       # 通用预览与展示场景
│   └── preview_scene.wgsl        # 统一单材质球 MRT PBR 预览场景（2048×2048 + 12 级 Mipmap）
└── main.wgsl                     # 默认入口（灰底白石水磨石）
```

## 快速开始

```powershell
# 运行默认材质球 (shaders/main.wgsl)
cargo run

# 运行水磨石地面建模场景
cargo run -- shaders/geometry/terrazzo_floor.wgsl

# 运行通用预览场景
cargo run -- shaders/scenes/preview_scene.wgsl

# 运行指定材质
cargo run -- shaders/materials/terrazzo/white_color.wgsl
```

## 交互与快捷键

- **鼠标左键拖动**：四元数 1:1 跟手旋转材质球 / 环绕场景相机（无万向锁）
- **鼠标滚轮**：缩放视角（转速随缩放距离自适应）
- **`1` / `2` / `3`**：实时切换灰底白石 / 白底彩石 / 白底黑石预设（场景模式自动重新烘焙 3 张 PBR 贴图）
- **`Space`**：暂停 / 恢复时间 (`u.time`)
- **`R`**：重置视角、缩放、时间与帧数
- **`F5`**：手动强制重载 shader（保存文件及修改 `shaders/core/` 均会自动热重载）
- **`Esc`**：退出程序

## 内置 Uniforms

```wgsl
struct Uniforms {
    resolution: vec2<f32>, // 窗口分辨率 (像素)
    time: f32,             // 运行时间 (秒)
    delta_time: f32,       // 当前帧耗时 (秒)
    mouse: vec4<f32>,      // xy: 当前光标位置, zw: 累计左键拖动偏移
    frame: u32,            // 帧计数器
    zoom: f32,             // 滚轮缩放系数 (0.45 ~ 3.0)
    quat: vec4<f32>,       // 材质球单位四元数姿态 (x, y, z, w)
};
```
