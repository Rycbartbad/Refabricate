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
├── core/                         # 公共 WGSL 核心库（noise.wgsl、pbr.wgsl）
├── library/                      # 可独立接入网格的材质模块，与 materials/ 同名
├── materials/                    # 按品类组织的材质预览入口
│   ├── terrazzo/                 # 水磨石与石子水泥骨料
│   ├── tile/                     # 釉面与哑光瓷砖
│   ├── fabric/                   # 针织与织物面料
│   ├── wood/                     # 漆面与实木材质
│   └── metal/                    # 漆面与涂装金属
├── geometry/                     # 程序化几何与建筑构件场景
├── scenes/                       # 统一预览场景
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

# 导出长方体预览：尺寸、时间、几何体、纹理密度（后两项默认 sphere 1）
cargo run --bin export_8k -- shaders/materials/tile/glazed_wall_tile.wgsl preview/tile.ppm 1024 0 box 1.5
```

## 接入自定义几何体

原生预览仍运行 `shaders/materials/` 下的入口。使用自己的网格、相机和光照时，改为引入对应的 `shaders/library/` 模块。每个 WGSL 模块选择一种材质；多个材质使用不同管线。完整顶点和片元示例见 [examples/mesh.wgsl](examples/mesh.wgsl)。

```wgsl
// #include "library/terrazzo/white_color.wgsl"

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

## 交互与快捷键

- **鼠标左键拖动**：四元数 1:1 跟手旋转（无万向锁）
- **鼠标滚轮**：缩放视角（转速随缩放距离自适应）
- **`G`**：在默认入口和材质预览中切换球体与长方体
- **`+` / `-`**：增加或降低材质纹理密度，`R` 恢复默认密度
- **`1` / `2` / `3`**：仅在水磨石材质和场景中切换灰底白石、白底彩石、白底黑石预设
- **`Space`**：暂停或恢复时间 (`u.time`)
- **`R`**：重置视角、缩放、时间与帧数
- **`F5`**：重新加载当前预设（保存入口文件或其引用的文件也会自动重载）
- **`Esc`**：退出程序

带有 `// @static-preview` 的入口仅在交互、窗口变化或文件更新时重绘。制作时间动画时请移除此标记。支持预设的场景通过 `override PRESET: i32 = 0;` 声明默认值。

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
    material_scale: f32,   // 纹理密度，旧宿主填 0 时按 1 处理
    quat: vec4<f32>,       // 单位四元数姿态 (x, y, z, w)
};
```

## 参与贡献

请参阅 [CONTRIBUTING.zh-CN.md](CONTRIBUTING.zh-CN.md)。

## 开源协议

[MITNC-1.0](LICENSE)
