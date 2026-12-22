// #include "_grout.wgsl"
// materials/tile/glazed_wall_tile.wgsl — 纯色釉面墙砖（含砖缝几何、微倒角、单砖微倾与微弱使用痕迹）
// 物理工艺层级：
//   1. tile_grid   : 矩形墙砖分格 + 哑光水泥填缝槽 + 施釉边缘微倒角 + 单砖随机微倾与批次色差
//   2. kiln_warp   : 坯体压制与烧制产生的极低频微翘
//   3. orange_peel : 高温熔融釉浆流平残留的中频橘皮波纹（打弯矩形灯光直边）
//   4. dimples     : 釉面气泡破开后未完全填平的浅碗状愈合酒窝（细腻浅凹）
//   5. wear        : 极轻微擦拭水雾痕迹与填缝边缘微积灰

// ==========================================
// 1. 釉面高度场与 MRT 无缝烘焙（2048×2048 + 12 级 Mipmap）
// ==========================================

// 无缝周期浅碗状愈合酒窝（模拟釉泡破开未完全流平）
fn tile_dimples(uv: vec2<f32>, scale: f32, prob: f32, seed: f32) -> f32 {
    let p = uv * scale;
    let i = floor(p);
    let f = fract(p);

    var d_sum: f32 = 0.0;
    for (var y: i32 = -1; y <= 1; y++) {
        for (var x: i32 = -1; x <= 1; x++) {
            let off = vec2<f32>(f32(x), f32(y));
            let cell = wrap_cell(i + off, scale);
            let rnd = dh_hash21(cell + vec2<f32>(seed, seed * 1.73));
            if (rnd > prob) { continue; }
            let center = off + dh_hash22(cell + vec2<f32>(13.7, 41.3)) * 0.56 + 0.22;
            let rel = f - center;
            // 轻微椭圆形变（受烧制流平重力影响）
            let stretch = mix(0.85, 1.25, fract(rnd * 29.1));
            let ang = fract(rnd * 73.7) * 6.2831853;
            let ca = cos(ang); let sa = sin(ang);
            let r_p = vec2<f32>(rel.x * ca - rel.y * sa, (rel.x * sa + rel.y * ca) * stretch);
            let r = mix(0.085, 0.20, fract(rnd * 53.3));
            let depth = mix(0.35, 1.0, pow(fract(rnd * 91.7), 1.3));
            let g = exp(-dot(r_p, r_p) / (r * r));
            d_sum += g * depth;
        }
    }
    return clamp(d_sum, 0.0, 1.6);
}

fn glaze_height(uv: vec2<f32>) -> f32 {
    // 1) 坯体极低频窑变微翘
    let warp_u = tile_fbm(uv + vec2<f32>(0.11, 0.37), 2.0) - 0.47;
    let warp_v = tile_fbm(uv + vec2<f32>(0.63, 0.19), 3.0) - 0.47;
    let kiln_warp = (warp_u * 0.65 + warp_v * 0.35) * 0.42;

    // 2) 中频熔融釉面橘皮波纹（主控矩形灯边波浪起伏）
    let flow_warp = vec2<f32>(warp_u, warp_v) * 0.06;
    let p1 = tile_noise(uv + flow_warp + vec2<f32>(0.23, 0.71), 14.0) - 0.5;
    let p2 = tile_noise(uv + flow_warp * 1.4 + vec2<f32>(0.81, 0.17), 26.0) - 0.5;
    let orange_peel = p1 * 0.145 + p2 * 0.062;

    // 3) 愈合气泡酒窝（缩小半径、提高密度，呈细腻针尖级浅凹坑）
    let dimple_big = tile_dimples(uv, 18.0, 0.36, 17.3) * 0.028;
    let dimple_sml = tile_dimples(uv + vec2<f32>(0.31, 0.57), 36.0, 0.30, 43.9) * 0.014;

    return 0.5 + kiln_warp + orange_peel - dimple_big - dimple_sml;
}

const TILE_COLS: f32 = 3.0;          // 无缝平铺横向砖数（整数）
const TILE_ROWS: f32 = 6.0;          // 无缝平铺纵向砖数（经典 2:1 长条墙砖）
const TILE_PITCH_M = 0.300; // Center to center, including the joint.
const GROUT_HALF_W = 0.003 * 0.5 / TILE_PITCH_M;
const BEVEL_W = 0.005 / TILE_PITCH_M;

