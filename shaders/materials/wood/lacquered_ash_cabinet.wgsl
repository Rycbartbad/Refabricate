// #include "core/material.wgsl"
// =========================================================================
// shaders/materials/wood/lacquered_ash_cabinet.wgsl
// 灰白水曲柳/灰橡木斑驳横纵交织木纹柜门板（干爽清哑柔光木面 + 多频斑驳纤维纹理 + 粗糙开放木纹）
//
// 物理制作工艺与多尺度纹理层级（全部在 fs_bake 2048×2048 周期 PBR 贴图中预烘焙，运行时纯三平面查表）：
//   1. v_col_rhythm : 低频自然长竖纹明暗木带（构成原图温和纵向分界节奏，无刻意人工切块硬缝、无脏污霉斑云块）
//   2. h_wood_bands : 密排多频横向拉丝木纹沟带（经高频竖向与颗粒斑驳啃蚀破碎，呈干爽斑驳纤维带，杜绝平滑黑线）
//   3. v_cross_mesh : 曲折断续的纵向交织木射线裂纹 + 高频细密竖向木纤维齿感（与横纹交织出标志性斑驳布纹木感）
//   4. dry_mottle   : 全域细密干爽擦白斑驳微颗粒与纤维微浮雕（含微颗粒法线与粗糙度，由硬件 Mipmap 自动抗锯齿）
//   5. matte_finish : 薄涂清哑木器饰面（凸起浅木台面呈干爽顺滑微光，凹陷斑驳纹路与木孔呈干涩粗糙哑光）
//   6. cabinet_wear : 自然使用磨损（手摩微润包浆 vs 干涩擦旧泛哑区、自然冷暖氧化、板面缓起伏、浅压痕、细划痕与极稀疏暖褐小点）
//
// 宿主精度适配（零修改 src/ 与 shaders/core/）：
//   - 法线采用 NORMAL_PACK_SCALE 放大打包进 Rgba8Unorm（以字节 128 为精确零点），兼顾清晰斑驳微浮雕与无量化色带精度
//   - Albedo 在 fs_bake 中按 sRGB 编码存储并在 evaluate_material 解回线性，保护浅暖灰与深褐灰细微色阶
//   - aniso_data 通道复用：r=0.5, g=pore_ao, b=aniso, a=smooth_mask（驱动台面丝滑柔光 vs 纹路粗糙哑光对比）
// =========================================================================

// #include "core/noise.wgsl"

// ==========================================
// 可调核心参数
// ==========================================
const LIGHT_WOOD_SRGB: vec3<f32> = vec3<f32>(0.500, 0.480, 0.456);  // 斑驳擦白浅暖灰木台面色 (sRGB)
const MID_WOOD_SRGB: vec3<f32>   = vec3<f32>(0.402, 0.378, 0.356);  // 中间过渡灰褐木纤维色 (sRGB)
const DEEP_WOOD_SRGB: vec3<f32>  = vec3<f32>(0.222, 0.194, 0.178);  // 深暖褐灰粗糙木纹与斑驳孔隙色 (sRGB)
const GRAIN_REPEAT_M: f32 = 0.471;            // 单个无缝周期贴图对应的物体空间物理尺度（米）
const NORMAL_PACK_SCALE: f32 = 4.0;           // 8-bit 法线放大打包系数（最大坡度 ±0.25 ≈ ±14°，清晰承托斑驳浮雕）

const BASE_PLATEAU_ROUGHNESS: f32 = 0.460;    // 清哑木面光滑台面基础粗糙度（干爽丝绒木质感）
const GROOVE_ROUGHNESS: f32 = 0.920;          // 凹陷斑驳木纹与粗糙孔隙内部粗糙度（干涩原木哑光）
const SEALER_SHEEN_STRENGTH: f32 = 0.46;      // 薄涂清哑饰面柔光权重

const H_BAND_STRENGTH: f32 = 1.02;            // 横向主木纹斑驳纤维沟带强度
const V_CROSS_STRENGTH: f32 = 1.14;           // 纵向曲折破碎短竖纹与自然长竖纹带强度
const MOTTLE_GRAIN_STRENGTH: f32 = 1.18;      // 高频斑驳擦白破碎与干木纤维纹理强度
const FIBER_RELIEF_SCALE: f32 = 0.76;         // 斑驳木质纤维微浮雕法线起伏强度

const WEAR_AMOUNT: f32 = 0.85;                // 自然使用磨损（手摩微润包浆 vs 干涩擦旧对比）
const SCRATCH_AMOUNT: f32 = 0.34;             // 日常轻细划痕强度
const SPECK_STAIN_AMOUNT: f32 = 0.78;         // 极稀疏微小黄褐树脂/老化点强度
const DENT_AMOUNT: f32 = 0.16;                // 室内木柜极轻微浅压痕与板面缓起伏强度

@group(0) @binding(1) var wood_tex: texture_2d<f32>;
@group(0) @binding(2) var wood_sampler: sampler;
@group(0) @binding(3) var wood_normal_tex: texture_2d<f32>;
@group(0) @binding(4) var wood_aniso_tex: texture_2d<f32>;

// ==========================================
// 1. 严格整数周期斑驳横纵木纤维与使用痕迹工艺场（MRT 2048×2048 烘焙）
// ==========================================

fn linear_to_srgb(c: vec3<f32>) -> vec3<f32> {
    return pow(clamp(c, vec3<f32>(0.0), vec3<f32>(1.0)), vec3<f32>(1.0 / 2.2));
}

fn wrap_cell_1d(v: f32, period: f32) -> f32 {
    return v - period * floor(v / period);
}

fn wrap_cell_2d(cell: vec2<f32>, period: vec2<f32>) -> vec2<f32> {
    return cell - period * floor(cell / period);
}

