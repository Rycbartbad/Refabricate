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
// shaders/materials/wood/lacquered_red_handrail.wgsl
// 深枣红/猪肝红厚涂木器漆实木楼梯扶手（醇酸调和漆 + 透漆木纹 + 长期手扶包浆）
//
// 物理制作工艺与使用老化层级（全部在 fs_bake 2048×2048 周期 PBR 贴图中预烘焙，运行时纯三平面查表）：
//   1. wood_grain   : 实木基材细密纵向木纤维束、早晚材起伏与狭长导管微沟（厚涂漆下透出的纤维纹路感）
//   2. leveling     : 厚涂醇酸调和漆流平波纹、手工刷涂起伏与细腻微橘皮表面噪点
//   3. brush_streak : 手工刷涂留下的克制沿纹微痕（辅助纤维方向感而不发金属拉丝感）
//   4. wood_dents   : 实木浅磕碰凹坑（带微凸受压肩边）、漆面小凹凸与手工打磨宏观波浪不平度（独立大尺度通道，消除 600mm 盒面重复）
//   5. hand_wear    : 长期手扶抛光包浆（低粗糙度亮区）与手汗/氧化泛雾（微哑区）
//   6. wood_cracks  : 顺木纹细微干裂/漆裂与局部老化微龟裂（暗色裂隙芯 + 漆膜卷边法线反光）
//   7. paint_flaws  : 涂刷厚薄不均异色斑驳、被蹭磨泛白擦斑、不规则掉漆露底小斑与带受压微晕小磕坑
//
// 宿主精度适配（零修改 src/ 与 shaders/core/）：
//   - 双精度法线通道：normal_height.xy 以 NORMAL_PACK_SCALE=5.0 存柔缓漆面与木纹斜率，
//     normal_height.zw 以 DEFECT_PACK_SCALE=1.6 存陡峭裂纹/划痕/磕坑斜率；
//     aniso_data.zw 存大尺度手磨起伏与宽磕坑斜率并在运行时按 MACRO_REPEAT_M 低频采样（均以字节 128 为精确零点）
//   - Albedo 在 fs_bake 中按 sRGB 编码存储并在运行时解回线性，避免深枣红暗部 G/B 通道截断量化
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
// 可调核心参数
// ==========================================
const BASE_PAINT_SRGB: vec3<f32> = vec3<f32>(0.422, 0.135, 0.150); // 猪肝红/深枣红基准漆色 (sRGB，沉稳略冷旧褐红调)
const BASE_ROUGHNESS: f32 = 0.210;         // 漆膜基础半亮～亮光粗糙度 (0.12 ~ 0.36)
const GRAIN_REPEAT_M = 0.300;              // 高频透漆木纹与精细微痕物理重复周期（米）
const MACRO_REPEAT_M = 0.720;              // 宏观手磨起伏与大磕坑低频采样周期（米，覆盖整个 600mm 展台无重复）
const NORMAL_PACK_SCALE: f32 = 5.0;        // 漆面柔缓法线 8-bit 放大打包系数（最大坡度 ±0.20，等效 ~10.3-bit）
const DEFECT_PACK_SCALE: f32 = 1.6;        // 裂纹/磕坑陡峭法线 8-bit 打包系数（最大坡度 ±0.625）
const MACRO_PACK_SCALE: f32 = 5.0;         // 宏观起伏/宽磕坑低频法线打包系数（最大坡度 ±0.20）

const GRAIN_HEIGHT_AMP: f32 = 0.44;        // 透漆实木细密纤维束与导管微沟起伏强度
const LEVELING_AMP: f32 = 0.72;            // 厚涂漆膜液态流平波浪与橘皮不平度强度
const BRUSH_SLOPE_AMP: f32 = 0.12;         // 纵向克制毛刷微槽强度
const DENT_AMP: f32 = 0.44;                // 实木浅磕碰凹坑与漆面小凹凸法线偏折强度
const MACRO_WARP_AMP: f32 = 0.24;          // 手工打磨/木坯宏观缓起伏与跨纹微浪不平度
const WEAR_AMOUNT: f32 = 0.84;             // 长期手扶抛光 vs 局部泛雾粗糙度对比
const CRACK_AMOUNT: f32 = 0.90;            // 实木顺纹微裂痕与局部漆膜老化微裂纹强度
const SCRATCH_AMOUNT: f32 = 0.44;          // 日常细微划痕强度
const DEFECT_AMOUNT: f32 = 0.95;           // 涂刷不均异色斑驳、蹭磨擦斑、不规则掉漆与小磕坑强度
const SURFACE_GRAIN_AMP: f32 = 0.78;       // 漆膜微橘皮肌理与颜料细微色差强度

@group(0) @binding(1) var paint_tex: texture_2d<f32>;
@group(0) @binding(2) var paint_sampler: sampler;
@group(0) @binding(3) var paint_normal_tex: texture_2d<f32>;
@group(0) @binding(4) var paint_aniso_tex: texture_2d<f32>;

// ==========================================
// 1. 严格整数周期 2D 工艺场与全通道 MRT 烘焙（2048×2048 + 12 级 Mipmap）
// ==========================================

fn linear_to_srgb(c: vec3<f32>) -> vec3<f32> {
    return pow(clamp(c, vec3<f32>(0.0), vec3<f32>(1.0)), vec3<f32>(1.0 / 2.2));
}

fn wrap_cell_2d(cell: vec2<f32>, period: vec2<f32>) -> vec2<f32> {
    return cell - period * floor(cell / period);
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
        off += vec2<f32>(0.29, 0.53);
        amp *= 0.5;
    }
    return sum;
}

// 匹配 3D fbm3 的方差分布（2D 双线性插值标准差略高于 3D 三线性，温和收缩至 3D 统计宽度）
fn match_fbm3(v: f32) -> f32 {
    return 0.47 + (v - 0.47) * 0.78;
}

// 整数位混合 2D 哈希与 C2 五次平滑周期值噪声（专供宏观不平度有限差分求法线，零晶格折棱）
fn hash21_int(ip: vec2<i32>) -> f32 {
    var h = (bitcast<u32>(ip.x) * 374761393u)
          ^ (bitcast<u32>(ip.y) * 668265263u);
    h = (h ^ (h >> 13u)) * 1274126177u;
    h = h ^ (h >> 16u);
    return f32(h & 0x00ffffffu) * (1.0 / 16777216.0);
}

