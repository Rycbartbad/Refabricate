// @static-preview
struct Uniforms {
    resolution: vec2<f32>,
    time: f32,
    delta_time: f32,
    mouse: vec4<f32>,
    frame: u32,
    zoom: f32,
    quat: vec4<f32>,
};

@group(0) @binding(0)
var<uniform> u: Uniforms;

// 灰底白石经典水磨石预设参数（0.0 = 全新，0.58 = 自然岁月做旧）
const DIRT_AMOUNT: f32 = 0.58;
const CRACK_AMOUNT: f32 = 0.45;
const SEALER_STRENGTH: f32 = 0.20;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VertexOutput {
    var pos = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>( 3.0, -1.0),
        vec2<f32>(-1.0,  3.0),
    );
    var out: VertexOutput;
    let p = pos[vid];
    out.position = vec4<f32>(p, 0.0, 1.0);
    var uv = p * 0.5 + 0.5;
    uv.x *= u.resolution.x / u.resolution.y;
    out.uv = uv;
    return out;
}

// #include "core/terrazzo_3d.wgsl"

fn terrazzo_config() -> Terrazzo3DConfig {
    return Terrazzo3DConfig(
        0,                            // preset_id: gray_white
        vec3<f32>(0.34, 0.32, 0.30),  // binder_srgb（水化深灰水泥）
        DIRT_AMOUNT,
        CRACK_AMOUNT,
        SEALER_STRENGTH,
        38.0, 52.0, 88.0,             // 三档经典碎石级配（大/中/小 Voronoi 尖角碎石）
        0.62, 0.86, 0.56,             // 三层密度（提升大石料密实度，保留自然水泥缝与层次）
        vec3<f32>(0.10, 0.08, 0.06),  // dirt_binder_srgb
        vec3<f32>(0.36, 0.30, 0.22),  // dirt_chip_srgb
        0.62,                         // chip_porosity（还原原版石子表面包浆与做旧污渍层次）
        0.88,                         // dirt_mix_w
        0.92,                         // dirt_cap
        0.64,                         // pit_dark
    );
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    return render_terrazzo_sphere_3d(in.uv, u.resolution, u.zoom, u.quat, terrazzo_config());
}