fn match_fbm3(v: f32) -> f32 {
    return 0.47 + (v - 0.47) * 0.78;
}

fn tile_noise_1d(x: f32, period: f32, seed: f32) -> f32 {
    let p = x * period;
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);
    let i0 = wrap_cell_1d(i, period);
    let i1 = wrap_cell_1d(i + 1.0, period);
    let a = dh_hash21(vec2<f32>(i0 + 1.0, seed));
    let b = dh_hash21(vec2<f32>(i1 + 1.0, seed));
    return mix(a, b, w);
}

fn tile_noise_aniso(uv: vec2<f32>, period: vec2<f32>) -> f32 {
    let p = uv * period;
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);

    let i00 = wrap_cell_2d(i, period);
    let i10 = wrap_cell_2d(i + vec2<f32>(1.0, 0.0), period);
    let i01 = wrap_cell_2d(i + vec2<f32>(0.0, 1.0), period);
    let i11 = wrap_cell_2d(i + vec2<f32>(1.0, 1.0), period);

    let a = dh_hash21(i00);
    let b = dh_hash21(i10);
    let c = dh_hash21(i01);
    let d = dh_hash21(i11);
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fn tile_fbm_aniso(uv: vec2<f32>, base_period: vec2<f32>) -> f32 {
    var sum: f32 = 0.0;
    var amp: f32 = 0.5;
    var period = base_period;
    var off = vec2<f32>(0.0);
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * tile_noise_aniso(uv + off, period);
        period *= 2.0;
        off += vec2<f32>(0.31, 0.57);
        amp *= 0.5;
    }
    return sum;
}

// 整数位混合 2D 哈希与 C2 五次平滑周期值噪声（专供柜门板面缓起伏有限差分求法线）
fn hash21_int(ip: vec2<i32>) -> f32 {
    var h = (bitcast<u32>(ip.x) * 374761393u)
          ^ (bitcast<u32>(ip.y) * 668265263u);
    h = (h ^ (h >> 13u)) * 1274126177u;
    h = h ^ (h >> 16u);
    return f32(h & 0x00ffffffu) * (1.0 / 16777216.0);
}

fn smooth_tile_noise(uv: vec2<f32>, period: f32, seed: vec2<i32>) -> f32 {
    let p = uv * period;
    let i = floor(p);
    let f = p - i;
    let w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    let i00 = vec2<i32>(wrap_cell(i, period)) + seed;
    let i10 = vec2<i32>(wrap_cell(i + vec2<f32>(1.0, 0.0), period)) + seed;
    let i01 = vec2<i32>(wrap_cell(i + vec2<f32>(0.0, 1.0), period)) + seed;
    let i11 = vec2<i32>(wrap_cell(i + vec2<f32>(1.0, 1.0), period)) + seed;
    let a = hash21_int(i00);
    let b = hash21_int(i10);
    let c = hash21_int(i01);
    let d = hash21_int(i11);
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fn smooth_tile_fbm(uv: vec2<f32>, base_period: f32, seed: vec2<i32>) -> f32 {
    var sum: f32 = 0.0;
    var amp: f32 = 0.5;
    var period = base_period;
    var off = vec2<f32>(0.0);
    var s = seed;
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * smooth_tile_noise(uv + off, period, s);
        period *= 2.0;
        off += vec2<f32>(0.29, 0.57);
        s += vec2<i32>(37, 73);
        amp *= 0.5;
    }
    return sum;
}

fn eval_panel_warp_height_2d(p_tex: vec2<f32>) -> f32 {
    let broad = smooth_tile_fbm(p_tex + vec2<f32>(0.47, 0.13), 4.0, vec2<i32>(7, 19)) - 0.47;
    let gentle = smooth_tile_noise(p_tex + vec2<f32>(0.91, 0.38), 8.0, vec2<i32>(43, 17)) - 0.5;
    return broad * 0.72 + gentle * 0.28;
}

// 斑驳破碎型横向木纹沟带层
fn eval_mottled_h_band(
    uv: vec2<f32>,
    num_rows: f32,
    w_min: f32,
    w_max: f32,
    active_prob: f32,
    fine_chop: f32,
    crisp_tooth: f32,
    seed: f32
) -> vec2<f32> {
    let y_sc = uv.y * num_rows;
    let r0 = floor(y_sc);
    let fy = y_sc - r0;

    var max_core: f32 = 0.0;
    var max_soft: f32 = 0.0;

    for (var dr: i32 = -1; dr <= 1; dr++) {
        let row_idx = r0 + f32(dr);
        let rid = wrap_cell_1d(row_idx, num_rows);
        let r_hash = dh_hash21(vec2<f32>(rid + 1.0, seed));
        if (r_hash > active_prob) { continue; }

        let c_base = 0.14 + 0.72 * dh_hash21(vec2<f32>(rid + 1.0, seed + 19.3));
        let wobble = (tile_noise_1d(uv.x, 6.0, rid * 1.13 + seed + 3.7) - 0.5) * 0.18
                   + (tile_noise_1d(uv.x, 24.0, rid * 1.71 + seed + 11.9) - 0.5) * 0.11
                   + (tile_noise_1d(uv.x, 84.0, rid * 2.53 + seed + 29.1) - 0.5) * 0.09;
        let center = f32(dr) + c_base + wobble;

        let x_lo = tile_noise_1d(uv.x, 10.0, rid * 2.17 + seed + 37.1);
        let x_md = tile_noise_1d(uv.x, 42.0, rid * 3.07 + seed + 71.3);
        let x_hi = tile_noise_1d(uv.x, 128.0, rid * 4.19 + seed + 91.7);

        let w_row = mix(w_min, w_max, dh_hash21(vec2<f32>(rid + 1.0, seed + 41.7)))
                  * (0.68 + 0.52 * x_md + (fine_chop - 0.5) * 0.52);

        let dy_raw = abs(fy - center);
        let edge_bite = (fine_chop - 0.50) * 0.62 + (crisp_tooth - 0.50) * 0.52;
        let d_norm = max(dy_raw / max(w_row, 0.035) + edge_bite * 0.60, 0.0);
        if (d_norm >= 1.85) { continue; }

        let env_core = 1.0 - smoothstep(0.0, 1.08, d_norm);
        let env_halo = 1.0 - smoothstep(0.24, 1.80, d_norm);

        let chop_x = smoothstep(0.14, 0.86, x_lo * 0.28 + x_md * 0.34 + x_hi * 0.38);
        let chop_2d = smoothstep(0.16, 0.84, fine_chop * 0.50 + crisp_tooth * 0.50);
        let mottle_mod = mix(0.30, 1.0, chop_2d) * (0.34 + 0.66 * chop_x);

        let row_w = mix(0.46, 1.0, pow(dh_hash21(vec2<f32>(rid + 1.0, seed + 63.9)), 0.78));
        max_core = max(max_core, clamp(env_core * row_w * mottle_mod, 0.0, 1.0));
        max_soft = max(max_soft, clamp((env_core * 0.54 + env_halo * 0.46) * row_w * (0.40 + 0.60 * mottle_mod), 0.0, 1.0));
    }
    return vec2<f32>(max_core, max_soft);
}

