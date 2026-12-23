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
// =========================================================================
// shaders/materials/wood/lacquered_ash_cabinet.wgsl
// 灰白水曲柳/灰橡木斑驳横纵交织木纹柜门板（干爽清哑柔光木面 + 多频斑驳纤维纹理 + 粗糙开放木纹）
//
// 物理制作工艺与多尺度纹理层级（基于实拍图 1:1 微观裁剪与 2D 频谱剖析构建）：
//   1. v_col_rhythm : 低频自然长竖纹明暗木带（构成原图温和纵向分界节奏，无刻意人工切块硬缝、无脏污霉斑云块）
//   2. h_wood_bands : 密排多频横向拉丝木纹沟带（经高频竖向与颗粒斑驳实时啃蚀破碎，呈干爽斑驳纤维带，杜绝平滑黑线）
//   3. v_cross_mesh : 曲折断续的纵向交织木射线裂纹 + 高频细密竖向木纤维齿感（与横纹交织出标志性斑驳布纹木感）
//   4. dry_mottle   : 全域细密干爽擦白斑驳微颗粒与纤维微浮雕（亮暗区域皆充满真实木质纤维纹理，绝无孤立模糊黑点）
//   5. matte_finish : 薄涂清哑木器饰面（凸起浅木台面呈干爽顺滑微光，凹陷斑驳纹路与木孔呈干涩粗糙哑光）
//   6. cabinet_wear : 非周期 3D 物体空间自然使用磨损（手摩微润包浆 vs 干涩擦旧泛哑区、自然冷暖氧化、细划痕与极稀疏暖褐小点）
//
// 宿主精度适配（零修改 src/ 与 shaders/core/）：
//   - 法线采用 NORMAL_PACK_SCALE 放大打包进 Rgba8Unorm，兼顾清晰斑驳微浮雕与无量化色带精度
//   - Albedo 在 fs_bake 中按 sRGB 编码存储并在 evaluate_material 解回线性，保护浅暖灰与深褐灰细微色阶
//   - aniso_data 通道复用：r=0.5, g=pore_ao, b=aniso_strength, a=smooth_wood_mask（驱动台面丝滑柔光 vs 纹路粗糙哑光对比）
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

// ==========================================
// 可调核心参数（方便按实拍参考图精细微调）
// ==========================================
const LIGHT_WOOD_SRGB: vec3<f32> = vec3<f32>(0.500, 0.480, 0.456);  // 斑驳擦白浅暖灰木台面色 (sRGB)
const MID_WOOD_SRGB: vec3<f32>   = vec3<f32>(0.402, 0.378, 0.356);  // 中间过渡灰褐木纤维色 (sRGB)
const DEEP_WOOD_SRGB: vec3<f32>  = vec3<f32>(0.222, 0.194, 0.178);  // 深暖褐灰粗糙木纹与斑驳孔隙色 (sRGB)
const GRAIN_REPEAT_M: f32 = 0.471;            // 单个无缝周期贴图对应的物体空间物理尺度（米）
const WEAR_DOMAIN_M: f32 = 0.300;             // 非周期 3D 磨损、压痕与微颗粒的物体空间基准尺度（米）
const NORMAL_PACK_SCALE: f32 = 4.0;           // 8-bit 法线放大打包系数（最大坡度 ±0.25 ≈ ±14°，清晰承托斑驳浮雕）

const BASE_PLATEAU_ROUGHNESS: f32 = 0.460;    // 清哑木面光滑台面基础粗糙度（干爽丝绒木质感，绝不发油亮塑料光）
const GROOVE_ROUGHNESS: f32 = 0.920;          // 凹陷斑驳木纹与粗糙孔隙内部粗糙度（干涩原木哑光，强触感对比）
const SEALER_SHEEN_STRENGTH: f32 = 0.46;      // 薄涂清哑饰面柔光权重（克制自然，呈现温和木面光泽不显油感）

const H_BAND_STRENGTH: f32 = 1.02;            // 横向主木纹斑驳纤维沟带强度
const V_CROSS_STRENGTH: f32 = 1.14;           // 纵向曲折破碎短竖纹与自然长竖纹带强度
const MOTTLE_GRAIN_STRENGTH: f32 = 1.18;      // 高频斑驳擦白破碎与干木纤维纹理强度
const FIBER_RELIEF_SCALE: f32 = 0.76;         // 斑驳木质纤维微浮雕法线起伏强度（克制不发搓衣板折棱）

