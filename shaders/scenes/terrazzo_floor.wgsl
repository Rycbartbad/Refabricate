// @static-preview
// 建筑水磨石地面建模（Architectural Terrazzo Floor）
// 特性：2048×2048 MRT 完整 PBR 烘焙（12 级 Mipmap + 16× 各向异性过滤）
//       三维骨料水平切面、差异化磨耗微浮雕、真实 3.6mm 氧化做旧黄铜分隔条、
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

// #include "materials/terrazzo/_surface.wgsl"
// #include "geometry/floor.wgsl"
// #include "lighting/studio.wgsl"

const FLOOR_CUT_M = 1.52;
const FLOOR_UP = vec3f(0, 1, 0);

@fragment
fn fs_bake(in: VertexOutput) -> BakeOutput {
    let xz = (vec2f(in.uv.x, 1.0 - in.uv.y) - 0.5) * FLOOR_CUT_M;
    let p = vec3f(xz.x, 0, xz.y) / TERRAZZO_VOLUME_M;
    var cfg = stone_preset(PRESET);
    // Apply wear in continuous world space below, not once per repeated bay.
    cfg.dirt_amount = 0.0;
    let sample = eval_terrazzo_3d(p, FLOOR_UP, cfg, max(length(dpdx(p)), length(dpdy(p))));
    let surface = finish_terrazzo(sample, FLOOR_UP, default_material_params());
    var data = pack_stone(surface, FLOOR_UP);
    // Upward normals need only XZ; reserve Y for binder/aggregate coverage.
    data.normal_height.y = sample.chip_mask;
    return data;
}