// 曲折斑驳的纵向短竖纹/木射线锯裂层
fn eval_mottled_v_crack(
    uv: vec2<f32>,
    num_cols: f32,
    y_seg_period: f32,
    w_min: f32,
    w_max: f32,
    active_prob: f32,
    dash_lo: f32,
    dash_hi: f32,
    fine_chop: f32,
    crisp_tooth: f32,
    seed: f32
) -> f32 {
    let x_sc = uv.x * num_cols;
    let c0 = floor(x_sc);
    let fx = x_sc - c0;

    var max_v: f32 = 0.0;

    for (var dc: i32 = -1; dc <= 1; dc++) {
        let col_idx = c0 + f32(dc);
        let cid = wrap_cell_1d(col_idx, num_cols);
        let c_hash = dh_hash21(vec2<f32>(cid + 1.0, seed));
        if (c_hash > active_prob) { continue; }

        let c_base = 0.14 + 0.72 * dh_hash21(vec2<f32>(cid + 1.0, seed + 23.1));
        let jit = (tile_noise_1d(uv.y, 16.0, cid * 1.31 + seed + 7.9) - 0.5) * 0.34
                + (tile_noise_1d(uv.y, 52.0, cid * 2.13 + seed + 41.3) - 0.5) * 0.22
                + (tile_noise_1d(uv.y, 128.0, cid * 3.17 + seed + 73.1) - 0.5) * 0.12;
        let center = f32(dc) + c_base + jit;

        let w_col = mix(w_min, w_max, dh_hash21(vec2<f32>(cid + 1.0, seed + 53.7)))
                  * (0.68 + 0.56 * tile_noise_1d(uv.y, 44.0, cid * 2.83 + seed + 19.7));
        let dx_raw = abs(fx - center);
        let edge_bite = (fine_chop - 0.48) * 0.48 + (crisp_tooth - 0.5) * 0.44;
        let d_norm = max(dx_raw / max(w_col, 0.035) + edge_bite * 0.55, 0.0);
        if (d_norm >= 1.65) { continue; }

        let seg1 = tile_noise_1d(uv.y, y_seg_period, cid * 2.41 + seed + 17.3);
        let seg2 = tile_noise_1d(uv.y, y_seg_period * 2.0, cid * 3.19 + seed + 61.7);
        let seg3 = tile_noise_1d(uv.y, 96.0, cid * 4.13 + seed + 83.9);
        let dash_gate = smoothstep(dash_lo, dash_hi, seg1 * 0.48 + seg2 * 0.30 + seg3 * 0.22);
        if (dash_gate < 0.01) { continue; }

        let prof = 1.0 - smoothstep(0.0, 1.35, d_norm);
        let col_w = mix(0.42, 1.0, dh_hash21(vec2<f32>(cid + 1.0, seed + 89.3)));
        let mottle_mod = mix(0.32, 1.0, smoothstep(0.18, 0.82, fine_chop * 0.50 + crisp_tooth * 0.50));
        max_v = max(max_v, prof * dash_gate * col_w * mottle_mod);
    }
    return max_v;
}

struct WoodCraft {
    height: f32,
    deep_wood_mask: f32,
    mid_mottle_mask: f32,
    v_col_tone: f32,
    dry_tooth: f32,
    pore_ao: f32,
    rough_mask: f32,
};

