// #include "_grout.wgsl"
// =========================================================================
// shaders/materials/tile/matte_speckled_strip_tile.wgsl
// 哑光灰色通体麻点条形砖（外墙/楼梯间墙裙通体条砖）
//
// 物理制作过程：
//   1. 干压/挤出细长条形通体坯体（~1:4 比例），直角微倒边，无亮面釉层
//   2. 坯料混入天然黑色/深灰铁矿砂粒，烧结后呈双尺度不规则麻点与轻微晕边
//   3. 表面具干爽哑光的细陶微粒肌理与轻微窑变批次色差
//   4. 宽而粗的深凹灰水泥砂浆勾缝（含粗砂粒、抹缝起伏、砖边残余薄灰）
//   5. 烘焙砂浆坡度和砖唇方向，按实时光照计算遮挡
// =========================================================================

// ==========================================
// 1. 周期无缝噪声与烧结铁矿麻点（Bake 阶段）
// ==========================================

// 周期性不规则烧结铁矿麻点（双尺度：密微点 + 疏粗斑，带轻微烧结晕边）
fn eval_speck_layer(uv: vec2<f32>, cells: f32, prob: f32, r_min: f32, r_max: f32, seed: vec2<f32>) -> vec2<f32> {
    let p = uv * cells;
    let i = floor(p);
    let f = fract(p);

    let i_wrap = i - cells * floor(i / cells);
    let rnd_p = dh_hash21(i_wrap + seed);
    if (rnd_p < 1.0 - prob) {
        return vec2<f32>(0.0, 0.0);
    }

    let j = dh_hash22(i_wrap + seed + vec2<f32>(13.7, 41.3));
    let center = 0.22 + j * 0.56;
    let dv = f - center;
    // 轻微拉伸与角度随机，避免完美圆点
    let ang = dh_hash21(i_wrap + seed + vec2<f32>(5.9, 27.1)) * 6.28318;
    let ca = cos(ang);
    let sa = sin(ang);
    let rot_d = vec2<f32>(dv.x * ca - dv.y * sa, (dv.x * sa + dv.y * ca) * (0.72 + j.x * 0.55));
    let dist = length(rot_d);

    let radius = mix(r_min, r_max, dh_hash21(i_wrap + seed + vec2<f32>(71.2, 3.8)));
    let core = 1.0 - smoothstep(radius * 0.48, radius, dist);
    let halo = (1.0 - smoothstep(radius * 0.7, radius * 2.1, dist)) * 0.28;
    let shade = 0.55 + 0.45 * dh_hash21(i_wrap + seed + vec2<f32>(19.4, 63.1));
    return vec2<f32>(core * shade, halo * shade);
}

const TILE_COLS: f32 = 2.0;          // 无缝平铺横向砖数
const TILE_ROWS: f32 = 8.0;          // 无缝平铺纵向砖数（1:4 比例条形砖）
const TILE_PITCH_M = 0.240; // Center to center, including the joint.
const GROUT_HALF_W = 0.007 * 0.5 / TILE_PITCH_M;
const BEVEL_W = 0.002 / TILE_PITCH_M;