fn eval_tile_joint(uv: vec2<f32>) -> TileJoint {
    let g = uv * vec2<f32>(TILE_COLS, TILE_ROWS);
    let id_x = floor(g.x) - TILE_COLS * floor(floor(g.x) / TILE_COLS);
    let id_y = floor(g.y) - TILE_ROWS * floor(floor(g.y) / TILE_ROWS);
    let f = fract(g);

    // 换算到等距物理比例（长条砖 X:Y = 2:1，保持横竖砖缝视觉等宽）
    let d_x_raw = min(f.x, 1.0 - f.x);
    let d_y_raw = min(f.y, 1.0 - f.y) * (TILE_COLS / TILE_ROWS);

    // 实拍海绵擦缝产生的微锯齿不规则边缘扰动（打破死板直线，且横竖独立避免十字交叉错位）
    let j_x = (tile_noise(uv + vec2<f32>(0.13, 0.37), 110.0) - 0.5) * 0.0013
            + (tile_noise(uv + vec2<f32>(0.61, 0.19), 290.0) - 0.5) * 0.0009;
    let j_y = (tile_noise(uv + vec2<f32>(0.47, 0.11), 110.0) - 0.5) * 0.0013
            + (tile_noise(uv + vec2<f32>(0.23, 0.83), 290.0) - 0.5) * 0.0009;
    let d_x = max(d_x_raw + j_x, 0.0);
    let d_y = max(d_y_raw + j_y, 0.0);
    let d_min = min(d_x, d_y);

    let in_gx = 1.0 - smoothstep(GROUT_HALF_W - 0.0013, GROUT_HALF_W + 0.0013, d_x);
    let in_gy = 1.0 - smoothstep(GROUT_HALF_W - 0.0013, GROUT_HALF_W + 0.0013, d_y);
    let grout_mask = max(in_gx, in_gy);

    // 连续平滑倒角（按 X/Y 各自距离独立计算再相加，彻底消除十字路口 45° 硬折缝与重叠）
    let bx_t = clamp((d_x - GROUT_HALF_W) / BEVEL_W, 0.0, 1.0);
    let by_t = clamp((d_y - GROUT_HALF_W) / BEVEL_W, 0.0, 1.0);
    let bx_amt = (1.0 - smoothstep(0.0, 1.0, bx_t)) * (1.0 - grout_mask);
    let by_amt = (1.0 - smoothstep(0.0, 1.0, by_t)) * (1.0 - grout_mask);
    let sx = select(1.0, -1.0, f.x < 0.5) * bx_amt * 0.045;
    let sy = select(1.0, -1.0, f.y < 0.5) * by_amt * 0.045;

    let bevel_t = clamp((d_min - GROUT_HALF_W) / BEVEL_W, 0.0, 1.0);
    let bevel_ao = mix(0.80, 1.0, smoothstep(0.0, 0.85, bevel_t));

    // 砖缝横截面位置：-1.0 = 上/左砖边缘, 0.0 = 砖缝正中心, +1.0 = 下/右砖边缘
    // （修复之前在 f=0/1 缝中心画黑线导致两块砖看起来“挨一起”的问题）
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

    // 海绵擦缝后残留在砖缝外缘的一层极浅砂浆薄雾
    let smudge_n = tile_fbm(uv + vec2<f32>(0.27, 0.71), 48.0);
    let edge_smudge = (1.0 - smoothstep(0.0, 0.55, bevel_t)) * (1.0 - grout_mask) * smoothstep(0.35, 0.72, smudge_n);
    return TileJoint(grout_mask, vec2<f32>(sx, sy), bevel_ao, vec2<f32>(id_x, id_y), grout_u_x, grout_u_y, d_x, d_y, edge_smudge);
}

const NORMAL_PACK_SCALE: f32 = 16.0; // 放大 16 倍存入 8-bit 法线贴图，消除柔缓釉面的量化色带/等高线边界