fn smooth_tile_noise(uv: vec2<f32>, period: vec2<f32>, seed: vec2<i32>) -> f32 {
    let p = uv * period;
    let i = floor(p);
    let f = p - i;
    let w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

    let i00 = vec2<i32>(wrap_cell_2d(i, period)) + seed;
    let i10 = vec2<i32>(wrap_cell_2d(i + vec2<f32>(1.0, 0.0), period)) + seed;
    let i01 = vec2<i32>(wrap_cell_2d(i + vec2<f32>(0.0, 1.0), period)) + seed;
    let i11 = vec2<i32>(wrap_cell_2d(i + vec2<f32>(1.0, 1.0), period)) + seed;

    let a = hash21_int(i00);
    let b = hash21_int(i10);
    let c = hash21_int(i01);
    let d = hash21_int(i11);
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fn smooth_tile_fbm(uv: vec2<f32>, base_period: vec2<f32>, seed: vec2<i32>) -> f32 {
    var sum: f32 = 0.0;
    var amp: f32 = 0.5;
    var period = base_period;
    var off = vec2<f32>(0.0);
    var s = seed;
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * smooth_tile_noise(uv + off, period, s);
        period *= 2.0;
        off += vec2<f32>(0.27, 0.61);
        s += vec2<i32>(37, 73);
        amp *= 0.5;
    }
    return sum;
}

// 1) 实木基材透漆木纹纤维与狭长导管微沟（返回 vec3(height_delta, pore_depth, fiber_tone)）
fn eval_wood_grain(uv: vec2<f32>) -> vec3<f32> {
    let bend_lo = (tile_fbm_aniso(uv + vec2<f32>(0.17, 0.43), vec2<f32>(2.0, 5.0)) - 0.5) * 0.017;
    let bend_hi = (tile_noise_aniso(uv + vec2<f32>(0.71, 0.29), vec2<f32>(5.0, 16.0)) - 0.5) * 0.004;
    let g_uv = vec2<f32>(uv.x, uv.y + bend_lo + bend_hi);

    let ring_wave = tile_fbm_aniso(g_uv + vec2<f32>(0.31, 0.11), vec2<f32>(2.0, 22.0)) - 0.5;
    let early_band = smoothstep(0.22, 0.78, ring_wave + 0.5);

    let fiber_coarse = tile_noise_aniso(g_uv + vec2<f32>(0.23, 0.51), vec2<f32>(8.0, 112.0)) - 0.5;
    let fiber_mid = tile_noise_aniso(g_uv + vec2<f32>(0.61, 0.23), vec2<f32>(16.0, 236.0)) - 0.5;
    let fiber_fine = tile_noise_aniso(g_uv + vec2<f32>(0.19, 0.79), vec2<f32>(32.0, 448.0)) - 0.5;
    let ridge_fiber1 = (1.0 - abs(tile_noise_aniso(g_uv + vec2<f32>(0.37, 0.89), vec2<f32>(12.0, 260.0)) * 2.0 - 1.0)) - 0.5;
    let ridge_fiber2 = (1.0 - abs(tile_noise_aniso(g_uv + vec2<f32>(0.73, 0.14), vec2<f32>(24.0, 420.0)) * 2.0 - 1.0)) - 0.5;

    let v1 = tile_noise_aniso(g_uv + vec2<f32>(0.47, 0.37), vec2<f32>(14.0, 192.0));
    let dash1 = smoothstep(0.36, 0.78, tile_noise_aniso(g_uv + vec2<f32>(0.13, 0.59), vec2<f32>(30.0, 56.0)));
    let groove1 = (1.0 - smoothstep(0.0, 0.105, abs(v1 - 0.5))) * dash1 * (0.35 + 0.65 * early_band);

    let v2 = tile_noise_aniso(g_uv + vec2<f32>(0.83, 0.67), vec2<f32>(28.0, 384.0));
    let dash2 = smoothstep(0.38, 0.80, tile_noise_aniso(g_uv + vec2<f32>(0.53, 0.17), vec2<f32>(52.0, 96.0)));
    let groove2 = (1.0 - smoothstep(0.0, 0.115, abs(v2 - 0.5))) * dash2 * (0.45 + 0.55 * early_band);

    let pore_pin = smoothstep(0.68, 0.88, tile_noise_aniso(g_uv + vec2<f32>(0.29, 0.73), vec2<f32>(46.0, 410.0))) * (0.4 + 0.6 * early_band);
    let pore_depth = clamp(groove1 * 0.76 + groove2 * 0.54 + pore_pin * 0.38, 0.0, 1.0);

    let h = ring_wave * 0.064
          + fiber_coarse * 0.038
          + ridge_fiber1 * 0.028
          + fiber_mid * 0.022
          + ridge_fiber2 * 0.015
          + fiber_fine * 0.011
          - pore_depth * 0.026;
    let fiber_tone = clamp(ring_wave * 0.65 + fiber_coarse * 0.90 + fiber_mid * 0.75 + fiber_fine * 0.45, -0.85, 0.85);
    return vec3<f32>(h * GRAIN_HEIGHT_AMP, pore_depth, fiber_tone);
}

// 2) 厚涂醇酸调和漆流平起伏（柔和液态流平波浪 + 细腻微橘皮表面噪点）
fn eval_paint_leveling(uv: vec2<f32>) -> f32 {
    let flow_u = tile_fbm(uv + vec2<f32>(0.11, 0.37), 3.0) - 0.47;
    let flow_v = tile_fbm(uv + vec2<f32>(0.63, 0.19), 3.0) - 0.47;
    let warp = vec2<f32>(flow_u, flow_v) * 0.038;

    let coat_wave = tile_fbm(uv + warp + vec2<f32>(0.21, 0.53), 5.0) - 0.47;
    let peel_med = tile_noise(uv + warp * 1.3 + vec2<f32>(0.73, 0.29), 14.0) - 0.5;
    let peel_fine = tile_noise(uv + warp * 1.5 + vec2<f32>(0.39, 0.81), 34.0) - 0.5;
    let micro_peel1 = tile_noise(uv + warp * 0.7 + vec2<f32>(0.57, 0.14), 104.0) - 0.5;
    let micro_peel2 = tile_noise(uv + vec2<f32>(0.88, 0.42), 240.0) - 0.5;
    let micro_peel3 = tile_noise(uv + vec2<f32>(0.24, 0.77), 460.0) - 0.5;

    let base_lv = (coat_wave * 0.195 + peel_med * 0.088 + peel_fine * 0.038) * LEVELING_AMP;
    let micro_lv = (micro_peel1 * 0.0135 + micro_peel2 * 0.0072 + micro_peel3 * 0.0034) * SURFACE_GRAIN_AMP;
    return base_lv + micro_lv;
}

// 3) 沿扶手轴向的克制毛刷微痕（返回 vec2(height_delta, brush_mask)）
fn eval_brush_streaks(uv: vec2<f32>) -> vec2<f32> {
    let drift = (tile_noise_aniso(uv + vec2<f32>(0.27, 0.71), vec2<f32>(4.0, 16.0)) - 0.5) * 0.010;
    let b_uv = vec2<f32>(uv.x, uv.y + drift);

    let b1 = tile_noise_aniso(b_uv + vec2<f32>(0.14, 0.62), vec2<f32>(6.0, 164.0)) - 0.5;
    let b2 = tile_noise_aniso(b_uv + vec2<f32>(0.58, 0.33), vec2<f32>(14.0, 340.0)) - 0.5;
    let band = smoothstep(0.28, 0.78, tile_noise_aniso(b_uv + vec2<f32>(0.41, 0.19), vec2<f32>(4.0, 24.0)));

    let h = (b1 * 0.028 + b2 * 0.015) * (0.45 + 0.55 * band) * BRUSH_SLOPE_AMP;
    let mask = clamp((abs(b1) * 1.15 + abs(b2) * 0.80) * (0.50 + 0.50 * band), 0.0, 1.0);
    return vec2<f32>(h, mask);
}

