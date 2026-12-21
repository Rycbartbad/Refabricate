// 通用预览场景（Common Material Sphere Preview）
// 特性：影棚单材质球预览 + 2048×2048 MRT 完整 PBR 烘焙（Albedo/Roughness + Normal/Height + Anisotropy）
//       12 级 Mipmap + 16× 各向异性过滤、修复版三平面法线/切线混合、四元数 1:1 拖动旋转 + 1/2/3 预设切换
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
@group(0) @binding(1)
var terrazzo_tex: texture_2d<f32>;
@group(0) @binding(2)
var terrazzo_sampler: sampler;
@group(0) @binding(3)
var terrazzo_normal_tex: texture_2d<f32>;
@group(0) @binding(4)
var terrazzo_aniso_tex: texture_2d<f32>;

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
    out.uv = p * 0.5 + 0.5;
    return out;
}

// ==========================================
// 1. 水磨石材质烘焙（仅在加载/热重载时执行 1 次，自动生成 12 级 Mipmap）
//    PRESET: 0 = 灰底白石 (gray_white), 1 = 白底彩石 (white_color), 2 = 白底黑石 (white_black)
// ==========================================
const PRESET: i32 = 0;

// #include "core/terrazzo_2d.wgsl"

@fragment
fn fs_bake(in: VertexOutput) -> BakeOutput {
    return bake_terrazzo_2d(in.uv, PRESET, true);
}

// ==========================================
// 2. 影棚单材质球预览（修复版三平面法线 + 双层固化剂能量守恒 PBR）
// ==========================================
@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let aspect = u.resolution.x / u.resolution.y;
    let ndc = in.uv * 2.0 - 1.0;
    let p = vec2<f32>(ndc.x * aspect, ndc.y);

    let ro = vec3<f32>(0.0, 0.22, 2.75) * max(u.zoom, 0.45);
    let cw = normalize(-ro);
    let cu = normalize(cross(cw, vec3<f32>(0.0, 1.0, 0.0)));
    let cv = cross(cu, cw);
    let rd = normalize(p.x * cu + p.y * cv + 2.1 * cw);

    // 影棚灰渐变背景 + 底部接触阴影
    let bg_t = clamp(p.y * 0.5 + 0.5, 0.0, 1.0);
    let bg_rad = clamp(1.0 - 0.35 * dot(p, p), 0.55, 1.0);
    var col = mix(vec3<f32>(0.22, 0.215, 0.205), vec3<f32>(0.12, 0.125, 0.135), bg_t) * bg_rad;

    if (rd.y < -0.0001) {
        let t_floor = (-1.0 - ro.y) / rd.y;
        if (t_floor > 0.0 && t_floor < 20.0) {
            let fp = ro + rd * t_floor;
            let dist2 = fp.x * fp.x + (fp.z + 0.15) * (fp.z + 0.15);
            let floor_fade = exp(-0.08 * t_floor * t_floor);
            let contact = clamp(1.0 - 0.65 * exp(-dist2 * 1.25), 0.0, 1.0);
            let floor_col = vec3<f32>(0.21, 0.205, 0.195) * contact;
            col = mix(col, floor_col, floor_fade);
        }
    }

    let b = dot(ro, rd);
    let c = dot(ro, ro) - 1.0;
    let disc = b * b - c;
    let hit = disc >= 0.0;
    let t = select(0.0, -b - sqrt(max(disc, 0.0)), hit);
    let pos = ro + rd * t;
    let Ng = normalize(pos);
    let Nrot = normalize(quat_rotate(u.quat, Ng));

    let tile = 0.55;
    let p_obj = Nrot * tile;
    let dpx = dpdx(p_obj);
    let dpy = dpdy(p_obj);

    if (hit && t > 0.0) {
        let V = -rd;
        let mat = sample_terrazzo_triplanar(
            terrazzo_tex, terrazzo_normal_tex, terrazzo_aniso_tex, terrazzo_sampler,
            p_obj, Nrot, dpx, dpy
        );

        // 把物体空间三平面法线与磨痕切线逆旋转回世界空间，并严格重新正交化
        let q_inv = vec4<f32>(-u.quat.xyz, u.quat.w);
        let N = normalize(quat_rotate(q_inv, mat.normal_obj));
        let T_s_raw = quat_rotate(q_inv, mat.scratch_dir_obj);
        let T_s = normalize(T_s_raw - N * dot(T_s_raw, N) + vec3<f32>(0.0001, 0.0002, 0.0));
        let B_s = normalize(cross(N, T_s));

        var sealer_str: f32 = 0.20;
        if (PRESET == 1) { sealer_str = 0.22; }
        else if (PRESET == 2) { sealer_str = 0.22; }

        let aniso = mix(0.02, 0.42, mat.scratch_mask * mix(0.45, 1.0, mat.chip_mask));
        let clearcoat = sealer_str * mix(0.18, 0.92, mat.chip_mask) * clamp(1.15 - mat.roughness, 0.15, 1.0);
        let cc_rough = clamp(0.22 + mat.scratch_mask * 0.10, 0.18, 0.48);

        let key_dir = vec3<f32>(0.62, 0.72, 0.60);
        var shaded = eval_terrazzo_pbr_2d(
            N, T_s, B_s, V, key_dir, vec3<f32>(2.45, 2.30, 2.08),
            mat.albedo, mat.roughness, 0.0, aniso, clearcoat, cc_rough
        );
        shaded += eval_terrazzo_pbr_2d(
            N, T_s, B_s, V, vec3<f32>(-0.85, 0.35, 0.30), vec3<f32>(0.75, 0.88, 1.05),
            mat.albedo, mat.roughness, 0.0, aniso, clearcoat, cc_rough
        );

        let R = reflect(-V, N);
        let NdotV = max(dot(N, V), 0.001);
        let f_ibl = 0.04 + (max(1.0 - mat.roughness, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
        let f_cc_ibl = 0.04 + (max(1.0 - cc_rough, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
        let cc_energy = 1.0 - clearcoat * f_cc_ibl;

        let spec_ibl = studio_env_color(R, mat.roughness) * f_ibl * (1.0 - mat.roughness * 0.55) * 1.12;
        let cc_ibl = studio_env_color(R, cc_rough) * f_cc_ibl * clearcoat * (1.0 - cc_rough * 0.45) * 0.92;
        let diff_ibl = mat.albedo * (1.0 - f_ibl) * studio_env_color(N, 1.0) * 0.44;
        let bounce_ibl = mat.albedo * (1.0 - f_ibl) * vec3<f32>(0.18, 0.17, 0.16) * max(-Ng.y, 0.0) * 0.42;

        shaded += (diff_ibl + bounce_ibl + spec_ibl) * cc_energy + cc_ibl;
        col = shaded;
    }

    return vec4<f32>(aces_tonemap(col), 1.0);
}