fn eval_tile_joint(uv: vec2<f32>, footprint: vec2<f32>) -> TileJoint {
    let g = uv * vec2<f32>(TILE_COLS, TILE_ROWS);
    let id_x = floor(g.x) - TILE_COLS * floor(floor(g.x) / TILE_COLS);
    let id_y = floor(g.y) - TILE_ROWS * floor(floor(g.y) / TILE_ROWS);
    let f = fract(g);

    // 换算到等距物理比例（X:Y = 4:1，保证横竖灰缝等宽）
    let d_x_raw = min(f.x, 1.0 - f.x);
    let d_y_raw = min(f.y, 1.0 - f.y) * (TILE_COLS / TILE_ROWS);

    // 水泥粗勾缝轻微不规则锯齿边缘
    let j_x = (tile_noise(uv + vec2<f32>(0.13, 0.37), 84.0) - 0.5) * 0.0022
            + (tile_noise(uv + vec2<f32>(0.61, 0.19), 220.0) - 0.5) * 0.0014;
    let j_y = (tile_noise(uv + vec2<f32>(0.47, 0.11), 84.0) - 0.5) * 0.0022
            + (tile_noise(uv + vec2<f32>(0.23, 0.83), 220.0) - 0.5) * 0.0014;
    let d_x = max(d_x_raw + j_x, 0.0);
    let d_y = max(d_y_raw + j_y, 0.0);
    let d_min = min(d_x, d_y);

    // One texel of coverage at bake time.
    let width = max(footprint * TILE_COLS, vec2<f32>(1e-6));
    let in_gx = saturate(0.5 + (GROUT_HALF_W - d_x) / width.x);
    let in_gy = saturate(0.5 + (GROUT_HALF_W - d_y) / width.y);
    let grout_mask = max(in_gx, in_gy);

    // 通体砖直角微倒边
    let bx_t = clamp((d_x - GROUT_HALF_W) / BEVEL_W, 0.0, 1.0);
    let by_t = clamp((d_y - GROUT_HALF_W) / BEVEL_W, 0.0, 1.0);
    let bx_amt = (1.0 - smoothstep(0.0, 1.0, bx_t)) * (1.0 - grout_mask);
    let by_amt = (1.0 - smoothstep(0.0, 1.0, by_t)) * (1.0 - grout_mask);
    let sx = select(1.0, -1.0, f.x < 0.5) * bx_amt * 0.22;
    let sy = select(1.0, -1.0, f.y < 0.5) * by_amt * 0.22;

    let bevel_t = clamp((d_min - GROUT_HALF_W) / BEVEL_W, 0.0, 1.0);
    let bevel_ao = mix(0.91, 1.0, smoothstep(0.0, 0.90, bevel_t));

    // 砖缝横截面位置 (-1 = 左/上砖唇, 0 = 缝中心, +1 = 右/下砖唇)
    let grout_u_x = clamp(select(
        -((1.0 - f.x) / GROUT_HALF_W),
        f.x / GROUT_HALF_W,
        f.x < 0.5
    ), -1.0, 1.0);
    let grout_u_y = clamp(select(
        -((1.0 - f.y) * (TILE_COLS / TILE_ROWS) / GROUT_HALF_W),
        f.y * (TILE_COLS / TILE_ROWS) / GROUT_HALF_W,
        f.y < 0.5
    ), -1.0, 1.0);

    // 勾缝抹灰后残留在砖边的轻微水泥浮灰
    let smudge_n = tile_fbm(uv + vec2<f32>(0.27, 0.71), 40.0);
    let edge_smudge = (1.0 - smoothstep(0.0, 1.8, (d_min - GROUT_HALF_W) / 0.012)) * (1.0 - grout_mask) * smoothstep(0.32, 0.72, smudge_n);
    return TileJoint(grout_mask, vec2<f32>(sx, sy), bevel_ao, vec2<f32>(id_x, id_y), grout_u_x, grout_u_y, d_x, d_y, edge_smudge);
}

fn body_height(uv: vec2<f32>) -> f32 {
    let macro_warp = (tile_fbm(uv + vec2<f32>(0.17, 0.43), 4.0) - 0.5) * 0.04;
    let fine_clay = (tile_noise(uv + vec2<f32>(0.31, 0.67), 180.0) - 0.5) * 0.025
                  + (tile_noise(uv + vec2<f32>(0.73, 0.19), 420.0) - 0.5) * 0.018;
    return 0.5 + macro_warp + fine_clay;
}

const NORMAL_PACK_SCALE: f32 = 4.0;