fn paint_surface_height(uv: vec2<f32>) -> f32 {
    let g = eval_wood_grain(uv);
    let lv = eval_paint_leveling(uv);
    let br = eval_brush_streaks(uv);
    return 0.5 + g.x + lv + br.x;
}

// 4) 周期 2D 实木浅磕碰凹坑与漆面小凹凸（解析梯度 + 紧支集 C1 截断 + 受压微凸肩边）
struct DentResult {
    grad: vec2<f32>,
    depth: f32,
};

fn eval_wood_dents_2d(p_tex: vec2<f32>, period: f32, prob: f32, seed: vec2<f32>) -> DentResult {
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

            let center = off + dh_hash22(cell + seed + vec2<f32>(17.3, 41.9)) * 0.58 + 0.21;
            let rel = f - center;
            let u_cut = dot(rel, rel) * inv_rmax2;
            if (u_cut >= 1.0) { continue; }
            let one_m_u = 1.0 - u_cut;
            let win = one_m_u * one_m_u;

            let rad = mix(0.24, 0.46, pow(fract(rnd * 37.3), 1.15));
            let ang = fract(rnd * 67.9) * 3.1415926;
            let ca = cos(ang);
            let sa = sin(ang);
            let rx = rel.x * ca - rel.y * sa;
            let ry = rel.x * sa + rel.y * ca;
            let sx = mix(0.68, 1.08, fract(rnd * 43.7));
            let sy = mix(0.88, 1.55, fract(rnd * 83.1));

            let rel_s = vec2<f32>(rx * sx, ry * sy);
            let r2 = dot(rel_s, rel_s);
            let inv_rad2 = 1.0 / (rad * rad);
            let g1 = exp(-r2 * inv_rad2);
            if (g1 < 0.0015) { continue; }

            let is_bump = fract(rnd * 113.7) > 0.76;
            let sign_pol = select(-1.0, 0.56, is_bump);
            let rim_k = select(0.14, 0.0, is_bump);
            let g2 = exp(-r2 * (0.48 * inv_rad2));
            let f_prof = g1 - rim_k * g2;

            // 随机深度衰减模拟 3D 切片自然深浅层次，避免所有磕坑等深
            let slice_atten = mix(0.32, 0.86, fract(rnd * 91.3));
            let amp = mix(0.42, 0.96, fract(rnd * 59.7)) * slice_atten;
            let gx_rot = rx * (sx * sx);
            let gy_rot = ry * (sy * sy);
            let d_vec = vec2<f32>(
                gx_rot * ca + gy_rot * sa,
                -gx_rot * sa + gy_rot * ca
            );
            let grad_f = (-2.0 * inv_rad2 * (g1 - rim_k * 0.48 * g2)) * d_vec;
            let grad_w = (-4.0 * one_m_u * inv_rmax2) * rel;
            acc_grad += (-sign_pol * amp) * (win * grad_f + f_prof * grad_w);
            if (!is_bump) {
                acc_depth += amp * max(f_prof, 0.0) * win;
            }
        }
    }

    return DentResult(acc_grad, clamp(acc_depth, 0.0, 1.0));
}

// 4b) 手工木坯打磨与厚漆涂装宏观/中观不平度高度场（按 MACRO_REPEAT_M = 0.72m 尺度构建，600mm 盒面零重复）
fn eval_macro_uneven_height_2d(p_tex: vec2<f32>) -> f32 {
    let w = vec2<f32>(
        smooth_tile_noise(p_tex + vec2<f32>(0.17, 0.53), vec2<f32>(6.0, 6.0), vec2<i32>(11, 29)) - 0.5,
        smooth_tile_noise(p_tex + vec2<f32>(0.84, 0.21), vec2<f32>(6.0, 6.0), vec2<i32>(47, 13)) - 0.5,
    ) * 0.055;
    let broad = smooth_tile_fbm(p_tex + w + vec2<f32>(0.31, 0.87), vec2<f32>(7.0, 7.0), vec2<i32>(7, 19)) - 0.47;
    let ripple_gate = smoothstep(0.30, 0.74, smooth_tile_noise(p_tex + vec2<f32>(0.42, 0.67), vec2<f32>(6.0, 6.0), vec2<i32>(53, 31)));
    let ripple = (smooth_tile_noise(p_tex + w * 1.5 + vec2<f32>(0.15, 0.29), vec2<f32>(22.0, 11.0), vec2<i32>(83, 41)) - 0.5) * ripple_gate;
    let swell = (smooth_tile_fbm(p_tex + w * 1.1 + vec2<f32>(0.21, 0.37), vec2<f32>(17.0, 17.0), vec2<i32>(97, 61)) - 0.47) * 0.44;
    return broad * 0.62 + ripple * 0.44 + swell * 0.34;
}

// 5) 周期 2D 实木顺纹微裂痕与局部漆膜老化细裂纹
struct CrackEval {
    core: f32,
    lip: f32,
    grad: vec2<f32>,
};

fn eval_wood_crack_layer(
    p_tex: vec2<f32>,
    cells: vec2<f32>,
    prob: f32,
    seed: vec2<f32>,
    angle_spread: f32,
    w_min: f32,
    w_max: f32,
    jagged: f32,
    px_uv: f32
) -> CrackEval {
    let p = p_tex * cells;
    let i = wrap_cell_2d(floor(p), cells);
    let f = fract(p) - 0.5;
    let r = dh_hash21(i + seed);
    if (r < 1.0 - prob) { return CrackEval(0.0, 0.0, vec2<f32>(0.0)); }

    let ang = (dh_hash21(i + seed + vec2<f32>(19.3, 7.1)) - 0.5) * angle_spread;
    let ca = cos(ang);
    let sa = sin(ang);
    let local = vec2<f32>(f.x * ca - f.y * sa, f.x * sa + f.y * ca);

    let half_len = mix(0.24, 0.46, dh_hash21(i + seed + vec2<f32>(4.7, 51.9)));
    let off = (dh_hash21(i + seed + vec2<f32>(29.3, 11.7)) - 0.5) * 0.32;
    let d_along = abs(local.x) / half_len;
    if (d_along >= 1.0) { return CrackEval(0.0, 0.0, vec2<f32>(0.0)); }

    let ph1 = dh_hash21(i + seed + vec2<f32>(13.1, 37.9)) * 6.2831853;
    let ph2 = dh_hash21(i + seed + vec2<f32>(41.7, 23.3)) * 6.2831853;
    let ph3 = dh_hash21(i + seed + vec2<f32>(67.3, 9.7)) * 6.2831853;
    let bend = (sin(local.x * 7.5 + ph1) * 0.55
              + sin(local.x * 19.0 + ph2) * 0.30
              + sin(local.x * 39.0 + ph3) * 0.15) * jagged;
    let signed_perp = local.y - off - bend;
    let d_perp = abs(signed_perp);

    let tip_taper = 1.0 - smoothstep(0.35, 1.0, d_along);
    let width_mod = (0.62 + 0.38 * sin(local.x * 13.0 + ph2)) * (0.28 + 0.72 * tip_taper);
    let px_cell = px_uv * max(cells.x, cells.y);
    let w_base = mix(w_min, w_max, pow(fract(r * 53.7), 1.25)) * width_mod;
    let w_eff = max(w_base, px_cell * 0.72);
    let aa_gain = clamp(w_base / w_eff, 0.0, 1.0);

    let core = exp(-(d_perp * d_perp) / max(w_eff * w_eff, 1e-6)) * tip_taper * aa_gain;
    let w_lip = w_eff * 2.45;
    let lip_env = exp(-(d_perp * d_perp) / max(w_lip * w_lip, 1e-6)) * tip_taper * aa_gain;
    let weight = 0.55 + 0.45 * dh_hash21(i + seed + vec2<f32>(71.3, 15.1));

    let slope = clamp(-signed_perp / max(w_lip * 0.62, 0.004), -2.0, 2.0) * lip_env * weight;
    let g_rot = vec2<f32>(sa * (cells.x / max(cells.y, 1.0)), ca) * slope;
    return CrackEval(core * weight, lip_env * weight, g_rot);
}

