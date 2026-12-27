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
// shaders/materials/stone/herringbone_paving_brick.wgsl
// 户外风化人字形混凝土铺路石砖（90° 鱼骨铺装 + 三平面视差遮挡贴图 POM + 高度场自阴影 + 深度街面脏污风化）
//
// 物理制造工艺与户外风化老化层级（对齐实拍参考图构建）：
//   1. herringbone  : 2:1 干压混凝土道板砖 90° 人字形互锁铺装（严格 4 格整数周期无缝），
//                     带真实倒角砖肩、单砖沉降微高差、不规则崩边缺口与自然凹陷砖缝
//   2. height_pom   : 2048×2048 物理高度场烘焙（normal_height.a）+ 实时三平面视差遮挡贴图 (POM)
//                     与高度场软自阴影，斜视/掠射角下真实展现砖侧壁厚度、下沉凹缝与遮挡关系
//   3. mineral_body : 偏中性冷灰干压混凝土粗砂肌理 + 大幅单砖明暗批次差 + 宽幅不对称毛细潮污砖缘框
//                     + 凹陷水泥表皮剥蚀烂面（露粗骨料与积垢）+ 跨砖烟尘油渍、水痕与粉霜磨擦痕
//   4. aggregates   : 随剥蚀烂面簇生分布的天然多级骨料（粗灰白石英/石灰岩碎砾、浅灰嵌砂、暖褐河砂、深炭玄武岩）
//   5. packed_joint : 深凹压实深灰褐泥沙接缝（潮湿腐殖土、粗砾冲积砂、溢出砖缘碎砂）
//   6. botany_moss  : 沉入凹缝底部的深橄榄暗绒苔藓垫与零星微芽，配 3D 非周期 C2 平滑生态湿度门控
//   7. fallen_grass : 独立于凹缝 POM 之外、平搭在石砖顶面高度平面（h≈0.91）的非周期干枯杂草茎与缝口枯草簇，
//                     跨缝自然架空搭接绝不折进砖沟，并向砖面与深缝投射真实贴地/悬空接触影
//
// 宿主精度适配（零修改 src/ 与 shaders/core/）：
//   - Albedo 在 fs_bake 中按 sRGB 编码存入 Rgba8Unorm 并在 evaluate_material 解回线性
//   - normal_height: rg = NORMAL_PACK_SCALE 放大切线斜率（支持陡峭倒角砖壁）, b = 植物尖端高度, a = 物理高度场 [0,1]
//   - aniso_data   : r = joint_mask, g = botany_mask, b = wear_trap（剥蚀坑/砖缘积垢引导）, a = baked_ao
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
// 可调核心参数（对齐实拍参考图灰阶、色温、脏污与视差深度）
// ==========================================
const BRICK_BASE_SRGB: vec3<f32>      = vec3<f32>(0.398, 0.395, 0.388); // 户外风化混凝土石砖中性灰 (sRGB)
const BRICK_RIM_GRIME_SRGB: vec3<f32> = vec3<f32>(0.188, 0.186, 0.181); // 砖缘毛细潮湿灰褐脏污浸润色 (sRGB)
const JOINT_SOIL_SRGB: vec3<f32>      = vec3<f32>(0.195, 0.189, 0.178); // 凹缝压实深灰褐泥土与腐殖质色 (sRGB)
const JOINT_SAND_SRGB: vec3<f32>      = vec3<f32>(0.358, 0.346, 0.324); // 接缝冲积干粗砂与细砾底色 (sRGB)
const QUARTZ_SPECK_SRGB: vec3<f32>    = vec3<f32>(0.795, 0.788, 0.772); // 露骨料灰白石英/石灰岩碎粒色 (sRGB)
const PALE_SAND_SRGB: vec3<f32>       = vec3<f32>(0.525, 0.518, 0.505); // 水泥基体嵌砂浅灰矿粒色 (sRGB)
const TAN_SAND_SRGB: vec3<f32>        = vec3<f32>(0.485, 0.454, 0.410); // 露骨料暖褐河砂碎粒色 (sRGB)
const DARK_GRIT_SRGB: vec3<f32>       = vec3<f32>(0.185, 0.183, 0.179); // 露骨料深灰玄武岩碎粒色 (sRGB)
const MOSS_STEM_SRGB: vec3<f32>       = vec3<f32>(0.120, 0.134, 0.078); // 凹缝苔藓暗根隙与枯褐基底色 (sRGB)
const MOSS_FROND_SRGB: vec3<f32>      = vec3<f32>(0.215, 0.252, 0.128); // 实拍沉稳暗橄榄绿苔藓绒垫色 (sRGB)
const MOSS_TIP_SRGB: vec3<f32>        = vec3<f32>(0.302, 0.338, 0.174); // 苔藓微芽顶尖受光哑光橄榄黄绿色 (sRGB)
const ROSETTE_LEAF_SRGB: vec3<f32>    = vec3<f32>(0.325, 0.365, 0.205); // 缝隙零星微型草芽自然暗绿叶色 (sRGB)
const DUST_HAZE_SRGB: vec3<f32>       = vec3<f32>(0.568, 0.564, 0.552); // 表面日晒干灰与擦白磨损色 (sRGB)
const GRIME_STAIN_SRGB: vec3<f32>     = vec3<f32>(0.172, 0.171, 0.167); // 户外街面烟尘/油污/潮渍暗炭灰 (sRGB)
const WEATHER_DARK_SRGB: vec3<f32>    = vec3<f32>(0.242, 0.240, 0.236); // 局部深灰风化湿痕/烟灰沉降色 (sRGB)
const STRAW_LIGHT_SRGB: vec3<f32>     = vec3<f32>(0.565, 0.518, 0.428); // 搭在石面的干枯杂草茎/枯叶风干灰麦秆色 (sRGB)
const STRAW_DARK_SRGB: vec3<f32>      = vec3<f32>(0.305, 0.276, 0.220); // 老旧沾灰枯草茎/草簇阴影暖灰褐色 (sRGB)

const GRID_CELLS: f32 = 12.0;           // 单个无缝烘焙周期内的基础方格数（4 的整数倍保证 90° 人字形无缝）
const CELL_SIZE_M: f32 = 0.058;         // 单格物理宽度（米）=> 单砖节距 116 × 58 mm，烘焙周期 696 mm
const REPEAT_M: f32 = GRID_CELLS * CELL_SIZE_M;
const WEAR_DOMAIN_M: f32 = 0.320;       // 非周期 3D 脏污、烟尘、粉霜与青苔生态宏区尺度（米）
const NORMAL_PACK_SCALE: f32 = 1.00;    // 切线斜率打包系数（支持 ±1.00 = ±45° 清晰倒角侧壁且保持细腻精度）
const POM_DEPTH_M: f32 = 0.0088;        // 视差贴图全高度物理深度（8.8 mm：砖面到凹缝约 6.0 mm 立体落差，无拉丝重影）
const POM_DEPTH_UV: f32 = POM_DEPTH_M / REPEAT_M;

const JOINT_HALF_CELL: f32 = 0.032;     // 半砖缝名义宽度（整缝 ~3.7 mm，叠加崩边自然起伏）
const CORNER_R_CELL: f32 = 0.032;       // 干压风化道板砖紧致微角
const BEVEL_W_CELL: f32 = 0.044;        // 实拍硬朗微倒角砖肩宽度（~2.5 mm，平顶利落且 POM 侧壁立体分明）

const BASE_BRICK_ROUGHNESS: f32 = 0.895;// 干爽风化混凝土石砖基础哑光粗糙度
const JOINT_ROUGHNESS: f32 = 0.972;     // 凹缝压实泥沙与青苔深哑光粗糙度
const MINERAL_GRAIN_AMP: f32 = 1.34;    // 连续粗细矿砂颗粒反差与微浮雕强度
const AGGREGATE_AMOUNT: f32 = 1.30;     // 露骨料石英/石灰岩/河砂/深灰碎砾密度
const EDGE_CHIP_AMOUNT: f32 = 1.32;     // 砖边与转角自然崩蚀缺口、毛刺与脏缘强度
const MOSS_AMOUNT: f32 = 1.06;          // 凹缝深橄榄苔藓绒垫与微芽覆盖强度
const GRIME_AMOUNT: f32 = 1.46;         // 跨砖与单砖街面烟尘、油渍、潮暗污垢强度
const DUST_AMOUNT: f32 = 1.08;          // 表面干灰、踩踏磨旧与刮擦白痕强度
const PITTING_AMOUNT: f32 = 1.22;       // 局部混凝土水泥浆风化露砂剥蚀糙面强度
const MACRO_UNEVEN_AMP: f32 = 0.19;     // 手工铺装地基微起伏强度

@group(0) @binding(1) var paver_tex: texture_2d<f32>;
@group(0) @binding(2) var paver_sampler: sampler;
@group(0) @binding(3) var paver_normal_tex: texture_2d<f32>;
@group(0) @binding(4) var paver_aux_tex: texture_2d<f32>;

// ==========================================
// 1. 严格整数取模与位混合哈希（100% 消除跨后端精度差异与回绕接缝）
// ==========================================

fn linear_to_srgb(c: vec3<f32>) -> vec3<f32> {
    return pow(clamp(c, vec3<f32>(0.0), vec3<f32>(1.0)), vec3<f32>(1.0 / 2.2));
}

fn wrap_i32(v: i32, period: i32) -> i32 {
    let p_u = u32(max(period, 1));
    let bias = i32((65536u / p_u) * p_u);
    return i32(u32(v + bias) % p_u);
}

fn hash21_int(ip: vec2<i32>, seed: u32) -> f32 {
    var h = (bitcast<u32>(ip.x) * 374761393u)
          ^ (bitcast<u32>(ip.y) * 668265263u)
          ^ (seed * 2246822519u);
    h = (h ^ (h >> 13u)) * 1274126177u;
    h = h ^ (h >> 16u);
    return f32(h & 0x00ffffffu) * (1.0 / 16777216.0);
}

fn hash22_int(ip: vec2<i32>, seed: u32) -> vec2<f32> {
    return vec2<f32>(
        hash21_int(ip, seed),
        hash21_int(ip, (seed * 1664525u) + 1013904223u)
    );
}

fn tile_noise_int(uv: vec2<f32>, period: f32, seed: u32) -> f32 {
    let p_i = max(i32(round(period)), 1);
    let p = uv * f32(p_i);
    let fl = floor(p);
    let f = p - fl;
    let w = f * f * (3.0 - 2.0 * f);
    let i = vec2<i32>(fl);

    let x0 = wrap_i32(i.x, p_i);
    let x1 = wrap_i32(i.x + 1, p_i);
    let y0 = wrap_i32(i.y, p_i);
    let y1 = wrap_i32(i.y + 1, p_i);

    let a = hash21_int(vec2<i32>(x0, y0), seed);
    let b = hash21_int(vec2<i32>(x1, y0), seed);
    let c = hash21_int(vec2<i32>(x0, y1), seed);
    let d = hash21_int(vec2<i32>(x1, y1), seed);
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fn tile_fbm_int(uv: vec2<f32>, base_period: f32, seed: u32) -> f32 {
    var sum: f32 = 0.0;
    var amp: f32 = 0.5;
    var period = base_period;
    var off = vec2<f32>(0.0);
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * tile_noise_int(uv + off, period, seed + u32(i) * 97u);
        period *= 2.0;
        off += vec2<f32>(0.37, 0.61);
        amp *= 0.5;
    }
    return sum;
}

fn tile_noise_diag(uv: vec2<f32>, period: f32, seed: u32) -> f32 {
    let duv = vec2<f32>(uv.x + uv.y, uv.x - uv.y);
    return tile_noise_int(duv, period, seed);
}

