// @static-preview
const MODEL_STONE = 0u;
const MODEL_FABRIC = 1u;
const MODEL_PAINT = 2u;
const MODEL_GLAZE = 3u;
const MODEL_MATTE = 4u;
const MODEL_LACQUER = 5u;

// The bake pass writes +V upward, while texture coordinates increase downward.
fn plane_vector(x: vec2<f32>, y: vec2<f32>, z: vec2<f32>, w: vec3<f32>) -> vec3<f32> {
    return vec3<f32>(0.0, -x.y, x.x) * w.x
         + vec3<f32>(y.x, 0.0, -y.y) * w.y
         + vec3<f32>(z.x, -z.y, 0.0) * w.z;
}

fn projected_normal(tex: texture_2d<f32>, samp: sampler, p: vec3<f32>, dx: vec3<f32>, dy: vec3<f32>,
                    n: vec3<f32>, w: vec3<f32>, scale: f32) -> vec3<f32> {
    let x = textureSampleGrad(tex, samp, p.zy, dx.zy, dy.zy).xyz * 2.0 - 1.0;
    let y = textureSampleGrad(tex, samp, p.xz, dx.xz, dy.xz).xyz * 2.0 - 1.0;
    let z = textureSampleGrad(tex, samp, p.xy, dx.xy, dy.xy).xyz * 2.0 - 1.0;
    let slope = plane_vector(x.xy / max(x.z, 0.01), y.xy / max(y.z, 0.01), z.xy / max(z.z, 0.01), w) / scale;
    return normalize(n + (slope - n * dot(n, slope)));
}

fn surface_tangent(n: vec3<f32>, direction: vec3<f32>) -> vec3<f32> {
    let tangent = direction - n * dot(n, direction);
    let axis = select(vec3<f32>(0, 1, 0), vec3<f32>(1, 0, 0), abs(n.y) > 0.9);
    return normalize(select(cross(axis, n), tangent, dot(tangent, tangent) > 1e-8));
}

// Object space after applying model scale: position in m, dx/dy in m per pixel.
struct MaterialInput {
    position: vec3<f32>,
    normal: vec3<f32>,
    view: vec3<f32>,
    dx: vec3<f32>,
    dy: vec3<f32>,
    light: vec3<f32>,
};

struct MaterialParams {
    scale: f32,          // Dimensionless density multiplier (1 = nominal size).
    offset: vec3<f32>,   // Translation in material meters, after scaling.
    tint: vec3<f32>,
    roughness_bias: f32,
    normal_strength: f32,
};

fn default_material_params() -> MaterialParams {
    return MaterialParams(1.0, vec3<f32>(0), vec3<f32>(1), 0.0, 1.0);
}

// One domain for baked UVs, analytic detail and their filtering footprints.
struct MaterialCoords {
    p: vec3<f32>,
    dx: vec3<f32>,
    dy: vec3<f32>,
    footprint: f32,
};

fn material_coords(input: MaterialInput, params: MaterialParams, period_m: f32) -> MaterialCoords {
    let density = max(params.scale, 0.0001);
    let p = (input.position * density + params.offset) / period_m;
    let dx = input.dx * (density / period_m);
    let dy = input.dy * (density / period_m);
    return MaterialCoords(p, dx, dy, max(length(dx), length(dy)));
}

// Call before branching on visibility. Ray tracers may pass explicit gradients instead.
fn material_input(p: vec3<f32>, n: vec3<f32>, v: vec3<f32>, light: vec3<f32>) -> MaterialInput {
    return MaterialInput(p, normalize(n), normalize(v), dpdx(p), dpdy(p), normalize(light));
}

struct MaterialSurface {
    albedo: vec3<f32>,
    roughness: f32,
    normal: vec3<f32>,
    tangent: vec3<f32>,
    ao: f32,
    anisotropy: f32,
    clearcoat: f32,
    clearcoat_roughness: f32,
    sheen: f32,
    specular_ao: f32,
    light_visibility: f32,
    specular_mask: f32,
};

fn material_surface(params: MaterialParams, ng: vec3<f32>, albedo: vec3<f32>, roughness: f32,
                    normal: vec3<f32>, tangent: vec3<f32>) -> MaterialSurface {
    let n = normalize(mix(ng, normal, max(params.normal_strength, 0.0)));
    return MaterialSurface(max(albedo * params.tint, vec3<f32>(0)),
        clamp(roughness + params.roughness_bias, 0.01, 1.0), n, surface_tangent(n, tangent),
        1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0);
}
// materials/tile/glazed_wall_tile.wgsl — 纯色釉面墙砖（含砖缝几何、微倒角、单砖微倾与微弱使用痕迹）
// 物理工艺层级：
//   1. tile_grid   : 矩形墙砖分格 + 哑光水泥填缝槽 + 施釉边缘微倒角 + 单砖随机微倾与批次色差
//   2. kiln_warp   : 坯体压制与烧制产生的极低频微翘
//   3. orange_peel : 高温熔融釉浆流平残留的中频橘皮波纹（打弯矩形灯光直边）
//   4. dimples     : 釉面气泡破开后未完全填平的浅碗状愈合酒窝（细腻浅凹）
//   5. wear        : 极轻微擦拭水雾痕迹与填缝边缘微积灰

@group(0) @binding(1)
var tile_tex: texture_2d<f32>;
@group(0) @binding(2)
var tile_sampler: sampler;
@group(0) @binding(3)
var tile_normal_tex: texture_2d<f32>;
@group(0) @binding(4)
var tile_aniso_tex: texture_2d<f32>;

// core/noise.wgsl — 通用 2D/3D 哈希、连续噪声、周期无缝噪声与色彩转换