@fragment
fn fs_bake(@location(0) uv: vec2<f32>) -> BakeOutput {
    let h = glaze_height(uv);
    let tj = eval_tile_joint(uv);

    // 单砖随机微倾（轻微且自然，避免相邻瓷砖反光错位过猛）
    let tilt_rnd = dh_hash22(tj.tile_id + vec2<f32>(11.7, 29.3)) - 0.5;
    let tile_tilt = tilt_rnd * 0.0045 * (1.0 - tj.grout_mask);

    // 中心差分求平滑精确的釉面法线（放大存入 Rgba8Unorm，等效 ~12-bit 精度）
    let eps = 0.0012;
    let hx = glaze_height(uv + vec2<f32>(eps, 0.0)) - glaze_height(uv - vec2<f32>(eps, 0.0));
    let hy = glaze_height(uv + vec2<f32>(0.0, eps)) - glaze_height(uv - vec2<f32>(0.0, eps));
    let normal_scale = 0.0055;
    var nx = clamp(-hx / (2.0 * eps) * normal_scale, -0.45, 0.45);
    var ny = clamp(-hy / (2.0 * eps) * normal_scale, -0.45, 0.45);

    // 叠加单砖微倾与砖边圆润微倒角
    nx = nx * (1.0 - tj.grout_mask) + tile_tilt.x + tj.bevel_slope.x;
    ny = ny * (1.0 - tj.grout_mask) + tile_tilt.y + tj.bevel_slope.y;

    // 仅在非砖缝区域使用柔和釉面法线（避免粗砂浆法线被 NORMAL_PACK_SCALE=16 裁切削平！）
    nx = nx * (1.0 - tj.grout_mask);
    ny = ny * (1.0 - tj.grout_mask);

    // 纯色浅暖灰白釉面坯体 + 单砖极轻微窑变批次色差
    let thickness_n = tile_fbm(uv + vec2<f32>(0.29, 0.61), 3.0) - 0.47;
    let batch_lum = 0.975 + dh_hash21(tj.tile_id + vec2<f32>(5.1, 17.9)) * 0.05;
    let batch_warm = (dh_hash21(tj.tile_id + vec2<f32>(23.4, 7.2)) - 0.5) * 0.02;
    let batch_tint = vec3<f32>(1.0 + batch_warm, 1.0, 1.0 - batch_warm) * batch_lum;
    var tile_col = srgb_to_linear(vec3<f32>(0.76, 0.75, 0.72)) * batch_tint * (1.0 + thickness_n * 0.03);

    // 微弱使用痕迹：极轻擦拭雾膜 + 轻微砖缝边缘阴影（保持瓷砖洁净）
    let wipe_n = tile_fbm(uv + vec2<f32>(0.41, 0.13), 5.0);
    let wipe_mask = smoothstep(0.42, 0.64, wipe_n);
    let edge_dust = (1.0 - tj.bevel_ao) * (0.65 + 0.35 * wipe_n);
    tile_col *= 1.0 - edge_dust * 0.07;
    tile_col *= 1.0 - wipe_mask * 0.025;
    let smudge_col = srgb_to_linear(vec3<f32>(0.72, 0.71, 0.68));
    tile_col = mix(tile_col, smudge_col, tj.edge_smudge * 0.15);

    // 连续欧氏距离：填缝内任意点到最近瓷砖边缘/角点的真实距离（彻底消除十字交界处方形硬边界！）
    let dx_in = max(GROUT_HALF_W - tj.d_x, 0.0);
    let dy_in = max(GROUT_HALF_W - tj.d_y, 0.0);
    let dist_from_lip = length(vec2<f32>(dx_in, dy_in)) / GROUT_HALF_W; // 0 = 砖边/角点, 1 = 缝中, 1.41 = 十字中心

    // 洁净但略低于瓷砖亮度的暖白水泥砂浆（避免缝心比瓷砖还白、发平）
    let g_sand_1 = tile_noise(uv + vec2<f32>(0.37, 0.81), 320.0);
    let g_sand_2 = tile_noise(uv + vec2<f32>(0.13, 0.61), 680.0);
    let grout_grain = 0.945 + 0.065 * g_sand_1 + 0.045 * g_sand_2;

    // 紧贴砖边的浅凹槽阴影（白水泥槽内有漫反射反弹，避免发黑发脏）
    let depth_ao_var = 0.80 + 0.40 * tile_noise(uv + vec2<f32>(0.53, 0.29), 42.0);
    let lip_shadow = mix(clamp(0.74 / depth_ao_var, 0.68, 0.88), 1.0, smoothstep(0.0, 0.46 + 0.18 * (depth_ao_var - 0.80), dist_from_lip));
    var grout_col = srgb_to_linear(vec3<f32>(0.73, 0.72, 0.69)) * grout_grain * lip_shadow;
    let age = tile_noise(uv + vec2f(0.17, 0.73), 4.0);
    grout_col *= mix(vec3f(1), vec3f(0.85, 0.82, 0.76), smoothstep(0.38, 0.76, age));
    let warp = tile_noise(uv + vec2f(0.39, 0.25), 4.0);
    let film = smoothstep(0.42, 0.76, tile_noise(uv + vec2f(0.32, -0.24) * warp, 3.0));
    let drops = saturate(eval_water_drop(uv, 20.0, 0.38, vec2f(3.1, 7.7))
                       + eval_water_drop(uv, 38.0, 0.28, vec2f(19.4, 2.3)));
    let scratches = saturate(eval_straight_scratch(uv, 12.0, 0.42, vec2f(5.2, 13.9))
                           + eval_straight_scratch(uv, 22.0, 0.30, vec2f(29.1, 4.6)));
    let tint = mix(vec3f(1), vec3f(0.985, 0.98, 0.965), drops * 0.65);
    let worn = tile_col * tint * (1.0 - film * 0.042 - scratches * 0.028);
    let albedo = mix(worn, grout_col, tj.grout_mask);

    // 光滑釉面粗糙度（0.05 ~ 0.14），擦缝雾边微哑，填缝剂极哑光 0.92
    let slope_len = length(vec2<f32>(nx, ny));
    let tile_rough = clamp(0.068 + thickness_n * 0.025 + slope_len * 0.30 + wipe_mask * 0.055 + edge_dust * 0.18 + tj.edge_smudge * 0.22, 0.045, 0.48);
    let rough = mix(min(0.96, tile_rough + film * 0.22 + drops * 0.38 + scratches * 0.36), 0.92, tj.grout_mask);
    let final_h = mix(clamp(h, 0.0, 1.0), 0.05, tj.grout_mask);

    return bake_tile(TILE_CONFIG, uv, tj, albedo, rough, vec2f(nx, ny), final_h);
}