fn eval_wood_craft(uv: vec2<f32>) -> WoodCraft {
    let v_col1 = tile_noise_aniso(uv + vec2<f32>(0.19, 0.37), vec2<f32>(6.0, 1.0)) - 0.5;
    let v_col2 = tile_noise_aniso(uv + vec2<f32>(0.63, 0.11), vec2<f32>(14.0, 2.0)) - 0.5;
    let v_col3 = tile_noise_aniso(uv + vec2<f32>(0.37, 0.71), vec2<f32>(28.0, 3.0)) - 0.5;
    let v_col_tone = (v_col1 * 0.46 + v_col2 * 0.34 + v_col3 * 0.20) * V_CROSS_STRENGTH;

    let meso_veil = tile_fbm_aniso(uv + vec2<f32>(0.27, 0.53), vec2<f32>(12.0, 10.0));
    let veil_light = smoothstep(0.28, 0.78, meso_veil + v_col1 * 0.24);

    let mv1 = tile_noise_aniso(uv + vec2<f32>(0.13, 0.47), vec2<f32>(168.0, 48.0));
    let mv2 = tile_noise_aniso(uv + vec2<f32>(0.59, 0.21), vec2<f32>(312.0, 112.0));
    let mv3 = tile_noise_aniso(uv + vec2<f32>(0.83, 0.67), vec2<f32>(480.0, 200.0));
    let mi1 = tile_noise(uv + vec2<f32>(0.29, 0.73), 160.0);
    let mi2 = tile_noise(uv + vec2<f32>(0.71, 0.31), 320.0);
    let mi3 = tile_noise(uv + vec2<f32>(0.41, 0.89), 520.0);
    let mh1 = tile_noise_aniso(uv + vec2<f32>(0.67, 0.17), vec2<f32>(64.0, 256.0));
    let mh2 = tile_noise_aniso(uv + vec2<f32>(0.23, 0.53), vec2<f32>(128.0, 448.0));

    let fine_chop_raw = mv1 * 0.32 + mv2 * 0.22 + mi1 * 0.26 + mh1 * 0.20;
    let crisp_tooth_raw = mv2 * 0.22 + mv3 * 0.20 + mi2 * 0.26 + mi3 * 0.16 + mh2 * 0.16;
    let fine_chop = clamp((fine_chop_raw - 0.5) * 1.95 + 0.5, 0.0, 1.0);
    let crisp_tooth = clamp((crisp_tooth_raw - 0.5) * 2.10 + 0.5, 0.0, 1.0);

    let bend_y = (tile_fbm_aniso(uv + vec2<f32>(0.17, 0.43), vec2<f32>(3.0, 6.0)) - 0.47) * 0.0030
               + v_col1 * 0.0022;
    let g_uv = vec2<f32>(uv.x, uv.y + bend_y);

    let h_band_lo = tile_noise_aniso(g_uv + vec2<f32>(0.29, 0.11), vec2<f32>(3.0, 22.0));
    let h_band_md = tile_noise_aniso(g_uv + vec2<f32>(0.71, 0.53), vec2<f32>(6.0, 44.0));
    let h_density = 0.74 + 0.38 * (h_band_lo * 0.62 + h_band_md * 0.38);

    let h1 = eval_mottled_h_band(g_uv, 72.0, 0.170, 0.305, 0.90, fine_chop, crisp_tooth, 11.3);
    let h2 = eval_mottled_h_band(g_uv + vec2<f32>(0.23, 0.37), 128.0, 0.160, 0.290, 0.88, fine_chop, crisp_tooth, 43.7);
    let h3 = eval_mottled_h_band(g_uv + vec2<f32>(0.59, 0.19), 216.0, 0.165, 0.295, 0.82, crisp_tooth, fine_chop, 87.1);

    let h_veil = mix(1.16, 0.74, veil_light) * h_density * H_BAND_STRENGTH;
    let h_deep = clamp((h1.x * 0.96 + h2.x * 0.74 + h3.x * 0.44) * h_veil, 0.0, 1.0);
    let h_mid  = clamp((h1.y * 0.88 + h2.y * 0.72 + h3.y * 0.50) * h_veil, 0.0, 1.0);

    let v_cluster = smoothstep(0.16, 0.82, tile_fbm_aniso(uv + vec2<f32>(0.44, 0.18), vec2<f32>(14.0, 4.0)));

    let v1 = eval_mottled_v_crack(uv, 116.0, 40.0, 0.155, 0.270, 0.88, 0.36, 0.72, fine_chop, crisp_tooth, 21.7);
    let v2 = eval_mottled_v_crack(uv + vec2<f32>(0.31, 0.47), 196.0, 68.0, 0.165, 0.285, 0.86, 0.38, 0.74, crisp_tooth, fine_chop, 67.3);
    let vl = eval_mottled_v_crack(uv + vec2<f32>(0.11, 0.27), 44.0, 6.0, 0.100, 0.185, 0.58, 0.36, 0.76, fine_chop, crisp_tooth, 151.3);

    let v_ridge1 = 1.0 - abs(mv1 * 2.0 - 1.0);
    let v_ridge2 = 1.0 - abs(mv2 * 2.0 - 1.0);
    let v_mesh = smoothstep(0.48, 0.90, v_ridge1 * 0.54 + v_ridge2 * 0.46) * (0.42 + 0.58 * v_cluster);

    let v_veil = mix(1.16, 0.74, veil_light) * (0.46 + 0.54 * v_cluster) * V_CROSS_STRENGTH;
    let v_deep = clamp((v1 * 0.96 + v2 * 0.78 + vl * 0.22 + v_mesh * 0.32) * v_veil, 0.0, 1.0);
    let v_mid  = clamp((v1 * 0.82 + v2 * 0.76 + vl * 0.28 + v_mesh * 0.46) * v_veil, 0.0, 1.0);

    let deep_wood_mask = clamp(
        max(h_deep * 0.92, v_deep * 0.88) + min(h_deep, v_deep) * 0.16,
        0.0,
        1.0
    );
    let fine_mottle_erode = smoothstep(0.32, 0.76, (1.0 - fine_chop) * 0.56 + (1.0 - crisp_tooth) * 0.44);
    let mid_mottle_mask = clamp(
        max(h_mid * 0.78, v_mid * 0.74) * 0.78 + fine_mottle_erode * 0.30 * MOTTLE_GRAIN_STRENGTH,
        0.0,
        1.0
    );

    let dry_tooth = clamp(
        ((fine_chop - 0.5) * 0.54 + (crisp_tooth - 0.5) * 0.44 + (veil_light - 0.5) * 0.16) * MOTTLE_GRAIN_STRENGTH,
        -0.5,
        0.5
    );

    let plateau_h = 0.72
                  + veil_light * 0.005
                  + dry_tooth * 0.016
                  + (h_band_lo - 0.5) * 0.005;
    let h_carve = h_deep * 0.017 + h_mid * 0.005;
    let v_carve = v_deep * 0.014 + v_mid * 0.004;
    let h = plateau_h - (max(h_carve, v_carve) + min(h_carve, v_carve) * 0.20) * FIBER_RELIEF_SCALE;

    let pore_ao = clamp(1.0 - deep_wood_mask * 0.19 - mid_mottle_mask * 0.05, 0.74, 1.0);
    let rough_mask = clamp(deep_wood_mask * 1.04 + mid_mottle_mask * 0.36 + fine_mottle_erode * 0.16, 0.0, 1.0);

    return WoodCraft(h, deep_wood_mask, mid_mottle_mask, v_col_tone, dry_tooth, pore_ao, rough_mask);
}