fn eval_wood_cracks_2d(p_tex: vec2<f32>, px_uv: f32) -> CrackEval {
    let c1 = eval_wood_crack_layer(
        p_tex, vec2<f32>(4.0, 14.0), 0.24, vec2<f32>(17.3, 31.7),
        0.16, 0.0085, 0.0185, 0.036, px_uv
    );
    let c2 = eval_wood_crack_layer(
        p_tex + vec2<f32>(0.37, 0.61), vec2<f32>(8.0, 22.0), 0.18, vec2<f32>(53.9, 11.2),
        0.45, 0.0070, 0.0155, 0.048, px_uv
    );
    let core = clamp(c1.core * 0.92 + c2.core * 0.68, 0.0, 1.0);
    let lip = clamp(c1.lip * 0.88 + c2.lip * 0.64, 0.0, 1.0);
    let grad = clamp(c1.grad * 1.0 + c2.grad * 0.74, vec2<f32>(-2.0), vec2<f32>(2.0));
    return CrackEval(core, lip, grad);
}

// 6) 周期 2D 细微划痕
struct ScratchEval {
    mask: f32,
    grad: vec2<f32>,
};

fn eval_handrail_scratch(p_tex: vec2<f32>, cells: f32, prob: f32, seed: vec2<f32>, angle_spread: f32, px_cell: f32) -> ScratchEval {
    let p = p_tex * cells;
    let i = wrap_cell(floor(p), cells);
    let f = fract(p) - 0.5;
    let r = dh_hash21(i + seed);
    if (r < 1.0 - prob) { return ScratchEval(0.0, vec2<f32>(0.0)); }

    let ang = (dh_hash21(i + seed + vec2<f32>(17.4, 5.1)) - 0.5) * angle_spread;
    let ca = cos(ang);
    let sa = sin(ang);
    let local = vec2<f32>(f.x * ca - f.y * sa, f.x * sa + f.y * ca);

    let half_len = mix(0.24, 0.46, dh_hash21(i + seed + vec2<f32>(3.9, 53.2)));
    let off = (dh_hash21(i + seed + vec2<f32>(27.1, 13.8)) - 0.5) * 0.34;
    let curve = local.x * local.x * (dh_hash21(i + seed + vec2<f32>(9.1, 41.3)) - 0.5) * 0.35;
    let d_along = abs(local.x) / half_len;
    if (d_along >= 1.0) { return ScratchEval(0.0, vec2<f32>(0.0)); }

    let signed_perp = local.y - off - curve;
    let d_perp = abs(signed_perp);

    let w_base = mix(0.008, 0.017, fract(r * 47.3));
    let w_eff = max(w_base, px_cell * 0.65);
    let aa_gain = clamp(w_base / w_eff, 0.0, 1.0);

    let along_fade = 1.0 - smoothstep(0.55, 1.0, d_along);
    let line = exp(-(d_perp * d_perp) / (w_eff * w_eff)) * along_fade;
    let weight = 0.45 + 0.55 * dh_hash21(i + seed + vec2<f32>(61.7, 9.3));
    let mask = line * weight * aa_gain;
    let slope = clamp(-signed_perp / max(w_eff, 0.005), -1.5, 1.5) * mask;
    return ScratchEval(mask, vec2<f32>(sa, ca) * slope);
}

fn eval_scratches_2d(p_tex: vec2<f32>, px_uv: f32) -> ScratchEval {
    let sc1 = eval_handrail_scratch(p_tex, 10.0, 0.34, vec2<f32>(5.2, 13.9), 0.75, px_uv * 10.0);
    let sc2 = eval_handrail_scratch(p_tex, 20.0, 0.26, vec2<f32>(29.1, 4.6), 1.40, px_uv * 20.0);
    let sc3 = eval_handrail_scratch(p_tex, 32.0, 0.18, vec2<f32>(43.7, 19.2), 3.14, px_uv * 32.0);
    let m = clamp(sc1.mask * 0.85 + sc2.mask * 0.70 + sc3.mask * 0.55, 0.0, 1.0);
    let g = sc1.grad + sc2.grad * 0.8 + sc3.grad * 0.6;
    return ScratchEval(m, clamp(g, vec2<f32>(-1.5), vec2<f32>(1.5)));
}

// 7) 周期 2D 有机不规则掉漆小斑 / 蹭污异色斑 / 带微晕磕坑（2×2 邻域无缝平铺）
struct OrganicFlaw {
    core: f32,
    halo: f32,
    grad: vec2<f32>,
    rnd: f32,
    kind: f32,
};

