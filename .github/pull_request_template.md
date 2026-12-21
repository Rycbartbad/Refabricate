## Summary / 变更说明

<!-- Briefly describe what this PR adds or changes. -->

## Visual Comparison / 真实图与渲染图对比

| Real Reference / 真实参考图 | Rendered Preview / 渲染预览图 |
| :---: | :---: |
| <!-- Paste reference photo here --> | <!-- Paste rendered preview here --> |

## Checklist / 检查清单

- [ ] Renders cleanly with `cargo run -- <shader_path>` and zero WGSL errors
- [ ] Passes strict Chromium WebGPU (Tint) validation (`python scripts/validate_webgpu.py`)
- [ ] Normals, highlights, and shadows stay aligned under quaternion rotation
- [ ] No obvious seams, banding, or grazing-angle moire
- [ ] Includes **1 real reference photo + 1 rendered preview image** above
- [ ] No files added under `preview/` on `main`
- [ ] Updated `README.md` and `README.zh-CN.md` if adding a new asset