fn tile_noise_skew(uv: vec2<f32>, period: f32, seed: u32) -> f32 {
    let suv = vec2<f32>(2.0 * uv.x + uv.y, uv.x - 2.0 * uv.y);
    return tile_noise_int(suv, period, seed);
}

// 多尺度严格无缝周期性不规则棱角矿砂颗粒/碎砾/麻面微坑
// 返回 vec3(core_mask, dome_height, grain_rnd)
fn eval_aggregate_layer(
    uv: vec2<f32>,
    cells: f32,
    prob: f32,
    r_min: f32,
    r_max: f32,
    seed: u32
) -> vec3<f32> {
    let c_i = max(i32(round(cells)), 1);
    let p = uv * f32(c_i);
    let fl = floor(p);
    let f = p - fl;
    let base_i = vec2<i32>(fl);

    var best_mask: f32 = 0.0;
    var best_h: f32 = 0.0;
    var best_rnd: f32 = 0.0;

    for (var oy: i32 = -1; oy <= 1; oy++) {
        for (var ox: i32 = -1; ox <= 1; ox++) {
            let cell = vec2<i32>(wrap_i32(base_i.x + ox, c_i), wrap_i32(base_i.y + oy, c_i));
            let rnd = hash21_int(cell, seed);
            if (rnd > prob) { continue; }

            let j = hash22_int(cell, seed + 17u);
            let center = vec2<f32>(f32(ox), f32(oy)) + 0.14 + j * 0.72;
            let dv = f - center;
            if (dot(dv, dv) > 0.38) { continue; }

            let r2 = hash22_int(cell, seed + 41u);
            let ang = r2.x * 6.2831853;
            let ca = cos(ang);
            let sa = sin(ang);
            let aspect = mix(0.52, 1.72, r2.y);
            let rot = vec2<f32>(dv.x * ca - dv.y * sa, (dv.x * sa + dv.y * ca) * aspect);

            let r3 = hash22_int(cell, seed + 83u);
            let phi = atan2(rot.y, rot.x);
            let ph = r3.x * 6.2831853;
            let facet = 1.0 + 0.21 * cos(phi * 3.0 + ph) + 0.13 * sin(phi * 5.0 - ph * 1.7);
            let dist = length(rot) / facet;

            let rad = mix(r_min, r_max, pow(r3.y, 1.45));
            if (dist >= rad * 1.15) { continue; }

            let m = 1.0 - smoothstep(rad * 0.42, rad, dist);
            let dome = sqrt(max(1.0 - clamp((dist / rad) * (dist / rad), 0.0, 1.0), 0.0));
            let r4 = hash22_int(cell, seed + 131u);
            let shade = 0.54 + 0.46 * r4.x;
            if (m * shade > best_mask) {
                best_mask = m * shade;
                best_h = dome * shade;
                best_rnd = r4.y;
            }
        }
    }
    return vec3<f32>(best_mask, best_h, best_rnd);
}

// -------------------------------------------------------------------------
// 2048×2048 凹缝苔藓绒垫、直立微芽、星状草芽与干枯草屑/松针细屑生成器
// -------------------------------------------------------------------------

fn eval_moss_pad_layer(uv: vec2<f32>, cells: f32, prob: f32, r_min: f32, r_max: f32, seed: u32) -> vec2<f32> {
    let c_i = max(i32(round(cells)), 1);
    let p = uv * f32(c_i);
    let fl = floor(p);
    let f = p - fl;
    let base_i = vec2<i32>(fl);

    var best_pad: f32 = 0.0;
    var best_dome: f32 = 0.0;

    for (var oy: i32 = -1; oy <= 1; oy++) {
        for (var ox: i32 = -1; ox <= 1; ox++) {
            let cell = vec2<i32>(wrap_i32(base_i.x + ox, c_i), wrap_i32(base_i.y + oy, c_i));
            let rnd = hash21_int(cell, seed);
            if (rnd > prob) { continue; }

            let j = hash22_int(cell, seed + 23u);
            let center = vec2<f32>(f32(ox), f32(oy)) + 0.12 + j * 0.76;
            let dv = f - center;
            let d2 = dot(dv, dv);
            if (d2 > 0.78) { continue; }

            let r2 = hash22_int(cell, seed + 59u);
            let d = sqrt(max(d2, 1e-6));
            let phi = atan2(dv.y, dv.x);
            let ph1 = r2.x * 6.2831853;
            let ph2 = r2.y * 6.2831853;
            let fur = 0.78
                    + 0.15 * cos(phi * 5.0 + ph1)
                    + 0.12 * sin(phi * 11.0 + ph2)
                    + 0.07 * cos(phi * 17.0 - ph1 * 1.4);
            let rad = mix(r_min, r_max, hash21_int(cell, seed + 97u)) * fur;
            if (d >= rad * 1.05) { continue; }

            let cov = 1.0 - smoothstep(rad * 0.56, rad, d);
            let dome = clamp(1.0 - (d / max(rad, 1e-4)), 0.0, 1.0);
            if (cov > best_pad) {
                best_pad = cov;
                best_dome = dome;
            }
        }
    }
    return vec2<f32>(best_pad, best_dome);
}

fn eval_moss_shoots(uv: vec2<f32>, cells: f32, prob: f32, r_min: f32, r_max: f32, seed: u32) -> vec4<f32> {
    let c_i = max(i32(round(cells)), 1);
    let p = uv * f32(c_i);
    let fl = floor(p);
    let f = p - fl;
    let base_i = vec2<i32>(fl);

    var best_m: f32 = 0.0;
    var best_tip: f32 = 0.0;
    var best_g = vec2<f32>(0.0);

    for (var oy: i32 = -1; oy <= 1; oy++) {
        for (var ox: i32 = -1; ox <= 1; ox++) {
            let cell = vec2<i32>(wrap_i32(base_i.x + ox, c_i), wrap_i32(base_i.y + oy, c_i));
            let rnd = hash21_int(cell, seed);
            if (rnd > prob) { continue; }

            let j = hash22_int(cell, seed + 19u);
            let center = vec2<f32>(f32(ox), f32(oy)) + 0.14 + j * 0.72;
            let dv = f - center;
            let d2 = dot(dv, dv);
            if (d2 > 0.48) { continue; }

            let r2 = hash22_int(cell, seed + 47u);
            let r3 = hash22_int(cell, seed + 89u);
            let d = sqrt(max(d2, 1e-6));
            let phi = atan2(dv.y, dv.x);
            let ph1 = r2.x * 6.2831853;
            let lobes = floor(mix(5.0, 8.99, r2.y));

            let frond = 0.5 + 0.5 * cos(phi * lobes + ph1);
            let star_r = 0.48 + 0.52 * pow(frond, 1.40);
            let rad = mix(r_min, r_max, r3.x) * star_r;
            if (d >= rad * 1.08) { continue; }

            let cov = 1.0 - smoothstep(rad * 0.52, rad, d);
            let r_norm = clamp(d / max(rad, 1e-4), 0.0, 1.0);
            let crown_bud = (1.0 - smoothstep(0.0, 0.46, r_norm)) * 0.44;
            let leaflet_ridge = pow(frond, 0.88) * sin(clamp(r_norm * 2.8, 0.0, 3.1415926)) * 0.80;
            let tip = clamp((crown_bud + leaflet_ridge) * (0.70 + 0.30 * r3.y), 0.0, 1.0);

            if (cov * (0.55 + 0.45 * tip) > best_m * (0.55 + 0.45 * best_tip)) {
                best_m = cov;
                best_tip = tip;
                best_g = (dv / d) * (r_norm * 0.44 * cov);
            }
        }
    }
    return vec4<f32>(best_m, best_tip, best_g.x, best_g.y);
}

fn eval_tiny_rosette(uv: vec2<f32>, cells: f32, prob: f32, seed: u32) -> vec4<f32> {
    let c_i = max(i32(round(cells)), 1);
    let p = uv * f32(c_i);
    let fl = floor(p);
    let f = p - fl;
    let base_i = vec2<i32>(fl);

    var best_m: f32 = 0.0;
    var best_tip: f32 = 0.0;
    var best_sh: f32 = 0.0;
    var best_g = vec2<f32>(0.0);

    for (var oy: i32 = -1; oy <= 1; oy++) {
        for (var ox: i32 = -1; ox <= 1; ox++) {
            let cell = vec2<i32>(wrap_i32(base_i.x + ox, c_i), wrap_i32(base_i.y + oy, c_i));
            let rnd = hash21_int(cell, seed);
            if (rnd > prob) { continue; }

            let j = hash22_int(cell, seed + 31u);
            let center = vec2<f32>(f32(ox), f32(oy)) + 0.18 + j * 0.64;
            let dv = f - center;
            let d2 = dot(dv, dv);
            if (d2 > 0.38) { continue; }

            let r2 = hash22_int(cell, seed + 67u);
            let r3 = hash22_int(cell, seed + 109u);
            let d = sqrt(max(d2, 1e-6));
            let phi = atan2(dv.y, dv.x);
            let ph = r2.x * 6.2831853;
            let n_leaves = floor(mix(5.0, 6.99, r2.y));

            let bend = d * (r3.x - 0.5) * 1.5;
            let leaf_ang = abs(sin((phi + ph + bend) * (n_leaves * 0.5)));
            let max_r = mix(0.28, 0.44, r3.y);
            let r_t = clamp(d / max_r, 0.0, 1.0);
            let leaf_w = mix(0.20, 0.40, sin(r_t * 3.1415926)) * (1.0 - r_t * 0.32);

            let len_var = 0.76 + 0.30 * sin(phi * (n_leaves * 0.5 + 1.0) + ph * 2.1);
            let r_eff = max_r * len_var;
            let in_len = 1.0 - smoothstep(r_eff * 0.82, r_eff, d);
            let in_blade = 1.0 - smoothstep(leaf_w * 0.42, leaf_w, 1.0 - leaf_ang);
            let bud = 1.0 - smoothstep(0.04, 0.085, d);
            let leaf_m = max(in_len * in_blade, bud);

            let sh = (1.0 - smoothstep(r_eff * 0.25, r_eff * 1.15, d)) * 0.40;
            best_sh = max(best_sh, sh);

            if (leaf_m > best_m) {
                best_m = leaf_m;
                let midrib = clamp(leaf_ang, 0.0, 1.0);
                best_tip = clamp(0.82 + 0.18 * (0.45 * r_t + 0.55 * midrib), 0.80, 1.0);
                best_g = (dv / d) * (0.30 * r_t * leaf_m);
            }
        }
    }
    return vec4<f32>(best_m, best_tip, best_sh, length(best_g));
}

struct BotanyResult {
    mask: f32,
    tip_val: f32,
    slope: vec2<f32>,
};