fn eval_organic_flaw_2d(
    p_tex: vec2<f32>,
    period: f32,
    prob: f32,
    r_min: f32,
    r_max: f32,
    edge_soft: f32,
    seed: vec2<f32>,
    px_uv: f32
) -> OrganicFlaw {
    let px_cell = px_uv * period;
    let warp_period = max(2.0, round(period * 0.35));
    let warp_q = vec2<f32>(
        tile_noise(p_tex + seed * 0.017 + vec2<f32>(0.21, 0.73), warp_period) - 0.5,
        tile_noise(p_tex + seed * 0.023 + vec2<f32>(0.94, 0.17), warp_period) - 0.5,
    ) * 0.22;
    let p = p_tex * period + warp_q;
    let i0 = floor(p - 0.5);
    let f0 = p - i0;

    let jag_lo = (tile_noise(p_tex + seed * 0.013 + vec2<f32>(0.17, 0.45), period * 13.0) - 0.5) * 0.62;
    let jag_hi = (tile_noise(p_tex + seed * 0.019 + vec2<f32>(0.41, 0.19), period * 28.0) - 0.5) * 0.36;
    let jag = clamp(jag_lo + jag_hi, -0.46, 0.46);
    let inner_tex = smoothstep(0.18, 0.85, tile_noise(p_tex + seed * 0.011 + vec2<f32>(0.07, 0.53), period * 22.0));

    let cluster_period = max(2.0, round(period * 0.28));

    var acc_core: f32 = 0.0;
    var acc_halo: f32 = 0.0;
    var acc_grad = vec2<f32>(0.0);
    var dom_w: f32 = 0.0;
    var dom_rnd: f32 = 0.0;
    var dom_kind: f32 = 0.0;

    for (var oy: i32 = 0; oy <= 1; oy++) {
        for (var ox: i32 = 0; ox <= 1; ox++) {
            let off = vec2<f32>(f32(ox), f32(oy));
            let cell = wrap_cell(i0 + off, period);
            let cluster = smoothstep(0.26, 0.80, tile_noise((cell + 0.5) / period + seed * 0.037, cluster_period));
            let rnd = dh_hash21(cell + seed);
            let eff_prob = prob * (0.24 + 1.40 * cluster);
            if (rnd > eff_prob) { continue; }

            let center = off + dh_hash22(cell + seed + vec2<f32>(13.7, 29.1)) * 0.56 + 0.22;
            let rel = f0 - center;
            if (dot(rel, rel) >= 0.42) { continue; }

            let ang = (fract(rnd * 83.7) - 0.5) * 1.35;
            let ca = cos(ang);
            let sa = sin(ang);
            let rx = rel.x * ca - rel.y * sa;
            let ry = rel.x * sa + rel.y * ca;
            let sx = mix(0.68, 1.02, fract(rnd * 31.3));
            let sy = mix(1.15, 2.05, fract(rnd * 59.1));
            let rel_s = vec2<f32>(rx * sx, ry * sy);

            let rad = mix(r_min, r_max, pow(fract(rnd * 73.1), 1.15));
            let rad_eff = max(rad, px_cell * 0.90);
            let ratio = clamp(rad / rad_eff, 0.0, 1.0);
            // 温和模拟 3D 切片衰减，使小坑与掉漆斑克制自然、不过曝刺眼
            let slice_gain = mix(0.45, 0.85, fract(rnd * 173.3));
            let aa_gain = ratio * ratio * slice_gain;

            let d_org = max(length(rel_s) + jag * rad_eff * 0.72, 0.0);
            let halo_r = rad_eff * 1.72;
            if (d_org >= halo_r) { continue; }

            let inner = rad_eff * clamp(1.0 - edge_soft, 0.14, 0.86);
            let c_val = (1.0 - smoothstep(inner, rad_eff, d_org)) * (0.55 + 0.45 * inner_tex) * aa_gain;
            let h_val = (1.0 - smoothstep(rad_eff * 0.40, halo_r, d_org)) * (0.65 + 0.35 * inner_tex) * aa_gain;

            let d_len = max(length(rel), 0.0001);
            let dir = rel / d_len;
            let step_rim = (1.0 - smoothstep(rad_eff * 0.35, rad_eff * 1.18, d_org)) * smoothstep(rad_eff * 0.15, rad_eff * 0.88, d_org);
            let g_val = dir * step_rim * aa_gain;

            acc_core = max(acc_core, c_val);
            acc_halo = max(acc_halo, h_val);
            acc_grad += g_val;
            let w_dom = c_val + h_val * 0.25;
            if (w_dom > dom_w) {
                dom_w = w_dom;
                dom_rnd = fract(rnd * 97.3);
                dom_kind = fract(rnd * 137.9);
            }
        }
    }

    return OrganicFlaw(acc_core, acc_halo, acc_grad, dom_rnd, dom_kind);
}

// 7b) 周期 2D 涂刷不均异色与被蹭磨泛白片状擦斑
struct PaintBlotch {
    thin_coat: f32,
    thick_pool: f32,
    scuff_cloud: f32,
    scuff_core: f32,
};