// ==========================================
// 2. 建筑地面参数与环境光
// ==========================================
const FLOOR_BAY_SIZE: f32 = 1.25;     // 分格尺寸（米）
const BRASS_HALF_WIDTH: f32 = 0.0018; // 真实建筑黄铜分隔条半宽（总宽 3.6mm）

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

    let t = floor_distance(ro, rd);
    let hit_floor = t > 0.0;

    // 在 uniform control flow 中提前求位置偏导数，供硬件 Mipmap 使用
    let pos = ro + rd * select(40.0, t, hit_floor);
    let dpx = dpdx(pos);
    let dpy = dpdy(pos);

    var col = floor_env_color(rd, 0.0);

    if (hit_floor) {
        let cfg = stone_preset(PRESET);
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
        // Each non-periodic cut must cover a whole bay plus a filtering margin.
        let margin = (FLOOR_CUT_M - FLOOR_BAY_SIZE) * 0.5;
        let bay_off = (dh_hash22(bay_id + vec2f(7.1, 19.3)) - 0.5) * margin;
        let bay_lum = 0.96 + dh_hash21(bay_id + vec2<f32>(13.7, 5.9)) * 0.08;
        let bay_warm = (dh_hash21(bay_id + vec2<f32>(29.3, 11.7)) - 0.5) * 0.04;
        let bay_tint = vec3<f32>(1.0 + bay_warm, 1.0, 1.0 - bay_warm) * bay_lum;

        let cut_uv = 0.5 + (r_p + bay_off) / FLOOR_CUT_M;
        let grad = min(1.0, 0.25 * margin / aa_strip) / FLOOR_CUT_M;
        var data = sample_stone(cut_uv, r_dx * grad, r_dy * grad);
        let chip = data.normal_height.y;
        let nxz = (data.normal_height.xz * 255.0 - 128.0) / 190.0;
        let ny = sqrt(max(0.0, 1.0 - dot(nxz, nxz)));
        data.normal_height.y = ((ny - 1.0) * 190.0 + 128.0) / 255.0;
        var mat = unpack_stone(FLOOR_UP, default_material_params(), data);
        let unrotate = mat2x2f(rot_c, -rot_s, rot_s, rot_c);
        var normal = vec3f(unrotate * mat.normal.xz, mat.normal.y);
        var direction = unrotate * mat.tangent.xz;
        var metallic = 0.0;
        mat.albedo *= bay_tint;

        // 铜条邻近区富浆微过渡（现实浇筑时大骨料无法贴死铜条，贴边略富水泥浆与微积污）
        let edge_mortar = (1.0 - smoothstep(BRASS_HALF_WIDTH, BRASS_HALF_WIDTH + 0.0085, min_edge)) * chip;
        let edge_binder_col = srgb_to_linear(cfg.binder_srgb);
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

        let w_dirt_amt = cfg.dirt_amount;
        let w_dirt_col = mix(srgb_to_linear(cfg.dirt_binder_srgb), srgb_to_linear(cfg.dirt_chip_srgb), chip);
        let w_porosity = mix(1.0, cfg.chip_porosity, chip);
        let w_dirt = clamp((world_grime * inner_mottle + strip_dirt_bias * 0.35) * w_dirt_amt * w_porosity, 0.0, 0.90);
        mat.albedo = mix(mat.albedo, w_dirt_col * (0.85 + 0.30 * mid_n), w_dirt * cfg.dirt_mix_w);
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
        normal = normalize(normal + vec3f(strip_axis_dir * seam_bevel * 0.22, 0.0));

        // 氧化成深棕铜色的黄铜分隔条（3.6mm 宽）
        let brass_m = 1.0 - smoothstep(BRASS_HALF_WIDTH - aa_strip, BRASS_HALF_WIDTH + aa_strip, min_edge);
        if (brass_m > 0.001) {
            let along_pos = select(pos.x, pos.z, is_x_strip);
            let across_norm = clamp(min_edge / BRASS_HALF_WIDTH, 0.0, 1.0); // 0 = 中心脊, 1 = 紧邻水泥边缘

            // 氧化层覆盖整条，仅在踩磨较多的中心局部透出暗铜色。
            let patina_n = fbm(pos.xz * 7.5 + vec2<f32>(11.2, 5.4));
            let wear = (1.0 - smoothstep(0.0, 0.88, across_norm)) * (1.0 - world_grime)
                * (1.0 - smoothstep(0.22, 0.68, patina_n));
            let oxide = srgb_to_linear(vec3f(0.32, 0.255, 0.185)) * (0.75 + 0.5 * patina_n);
            let worn_brass = srgb_to_linear(vec3f(0.54, 0.425, 0.27));
            var brass_albedo = mix(oxide, worn_brass, wear);

            // 非周期高频脚踩拉丝与横跨打磨细纹（消除 1D sin 摩尔纹）
            let scuff_n = fbm(vec2<f32>(along_pos * 18.0, min_edge * 220.0) + vec2<f32>(3.1, 7.7));
            let micro_scuff = value_noise(pos.xz * 190.0 + vec2<f32>(17.3, 4.9));
            var brass_rough = mix(0.56, 0.33, wear) + (scuff_n - 0.5) * 0.10 + (micro_scuff - 0.5) * 0.06;
            var brass_metal = mix(0.48, 0.88, wear);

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
            metallic = brass_metal * brass_m;
            normal = normalize(mix(normal, brass_n_ts, brass_m));
            direction = mix(direction, brass_dir, brass_m);
        }

        // 重建严格正交切线帧
        let N_p = normal.xzy;
        let T_s = surface_tangent(N_p, vec3f(direction.x, 0, direction.y));
        let B_s = normalize(cross(N_p, T_s));

        let aniso = mix(mat.anisotropy, 0.16, brass_m);
        let clearcoat = mat.clearcoat * (1.0 - world_grime * w_dirt_amt * 0.85) * (1.0 - brass_m);
        let cc_rough = mat.clearcoat_roughness;
        let ao = mix(0.74, 1.0, groove_m);

        var direct = eval_floor_pbr(
            N_p, T_s, B_s, V, vec3<f32>(1.4, 1.6, 1.0), vec3<f32>(2.35, 2.20, 2.00),
            mat.albedo, mat.roughness, metallic, aniso, clearcoat, cc_rough
        );
        direct += eval_floor_pbr(
            N_p, T_s, B_s, V, vec3<f32>(-1.1, 0.85, 0.55), vec3<f32>(0.68, 0.78, 0.92),
            mat.albedo, mat.roughness, metallic, aniso, clearcoat, cc_rough
        );

        let R = reflect(-V, N_p);
        let NdotV = max(dot(N_p, V), 0.001);
        let f0 = mix(vec3<f32>(0.04), mat.albedo, metallic);
        let f_ibl = f0 + (max(vec3<f32>(1.0 - mat.roughness), f0) - f0) * pow(1.0 - NdotV, 5.0);
        let f_cc_ibl = 0.04 + (max(1.0 - cc_rough, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
        let cc_energy = 1.0 - clearcoat * f_cc_ibl;

        let env_spec = floor_env_color(R, mat.roughness) * f_ibl * (1.0 - mat.roughness * 0.52) * 1.10;
        let cc_ibl = floor_env_color(R, cc_rough) * f_cc_ibl * clearcoat * (1.0 - cc_rough * 0.45) * 0.90;
        let ambient = mat.albedo * (vec3<f32>(1.0) - f_ibl) * (1.0 - metallic) * floor_env_color(N_p, 1.0) * 0.50;

        col = direct + ((ambient + env_spec) * cc_energy + cc_ibl) * ao;

        let fog = 1.0 - exp(-0.0038 * t * t);
        col = mix(col, floor_env_color(rd, 0.0), fog);
    }

    return vec4<f32>(aces_tonemap(col), 1.0);
}