fn eval_crevice_botany(uv: vec2<f32>, sdf: f32, joint_mask: f32) -> BotanyResult {
    // 苔藓紧贴凹缝底部与内唇生长，不过度爬上高砖面
    let in_moss_zone = smoothstep(-0.012, 0.008, sdf);
    let in_ros_zone  = smoothstep(-0.020, 0.005, sdf);
    if (in_ros_zone < 0.005) {
        return BotanyResult(0.0, 0.0, vec2<f32>(0.0));
    }

    let pad1 = eval_moss_pad_layer(uv, 56.0,  0.84, 0.40, 0.72, 301u);
    let pad2 = eval_moss_pad_layer(uv, 104.0, 0.82, 0.34, 0.62, 347u);
    let pad_cov  = max(pad1.x, pad2.x * 0.94);
    let pad_dome = max(pad1.y, pad2.y * 0.92);

    let sh1 = eval_moss_shoots(uv, 176.0, 0.84, 0.34, 0.56, 401u);
    let sh2 = eval_moss_shoots(uv, 304.0, 0.86, 0.32, 0.54, 457u);
    let shoot_cov = max(sh1.x, sh2.x * 0.94);
    let shoot_tip = clamp(max(sh1.y * sh1.x, sh2.y * sh2.x) * 0.84 + pad_dome * 0.26, 0.0, 1.0);

    let micro_frond = tile_noise_diag(uv + vec2<f32>(0.31, 0.67), 720.0, 503u) * 0.55
                    + tile_noise_skew(uv + vec2<f32>(0.73, 0.19), 540.0, 541u) * 0.45;
    let frond_detail = smoothstep(0.18, 0.84, micro_frond);

    let pocket_boost = 0.90 + 0.34 * smoothstep(0.010, 0.036, sdf);
    let moss_mask = clamp(pad_cov * (0.54 + 0.60 * shoot_cov) * (0.78 + 0.30 * frond_detail) * pocket_boost * in_moss_zone, 0.0, 1.0);
    let moss_tip  = clamp((0.12 + 0.58 * shoot_tip) * (0.68 + 0.44 * frond_detail), 0.04, 0.72);
    let moss_slope = (sh1.zw * 0.68 + sh2.zw * 0.58) * pad_cov * in_moss_zone;

    let ros = eval_tiny_rosette(uv, 64.0, 0.18, 607u);
    let ros_mask = ros.x * in_ros_zone * (0.45 + 0.55 * joint_mask);

    let total_mask = max(moss_mask, ros_mask);
    let final_tip = select(moss_tip, ros.y, ros_mask > moss_mask * 0.74 && ros_mask > 0.24);
    return BotanyResult(total_mask, final_tip, moss_slope);
}

struct HerringboneHit {
    brick_i: vec2<i32>,
    is_horiz: f32,
    local_uv: vec2<f32>,    // 归一化砖面局部坐标 [-1,1] × [-0.5,0.5]
    sdf: f32,               // 格单位有符号距离：< 0 砖内，> 0 接缝内
    joint_mask: f32,        // 0 = 砖体，1 = 接缝
    bevel_t: f32,           // 0 = 砖唇外缘，1 = 砖面平区
    bevel_amt: f32,         // 0 = 砖面平区，1 = 倒角外缘
    edge_dir_uv: vec2<f32>, // 指向最近砖缝外的单位向量（烘焙 UV 空间）
    rim_band: f32,          // 宽幅毛细潮污砖缘带 [0,1]
    chip_amt: f32,          // 砖边与砖角崩缺强度 [0,1]
};

// 严格 4 格周期 90° 人字形互锁铺装（整数砖 ID 哈希，零边界错位）
fn eval_herringbone(uv: vec2<f32>, px_cell: f32) -> HerringboneHit {
    let g = uv * GRID_CELLS;
    let fl = floor(g);
    let f = g - fl;
    let ci = vec2<i32>(fl);
    let period_i = i32(GRID_CELLS);

    let cx_w = wrap_i32(ci.x, period_i);
    let cy_w = wrap_i32(ci.y, period_i);
    let m = wrap_i32(cx_w - cy_w, 4);

    var brick_i = vec2<i32>(cx_w, cy_w);
    var is_horiz = true;
    var local = vec2<f32>(0.0);

    if (m == 0) {
        is_horiz = true;
        brick_i = vec2<i32>(cx_w, cy_w);
        local = vec2<f32>(f.x - 1.0, f.y - 0.5);
    } else if (m == 1) {
        is_horiz = true;
        brick_i = vec2<i32>(wrap_i32(cx_w - 1, period_i), cy_w);
        local = vec2<f32>(f.x, f.y - 0.5);
    } else if (m == 3) {
        is_horiz = false;
        brick_i = vec2<i32>(cx_w, cy_w);
        local = vec2<f32>(f.y - 1.0, f.x - 0.5);
    } else {
        is_horiz = false;
        brick_i = vec2<i32>(cx_w, wrap_i32(cy_w - 1, period_i));
        local = vec2<f32>(f.y, f.x - 0.5);
    }

    let j_pos = (hash22_int(brick_i, 11u) - 0.5) * 0.022;
    let j_ang = (hash21_int(brick_i, 23u) - 0.5) * 0.020;
    let ca = cos(j_ang);
    let sa = sin(j_ang);
    let local_rot = vec2<f32>(
        local.x * ca - local.y * sa,
        local.x * sa + local.y * ca
    ) - j_pos;

    // 多尺度不规则砖边磨损、微锯齿与较大转角/边沿崩块
    let edge_wobble = (tile_noise_diag(uv + vec2<f32>(0.17, 0.43), 48.0, 701u) - 0.5) * 0.0085
                    + (tile_noise_skew(uv + vec2<f32>(0.63, 0.21), 84.0, 733u) - 0.5) * 0.0062
                    + (tile_noise_int(uv + vec2<f32>(0.39, 0.81), 320.0, 761u) - 0.5) * 0.0036;
    let chip_fine = eval_aggregate_layer(uv, 96.0, 0.28, 0.16, 0.38, 797u);
    let chip_big  = eval_aggregate_layer(uv, 44.0, 0.16, 0.14, 0.36, 809u);

    let size_var = (hash22_int(brick_i, 37u) - 0.5) * 0.012;
    let half_box = vec2<f32>(1.0, 0.5) + size_var - vec2<f32>(JOINT_HALF_CELL + CORNER_R_CELL);
    let q = abs(local_rot) - half_box;
    let sdf_clean = length(max(q, vec2<f32>(0.0))) + min(max(q.x, q.y), 0.0) - CORNER_R_CELL;

    // 砖角更容易发生缺口崩落
    let corner_prox = smoothstep(0.68, 0.96, abs(local_rot.x)) * smoothstep(0.28, 0.48, abs(local_rot.y));
    let chip_raw = chip_fine.x * 0.015 + chip_big.x * (0.022 + 0.026 * corner_prox);
    let edge_chip = chip_raw * EDGE_CHIP_AMOUNT;
    let sdf = sdf_clean + edge_wobble + edge_chip;

    let aa_w = max(px_cell * 1.10, 0.0014);
    let joint_mask = smoothstep(-aa_w, aa_w, sdf);

    let sgn = vec2<f32>(select(-1.0, 1.0, local_rot.x >= 0.0), select(-1.0, 1.0, local_rot.y >= 0.0));
    var grad_local = vec2<f32>(0.0);
    if (q.x > 0.0 || q.y > 0.0) {
        let mq = max(q, vec2<f32>(0.0));
        grad_local = normalize(mq + vec2<f32>(1e-5)) * sgn;
    } else if (q.x > q.y) {
        grad_local = vec2<f32>(sgn.x, 0.0);
    } else {
        grad_local = vec2<f32>(0.0, sgn.y);
    }
    let grad_cell = vec2<f32>(
        grad_local.x * ca + grad_local.y * sa,
        -grad_local.x * sa + grad_local.y * ca
    );
    let edge_dir_uv = select(vec2<f32>(grad_cell.y, grad_cell.x), grad_cell, is_horiz);

    let dist_in = max(-sdf, 0.0);
    // 局部倒角宽度受磨损与崩缺调制（老化砖肩宽窄不一）
    let bevel_w = BEVEL_W_CELL * (0.82 + 0.45 * tile_noise_diag(uv + vec2<f32>(0.21, 0.77), 64.0, 811u)) + edge_chip * 0.65;
    let bevel_t = clamp(dist_in / max(bevel_w, 0.018), 0.0, 1.0);
    let bevel_amt = (1.0 - smoothstep(0.0, 1.0, bevel_t)) * (1.0 - joint_mask);

    // 宽幅不对称毛细潮污砖缘框（实拍参考图核心特征：砖周暗脏、砖心磨亮）
    let rim_n = tile_fbm_int(uv + vec2<f32>(0.29, 0.67), 32.0, 821u) - 0.5;
    let rim_w = 0.175 + rim_n * 0.115 + corner_prox * 0.055;
    let rim_band = (1.0 - smoothstep(0.008, max(rim_w, 0.045), dist_in)) * (1.0 - joint_mask);

    let chip_amt = clamp((chip_fine.x * 0.55 + chip_big.x * 1.15) * (1.0 - smoothstep(0.0, 0.11, dist_in)), 0.0, 1.0);

    return HerringboneHit(
        brick_i,
        select(0.0, 1.0, is_horiz),
        local_rot,
        sdf,
        joint_mask,
        bevel_t,
        bevel_amt,
        edge_dir_uv,
        rim_band,
        chip_amt
    );
}

// 干压风化混凝土砂质微浮雕与浅层剥蚀露砂粗糙面高度场（拒绝火山岩大黑孔）
fn eval_concrete_micro_height(uv: vec2<f32>, pit_zone: f32) -> f32 {
    let flat_var = (tile_fbm_int(uv + vec2<f32>(0.13, 0.57), 16.0, 907u) - 0.5) * 0.015;
    let sand_1   = (tile_noise_diag(uv + vec2<f32>(0.23, 0.71), 168.0, 941u) - 0.5) * 0.017;
    let sand_2   = (tile_noise_skew(uv + vec2<f32>(0.61, 0.19), 240.0, 977u) - 0.5) * 0.015;
    let sand_3   = (tile_noise_int(uv + vec2<f32>(0.37, 0.83), 576.0, 1013u) - 0.5) * 0.012;
    let sand_4   = (tile_noise_diag(uv + vec2<f32>(0.89, 0.41), 768.0, 1049u) - 0.5) * 0.009;

    // 细腻砂浆针孔与浅层风化剥蚀糙坑（贴合实拍干压混凝土，无夸张圆洞）
    let pore_crag = eval_aggregate_layer(uv, 210.0, 0.34, 0.08, 0.22, 1103u);
    let pore_pin  = eval_aggregate_layer(uv, 400.0, 0.38, 0.07, 0.19, 1151u);
    let erode_rough = (tile_noise_diag(uv + vec2<f32>(0.57, 0.19), 120.0, 1087u) - 0.5) * 0.024 * pit_zone;
    let pits = (pore_crag.y * 0.018 * (0.10 + 0.95 * pit_zone)
              + pore_pin.y * 0.013 * (0.16 + 0.85 * pit_zone)) * PITTING_AMOUNT;

    return 0.5 + flat_var + erode_rough + (sand_1 + sand_2 + sand_3 + sand_4) * MINERAL_GRAIN_AMP - pits - pit_zone * 0.012;
}

