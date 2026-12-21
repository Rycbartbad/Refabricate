// materials/tile/glazed_wall_tile.wgsl — 纯色釉面墙砖（含砖缝几何、微倒角、单砖微倾与微弱使用痕迹）
// 物理工艺层级：
//   1. tile_grid   : 矩形墙砖分格 + 哑光水泥填缝槽 + 施釉边缘微倒角 + 单砖随机微倾与批次色差
//   2. kiln_warp   : 坯体压制与烧制产生的极低频微翘
//   3. orange_peel : 高温熔融釉浆流平残留的中频橘皮波纹（打弯矩形灯光直边）
//   4. dimples     : 釉面气泡破开后未完全填平的浅碗状愈合酒窝（细腻浅凹）
//   5. wear        : 极轻微擦拭水雾痕迹与填缝边缘微积灰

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
var tile_tex: texture_2d<f32>;
@group(0) @binding(2)
var tile_sampler: sampler;
@group(0) @binding(3)
var tile_normal_tex: texture_2d<f32>;
@group(0) @binding(4)
var tile_aniso_tex: texture_2d<f32>;

// #include "core/noise.wgsl"
// #include "core/pbr.wgsl"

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

struct BakeOutput {
    @location(0) albedo_rough: vec4<f32>,
    @location(1) normal_height: vec4<f32>,
    @location(2) aniso_data: vec4<f32>,
};

const TILE_COLS: f32 = 3.0;          // 无缝平铺横向砖数（整数）
const TILE_ROWS: f32 = 6.0;          // 无缝平铺纵向砖数（经典 2:1 长条墙砖）
const GROUT_HALF_W: f32 = 0.0058;    // 填缝半宽（更纤细真实的墙砖砖缝）
const BEVEL_W: f32 = 0.018;          // 砖边施釉圆润微倒角宽度

struct TileJoint {
    grout_mask: f32,
    bevel_slope: vec2<f32>,
    bevel_ao: f32,
    tile_id: vec2<f32>,
    grout_u_x: f32,    // 竖向砖缝横截面位置 (-1..1)
    grout_u_y: f32,    // 横向砖缝横截面位置 (-1..1)
    in_gx: f32,        // 是否位于竖向砖缝内 (0..1)
    in_gy: f32,        // 是否位于横向砖缝内 (0..1)
    d_x: f32,          // 距竖向砖缝中心距离
    d_y: f32,          // 距横向砖缝中心距离
    edge_smudge: f32,  // 擦缝海绵残留在砖边微倒角处的薄砂浆雾
};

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
    return TileJoint(grout_mask, vec2<f32>(sx, sy), bevel_ao, vec2<f32>(id_x, id_y), grout_u_x, grout_u_y, in_gx, in_gy, d_x, d_y, edge_smudge);
}

const NORMAL_PACK_SCALE: f32 = 16.0; // 放大 16 倍存入 8-bit 法线贴图，消除柔缓釉面的量化色带/等高线边界