// 周期 2D 室内木柜浅压痕（解析梯度 + 紧支集 C1 截断）
struct DentResult {
    grad: vec2<f32>,
    depth: f32,
};

fn eval_cabinet_dents_2d(p_tex: vec2<f32>, period: f32, prob: f32, seed: vec2<f32>) -> DentResult {
    let p = p_tex * period;
    let i = floor(p);
    let f = p - i;

    let r_max = 1.15;
    let inv_rmax2 = 1.0 / (r_max * r_max);

    var acc_grad = vec2<f32>(0.0);
    var acc_depth: f32 = 0.0;

    for (var y: i32 = -1; y <= 1; y++) {
        for (var x: i32 = -1; x <= 1; x++) {
            let off = vec2<f32>(f32(x), f32(y));
            let cell = wrap_cell(i + off, period);
            let rnd = dh_hash21(cell + seed);
            if (rnd > prob) { continue; }

            let center = off + dh_hash22(cell + seed + vec2<f32>(17.3, 41.9)) * 0.56 + 0.22;
            let rel = f - center;
            let u_cut = dot(rel, rel) * inv_rmax2;
            if (u_cut >= 1.0) { continue; }
            let one_m_u = 1.0 - u_cut;
            let win = one_m_u * one_m_u;

            let rad = mix(0.22, 0.42, pow(fract(rnd * 37.3), 1.2));
            let ang = fract(rnd * 67.9) * 3.1415926;
            let ca = cos(ang);
            let sa = sin(ang);
            let rx = rel.x * ca - rel.y * sa;
            let ry = rel.x * sa + rel.y * ca;
            let sx = mix(0.75, 1.15, fract(rnd * 43.7));
            let sy = mix(0.90, 1.65, fract(rnd * 83.1));

            let rel_s = vec2<f32>(rx * sx, ry * sy);
            let r2 = dot(rel_s, rel_s);
            let inv_rad2 = 1.0 / (rad * rad);
            let g1 = exp(-r2 * inv_rad2);
            if (g1 < 0.002) { continue; }

            let rim_k = 0.08;
            let g2 = exp(-r2 * (0.48 * inv_rad2));
            let f_prof = g1 - rim_k * g2;
            let slice_atten = mix(0.35, 0.85, fract(rnd * 91.3));
            let amp = mix(0.35, 0.80, fract(rnd * 59.7)) * slice_atten;

            let gx_rot = rx * (sx * sx);
            let gy_rot = ry * (sy * sy);
            let d_vec = vec2<f32>(
                gx_rot * ca + gy_rot * sa,
                -gx_rot * sa + gy_rot * ca
            );
            let grad_f = (-2.0 * inv_rad2 * (g1 - rim_k * 0.48 * g2)) * d_vec;
            let grad_w = (-4.0 * one_m_u * inv_rmax2) * rel;
            acc_grad += amp * (win * grad_f + f_prof * grad_w);
            acc_depth += amp * max(f_prof, 0.0) * win;
        }
    }

    return DentResult(acc_grad, clamp(acc_depth, 0.0, 1.0));
}

// 周期 2D 日常轻细划擦痕
struct ScratchEval {
    mask: f32,
    grad: vec2<f32>,
};

fn eval_cabinet_scratch(p_tex: vec2<f32>, cells: f32, prob: f32, seed: vec2<f32>, angle_spread: f32, px_cell: f32) -> ScratchEval {
    let p = p_tex * cells;
    let i = wrap_cell(floor(p), cells);
    let f = fract(p) - 0.5;
    let r = dh_hash21(i + seed);
    if (r < 1.0 - prob) { return ScratchEval(0.0, vec2<f32>(0.0)); }

    let ang = (dh_hash21(i + seed + vec2<f32>(17.4, 5.1)) - 0.5) * angle_spread;
    let ca = cos(ang);
    let sa = sin(ang);
    let local = vec2<f32>(f.x * ca - f.y * sa, f.x * sa + f.y * ca);

    let half_len = mix(0.20, 0.42, dh_hash21(i + seed + vec2<f32>(3.9, 53.2)));
    let off = (dh_hash21(i + seed + vec2<f32>(27.1, 13.8)) - 0.5) * 0.34;
    let curve = local.x * local.x * (dh_hash21(i + seed + vec2<f32>(9.1, 41.3)) - 0.5) * 0.25;
    let d_along = abs(local.x) / half_len;
    if (d_along >= 1.0) { return ScratchEval(0.0, vec2<f32>(0.0)); }

    let signed_perp = local.y - off - curve;
    let d_perp = abs(signed_perp);

    let w_base = mix(0.0065, 0.013, fract(r * 47.3));
    let w_eff = max(w_base, px_cell * 0.68);
    let aa_gain = clamp(w_base / w_eff, 0.0, 1.0);

    let along_fade = 1.0 - smoothstep(0.50, 1.0, d_along);
    let line = exp(-(d_perp * d_perp) / (w_eff * w_eff)) * along_fade;
    let weight = 0.45 + 0.55 * dh_hash21(i + seed + vec2<f32>(61.7, 9.3));
    let mask = line * weight * aa_gain;
    let slope = clamp(-signed_perp / max(w_eff, 0.005), -1.3, 1.3) * mask;
    return ScratchEval(mask, vec2<f32>(sa, ca) * slope);
}

