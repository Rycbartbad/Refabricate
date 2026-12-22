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

// 白底彩石水磨石预设参数（白底保持明亮通透，还原原版暖灰岁月包浆）
const DIRT_AMOUNT: f32 = 0.30;
const CRACK_AMOUNT: f32 = 0.14;
const SEALER_STRENGTH: f32 = 0.15;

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
        1,                            // preset_id: white_color
        vec3<f32>(0.84, 0.84, 0.80),  // binder_srgb（柔和暖白水泥网纹，略亮于主体半透灰白石英石）
        DIRT_AMOUNT,
        CRACK_AMOUNT,
        SEALER_STRENGTH,
        40.0, 60.0, 98.0,             // 三档经典碎石级配（对齐实拍碎石粒径与自然水泥缝宽）
        0.58, 0.88, 0.85,             // 密实嵌装 + 饱满水泥网纹
        vec3<f32>(0.56, 0.50, 0.41),  // dirt_binder_srgb
        vec3<f32>(0.56, 0.50, 0.41),  // dirt_chip_srgb
        0.42,                         // chip_porosity
        0.52,                         // dirt_mix_w
        0.72,                         // dirt_cap
        0.56,                         // pit_dark（还原实拍水泥缝里的细微气孔）
    );
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    return render_terrazzo_sphere_3d(in.uv, u.resolution, u.zoom, u.quat, terrazzo_config());
}
