# Refabricate

[English](README.md) | [简体中文](README.zh-CN.md)

基于 `wgpu` 与 `WGSL` 的程序化资源库。

## 在线画廊

**[前往交互式画廊浏览全部资产 →](https://rycbartbad.top/Refabricate/)**

以下为 6 个精选代表材质（完整资产目录与 WebGPU 实时 3D 交互预览请见在线画廊）：

<table>
  <tr>
    <td align="center" width="33%">
      <a href="shaders/materials/terrazzo/gray_white.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_gray_white.webp" width="240" alt="水磨石 灰底白石" />
      </a><br />
      <b>水磨石 灰底白石</b>
    </td>
    <td align="center" width="33%">
      <a href="shaders/materials/terrazzo/white_color.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/terrazzo_white_color.webp" width="240" alt="水磨石 白底彩石" />
      </a><br />
      <b>水磨石 白底彩石</b>
    </td>
    <td align="center" width="33%">
      <a href="shaders/materials/tile/glazed_wall_tile.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/glazed_wall_tile.webp" width="240" alt="纯色釉面墙砖" />
      </a><br />
      <b>纯色釉面墙砖</b>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <a href="shaders/materials/tile/matte_speckled_strip_tile.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/matte_speckled_strip_tile.webp" width="240" alt="哑光灰麻点条形砖" />
      </a><br />
      <b>哑光灰麻点条形砖</b>
    </td>
    <td align="center" width="33%">
      <a href="shaders/materials/fabric/jersey_cloth.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/jersey_cloth.webp" width="240" alt="佳积布" />
      </a><br />
      <b>佳积布</b>
    </td>
    <td align="center" width="33%">
      <a href="shaders/materials/wood/lacquered_red_handrail.wgsl">
        <img src="https://raw.githubusercontent.com/Rycbartbad/Refabricate/gh-pages/images/lacquered_red_handrail.webp" width="240" alt="红漆实木扶手" />
      </a><br />
      <b>红漆实木扶手</b>
    </td>
  </tr>
</table>

## 目录结构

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

## 快速开始

```powershell
# 运行默认材质球 (shaders/scenes/preview.wgsl)
cargo run

# 运行水磨石地面建模场景
cargo run -- shaders/scenes/terrazzo_floor.wgsl

# 运行通用预览场景
cargo run -- shaders/scenes/preview.wgsl

# 运行指定材质
cargo run -- --material shaders/materials/terrazzo/white_color.wgsl

# 导出长方体预览：尺寸、时间、几何体、纹理密度（后两项默认 sphere 1）
cargo run --bin export_8k -- --material shaders/materials/tile/glazed_wall_tile.wgsl preview/tile.ppm 1024 0 box 1.5
```

## 接入自定义几何体

只有 `scenes/` 下的文件是可直接运行的场景。`scenes/preview.wgsl` 中的 `// #material` 指定默认材质，`--material` 可替换它。自定义网格每条管线引入一个 `materials/` 模块，再接入 [examples/mesh.wgsl](examples/mesh.wgsl) 或自己的着色器。

```wgsl
// #include "materials/terrazzo/white_color.wgsl"

fn sample_surface(p: vec3<f32>, n: vec3<f32>, eye: vec3<f32>, light: vec3<f32>) -> MaterialSurface {
    let input = material_input(p, n, eye - p, light);
    var params = default_material_params();
    params.scale = 1.5;
    return evaluate_material(input, params);
}
```

位置、法线、指向相机和主光的方向均使用物体空间，位置不应归一化。`material_input` 在片元阶段计算位置偏导，须在分支前调用；也可以直接构造 `MaterialInput` 并提供偏导。非均匀缩放下，着色时用逆转置矩阵将返回的法线变换到世界空间，重新正交化切线。

[MaterialParams](shaders/core/material.wgsl) 的默认值为 `scale=1`、`offset=(0,0,0)`、线性 `tint=(1,1,1)`、`roughness_bias=0` 和 `normal_strength=1`。采样坐标为 `p * scale + offset`，增大正数 `scale` 会使纹理更密。返回值包含未打光的线性漫反射色、粗糙度、物体空间法线和切线、遮蔽、各向异性及涂层等数据。色调映射由调用方完成。

三款水磨石直接求值。其余五款需先使用全屏三角形运行 `fs_bake`（位置 0 传入 UV，向上为正），输出三张 `rgba8unorm` 贴图并生成 Mipmap。网格绘制时在组 0 的绑定 1、3、4 依次绑定这三张纹理，绑定 2 使用重复寻址的过滤采样器。可参考 [原生烘焙实现](src/lib.rs)。项目的 `// #include` 需要先由预处理器展开。

## 内置 Uniforms

```wgsl
struct Uniforms {
    resolution: vec2<f32>, // 窗口分辨率 (像素)
    time: f32,             // 运行时间 (秒)
    delta_time: f32,       // 当前帧耗时 (秒)
    mouse: vec4<f32>,      // xy: 光标位置, zw: 累计左键拖动偏移
    frame: u32,            // 帧计数器
    zoom: f32,             // 滚轮缩放系数 (0.45 ~ 3.0)
    geometry: u32,         // 材质预览：0 球体，1 长方体
    material_scale: f32,   // 正数纹理密度，默认 1
    quat: vec4<f32>,       // 单位四元数姿态 (x, y, z, w)
};
```

## 参与贡献

请参阅 [CONTRIBUTING.zh-CN.md](CONTRIBUTING.zh-CN.md)。

## 开源协议

[MITNC-1.0](LICENSE)