fn eval_paint_blotches_2d(p_tex: vec2<f32>) -> PaintBlotch {
    let w1 = vec2<f32>(
        tile_fbm_aniso(p_tex + vec2<f32>(0.37, 0.42), vec2<f32>(2.0, 3.0)) - 0.47,
        tile_fbm_aniso(p_tex + vec2<f32>(0.94, 0.51), vec2<f32>(2.0, 3.0)) - 0.47,
    ) * 0.14;
    let q = p_tex + w1;

    let coat_lo = match_fbm3(tile_fbm_aniso(q + vec2<f32>(0.12, 0.48), vec2<f32>(2.0, 4.0)));
    let coat_md = match_fbm3(tile_fbm_aniso(q + w1 * 0.8 + vec2<f32>(0.79, 0.31), vec2<f32>(6.0, 11.0)));
    let coat_field = coat_lo * 0.62 + coat_md * 0.38;
    let thin_coat = smoothstep(0.50, 0.76, coat_field);
    let thick_pool = 1.0 - smoothstep(0.24, 0.46, coat_field);

    let w2 = vec2<f32>(
        tile_noise_aniso(q + vec2<f32>(0.43, 0.97), vec2<f32>(8.0, 12.0)) - 0.5,
        tile_noise_aniso(q + vec2<f32>(0.58, 0.32), vec2<f32>(8.0, 12.0)) - 0.5,
    ) * 0.024;
    let zone_gate = smoothstep(0.48, 0.74, match_fbm3(tile_fbm_aniso(q + vec2<f32>(0.31, 0.97), vec2<f32>(2.0, 3.0))));
    let blotch_shape = match_fbm3(tile_fbm_aniso(q + w2 + vec2<f32>(0.74, 0.92), vec2<f32>(8.0, 13.0)));
    let rub_streak1 = tile_noise_aniso(q + w2 * 1.4 + vec2<f32>(0.15, 0.68), vec2<f32>(9.0, 48.0));
    let rub_streak2 = tile_noise_aniso(q + vec2<f32>(0.52, 0.17), vec2<f32>(16.0, 88.0));
    let rub_tex = rub_streak1 * 0.62 + rub_streak2 * 0.38;
    let scuff_raw = zone_gate * smoothstep(0.44, 0.78, blotch_shape * 0.64 + rub_tex * 0.36);
    let scuff_cloud = clamp(scuff_raw * 0.85, 0.0, 1.0);
    let scuff_core = smoothstep(0.48, 0.88, scuff_raw) * (0.60 + 0.40 * rub_tex) * 0.75;

    return PaintBlotch(thin_coat, thick_pool, scuff_cloud, scuff_core);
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
    // 统一在纹理空间 p_tex = (u_tex, v_tex) 评估所有层，确保所有坡度符号与三平面采样完全一致
    let p_tex = vec2<f32>(uv.x, 1.0 - uv.y);
    let px_uv = 1.0 / 2048.0;

    let grain = eval_wood_grain(p_tex);
    let lv = eval_paint_leveling(p_tex);
    let brush = eval_brush_streaks(p_tex);

    // 1) 基础漆面与透漆木纹斜率
    let eps = 0.00050;
    let hx = paint_surface_height(p_tex + vec2<f32>(eps, 0.0)) - paint_surface_height(p_tex - vec2<f32>(eps, 0.0));
    let hy = paint_surface_height(p_tex + vec2<f32>(0.0, eps)) - paint_surface_height(p_tex - vec2<f32>(0.0, eps));
    let normal_scale = 0.0118;
    let base_slope = clamp(vec2<f32>(-hx, -hy) / (2.0 * eps) * normal_scale, vec2<f32>(-0.45), vec2<f32>(0.45));

    // 2) 基础漆色与基础粗糙度
    let coat_n = tile_fbm(p_tex + vec2<f32>(0.29, 0.61), 4.0) - 0.47;
    let mottle_n = tile_fbm(p_tex + vec2<f32>(0.73, 0.19), 12.0) - 0.47;
    let streak_col_n = tile_noise_aniso(p_tex + vec2<f32>(0.43, 0.17), vec2<f32>(10.0, 148.0)) - 0.5;
    let surf_grain1 = tile_noise(p_tex + vec2<f32>(0.17, 0.83), 48.0) - 0.5;
    let surf_grain2 = tile_noise(p_tex + vec2<f32>(0.63, 0.27), 136.0) - 0.5;
    let surf_noise = mottle_n * 0.52 + surf_grain1 * 0.30 + surf_grain2 * 0.18;

    let warm_shift = vec3<f32>(
        1.0 + coat_n * 0.042 + mottle_n * 0.032,
        1.0 - coat_n * 0.014 + mottle_n * 0.018,
        1.0 - coat_n * 0.022 + mottle_n * 0.012
    );
    let pore_ao = 1.0 - grain.y * 0.075;

    var albedo = srgb_to_linear(BASE_PAINT_SRGB) * warm_shift;
    albedo *= (1.0 + coat_n * 0.072 + grain.z * 0.032 + streak_col_n * 0.020 + surf_noise * 0.068 * SURFACE_GRAIN_AMP) * pore_ao;

    let micro_r = (mottle_n * 0.052 + surf_grain1 * 0.034 + surf_grain2 * 0.024) * SURFACE_GRAIN_AMP;
    var rough = clamp(BASE_ROUGHNESS + grain.y * 0.105 + abs(grain.z) * 0.020 + brush.y * 0.016 + coat_n * 0.046 + micro_r, 0.11, 0.64);
    let aniso_strength = clamp(0.18 + brush.y * 0.34 + grain.y * 0.32, 0.0, 1.0);

    // 3a) 小尺度磕坑融入 300mm 周期法线；3b) 宽磕坑与手工打磨宏观起伏存入低频 MACRO_REPEAT_M=0.72m 通道（600mm 盒面无 2×2 重复）
    let dent_fine = eval_wood_dents_2d(p_tex + vec2<f32>(0.63, 0.41), 17.0, 0.16, vec2<f32>(47.1, 19.3));
    let fine_dent_slope = dent_fine.grad * (0.040 * DENT_AMP);

    let dent_macro1 = eval_wood_dents_2d(p_tex, 9.0, 0.22, vec2<f32>(5.3, 17.1));
    let dent_macro2 = eval_wood_dents_2d(p_tex + vec2<f32>(0.37, 0.19), 20.0, 0.18, vec2<f32>(29.4, 7.8));
    let macro_dent_slope = (dent_macro1.grad * 0.110 + dent_macro2.grad * 0.062) * DENT_AMP;

    let e_m = 0.003;
    let mw_dx = eval_macro_uneven_height_2d(p_tex + vec2<f32>(e_m, 0.0)) - eval_macro_uneven_height_2d(p_tex - vec2<f32>(e_m, 0.0));
    let mw_dy = eval_macro_uneven_height_2d(p_tex + vec2<f32>(0.0, e_m)) - eval_macro_uneven_height_2d(p_tex - vec2<f32>(0.0, e_m));
    let macro_warp_slope = vec2<f32>(-mw_dx, -mw_dy) / (2.0 * e_m) * (MACRO_WARP_AMP * 0.022);
    let macro_slope = macro_dent_slope + macro_warp_slope;

    // 4) 手扶抛光包浆 / 泛雾 + 涂刷不均与蹭磨片状异色 + 微肌理
    let w_warp = vec2<f32>(
        tile_fbm(p_tex + vec2<f32>(0.41, 0.13), 2.0) - 0.47,
        tile_fbm(p_tex + vec2<f32>(0.79, 0.32), 2.0) - 0.47,
    ) * 0.16;
    let polish_n = match_fbm3(tile_fbm(p_tex + w_warp + vec2<f32>(0.32, 0.64), 2.0));
    let haze_mid = match_fbm3(tile_fbm(p_tex + w_warp * 1.1 + vec2<f32>(0.75, 0.91), 5.0));
    let wear_field = smoothstep(0.32, 0.70, polish_n * 0.70 + haze_mid * 0.30);

    let blotch = eval_paint_blotches_2d(p_tex);
    let grain2_lo = tile_noise(p_tex + vec2<f32>(0.93, 0.21), 30.0) - 0.5;
    let grain2_md = tile_noise(p_tex + vec2<f32>(0.37, 0.12), 82.0) - 0.5;
    let surf_mottle = (grain2_lo * 0.62 + grain2_md * 0.38) * SURFACE_GRAIN_AMP;

    rough = rough
          + mix(-0.075, 0.145, wear_field) * WEAR_AMOUNT
          + (blotch.thin_coat * 0.055 - blotch.thick_pool * 0.025 + blotch.scuff_cloud * 0.16 + blotch.scuff_core * 0.12) * DEFECT_AMOUNT
          + surf_mottle * 0.052
          + dent_fine.depth * 0.018;
    albedo *= 1.0 + surf_mottle * 0.048;

    let thin_coat_col = srgb_to_linear(vec3<f32>(0.490, 0.194, 0.202));
    let thick_pool_col = srgb_to_linear(vec3<f32>(0.320, 0.088, 0.104));
    albedo = mix(albedo, thin_coat_col, blotch.thin_coat * DEFECT_AMOUNT * 0.28);
    albedo = mix(albedo, thick_pool_col, blotch.thick_pool * DEFECT_AMOUNT * 0.26);

    let scuff_cloud_col = srgb_to_linear(vec3<f32>(0.515, 0.238, 0.248));
    let scuff_core_col = srgb_to_linear(vec3<f32>(0.555, 0.305, 0.302));
    albedo = mix(albedo, scuff_cloud_col, blotch.scuff_cloud * DEFECT_AMOUNT * 0.24);
    albedo = mix(albedo, scuff_core_col, blotch.scuff_core * DEFECT_AMOUNT * 0.16);
    albedo *= 1.0 - dent_fine.depth * 0.024;

    let haze_tint = srgb_to_linear(vec3<f32>(0.44, 0.180, 0.194));
    albedo = mix(albedo, haze_tint, wear_field * WEAR_AMOUNT * 0.14);

    // 5) 顺纹小裂痕、老化漆裂与细微划痕
    let crack_patch = smoothstep(0.36, 0.72, match_fbm3(tile_fbm(p_tex + vec2<f32>(0.14, 0.72), 3.0)));
    let sc = eval_scratches_2d(p_tex, px_uv);
    let crk = eval_wood_cracks_2d(p_tex, px_uv);

    let scratch_m = sc.mask * SCRATCH_AMOUNT;
    let scratch_slope = sc.grad * (0.082 * SCRATCH_AMOUNT);

    let crack_gate = (0.36 + 0.64 * crack_patch) * CRACK_AMOUNT;
    let crack_core = crk.core * crack_gate;
    let crack_lip = crk.lip * crack_gate;
    let crack_slope = crk.grad * (0.26 * crack_gate);

    albedo *= 1.0 - crack_core * 0.76;
    let crack_edge_col = srgb_to_linear(vec3<f32>(0.29, 0.100, 0.112));
    albedo = mix(albedo, crack_edge_col, clamp(crack_lip - crack_core, 0.0, 1.0) * 0.34);
    rough = clamp(rough + crack_core * 0.62 + crack_lip * 0.14 + scratch_m * 0.28, 0.13, 0.89);

    let craze_col = srgb_to_linear(vec3<f32>(0.56, 0.27, 0.285));
    albedo = mix(albedo, craze_col, scratch_m * 0.22);

    // 6) 不规则掉漆露底小斑、蹭磨浅色污斑、带受压微晕磕坑与漆膜微凸粒
    let pit1 = eval_organic_flaw_2d(p_tex, 18.0, 0.018, 0.052, 0.100, 0.45, vec2<f32>(11.7, 37.3), px_uv);
    let pit2 = eval_organic_flaw_2d(p_tex, 38.0, 0.014, 0.055, 0.105, 0.50, vec2<f32>(63.5, 14.9), px_uv);
    let pit_core = clamp((pit1.core + pit2.core * 0.82) * DEFECT_AMOUNT, 0.0, 1.0);
    let pit_bruise = clamp((pit1.halo - pit1.core * 0.8 + (pit2.halo - pit2.core * 0.8) * 0.7) * DEFECT_AMOUNT, 0.0, 1.0);
    let bruise_col = srgb_to_linear(vec3<f32>(0.50, 0.225, 0.235));
    albedo = mix(albedo, bruise_col, pit_bruise * 0.26);
    albedo *= 1.0 - pit_core * 0.72;
    rough = clamp(rough + pit_bruise * 0.16, 0.12, 0.90);
    rough = mix(rough, 0.86, pit_core);

    let nib1 = eval_organic_flaw_2d(p_tex, 23.0, 0.018, 0.055, 0.110, 0.60, vec2<f32>(53.1, 7.9), px_uv);

    let chip_lg = eval_organic_flaw_2d(p_tex, 12.0, 0.016, 0.068, 0.135, 0.42, vec2<f32>(71.3, 19.7), px_uv);
    let chip_sm = eval_organic_flaw_2d(p_tex, 24.0, 0.013, 0.062, 0.124, 0.48, vec2<f32>(29.4, 53.7), px_uv);

    let chip1_core = chip_lg.core * DEFECT_AMOUNT;
    let chip1_halo = clamp(chip_lg.halo - chip_lg.core * 0.7, 0.0, 1.0) * DEFECT_AMOUNT;
    let chip1_base_col = mix(
        mix(
            srgb_to_linear(vec3<f32>(0.54, 0.235, 0.252)),
            srgb_to_linear(vec3<f32>(0.51, 0.31, 0.265)),
            smoothstep(0.25, 0.75, chip_lg.rnd)
        ),
        srgb_to_linear(vec3<f32>(0.64, 0.27, 0.31)),
        step(0.84, chip_lg.kind)
    );
    let chip1_inner_dark = smoothstep(0.62, 0.94, chip_lg.core) * (0.45 + 0.55 * step(0.45, chip_lg.kind));
    let chip1_col = chip1_base_col * (1.0 - chip1_inner_dark * 0.34);
    albedo = mix(albedo, srgb_to_linear(vec3<f32>(0.47, 0.200, 0.212)), chip1_halo * 0.26);
    albedo = mix(albedo, chip1_col, chip1_core * 0.62);
    rough = mix(rough, 0.74, chip1_core * 0.72);
    rough = clamp(rough + chip1_halo * 0.12, 0.12, 0.90);

    let chip2_core = chip_sm.core * DEFECT_AMOUNT;
    let chip2_halo = clamp(chip_sm.halo - chip_sm.core * 0.7, 0.0, 1.0) * DEFECT_AMOUNT;
    let chip2_col = mix(
        srgb_to_linear(vec3<f32>(0.52, 0.255, 0.262)),
        srgb_to_linear(vec3<f32>(0.49, 0.34, 0.30)),
        smoothstep(0.30, 0.78, chip_sm.rnd)
    );
    albedo = mix(albedo, srgb_to_linear(vec3<f32>(0.46, 0.195, 0.208)), chip2_halo * 0.22);
    albedo = mix(albedo, chip2_col, chip2_core * 0.50);
    rough = mix(rough, 0.70, chip2_core * 0.60);

    let smudge = eval_organic_flaw_2d(p_tex, 11.0, 0.018, 0.088, 0.150, 0.82, vec2<f32>(41.2, 19.7), px_uv);
    let smudge_m = (smudge.core * 0.72 + smudge.halo * 0.28) * DEFECT_AMOUNT;
    let smudge_col = mix(
        srgb_to_linear(vec3<f32>(0.50, 0.30, 0.30)),
        srgb_to_linear(vec3<f32>(0.53, 0.38, 0.36)),
        smudge.rnd
    );
    albedo = mix(albedo, smudge_col, smudge_m * 0.32);
    rough = mix(rough, 0.72, smudge_m * 0.46);

    let defect_slope = (-pit1.grad * 0.54 - pit2.grad * 0.38 + nib1.grad * 0.34 - chip_lg.grad * 0.26 - chip_sm.grad * 0.18) * DEFECT_AMOUNT;

    let fine_slope = base_slope + fine_dent_slope;
    let steep_slope = crack_slope + scratch_slope + defect_slope;

    let aniso = clamp(aniso_strength * 0.09 * (1.0 - scratch_m * 0.5), 0.01, 0.11);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(linear_to_srgb(albedo), clamp(rough, 0.12, 0.90));
    out.normal_height = vec4<f32>(
        clamp(fine_slope * NORMAL_PACK_SCALE, vec2<f32>(-1.0), vec2<f32>(1.0)) * (127.0 / 255.0) + 128.0 / 255.0,
        clamp(steep_slope * DEFECT_PACK_SCALE, vec2<f32>(-1.0), vec2<f32>(1.0)) * (127.0 / 255.0) + 128.0 / 255.0
    );
    out.aniso_data = vec4<f32>(
        clamp(aniso * 8.0, 0.0, 1.0),
        pore_ao,
        clamp(macro_slope * MACRO_PACK_SCALE, vec2<f32>(-1.0), vec2<f32>(1.0)) * (127.0 / 255.0) + 128.0 / 255.0
    );
    return out;
}

