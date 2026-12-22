# Contributing to Refabricate

[English](CONTRIBUTING.md) | [简体中文](CONTRIBUTING.zh-CN.md)

Thanks for contributing to Refabricate.

## Principles

- Model assets from real-world manufacturing processes and physics rather than stacking arbitrary noise.
- Reuse shared helpers in `shaders/core/` (`noise.wgsl`, `pbr.wgsl`) instead of duplicating functions.
- Implement `evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface` in `shaders/materials/<category>/<name>.wgsl`. Sample non-periodic wear, grime and dust with object-space positions, not normals. Declare `MATERIAL_MODEL` using a `MODEL_*` constant from `core/material.wgsl`. Lighting belongs in `lighting/studio.wgsl`, camera and tone mapping in `scenes/preview.wgsl`. Prefix private helpers with `_` to exclude them from the gallery.
- Follow strict W3C WGSL rules so shaders compile cleanly on both native `wgpu` (Naga) and browser WebGPU (Dawn/Tint): explicitly parenthesize bitwise expressions mixed with arithmetic or shifts (`(a * b) ^ (c * d)`), ensure `smoothstep(low, high, x)` always has `low < high`, and compute derivatives (`dpdx`/`dpdy`) in uniform control flow.

## Directory Layout and Naming

- Materials: `shaders/materials/<category>/<snake_case>.wgsl`
- Geometry: `shaders/geometry/<snake_case>.wgsl`
- Scenes: `shaders/scenes/<snake_case>.wgsl`
- Use lowercase English `snake_case` filenames.
- Include shared modules with `// #include "core/noise.wgsl"` and `// #include "core/pbr.wgsl"`.

## Preview and Comparison

- Do not commit large images under `preview/` to `main` (ignored by `.gitignore`).
- For every new or visually updated material, render a unified single-sphere `2048x2048` preview using the GPU exporter (`cargo run --bin export_8k -- --material <material_path> <output.ppm> 2048 0.0`).
- In your Pull Request description, provide **one real-world reference photo and one rendered preview image** side by side for visual review.

## Pull Request Checklist

- [ ] Renders cleanly with `cargo run -- --material <material_path>` and zero WGSL validation errors.
- [ ] Passes strict Chromium WebGPU (Tint) validation (`python scripts/validate_webgpu.py`, also enforced in CI).
- [ ] Normals, lighting, and shadows rotate consistently under quaternion orbit.
- [ ] No obvious seams, quantization banding, or grazing-angle moire.
- [ ] Includes **one real reference photo + one rendered preview image** in the PR.
- [ ] Conventional commit prefix (`feat(tile): ...`, `fix: ...`, `docs: ...`).
