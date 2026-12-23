// #include "_surface.wgsl"
// #include "geometry/_preview_sizes.wgsl"

override SURFACE_BOX: bool = false;
override SURFACE_SCALE: f32 = 1.0;
const MATERIAL_MODEL = MODEL_STONE;

// Three axis columns, two sign rows. Extend the sphere into the gutters;
// replicate the boundary on flat faces so filtering cannot cross atlas islands.
const GRID = vec2f(3, 2);
// Each 2240-square cell reserves 96 texels on each edge for filtering.
// @bake-size 6720x4480
const SPAN = 2048.0 / 2240.0;

fn bake_gradient(v: vec3f, n: vec3f, cube_length: f32) -> vec3f {
    return select((v - n * dot(n, v)) * SPHERE_RADIUS_M / cube_length,
        v * BOX_HALF_SIZE_M, SURFACE_BOX);
}

fn bake_atlas(uv: vec2f, cfg: Terrazzo3DConfig) -> BakeOutput {
    let cell = vec2f(uv.x, 1.0 - uv.y) * GRID;
    let axis = min(u32(cell.x), 2u);
    let side = select(-1.0, 1.0, cell.y >= 1.0);
    let xy = (fract(cell) * 2.0 - 1.0) / SPAN;
    let basis = select(vec3f(0), vec3f(1), vec3u(0, 1, 2) == vec3u(axis));
    let face = basis * side;
    let cube = face + basis.zxy * xy.x + basis.yzx * xy.y;
    let n = select(normalize(cube), face, SURFACE_BOX);
    let p = select(n * SPHERE_RADIUS_M, clamp(cube, vec3f(-1), vec3f(1)) * BOX_HALF_SIZE_M, SURFACE_BOX);
    // Differentiate within a face, not across atlas discontinuities.
    let step = 2.0 * fwidth(uv) * GRID / SPAN;
    let cube_length = length(cube);
    let dx = bake_gradient(basis.zxy * step.x, n, cube_length);
    let dy = bake_gradient(basis.yzx * step.y, n, cube_length);
    return bake_stone(MaterialInput(p, n, n, dx, dy, n), SURFACE_SCALE, vec3f(0), cfg);
}

fn atlas_gradient(dp: vec3f, cube: vec3f, axis: u32, den: f32) -> vec2f {
    let dq = select((dp - cube * (sign(cube[axis]) * dp[axis])) / den, dp / BOX_HALF_SIZE_M, SURFACE_BOX);
    let g = vec2f(dq[(axis + 1u) % 3u], dq[(axis + 2u) % 3u]) * (0.5 * SPAN);
    return g / GRID * min(1.0, 0.015 / max(length(g), 1e-8));
}

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let n = abs(input.normal);
    let axis = select(select(2u, 1u, n.y >= n.z), 0u, n.x >= max(n.y, n.z));
    let den = max(abs(input.position[axis]), 1e-8);
    let cube = select(input.position / den, input.position / BOX_HALF_SIZE_M, SURFACE_BOX);
    let xy = vec2f(cube[(axis + 1u) % 3u], cube[(axis + 2u) % 3u]);
    let cell = vec2f(f32(axis), select(0.0, 1.0, input.normal[axis] > 0.0));
    let uv = (cell + 0.5 + xy * (0.5 * SPAN)) / GRID;
    return read_stone(input.normal, params, uv, atlas_gradient(input.dx, cube, axis, den),
        atlas_gradient(input.dy, cube, axis, den));
}
