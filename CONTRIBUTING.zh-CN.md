# 参与贡献 Refabricate

[English](CONTRIBUTING.md) | [简体中文](CONTRIBUTING.zh-CN.md)

感谢为 Refabricate 贡献资产与改进。

## 贡献原则

- 从真实物理与制造工艺出发设计材质与资产，避免无意义的噪声堆叠。
- 优先复用 `shaders/core/`（`noise.wgsl`、`pbr.wgsl`）中的公共函数，避免重复定义。
- 在 `shaders/materials/<category>/<name>.wgsl` 实现 `evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface`。非周期磨损、脏污和浮尘使用物体空间位置，不能用法线替代位置。用 `core/material.wgsl` 的 `MODEL_*` 常量声明 `MATERIAL_MODEL`。灯光放在 `lighting/studio.wgsl`，相机和色调映射由 `scenes/preview.wgsl` 处理。内部辅助文件以 `_` 开头，不列入画廊。
- 严格遵守 W3C WGSL 规范，确保同时兼容原生 `wgpu`（Naga）与浏览器 WebGPU（Dawn/Tint）：位运算与算术/移位混写时必须显式加括号（如 `(a * b) ^ (c * d)`），`smoothstep(low, high, x)` 必须保证 `low < high`，`dpdx`/`dpdy` 等偏导数必须在 uniform control flow 中计算。

## 目录与命名

- 材质：`shaders/materials/<category>/<snake_case>.wgsl`
- 几何：`shaders/geometry/<snake_case>.wgsl`
- 场景：`shaders/scenes/<snake_case>.wgsl`
- 统一使用英文小写 `snake_case` 文件名。
- 通过 `// #include "core/noise.wgsl"` 与 `// #include "core/pbr.wgsl"` 引入公共库。

## 预览与对比图

- 不要将 `preview/` 下的大图提交到 `main` 分支（已在 `.gitignore` 中排除）。
- 新增或大幅调整材质时，使用 GPU 导出工具渲染统一的 `2048x2048` 单材质球预览图（`cargo run --bin export_8k -- --material <material_path> <output.ppm> 2048 0.0`，支持传入任意分辨率如 `2048` / `4096` / `8192`）。
- 提交 PR 时，请在描述中附带 **一张真实参考图片与一张渲染预览图片** 进行并排对比，方便审核。

## Pull Request 检查清单

- [ ] 本地运行 `cargo run -- --material <material_path>` 渲染正常，无 WGSL 编译报错。
- [ ] 通过严格浏览器 WebGPU（Tint）校验（`python scripts/validate_webgpu.py`，CI 也会强制检查）。
- [ ] 四元数旋转与缩放下法线、高光与阴影方向一致。
- [ ] 无明显接缝、量化色带或掠射角摩尔纹。
- [ ] PR 中已附上 **一张真实参考图片 + 一张渲染预览图片** 作为对比。
- [ ] 提交信息使用约定式前缀（如 `feat(tile): ...`、`fix: ...`、`docs: ...`）。