// 凹缝压实泥沙、粗砂与嵌缝碎砾高度场
fn eval_joint_earth_height(uv: vec2<f32>) -> f32 {
    let lump   = (tile_fbm_int(uv + vec2<f32>(0.19, 0.61), 64.0, 1201u) - 0.5) * 0.085;
    let coarse = (tile_noise_diag(uv + vec2<f32>(0.53, 0.17), 192.0, 1237u) - 0.5) * 0.052;
    let grit   = (tile_noise_skew(uv + vec2<f32>(0.81, 0.37), 320.0, 1277u) - 0.5) * 0.036;
    let fine   = (tile_noise_int(uv + vec2<f32>(0.27, 0.91), 896.0, 1301u) - 0.5) * 0.020;
    let pebble = eval_aggregate_layer(uv, 148.0, 0.40, 0.12, 0.32, 1361u).y * 0.064;
    return 0.5 + lump + coarse + grit + fine + pebble;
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
    let px_cell = max(length(fwidth(uv)) * GRID_CELLS, GRID_CELLS / 2048.0);
    let hb = eval_herringbone(uv, px_cell);

    // 1) 单砖随机属性（强对比老化色差 + 单砖沉降高度差 + 轻微不平倾角）
    let b_lum_r    = hash21_int(hb.brick_i, 53u);
    let b_warm_r   = hash21_int(hb.brick_i, 79u);
    let b_pit_r    = hash21_int(hb.brick_i, 107u);
    let b_agg_r    = hash21_int(hb.brick_i, 139u);
    let b_stain_r  = hash21_int(hb.brick_i, 173u);
    let b_pale_r   = hash21_int(hb.brick_i, 199u);
    let b_height_r = hash21_int(hb.brick_i, 211u);
    let b_edge_r   = hash22_int(hb.brick_i, 227u);
    let b_tilt     = (hash22_int(hb.brick_i, 251u) - 0.5) * 0.044;

    // 局部水泥表皮风化剥蚀烂面斑块（带明显粗糙凹坑与露骨料）
    let pit_cloud = tile_fbm_int(uv + vec2<f32>(0.33, 0.77), 22.0, 1409u);
    let pit_fine_c = tile_fbm_int(uv + vec2<f32>(0.71, 0.23), 56.0, 1423u);
    let pit_zone = smoothstep(0.42, 0.74, pit_cloud * 0.54 + pit_fine_c * 0.18 + b_pit_r * 0.42) * PITTING_AMOUNT;

    // 2) 砖面微法线 + 陡峭倒角砖肩法线（配合 POM 呈现真实砖体厚度与侧壁光影）
    let eps = 0.00046;
    let h_c0 = eval_concrete_micro_height(uv, pit_zone);
    let h_cx = eval_concrete_micro_height(uv + vec2<f32>(eps, 0.0), pit_zone)
             - eval_concrete_micro_height(uv - vec2<f32>(eps, 0.0), pit_zone);
    let h_cy = eval_concrete_micro_height(uv + vec2<f32>(0.0, eps), pit_zone)
             - eval_concrete_micro_height(uv - vec2<f32>(0.0, eps), pit_zone);

    let concrete_n_scale = 0.0086;
    var brick_slope = vec2<f32>(
        clamp(-h_cx / (2.0 * eps) * concrete_n_scale, -0.42, 0.42),
        clamp(-h_cy / (2.0 * eps) * concrete_n_scale, -0.42, 0.42)
    );

    let micro_sx = (tile_noise_diag(uv + vec2<f32>(0.11, 0.49), 480.0, 1451u) - 0.5) * 0.155
                 + (tile_noise_int(uv + vec2<f32>(0.67, 0.23), 1024.0, 1487u) - 0.5) * 0.120;
    let micro_sy = (tile_noise_diag(uv + vec2<f32>(0.37, 0.83), 480.0, 1511u) - 0.5) * 0.155
                 + (tile_noise_int(uv + vec2<f32>(0.83, 0.13), 1024.0, 1553u) - 0.5) * 0.120;
    brick_slope += vec2<f32>(micro_sx, micro_sy) * MINERAL_GRAIN_AMP;

    // 利落硬朗的倒角砖肩与崩边坡度（保留扎实 POM 侧壁与立体边缘光影）
    let bevel_rough = 0.78 + 0.44 * tile_noise_diag(uv + vec2<f32>(0.41, 0.17), 192.0, 1597u);
    let bevel_curve = pow(hb.bevel_amt, 0.96);
    let bevel_slope = hb.edge_dir_uv * ((bevel_curve * 0.70 + hb.chip_amt * 0.30) * bevel_rough);
    brick_slope += b_tilt + bevel_slope;

    // 3) 中性灰粗矿砂混凝土基体 + 真实单砖明暗/老化批次差异
    let cloud_lo = tile_fbm_int(uv + vec2<f32>(0.29, 0.61), 14.0, 1621u) - 0.5;
    let cloud_md = tile_fbm_int(uv + vec2<f32>(0.73, 0.19), 38.0, 1663u) - 0.5;
    let blotch_n = tile_fbm_int(uv + vec2<f32>(0.47, 0.83), 26.0, 1693u);

    let grit_a = tile_noise_diag(uv + vec2<f32>(0.51, 0.17), 224.0, 1709u) - 0.5;
    let grit_b = tile_noise_skew(uv + vec2<f32>(0.17, 0.79), 336.0, 1747u) - 0.5;
    let grit_c = tile_noise_int(uv + vec2<f32>(0.63, 0.31), 672.0, 1789u) - 0.5;
    let grit_d = tile_noise_diag(uv + vec2<f32>(0.27, 0.89), 960.0, 1823u) - 0.5;
    let mineral_matrix = (grit_a * 0.19 + grit_b * 0.19 + grit_c * 0.16 + grit_d * 0.13) * MINERAL_GRAIN_AMP;
    let grain_break = clamp(0.80 + (grit_a + grit_b) * 0.65, 0.44, 1.18);

    // 对齐实拍 p25=0.435..p75=0.635 的单砖深浅分布（深旧砖与日晒浅砖鲜明交错）
    let batch_lum = mix(0.60, 1.32, pow(b_lum_r, 0.96));
    let batch_warm = (b_warm_r - 0.5) * 0.024;
    let batch_tint = vec3<f32>(1.0 + batch_warm, 1.0 + batch_warm * 0.25, 1.0 - batch_warm * 0.75) * batch_lum;

    var brick_col = srgb_to_linear(BRICK_BASE_SRGB) * batch_tint;
    brick_col *= clamp(1.0 + cloud_lo * 0.28 + cloud_md * 0.20 + mineral_matrix, 0.52, 1.46);

    // 单砖颗粒感不对称烟尘/潮渍渐变（还原实拍图半砖发暗、边角黑垢与干湿边界）
    let asym_vec = normalize((b_edge_r - 0.5) + vec2<f32>(0.02, -0.03));
    let asym_proj = dot(hb.local_uv, asym_vec);
    let stain_field = asym_proj * 0.82 + (blotch_n - 0.5) * 1.20 + cloud_md * 0.65;
    let brick_stain_mask = smoothstep(-0.18, 0.52, stain_field) * smoothstep(0.14, 0.78, b_stain_r);
    let stain_ring = exp(-pow((stain_field - 0.10) * 5.0, 2.0)) * smoothstep(0.28, 0.84, b_stain_r) * 0.28;
    brick_col = mix(
        brick_col,
        srgb_to_linear(GRIME_STAIN_SRGB) * (0.74 + 0.34 * b_lum_r),
        clamp((brick_stain_mask * 0.56 + stain_ring * 0.34) * grain_break, 0.0, 0.68)
    );

    let brick_pale_mask = smoothstep(0.08, 0.72, -asym_proj + cloud_lo * 0.85) * smoothstep(0.42, 0.92, b_pale_r);
    brick_col = mix(brick_col, srgb_to_linear(DUST_HAZE_SRGB) * (0.82 + 0.26 * b_lum_r), brick_pale_mask * 0.24 * grain_break);

    // 局部水泥浆风化剥蚀露砂粗糙面（浅灰褐细砾砂窝，非黑色火山孔）
    let pore_crag = eval_aggregate_layer(uv, 210.0, 0.34, 0.08, 0.22, 1103u);
    let pore_pin  = eval_aggregate_layer(uv, 400.0, 0.38, 0.07, 0.19, 1151u);
    let pit_vis = clamp((pore_crag.x * (0.14 + 0.88 * pit_zone) + pore_pin.x * (0.18 + 0.75 * pit_zone)) * PITTING_AMOUNT, 0.0, 1.0);
    let pit_earth = srgb_to_linear(vec3<f32>(0.232, 0.224, 0.212));
    brick_col = mix(brick_col, pit_earth, pit_vis * 0.44);
    brick_col *= 1.0 - pit_zone * 0.15;

    // 零星深灰微暗霉斑/风化斑点（保持纯中性混凝土灰阶，不引入土黄泥斑）
    let dark_spot = eval_aggregate_layer(uv, 52.0, 0.24, 0.08, 0.24, 1847u);
    let ash_spot  = eval_aggregate_layer(uv, 34.0, 0.22, 0.11, 0.30, 1861u);
    brick_col = mix(brick_col, srgb_to_linear(GRIME_STAIN_SRGB) * 0.88, dark_spot.x * 0.42 * grain_break);
    brick_col = mix(brick_col, srgb_to_linear(WEATHER_DARK_SRGB), ash_spot.x * 0.36 * grain_break);

    // 宽幅不对称毛细潮污砖缘框（实拍参考图核心辨识度：砖边显著比砖心发暗发脏）
    let rim_break = smoothstep(0.08, 0.70, tile_fbm_int(uv + vec2<f32>(0.59, 0.31), 28.0, 1871u) * 0.62 + (0.5 + 0.5 * asym_proj) * 0.36 + 0.18);
    let rim_col = srgb_to_linear(BRICK_RIM_GRIME_SRGB) * (0.72 + 0.34 * b_lum_r);
    let rim_weight = clamp((hb.rim_band * rim_break * 0.76 + hb.bevel_amt * 0.42) * grain_break, 0.0, 0.80);
    brick_col = mix(brick_col, rim_col, rim_weight);
    brick_col = mix(brick_col, srgb_to_linear(vec3<f32>(0.275, 0.270, 0.260)) * batch_lum, hb.chip_amt * 0.46);

    // 4) 簇生分布的多级天然粗细骨料（尤其在剥蚀烂面区密集外露）
    let agg_cluster = smoothstep(0.18, 0.78, tile_fbm_int(uv + vec2<f32>(0.42, 0.18), 32.0, 1907u));
    let agg_density = (0.64 + 0.70 * agg_cluster + 0.42 * b_agg_r + 0.78 * pit_zone) * AGGREGATE_AMOUNT;

    let p_sand1 = eval_aggregate_layer(uv, 280.0, 0.48, 0.078, 0.21, 2003u);
    let p_sand2 = eval_aggregate_layer(uv, 144.0, 0.38, 0.072, 0.195, 2053u);
    let pale_m  = clamp((p_sand1.x * 0.78 + p_sand2.x * 0.92) * agg_density, 0.0, 1.0);

    let t_sand = eval_aggregate_layer(uv, 188.0, 0.34, 0.074, 0.195, 2111u);
    let tan_m  = clamp(t_sand.x * 0.88 * agg_density, 0.0, 1.0);
    let d_fine = eval_aggregate_layer(uv, 224.0, 0.38, 0.075, 0.195, 2153u);
    let d_med  = eval_aggregate_layer(uv, 108.0, 0.26, 0.064, 0.175, 2207u);
    let dark_m = clamp((d_fine.x * 0.78 + d_med.x * 0.95) * agg_density, 0.0, 1.0);

    let w_fine = eval_aggregate_layer(uv, 240.0, 0.24, 0.060, 0.172, 2267u);
    let w_med  = eval_aggregate_layer(uv, 120.0, 0.18, 0.054, 0.165, 2311u);
    let w_big  = eval_aggregate_layer(uv, 56.0,  0.10, 0.048, 0.140, 2371u);
    let white_m = clamp((w_fine.x * 0.72 + w_med.x * 0.98 + w_big.x * 1.20) * agg_density, 0.0, 1.0);
    let white_h = clamp(w_fine.y * 0.45 + w_med.y * 0.78 + w_big.y * 1.0, 0.0, 1.0);

    // 极稀疏明亮白色石灰/干白渍斑点（还原实拍图上零星可见的亮白微斑）
    let chalk_fleck = eval_aggregate_layer(uv, 28.0, 0.07, 0.032, 0.088, 2393u);

    let pale_col   = srgb_to_linear(PALE_SAND_SRGB) * (0.88 + 0.24 * p_sand1.z) * batch_lum;
    let tan_col    = srgb_to_linear(TAN_SAND_SRGB) * (0.84 + 0.28 * t_sand.z);
    let dark_col   = srgb_to_linear(DARK_GRIT_SRGB) * (0.76 + 0.34 * d_fine.z);
    let q_bright   = mix(0.70, 1.18, pow(w_med.z * 0.55 + w_fine.z * 0.45, 1.15));
    let quartz_col = srgb_to_linear(QUARTZ_SPECK_SRGB) * q_bright;

    let agg_rim_damp = (1.0 - hb.rim_band * rim_break * 0.32) * (1.0 - hb.bevel_amt * 0.68);
    brick_col = mix(brick_col, pale_col, pale_m * 0.60 * (1.0 - hb.bevel_amt * 0.45));
    brick_col = mix(brick_col, dark_col, dark_m * 0.64);
    brick_col = mix(brick_col, tan_col, tan_m * 0.50 * agg_rim_damp);
    brick_col = mix(brick_col, quartz_col, white_m * 0.86 * agg_rim_damp);
    brick_col = mix(brick_col, srgb_to_linear(vec3<f32>(0.85, 0.84, 0.81)), chalk_fleck.x * 0.78 * (1.0 - hb.bevel_amt));

    // 从砖缝散落到砖唇倒角上的零星细砂粒（枯草改为实时顶平面独立层，不烘焙进凹沟）
    let spill_sand = eval_aggregate_layer(uv, 260.0, 0.32, 0.07, 0.19, 2401u);
    let spill_zone = hb.bevel_amt * (0.55 + 0.45 * rim_break);
    brick_col = mix(brick_col, srgb_to_linear(JOINT_SAND_SRGB), spill_sand.x * spill_zone * 0.52);

    let agg_nx = (tile_noise_diag(uv + vec2<f32>(0.21, 0.63), 384.0, 2411u) - 0.5) * (white_h * 0.22 + pale_m * 0.12);
    let agg_ny = (tile_noise_diag(uv + vec2<f32>(0.77, 0.31), 384.0, 2459u) - 0.5) * (white_h * 0.22 + pale_m * 0.12);
    brick_slope += vec2<f32>(agg_nx, agg_ny);

    // 5) 深凹压实泥沙细砾接缝
    let h_j0 = eval_joint_earth_height(uv);
    let h_jx = eval_joint_earth_height(uv + vec2<f32>(eps, 0.0))
             - eval_joint_earth_height(uv - vec2<f32>(eps, 0.0));
    let h_jy = eval_joint_earth_height(uv + vec2<f32>(0.0, eps))
             - eval_joint_earth_height(uv - vec2<f32>(0.0, eps));
    var joint_slope = vec2<f32>(
        clamp(-h_jx / (2.0 * eps) * 0.0092, -0.55, 0.55),
        clamp(-h_jy / (2.0 * eps) * 0.0092, -0.55, 0.55)
    );
    let wall_w = JOINT_HALF_CELL * 0.52;
    let wall_slope_t = 1.0 - smoothstep(0.0, wall_w, max(hb.sdf, 0.0));
    joint_slope += hb.edge_dir_uv * (wall_slope_t * 0.72);

    let j_sand_n = tile_fbm_int(uv + vec2<f32>(0.37, 0.81), 88.0, 2503u);
    let j_grit_n = tile_noise_diag(uv + vec2<f32>(0.13, 0.61), 340.0, 2551u);
    let j_fine_n = tile_noise_int(uv + vec2<f32>(0.71, 0.27), 896.0, 2593u);
    let j_peb    = eval_aggregate_layer(uv, 148.0, 0.40, 0.12, 0.32, 1361u);
    let j_speck  = eval_aggregate_layer(uv, 320.0, 0.30, 0.06, 0.17, 2647u);

    let soil_col = srgb_to_linear(JOINT_SOIL_SRGB) * (0.70 + 0.40 * j_grit_n + 0.22 * j_fine_n);
    let sand_col = srgb_to_linear(JOINT_SAND_SRGB) * (0.82 + 0.32 * j_grit_n);
    var joint_col = mix(soil_col, sand_col, smoothstep(0.32, 0.78, j_sand_n) * 0.66);
    let j_peb_col = mix(srgb_to_linear(vec3<f32>(0.40, 0.39, 0.37)), srgb_to_linear(vec3<f32>(0.24, 0.23, 0.21)), j_peb.z);
    joint_col = mix(joint_col, j_peb_col, j_peb.x * 0.74);
    joint_col = mix(joint_col, srgb_to_linear(vec3<f32>(0.56, 0.54, 0.50)), j_speck.x * 0.56);

    // 紧贴砖壁内侧的柔和沟槽阴影（保留暗缝细节与苔藓层次，不糊死成纯黑）
    let lip_pinch = 1.0 - smoothstep(0.0, JOINT_HALF_CELL * 0.62, max(hb.sdf, 0.0));
    joint_col *= mix(0.95, 0.68, lip_pinch);

    // 6) 凹缝深橄榄苔藓与微芽
    let botany = eval_crevice_botany(uv, hb.sdf, hb.joint_mask);
    joint_slope += botany.slope * 0.62;

    // 7) 物理高度场构建（供三平面 POM 视差遮挡贴图与高度场自阴影使用）
    let b_height_off = (b_height_r - 0.5) * 0.095;
    let tilt_h = clamp(dot(hb.local_uv, b_tilt) * 0.48, -0.028, 0.028);
    let micro_h_delta = (h_c0 - 0.5) * 0.55;
    let pit_h_drop = pit_vis * 0.024 + pit_zone * 0.016;
    let agg_h_bump = white_h * 0.018 + pale_m * 0.008;
    let brick_top_h = clamp(0.87 + b_height_off + tilt_h + micro_h_delta - pit_h_drop + agg_h_bump, 0.66, 0.985);

    let lip_h = clamp(0.48 + b_height_off * 0.45 - hb.chip_amt * 0.10, 0.30, 0.56);
    let shoulder_prof = smoothstep(0.0, 1.0, pow(hb.bevel_t, 0.52));
    let brick_h = mix(lip_h, brick_top_h, shoulder_prof);

    let joint_floor_h = clamp(0.20 + (h_j0 - 0.5) * 0.30 + j_peb.y * 0.065, 0.08, 0.36);
    let wall_drop_t = smoothstep(0.0, wall_w, max(hb.sdf, 0.0));
    let joint_bed_h = mix(lip_h, joint_floor_h, wall_drop_t);
    let moss_h_lift = botany.mask * (0.045 + 0.085 * clamp(botany.tip_val / 0.72, 0.0, 1.0));
    let joint_h = clamp(joint_bed_h + moss_h_lift, 0.08, 0.54);

    let final_height = clamp(mix(brick_h, joint_h, hb.joint_mask), 0.0, 1.0);

    // 8) 合并最终贴图通道
    let albedo_lin = mix(brick_col, joint_col, hb.joint_mask);
    let final_slope = mix(brick_slope, joint_slope, hb.joint_mask);

    let brick_rough = clamp(
        BASE_BRICK_ROUGHNESS
        + cloud_lo * 0.040
        + pit_zone * 0.050
        + pit_vis * 0.035
        + hb.bevel_amt * 0.045
        - brick_pale_mask * 0.030
        - white_m * 0.13 * agg_rim_damp,
        0.72,
        0.968
    );
    let final_rough = mix(brick_rough, JOINT_ROUGHNESS, hb.joint_mask);

    let packed_tip = select(0.0, botany.tip_val, botany.mask > 0.02);

    let brick_ao = clamp(1.0 - hb.bevel_amt * 0.16 - pit_vis * 0.15 - hb.chip_amt * 0.12, 0.72, 1.0);
    let joint_ao = mix(0.80, 0.62, lip_pinch) * (0.92 + 0.12 * j_grit_n);
    let baked_ao = mix(brick_ao, joint_ao, hb.joint_mask);

    // 供 3D 脏污与浮灰在凹坑、砖缘和低处自然富集
    let wear_trap = clamp(pit_zone * 0.55 + pit_vis * 0.45 + hb.rim_band * 0.55 + hb.bevel_amt * 0.40, 0.0, 1.0);

    let albedo_srgb_packed = linear_to_srgb(albedo_lin);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(albedo_srgb_packed, final_rough);
    out.normal_height = vec4<f32>(
        clamp(final_slope.x * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        clamp(final_slope.y * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        packed_tip,
        final_height
    );
    out.aniso_data = vec4<f32>(
        hb.joint_mask,
        botany.mask,
        wear_trap,
        baked_ao
    );
    return out;
}

// ==========================================
// 2. 物体空间三平面视差遮挡贴图 (POM) + 高度场软自阴影 + 3D 户外重度风化污渍
// ==========================================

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

fn eval_paving_undulation(pos: vec3<f32>) -> f32 {
    let broad = smooth_fbm3(pos * 1.8 + vec3<f32>(3.4, 9.1, 5.7)) - 0.47;
    let mid   = smooth_noise3(pos * 4.0 + vec3<f32>(14.2, 2.8, 11.6)) - 0.5;
    return broad * 0.75 + mid * 0.25;
}

struct SampledPaver {
    albedo: vec3<f32>,
    roughness: f32,
    slope_obj: vec3<f32>,
    joint_mask: f32,
    botany_mask: f32,
    tip_val: f32,
    wear_trap: f32,
    baked_ao: f32,
    height: f32,
    pom_shadow: f32,
};

struct FaceSample {
    ar: vec4<f32>,
    slope: vec2<f32>,
    tip_val: f32,
    height: f32,
    joint_mask: f32,
    botany_mask: f32,
    wear_trap: f32,
    baked_ao: f32,
    pom_shadow: f32,
};

// 单面视差遮挡贴图 (POM)：20 步线性搜索 + 5 步二分精炼，全 textureSampleGrad 满足严格 WGSL 控制流
fn pom_trace_face(p: vec2<f32>, dx: vec2<f32>, dy: vec2<f32>, ray_uv: vec2<f32>, enabled: bool) -> vec3<f32> {
    let h0 = textureSampleGrad(paver_normal_tex, paver_sampler, p, dx, dy).a;
    if (!enabled || h0 >= 0.995) {
        return vec3<f32>(p.x, p.y, h0);
    }

    const STEPS: i32 = 20;
    let inv_steps = 1.0 / f32(STEPS);
    var t_prev: f32 = 0.0;
    var t_curr: f32 = 0.0;
    var hit = false;

    for (var i: i32 = 1; i <= STEPS; i++) {
        t_curr = f32(i) * inv_steps;
        let ray_h = 1.0 - t_curr;
        let h_s = textureSampleGrad(paver_normal_tex, paver_sampler, p + ray_uv * t_curr, dx, dy).a;
        if (h_s >= ray_h) {
            hit = true;
            break;
        }
        t_prev = t_curr;
    }

    if (!hit) {
        let p_end = p + ray_uv;
        let h_end = textureSampleGrad(paver_normal_tex, paver_sampler, p_end, dx, dy).a;
        return vec3<f32>(p_end.x, p_end.y, h_end);
    }

    // 5 步二分精炼，消除所有陡壁分层台阶
    var lo = t_prev;
    var hi = t_curr;
    for (var j: i32 = 0; j < 5; j++) {
        let mid = 0.5 * (lo + hi);
        let h_s = textureSampleGrad(paver_normal_tex, paver_sampler, p + ray_uv * mid, dx, dy).a;
        if (h_s >= 1.0 - mid) {
            hi = mid;
        } else {
            lo = mid;
        }
    }

    let t_hit = 0.5 * (lo + hi);
    let p_hit = p + ray_uv * t_hit;
    return vec3<f32>(p_hit.x, p_hit.y, clamp(1.0 - t_hit, 0.0, 1.0));
}

// 基于 POM 命中点的高度场定向软自阴影（仅驱动 light_visibility，不影响 albedo/normal）
fn eval_pom_shadow_face(
    p_hit: vec2<f32>,
    h_hit: f32,
    dx: vec2<f32>,
    dy: vec2<f32>,
    light_ray_uv: vec2<f32>,
    enabled: bool
) -> f32 {
    if (!enabled || h_hit >= 0.96) {
        return 0.0;
    }
    let remain = max(1.0 - h_hit, 0.02);
    var occ: f32 = 0.0;
    for (var i: i32 = 1; i <= 7; i++) {
        let s = f32(i) * (1.0 / 7.0);
        let dh = remain * s;
        let h_ray = h_hit + dh;
        let h_s = textureSampleGrad(paver_normal_tex, paver_sampler, p_hit + light_ray_uv * dh, dx, dy).a;
        if (h_s > h_ray) {
            occ = max(occ, (h_s - h_ray) / max(dh * 0.72, 0.07));
        }
    }
    return clamp(occ * 1.15, 0.0, 1.0);
}

fn sample_paver_face(
    p: vec2<f32>,
    dx: vec2<f32>,
    dy: vec2<f32>,
    ray_uv: vec2<f32>,
    light_ray_uv: vec2<f32>,
    pom_active: bool,
    shadow_active: bool
) -> FaceSample {
    let traced = pom_trace_face(p, dx, dy, ray_uv, pom_active);
    let p_hit = traced.xy;
    let h_hit = traced.z;

    let ar  = textureSampleGrad(paver_tex, paver_sampler, p_hit, dx, dy);
    let nh  = textureSampleGrad(paver_normal_tex, paver_sampler, p_hit, dx, dy);
    let aux = textureSampleGrad(paver_aux_tex, paver_sampler, p_hit, dx, dy);
    let slope = (nh.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;
    let shadow = eval_pom_shadow_face(p_hit, h_hit, dx, dy, light_ray_uv, shadow_active);
    return FaceSample(ar, slope, nh.b, h_hit, aux.r, aux.g, aux.b, aux.a, shadow);
}

fn empty_face_sample() -> FaceSample {
    return FaceSample(vec4<f32>(0.0), vec2<f32>(0.0), 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0);
}

// 物体空间三平面 POM + 自阴影采样（按主轴跳过权重 < 0.005 的非激活面以节省 2/3 采样开销）
fn sample_paver_3d(
    p: vec3<f32>,
    ng: vec3<f32>,
    dx: vec3<f32>,
    dy: vec3<f32>,
    pom_ray_3d: vec3<f32>,
    light_ray_3d: vec3<f32>,
    pom_active: bool,
    shadow_active: bool
) -> SampledPaver {
    let an = abs(ng);
    let m_axis = max(an.x, max(an.y, an.z));
    let w_raw = pow(an / max(m_axis, 1e-6), vec3<f32>(30.0));
    let w = w_raw / (w_raw.x + w_raw.y + w_raw.z);

    var sx = empty_face_sample();
    var sy = empty_face_sample();
    var sz = empty_face_sample();

    if (w.x > 0.004) {
        sx = sample_paver_face(p.zy, dx.zy, dy.zy, pom_ray_3d.zy, light_ray_3d.zy, pom_active, shadow_active);
    }
    if (w.y > 0.004) {
        sy = sample_paver_face(p.xz, dx.xz, dy.xz, pom_ray_3d.xz, light_ray_3d.xz, pom_active, shadow_active);
    }
    if (w.z > 0.004) {
        sz = sample_paver_face(p.xy, dx.xy, dy.xy, pom_ray_3d.xy, light_ray_3d.xy, pom_active, shadow_active);
    }

    let ar = sx.ar * w.x + sy.ar * w.y + sz.ar * w.z;
    let slope_obj = plane_vector(sx.slope, sy.slope, sz.slope, w);

    let joint_mask  = dot(vec3<f32>(sx.joint_mask, sy.joint_mask, sz.joint_mask), w);
    let botany_mask = dot(vec3<f32>(sx.botany_mask, sy.botany_mask, sz.botany_mask), w);
    let tip_val     = dot(vec3<f32>(sx.tip_val, sy.tip_val, sz.tip_val), w);
    let wear_trap   = dot(vec3<f32>(sx.wear_trap, sy.wear_trap, sz.wear_trap), w);
    let baked_ao    = dot(vec3<f32>(sx.baked_ao, sy.baked_ao, sz.baked_ao), w);
    let height      = dot(vec3<f32>(sx.height, sy.height, sz.height), w);
    let pom_shadow  = dot(vec3<f32>(sx.pom_shadow, sy.pom_shadow, sz.pom_shadow), w);

    let albedo_lin = srgb_to_linear(clamp(ar.rgb, vec3<f32>(0.0), vec3<f32>(1.0)));
    return SampledPaver(albedo_lin, ar.a, slope_obj, joint_mask, botany_mask, tip_val, wear_trap, baked_ao, height, pom_shadow);
}

// 非周期 3D 石砖表面微刮擦与鞋底/拖曳白痕（全整数哈希，零跨后端差异）
fn eval_stone_scuff_face(uv: vec2<f32>, cells: f32, prob: f32, seed: u32, px_cell: f32) -> f32 {
    let p = uv * cells;
    let fl = floor(p);
    let f = (p - fl) - 0.5;
    let ci = vec2<i32>(fl);
    let r = hash21_int(ci, seed);
    if (r < 1.0 - prob) { return 0.0; }

    let r2 = hash22_int(ci, seed + 17u);
    let r3 = hash22_int(ci, seed + 53u);
    let ang = r2.x * 6.2831853;
    let ca = cos(ang);
    let sa = sin(ang);
    let local = vec2<f32>(f.x * ca - f.y * sa, f.x * sa + f.y * ca);

    let half_len = mix(0.20, 0.45, r2.y);
    let curve = local.x * local.x * (r3.x - 0.5) * 0.42;
    let off = (r3.x - 0.5) * 0.28;
    let d_along = abs(local.x) / half_len;
    if (d_along >= 1.0) { return 0.0; }
    let d_perp = abs(local.y - off - curve);

    let w_base = mix(0.014, 0.032, r3.y);
    let w_eff = max(w_base, px_cell * 0.72);
    let aa_gain = clamp(w_base / w_eff, 0.0, 1.0) * (1.0 - smoothstep(0.06, 0.18, px_cell));
    if (aa_gain < 0.004) { return 0.0; }

    let fade = 1.0 - smoothstep(0.40, 1.0, d_along);
    let line = exp(-(d_perp * d_perp) / max(w_eff * w_eff, 1e-6)) * fade;
    return line * aa_gain * (0.45 + 0.55 * hash21_int(ci, seed + 97u));
}

// -------------------------------------------------------------------------
// 搭在石砖顶平面（h≈0.91）的非周期干枯杂草茎与缝口枯草簇
// 与凹缝 POM 解耦：枯草跨过砖缝时保持刚性平搭、绝不折进沟壁，并向下投射接触影/悬空影
// -------------------------------------------------------------------------
struct FallenGrassHit {
    mask: f32,
    shade: f32,
    slope: vec2<f32>,
    ao_halo: f32,
};

fn empty_grass_hit() -> FallenGrassHit {
    return FallenGrassHit(0.0, 0.5, vec2<f32>(0.0), 0.0);
}

fn eval_dry_stalk_layer(uv: vec2<f32>, cells: f32, prob: f32, seed: u32, px_cell: f32) -> FallenGrassHit {
    var best = empty_grass_hit();
    let fade_dist = 1.0 - smoothstep(0.06, 0.18, px_cell);
    if (fade_dist < 0.004) { return best; }

    let p = uv * cells;
    let fl = floor(p);
    let f = p - fl;
    let base_i = vec2<i32>(fl);

    for (var oy: i32 = -1; oy <= 1; oy++) {
        for (var ox: i32 = -1; ox <= 1; ox++) {
            let cell = base_i + vec2<i32>(ox, oy);
            let rnd = hash21_int(cell, seed);
            if (rnd > prob) { continue; }

            let j = hash22_int(cell, seed + 13u);
            let center = vec2<f32>(f32(ox), f32(oy)) + 0.16 + j * 0.68;
            let d = f - center;
            if (dot(d, d) > 0.38) { continue; }

            let r2 = hash22_int(cell, seed + 29u);
            let r3 = hash22_int(cell, seed + 71u);
            let r4 = hash22_int(cell, seed + 109u);
            let ang = r2.x * 6.2831853;
            let ca = cos(ang);
            let sa = sin(ang);
            let local = vec2<f32>(d.x * ca - d.y * sa, d.x * sa + d.y * ca);

            let half_len = mix(0.14, 0.32, r2.y);
            let d_along = abs(local.x) / half_len;
            if (d_along >= 1.08) { continue; }

            // 自然微弯与轻度 S 型折曲（非笔直牙签），两端自然折断而非尖针
            let s_norm = local.x / half_len;
            let bend = (s_norm * s_norm * (r3.x - 0.5) * 0.055
                      + s_norm * s_norm * s_norm * (r4.y - 0.5) * 0.042
                      + sin(s_norm * 4.5 + r4.x * 6.283) * 0.008) * half_len * 3.0;
            let y_off = local.y - bend;
            let w_base = mix(0.0068, 0.0128, r3.y) * (1.0 - 0.18 * d_along + 0.10 * sin(s_norm * 9.0 + r4.y * 6.283));
            let w_eff = max(w_base, px_cell * 0.65);
            let aa_gain = clamp(w_base / w_eff, 0.0, 1.0) * fade_dist;

            let in_l = 1.0 - smoothstep(0.92, 1.02, d_along);
            let in_w = 1.0 - smoothstep(w_eff * 0.32, w_eff, abs(y_off));
            let m = in_w * in_l * aa_gain;

            let halo = (1.0 - smoothstep(w_eff * 0.75, w_eff * 2.4, abs(y_off)))
                     * (1.0 - smoothstep(0.84, 1.06, d_along)) * aa_gain * 0.34;
            best.ao_halo = max(best.ao_halo, halo);

            if (m > best.mask) {
                let cross_n = clamp(y_off / max(w_eff, 1e-4), -1.0, 1.0);
                let cyl = sqrt(max(1.0 - cross_n * cross_n, 0.0));
                let node_var = 0.82 + 0.18 * sin(s_norm * 14.0 + r4.y * 6.283);
                best.mask = m;
                best.shade = clamp((0.28 + 0.68 * r4.x) * (0.68 + 0.32 * cyl) * node_var, 0.0, 1.0);
                best.slope = vec2<f32>(sa, ca) * (cross_n * 0.45);
            }
        }
    }
    return best;
}

// 缝口/T 字交角处生出的细小枯草簇（根心定位于砖缝，错落卷曲的枯草丝平搭在邻近石砖顶面，杜绝米字星形）
fn eval_dry_tuft_layer(
    uv: vec2<f32>,
    dx: vec2<f32>,
    dy: vec2<f32>,
    cells: f32,
    prob: f32,
    seed: u32,
    px_cell: f32
) -> FallenGrassHit {
    var best = empty_grass_hit();
    let fade_dist = 1.0 - smoothstep(0.06, 0.18, px_cell);
    if (fade_dist < 0.004) { return best; }

    let p = uv * cells;
    let fl = floor(p);
    let f = p - fl;
    let base_i = vec2<i32>(fl);

    for (var oy: i32 = -1; oy <= 1; oy++) {
        for (var ox: i32 = -1; ox <= 1; ox++) {
            let cell = base_i + vec2<i32>(ox, oy);
            let rnd = hash21_int(cell, seed);
            if (rnd > prob) { continue; }

            let j = hash22_int(cell, seed + 19u);
            let center_cell = vec2<f32>(f32(ox), f32(oy)) + 0.18 + j * 0.64;
            let d = f - center_cell;
            if (dot(d, d) > 0.048) { continue; }

            // 仅在根心落于砖缝或砖唇低位（h < 0.72）时生成缝口枯草簇
            let root_uv = (fl + center_cell) / cells;
            let h_root = textureSampleGrad(paver_normal_tex, paver_sampler, root_uv, dx, dy).a;
            if (h_root > 0.72) { continue; }

            let tuft_halo = (1.0 - smoothstep(0.015, 0.105, length(d))) * fade_dist * 0.36;
            best.ao_halo = max(best.ao_halo, tuft_halo);

            // 8 根错落起根、长短不一、自然弯卷的紧凑细枯草丝（还原实拍缝口小枯草团）
            for (var b: i32 = 0; b < 8; b++) {
                let rb1 = hash22_int(cell, seed + 41u + u32(b) * 29u);
                let rb2 = hash22_int(cell, seed + 173u + u32(b) * 37u);
                let rb3 = hash22_int(cell, seed + 257u + u32(b) * 43u);

                let root_off = (rb3 - 0.5) * 0.055;
                let db = d - root_off;
                let ang = rb1.x * 6.2831853;
                let ca = cos(ang);
                let sa = sin(ang);
                let local = vec2<f32>(db.x * ca - db.y * sa, db.x * sa + db.y * ca);

                let blade_len = mix(0.048, 0.135, pow(rb1.y, 1.25));
                if (local.x < -0.014 || local.x > blade_len * 1.06) { continue; }

                let t = clamp(local.x / blade_len, 0.0, 1.0);
                let bend = (t * t * (rb2.x - 0.5) * 0.095 + sin(t * 5.2 + rb3.x * 6.283) * 0.008);
                let y_off = local.y - bend;
                let w_base = mix(0.0062, 0.0115, rb2.y) * (1.0 - 0.42 * t);
                let w_eff = max(w_base, px_cell * 0.65);
                let aa_gain = clamp(w_base / w_eff, 0.0, 1.0) * fade_dist;

                let in_l = smoothstep(-0.010, 0.012, local.x) * (1.0 - smoothstep(0.86, 1.02, t));
                let in_w = 1.0 - smoothstep(w_eff * 0.32, w_eff, abs(y_off));
                let m = in_w * in_l * aa_gain;

                if (m > best.mask) {
                    let cross_n = clamp(y_off / max(w_eff, 1e-4), -1.0, 1.0);
                    let cyl = sqrt(max(1.0 - cross_n * cross_n, 0.0));
                    best.mask = m;
                    best.shade = clamp(mix(0.22, 0.84, t * 0.50 + rb2.y * 0.50) * (0.70 + 0.30 * cyl), 0.0, 1.0);
                    best.slope = vec2<f32>(sa, ca) * (cross_n * 0.42);
                }
            }
        }
    }
    return best;
}

fn eval_fallen_grass_face(
    uv: vec2<f32>,
    dx: vec2<f32>,
    dy: vec2<f32>,
    px_uv: f32,
    seed_off: u32
) -> FallenGrassHit {
    let s1 = eval_dry_stalk_layer(uv, 8.5,  0.14, 4101u + seed_off, px_uv * 8.5);
    let s2 = eval_dry_stalk_layer(uv, 15.0, 0.11, 4211u + seed_off, px_uv * 15.0);
    let tf = eval_dry_tuft_layer(uv, dx, dy, 8.0, 0.55, 4337u + seed_off, px_uv * 8.0);

    var out = s1;
    if (s2.mask > out.mask) {
        out.mask = s2.mask;
        out.shade = s2.shade;
        out.slope = s2.slope;
    }
    if (tf.mask > out.mask) {
        out.mask = tf.mask;
        out.shade = tf.shade;
        out.slope = tf.slope;
    }
    out.ao_halo = max(s1.ao_halo, max(s2.ao_halo, tf.ao_halo));
    return out;
}

const MATERIAL_MODEL = MODEL_MATTE;

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let Ng = input.normal;
    let V = input.view;
    let L = input.light;
    let uv = material_coords(input, params, REPEAT_M);
    let wear = material_coords(input, params, WEAR_DOMAIN_M);
    let px_size = wear.footprint;

    // ------------------------------------------------------------------
    // 0. 物体空间三平面视差遮挡贴图 (POM) 与高度场软自阴影射线构建
    // ------------------------------------------------------------------
    let NdotV = max(dot(Ng, V), 0.0);
    let NdotL = max(dot(Ng, L), 0.0);
    let V_tan = V - Ng * dot(Ng, V);
    let L_tan = L - Ng * dot(Ng, L);

    let view_aa = smoothstep(0.08, 0.26, NdotV);
    let an_p = abs(Ng);
    let mp_axis = max(an_p.x, max(an_p.y, an_p.z));
    let wp_raw = pow(an_p / max(mp_axis, 1e-6), vec3<f32>(30.0));
    let wp_dom = max(wp_raw.x, max(wp_raw.y, wp_raw.z)) / (wp_raw.x + wp_raw.y + wp_raw.z);
    let tri_coherence = smoothstep(0.56, 0.90, wp_dom);

    let pom_view_fade = smoothstep(0.08, 0.34, NdotV);
    let pom_dist_fade = 1.0 - smoothstep(0.0045, 0.017, uv.footprint);
    let pom_strength = pom_view_fade * pom_dist_fade * tri_coherence;
    let v_denom = max(NdotV, 0.36);

    // 沿 -V_tan 切向投影推进：在全部 6 个三平面朝向与任意四元数旋转下符号严格一致
    let pom_ray_3d = -V_tan * ((POM_DEPTH_UV * pom_strength) / v_denom);
    let shadow_fade = smoothstep(0.05, 0.22, NdotL) * pom_dist_fade * tri_coherence;
    let light_ray_3d = L_tan * ((POM_DEPTH_UV * shadow_fade) / max(NdotL, 0.28));

    let mat = sample_paver_3d(
        uv.p,
        Ng,
        uv.dx * 0.72,
        uv.dy * 0.72,
        pom_ray_3d,
        light_ray_3d,
        pom_strength > 0.004,
        shadow_fade > 0.004
    );

    // 将非周期 3D 脏污/青苔采样坐标与 POM 凹陷深度联动，消除旋转时污渍“漂浮”感
    let depth_norm = clamp(1.0 - mat.height, 0.0, 1.0);
    let P = wear.p - V_tan * ((POM_DEPTH_M * depth_norm * pom_strength) / (v_denom * WEAR_DOMAIN_M));
    let uv_p_pom = uv.p + pom_ray_3d * depth_norm;

    let Tu = surface_tangent(Ng, vec3<f32>(1.0, 0.0, 0.0));
    let Tv = normalize(cross(Ng, Tu));
    let brick_mask = 1.0 - mat.joint_mask;

    // ------------------------------------------------------------------
    // A. 非周期 3D 地基沉降微起伏 + 近景粗细干砂粒质感
    // ------------------------------------------------------------------
    let e_m = 0.012;
    let u0 = eval_paving_undulation(P);
    let ux = eval_paving_undulation(P + Tu * e_m);
    let uy = eval_paving_undulation(P + Tv * e_m);
    let macro_dn = (Tu * ((u0 - ux) / e_m) + Tv * ((u0 - uy) / e_m)) * (0.036 * MACRO_UNEVEN_AMP * view_aa);

    let w_grit1 = (1.0 - smoothstep(0.14, 0.42, px_size * 220.0)) * view_aa;
    let w_grit2 = (1.0 - smoothstep(0.12, 0.38, px_size * 420.0)) * view_aa;
    let g_3d1 = (smooth_noise3(P * 220.0 + vec3<f32>(5.3, 12.7, 8.1)) - 0.5) * w_grit1;
    let g_3d2 = (smooth_noise3(P * 420.0 + vec3<f32>(19.1, 4.4, 27.3)) - 0.5) * w_grit2;
    let mineral_3d = (g_3d1 * 0.55 + g_3d2 * 0.45) * MINERAL_GRAIN_AMP;

    // ------------------------------------------------------------------
    // B. 全 C2 整数哈希 3D 跨砖重度烟尘脏污、油渍潮斑、泥水晕染与磨损白痕
    // ------------------------------------------------------------------
    let d_warp = vec3<f32>(
        smooth_fbm3(P * 1.45 + vec3<f32>(4.1, 11.3, 2.7)) - 0.47,
        smooth_fbm3(P * 1.45 + vec3<f32>(17.9, 3.2, 8.4)) - 0.47,
        smooth_fbm3(P * 1.45 + vec3<f32>(7.6, 5.8, 15.1)) - 0.47
    ) * 0.48;
    let Q = P + d_warp;

    let grime_lo = smooth_fbm3(Q * 1.65 + vec3<f32>(13.2, 6.4, 19.7));
    let grime_md = smooth_fbm3(Q * 4.60 + vec3<f32>(29.1, 14.3, 3.8));
    let grime_hi = smooth_fbm3(Q * 14.0 + vec3<f32>(61.4, 8.2, 43.1));
    let grime_raw = grime_lo * 0.50 + grime_md * 0.32 + grime_hi * 0.18;
    // 用细颗粒噪声打碎宏区污渍边缘，杜绝“软喷枪云斑”感
    let grime_grain = clamp(0.68 + grime_hi * 0.55 + mineral_3d * 0.45, 0.38, 1.15);

    let grime_mask = clamp(smoothstep(0.35, 0.68, grime_raw + mat.wear_trap * 0.14) * GRIME_AMOUNT, 0.0, 1.0);
    let stain_field = smooth_fbm3(Q * 2.5 + vec3<f32>(41.5, 9.7, 22.1)) * 0.70 + grime_hi * 0.30;
    let stain_core = clamp(smoothstep(0.46, 0.74, stain_field) * GRIME_AMOUNT, 0.0, 1.0);
    let stain_edge_ring = exp(-pow((stain_field - 0.47) * 14.0, 2.0)) * 0.38 * GRIME_AMOUNT;
    let ash_wash = clamp(smoothstep(0.48, 0.76, smooth_fbm3(Q * 5.2 + vec3<f32>(71.2, 19.4, 33.8))) * GRIME_AMOUNT, 0.0, 1.0);
    let soot_speck = smoothstep(0.69, 0.85, smooth_fbm3(Q * 16.5 + vec3<f32>(24.7, 51.3, 18.9)));

    let dust_lo = smooth_fbm3(Q * 2.05 + vec3<f32>(53.4, 21.8, 7.2));
    let dust_hi = smooth_fbm3(Q * 9.50 + vec3<f32>(11.7, 37.9, 15.4));
    let dry_zone = 1.0 - smoothstep(0.38, 0.72, grime_lo);
    let hollow_trap = clamp((1.0 - mat.baked_ao) * 2.2 + mat.wear_trap * 0.40, 0.0, 1.0);
    let dust_mask = clamp(
        smoothstep(0.40, 0.78, dust_lo * 0.48 + dust_hi * 0.52)
        * (0.40 + 0.60 * dry_zone)
        * (0.65 + 0.42 * hollow_trap)
        * DUST_AMOUNT,
        0.0,
        1.0
    );
    let traffic_wear = smoothstep(0.34, 0.72, smooth_fbm3(P * 1.35 + vec3<f32>(8.7, 27.3, 14.1))) * DUST_AMOUNT;

    let an_s = abs(Ng);
    let ms_axis = max(an_s.x, max(an_s.y, an_s.z));
    let ws_raw = pow(an_s / max(ms_axis, 1e-6), vec3<f32>(12.0));
    let ws = ws_raw / (ws_raw.x + ws_raw.y + ws_raw.z);
    let px_uv = uv.footprint;
    var scuff_acc: f32 = 0.0;
    if (ws.x > 0.01) {
        scuff_acc += eval_stone_scuff_face(uv_p_pom.zy, 14.0, 0.26, 3001u, px_uv * 14.0) * ws.x;
        scuff_acc += eval_stone_scuff_face(uv_p_pom.zy, 28.0, 0.22, 3119u, px_uv * 28.0) * ws.x * 0.65;
    }
    if (ws.y > 0.01) {
        scuff_acc += eval_stone_scuff_face(uv_p_pom.xz, 14.0, 0.26, 3049u, px_uv * 14.0) * ws.y;
        scuff_acc += eval_stone_scuff_face(uv_p_pom.xz, 28.0, 0.22, 3163u, px_uv * 28.0) * ws.y * 0.65;
    }
    if (ws.z > 0.01) {
        scuff_acc += eval_stone_scuff_face(uv_p_pom.xy, 14.0, 0.26, 3089u, px_uv * 14.0) * ws.z;
        scuff_acc += eval_stone_scuff_face(uv_p_pom.xy, 28.0, 0.22, 3191u, px_uv * 28.0) * ws.z * 0.65;
    }
    let scuff_m = clamp(scuff_acc, 0.0, 1.0) * brick_mask * view_aa * 0.42;

    // ------------------------------------------------------------------
    // C. 全 C2 平滑 3D 生态湿度宏区 × 2048px 凹缝深橄榄苔藓绒垫与微芽
    // ------------------------------------------------------------------
    let eco_macro  = smooth_fbm3(Q * 2.0 + vec3<f32>(63.1, 17.4, 29.8));
    let eco_patch  = smooth_fbm3(Q * 4.8 + vec3<f32>(12.9, 44.2, 8.7));
    let eco_warmth = smooth_fbm3(Q * 3.5 + vec3<f32>(37.5, 81.2, 19.4));

    let eco_raw = eco_macro * 0.56 + eco_patch * 0.44;
    let eco_moisture = smoothstep(0.32, 0.58, eco_raw);
    let plant_active = clamp(mat.botany_mask * smoothstep(0.05, 0.38, eco_moisture) * MOSS_AMOUNT, 0.0, 1.0);

    let is_rosette = smoothstep(0.76, 0.84, mat.tip_val) * smoothstep(0.10, 0.35, plant_active);
    let moss_tip_t = clamp(mat.tip_val / 0.72, 0.0, 1.0);

    // ------------------------------------------------------------------
    // D. 合成写实物理反照率、哑光粗糙度、深度 AO、法线与高度场自阴影
    // ------------------------------------------------------------------
    var albedo = mat.albedo;
    albedo *= 1.0 + mineral_3d * 0.19 * brick_mask;

    // 1) 跨砖户外颗粒感烟尘污垢、油渍潮暗斑、水痕边界与深灰风化湿痕（纯中性冷灰，无土黄泥痕）
    let grime_col = srgb_to_linear(GRIME_STAIN_SRGB);
    albedo = mix(albedo, grime_col * (0.76 + 0.28 * grime_md), clamp(grime_mask * 0.52 * grime_grain, 0.0, 0.62) * brick_mask);
    albedo *= 1.0 - clamp((stain_core * 0.34 + stain_edge_ring * 0.20) * grime_grain, 0.0, 0.44) * brick_mask;
    albedo = mix(albedo, grime_col * 0.72, soot_speck * 0.36 * brick_mask);
    let ash_col = srgb_to_linear(WEATHER_DARK_SRGB);
    albedo = mix(albedo, ash_col, ash_wash * 0.26 * grime_grain * brick_mask);
    albedo *= mix(1.04, 0.76, eco_moisture * mat.joint_mask);

    // 2) 细腻干灰薄雾、踩踏磨旧与鞋底/拖曳淡白擦痕（去除大块喷枪白斑）
    let dust_col = srgb_to_linear(DUST_HAZE_SRGB);
    albedo = mix(albedo, dust_col, dust_mask * 0.20 * grime_grain * brick_mask);
    albedo = mix(albedo, dust_col * 0.78, dust_mask * 0.14 * mat.joint_mask * (1.0 - eco_moisture));
    albedo *= 1.0 + traffic_wear * 0.09 * brick_mask * (1.0 - grime_mask * 0.55);
    albedo = mix(albedo, srgb_to_linear(vec3<f32>(0.65, 0.645, 0.63)), scuff_m * 0.44);

    // 3) 叠加沉槽深橄榄苔藓绒垫与微芽（暗润低调，清晰可见于凹缝与 T 字交角）
    let stem_lin     = srgb_to_linear(MOSS_STEM_SRGB);
    let frond_lin    = srgb_to_linear(MOSS_FROND_SRGB);
    let tip_lin      = srgb_to_linear(MOSS_TIP_SRGB);
    let rosette_lin  = srgb_to_linear(ROSETTE_LEAF_SRGB);
    let dry_moss_lin = srgb_to_linear(vec3<f32>(0.225, 0.218, 0.142));

    var moss_col = mix(stem_lin, frond_lin, smoothstep(0.10, 0.52, moss_tip_t));
    moss_col = mix(moss_col, tip_lin, smoothstep(0.46, 0.92, moss_tip_t));
    moss_col *= vec3<f32>(0.93 + 0.14 * eco_warmth, 0.95 + 0.10 * eco_warmth, 0.90 + 0.16 * (1.0 - eco_warmth));
    moss_col = mix(dry_moss_lin, moss_col, smoothstep(0.14, 0.54, eco_moisture));

    let ros_shade = mix(0.78, 1.14, clamp((mat.tip_val - 0.80) * 5.0, 0.0, 1.0));
    let plant_col = mix(moss_col, rosette_lin * ros_shade, is_rosette);

    let plant_blend = clamp(plant_active * (0.90 + 0.08 * is_rosette), 0.0, 0.96);
    albedo = mix(albedo, plant_col, plant_blend);

    // 4) 独立顶平面（h≈0.91）干枯杂草茎与缝口枯草簇：平搭石面并架空跨缝，不折进砖沟
    let uv_top = uv.p + pom_ray_3d * 0.09;
    let blade_gap_m = max(0.92 - mat.height, 0.10) * POM_DEPTH_M;
    let uv_grass_sh = uv_p_pom + L_tan * ((blade_gap_m / REPEAT_M) / max(NdotL, 0.32));

    let wg_raw = pow(an_p / max(mp_axis, 1e-6), vec3<f32>(30.0));
    let wg = wg_raw / (wg_raw.x + wg_raw.y + wg_raw.z);
    let grass_gate = view_aa * tri_coherence;

    var gx = empty_grass_hit();
    var gy = empty_grass_hit();
    var gz = empty_grass_hit();
    var g_sh: f32 = 0.0;
    if (grass_gate > 0.01) {
        if (wg.x > 0.01) {
            gx = eval_fallen_grass_face(uv_top.zy, uv.dx.zy, uv.dy.zy, px_uv, 0u);
            if (shadow_fade > 0.01) {
                g_sh += eval_fallen_grass_face(uv_grass_sh.zy, uv.dx.zy, uv.dy.zy, px_uv, 0u).mask * wg.x;
            }
        }
        if (wg.y > 0.01) {
            gy = eval_fallen_grass_face(uv_top.xz, uv.dx.xz, uv.dy.xz, px_uv, 313u);
            if (shadow_fade > 0.01) {
                g_sh += eval_fallen_grass_face(uv_grass_sh.xz, uv.dx.xz, uv.dy.xz, px_uv, 313u).mask * wg.y;
            }
        }
        if (wg.z > 0.01) {
            gz = eval_fallen_grass_face(uv_top.xy, uv.dx.xy, uv.dy.xy, px_uv, 647u);
            if (shadow_fade > 0.01) {
                g_sh += eval_fallen_grass_face(uv_grass_sh.xy, uv.dx.xy, uv.dy.xy, px_uv, 647u).mask * wg.z;
            }
        }
    }

    let grass_mask = clamp(dot(vec3<f32>(gx.mask, gy.mask, gz.mask), wg) * grass_gate, 0.0, 1.0);
    let grass_shade = dot(vec3<f32>(gx.shade, gy.shade, gz.shade), wg);
    let grass_halo = clamp(dot(vec3<f32>(gx.ao_halo, gy.ao_halo, gz.ao_halo), wg) * grass_gate, 0.0, 1.0);
    let grass_slope_obj = vec3<f32>(0.0, gx.slope.y, gx.slope.x) * wg.x
                        + vec3<f32>(gy.slope.x, 0.0, gy.slope.y) * wg.y
                        + vec3<f32>(gz.slope.x, gz.slope.y, 0.0) * wg.z;

    let straw_col = mix(srgb_to_linear(STRAW_DARK_SRGB), srgb_to_linear(STRAW_LIGHT_SRGB), grass_shade);
    albedo = mix(albedo, straw_col, grass_mask);

    // 粗糙度：真石砖高度哑光干爽，污垢/浮灰更哑，枯草纤维呈干涩哑光
    var rough = mat.roughness;
    rough += (dust_mask * 0.060 + grime_mask * 0.035 - traffic_wear * 0.045 * (1.0 - dust_mask)) * brick_mask;
    rough += abs(mineral_3d) * 0.045 * brick_mask;
    rough = mix(rough, 0.962, plant_blend * (1.0 - is_rosette * 0.18));
    rough = mix(rough, 0.84, grass_mask);
    rough = clamp(rough, 0.70, 0.985);

    // 合成物体空间法线（硬朗倒角侧壁 + 细砂微法线 + 极缓地基沉降；枯草处切换为顶面圆柱茎法线）
    let grit_dn = (Tu * (g_3d1 * 0.044 + g_3d2 * 0.034) + Tv * ((g_3d2 - g_3d1) * 0.036)) * MINERAL_GRAIN_AMP * brick_mask;
    let baked_dn = mat.slope_obj - Ng * dot(Ng, mat.slope_obj);
    let stone_N = normalize(Ng + baked_dn + macro_dn + grit_dn);
    let grass_dn = grass_slope_obj - Ng * dot(Ng, grass_slope_obj);
    let grass_N = normalize(Ng + grass_dn);
    let N = normalize(mix(stone_N, grass_N, grass_mask));

    // 结合物理高度场凹陷深度的柔和环境光遮蔽 + 高度场软自阴影 + 枯草贴地/架空投影
    let depth_ao = mix(1.0, 0.80, smoothstep(0.22, 0.85, depth_norm));
    let stone_ao = clamp(mat.baked_ao * depth_ao * (1.0 - stain_core * 0.07 * brick_mask) + plant_active * 0.06, 0.52, 1.0);
    let grass_ao = mix(stone_ao, 0.86, 0.62);
    let ao = mix(stone_ao * (1.0 - grass_halo * 0.28), grass_ao, grass_mask);
    let spec_mask = mix(
        clamp((1.0 - mat.joint_mask) * (1.0 - plant_active * 0.94) * (1.0 - dust_mask * 0.42) * (1.0 - grime_mask * 0.22) * 0.56, 0.02, 0.60),
        0.16,
        grass_mask
    );

    let grass_cast_shadow = clamp(g_sh * shadow_fade * (1.0 - grass_mask), 0.0, 1.0);
    let combined_vis = mix(
        (1.0 - 0.54 * mat.pom_shadow) * (1.0 - 0.45 * grass_cast_shadow),
        0.94,
        grass_mask
    );

    var surface = material_surface(params, Ng, albedo, rough, N, Tu);
    surface.ao = ao;
    surface.specular_ao = clamp(ao * (1.0 - dust_mask * 0.25 * brick_mask), 0.44, 1.0);
    surface.specular_mask = spec_mask;
    surface.light_visibility = combined_vis;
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