fn dh_hash21(p: vec2<f32>) -> f32 {
    var p3 = fract(p.xyx * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

fn dh_hash22(p: vec2<f32>) -> vec2<f32> {
    var p3 = fract(p.xyx * vec3<f32>(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

fn dh_hash31(p: vec3<f32>) -> f32 {
    var p3 = fract(p * 0.1031);
    p3 += dot(p3, p3.zyx + 31.32);
    return fract((p3.x + p3.y) * p3.z);
}

fn dh_hash33(p: vec3<f32>) -> vec3<f32> {
    var p3 = fract(p * vec3<f32>(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yxx) * p3.zyx);
}

fn srgb_to_linear(c: vec3<f32>) -> vec3<f32> {
    return pow(c, vec3<f32>(2.2));
}

fn wrap_cell(cell: vec2<f32>, period: f32) -> vec2<f32> {
    return cell - period * floor(cell / period);
}

fn value_noise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);
    let a = dh_hash21(i);
    let b = dh_hash21(i + vec2<f32>(1.0, 0.0));
    let c = dh_hash21(i + vec2<f32>(0.0, 1.0));
    let d = dh_hash21(i + vec2<f32>(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fn fbm(p: vec2<f32>) -> f32 {
    var sum = 0.0;
    var amp = 0.5;
    var pos = p;
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * value_noise(pos);
        pos = pos * 2.03 + vec2<f32>(17.1, 31.7);
        amp *= 0.5;
    }
    return sum;
}

fn tile_noise(uv: vec2<f32>, period: f32) -> f32 {
    let p = uv * period;
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);

    let i00 = wrap_cell(i, period);
    let i10 = wrap_cell(i + vec2<f32>(1.0, 0.0), period);
    let i01 = wrap_cell(i + vec2<f32>(0.0, 1.0), period);
    let i11 = wrap_cell(i + vec2<f32>(1.0, 1.0), period);

    let a = dh_hash21(i00);
    let b = dh_hash21(i10);
    let c = dh_hash21(i01);
    let d = dh_hash21(i11);
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fn tile_fbm(uv: vec2<f32>, base_period: f32) -> f32 {
    var sum = 0.0;
    var amp = 0.5;
    var period = base_period;
    var off = vec2<f32>(0.0);
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * tile_noise(uv + off, period);
        period *= 2.0;
        off += vec2<f32>(0.37, 0.61);
        amp *= 0.5;
    }
    return sum;
}

fn noise3(p: vec3<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);

    let n000 = dh_hash31(i + vec3<f32>(0.0, 0.0, 0.0));
    let n100 = dh_hash31(i + vec3<f32>(1.0, 0.0, 0.0));
    let n010 = dh_hash31(i + vec3<f32>(0.0, 1.0, 0.0));
    let n110 = dh_hash31(i + vec3<f32>(1.0, 1.0, 0.0));
    let n001 = dh_hash31(i + vec3<f32>(0.0, 0.0, 1.0));
    let n101 = dh_hash31(i + vec3<f32>(1.0, 0.0, 1.0));
    let n011 = dh_hash31(i + vec3<f32>(0.0, 1.0, 1.0));
    let n111 = dh_hash31(i + vec3<f32>(1.0, 1.0, 1.0));

    let nx00 = mix(n000, n100, w.x);
    let nx10 = mix(n010, n110, w.x);
    let nx01 = mix(n001, n101, w.x);
    let nx11 = mix(n011, n111, w.x);
    let nxy0 = mix(nx00, nx10, w.y);
    let nxy1 = mix(nx01, nx11, w.y);
    return mix(nxy0, nxy1, w.z);
}

fn fbm3(p: vec3<f32>) -> f32 {
    var sum = 0.0;
    var amp = 0.5;
    var pos = p;
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * noise3(pos);
        pos = pos * 2.03 + vec3<f32>(17.1, 31.7, 9.3);
        amp *= 0.5;
    }
    return sum;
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
const TILE_PITCH_M = 0.300; // Center to center, including the joint.
const GROUT_HALF_W = 0.003 * 0.5 / TILE_PITCH_M;
const BEVEL_W = 0.005 / TILE_PITCH_M;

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

fn eval_tile_joint(uv: vec2<f32>, footprint: vec2<f32>) -> TileJoint {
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

    // One texel of coverage at bake time; one projected pixel for live relief.
    let width = max(footprint * TILE_COLS, vec2<f32>(1e-6));
    let in_gx = saturate(0.5 + (GROUT_HALF_W - d_x) / width.x);
    let in_gy = saturate(0.5 + (GROUT_HALF_W - d_y) / width.y);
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
fn fs_bake(@location(0) uv: vec2<f32>) -> BakeOutput {
    let h = glaze_height(uv);
    let tj = eval_tile_joint(uv, fwidth(uv));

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
    normal_obj: vec3<f32>,
    glaze_mask: f32,
};

fn sample_tile_3d(p: vec3<f32>, n: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> Material {
    let w = pow(abs(n), vec3<f32>(10.0));
    let weights = w / (w.x + w.y + w.z);

    let ar = textureSampleGrad(tile_tex, tile_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(tile_tex, tile_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(tile_tex, tile_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
    let normal = projected_normal(tile_normal_tex, tile_sampler, p, dpx, dpy, n, weights, NORMAL_PACK_SCALE);
    let ad = textureSampleGrad(tile_aniso_tex, tile_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(tile_aniso_tex, tile_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(tile_aniso_tex, tile_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;

    return Material(ar.rgb, ar.a, normal, ad.a);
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

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let Ng = input.normal;
    let V = input.view;
    let detail = material_coords(input, params, 1.0);
    let P = detail.p;
    let px_size = detail.footprint;
    let uv = material_coords(input, params, TILE_PITCH_M * TILE_COLS);
    let p_obj = uv.p;
    let mat = sample_tile_3d(p_obj, Ng, uv.dx * 0.8, uv.dy * 0.8);

    let is_x = abs(Ng.x) >= abs(Ng.y) && abs(Ng.x) >= abs(Ng.z);
    let is_y = !is_x && abs(Ng.y) >= abs(Ng.z);
    let uv_dom = select(select(p_obj.xy, p_obj.xz, is_y), p_obj.zy, is_x);
    let obj_u = select(select(vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(1.0, 0.0, 0.0), is_y), vec3<f32>(0.0, 0.0, 1.0), is_x);
    let obj_v = select(select(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(0.0, 0.0, 1.0), is_y), vec3<f32>(0.0, 1.0, 0.0), is_x);

    let axis_u_w = obj_u;
    let axis_v_w = obj_v;
    let Tu = normalize((axis_u_w - Ng * dot(axis_u_w, Ng)) + vec3<f32>(1e-6));
    let Tv = normalize((axis_v_w - Ng * dot(axis_v_w, Ng)) + vec3<f32>(1e-6));

    var N = normalize(mat.normal_obj);

    // 填缝剂区域全精度实时计算
    let grout_w = 1.0 - mat.glaze_mask;
    var grout_albedo_detail: f32 = 1.0;
    var lip_cast_shadow: f32 = 1.0;
    let L1 = input.light;
    if (grout_w > 0.02) {
        let fw = abs(uv.dx) + abs(uv.dy);
        let tj_r = eval_tile_joint(uv_dom, select(select(fw.xy, fw.xz, is_y), fw.zy, is_x));
        // 非对称有机凹槽截面：边缘平缓收口、中段坡度饱满（层次分明而非陡崖或平板）
        let g_asym = noise3(P * 48.0 + vec3<f32>(2.3, 8.7, 4.1));
        let g_depth = noise3(P * 76.0 + vec3<f32>(13.5, 1.9, 6.4));
        let g_prof = noise3(P * 135.0 + vec3<f32>(5.2, 11.8, 3.3));
        let u_x_irr = clamp(tj_r.grout_u_x + (g_asym - 0.5) * 0.42 + (g_prof - 0.5) * 0.16, -1.0, 1.0);
        let u_y_irr = clamp(tj_r.grout_u_y + (g_prof - 0.5) * 0.42 + (g_asym - 0.5) * 0.16, -1.0, 1.0);

        // 解析频率过滤 + 掠射角抗锯齿衰减（正视保留清晰砂粒质感，仅在远景与边缘抑制摩尔纹）
        let view_aa = smoothstep(0.10, 0.28, max(dot(Ng, V), 0.0));
        let w_wall = (1.0 - smoothstep(0.0040, 0.012, uv.footprint)) * view_aa;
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
        let gm1 = (noise3(P * 185.0 + vec3<f32>(4.7, 9.2, 2.5)) - 0.5) * w_gm1;
        let gm2 = (noise3(P * 185.0 + vec3<f32>(15.1, 3.6, 11.8)) - 0.5) * w_gm1;
        let gm3 = (noise3(P * 310.0 + vec3<f32>(7.3, 14.2, 8.9)) - 0.5) * w_gm3;
        let gm4 = (noise3(P * 310.0 + vec3<f32>(21.4, 6.1, 1.7)) - 0.5) * w_gm3;

        // 高频洁净白水泥微砂粒（随屏幕足迹自动平滑过滤）
        let gn1 = (noise3(P * 620.0 + vec3<f32>(3.1, 7.4, 1.9)) - 0.5) * w_gn1;
        let gn2 = (noise3(P * 1300.0 + vec3<f32>(11.3, 2.7, 9.5)) - 0.5) * w_gn2;
        let gn3 = (noise3(P * 620.0 + vec3<f32>(19.2, 5.1, 14.3)) - 0.5) * w_gn1;
        let gn4 = (noise3(P * 1300.0 + vec3<f32>(6.8, 17.9, 4.2)) - 0.5) * w_gn2;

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
    let is_x_w = abs(Ng.x) >= abs(Ng.y) && abs(Ng.x) >= abs(Ng.z);
    let is_y_w = !is_x_w && abs(Ng.y) >= abs(Ng.z);
    let uv_w = select(select(p_obj.xy, p_obj.xz, is_y_w), p_obj.zy, is_x_w);

    let wear_warp = noise3(P * 4.5 + vec3<f32>(1.7, 5.3, 9.1));
    let wipe_field = noise3(P * 3.1 + vec3<f32>(wear_warp * 0.95, 3.2, -wear_warp * 0.72));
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
    let grout_age_n = noise3(P * 3.9 + vec3<f32>(11.2, 4.7, 2.3));
    let grout_tint = mix(vec3<f32>(1.0), vec3<f32>(0.85, 0.82, 0.76), smoothstep(0.38, 0.76, grout_age_n) * grout_w);

    // 真实水垢水滴主要靠提高粗糙度在高光中显现，不再画深灰圆圈轮廓
    let rough_used = clamp(mat.roughness + wipe_film * 0.22 + ws_drop * 0.38 + micro_scratch * 0.36, 0.04, 0.96);
    let lime_tint = mix(vec3<f32>(1.0), vec3<f32>(0.985, 0.98, 0.965), ws_drop * 0.65);
    let albedo_used = mat.albedo * grout_tint * lime_tint * (1.0 - wipe_film * 0.042 - micro_scratch * 0.028);
    var surface = material_surface(params, Ng, albedo_used, rough_used, N, Tu);
    surface.albedo *= grout_albedo_detail;
    surface.ao = mix(1.0, 0.89, grout_w);
    surface.specular_mask = 1.0 - grout_w;
    surface.light_visibility = lip_cast_shadow;
    return surface;
}
fn quat_rotate(q: vec4<f32>, v: vec3<f32>) -> vec3<f32> {
    let t = 2.0 * cross(q.xyz, v);
    return v + q.w * t + cross(q.xyz, t);
}
fn aces_tonemap(x: vec3<f32>) -> vec3<f32> {
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn eval_aniso_ggx(
    N: vec3<f32>,
    T: vec3<f32>,
    B: vec3<f32>,
    V: vec3<f32>,
    L_dir: vec3<f32>,
    L_col: vec3<f32>,
    albedo: vec3<f32>,
    rough: f32,
    aniso: f32
) -> vec3<f32> {
    let L = normalize(L_dir);
    let H = normalize(L + V);
    let NdotL = max(dot(N, L), 0.0);
    let NdotV = max(dot(N, V), 0.001);
    let NdotH = max(dot(N, H), 0.0);
    let HdotV = max(dot(H, V), 0.0);
    let TdotH = dot(T, H);
    let BdotH = dot(B, H);

    let f0 = 0.04;
    let f_scale = (1.0 - rough) * 0.84 + 0.16;
    let F = f0 + (max(f_scale, f0) - f0) * pow(1.0 - HdotV, 5.0);

    let a = max(rough * rough, 0.02);
    let aspect_aniso = sqrt(1.0 - clamp(aniso, 0.0, 0.85) * 0.85);
    let at = max(a / aspect_aniso, 0.02);
    let ab = max(a * aspect_aniso, 0.02);

    let term_t = TdotH / at;
    let term_b = BdotH / ab;
    let denom = term_t * term_t + term_b * term_b + NdotH * NdotH;
    let D = 1.0 / max(3.1415926 * at * ab * denom * denom, 0.0001);

    let k = (rough + 1.0) * (rough + 1.0) * 0.125;
    let vis = (NdotL / (NdotL * (1.0 - k) + k)) * (NdotV / (NdotV * (1.0 - k) + k)) / max(4.0 * NdotL * NdotV, 0.001);

    let kD = 1.0 - F;
    return (kD * albedo / 3.1415926 + vec3<f32>(D * F * vis)) * L_col * NdotL;
}

// 能量守恒双层各向异性 GGX（修正 F90=1.0、修正垂直划痕展宽 ab > at、叠加石材封釉 Clearcoat）
fn eval_coated_ggx(
    N: vec3<f32>,
    T: vec3<f32>,
    B: vec3<f32>,
    V: vec3<f32>,
    L_dir: vec3<f32>,
    L_col: vec3<f32>,
    albedo: vec3<f32>,
    rough: f32,
    aniso: f32,
    clearcoat: f32,
    cc_rough: f32,
    specular_weight: f32
) -> vec3<f32> {
    let L = normalize(L_dir);
    let H = normalize(L + V);
    let NdotL = max(dot(N, L), 0.0);
    if (NdotL <= 0.0) { return vec3<f32>(0.0); }
    let NdotV = max(dot(N, V), 0.001);
    let NdotH = max(dot(N, H), 0.0);
    let HdotV = max(dot(H, V), 0.0);
    let TdotH = dot(T, H);
    let BdotH = dot(B, H);

    // 底层石材/水泥：直接光微表面 Schlick Fresnel（F90 = 1.0）
    let f0 = 0.04;
    let F = f0 + (1.0 - f0) * pow(1.0 - HdotV, 5.0);

    // 修正物理方向：沿 T 的划痕使微法线在垂直方向 B 上更分散 => ab > at，高光垂直于划痕展宽
    let a = max(rough * rough, 0.018);
    let aspect_aniso = sqrt(1.0 - clamp(aniso, 0.0, 0.80) * 0.80);
    let at = max(a * aspect_aniso, 0.018);
    let ab = max(a / aspect_aniso, 0.018);

    let term_t = TdotH / at;
    let term_b = BdotH / ab;
    let denom = term_t * term_t + term_b * term_b + NdotH * NdotH;
    let D = 1.0 / max(3.1415926 * at * ab * denom * denom, 0.0001);

    let k = (rough + 1.0) * (rough + 1.0) * 0.125;
    let g_l = NdotL / (NdotL * (1.0 - k) + k);
    let g_v = NdotV / (NdotV * (1.0 - k) + k);
    let vis = (g_l * g_v) / max(4.0 * NdotL * NdotV, 0.001);

    let base_brdf = (1.0 - F) * albedo / 3.1415926 + vec3<f32>(D * F * vis * specular_weight);

    // 顶层薄固化剂 / 打蜡 Clearcoat
    var cc_spec: f32 = 0.0;
    var cc_att: f32 = 1.0;
    if (clearcoat > 0.001) {
        let a_c = max(cc_rough * cc_rough, 0.015);
        let a_c2 = a_c * a_c;
        let d_c_den = NdotH * NdotH * (a_c2 - 1.0) + 1.0;
        let D_c = a_c2 / max(3.1415926 * d_c_den * d_c_den, 0.0001);
        let F_c = 0.04 + 0.96 * pow(1.0 - HdotV, 5.0);
        let vis_c = 0.25 / max(HdotV * HdotV, 0.12);
        cc_spec = clearcoat * D_c * F_c * vis_c * 0.55;
        cc_att = 1.0 - clearcoat * F_c;
    }

    return (base_brdf * cc_att + vec3<f32>(cc_spec)) * L_col * NdotL;
}

fn eval_terrazzo_pbr_2d(
    N: vec3<f32>,
    T: vec3<f32>,
    B: vec3<f32>,
    V: vec3<f32>,
    L_dir: vec3<f32>,
    L_col: vec3<f32>,
    albedo: vec3<f32>,
    rough: f32,
    metallic: f32,
    aniso: f32,
    clearcoat: f32,
    cc_rough: f32
) -> vec3<f32> {
    let L = normalize(L_dir);
    let H = normalize(L + V);
    let NdotL = max(dot(N, L), 0.0);
    if (NdotL <= 0.0) { return vec3<f32>(0.0); }
    let NdotV = max(dot(N, V), 0.001);
    let NdotH = max(dot(N, H), 0.0);
    let HdotV = max(dot(H, V), 0.0);
    let TdotH = dot(T, H);
    let BdotH = dot(B, H);

    let f0 = mix(vec3<f32>(0.04), albedo, metallic);
    let F = f0 + (vec3<f32>(1.0) - f0) * pow(1.0 - HdotV, 5.0);

    // 沿 T 的划痕使高光沿 B 展宽 => ab > at
    let a = max(rough * rough, 0.018);
    let aspect_aniso = sqrt(1.0 - clamp(aniso, 0.0, 0.80) * 0.80);
    let at = max(a * aspect_aniso, 0.018);
    let ab = max(a / aspect_aniso, 0.018);

    let term_t = TdotH / at;
    let term_b = BdotH / ab;
    let denom = term_t * term_t + term_b * term_b + NdotH * NdotH;
    let D = 1.0 / max(3.1415926 * at * ab * denom * denom, 0.0001);

    let k = (rough + 1.0) * (rough + 1.0) * 0.125;
    let g_l = NdotL / (NdotL * (1.0 - k) + k);
    let g_v = NdotV / (NdotV * (1.0 - k) + k);
    let vis = (g_l * g_v) / max(4.0 * NdotL * NdotV, 0.001);

    let kD = (vec3<f32>(1.0) - F) * (1.0 - metallic);
    let base_brdf = kD * albedo / 3.1415926 + D * F * vis;

    var cc_spec: f32 = 0.0;
    var cc_att: f32 = 1.0;
    let eff_cc = clearcoat * (1.0 - metallic);
    if (eff_cc > 0.001) {
        let a_c = max(cc_rough * cc_rough, 0.015);
        let a_c2 = a_c * a_c;
        let d_c_den = NdotH * NdotH * (a_c2 - 1.0) + 1.0;
        let D_c = a_c2 / max(3.1415926 * d_c_den * d_c_den, 0.0001);
        let F_c = 0.04 + 0.96 * pow(1.0 - HdotV, 5.0);
        let vis_c = 0.25 / max(HdotV * HdotV, 0.12);
        cc_spec = eff_cc * D_c * F_c * vis_c * 0.55;
        cc_att = 1.0 - eff_cc * F_c;
    }

    return (base_brdf * cc_att + vec3<f32>(cc_spec)) * L_col * NdotL;
}

struct StudioHit {
    normal: vec3<f32>,
    view: vec3<f32>,
};

fn studio_background(p: vec2<f32>, ro: vec3<f32>, rd: vec3<f32>) -> vec3<f32> {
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

    return col;
}

fn studio_env_color(rd: vec3<f32>, rough: f32) -> vec3<f32> {
    let y = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
    let horizon = vec3<f32>(0.52, 0.51, 0.49);
    let zenith = vec3<f32>(0.28, 0.31, 0.35);
    let ground = vec3<f32>(0.16, 0.15, 0.14);
    let sky = mix(horizon, zenith, pow(clamp(rd.y, 0.0, 1.0), 0.65));
    let gnd = mix(ground, horizon, pow(y * 2.0, 1.2));
    var col = select(gnd, sky, rd.y >= 0.0);

    let s1_dir = normalize(vec3<f32>(0.62, 0.68, 0.52));
    let p1 = max(1.5, 24.0 * pow(1.0 - rough, 2.2));
    col += vec3<f32>(1.95, 1.80, 1.60) * pow(max(dot(rd, s1_dir), 0.0), p1);

    let s2_dir = normalize(vec3<f32>(-0.82, 0.42, 0.25));
    let p2 = max(1.5, 16.0 * pow(1.0 - rough, 2.0));
    col += vec3<f32>(0.75, 0.88, 1.05) * pow(max(dot(rd, s2_dir), 0.0), p2);

    let s3_dir = normalize(vec3<f32>(0.0, 0.96, 0.28));
    let p3 = max(1.2, 8.0 * pow(1.0 - rough, 1.8));
    col += vec3<f32>(0.55, 0.55, 0.58) * pow(max(dot(rd, s3_dir), 0.0), p3);
    return col;
}

fn floor_env_color(rd: vec3<f32>, rough: f32) -> vec3<f32> {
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

fn shade_fabric(scene: StudioHit, s: MaterialSurface) -> vec3<f32> {
    let Ng = scene.normal;
    let V = scene.view;
    let N = s.normal;
    let T_s = s.tangent;
    let B_s = cross(N, T_s);
    let key_dir = studio_key(MODEL_FABRIC);
    let fill_dir = vec3<f32>(-0.85, 0.35, 0.30);
    var shaded = eval_aniso_ggx(N, T_s, B_s, V, key_dir, vec3<f32>(2.45, 2.30, 2.08), s.albedo, s.roughness, s.anisotropy);
    shaded += eval_aniso_ggx(N, T_s, B_s, V, fill_dir, vec3<f32>(0.75, 0.88, 1.05), s.albedo, s.roughness, s.anisotropy * 0.8);

    // 织物微纤维 Sheen 掠射绒光
    let NdotV = max(dot(N, V), 0.001);
    let LdotN_k = max(dot(Ng, normalize(key_dir)), 0.0);
    let sheen = pow(1.0 - NdotV, 3.0) * s.sheen * (0.35 + 0.65 * LdotN_k);
    shaded += vec3<f32>(0.22, 0.215, 0.205) * sheen * s.ao;

    let R = reflect(-V, N);
    let f_ibl = 0.04 + (max((1.0 - s.roughness) * 0.68 + 0.12, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
    shaded += studio_env_color(R, s.roughness) * f_ibl * (1.0 - s.roughness * 0.58) * 0.85 * s.ao;
    shaded += s.albedo * studio_env_color(N, 1.0) * 0.55 * s.ao;
    shaded += s.albedo * vec3<f32>(0.16, 0.15, 0.14) * max(-Ng.y, 0.0) * 0.45;

    let rim = pow(1.0 - max(dot(Ng, V), 0.0), 3.0);
    shaded += vec3<f32>(0.08, 0.085, 0.095) * rim;
    return shaded;
}

// 柔和楼梯间漫射自然光环境（宽广柔和的中性略冷白墙/天窗散射光，贴合支架实拍的中性偏黑深灰观感）
fn antirust_paint_env_color(rd: vec3<f32>, rough: f32) -> vec3<f32> {
    let y = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
    let horizon = vec3<f32>(0.33, 0.332, 0.338);
    let zenith  = vec3<f32>(0.25, 0.256, 0.268);
    let ground  = vec3<f32>(0.155, 0.154, 0.151);
    var col = select(
        mix(ground, horizon, pow(max(y * 2.0, 0.0), 1.12)),
        mix(horizon, zenith, pow(clamp(rd.y, 0.0, 1.0), 0.72)),
        rd.y >= 0.0
    );

    let lobe_damp = 1.0 - smoothstep(0.68, 1.0, rough) * 0.40;

    // 宽广柔和楼梯间天光方向（塑造深炭灰防锈漆立体坨块、小圆粒与气泡明暗，无金属湿亮反光）
    let s1_dir = normalize(vec3<f32>(0.48, 0.60, 0.64));
    let p1 = max(1.6, 6.4 * pow(max(1.0 - rough, 0.0), 1.55));
    col += vec3<f32>(1.04, 1.05, 1.08) * pow(max(dot(rd, s1_dir), 0.0), p1) * lobe_damp;

    // 柔和左侧漫反射墙面补光
    let s2_dir = normalize(vec3<f32>(-0.78, 0.44, 0.44));
    let p2 = max(1.4, 4.6 * pow(max(1.0 - rough, 0.0), 1.45));
    col += vec3<f32>(0.44, 0.45, 0.48) * pow(max(dot(rd, s2_dir), 0.0), p2) * lobe_damp;

    // 顶部柔和白墙天光（呼应实拍上方掠射端温和发灰的漫反光）
    let s3_dir = normalize(vec3<f32>(0.0, 0.95, 0.31));
    let p3 = max(1.3, 3.8 * pow(max(1.0 - rough, 0.0), 1.40));
    col += vec3<f32>(0.50, 0.51, 0.54) * pow(max(dot(rd, s3_dir), 0.0), p3);

    return col;
}

fn shade_paint(scene: StudioHit, s: MaterialSurface) -> vec3<f32> {
    let Ng = scene.normal;
    let V = scene.view;
    let N = s.normal;
    let T_s = s.tangent;
    let B_s = cross(N, T_s);
    let rough = s.roughness;
    let albedo = s.albedo;
    let key_dir  = studio_key(MODEL_PAINT);
    let fill_dir = vec3<f32>(-0.78, 0.44, 0.44);

    let spec_ao = s.specular_ao;
    let diff_ao = s.ao;

    // 1) 纯电介质干哑直接光（复用 core/pbr.wgsl eval_aniso_ggx，aniso = 0，无金属或湿亮高光）
    let key_lit  = eval_aniso_ggx(N, T_s, B_s, V, key_dir,  vec3<f32>(1.84, 1.85, 1.88), albedo, rough, 0.0);
    let fill_lit = eval_aniso_ggx(N, T_s, B_s, V, fill_dir, vec3<f32>(0.54, 0.55, 0.58), albedo, rough, 0.0);
    var shaded = (key_lit + fill_lit) * mix(diff_ao, spec_ao, 0.46);

    // 2) 深炭灰哑漆漫反射主导 + 极克制低 F0 粗糙电介质掠射（绝不发金属银光）
    let R = reflect(-V, N);
    let NdotV = clamp(dot(N, V), 0.001, 1.0);
    let f0_paint = 0.028;
    let f_max = max(f0_paint, pow(max(1.0 - rough, 0.0), 1.50) * 0.42 + 0.09);
    let f_env = f0_paint + (f_max - f0_paint) * pow(max(1.0 - NdotV, 0.0), 4.4);

    let env_spec = antirust_paint_env_color(R, rough);
    let env_diff = antirust_paint_env_color(N, 1.0);

    shaded += albedo * env_diff * 0.90 * diff_ao;
    shaded += env_spec * f_env * spec_ao * s.specular_mask;
    // 底部柔和地面漫反射反弹
    shaded += albedo * vec3<f32>(0.22, 0.22, 0.215) * max(-Ng.y, 0.0) * 0.48;

    // 柔和中性灰轮廓环境散射
    let rim_glow = pow(max(1.0 - clamp(dot(Ng, V), 0.0, 1.0), 0.0), 3.3);
    shaded += vec3<f32>(0.032, 0.033, 0.036) * rim_glow * spec_ao;
    return shaded;
}

fn shade_stone(scene: StudioHit, s: MaterialSurface) -> vec3<f32> {
    let Ng = scene.normal;
    let V = scene.view;
    let N = s.normal;
    let T_s = s.tangent;
    let B_s = cross(N, T_s);
    let key_dir = studio_key(MODEL_STONE);
    var shaded = eval_coated_ggx(
        N, T_s, B_s, V, key_dir, vec3<f32>(2.45, 2.30, 2.08),
        s.albedo, s.roughness, s.anisotropy, s.clearcoat, s.clearcoat_roughness, 1.0
    );
    shaded += eval_coated_ggx(
        N, T_s, B_s, V, vec3<f32>(-0.85, 0.35, 0.30), vec3<f32>(0.75, 0.88, 1.05),
        s.albedo, s.roughness, s.anisotropy, s.clearcoat, s.clearcoat_roughness, 1.0
    );

    // 能量守恒环境反射（底层 + 封釉清漆层，去掉非物理发灰 rim 光晕）
    let R = reflect(-V, N);
    let NdotV = max(dot(N, V), 0.001);
    let f_ibl = 0.04 + (max(1.0 - s.roughness, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
    let f_cc_ibl = 0.04 + (max(1.0 - s.clearcoat_roughness, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
    let cc_energy = 1.0 - s.clearcoat * f_cc_ibl;

    let spec_ibl = studio_env_color(R, s.roughness) * f_ibl * (1.0 - s.roughness * 0.55) * 1.12;
    let cc_ibl = studio_env_color(R, s.clearcoat_roughness) * f_cc_ibl * s.clearcoat * (1.0 - s.clearcoat_roughness * 0.45) * 0.92;
    let diff_ibl = s.albedo * (1.0 - f_ibl) * studio_env_color(N, 1.0) * 0.44;
    let bounce_ibl = s.albedo * (1.0 - f_ibl) * vec3<f32>(0.18, 0.17, 0.16) * max(-Ng.y, 0.0) * 0.42;

    shaded += (diff_ibl + bounce_ibl + spec_ibl) * cc_energy + cc_ibl;
    return shaded;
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

fn shade_glaze(scene: StudioHit, s: MaterialSurface) -> vec3<f32> {
    let Ng = scene.normal;
    let V = scene.view;
    let N = s.normal;

    let L1 = normalize(studio_key(MODEL_GLAZE));
    let grout_w = 1.0 - s.specular_mask;
    let NdotV = max(dot(N, V), 0.001);
    // 仅在瓷砖釉面（glaze_mask = 1）上叠加玻璃态镜面 Fresnel，填缝剂保持纯哑光不覆盖高光
    let f_raw = 0.04 + (0.96 - s.roughness * 0.45) * pow(1.0 - NdotV, 5.0);
    let f_glaze = f_raw * s.specular_mask;
    let R = reflect(-V, N);
    let env_ref = tile_env_color(R, s.roughness);

    // 漫反射基底 + 白水泥凹槽内多次漫反射反弹（保留立体层次，暗部不再塌成死黑）
    let recess_ao = s.ao;
    let NdotL1 = max(dot(N, L1), 0.0);
    let NdotL_soft = mix(NdotL1, max(NdotL1, max(dot(Ng, L1), 0.0) * 0.58), grout_w);
    let env_n = tile_env_color(N, 1.0);
    let env_bounce = mix(env_n, max(env_n, tile_env_color(Ng, 1.0) * 0.88), grout_w * 0.65);
    var shaded = (s.albedo) * recess_ao * (vec3<f32>(1.05, 1.02, 0.96) * NdotL_soft * 1.15 * s.light_visibility + env_bounce * 0.95);
    // 清晰的釉面镜面反射叠加（填缝剂区域 f_glaze = 0，保持哑光凹槽质感）
    shaded = shaded * (1.0 - f_glaze) + env_ref * f_glaze * 1.15;
    // 底部柔和环境反弹
    shaded += s.albedo * vec3<f32>(0.14, 0.135, 0.13) * max(-Ng.y, 0.0) * 0.4;

    let rim = pow(1.0 - max(dot(Ng, V), 0.0), 3.0);
    shaded += vec3<f32>(0.06, 0.065, 0.072) * rim;
    return shaded;
}

fn shade_matte(scene: StudioHit, s: MaterialSurface) -> vec3<f32> {
    let Ng = scene.normal;
    let V = scene.view;
    let N = s.normal;

    let L1 = normalize(studio_key(MODEL_MATTE));
    let grout_w = 1.0 - s.specular_mask;
    // 哑光陶瓷柔和漫反射 + 极弱非金属 Fresnel（无亮面高光）
    let recess_ao = s.ao;
    let NdotL1 = max(dot(N, L1), 0.0);
    let NdotL_soft = mix(NdotL1, max(NdotL1, max(dot(Ng, L1), 0.0) * 0.45), grout_w);
    let env_n = studio_env_color(N, 1.0);
    let env_bounce = mix(env_n, max(env_n, studio_env_color(Ng, 1.0) * 0.82), grout_w * 0.55);

    let L2 = normalize(vec3<f32>(-0.72, 0.36, 0.58));
    let NdotL2 = max(dot(N, L2), 0.0);
    var shaded = (s.albedo) * recess_ao * (
        vec3<f32>(1.15, 1.12, 1.06) * NdotL_soft * 0.92 * s.light_visibility +
        vec3<f32>(0.42, 0.45, 0.50) * NdotL2 * 0.55 +
        env_bounce * 0.72
    );

    // 极柔和的哑光陶瓷微弱掠射反光（填缝剂几乎无反光）
    let NdotV = max(dot(N, V), 0.001);
    let f_matte = (0.015 + 0.14 * pow(1.0 - NdotV, 5.0)) * (1.0 - s.roughness * 0.72) * s.specular_mask;
    let env_ref = studio_env_color(reflect(-V, N), s.roughness);
    shaded = shaded * (1.0 - f_matte) + env_ref * f_matte;

    shaded += s.albedo * vec3<f32>(0.14, 0.135, 0.13) * max(-Ng.y, 0.0) * 0.38;
    let rim = pow(1.0 - max(dot(Ng, V), 0.0), 3.0);
    shaded += vec3<f32>(0.05, 0.054, 0.06) * rim;
    return shaded;
}

// 柔和楼梯间窗光/长条柔光箱反射环境（让透漆木纹、流平波纹与浅磕坑自然显形）
fn handrail_env_color(rd: vec3<f32>, rough: f32) -> vec3<f32> {
    let y = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
    let horizon = vec3<f32>(0.46, 0.455, 0.45);
    let zenith  = vec3<f32>(0.27, 0.285, 0.31);
    let ground  = vec3<f32>(0.16, 0.155, 0.15);
    var col = select(
        mix(ground, horizon, pow(y * 2.0, 1.15)),
        mix(horizon, zenith, pow(clamp(rd.y, 0.0, 1.0), 0.7)),
        rd.y >= 0.0
    );

    // 柔和连续的楼梯间天光/长条窗反射（稍宽柔和亮区，让漆面流平波浪、磕坑、微裂痕与木纤维在更宽角度内清晰显形）
    let panel_gain = 1.0 - smoothstep(0.44, 0.96, rough);
    let feather = 0.26 + rough * 0.54;

    let p1 = rect_panel_light(rd, vec3<f32>(0.46, 0.65, 0.60), vec3<f32>(0.0, 1.0, 0.0), vec2<f32>(0.46, 0.24), feather);
    let s1_dir = normalize(vec3<f32>(0.46, 0.65, 0.60));
    let lobe1 = pow(max(dot(rd, s1_dir), 0.0), max(2.8, 30.0 * pow(1.0 - rough, 2.1)));
    col += vec3<f32>(1.52, 1.54, 1.62) * (p1 * 0.48 + lobe1 * 0.86) * panel_gain;

    let p2 = rect_panel_light(rd, vec3<f32>(-0.74, 0.42, 0.50), vec3<f32>(0.0, 1.0, 0.0), vec2<f32>(0.28, 0.30), feather * 1.35);
    let s2_dir = normalize(vec3<f32>(-0.74, 0.42, 0.50));
    let lobe2 = pow(max(dot(rd, s2_dir), 0.0), max(2.0, 18.0 * pow(1.0 - rough, 1.9)));
    col += vec3<f32>(0.76, 0.82, 0.92) * (p2 * 0.48 + lobe2 * 0.62) * panel_gain;

    let s3_dir = normalize(vec3<f32>(0.02, 0.95, 0.30));
    let lobe3 = pow(max(dot(rd, s3_dir), 0.0), max(1.4, 8.5 * pow(1.0 - rough, 1.7)));
    col += vec3<f32>(0.58, 0.59, 0.63) * lobe3;

    return col;
}

fn shade_lacquer(scene: StudioHit, s: MaterialSurface) -> vec3<f32> {
    let Ng = scene.normal;
    let V = scene.view;
    let N = s.normal;
    let T_s = s.tangent;
    let B_s = cross(N, T_s);
    let rough = s.roughness;
    let albedo = s.albedo;
    let aniso = s.anisotropy;
    let key_dir = studio_key(MODEL_LACQUER);
    let fill_dir = vec3<f32>(-0.80, 0.38, 0.42);

    var shaded = eval_aniso_ggx(N, T_s, B_s, V, key_dir, vec3<f32>(2.05, 2.02, 1.98), albedo, rough, aniso);
    shaded += eval_aniso_ggx(N, T_s, B_s, V, fill_dir, vec3<f32>(0.82, 0.88, 0.96), albedo, rough, aniso * 0.85);

    let R = reflect(-V, N);
    let NdotV = clamp(dot(N, V), 0.001, 1.0);
    // 醇酸树脂清漆面反射：主宽光泽 + 细腻清漆锐利层（还原厚漆润泽感同时凸显木纹、凹凸与微裂）
    let f_coat = 0.045 + (max((1.0 - rough) * 0.92 + 0.06, 0.045) - 0.045) * pow(max(1.0 - NdotV, 0.0), 5.0);
    let coat_rough = s.clearcoat_roughness;
    let env_spec = mix(handrail_env_color(R, rough), handrail_env_color(R, coat_rough), s.clearcoat);
    let env_diff = handrail_env_color(N, 1.0);

    shaded += env_spec * f_coat * (1.0 - rough * 0.30) * 1.24;
    shaded += albedo * env_diff * 0.65 * s.ao;
    shaded += albedo * vec3<f32>(0.18, 0.165, 0.155) * max(-Ng.y, 0.0) * 0.45;

    let rim = pow(1.0 - clamp(dot(Ng, V), 0.0, 1.0), 3.0);
    shaded += vec3<f32>(0.072, 0.076, 0.085) * rim;
    return shaded;
}

fn studio_key(model: u32) -> vec3<f32> {
    switch model {
        case MODEL_FABRIC: { return vec3<f32>(0.62, 0.72, 0.60); }
        case MODEL_PAINT: { return vec3<f32>(0.48, 0.60, 0.64); }
        case MODEL_GLAZE: { return vec3<f32>(0.42, 0.58, 0.70); }
        case MODEL_MATTE: { return vec3<f32>(0.45, 0.60, 0.66); }
        case MODEL_LACQUER: { return vec3<f32>(0.50, 0.67, 0.60); }
        default: { return vec3<f32>(0.62, 0.72, 0.60); }
    }
}

fn preview_key(rig: u32, model: u32) -> vec3<f32> {
    if (rig == 1u) { return normalize(vec3<f32>(0.35, 0.50, 1.0)); }
    if (rig == 2u) { return normalize(vec3<f32>(-1.0, 0.20, 0.12)); }
    return studio_key(model);
}

fn preview_shade(rig: u32, model: u32, scene: StudioHit, s: MaterialSurface, key: vec3<f32>) -> vec3<f32> {
    // Matched white lights: only the angle changes between the reference rigs.
    if (rig != 0u) {
        let N = s.normal;
        let T = s.tangent;
        let direct = eval_coated_ggx(N, T, cross(N, T), scene.view, key, vec3<f32>(2.4),
            s.albedo, s.roughness, s.anisotropy, s.clearcoat, s.clearcoat_roughness,
            s.specular_mask * s.specular_ao);
        let ambient = s.albedo * (0.16 * s.ao);
        let sheen = s.sheen * 0.22 * pow(1.0 - saturate(dot(N, scene.view)), 3.0) * saturate(dot(N, key));
        return ambient + (direct + sheen) * s.light_visibility;
    }
    switch model {
        case MODEL_FABRIC: { return shade_fabric(scene, s); }
        case MODEL_PAINT: { return shade_paint(scene, s); }
        case MODEL_GLAZE: { return shade_glaze(scene, s); }
        case MODEL_MATTE: { return shade_matte(scene, s); }
        case MODEL_LACQUER: { return shade_lacquer(scene, s); }
        default: { return shade_stone(scene, s); }
    }
}
struct SphereHit {
    normal: vec3<f32>,
    coverage: f32,
};

// Sphere at the origin, with a camera aimed at its center.
fn sphere_hit(ro: vec3<f32>, rd: vec3<f32>, p: vec2<f32>, focal: f32, height: f32, radius_m: f32) -> SphereHit {
    let b = dot(ro, rd);
    let c = dot(ro, ro) - radius_m * radius_m;
    let disc = b * b - c;
    // Extend the tangent normal across the outer half pixel.
    let edge_px = (focal * radius_m / sqrt(c) - length(p)) * (0.5 * height);
    let coverage = clamp(0.5 + edge_px, 0.0, 1.0);
    let t = -b - sqrt(max(disc, 0.0));
    let pos = ro + rd * t;
    let Ng = normalize(pos);
    return SphereHit(Ng, coverage);
}
struct BoxHit {
    position: vec3<f32>,
    normal: vec3<f32>,
    dx: vec3<f32>,
    dy: vec3<f32>,
    coverage: f32,
};

fn box_face(ro: vec3<f32>, v: vec3<f32>, dx: vec3<f32>, dy: vec3<f32>,
            extent: vec3<f32>, i: u32) -> BoxHit {
    var hit: BoxHit;
    // Each axis has at most one front face. Adjacent faces share edge pixels.
    let side = sign(ro[i]);
    let gap = abs(ro[i]) - extent[i];
    let den = side * v[i];
    if (gap <= 0.0 || den <= 1e-7) { return hit; }

    // Test projected edges before perspective division so both faces get the same filter width.
    let q = ro * den - v * gap;
    let edge = ro - sign(q) * extent;
    let width = abs(edge * (side * dx[i]) - dx * gap) + abs(edge * (side * dy[i]) - dy * gap);
    let margin = extent * den - abs(q);
    let w = saturate(vec3<f32>(0.5) + margin / max(width, vec3<f32>(1e-8)));
    hit.coverage = w[(i + 1u) % 3u] * w[(i + 2u) % 3u];

    var n = vec3<f32>(0.0);
    n[i] = side;
    hit.normal = n;
    hit.position = clamp(q / den, -extent, extent);
    let t = gap / den;
    hit.dx = t * (v * (dx[i] / v[i]) - dx);
    hit.dy = t * (v * (dy[i] / v[i]) - dy);
    return hit;
}

struct Uniforms {
    resolution: vec2<f32>,
    time: f32,
    delta_time: f32,
    mouse: vec4<f32>,
    frame: u32,
    zoom: f32,
    preview_flags: u32, // Bit 0: box. Bits 8-15: light rig. Bits 16-23: inspection channel.
    material_scale: f32,
    quat: vec4<f32>,
};
@group(0) @binding(0) var<uniform> u: Uniforms;

const SPHERE_RADIUS_M = 0.300;
const BOX_HALF_SIZE_M = vec3<f32>(0.234, 0.216, 0.162);

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VertexOutput {
    var pos = array<vec2<f32>, 3>(vec2<f32>(-1, -1), vec2<f32>(3, -1), vec2<f32>(-1, 3));
    let p = pos[vid];
    return VertexOutput(vec4<f32>(p, 0, 1), p * 0.5 + 0.5);
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let aspect = u.resolution.x / u.resolution.y;
    let ndc = in.uv * 2.0 - 1.0;
    let p = vec2<f32>(ndc.x * aspect, ndc.y);

    let ro = vec3<f32>(0.0, 0.066, 0.825) * max(u.zoom, 0.45);
    let cw = normalize(-ro);
    let cu = normalize(cross(cw, vec3<f32>(0.0, 1.0, 0.0)));
    let cv = cross(cu, cw);
    let focal = 2.1;
    let rd = normalize(p.x * cu + p.y * cv + focal * cw);

    let rig = (u.preview_flags >> 8u) & 255u;
    let channel = (u.preview_flags >> 16u) & 255u;
    let background = studio_background(p, ro / SPHERE_RADIUS_M, rd);
    let sphere = sphere_hit(ro, rd, p, focal, u.resolution.y, SPHERE_RADIUS_M);
    let n = normalize(quat_rotate(u.quat, sphere.normal));
    let v = quat_rotate(u.quat, -rd);
    let key = preview_key(rig, MATERIAL_MODEL);
    let light = quat_rotate(u.quat, key);
    let origin = quat_rotate(u.quat, ro);
    let q_inv = vec4<f32>(-u.quat.xyz, u.quat.w);
    let base = material_input(n * SPHERE_RADIUS_M, n, v, light);
    let dx = dpdx(base.view);
    let dy = dpdy(base.view);
    var params = default_material_params();
    params.scale = u.material_scale;

    var accum = vec4<f32>(0.0);
    let box = (u.preview_flags & 1u) != 0u;
    for (var i = 0u; i < select(1u, 3u, box); i++) {
        var input = base;
        var normal = sphere.normal;
        var coverage = sphere.coverage;
        if (box) {
            let face = box_face(origin, base.view, dx, dy, BOX_HALF_SIZE_M, i);
            coverage = face.coverage;
            normal = quat_rotate(q_inv, face.normal);
            input = MaterialInput(face.position, face.normal, base.view, face.dx, face.dy, base.light);
        }
        if (coverage <= 0.0) { continue; }
        var s = evaluate_material(input, params);
        // Inspection buffers are raw object-space data; exclude partially covered pixels.
        if (channel != 0u) {
            if (coverage < 1.0) { continue; }
            switch channel {
                case 1u: { return vec4<f32>(s.albedo, s.roughness); }
                case 2u: { return vec4<f32>(s.normal * 0.5 + 0.5, s.specular_mask); }
                default: { return vec4<f32>(input.position + 0.5, 1.0); }
            }
        }
        s.normal = normalize(quat_rotate(q_inv, s.normal));
        s.tangent = normalize(quat_rotate(q_inv, s.tangent));
        let lit = preview_shade(rig, MATERIAL_MODEL, StudioHit(normal, -rd), s, key);
        accum += vec4<f32>(aces_tonemap(lit), 1.0) * coverage;
    }
    if (channel != 0u) { return vec4<f32>(0.0); }
    let rgb = accum.rgb + aces_tonemap(background) * max(1.0 - accum.a, 0.0);
    return vec4<f32>(rgb / max(1.0, accum.a), 1.0);
}
