# Refabricate

[English](README.md) | [简体中文](README.zh-CN.md)

基于 `wgpu` 与 `WGSL` 的程序化资源库。

## 在线画廊

**[浏览交互式材质画廊](https://rycbartbad.top/Refabricate/)**

| 水磨石 灰底白石 | 水磨石 白底彩石 | 水磨石 白底黑石 |
| :---: | :---: | :---: |
| [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_gray_white.webp" width="240" alt="水磨石 灰底白石" />](shaders/materials/terrazzo/gray_white.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_white_color.webp" width="240" alt="水磨石 白底彩石" />](shaders/materials/terrazzo/white_color.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_white_black.webp" width="240" alt="水磨石 白底黑石" />](shaders/materials/terrazzo/white_black.wgsl) |

| 纯色釉面墙砖 | 哑光灰麻点条形砖 | 佳积布 |
| :---: | :---: | :---: |
| [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/glazed_wall_tile.webp" width="240" alt="纯色釉面墙砖" />](shaders/materials/tile/glazed_wall_tile.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/matte_speckled_strip_tile.webp" width="240" alt="哑光灰麻点条形砖" />](shaders/materials/tile/matte_speckled_strip_tile.wgsl) | [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/jersey_cloth.webp" width="240" alt="佳积布" />](shaders/materials/fabric/jersey_cloth.wgsl) |

| 红漆实木扶手 | | |
| :---: | :---: | :---: |
| [<img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/lacquered_red_handrail.webp" width="240" alt="红漆实木扶手" />](shaders/materials/wood/lacquered_red_handrail.wgsl) | | |

## 目录结构

```text
shaders/
├── core/                         # 公共 WGSL 核心库
│   ├── noise.wgsl                # 2D/3D 哈希、连续与周期无缝噪声、FBM
│   └── pbr.wgsl                  # 各向异性 GGX、影棚环境、ACES、四元数旋转
├── materials/                    # 程序化材质库
│   ├── terrazzo/
│   │   ├── gray_white.wgsl       # 灰底白石水磨石
│   │   ├── white_color.wgsl      # 白底彩石水磨石
│   │   └── white_black.wgsl      # 白底黑石水磨石
│   ├── fabric/
│   │   └── jersey_cloth.wgsl     # 佳积布（连续纬编线圈场、微尘与磨损）
│   ├── tile/
│   │   ├── glazed_wall_tile.wgsl           # 纯色釉面墙砖
│   │   └── matte_speckled_strip_tile.wgsl  # 哑光灰麻点条形砖（1:4）
│   └── wood/
│       └── lacquered_red_handrail.wgsl     # 深枣红厚涂木器漆实木扶手
├── geometry/                     # 程序化几何与建筑构件
│   └── terrazzo_floor.wgsl       # 水磨石分格地面与黄铜分隔条
├── scenes/                       # 通用预览场景
│   └── preview_scene.wgsl        # 统一单材质球 MRT 预览场景
└── main.wgsl                     # 默认入口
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

- **鼠标左键拖动**：四元数 1:1 跟手旋转（无万向锁）
- **鼠标滚轮**：缩放视角（转速随缩放距离自适应）
- **`1` / `2` / `3`**：实时切换灰底白石、白底彩石、白底黑石预设
- **`Space`**：暂停或恢复时间 (`u.time`)
- **`R`**：重置视角、缩放、时间与帧数
- **`F5`**：手动强制重载 shader（保存文件及修改 `shaders/core/` 会自动热重载）
- **`Esc`**：退出程序

## 内置 Uniforms

```wgsl
struct Uniforms {
    resolution: vec2<f32>, // 窗口分辨率 (像素)
    time: f32,             // 运行时间 (秒)
    delta_time: f32,       // 当前帧耗时 (秒)
    mouse: vec4<f32>,      // xy: 光标位置, zw: 累计左键拖动偏移
    frame: u32,            // 帧计数器
    zoom: f32,             // 滚轮缩放系数 (0.45 ~ 3.0)
    quat: vec4<f32>,       // 单位四元数姿态 (x, y, z, w)
};
```

## 参与贡献

请参阅 [CONTRIBUTING.zh-CN.md](CONTRIBUTING.zh-CN.md)。

## 开源协议

[MITNC-1.0](LICENSE)