@fragment
fn fs_bake(@location(0) uv: vec2<f32>) -> BakeOutput {
    let h = body_height(uv);
    let tj = eval_tile_joint(uv, fwidth(uv));

    // 单砖轻微窑变倾角（压制/贴装误差）
    let tilt_rnd = dh_hash22(tj.tile_id + vec2<f32>(11.7, 29.3)) - 0.5;
    let tile_tilt = tilt_rnd * 0.014 * (1.0 - tj.grout_mask);

    let eps = 0.0009;
    let hx = body_height(uv + vec2<f32>(eps, 0.0)) - body_height(uv - vec2<f32>(eps, 0.0));
    let hy = body_height(uv + vec2<f32>(0.0, eps)) - body_height(uv - vec2<f32>(0.0, eps));
    let normal_scale = 0.0042;
    var nx = clamp(-hx / (2.0 * eps) * normal_scale, -0.45, 0.45);
    var ny = clamp(-hy / (2.0 * eps) * normal_scale, -0.45, 0.45);

    nx = (nx * (1.0 - tj.grout_mask) + tile_tilt.x + tj.bevel_slope.x) * (1.0 - tj.grout_mask);
    ny = (ny * (1.0 - tj.grout_mask) + tile_tilt.y + tj.bevel_slope.y) * (1.0 - tj.grout_mask);

    // 坯体中性浅灰 + 单砖极轻微批次色差 + 干压粉质肌理
    let cloud_n = tile_fbm(uv + vec2<f32>(0.29, 0.61), 6.0) - 0.5;
    let sand_n = tile_noise(uv + vec2<f32>(0.51, 0.17), 260.0) - 0.5;
    let batch_lum = 0.955 + dh_hash21(tj.tile_id + vec2<f32>(5.1, 17.9)) * 0.085;
    let batch_warm = (dh_hash21(tj.tile_id + vec2<f32>(23.4, 7.2)) - 0.5) * 0.025;
    let batch_tint = vec3<f32>(1.0 + batch_warm, 1.0, 1.0 - batch_warm) * batch_lum;
    var tile_col = srgb_to_linear(vec3<f32>(0.41, 0.40, 0.38)) * batch_tint * (1.0 + cloud_n * 0.06 + sand_n * 0.045);

    // 混料烧结黑色/深灰铁矿麻点（密细点 + 疏粗斑 + 极细白石英点）
    let sp_sml = eval_speck_layer(uv, 72.0, 0.34, 0.055, 0.13, vec2<f32>(3.1, 11.7));
    let sp_mid = eval_speck_layer(uv, 38.0, 0.24, 0.042, 0.105, vec2<f32>(17.3, 5.9));
    let sp_big = eval_speck_layer(uv, 20.0, 0.16, 0.036, 0.088, vec2<f32>(31.5, 23.1));
    let sp_dark = clamp(sp_sml.x + sp_mid.x * 1.1 + sp_big.x * 1.2, 0.0, 1.0);
    let sp_halo = clamp(sp_sml.y + sp_mid.y + sp_big.y, 0.0, 1.0);
    let speck_col = srgb_to_linear(vec3<f32>(0.08, 0.08, 0.075));
    let halo_col = srgb_to_linear(vec3<f32>(0.29, 0.285, 0.27));
    tile_col = mix(tile_col, halo_col, sp_halo * 0.50);
    tile_col = mix(tile_col, speck_col, sp_dark * 0.92);

    // 极少量微小白石英粒（增加天然坯料真实感）
    let sp_wht = eval_speck_layer(uv, 52.0, 0.06, 0.04, 0.085, vec2<f32>(43.2, 19.8));
    tile_col = mix(tile_col, srgb_to_linear(vec3<f32>(0.58, 0.57, 0.54)), sp_wht.x * 0.40);

    // 砖边轻度水泥浮灰与边缘微弱暗角
    tile_col *= tj.bevel_ao;
    let mortar_dust_col = srgb_to_linear(vec3<f32>(0.42, 0.405, 0.375));
    tile_col = mix(tile_col, mortar_dust_col, tj.edge_smudge * 0.20);

    // 连续欧氏距离：消除十字交界方形硬边界
    let dx_in = max(GROUT_HALF_W - tj.d_x, 0.0);
    let dy_in = max(GROUT_HALF_W - tj.d_y, 0.0);
    let dist_from_lip = length(vec2<f32>(dx_in, dy_in)) / GROUT_HALF_W;

    // 浅凹偏暖灰水泥砂浆基底（与砖体色调和谐统一，避免过深发黑）
    let g_s1 = tile_noise(uv + vec2<f32>(0.37, 0.81), 220.0);
    let g_s2 = tile_noise(uv + vec2<f32>(0.13, 0.61), 520.0);
    let g_mott = tile_fbm(uv + vec2<f32>(0.59, 0.23), 24.0) - 0.5;
    let grout_grain = 0.93 + 0.09 * g_s1 + 0.06 * g_s2 + g_mott * 0.08;
    let depth_ao_var = 0.85 + 0.30 * tile_noise(uv + vec2<f32>(0.53, 0.29), 34.0);
    let lip_shadow = mix(clamp(0.80 / depth_ao_var, 0.76, 0.92), 1.0, smoothstep(0.0, 0.52, dist_from_lip));
    let grout_col = srgb_to_linear(vec3<f32>(0.40, 0.385, 0.355)) * grout_grain * lip_shadow;

    let albedo = mix(tile_col, grout_col, tj.grout_mask);

    // 全哑光粗糙度：坯体 ~0.82，铁斑略玻璃化 ~0.64，粗水泥砂浆 ~0.95
    let tile_rough = clamp(0.82 + cloud_n * 0.06 + sand_n * 0.05 - sp_dark * 0.18 + tj.edge_smudge * 0.08, 0.58, 0.94);
    let rough = mix(tile_rough, 0.95, tj.grout_mask);
    let final_h = mix(clamp(h, 0.0, 1.0), 0.04, tj.grout_mask);

    let clay = mortar_pair(uv, 520.0 * TILE_CONFIG.repeat_m, vec4f(2.1, 9.4, 14.3, 3.8));
    let slope = vec2f(nx, ny) + clay * 0.085 * (1.0 - tj.grout_mask);
    return bake_tile(TILE_CONFIG, uv, tj, albedo, rough, slope, final_h);
}

const MATERIAL_MODEL = MODEL_MATTE;
const TILE_CONFIG = TileConfig(TILE_PITCH_M * TILE_COLS, GROUT_HALF_W, NORMAL_PACK_SCALE, false);

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    return evaluate_tile(TILE_CONFIG, input, params);
}