@fragment
fn fs_bake(in: VertexOutput) -> BakeOutput {
    let uv = in.uv;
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
    // 填缝剂的粗糙砂粒凹凸法线移至 fs_main 全精度实时计算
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
    let albedo = mix(tile_col, grout_col, tj.grout_mask);

    // 光滑釉面粗糙度（0.05 ~ 0.14），擦缝雾边微哑，填缝剂极哑光 0.92
    let slope_len = length(vec2<f32>(nx, ny));
    let tile_rough = clamp(0.068 + thickness_n * 0.025 + slope_len * 0.30 + wipe_mask * 0.055 + edge_dust * 0.18 + tj.edge_smudge * 0.22, 0.045, 0.48);
    let rough = mix(tile_rough, 0.92, tj.grout_mask);
    let final_h = mix(clamp(h, 0.0, 1.0), 0.05, tj.grout_mask);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(albedo, rough);
    out.normal_height = vec4<f32>(
        clamp(nx * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        clamp(ny * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        1.0,
        final_h
    );
    out.aniso_data = vec4<f32>(0.5, 1.0, 0.0, 1.0 - tj.grout_mask);
    return out;
}

// ==========================================
// 2. 单材质球预览（带清晰边缘的矩形顶灯反射，检验釉面波浪起伏与酒窝）
// ==========================================

struct Material {
    albedo: vec3<f32>,
    roughness: f32,
    normal_ts: vec3<f32>,
    glaze_mask: f32,
};

fn sample_tile_3d(p: vec3<f32>, n: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> Material {
    let w = pow(abs(n), vec3<f32>(10.0));
    let weights = w / (w.x + w.y + w.z);

    let ar = textureSampleGrad(tile_tex, tile_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(tile_tex, tile_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(tile_tex, tile_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
    let nh = textureSampleGrad(tile_normal_tex, tile_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(tile_normal_tex, tile_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(tile_normal_tex, tile_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
    let ad = textureSampleGrad(tile_aniso_tex, tile_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(tile_aniso_tex, tile_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(tile_aniso_tex, tile_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;

    let nxy = (nh.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;
    let n_ts = normalize(vec3<f32>(nxy.x, nxy.y, 1.0));
    return Material(ar.rgb, ar.a, n_ts, ad.a);
}

// 模拟真实室内清晰的矩形平板灯/灯箱反射（让波浪边和酒窝一目了然）
fn rect_panel_light(rd: vec3<f32>, dir: vec3<f32>, up_hint: vec3<f32>, half_size: vec2<f32>, feather: f32) -> f32 {
    let fwd = normalize(dir);
    let side = normalize(cross(up_hint, fwd));
    let up = cross(fwd, side);
    let z = dot(rd, fwd);
    if (z <= 0.1) { return 0.0; }
    let proj = vec2<f32>(dot(rd, side) / z, dot(rd, up) / z);
    let d = abs(proj) - half_size;
    let box_d = max(d.x, d.y);
    return 1.0 - smoothstep(0.0, feather, box_d);
}

fn tile_env_color(rd: vec3<f32>, rough: f32) -> vec3<f32> {
    let y = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
    let horizon = vec3<f32>(0.28, 0.275, 0.268);
    let zenith  = vec3<f32>(0.15, 0.155, 0.165);
    let ground  = vec3<f32>(0.11, 0.108, 0.104);
    var col = select(
        mix(ground, horizon, pow(y * 2.0, 1.1)),
        mix(horizon, zenith, pow(clamp(rd.y, 0.0, 1.0), 0.7)),
        rd.y >= 0.0
    );

    // 随粗糙度衰减灯箱亮度：rough = 1.0 的漫反射查询不含锐利灯箱，彻底消除哑光填缝剂“银色闪点高光”
    let panel_gain = 1.0 - smoothstep(0.25, 0.85, rough);
    let feather = 0.012 + rough * 0.28;
    let panel1 = rect_panel_light(rd, vec3<f32>(0.42, 0.58, 0.70), vec3<f32>(0.0, 1.0, 0.0), vec2<f32>(0.22, 0.28), feather);
    col += vec3<f32>(2.45, 2.38, 2.22) * panel1 * panel_gain;

    let panel2 = rect_panel_light(rd, vec3<f32>(-0.72, 0.42, 0.55), vec3<f32>(0.0, 1.0, 0.0), vec2<f32>(0.18, 0.34), feather * 1.4);
    col += vec3<f32>(0.95, 1.04, 1.18) * panel2 * panel_gain;

    return col;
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

    // 影棚灰渐变背景 + 底部接触阴影（与 preview/*.png 完全统一）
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

    let tile = 0.65;
    let p_obj = Nrot * tile;
    let dpx = dpdx(p_obj);
    let dpy = dpdy(p_obj);
    // 屏幕空间像素足迹（在 uniform 控制流外计算，用于消除远景与掠射角的摩尔纹/闪烁）
    let px_size = max(length(dpdx(Nrot)), length(dpdy(Nrot)));

    if (hit && t > 0.0) {
        let V = -rd;
        let mat = sample_tile_3d(p_obj, Nrot, dpx, dpy);

        // 统一使用随球体四元数旋转的真实物体切线基 (Tu, Tv)，确保釉面波形、倒角与砖缝方向完全一致
        let is_x = abs(Nrot.x) >= abs(Nrot.y) && abs(Nrot.x) >= abs(Nrot.z);
        let is_y = !is_x && abs(Nrot.y) >= abs(Nrot.z);
        let uv_dom = select(select(p_obj.xy, p_obj.xz, is_y), p_obj.zy, is_x);
        let obj_u = select(select(vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(1.0, 0.0, 0.0), is_y), vec3<f32>(0.0, 0.0, 1.0), is_x);
        let obj_v = select(select(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(0.0, 0.0, 1.0), is_y), vec3<f32>(0.0, 1.0, 0.0), is_x);

        let q_inv = vec4<f32>(-u.quat.xyz, u.quat.w);
        let axis_u_w = quat_rotate(q_inv, obj_u);
        let axis_v_w = quat_rotate(q_inv, obj_v);
        let Tu = normalize((axis_u_w - Ng * dot(axis_u_w, Ng)) + vec3<f32>(1e-6));
        let Tv = normalize((axis_v_w - Ng * dot(axis_v_w, Ng)) + vec3<f32>(1e-6));

        var N = normalize(Tu * mat.normal_ts.x + Tv * mat.normal_ts.y + Ng * mat.normal_ts.z);

        // 填缝剂区域全精度实时计算
        let grout_w = 1.0 - mat.glaze_mask;
        var grout_albedo_detail: f32 = 1.0;
        var lip_cast_shadow: f32 = 1.0;
        let L1 = normalize(vec3<f32>(0.42, 0.58, 0.70));
        if (grout_w > 0.02) {
            let tj_r = eval_tile_joint(uv_dom);
            // 非对称有机凹槽截面：边缘平缓收口、中段坡度饱满（层次分明而非陡崖或平板）
            let g_asym = noise3(Nrot * 48.0 + vec3<f32>(2.3, 8.7, 4.1));
            let g_depth = noise3(Nrot * 76.0 + vec3<f32>(13.5, 1.9, 6.4));
            let g_prof = noise3(Nrot * 135.0 + vec3<f32>(5.2, 11.8, 3.3));
            let u_x_irr = clamp(tj_r.grout_u_x + (g_asym - 0.5) * 0.42 + (g_prof - 0.5) * 0.16, -1.0, 1.0);
            let u_y_irr = clamp(tj_r.grout_u_y + (g_prof - 0.5) * 0.42 + (g_asym - 0.5) * 0.16, -1.0, 1.0);

            // 解析频率过滤 + 掠射角抗锯齿衰减（正视保留清晰砂粒质感，仅在远景与边缘抑制摩尔纹）
            let view_aa = smoothstep(0.10, 0.28, max(dot(Ng, V), 0.0));
            let w_wall = (1.0 - smoothstep(0.0040, 0.012, px_size * tile)) * view_aa;
            let w_gm1 = (1.0 - smoothstep(0.38, 1.05, px_size * 185.0)) * view_aa;
            let w_gm3 = (1.0 - smoothstep(0.35, 0.98, px_size * 310.0)) * view_aa;
            let w_gn1 = (1.0 - smoothstep(0.35, 0.95, px_size * 620.0)) * view_aa;
            let w_gn2 = (1.0 - smoothstep(0.32, 0.88, px_size * 1300.0)) * view_aa;

            // 中段坡度包络：边缘平缓（避免硬折崖），中段饱满凹陷（拉开明暗层次）
            let wall_amp = (0.42 + 0.28 * g_depth) * w_wall;
            let s_x = sin(abs(u_x_irr) * 2.55) * mix(1.0, 0.45, smoothstep(0.72, 1.0, abs(u_x_irr)));
            let s_y = sin(abs(u_y_irr) * 2.55) * mix(1.0, 0.45, smoothstep(0.72, 1.0, abs(u_y_irr)));
            let wall_x = -sign(u_x_irr) * max(s_x, 0.0) * wall_amp * tj_r.in_gx * (1.0 - tj_r.in_gy);
            let wall_y = -sign(u_y_irr) * max(s_y, 0.0) * wall_amp * tj_r.in_gy * (1.0 - tj_r.in_gx);

            // 中频海绵擦抹起伏（随屏幕足迹自动平滑过滤）
            let gm1 = (noise3(Nrot * 185.0 + vec3<f32>(4.7, 9.2, 2.5)) - 0.5) * w_gm1;
            let gm2 = (noise3(Nrot * 185.0 + vec3<f32>(15.1, 3.6, 11.8)) - 0.5) * w_gm1;
            let gm3 = (noise3(Nrot * 310.0 + vec3<f32>(7.3, 14.2, 8.9)) - 0.5) * w_gm3;
            let gm4 = (noise3(Nrot * 310.0 + vec3<f32>(21.4, 6.1, 1.7)) - 0.5) * w_gm3;

            // 高频洁净白水泥微砂粒（随屏幕足迹自动平滑过滤）
            let gn1 = (noise3(Nrot * 620.0 + vec3<f32>(3.1, 7.4, 1.9)) - 0.5) * w_gn1;
            let gn2 = (noise3(Nrot * 1300.0 + vec3<f32>(11.3, 2.7, 9.5)) - 0.5) * w_gn2;
            let gn3 = (noise3(Nrot * 620.0 + vec3<f32>(19.2, 5.1, 14.3)) - 0.5) * w_gn1;
            let gn4 = (noise3(Nrot * 1300.0 + vec3<f32>(6.8, 17.9, 4.2)) - 0.5) * w_gn2;

            let gx_g = wall_x + gm1 * 0.40 + gm3 * 0.28 + gn1 * 0.42 + gn2 * 0.28;
            let gy_g = wall_y + gm2 * 0.40 + gm4 * 0.28 + gn3 * 0.42 + gn4 * 0.28;
            let grout_n_w = normalize(Ng + Tu * gx_g + Tv * gy_g);
            N = normalize(mix(N, grout_n_w, grout_w));

            // 清晰的细砂颗粒明暗（高频随距离淡出至均值 1.0，无摩尔纹）
            grout_albedo_detail = mix(1.0, 1.0 + 0.045 * gm1 + 0.08 * gn1 + 0.055 * gn2, grout_w);

            // 使用真实旋转切线基 (Tu, Tv) 计算砖唇凹槽遮挡阴影，阴影准确跟随球体角度与主光方向变化！
            let l_u = dot(L1, Tu);
            let l_v = dot(L1, Tv);
            let occ_x = smoothstep(-0.18, 0.78, u_x_irr * sign(l_u)) * abs(l_u) * tj_r.in_gx * (1.0 - tj_r.in_gy);
            let occ_y = smoothstep(-0.18, 0.78, u_y_irr * sign(l_v)) * abs(l_v) * tj_r.in_gy * (1.0 - tj_r.in_gx);
            let occ = clamp(max(occ_x, occ_y) * (0.72 + 0.52 * g_depth), 0.0, 1.0) * w_wall;
            lip_cast_shadow = mix(1.0, 1.0 - 0.24 * occ, grout_w);
        }

        // ------------------------------------------------------------------
        // 非周期 3D 轻微使用痕迹（去掉假等值线，改用真实几何水滴与笔直微划痕）
        // ------------------------------------------------------------------
        let is_x_w = abs(Nrot.x) >= abs(Nrot.y) && abs(Nrot.x) >= abs(Nrot.z);
        let is_y_w = !is_x_w && abs(Nrot.y) >= abs(Nrot.z);
        let uv_w = select(select(p_obj.xy, p_obj.xz, is_y_w), p_obj.zy, is_x_w);

        let wear_warp = noise3(Nrot * 4.5 + vec3<f32>(1.7, 5.3, 9.1));
        let wipe_field = noise3(Nrot * 3.1 + vec3<f32>(wear_warp * 0.95, 3.2, -wear_warp * 0.72));
        let wipe_film = smoothstep(0.42, 0.76, wipe_field) * mat.glaze_mask;

        // 真实散点干涸水滴渍（清晰可见的独立小水滴溅点）
        let view_aa_wear = smoothstep(0.12, 0.30, max(dot(Ng, V), 0.0));
        let w_drop = (1.0 - smoothstep(0.35, 0.85, px_size * 22.0)) * view_aa_wear;
        let ws_drop = clamp(
            eval_water_drop(uv_w, 20.0, 0.38, vec2<f32>(3.1, 7.7)) +
            eval_water_drop(uv_w, 38.0, 0.28, vec2<f32>(19.4, 2.3)),
            0.0, 1.0
        ) * w_drop * mat.glaze_mask;

        // 笔直稀疏的细微清洗划痕（真实短线段，清晰可见）
        let w_scr = (1.0 - smoothstep(0.28, 0.72, px_size * 16.0)) * view_aa_wear;
        let micro_scratch = clamp(
            eval_straight_scratch(uv_w, 12.0, 0.42, vec2<f32>(5.2, 13.9)) +
            eval_straight_scratch(uv_w, 22.0, 0.30, vec2<f32>(29.1, 4.6)),
            0.0, 1.0
        ) * w_scr * mat.glaze_mask;

        // 砖缝轻微受潮泛黄与色差
        let grout_age_n = noise3(Nrot * 3.9 + vec3<f32>(11.2, 4.7, 2.3));
        let grout_tint = mix(vec3<f32>(1.0), vec3<f32>(0.85, 0.82, 0.76), smoothstep(0.38, 0.76, grout_age_n) * grout_w);

        // 真实水垢水滴主要靠提高粗糙度在高光中显现，不再画深灰圆圈轮廓
        let rough_used = clamp(mat.roughness + wipe_film * 0.22 + ws_drop * 0.38 + micro_scratch * 0.36, 0.04, 0.96);
        let lime_tint = mix(vec3<f32>(1.0), vec3<f32>(0.985, 0.98, 0.965), ws_drop * 0.65);
        let albedo_used = mat.albedo * grout_tint * lime_tint * (1.0 - wipe_film * 0.042 - micro_scratch * 0.028);

        let NdotV = max(dot(N, V), 0.001);
        // 仅在瓷砖釉面（glaze_mask = 1）上叠加玻璃态镜面 Fresnel，填缝剂保持纯哑光不覆盖高光
        let f_raw = 0.04 + (0.96 - rough_used * 0.45) * pow(1.0 - NdotV, 5.0);
        let f_glaze = f_raw * mat.glaze_mask;
        let R = reflect(-V, N);
        let env_ref = tile_env_color(R, rough_used);

        // 漫反射基底 + 白水泥凹槽内多次漫反射反弹（保留立体层次，暗部不再塌成死黑）
        let recess_ao = mix(1.0, 0.89, grout_w);
        let NdotL1 = max(dot(N, L1), 0.0);
        let NdotL_soft = mix(NdotL1, max(NdotL1, max(dot(Ng, L1), 0.0) * 0.58), grout_w);
        let env_n = tile_env_color(N, 1.0);
        let env_bounce = mix(env_n, max(env_n, tile_env_color(Ng, 1.0) * 0.88), grout_w * 0.65);
        var shaded = (albedo_used * grout_albedo_detail) * recess_ao * (vec3<f32>(1.05, 1.02, 0.96) * NdotL_soft * 1.15 * lip_cast_shadow + env_bounce * 0.95);
        // 清晰的釉面镜面反射叠加（填缝剂区域 f_glaze = 0，保持哑光凹槽质感）
        shaded = shaded * (1.0 - f_glaze) + env_ref * f_glaze * 1.15;
        // 底部柔和环境反弹
        shaded += albedo_used * vec3<f32>(0.14, 0.135, 0.13) * max(-Ng.y, 0.0) * 0.4;

        let rim = pow(1.0 - max(dot(Ng, V), 0.0), 3.0);
        shaded += vec3<f32>(0.06, 0.065, 0.072) * rim;
        col = shaded;
    }

    return vec4<f32>(aces_tonemap(col), 1.0);
}