fn eval_scratches_2d(p_tex: vec2<f32>, px_uv: f32) -> ScratchEval {
    let sc1 = eval_cabinet_scratch(p_tex, 9.0, 0.20, vec2<f32>(5.2, 13.9), 1.35, px_uv * 9.0);
    let sc2 = eval_cabinet_scratch(p_tex, 18.0, 0.14, vec2<f32>(29.1, 4.6), 2.50, px_uv * 18.0);
    let sc3 = eval_cabinet_scratch(p_tex, 30.0, 0.10, vec2<f32>(43.7, 19.2), 3.14, px_uv * 30.0);
    let m = clamp(sc1.mask * 0.85 + sc2.mask * 0.68 + sc3.mask * 0.50, 0.0, 1.0);
    let g = sc1.grad + sc2.grad * 0.78 + sc3.grad * 0.55;
    return ScratchEval(m, clamp(g, vec2<f32>(-1.3), vec2<f32>(1.3)));
}

// 周期 2D 极稀疏微小琥珀褐树脂/老化点（2×2 邻域无缝平铺）
struct TinySpeck {
    mask: f32,
    rnd: f32,
};

fn eval_tiny_specks_2d(p_tex: vec2<f32>, period: f32, prob: f32, seed: vec2<f32>, px_uv: f32) -> TinySpeck {
    let px_cell = px_uv * period;
    let p = p_tex * period;
    let i0 = floor(p - 0.5);
    let f0 = p - i0;
    let jag = (tile_noise(p_tex + seed * 0.017, period * 16.0) - 0.5) * 0.38;

    var acc_m: f32 = 0.0;
    var dom_r: f32 = 0.0;

    for (var oy: i32 = 0; oy <= 1; oy++) {
        for (var ox: i32 = 0; ox <= 1; ox++) {
            let off = vec2<f32>(f32(ox), f32(oy));
            let cell = wrap_cell(i0 + off, period);
            let rnd = dh_hash21(cell + seed);
            if (rnd > prob) { continue; }

            let center = off + dh_hash22(cell + seed + vec2<f32>(13.7, 29.1)) * 0.56 + 0.22;
            let rel = f0 - center;
            if (dot(rel, rel) >= 0.25) { continue; }

            let rad = mix(0.040, 0.076, fract(rnd * 73.1));
            let rad_eff = max(rad, px_cell * 0.85);
            let ratio = clamp(rad / rad_eff, 0.0, 1.0);
            let aa_gain = ratio * ratio;

            let d = max(length(rel) + jag * rad_eff * 0.55, 0.0);
            let m = (1.0 - smoothstep(rad_eff * 0.35, rad_eff, d)) * aa_gain;
            if (m > acc_m) {
                acc_m = m;
                dom_r = fract(rnd * 97.3);
            }
        }
    }
    return TinySpeck(acc_m, dom_r);
}

// #include "core/bake.wgsl"

