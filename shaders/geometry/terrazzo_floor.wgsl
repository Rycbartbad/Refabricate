// @static-preview
// 建筑水磨石地面建模（Architectural Terrazzo Floor）
// 特性：2048×2048 MRT 完整 PBR 烘焙（12 级 Mipmap + 16× 各向异性过滤）
//       三层级配无缝凸多边形骨料、差异化磨耗微浮雕、真实 3.6mm 氧化做旧黄铜分隔条、
//       十字接缝与铜条边缘积污、世界空间无重复做旧包浆与踩踏光泽反差、双层固化剂 PBR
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
// 1. 水磨石材质烘焙（仅加载/热重载时执行 1 次；大尺度脏污留在世界空间连续计算）
//    PRESET: 0 = 灰底白石 (gray_white), 1 = 白底彩石 (white_color), 2 = 白底黑石 (white_black)
// ==========================================
override PRESET: i32 = 0;

// #include "core/terrazzo_2d.wgsl"

@fragment
fn fs_bake(in: VertexOutput) -> BakeOutput {
    return bake_terrazzo_2d(in.uv, PRESET, false);
}

// ==========================================
// 2. 建筑地面参数与环境光
// ==========================================
const FLOOR_BAY_SIZE: f32 = 1.25;     // 分格尺寸（米）
const BRASS_HALF_WIDTH: f32 = 0.0018; // 真实建筑黄铜分隔条半宽（总宽 3.6mm）

fn env_color(rd: vec3<f32>, rough: f32) -> vec3<f32> {
    let y = clamp(rd.y, 0.0, 1.0);
    let horizon = vec3<f32>(0.25, 0.245, 0.235);
    let zenith  = vec3<f32>(0.11, 0.115, 0.125);
    let ground  = vec3<f32>(0.14, 0.135, 0.13);
    var col = select(
        mix(ground, horizon, clamp(rd.y * 2.0 + 1.0, 0.0, 1.0)),
        mix(horizon, zenith, pow(y, 0.65)),
        rd.y >= 0.0
    );
    let s1 = normalize(vec3<f32>(0.58, 0.70, 0.42));
    let s2 = normalize(vec3<f32>(-0.78, 0.45, 0.28));
    let p1 = max(2.0, 26.0 * pow(1.0 - rough, 2.2));
    let p2 = max(2.0, 16.0 * pow(1.0 - rough, 2.0));
    col += vec3<f32>(1.35, 1.24, 1.10) * pow(max(dot(rd, s1), 0.0), p1);
    col += vec3<f32>(0.48, 0.56, 0.66) * pow(max(dot(rd, s2), 0.0), p2);
    return col;
}

