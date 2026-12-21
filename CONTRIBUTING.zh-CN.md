# 参与贡献 Refabricate

[English](CONTRIBUTING.md) | [简体中文](CONTRIBUTING.zh-CN.md)

感谢为 Refabricate 贡献资产与改进。

## 贡献原则

- 从真实物理与制造工艺出发设计材质与资产，避免无意义的噪声堆叠。
- 优先复用 `shaders/core/`（`noise.wgsl`、`pbr.wgsl`）中的公共函数，避免重复定义。
- 磨损、脏污、水渍、稀疏微尘等非周期宏观效果放在 `fs_main` 的世界空间或 3D 物体空间（`Nrot`）中计算，不要烘焙进重复平铺贴图。
- 严格遵守 W3C WGSL 规范，确保同时兼容原生 `wgpu`（Naga）与浏览器 WebGPU（Dawn/Tint）：位运算与算术/移位混写时必须显式加括号（如 `(a * b) ^ (c * d)`），`smoothstep(low, high, x)` 必须保证 `low < high`，`dpdx`/`dpdy` 等偏导数必须在 uniform control flow 中计算。

## 目录与命名

- 材质：`shaders/materials/<category>/<snake_case>.wgsl`
- 几何：`shaders/geometry/<snake_case>.wgsl`
- 场景：`shaders/scenes/<snake_case>.wgsl`
- 统一使用英文小写 `snake_case` 文件名。
- 通过 `// #include "core/noise.wgsl"` 与 `// #include "core/pbr.wgsl"` 引入公共库。

## 预览与对比图

- 不要将 `preview/` 下的大图提交到 `main` 分支（已在 `.gitignore` 中排除）。
- 新增或大幅调整材质时，使用 GPU 导出工具渲染统一的 `2048x2048` 单材质球预览图（`cargo run --bin export_8k -- <shader_path> <output.ppm> 2048 0.0`，支持传入任意分辨率如 `2048` / `4096` / `8192`）。
- 提交 PR 时，请在描述中附带 **一张真实参考图片与一张渲染预览图片** 进行并排对比，方便审核。

## Pull Request 检查清单

- [ ] 本地运行 `cargo run -- <shader_path>` 渲染正常，无 WGSL 编译报错。
- [ ] 通过严格浏览器 WebGPU（Tint）校验（`python scripts/validate_webgpu.py`，CI 也会强制检查）。
- [ ] 四元数旋转与缩放下法线、高光与阴影方向一致。
- [ ] 无明显接缝、量化色带或掠射角摩尔纹。
- [ ] PR 中已附上 **一张真实参考图片 + 一张渲染预览图片** 作为对比。
- [ ] 新增资产时已同步更新 `README.md` 与 `README.zh-CN.md`。
- [ ] 提交信息使用约定式前缀（如 `feat(tile): ...`、`fix: ...`、`docs: ...`）。