const WEAR_AMOUNT: f32 = 0.85;                // 非周期 3D 使用磨损（手摩微润包浆 vs 干涩擦旧对比）
const SCRATCH_AMOUNT: f32 = 0.34;             // 非周期 3D 日常轻细划痕强度
const SPECK_STAIN_AMOUNT: f32 = 0.78;         // 非周期 3D 极稀疏微小黄褐树脂/老化点强度
const DENT_AMOUNT: f32 = 0.16;                // 非周期 3D 室内木柜极轻微浅压痕与板面缓起伏强度

@group(0) @binding(1) var wood_tex: texture_2d<f32>;
@group(0) @binding(2) var wood_sampler: sampler;
@group(0) @binding(3) var wood_normal_tex: texture_2d<f32>;
@group(0) @binding(4) var wood_aniso_tex: texture_2d<f32>;

// ==========================================
// 1. 严格整数周期斑驳横纵木纤维工艺场与 MRT 烘焙（2048×2048 + 12 级 Mipmap）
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

// 斑驳破碎型横向木纹沟带层：
//   结合高频竖向纤维齿感与干木斑驳颗粒，在每条横纹沿线每隔数像素自然啃蚀出深浅碎裂与白灰木纤维搭桥，
//   既有实拍图清晰的横纹韵律，又充满高 |gx| 斑驳木质纹理感，绝不呈现光滑黑线或孤立黑点。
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

// 曲折斑驳的纵向短竖纹/木射线锯裂层（高频 Y 向扭动 + 颗粒碎裂 + 粗细自然起伏，绝非针细直线）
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

// 完整斑驳横纵木纹工艺场（精确匹配实拍 2D 频谱：低频以自然竖带为主、中频密排斑驳横带、高频竖向+颗粒斑驳编织）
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
    // 1) 低频自然纵向木带节奏（实拍频谱 Band 1：72% 纵向、干净通透，无脏云霉斑）
    let v_col1 = tile_noise_aniso(uv + vec2<f32>(0.19, 0.37), vec2<f32>(6.0, 1.0)) - 0.5;
    let v_col2 = tile_noise_aniso(uv + vec2<f32>(0.63, 0.11), vec2<f32>(14.0, 2.0)) - 0.5;
    let v_col3 = tile_noise_aniso(uv + vec2<f32>(0.37, 0.71), vec2<f32>(28.0, 3.0)) - 0.5;
    let v_col_tone = (v_col1 * 0.46 + v_col2 * 0.34 + v_col3 * 0.20) * V_CROSS_STRENGTH;

    let meso_veil = tile_fbm_aniso(uv + vec2<f32>(0.27, 0.53), vec2<f32>(12.0, 10.0));
    let veil_light = smoothstep(0.28, 0.78, meso_veil + v_col1 * 0.24);

    // 2) 高频竖向纤维齿感 + 干爽斑驳微颗粒场（实拍频谱 Band 4 & 5 核心，对比度重扩展对抗均值方差坍缩）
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

    // 3) 横向密排斑驳木纹沟带（实拍频谱 Band 2 & 3 主角）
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

    // 4) 短促曲折的纵向交织斑驳短竖纹 + 极克制长竖纹轻丝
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

    // 5) 全域干爽斑驳颗粒木纤维微浮雕合成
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

// Default for both native and gallery previews. A later directive overrides it.
// @bake-size 2048x2048
struct BakeOutput {
    @location(0) albedo_rough: vec4<f32>,
    @location(1) normal_height: vec4<f32>,
    @location(2) aniso_data: vec4<f32>,
};