fn eval_water_drop(uv: vec2<f32>, cells: f32, prob: f32, seed: vec2<f32>) -> f32 {
    let p = uv * cells;
    let i = floor(p);
    let f = fract(p);
    let r = dh_hash21(i + seed);
    if (r < 1.0 - prob) { return 0.0; }
    let j = dh_hash22(i + seed + vec2<f32>(11.3, 29.7));
    let center = 0.22 + j * 0.56;
    var dv = f - center;
    // 墙面水滴受重力轻微竖向拉长
    dv.y *= 0.80;
    let ang = atan2(dv.y, dv.x);
    let ph1 = dh_hash21(i + seed + vec2<f32>(17.1, 3.3)) * 6.28318;
    let ph2 = dh_hash21(i + seed + vec2<f32>(5.7, 43.9)) * 6.28318;
    // 轻微不规则有机边缘，告别死板正圆“O”形环
    let wobble = 1.0 + 0.18 * sin(ang * 2.0 + ph1) + 0.11 * cos(ang * 3.0 + ph2);
    let dist = length(dv) / wobble;
    let rad = mix(0.052, 0.125, dh_hash21(i + seed + vec2<f32>(41.2, 7.5)));
    // 重力导致水垢在底部略微积聚，顶部极淡
    let bottom_bias = smoothstep(-rad, rad, dv.y) * 0.65 + 0.35;
    let body = (1.0 - smoothstep(0.0, rad * 1.02, dist)) * 0.38;
    let rim = (1.0 - smoothstep(0.0, rad * 0.32, abs(dist - rad * 0.86))) * 0.55 * bottom_bias;
    return clamp(body + rim, 0.0, 1.0) * (0.50 + 0.50 * r);
}

fn eval_straight_scratch(uv: vec2<f32>, cells: f32, prob: f32, seed: vec2<f32>) -> f32 {
    let p = uv * cells;
    let i = floor(p);
    let f = fract(p) - 0.5;
    let r = dh_hash21(i + seed);
    if (r < 1.0 - prob) { return 0.0; }
    let ang = dh_hash21(i + seed + vec2<f32>(17.4, 5.1)) * 6.28318;
    let ca = cos(ang);
    let sa = sin(ang);
    let local = vec2<f32>(f.x * ca - f.y * sa, f.x * sa + f.y * ca);
    let half_len = mix(0.24, 0.46, dh_hash21(i + seed + vec2<f32>(3.9, 53.2)));
    let off = (dh_hash21(i + seed + vec2<f32>(27.1, 13.8)) - 0.5) * 0.26;
    let d_along = abs(local.x) / half_len;
    let d_perp = abs(local.y - off);
    let w = 0.022;
    let along_fade = 1.0 - smoothstep(0.65, 1.0, d_along);
    let perp_line = 1.0 - smoothstep(0.0, w, d_perp);
    return perp_line * along_fade * (0.55 + 0.45 * dh_hash21(i + seed + vec2<f32>(61.7, 9.3)));
}

const MATERIAL_MODEL = MODEL_GLAZE;
const TILE_CONFIG = TileConfig(TILE_PITCH_M * TILE_COLS, GROUT_HALF_W, NORMAL_PACK_SCALE, true);

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    return evaluate_tile(TILE_CONFIG, input, params);
}
