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

// 白底黑石水磨石预设参数（浅灰白水泥基底 + 黑白根/玄武岩密实骨料）
const DIRT_AMOUNT: f32 = 0.48;
const CRACK_AMOUNT: f32 = 0.28;
const SEALER_STRENGTH: f32 = 0.22;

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
        2,                            // preset_id: white_black
        vec3<f32>(0.56, 0.56, 0.545), // binder_srgb（浅灰白水泥基底）
        DIRT_AMOUNT,
        CRACK_AMOUNT,
        SEALER_STRENGTH,
        38.0, 54.0, 90.0,             // 三档经典碎石级配（大/中/小 Voronoi 尖角碎石）
        0.68, 0.74, 0.46,             // 密实黑石级配（逐颗随机 shrink 打破均缝，留足自然水泥缝）
        vec3<f32>(0.25, 0.22, 0.18),  // dirt_binder_srgb
        vec3<f32>(0.25, 0.22, 0.18),  // dirt_chip_srgb
        0.50,                         // chip_porosity
        0.76,                         // dirt_mix_w
        0.88,                         // dirt_cap
        0.60,                         // pit_dark
    );
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    return render_terrazzo_sphere_3d(in.uv, u.resolution, u.zoom, u.quat, terrazzo_config());
}