@fragment
fn fs_bake(@location(0) uv: vec2<f32>) -> BakeOutput {
    let wc = eval_wood_craft(uv);

    let eps = 0.00046;
    let hx = eval_wood_craft(uv + vec2<f32>(eps, 0.0)).height - eval_wood_craft(uv - vec2<f32>(eps, 0.0)).height;
    let hy = eval_wood_craft(uv + vec2<f32>(0.0, eps)).height - eval_wood_craft(uv - vec2<f32>(0.0, eps)).height;

    let normal_scale = 0.0142 * FIBER_RELIEF_SCALE;
    let nx = clamp(-hx / (2.0 * eps) * normal_scale, -0.45, 0.45);
    let ny = clamp(-hy / (2.0 * eps) * normal_scale, -0.45, 0.45);

    let light_lin = srgb_to_linear(LIGHT_WOOD_SRGB);
    let mid_lin   = srgb_to_linear(MID_WOOD_SRGB);
    let deep_lin  = srgb_to_linear(DEEP_WOOD_SRGB);

    var col_lin = mix(mid_lin, light_lin, 0.56 + wc.dry_tooth * 0.58 + wc.v_col_tone * 0.32);
    col_lin = mix(col_lin, mid_lin * 0.96, wc.mid_mottle_mask * 0.52);

    let tooth_tint = vec3<f32>(
        1.0 + wc.dry_tooth * 0.28 + wc.v_col_tone * 0.14,
        1.0 + wc.dry_tooth * 0.25 + wc.v_col_tone * 0.13,
        1.0 + wc.dry_tooth * 0.21 + wc.v_col_tone * 0.11
    );
    col_lin *= tooth_tint;

    col_lin = mix(col_lin, deep_lin * (1.0 + wc.dry_tooth * 0.38), wc.deep_wood_mask * 0.92);
    col_lin *= wc.pore_ao;

    let plateau_r = clamp(BASE_PLATEAU_ROUGHNESS + abs(wc.dry_tooth) * 0.16 - wc.v_col_tone * 0.04, 0.32, 0.60);
    let rough = clamp(mix(plateau_r, GROOVE_ROUGHNESS, pow(wc.rough_mask, 0.76)), 0.32, 0.95);

    let smooth_wood_mask = clamp(1.0 - pow(wc.rough_mask, 0.76) * 1.15, 0.02, 1.0);
    let aniso_strength = clamp((0.30 + (0.5 + wc.dry_tooth) * 0.24) * smooth_wood_mask, 0.04, 0.58);

    let albedo_srgb_packed = linear_to_srgb(col_lin);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(albedo_srgb_packed, rough);
    out.normal_height = vec4<f32>(
        clamp(nx * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        clamp(ny * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        1.0,
        clamp(wc.height, 0.0, 1.0)
    );
    out.aniso_data = vec4<f32>(0.5, wc.pore_ao, aniso_strength, smooth_wood_mask);
    return out;
}

// ==========================================
// 2. 物体空间三平面采样 + 3D 非周期自然使用磨损、微包浆与干爽斑驳木质表面评估
// ==========================================

struct SampledWood {
    albedo: vec3<f32>,
    roughness: f32,
    dn_obj: vec3<f32>,
    pore_ao: f32,
    aniso_strength: f32,
    smooth_wood_mask: f32,
    tangent_u_obj: vec3<f32>,
};

// 物体空间精确三平面采样（同时兼容球体、方盒与任意网格，±Z/±X 沿水平面连续环绕）
fn sample_cabinet_wood_3d(p: vec3<f32>, ng: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> SampledWood {
    let w_raw = pow(abs(ng), vec3<f32>(12.0));
    let w = w_raw / max(w_raw.x + w_raw.y + w_raw.z, 0.0001);

    let uv_x = vec2<f32>(p.z, p.y);
    let dx_x = vec2<f32>(dpx.z, dpx.y);
    let dy_x = vec2<f32>(dpy.z, dpy.y);

    let uv_y = vec2<f32>(p.x, p.z);
    let dx_y = vec2<f32>(dpx.x, dpx.z);
    let dy_y = vec2<f32>(dpy.x, dpy.z);

    let uv_z = vec2<f32>(p.x, p.y);
    let dx_z = vec2<f32>(dpx.x, dpx.y);
    let dy_z = vec2<f32>(dpy.x, dpy.y);

    let ar_x = textureSampleGrad(wood_tex, wood_sampler, uv_x, dx_x, dy_x);
    let ar_y = textureSampleGrad(wood_tex, wood_sampler, uv_y, dx_y, dy_y);
    let ar_z = textureSampleGrad(wood_tex, wood_sampler, uv_z, dx_z, dy_z);
    let ar = ar_x * w.x + ar_y * w.y + ar_z * w.z;

    let nh_x = textureSampleGrad(wood_normal_tex, wood_sampler, uv_x, dx_x, dy_x);
    let nh_y = textureSampleGrad(wood_normal_tex, wood_sampler, uv_y, dx_y, dy_y);
    let nh_z = textureSampleGrad(wood_normal_tex, wood_sampler, uv_z, dx_z, dy_z);

    let ad_x = textureSampleGrad(wood_aniso_tex, wood_sampler, uv_x, dx_x, dy_x);
    let ad_y = textureSampleGrad(wood_aniso_tex, wood_sampler, uv_y, dx_y, dy_y);
    let ad_z = textureSampleGrad(wood_aniso_tex, wood_sampler, uv_z, dx_z, dy_z);
    let ad = ad_x * w.x + ad_y * w.y + ad_z * w.z;

    let s_x = (nh_x.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;
    let s_y = (nh_y.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;
    let s_z = (nh_z.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;

    let gx_obj = vec3<f32>(1.0, 0.0, 0.0) - ng * ng.x;
    let gy_obj = vec3<f32>(0.0, 1.0, 0.0) - ng * ng.y;
    let gz_obj = vec3<f32>(0.0, 0.0, 1.0) - ng * ng.z;

    let dn_x = gz_obj * s_x.x + gy_obj * s_x.y;
    let dn_y = gx_obj * s_y.x + gz_obj * s_y.y;
    let dn_z = gx_obj * s_z.x + gy_obj * s_z.y;
    let dn_obj = dn_x * w.x + dn_y * w.y + dn_z * w.z;

    let t_lat = vec3<f32>(ng.z, 0.0, -ng.x);
    let sgn = select(-1.0, 1.0, dot(gx_obj, t_lat) >= 0.0);
    let tu_obj = normalize(t_lat * (1.0 - w.y) + gx_obj * (sgn * w.y) + vec3<f32>(1e-5, 0.0, 0.0));

    let albedo_lin = srgb_to_linear(clamp(ar.rgb, vec3<f32>(0.0), vec3<f32>(1.0)));
    return SampledWood(albedo_lin, ar.a, dn_obj, ad.g, ad.b, ad.a, tu_obj);
}

// 3) 整数位混合 3D 哈希与 C2 五次平滑值噪声（专供有限差分求法线，杜绝原生 wgpu FMA fract 跳变）
fn hash31_int(ip: vec3<i32>) -> f32 {
    var h = (bitcast<u32>(ip.x) * 374761393u)
          ^ (bitcast<u32>(ip.y) * 668265263u)
          ^ (bitcast<u32>(ip.z) * 2147483647u);
    h = (h ^ (h >> 13u)) * 1274126177u;
    h = h ^ (h >> 16u);
    return f32(h & 0x00ffffffu) * (1.0 / 16777216.0);
}

fn smooth_noise3(p: vec3<f32>) -> f32 {
    let i = floor(p);
    let f = p - i;
    let w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    let ii = vec3<i32>(i);
    let n000 = hash31_int(ii + vec3<i32>(0, 0, 0));
    let n100 = hash31_int(ii + vec3<i32>(1, 0, 0));
    let n010 = hash31_int(ii + vec3<i32>(0, 1, 0));
    let n110 = hash31_int(ii + vec3<i32>(1, 1, 0));
    let n001 = hash31_int(ii + vec3<i32>(0, 0, 1));
    let n101 = hash31_int(ii + vec3<i32>(1, 0, 1));
    let n011 = hash31_int(ii + vec3<i32>(0, 1, 1));
    let n111 = hash31_int(ii + vec3<i32>(1, 1, 1));
    let nx00 = mix(n000, n100, w.x);
    let nx10 = mix(n010, n110, w.x);
    let nx01 = mix(n001, n101, w.x);
    let nx11 = mix(n011, n111, w.x);
    return mix(mix(nx00, nx10, w.y), mix(nx01, nx11, w.y), w.z);
}

fn smooth_fbm3(p: vec3<f32>) -> f32 {
    var sum: f32 = 0.0;
    var amp: f32 = 0.5;
    var pos = p;
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * smooth_noise3(pos);
        pos = pos * 2.03 + vec3<f32>(17.1, 31.7, 9.3);
        amp *= 0.5;
    }
    return sum;
}

fn eval_panel_warp_height(pos: vec3<f32>) -> f32 {
    let broad = smooth_fbm3(pos * 2.2 + vec3<f32>(4.7, 11.3, 6.9)) - 0.47;
    let gentle = smooth_noise3(pos * 4.8 + vec3<f32>(19.1, 3.8, 14.2)) - 0.5;
    return broad * 0.72 + gentle * 0.28;
}

// 4) 极克制的室内木柜 3D 浅压痕（解析梯度 + 紧支集 C1 截断 r_max = 1.15 < 1.21）
struct DentResult {
    grad_obj: vec3<f32>,
    depth: f32,
};

fn eval_cabinet_dents_3d(ng: vec3<f32>, pos: vec3<f32>, scale: f32, prob: f32, seed: vec3<f32>) -> DentResult {
    let p = pos * scale;
    let i = floor(p);
    let f = fract(p);

    let r_max = 1.15;
    let inv_rmax2 = 1.0 / (r_max * r_max);

    var acc_grad = vec3<f32>(0.0);
    var acc_depth: f32 = 0.0;

    for (var z: i32 = -1; z <= 1; z++) {
        for (var y: i32 = -1; y <= 1; y++) {
            for (var x: i32 = -1; x <= 1; x++) {
                let off = vec3<f32>(f32(x), f32(y), f32(z));
                let cell = i + off;
                let rnd = dh_hash31(cell + seed);
                if (rnd > prob) { continue; }

                let center = off + dh_hash33(cell + seed + vec3<f32>(17.3, 41.9, 9.7)) * 0.56 + 0.22;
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
                let sz = mix(0.85, 1.15, fract(rnd * 29.3));

                let rel_s = vec3<f32>(rx * sx, ry * sy, rel.z * sz);
                let r2 = dot(rel_s, rel_s);
                let inv_rad2 = 1.0 / (rad * rad);
                let g1 = exp(-r2 * inv_rad2);
                if (g1 < 0.002) { continue; }

                let rim_k = 0.08;
                let g2 = exp(-r2 * (0.48 * inv_rad2));
                let f_prof = g1 - rim_k * g2;
                let amp = mix(0.35, 0.80, fract(rnd * 59.7));

                let gx_rot = rx * (sx * sx);
                let gy_rot = ry * (sy * sy);
                let d_vec = vec3<f32>(
                    gx_rot * ca + gy_rot * sa,
                    -gx_rot * sa + gy_rot * ca,
                    rel.z * (sz * sz)
                );
                let grad_f = (-2.0 * inv_rad2 * (g1 - rim_k * 0.48 * g2)) * d_vec;
                let grad_w = (-4.0 * one_m_u * inv_rmax2) * rel;
                acc_grad += amp * (win * grad_f + f_prof * grad_w);
                acc_depth += amp * max(f_prof, 0.0) * win;
            }
        }
    }

    let tangent_grad = acc_grad - ng * dot(acc_grad, ng);
    return DentResult(tangent_grad, clamp(acc_depth, 0.0, 1.0));
}

// 5) 非周期 3D 日常轻细划擦痕（2D 旋转法线梯度 + 每层像素足迹能量守恒抗锯齿）
struct ScratchEval {
    mask: f32,
    grad: vec2<f32>,
};

fn eval_cabinet_scratch(uv: vec2<f32>, cells: f32, prob: f32, seed: vec2<f32>, angle_spread: f32, px_cell: f32) -> ScratchEval {
    let p = uv * cells;
    let i = floor(p);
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
    let aa_gain = clamp(w_base / w_eff, 0.0, 1.0) * (1.0 - smoothstep(0.045, 0.145, px_cell));
    if (aa_gain < 0.002) { return ScratchEval(0.0, vec2<f32>(0.0)); }

    let along_fade = 1.0 - smoothstep(0.50, 1.0, d_along);
    let line = exp(-(d_perp * d_perp) / (w_eff * w_eff)) * along_fade;
    let weight = 0.45 + 0.55 * dh_hash21(i + seed + vec2<f32>(61.7, 9.3));
    let mask = line * weight * aa_gain;
    let slope = clamp(-signed_perp / max(w_eff, 0.005), -1.3, 1.3) * mask;
    return ScratchEval(mask, vec2<f32>(sa, ca) * slope);
}

fn eval_scratches_face(uv: vec2<f32>, px_uv: f32) -> ScratchEval {
    let sc1 = eval_cabinet_scratch(uv, 9.0, 0.20, vec2<f32>(5.2, 13.9), 1.35, px_uv * 9.0);
    let sc2 = eval_cabinet_scratch(uv, 18.0, 0.14, vec2<f32>(29.1, 4.6), 2.50, px_uv * 18.0);
    let sc3 = eval_cabinet_scratch(uv, 30.0, 0.10, vec2<f32>(43.7, 19.2), 3.14, px_uv * 30.0);
    let m = clamp(sc1.mask * 0.85 + sc2.mask * 0.68 + sc3.mask * 0.50, 0.0, 1.0);
    let g = sc1.grad + sc2.grad * 0.78 + sc3.grad * 0.55;
    return ScratchEval(m, clamp(g, vec2<f32>(-1.3), vec2<f32>(1.3)));
}

// 6) 极稀疏不规则微小琥珀褐树脂/使用小点（复刻参考图 crop1 偶见的微小暖琥珀点，2×2×2 无硬截断）
struct TinySpeck {
    mask: f32,
    rnd: f32,
};

fn eval_tiny_specks_3d(pos: vec3<f32>, scale: f32, prob: f32, seed: vec3<f32>, px_size: f32) -> TinySpeck {
    let px_cell = px_size * scale;
    let aa_dist = 1.0 - smoothstep(0.16, 0.44, px_cell);
    if (aa_dist < 0.004) { return TinySpeck(0.0, 0.0); }

    let p = pos * scale;
    let i0 = floor(p - 0.5);
    let f0 = p - i0;
    let jag = (noise3(pos * (scale * 16.0) + seed) - 0.5) * 0.38;

    var acc_m: f32 = 0.0;
    var dom_r: f32 = 0.0;

    for (var oz: i32 = 0; oz <= 1; oz++) {
        for (var oy: i32 = 0; oy <= 1; oy++) {
            for (var ox: i32 = 0; ox <= 1; ox++) {
                let off = vec3<f32>(f32(ox), f32(oy), f32(oz));
                let cell = i0 + off;
                let rnd = dh_hash31(cell + seed);
                if (rnd > prob) { continue; }

                let center = off + dh_hash33(cell + seed + vec3<f32>(13.7, 29.1, 7.3)) * 0.56 + 0.22;
                let rel = f0 - center;
                if (dot(rel, rel) >= 0.25) { continue; }

                let rad = mix(0.040, 0.076, fract(rnd * 73.1));
                let rad_eff = max(rad, px_cell * 0.85);
                let ratio = clamp(rad / rad_eff, 0.0, 1.0);
                let aa_gain = ratio * ratio * aa_dist;
                if (aa_gain < 0.004) { continue; }

                let d = max(length(rel) + jag * rad_eff * 0.55, 0.0);
                let m = (1.0 - smoothstep(rad_eff * 0.35, rad_eff, d)) * aa_gain;
                if (m > acc_m) {
                    acc_m = m;
                    dom_r = fract(rnd * 97.3);
                }
            }
        }
    }
    return TinySpeck(acc_m, dom_r);
}

const MATERIAL_MODEL = MODEL_PAINT;

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let Ng = input.normal;
    let V = input.view;
    let wear = material_coords(input, params, WEAR_DOMAIN_M);
    let P = wear.p;
    let px_size = wear.footprint;
    let uv = material_coords(input, params, GRAIN_REPEAT_M);

    let mat = sample_cabinet_wood_3d(uv.p, Ng, uv.dx, uv.dy);
    let view_aa = smoothstep(0.08, 0.26, max(dot(Ng, V), 0.0));

    let Tu = normalize((mat.tangent_u_obj - Ng * dot(mat.tangent_u_obj, Ng)) + vec3<f32>(1e-5, 0.0, 0.0));

    // A. 非周期 3D 物体空间柜门木板极缓起伏与轻微使用浅压痕
    let e_m = 0.008;
    let tv_obj = normalize(cross(Ng, Tu));
    let pw_0 = eval_panel_warp_height(P);
    let pw_u = eval_panel_warp_height(P + Tu * e_m);
    let pw_v = eval_panel_warp_height(P + tv_obj * e_m);
    let warp_dn_obj = (Tu * ((pw_0 - pw_u) / e_m) + tv_obj * ((pw_0 - pw_v) / e_m)) * (0.020 * DENT_AMOUNT * view_aa);

    let w_dent = (1.0 - smoothstep(0.08, 0.28, px_size * 4.0)) * view_aa;
    let dent1 = eval_cabinet_dents_3d(Ng, P, 3.8, 0.16, vec3<f32>(5.3, 17.1, 11.7));
    let dent2 = eval_cabinet_dents_3d(Ng, P + vec3<f32>(0.37, 0.19, 0.61), 8.2, 0.12, vec3<f32>(29.4, 7.8, 21.3));
    let dent_dn_obj = (dent1.grad_obj * 0.050 + dent2.grad_obj * 0.028) * DENT_AMOUNT * w_dent;
    let dent_depth = clamp(dent1.depth * 0.65 + dent2.depth * 0.45, 0.0, 1.0);

    // B. 非周期 3D 自然使用磨损（克制干净的光泽包浆 vs 干涩擦旧）
    let w_warp = vec3<f32>(
        fbm3(P * 1.5 + vec3<f32>(4.1, 11.3, 2.7)) - 0.47,
        fbm3(P * 1.5 + vec3<f32>(17.9, 3.2, 8.4)) - 0.47,
        fbm3(P * 1.5 + vec3<f32>(7.6, 5.8, 15.1)) - 0.47,
    ) * 0.34;
    let wear_lo = fbm3(P * 1.8 + w_warp + vec3<f32>(13.2, 6.4, 19.7));
    let wear_md = fbm3(P * 4.6 + w_warp * 1.1 + vec3<f32>(27.5, 9.1, 4.3));
    let wear_val = wear_lo * 0.64 + wear_md * 0.36;

    let rub_smooth = (1.0 - smoothstep(0.24, 0.46, wear_val)) * WEAR_AMOUNT;
    let dry_worn   = smoothstep(0.50, 0.78, wear_val) * WEAR_AMOUNT;
    let age_warm_n = fbm3(P * 2.2 + vec3<f32>(31.7, 8.4, 14.9)) - 0.47;

    var albedo = mat.albedo;
    albedo *= vec3<f32>(1.0 + age_warm_n * 0.042, 1.0 + age_warm_n * 0.018, 1.0 - age_warm_n * 0.034);
    let worn_pale_col = srgb_to_linear(vec3<f32>(0.508, 0.490, 0.472));
    albedo = mix(albedo, worn_pale_col, dry_worn * 0.14);
    albedo *= 1.0 - dent_depth * 0.024;

    var smooth_mask = clamp(mat.smooth_wood_mask * (1.0 + rub_smooth * 0.16 - dry_worn * 0.42), 0.02, 1.0);
    var rough = mat.roughness
              + (-rub_smooth * 0.085 + dry_worn * 0.185) * (0.25 + 0.75 * mat.smooth_wood_mask)
              + dent_depth * 0.024;

    // C. 非周期 3D 日常轻细划擦痕（三平面连续混合 + 每层足迹 AA）
    let p_scr = uv.p;
    let px_uv = uv.footprint;
    let ws_raw = pow(abs(Ng), vec3<f32>(12.0));
    let ws = ws_raw / max(ws_raw.x + ws_raw.y + ws_raw.z, 0.0001);
    let gx_s = vec3<f32>(1.0, 0.0, 0.0) - Ng * Ng.x;
    let gy_s = vec3<f32>(0.0, 1.0, 0.0) - Ng * Ng.y;
    let gz_s = vec3<f32>(0.0, 0.0, 1.0) - Ng * Ng.z;

    var scr_m_acc: f32 = 0.0;
    var scr_dn_obj = vec3<f32>(0.0);
    if (ws.x > 0.01) {
        let sx_sc = eval_scratches_face(vec2<f32>(p_scr.z, p_scr.y), px_uv);
        scr_m_acc += sx_sc.mask * ws.x;
        scr_dn_obj += (gz_s * sx_sc.grad.x + gy_s * sx_sc.grad.y) * ws.x;
    }
    if (ws.y > 0.01) {
        let sy_sc = eval_scratches_face(vec2<f32>(p_scr.x, p_scr.z), px_uv);
        scr_m_acc += sy_sc.mask * ws.y;
        scr_dn_obj += (gx_s * sy_sc.grad.x + gz_s * sy_sc.grad.y) * ws.y;
    }
    if (ws.z > 0.01) {
        let sz_sc = eval_scratches_face(vec2<f32>(p_scr.x, p_scr.y), px_uv);
        scr_m_acc += sz_sc.mask * ws.z;
        scr_dn_obj += (gx_s * sz_sc.grad.x + gy_s * sz_sc.grad.y) * ws.z;
    }
    let scratch_m = clamp(scr_m_acc, 0.0, 1.0) * view_aa * SCRATCH_AMOUNT;
    let scratch_dn_obj = scr_dn_obj * (0.040 * view_aa * SCRATCH_AMOUNT);

    let scratch_col = srgb_to_linear(vec3<f32>(0.54, 0.525, 0.508));
    albedo = mix(albedo, scratch_col, scratch_m * 0.16);
    rough = clamp(rough + scratch_m * 0.28, 0.30, 0.95);
    smooth_mask = clamp(smooth_mask * (1.0 - scratch_m * 0.72), 0.02, 1.0);

    // D. 极稀疏微小黄褐树脂/老化点
    let speck = eval_tiny_specks_3d(P, 11.0, 0.036, vec3<f32>(37.2, 19.8, 11.4), px_size);
    let speck_m = speck.mask * view_aa * SPECK_STAIN_AMOUNT;
    let speck_col = mix(
        srgb_to_linear(vec3<f32>(0.46, 0.28, 0.11)),
        srgb_to_linear(vec3<f32>(0.34, 0.22, 0.14)),
        speck.rnd
    );
    albedo = mix(albedo, speck_col, speck_m * 0.80);
    rough = mix(rough, 0.78, speck_m * 0.60);

    // D2. 近景实时高频竖向纤维齿与斑驳微颗粒（像素足迹 AA 保护，远景自动平滑）
    let w_m1 = (1.0 - smoothstep(0.18, 0.50, px_size * 180.0)) * view_aa;
    let w_m2 = (1.0 - smoothstep(0.16, 0.46, px_size * 340.0)) * view_aa;
    let mv_3d = (noise3(vec3<f32>(P.x * 230.0, P.y * 92.0, P.z * 230.0) + vec3<f32>(4.2, 11.7, 8.3)) - 0.5) * w_m1;
    let mi_3d = (noise3(P * 280.0 + vec3<f32>(19.5, 3.1, 14.8)) - 0.5) * w_m2;
    let mh_3d = (noise3(vec3<f32>(P.x * 110.0, P.y * 280.0, P.z * 110.0) + vec3<f32>(7.1, 23.4, 5.9)) - 0.5) * w_m1;
    let micro_mottle = (mv_3d * 0.48 + mi_3d * 0.30 + mh_3d * 0.28) * MOTTLE_GRAIN_STRENGTH;
    albedo *= 1.0 + micro_mottle * 0.20;
    rough = clamp(rough + abs(micro_mottle) * 0.11, 0.30, 0.96);

    let micro_dn_obj = (Tu * (mv_3d * 0.052 + mi_3d * 0.028) + tv_obj * (mh_3d * 0.036 + mi_3d * 0.024)) * FIBER_RELIEF_SCALE;

    // 合成最终物体空间法线与沿横向木纤维切线
    let N = normalize(Ng + mat.dn_obj + warp_dn_obj + dent_dn_obj + scratch_dn_obj + micro_dn_obj);
    let T_s = normalize((Tu - N * dot(Tu, N)) + vec3<f32>(1e-5, 0.0, 0.0));

    let aniso = clamp(mat.aniso_strength * 0.52 * (1.0 - scratch_m * 0.5), 0.04, 0.40);
    var surface = material_surface(params, Ng, albedo, rough, N, T_s);
    surface.anisotropy = aniso;
    surface.ao = mat.pore_ao;
    surface.specular_ao = clamp(mix(0.45, 1.0, smooth_mask) * mat.pore_ao, 0.35, 1.0);
    surface.specular_mask = clamp((0.18 + 0.82 * smooth_mask) * SEALER_SHEEN_STRENGTH, 0.08, 0.85);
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

fn eval_floor_pbr(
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

    hit.normal = select(vec3f(0), vec3f(side), vec3u(0, 1, 2) == vec3u(i));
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
const BOX_HALF_SIZE_M = vec3f(SPHERE_RADIUS_M);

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

    let box = (u.preview_flags & 1u) != 0u;
    // Allow for the cube's space diagonal at any rotation.
    let distance_m = SPHERE_RADIUS_M * select(2.75, 4.3, box);
    let ro = vec3f(0.0, 0.08, 1.0) * distance_m * max(u.zoom, 0.45);
    let cw = normalize(-ro);
    let cu = normalize(cross(cw, vec3<f32>(0.0, 1.0, 0.0)));
    let cv = cross(cu, cw);
    let focal = 2.1 * min(aspect, 1.0);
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
    // FXC needs a static bound to unroll indexed face access.
    for (var i = 0u; i < 3u; i++) {
        if (!box && i != 0u) { continue; }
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