@fragment
fn fs_bake(@location(0) uv: vec2<f32>) -> BakeOutput {
    let p_tex = vec2<f32>(uv.x, 1.0 - uv.y);
    let px_uv = 1.0 / 2048.0;

    let wc = eval_wood_craft(p_tex);

    let eps = 0.00046;
    let hx = eval_wood_craft(p_tex + vec2<f32>(eps, 0.0)).height - eval_wood_craft(p_tex - vec2<f32>(eps, 0.0)).height;
    let hy = eval_wood_craft(p_tex + vec2<f32>(0.0, eps)).height - eval_wood_craft(p_tex - vec2<f32>(0.0, eps)).height;

    let normal_scale = 0.0142 * FIBER_RELIEF_SCALE;
    let base_slope = clamp(vec2<f32>(-hx, -hy) / (2.0 * eps) * normal_scale, vec2<f32>(-0.45), vec2<f32>(0.45));

    let light_lin = srgb_to_linear(LIGHT_WOOD_SRGB);
    let mid_lin   = srgb_to_linear(MID_WOOD_SRGB);
    let deep_lin  = srgb_to_linear(DEEP_WOOD_SRGB);

    var albedo = mix(mid_lin, light_lin, 0.56 + wc.dry_tooth * 0.58 + wc.v_col_tone * 0.32);
    albedo = mix(albedo, mid_lin * 0.96, wc.mid_mottle_mask * 0.52);

    let tooth_tint = vec3<f32>(
        1.0 + wc.dry_tooth * 0.28 + wc.v_col_tone * 0.14,
        1.0 + wc.dry_tooth * 0.25 + wc.v_col_tone * 0.13,
        1.0 + wc.dry_tooth * 0.21 + wc.v_col_tone * 0.11
    );
    albedo *= tooth_tint;
    albedo = mix(albedo, deep_lin * (1.0 + wc.dry_tooth * 0.38), wc.deep_wood_mask * 0.92);
    albedo *= wc.pore_ao;

    let plateau_r = clamp(BASE_PLATEAU_ROUGHNESS + abs(wc.dry_tooth) * 0.16 - wc.v_col_tone * 0.04, 0.32, 0.60);
    var rough = clamp(mix(plateau_r, GROOVE_ROUGHNESS, pow(wc.rough_mask, 0.76)), 0.32, 0.95);

    let smooth_wood_mask = clamp(1.0 - pow(wc.rough_mask, 0.76) * 1.15, 0.02, 1.0);
    let aniso_strength = clamp((0.30 + (0.5 + wc.dry_tooth) * 0.24) * smooth_wood_mask, 0.04, 0.58);

    // A. 柜门木板极缓起伏与轻微使用浅压痕
    let e_m = 0.005;
    let pw_dx = eval_panel_warp_height_2d(p_tex + vec2<f32>(e_m, 0.0)) - eval_panel_warp_height_2d(p_tex - vec2<f32>(e_m, 0.0));
    let pw_dy = eval_panel_warp_height_2d(p_tex + vec2<f32>(0.0, e_m)) - eval_panel_warp_height_2d(p_tex - vec2<f32>(0.0, e_m));
    let warp_slope = vec2<f32>(-pw_dx, -pw_dy) / (2.0 * e_m) * (0.012 * DENT_AMOUNT);

    let dent1 = eval_cabinet_dents_2d(p_tex, 6.0, 0.11, vec2<f32>(5.3, 17.1));
    let dent2 = eval_cabinet_dents_2d(p_tex + vec2<f32>(0.37, 0.19), 13.0, 0.08, vec2<f32>(29.4, 7.8));
    let dent_slope = (dent1.grad * 0.050 + dent2.grad * 0.028) * DENT_AMOUNT;
    let dent_depth = clamp(dent1.depth * 0.65 + dent2.depth * 0.45, 0.0, 1.0);

    // B. 自然使用磨损（克制干净的光泽包浆 vs 干涩擦旧 + 自然冷暖氧化）
    let w_warp = vec2<f32>(
        tile_fbm(p_tex + vec2<f32>(0.41, 0.13), 2.0) - 0.47,
        tile_fbm(p_tex + vec2<f32>(0.79, 0.32), 2.0) - 0.47,
    ) * 0.14;
    let wear_lo = match_fbm3(tile_fbm(p_tex + w_warp + vec2<f32>(0.32, 0.64), 3.0));
    let wear_md = match_fbm3(tile_fbm(p_tex + w_warp * 1.1 + vec2<f32>(0.75, 0.91), 7.0));
    let wear_val = wear_lo * 0.64 + wear_md * 0.36;

    let rub_smooth = (1.0 - smoothstep(0.24, 0.46, wear_val)) * WEAR_AMOUNT;
    let dry_worn   = smoothstep(0.50, 0.78, wear_val) * WEAR_AMOUNT;
    let age_warm_n = match_fbm3(tile_fbm(p_tex + vec2<f32>(0.17, 0.84), 4.0)) - 0.47;

    albedo *= vec3<f32>(1.0 + age_warm_n * 0.042, 1.0 + age_warm_n * 0.018, 1.0 - age_warm_n * 0.034);
    let worn_pale_col = srgb_to_linear(vec3<f32>(0.508, 0.490, 0.472));
    albedo = mix(albedo, worn_pale_col, dry_worn * 0.14);
    albedo *= 1.0 - dent_depth * 0.024;

    var smooth_mask = clamp(smooth_wood_mask * (1.0 + rub_smooth * 0.16 - dry_worn * 0.42), 0.02, 1.0);
    rough = rough
          + (-rub_smooth * 0.085 + dry_worn * 0.185) * (0.25 + 0.75 * smooth_wood_mask)
          + dent_depth * 0.024;

    // C. 日常轻细划擦痕
    let sc = eval_scratches_2d(p_tex, px_uv);
    let scratch_m = sc.mask * SCRATCH_AMOUNT;
    let scratch_slope = sc.grad * (0.040 * SCRATCH_AMOUNT);

    let scratch_col = srgb_to_linear(vec3<f32>(0.54, 0.525, 0.508));
    albedo = mix(albedo, scratch_col, scratch_m * 0.16);
    rough = clamp(rough + scratch_m * 0.28, 0.30, 0.95);
    smooth_mask = clamp(smooth_mask * (1.0 - scratch_m * 0.72), 0.02, 1.0);

    // D. 极稀疏微小黄褐树脂/老化点
    let speck = eval_tiny_specks_2d(p_tex, 17.0, 0.014, vec2<f32>(37.2, 19.8), px_uv);
    let speck_m = speck.mask * SPECK_STAIN_AMOUNT;
    let speck_col = mix(
        srgb_to_linear(vec3<f32>(0.46, 0.28, 0.11)),
        srgb_to_linear(vec3<f32>(0.34, 0.22, 0.14)),
        speck.rnd
    );
    albedo = mix(albedo, speck_col, speck_m * 0.80);
    rough = mix(rough, 0.78, speck_m * 0.60);

    // D2. 高频竖向纤维齿与斑驳微颗粒（直接烘焙进 2048 贴图，由硬件 12 级 Mipmap 与 16× 各向异性过滤自动抗锯齿）
    let mv_2d = tile_noise_aniso(p_tex + vec2<f32>(0.42, 0.17), vec2<f32>(360.0, 144.0)) - 0.5;
    let mi_2d = tile_noise(p_tex + vec2<f32>(0.95, 0.31), 440.0) - 0.5;
    let mh_2d = tile_noise_aniso(p_tex + vec2<f32>(0.71, 0.34), vec2<f32>(172.0, 440.0)) - 0.5;
    let micro_mottle = (mv_2d * 0.48 + mi_2d * 0.30 + mh_2d * 0.28) * MOTTLE_GRAIN_STRENGTH;
    albedo *= 1.0 + micro_mottle * 0.20;
    rough = clamp(rough + abs(micro_mottle) * 0.11, 0.30, 0.96);

    let micro_slope = vec2<f32>(mv_2d * 0.052 + mi_2d * 0.028, mh_2d * 0.036 + mi_2d * 0.024) * FIBER_RELIEF_SCALE;

    let total_slope = base_slope + warp_slope + dent_slope + scratch_slope + micro_slope;
    let aniso = clamp(aniso_strength * 0.52 * (1.0 - scratch_m * 0.5), 0.04, 0.40);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(linear_to_srgb(albedo), rough);
    out.normal_height = vec4<f32>(
        clamp(total_slope * NORMAL_PACK_SCALE, vec2<f32>(-1.0), vec2<f32>(1.0)) * (127.0 / 255.0) + 128.0 / 255.0,
        1.0,
        clamp(wc.height, 0.0, 1.0)
    );
    out.aniso_data = vec4<f32>(0.5, wc.pore_ao, aniso, smooth_mask);
    return out;
}