// ==========================================
// 3. 建筑水磨石地面着色（黄铜分格条做旧氧化 + 十字接缝 + 世界空间包浆与踩踏反差）
// ==========================================
@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let aspect = u.resolution.x / u.resolution.y;
    var uv = in.uv * 2.0 - 1.0;
    uv.x *= aspect;

    let zoom = max(u.zoom, 0.45);
    let angle = 0.55 - (u.mouse.z / max(u.resolution.y, 1.0)) * 3.1415926;
    let cam_y = clamp(1.55 + (u.mouse.w / max(u.resolution.y, 1.0)) * 2.2, 0.25, 4.2) * mix(1.0, zoom, 0.55);
    let cam_dist = 3.2 * zoom;
    let ro = vec3<f32>(sin(angle) * cam_dist, cam_y, cos(angle) * cam_dist);
    let look_at = vec3<f32>(0.0, 0.0, 0.0);

    let cw = normalize(look_at - ro);
    let cu = normalize(cross(cw, vec3<f32>(0.0, 1.0, 0.0)));
    let cv = cross(cu, cw);
    let rd = normalize(uv.x * cu + uv.y * cv + 1.8 * cw);

    var t: f32 = 1e6;
    var hit_floor = false;
    if (rd.y < -0.0005) {
        let t_floor = -ro.y / rd.y;
        if (t_floor > 0.0 && t_floor < 40.0) {
            t = t_floor;
            hit_floor = true;
        }
    }

    // 在 uniform control flow 中提前求位置偏导数，供硬件 Mipmap 使用
    let pos = ro + rd * min(t, 40.0);
    let dpx = dpdx(pos);
    let dpy = dpdy(pos);

    var col = env_color(rd, 0.0);

    if (hit_floor) {
        let N_geo = vec3<f32>(0.0, 1.0, 0.0);
        let V = -rd;

        let bay_coord = pos.xz / FLOOR_BAY_SIZE;
        let bay_id = floor(bay_coord);
        let bay_f = fract(bay_coord);
        let edge_dist_xz = min(bay_f, 1.0 - bay_f) * FLOOR_BAY_SIZE;
        let min_edge = min(edge_dist_xz.x, edge_dist_xz.y);
        let max_edge = max(edge_dist_xz.x, edge_dist_xz.y);
        let px_w = max(length(dpx.xz), length(dpy.xz)) * 0.80;
        let aa_strip = max(px_w, 0.00045);

        // 每块地面分格独立随机 90° 旋转 + 偏移 + 冷暖批次色差
        let bay_center = (bay_id + vec2<f32>(0.5, 0.5)) * FLOOR_BAY_SIZE;
        let local_p = pos.xz - bay_center;
        let bay_rnd = dh_hash21(bay_id + vec2<f32>(3.1, 17.9));
        let rot_id = i32(floor(bay_rnd * 4.0));
        var r_p = local_p;
        var r_dx = dpx.xz;
        var r_dy = dpy.xz;
        var rot_c: f32 = 1.0;
        var rot_s: f32 = 0.0;
        if (rot_id == 1) {
            r_p = vec2<f32>(-local_p.y, local_p.x);
            r_dx = vec2<f32>(-dpx.z, dpx.x);
            r_dy = vec2<f32>(-dpy.z, dpy.x);
            rot_c = 0.0; rot_s = 1.0;
        } else if (rot_id == 2) {
            r_p = -local_p;
            r_dx = -dpx.xz;
            r_dy = -dpy.xz;
            rot_c = -1.0; rot_s = 0.0;
        } else if (rot_id == 3) {
            r_p = vec2<f32>(local_p.y, -local_p.x);
            r_dx = vec2<f32>(dpx.z, -dpx.x);
            r_dy = vec2<f32>(dpy.z, -dpy.x);
            rot_c = 0.0; rot_s = -1.0;
        }
        let bay_off = dh_hash22(bay_id + vec2<f32>(7.1, 19.3));
        let bay_lum = 0.96 + dh_hash21(bay_id + vec2<f32>(13.7, 5.9)) * 0.08;
        let bay_warm = (dh_hash21(bay_id + vec2<f32>(29.3, 11.7)) - 0.5) * 0.04;
        let bay_tint = vec3<f32>(1.0 + bay_warm, 1.0, 1.0 - bay_warm) * bay_lum;

        let tile = 0.65;
        var mat = sample_terrazzo_baked_2d(
            terrazzo_tex, terrazzo_normal_tex, terrazzo_aniso_tex, terrazzo_sampler,
            r_p * tile + bay_off, r_dx * tile, r_dy * tile
        );
        mat.normal_ts = vec3<f32>(
            mat.normal_ts.x * rot_c + mat.normal_ts.y * rot_s,
            -mat.normal_ts.x * rot_s + mat.normal_ts.y * rot_c,
            mat.normal_ts.z
        );
        mat.scratch_dir = vec2<f32>(
            mat.scratch_dir.x * rot_c + mat.scratch_dir.y * rot_s,
            -mat.scratch_dir.x * rot_s + mat.scratch_dir.y * rot_c
        );
        mat.albedo *= bay_tint;

        // 铜条邻近区富浆微过渡（现实浇筑时大骨料无法贴死铜条，贴边略富水泥浆与微积污）
        let edge_mortar = (1.0 - smoothstep(BRASS_HALF_WIDTH, BRASS_HALF_WIDTH + 0.0085, min_edge)) * mat.chip_mask;
        var edge_binder_col = srgb_to_linear(vec3<f32>(0.32, 0.30, 0.28));
        if (PRESET == 1) { edge_binder_col = srgb_to_linear(vec3<f32>(0.83, 0.82, 0.78)); }
        else if (PRESET == 2) { edge_binder_col = srgb_to_linear(vec3<f32>(0.55, 0.55, 0.53)); }
        mat.albedo = mix(mat.albedo, edge_binder_col * bay_tint, edge_mortar * 0.35);

        // 世界空间连续无重复脏污 + 踩踏光泽轨迹
        let wp = pos.xz * 0.18;
        let w_warp = vec2<f32>(
            fbm(wp * 0.70 + vec2<f32>(4.7, 12.1)) - 0.47,
            fbm(wp * 0.70 + vec2<f32>(19.3, 3.8)) - 0.47,
        ) * 0.65;
        let w_warp_fine = vec2<f32>(
            fbm(wp * 3.2 + vec2<f32>(11.2, 6.9)) - 0.47,
            fbm(wp * 3.2 + vec2<f32>(3.4, 15.7)) - 0.47,
        ) * 0.18;
        let macro_n = fbm(wp * 0.65 + w_warp + vec2<f32>(21.3, 14.8));
        let mid_n = fbm(wp * 3.80 + w_warp * 1.15 + w_warp_fine + vec2<f32>(33.1, 7.4));
        let fine_fade = clamp(1.0 - t * 0.045, 0.0, 1.0);
        let fine_n = (fbm(wp * 14.0 + w_warp_fine * 2.0 + vec2<f32>(7.9, 41.2)) - 0.47) * fine_fade;

        let big_grime = clamp((macro_n - 0.24) * 2.0, 0.0, 1.0);
        let small_grime = clamp((mid_n + fine_n * 0.75 - 0.28) * 2.1, 0.0, 1.0);
        let world_grime = clamp(big_grime * 0.48 + small_grime * 0.32 + big_grime * small_grime * 0.28, 0.0, 1.0);
        let inner_mottle = 0.80 + 0.40 * clamp((mid_n + fine_n * 0.5 - 0.25) * 2.0, 0.0, 1.0);

        // 铜条两侧缝隙天然更易积蓄拖地水渍与灰尘
        let strip_dirt_bias = 1.0 - smoothstep(BRASS_HALF_WIDTH, BRASS_HALF_WIDTH + 0.022, min_edge);

        var w_dirt_amt: f32 = 0.58;
        var w_chip_porosity: f32 = 0.62;
        var w_mix_w: f32 = 0.88;
        var sealer_str: f32 = 0.20;
        var w_dirt_col = mix(
            srgb_to_linear(vec3<f32>(0.10, 0.08, 0.06)),
            srgb_to_linear(vec3<f32>(0.36, 0.30, 0.22)),
            mat.chip_mask
        );
        if (PRESET == 1) {
            w_dirt_amt = 0.30;
            w_chip_porosity = 0.42;
            w_mix_w = 0.52;
            sealer_str = 0.22;
            w_dirt_col = srgb_to_linear(vec3<f32>(0.56, 0.50, 0.41));
        } else if (PRESET == 2) {
            w_dirt_amt = 0.48;
            w_chip_porosity = 0.50;
            w_mix_w = 0.76;
            sealer_str = 0.22;
            w_dirt_col = srgb_to_linear(vec3<f32>(0.25, 0.22, 0.18));
        }
        let w_porosity = mix(1.0, w_chip_porosity, mat.chip_mask);
        let w_dirt = clamp((world_grime * inner_mottle + strip_dirt_bias * 0.35) * w_dirt_amt * w_porosity, 0.0, 0.90);
        mat.albedo = mix(mat.albedo, w_dirt_col * (0.85 + 0.30 * mid_n), w_dirt * w_mix_w);
        // 踩踏高流量区抛光提亮、脏污积灰区粗糙变哑
        let traffic_burnish = (1.0 - world_grime) * w_dirt_amt * 0.12;
        mat.roughness = clamp(mat.roughness + w_dirt * 0.28 - traffic_burnish, 0.14, 0.96);

        // 铜条两侧极细微凹接缝 AO 与微倾法线
        let groove_m = smoothstep(BRASS_HALF_WIDTH, BRASS_HALF_WIDTH + 0.0038, min_edge);
        let seam_ao = mix(0.64, 1.0, groove_m);
        mat.albedo *= seam_ao;

        let is_x_strip = edge_dist_xz.x < edge_dist_xz.y;
        let strip_axis_dir = select(
            vec2<f32>(0.0, select(-1.0, 1.0, bay_f.y < 0.5)),
            vec2<f32>(select(-1.0, 1.0, bay_f.x < 0.5), 0.0),
            is_x_strip
        );
        let seam_bevel = (1.0 - groove_m) * smoothstep(BRASS_HALF_WIDTH - 0.0003, BRASS_HALF_WIDTH + 0.0005, min_edge);
        mat.normal_ts = normalize(mat.normal_ts + vec3<f32>(strip_axis_dir * seam_bevel * 0.22, 0.0));

        // 真实建筑做旧黄铜分隔条（3.6mm 宽：中心踩踏抛亮、边缘青铜氧化发暗、微倒角、横跨微磨痕、十字接缝）
        let brass_m = 1.0 - smoothstep(BRASS_HALF_WIDTH - aa_strip, BRASS_HALF_WIDTH + aa_strip, min_edge);
        if (brass_m > 0.001) {
            let along_pos = select(pos.x, pos.z, is_x_strip);
            let across_norm = clamp(min_edge / BRASS_HALF_WIDTH, 0.0, 1.0); // 0 = 中心脊, 1 = 紧邻水泥边缘

            // 中心亮黄铜 vs 边缘受潮碱蚀氧化深古铜
            let patina_n = fbm(pos.xz * 7.5 + vec2<f32>(11.2, 5.4));
            let edge_tarnish = clamp(pow(across_norm, 2.2) * 0.72 + (world_grime * 0.45 + patina_n * 0.30) * 0.42, 0.0, 0.92);
            let bright_brass = srgb_to_linear(vec3<f32>(0.88, 0.72, 0.44));
            let tarnished_brass = srgb_to_linear(vec3<f32>(0.42, 0.33, 0.21));
            var brass_albedo = mix(bright_brass, tarnished_brass, edge_tarnish);

            // 非周期高频脚踩拉丝与横跨打磨细纹（消除 1D sin 摩尔纹）
            let scuff_n = fbm(vec2<f32>(along_pos * 18.0, min_edge * 220.0) + vec2<f32>(3.1, 7.7));
            let micro_scuff = value_noise(pos.xz * 190.0 + vec2<f32>(17.3, 4.9));
            var brass_rough = clamp(0.18 + edge_tarnish * 0.34 + (scuff_n - 0.5) * 0.10 + (micro_scuff - 0.5) * 0.06, 0.14, 0.68);
            var brass_metal = mix(1.0, 0.68, edge_tarnish * 0.75);

            // 十字交叉口微小拼缝与轻微搭接暗影
            let is_junction = max_edge < BRASS_HALF_WIDTH * 1.45;
            if (is_junction) {
                let cross_seam = 1.0 - smoothstep(0.0, max(aa_strip * 1.4, 0.00055), abs(edge_dist_xz.x - edge_dist_xz.y));
                let j_center = 1.0 - smoothstep(BRASS_HALF_WIDTH * 0.65, BRASS_HALF_WIDTH * 1.25, max_edge);
                let seam_dark = cross_seam * j_center * 0.55;
                brass_albedo *= 1.0 - seam_dark;
                brass_rough = mix(brass_rough, 0.78, seam_dark);
                brass_metal *= 1.0 - seam_dark * 0.7;
            }

            // 铜条截面极微凸圆弧法线（边缘捉光更立体）
            let brass_bevel = strip_axis_dir * smoothstep(0.55, 0.98, across_norm) * 0.14;
            let brass_n_ts = normalize(vec3<f32>(brass_bevel.x, brass_bevel.y, 1.0));
            let brass_dir = select(vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0), is_x_strip);

            mat.albedo = mix(mat.albedo, brass_albedo, brass_m);
            mat.roughness = mix(mat.roughness, brass_rough, brass_m);
            mat.metallic = mix(mat.metallic, brass_metal, brass_m);
            mat.normal_ts = normalize(mix(mat.normal_ts, brass_n_ts, brass_m));
            mat.scratch_dir = normalize(mix(mat.scratch_dir, brass_dir, brass_m));
            mat.scratch_mask = mix(mat.scratch_mask, 0.35, brass_m);
            mat.chip_mask = mix(mat.chip_mask, 0.0, brass_m);
        }

        // 重建严格正交切线帧
        let T = vec3<f32>(1.0, 0.0, 0.0);
        let B = vec3<f32>(0.0, 0.0, 1.0);
        let N_p = normalize(T * mat.normal_ts.x + B * mat.normal_ts.y + N_geo * mat.normal_ts.z);
        let T_s_raw = T * mat.scratch_dir.x + B * mat.scratch_dir.y;
        let T_s = normalize(T_s_raw - N_p * dot(T_s_raw, N_p) + vec3<f32>(0.0001, 0.0, 0.0));
        let B_s = normalize(cross(N_p, T_s));

        let aniso = mix(0.02, 0.42, mat.scratch_mask * mix(0.45, 1.0, max(mat.chip_mask, mat.metallic)));
        let clearcoat = sealer_str * clamp(1.0 - world_grime * w_dirt_amt * 0.85, 0.15, 1.0) * (1.0 - mat.metallic) * mix(0.18, 0.92, mat.chip_mask);
        let cc_rough = clamp(0.22 + world_grime * 0.14 + mat.scratch_mask * 0.10, 0.18, 0.48);
        let ao = mix(0.74, 1.0, groove_m);

        var direct = eval_terrazzo_pbr_2d(
            N_p, T_s, B_s, V, vec3<f32>(1.4, 1.6, 1.0), vec3<f32>(2.35, 2.20, 2.00),
            mat.albedo, mat.roughness, mat.metallic, aniso, clearcoat, cc_rough
        );
        direct += eval_terrazzo_pbr_2d(
            N_p, T_s, B_s, V, vec3<f32>(-1.1, 0.85, 0.55), vec3<f32>(0.68, 0.78, 0.92),
            mat.albedo, mat.roughness, mat.metallic, aniso, clearcoat, cc_rough
        );

        let R = reflect(-V, N_p);
        let NdotV = max(dot(N_p, V), 0.001);
        let f0 = mix(vec3<f32>(0.04), mat.albedo, mat.metallic);
        let f_ibl = f0 + (max(vec3<f32>(1.0 - mat.roughness), f0) - f0) * pow(1.0 - NdotV, 5.0);
        let f_cc_ibl = 0.04 + (max(1.0 - cc_rough, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
        let cc_energy = 1.0 - clearcoat * f_cc_ibl;

        let env_spec = env_color(R, mat.roughness) * f_ibl * (1.0 - mat.roughness * 0.52) * 1.10;
        let cc_ibl = env_color(R, cc_rough) * f_cc_ibl * clearcoat * (1.0 - cc_rough * 0.45) * 0.90;
        let ambient = mat.albedo * (vec3<f32>(1.0) - f_ibl) * (1.0 - mat.metallic) * env_color(N_p, 1.0) * 0.50;

        col = direct + ((ambient + env_spec) * cc_energy + cc_ibl) * ao;

        let fog = 1.0 - exp(-0.0038 * t * t);
        col = mix(col, env_color(rd, 0.0), fog);
    }

    return vec4<f32>(aces_tonemap(col), 1.0);
}