// ==========================================
// 2. 轻量运行时：纯三平面贴图采样与正交切线重建（零程序化噪声/循环）
// ==========================================

fn unpack_handrail_slope(nh: vec4<f32>) -> vec2<f32> {
    let fine = (nh.xy * 255.0 - 128.0) / (127.0 * NORMAL_PACK_SCALE);
    let steep = (nh.zw * 255.0 - 128.0) / (127.0 * DEFECT_PACK_SCALE);
    return fine + steep;
}

fn unpack_macro_slope(ad: vec4<f32>) -> vec2<f32> {
    return (ad.zw * 255.0 - 128.0) / (127.0 * MACRO_PACK_SCALE);
}

const MATERIAL_MODEL = MODEL_LACQUER;

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let Ng = input.normal;
    let uv = material_coords(input, params, GRAIN_REPEAT_M);
    let p = uv.p;
    let dpx = uv.dx;
    let dpy = uv.dy;

    let m_ratio = GRAIN_REPEAT_M / MACRO_REPEAT_M;
    let mp = p * m_ratio;
    let mdx = dpx * m_ratio;
    let mdy = dpy * m_ratio;

    let w_raw = pow(abs(Ng), vec3<f32>(12.0));
    let w_norm = w_raw / max(w_raw.x + w_raw.y + w_raw.z, 0.0001);
    let w_cut = w_norm * smoothstep(vec3<f32>(0.0001), vec3<f32>(0.001), w_norm);
    let w = w_cut / max(w_cut.x + w_cut.y + w_cut.z, 0.0001);

    let gx_obj = vec3<f32>(1.0, 0.0, 0.0) - Ng * Ng.x;
    let gy_obj = vec3<f32>(0.0, 1.0, 0.0) - Ng * Ng.y;
    let gz_obj = vec3<f32>(0.0, 0.0, 1.0) - Ng * Ng.z;

    var ar = vec4<f32>(0.0);
    var dn_obj = vec3<f32>(0.0);
    var aniso: f32 = 0.0;
    var ao_yz: f32 = 0.0;

    if (w.x > 0.0) {
        let uv_x1 = vec2<f32>(p.z, p.y);
        let dx_x1 = vec2<f32>(dpx.z, dpx.y);
        let dy_x1 = vec2<f32>(dpy.z, dpy.y);
        let uv_x2 = vec2<f32>(p.y, p.z);
        let dx_x2 = vec2<f32>(dpx.y, dpx.z);
        let dy_x2 = vec2<f32>(dpy.y, dpy.z);
        let ar_x = 0.5 * (
            textureSampleGrad(paint_tex, paint_sampler, uv_x1, dx_x1, dy_x1) +
            textureSampleGrad(paint_tex, paint_sampler, uv_x2, dx_x2, dy_x2)
        );
        let s_x1 = unpack_handrail_slope(textureSampleGrad(paint_normal_tex, paint_sampler, uv_x1, dx_x1, dy_x1));
        let s_x2 = unpack_handrail_slope(textureSampleGrad(paint_normal_tex, paint_sampler, uv_x2, dx_x2, dy_x2));
        let ms_x = unpack_macro_slope(textureSampleGrad(paint_aniso_tex, paint_sampler, vec2<f32>(mp.z, mp.y) + vec2<f32>(0.17, 0.31), vec2<f32>(mdx.z, mdx.y), vec2<f32>(mdy.z, mdy.y)));
        ar += ar_x * w.x;
        dn_obj += (((gz_obj * s_x1.x + gy_obj * s_x1.y) + (gy_obj * s_x2.x + gz_obj * s_x2.y)) * 0.42
                + (gz_obj * ms_x.x + gy_obj * ms_x.y)) * w.x;
    }
    if (w.y > 0.0) {
        let uv_y = vec2<f32>(p.x, p.z);
        let dx_y = vec2<f32>(dpx.x, dpx.z);
        let dy_y = vec2<f32>(dpy.x, dpy.z);
        let s_y = unpack_handrail_slope(textureSampleGrad(paint_normal_tex, paint_sampler, uv_y, dx_y, dy_y));
        let ad_y = textureSampleGrad(paint_aniso_tex, paint_sampler, uv_y, dx_y, dy_y);
        let ms_y = unpack_macro_slope(textureSampleGrad(paint_aniso_tex, paint_sampler, vec2<f32>(mp.x, mp.z) + vec2<f32>(0.43, 0.19), vec2<f32>(mdx.x, mdx.z), vec2<f32>(mdy.x, mdy.z)));
        ar += textureSampleGrad(paint_tex, paint_sampler, uv_y, dx_y, dy_y) * w.y;
        dn_obj += (gx_obj * (s_y.x + ms_y.x) + gz_obj * (s_y.y + ms_y.y)) * w.y;
        aniso += ad_y.r * (0.125 * w.y);
        ao_yz += ad_y.g * w.y;
    }
    if (w.z > 0.0) {
        let uv_z = vec2<f32>(p.x, p.y);
        let dx_z = vec2<f32>(dpx.x, dpx.y);
        let dy_z = vec2<f32>(dpy.x, dpy.y);
        let s_z = unpack_handrail_slope(textureSampleGrad(paint_normal_tex, paint_sampler, uv_z, dx_z, dy_z));
        let ad_z = textureSampleGrad(paint_aniso_tex, paint_sampler, uv_z, dx_z, dy_z);
        let ms_z = unpack_macro_slope(textureSampleGrad(paint_aniso_tex, paint_sampler, vec2<f32>(mp.x, mp.y), vec2<f32>(mdx.x, mdx.y), vec2<f32>(mdy.x, mdy.y)));
        ar += textureSampleGrad(paint_tex, paint_sampler, uv_z, dx_z, dy_z) * w.z;
        dn_obj += (gx_obj * (s_z.x + ms_z.x) + gy_obj * (s_z.y + ms_z.y)) * w.z;
        aniso += ad_z.r * (0.125 * w.z);
        ao_yz += ad_z.g * w.z;
    }

    let pore_ao = w.x + ao_yz;
    let tu_fallback = select(gz_obj, gy_obj, length(gz_obj) < 0.1);
    let tu_obj = select(gx_obj, tu_fallback, abs(Ng.x) > 0.995);

    let albedo = srgb_to_linear(clamp(ar.rgb, vec3<f32>(0.0), vec3<f32>(1.0)));
    let N = normalize(Ng + dn_obj);
    let T_s = normalize((tu_obj - N * dot(tu_obj, N)) + vec3<f32>(1e-5, 0.0, 0.0));

    var surface = material_surface(params, Ng, albedo, ar.a, N, T_s);
    surface.anisotropy = clamp(aniso, 0.01, 0.11);
    surface.ao = pore_ao;
    surface.clearcoat = 0.48;
    surface.clearcoat_roughness = clamp(surface.roughness * 0.68, 0.075, 0.44);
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
