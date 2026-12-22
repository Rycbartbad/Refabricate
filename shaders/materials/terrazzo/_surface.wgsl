// #include "_presets.wgsl"
// #include "core/bake.wgsl"

@group(0) @binding(1) var stone_base: texture_2d<f32>;
@group(0) @binding(2) var stone_sampler: sampler;
@group(0) @binding(3) var stone_relief: texture_2d<f32>;
@group(0) @binding(4) var stone_finish: texture_2d<f32>;

// Bake only intrinsic surface data. Tint and normal strength remain draw parameters.
fn bake_stone(input: MaterialInput, scale: f32, offset: vec3f, cfg: Terrazzo3DConfig) -> BakeOutput {
    var params = default_material_params();
    params.scale = scale;
    params.offset = offset;
    let s = terrazzo_surface(input, params, cfg);
    return pack_stone(s, input.normal);
}

fn pack_stone(s: MaterialSurface, n: vec3f) -> BakeOutput {
    let delta = s.normal - n;
    return BakeOutput(vec4f(s.albedo, s.roughness),
        vec4f((delta * 190.0 + 128.0) / 255.0, s.clearcoat),
        vec4f((s.tangent * s.anisotropy * 300.0 + 128.0) / 255.0, s.clearcoat_roughness));
}

fn sample_stone(uv: vec2f, dx: vec2f, dy: vec2f) -> BakeOutput {
    let base = textureSampleGrad(stone_base, stone_sampler, uv, dx, dy);
    let relief = textureSampleGrad(stone_relief, stone_sampler, uv, dx, dy);
    let finish = textureSampleGrad(stone_finish, stone_sampler, uv, dx, dy);
    return BakeOutput(base, relief, finish);
}

fn unpack_stone(n: vec3f, params: MaterialParams, data: BakeOutput) -> MaterialSurface {
    let base = data.albedo_rough;
    let relief = data.normal_height;
    let finish = data.aniso_data;
    let normal = normalize(n + (relief.rgb * 255.0 - 128.0) / 190.0);
    let tangent = (finish.rgb * 255.0 - 128.0) / 300.0;
    var s = material_surface(params, n, base.rgb, base.a, normal, tangent);
    s.anisotropy = length(tangent);
    s.clearcoat = relief.a;
    s.clearcoat_roughness = finish.a;
    return s;
}

fn read_stone(n: vec3f, params: MaterialParams, uv: vec2f, dx: vec2f, dy: vec2f) -> MaterialSurface {
    return unpack_stone(n, params, sample_stone(uv, dx, dy));
}
