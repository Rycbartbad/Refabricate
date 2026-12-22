// @static-preview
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

// All directions and position derivatives are in the same object space.
struct MaterialInput {
    position: vec3<f32>,
    normal: vec3<f32>,
    view: vec3<f32>,
    dx: vec3<f32>,
    dy: vec3<f32>,
    light: vec3<f32>,
};

struct MaterialParams {
    scale: f32,
    offset: vec3<f32>,
    tint: vec3<f32>,
    roughness_bias: f32,
    normal_strength: f32,
};

fn default_material_params() -> MaterialParams {
    return MaterialParams(1.0, vec3<f32>(0), vec3<f32>(1), 0.0, 1.0);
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
// =========================================================================
// shaders/materials/tile/matte_speckled_strip_tile.wgsl
// 哑光灰色通体麻点条形砖（外墙/楼梯间墙裙通体条砖）
//
// 物理制作过程：
//   1. 干压/挤出细长条形通体坯体（~1:4 比例），直角微倒边，无亮面釉层
//   2. 坯料混入天然黑色/深灰铁矿砂粒，烧结后呈双尺度不规则麻点与轻微晕边
//   3. 表面具干爽哑光的细陶微粒肌理与轻微窑变批次色差
//   4. 宽而粗的深凹灰水泥砂浆勾缝（含粗砂粒、抹缝起伏、砖边残余薄灰）
//   5. 随球体旋转的切线基 (Tu, Tv) 与解析频率过滤，保证动态凹槽阴影与零摩尔纹
// =========================================================================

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
// core/pbr.wgsl — 通用 PBR 光照、各向异性 GGX、ACES 色调映射与四元数旋转

fn aces_tonemap(x: vec3<f32>) -> vec3<f32> {
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn quat_rotate(q: vec4<f32>, v: vec3<f32>) -> vec3<f32> {
    let t = 2.0 * cross(q.xyz, v);
    return v + q.w * t + cross(q.xyz, t);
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

@group(0) @binding(1) var tile_tex: texture_2d<f32>;
@group(0) @binding(2) var tile_sampler: sampler;
@group(0) @binding(3) var tile_normal_tex: texture_2d<f32>;
@group(0) @binding(4) var tile_aniso_tex: texture_2d<f32>;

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

struct BakeOutput {
    @location(0) albedo_rough: vec4<f32>,
    @location(1) normal_height: vec4<f32>,
    @location(2) aniso_data: vec4<f32>,
};

const TILE_COLS: f32 = 2.0;          // 无缝平铺横向砖数
const TILE_ROWS: f32 = 8.0;          // 无缝平铺纵向砖数（1:4 比例条形砖）
const GROUT_HALF_W: f32 = 0.0145;    // 较宽但不过分厚重的灰水泥勾缝半宽
const BEVEL_W: f32 = 0.0080;         // 干压通体砖利落微倒边宽度

struct TileJoint {
    grout_mask: f32,
    bevel_slope: vec2<f32>,
    bevel_ao: f32,
    tile_id: vec2<f32>,
    grout_u_x: f32,
    grout_u_y: f32,
    in_gx: f32,
    in_gy: f32,
    d_x: f32,
    d_y: f32,
    edge_smudge: f32,
};

fn eval_tile_joint(uv: vec2<f32>) -> TileJoint {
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

    let in_gx = 1.0 - smoothstep(GROUT_HALF_W - 0.0018, GROUT_HALF_W + 0.0018, d_x);
    let in_gy = 1.0 - smoothstep(GROUT_HALF_W - 0.0018, GROUT_HALF_W + 0.0018, d_y);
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
    return TileJoint(grout_mask, vec2<f32>(sx, sy), bevel_ao, vec2<f32>(id_x, id_y), grout_u_x, grout_u_y, in_gx, in_gy, d_x, d_y, edge_smudge);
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
    let tj = eval_tile_joint(uv);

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
// 2. 统一单材质球影棚预览
// ==========================================

struct Material {
    albedo: vec3<f32>,
    roughness: f32,
    normal_obj: vec3<f32>,
    tile_mask: f32,
};

fn sample_tile_3d(p: vec3<f32>, n: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> Material {
    let w = pow(abs(n), vec3<f32>(28.0));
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

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let scale = max(params.scale, 0.0001);
    let Ng = input.normal;
    let V = input.view;
    let P = input.position * scale + params.offset;
    let tile = 0.68;
    let p_obj = P * tile;
    let dpx = input.dx * (scale * tile);
    let dpy = input.dy * (scale * tile);
    let px_size = max(length(input.dx), length(input.dy)) * scale;

    let mat = sample_tile_3d(p_obj, Ng, dpx, dpy);

    let T = surface_tangent(Ng, vec3<f32>(1, 0, 0));
    let B = cross(Ng, T);
    var N = normalize(mat.normal_obj);

    let grout_w = 1.0 - mat.tile_mask;
    var grout_albedo_detail: f32 = 1.0;
    var lip_cast_shadow: f32 = 1.0;
    let L1 = input.light;

    // 实时细陶干爽微粒法线（正视清晰，远景/掠射角平滑衰减）
    let view_aa = smoothstep(0.10, 0.28, max(dot(Ng, V), 0.0));
    let w_clay = (1.0 - smoothstep(0.32, 0.92, px_size * 520.0)) * view_aa;
    let cn1 = (noise3(P * 520.0 + vec3<f32>(2.1, 9.4, 5.7)) - 0.5) * w_clay;
    let cn2 = (noise3(P * 520.0 + vec3<f32>(14.3, 3.8, 11.2)) - 0.5) * w_clay;
    N = normalize(N + (T * cn1 + B * cn2) * 0.085 * mat.tile_mask);

    if (grout_w > 0.02) {
        let is_x = abs(Ng.x) >= abs(Ng.y) && abs(Ng.x) >= abs(Ng.z);
        let is_y = !is_x && abs(Ng.y) >= abs(Ng.z);
        let uv_dom = select(select(p_obj.xy, p_obj.xz, is_y), p_obj.zy, is_x);
        let obj_u = select(select(vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(1.0, 0.0, 0.0), is_y), vec3<f32>(0.0, 0.0, 1.0), is_x);
        let obj_v = select(select(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(0.0, 0.0, 1.0), is_y), vec3<f32>(0.0, 1.0, 0.0), is_x);

        let axis_u_w = obj_u;
        let axis_v_w = obj_v;
        let Tu = normalize((axis_u_w - Ng * dot(axis_u_w, Ng)) + vec3<f32>(1e-6));
        let Tv = normalize((axis_v_w - Ng * dot(axis_v_w, Ng)) + vec3<f32>(1e-6));

        let tj_r = eval_tile_joint(uv_dom);
        let g_asym = noise3(P * 42.0 + vec3<f32>(2.3, 8.7, 4.1));
        let g_depth = noise3(P * 68.0 + vec3<f32>(13.5, 1.9, 6.4));
        let g_prof = noise3(P * 120.0 + vec3<f32>(5.2, 11.8, 3.3));
        let u_x_irr = clamp(tj_r.grout_u_x + (g_asym - 0.5) * 0.38 + (g_prof - 0.5) * 0.16, -1.0, 1.0);
        let u_y_irr = clamp(tj_r.grout_u_y + (g_prof - 0.5) * 0.38 + (g_asym - 0.5) * 0.16, -1.0, 1.0);

        let w_wall = (1.0 - smoothstep(0.0050, 0.015, px_size * tile)) * view_aa;
        let w_gm1 = (1.0 - smoothstep(0.38, 1.05, px_size * 145.0)) * view_aa;
        let w_gm3 = (1.0 - smoothstep(0.35, 0.98, px_size * 280.0)) * view_aa;
        let w_gn1 = (1.0 - smoothstep(0.34, 0.95, px_size * 520.0)) * view_aa;
        let w_gn2 = (1.0 - smoothstep(0.30, 0.88, px_size * 1050.0)) * view_aa;

        // 浅凹柔和的灰水泥槽坡度（不过深、不过陡）
        let wall_amp = (0.22 + 0.14 * g_depth) * w_wall;
        let s_x = sin(abs(u_x_irr) * 2.55) * mix(1.0, 0.52, smoothstep(0.74, 1.0, abs(u_x_irr)));
        let s_y = sin(abs(u_y_irr) * 2.55) * mix(1.0, 0.52, smoothstep(0.74, 1.0, abs(u_y_irr)));
        let wall_x = -sign(u_x_irr) * max(s_x, 0.0) * wall_amp * tj_r.in_gx * (1.0 - tj_r.in_gy);
        let wall_y = -sign(u_y_irr) * max(s_y, 0.0) * wall_amp * tj_r.in_gy * (1.0 - tj_r.in_gx);

        // 粗砂水泥砂浆三层起伏
        let gm1 = (noise3(P * 145.0 + vec3<f32>(4.7, 9.2, 2.5)) - 0.5) * w_gm1;
        let gm2 = (noise3(P * 145.0 + vec3<f32>(15.1, 3.6, 11.8)) - 0.5) * w_gm1;
        let gm3 = (noise3(P * 280.0 + vec3<f32>(7.3, 14.2, 8.9)) - 0.5) * w_gm3;
        let gm4 = (noise3(P * 280.0 + vec3<f32>(21.4, 6.1, 1.7)) - 0.5) * w_gm3;
        let gn1 = (noise3(P * 520.0 + vec3<f32>(3.1, 7.4, 1.9)) - 0.5) * w_gn1;
        let gn2 = (noise3(P * 1050.0 + vec3<f32>(11.3, 2.7, 9.5)) - 0.5) * w_gn2;
        let gn3 = (noise3(P * 520.0 + vec3<f32>(19.2, 5.1, 14.3)) - 0.5) * w_gn1;
        let gn4 = (noise3(P * 1050.0 + vec3<f32>(6.8, 17.9, 4.2)) - 0.5) * w_gn2;

        let gx_g = wall_x + gm1 * 0.48 + gm3 * 0.36 + gn1 * 0.46 + gn2 * 0.30;
        let gy_g = wall_y + gm2 * 0.48 + gm4 * 0.36 + gn3 * 0.46 + gn4 * 0.30;
        let grout_n_w = normalize(Ng + Tu * gx_g + Tv * gy_g);
        N = normalize(mix(N, grout_n_w, grout_w));

        grout_albedo_detail = mix(1.0, 1.0 + 0.08 * gm1 + 0.11 * gn1 + 0.07 * gn2, grout_w);

        // 随球体旋转的真实砖唇遮挡阴影
        let l_u = dot(L1, Tu);
        let l_v = dot(L1, Tv);
        let occ_x = smoothstep(-0.20, 0.78, u_x_irr * sign(l_u)) * abs(l_u) * tj_r.in_gx * (1.0 - tj_r.in_gy);
        let occ_y = smoothstep(-0.20, 0.78, u_y_irr * sign(l_v)) * abs(l_v) * tj_r.in_gy * (1.0 - tj_r.in_gx);
        let occ = clamp(max(occ_x, occ_y) * (0.72 + 0.50 * g_depth), 0.0, 1.0) * w_wall;
        lip_cast_shadow = mix(1.0, 1.0 - 0.12 * occ, grout_w);
    }
    var surface = material_surface(params, Ng, mat.albedo, mat.roughness, N, T);
    surface.albedo *= grout_albedo_detail;
    surface.ao = mix(1.0, 0.93, grout_w);
    surface.specular_mask = 1.0 - grout_w;
    surface.light_visibility = lip_cast_shadow;
    return surface;
}
struct StudioHit {
    background: vec3<f32>,
    normal: vec3<f32>,
    view: vec3<f32>,
    coverage: f32,
};

fn studio_origin(zoom: f32) -> vec3<f32> {
    return vec3<f32>(0.0, 0.22, 2.75) * max(zoom, 0.45);
}

fn studio_sphere(uv: vec2<f32>, resolution: vec2<f32>, zoom: f32) -> StudioHit {
    let aspect = resolution.x / resolution.y;
    let ndc = uv * 2.0 - 1.0;
    let p = vec2<f32>(ndc.x * aspect, ndc.y);

    let ro = studio_origin(zoom);
    let cw = normalize(-ro);
    let cu = normalize(cross(cw, vec3<f32>(0.0, 1.0, 0.0)));
    let cv = cross(cu, cw);
    let focal = 2.1;
    let rd = normalize(p.x * cu + p.y * cv + focal * cw);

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
    // Project the unit sphere and extend the tangent normal across the outer half pixel.
    let edge_px = (focal / sqrt(c) - length(p)) * (0.5 * resolution.y);
    let coverage = clamp(0.5 + edge_px, 0.0, 1.0);
    let t = -b - sqrt(max(disc, 0.0));
    let pos = ro + rd * t;
    let Ng = normalize(pos);
    return StudioHit(col, Ng, -rd, coverage);
}

struct Uniforms {
    resolution: vec2<f32>,
    time: f32,
    delta_time: f32,
    mouse: vec4<f32>,
    frame: u32,
    zoom: f32,
    geometry: u32,
    material_scale: f32,
    quat: vec4<f32>,
};
@group(0) @binding(0) var<uniform> u: Uniforms;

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

struct PreviewSample {
    hit: StudioHit,
    surface_input: MaterialInput,
};

struct PreviewPixel {
    sphere: PreviewSample,
    params: MaterialParams,
    origin: vec3<f32>,
    view_dx: vec3<f32>,
    view_dy: vec3<f32>,
    face_count: u32,
};

fn preview_pixel(uv: vec2<f32>, key: vec3<f32>) -> PreviewPixel {
    let hit = studio_sphere(uv, u.resolution, u.zoom);
    let n = normalize(quat_rotate(u.quat, hit.normal));
    let v = quat_rotate(u.quat, hit.view);
    var params = default_material_params();
    // Older gallery hosts leave the two padding slots zeroed.
    if (u.material_scale > 0.0) { params.scale = u.material_scale; }
    let input = material_input(n, n, v, quat_rotate(u.quat, key));
    return PreviewPixel(PreviewSample(hit, input), params, quat_rotate(u.quat, studio_origin(u.zoom)),
        dpdx(input.view), dpdy(input.view), select(1u, 3u, u.geometry == 1u));
}

fn preview_face(pixel: PreviewPixel, i: u32) -> PreviewSample {
    var sample = pixel.sphere;
    if (u.geometry != 1u) { return sample; }

    // Each axis has at most one front face. Adjacent faces share edge pixels.
    let extent = vec3<f32>(0.78, 0.72, 0.54);
    let ro = pixel.origin;
    let v = sample.surface_input.view;
    let side = sign(ro[i]);
    let gap = abs(ro[i]) - extent[i];
    let den = side * v[i];
    sample.hit.coverage = 0.0;
    if (gap <= 0.0 || den <= 1e-7) { return sample; }

    // Test projected edges before perspective division so both faces get the same filter width.
    let q = ro * den - v * gap;
    let edge = ro - sign(q) * extent;
    let dx = pixel.view_dx;
    let dy = pixel.view_dy;
    let width = abs(edge * (side * dx[i]) - dx * gap) + abs(edge * (side * dy[i]) - dy * gap);
    let margin = extent * den - abs(q);
    let w = saturate(vec3<f32>(0.5) + margin / max(width, vec3<f32>(1e-8)));
    sample.hit.coverage = w[(i + 1u) % 3u] * w[(i + 2u) % 3u];

    var n = vec3<f32>(0.0);
    n[i] = side;
    sample.hit.normal = quat_rotate(vec4<f32>(-u.quat.xyz, u.quat.w), n);
    sample.surface_input.normal = n;
    sample.surface_input.position = clamp(q / den, -extent, extent);
    let t = gap / den;
    sample.surface_input.dx = t * (v * (dx[i] / v[i]) - dx);
    sample.surface_input.dy = t * (v * (dy[i] / v[i]) - dy);
    return sample;
}

fn preview_resolve(pixel: PreviewPixel, accum: vec4<f32>) -> vec4<f32> {
    let bg = aces_tonemap(pixel.sphere.hit.background);
    let rgb = accum.rgb + bg * max(1.0 - accum.a, 0.0);
    return vec4<f32>(rgb / max(1.0, accum.a), 1.0);
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let pixel = preview_pixel(in.uv, vec3<f32>(0.45, 0.60, 0.66));
    var accum = vec4<f32>(0.0);
    for (var i = 0u; i < pixel.face_count; i++) {
        let sample = preview_face(pixel, i);
        let scene = sample.hit;
        if (scene.coverage <= 0.0) { continue; }
        let s = evaluate_material(sample.surface_input, pixel.params);
        let Ng = scene.normal;
        let V = scene.view;
        let q_inv = vec4<f32>(-u.quat.xyz, u.quat.w);
        let N = normalize(quat_rotate(q_inv, s.normal));

        let L1 = normalize(vec3<f32>(0.45, 0.60, 0.66));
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
        accum += vec4<f32>(aces_tonemap(shaded), 1.0) * scene.coverage;
    }
    return preview_resolve(pixel, accum);
}