// ==========================================
// 2. 轻量运行时：纯物体空间三平面查表（零程序化噪声/循环）
// ==========================================

const MATERIAL_MODEL = MODEL_PAINT;

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let Ng = input.normal;
    let uv = material_coords(input, params, GRAIN_REPEAT_M);
    let p = uv.p;
    let dpx = uv.dx;
    let dpy = uv.dy;

    let w_raw = pow(abs(Ng), vec3<f32>(12.0));
    let w_norm = w_raw / max(w_raw.x + w_raw.y + w_raw.z, 0.0001);
    let w_cut = w_norm * smoothstep(vec3<f32>(0.0001), vec3<f32>(0.001), w_norm);
    let w = w_cut / max(w_cut.x + w_cut.y + w_cut.z, 0.0001);

    let gx_obj = vec3<f32>(1.0, 0.0, 0.0) - Ng * Ng.x;
    let gy_obj = vec3<f32>(0.0, 1.0, 0.0) - Ng * Ng.y;
    let gz_obj = vec3<f32>(0.0, 0.0, 1.0) - Ng * Ng.z;

    var ar = vec4<f32>(0.0);
    var ad = vec4<f32>(0.0);
    var dn_obj = vec3<f32>(0.0);

    if (w.x > 0.0) {
        let uv_x = vec2<f32>(p.z, p.y);
        let dx_x = vec2<f32>(dpx.z, dpx.y);
        let dy_x = vec2<f32>(dpy.z, dpy.y);
        let nh_x = textureSampleGrad(wood_normal_tex, wood_sampler, uv_x, dx_x, dy_x);
        let s_x = (nh_x.xy * 255.0 - 128.0) / (127.0 * NORMAL_PACK_SCALE);
        ar += textureSampleGrad(wood_tex, wood_sampler, uv_x, dx_x, dy_x) * w.x;
        ad += textureSampleGrad(wood_aniso_tex, wood_sampler, uv_x, dx_x, dy_x) * w.x;
        dn_obj += (gz_obj * s_x.x + gy_obj * s_x.y) * w.x;
    }
    if (w.y > 0.0) {
        let uv_y = vec2<f32>(p.x, p.z);
        let dx_y = vec2<f32>(dpx.x, dpx.z);
        let dy_y = vec2<f32>(dpy.x, dpy.z);
        let nh_y = textureSampleGrad(wood_normal_tex, wood_sampler, uv_y, dx_y, dy_y);
        let s_y = (nh_y.xy * 255.0 - 128.0) / (127.0 * NORMAL_PACK_SCALE);
        ar += textureSampleGrad(wood_tex, wood_sampler, uv_y, dx_y, dy_y) * w.y;
        ad += textureSampleGrad(wood_aniso_tex, wood_sampler, uv_y, dx_y, dy_y) * w.y;
        dn_obj += (gx_obj * s_y.x + gz_obj * s_y.y) * w.y;
    }
    if (w.z > 0.0) {
        let uv_z = vec2<f32>(p.x, p.y);
        let dx_z = vec2<f32>(dpx.x, dpx.y);
        let dy_z = vec2<f32>(dpy.x, dpy.y);
        let nh_z = textureSampleGrad(wood_normal_tex, wood_sampler, uv_z, dx_z, dy_z);
        let s_z = (nh_z.xy * 255.0 - 128.0) / (127.0 * NORMAL_PACK_SCALE);
        ar += textureSampleGrad(wood_tex, wood_sampler, uv_z, dx_z, dy_z) * w.z;
        ad += textureSampleGrad(wood_aniso_tex, wood_sampler, uv_z, dx_z, dy_z) * w.z;
        dn_obj += (gx_obj * s_z.x + gy_obj * s_z.y) * w.z;
    }

    let t_lat = vec3<f32>(Ng.z, 0.0, -Ng.x);
    let sgn = select(-1.0, 1.0, dot(gx_obj, t_lat) >= 0.0);
    let tu_obj = normalize(t_lat * (1.0 - w.y) + gx_obj * (sgn * w.y) + vec3<f32>(1e-5, 0.0, 0.0));

    let albedo = srgb_to_linear(clamp(ar.rgb, vec3<f32>(0.0), vec3<f32>(1.0)));
    let N = normalize(Ng + dn_obj);
    let T_s = normalize((tu_obj - N * dot(tu_obj, N)) + vec3<f32>(1e-5, 0.0, 0.0));

    let pore_ao = ad.g;
    let aniso = ad.b;
    let smooth_mask = ad.a;

    var surface = material_surface(params, Ng, albedo, ar.a, N, T_s);
    surface.anisotropy = aniso;
    surface.ao = pore_ao;
    surface.specular_ao = clamp(mix(0.45, 1.0, smooth_mask) * pore_ao, 0.35, 1.0);
    surface.specular_mask = clamp((0.18 + 0.82 * smooth_mask) * SEALER_SHEEN_STRENGTH, 0.08, 0.85);
    return surface;
}
