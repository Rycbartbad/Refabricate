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
// shaders/materials/metal/hammered_black_paint.wgsl
// 廉价银灰防锈漆（油漆厚涂流动结坨 + 偶发小圆漆粒与气泡小凸起 + 无金属光泽纯电介质哑漆）
//
// 物理制作工艺与表面肌理层级：
//   1. flowed_curds    : 廉价黏稠银灰防锈漆厚涂后流动、流挂、收缩形成的连续起伏厚漆坨底
//                        （正交旋转平滑 Billow 凸起浪块，赋予漆膜自然的黏稠厚重不规则轮廓）
//   2. coalesced_lumps : 多尺度顺流拉扯并因表面张力黏连融合的凸起漆坨与坨块群
//                        （无奇点平滑流向 + 非折叠域扭曲 + C2 紧支集 Metaball 表面张力融连，
//                         形成顺流聚簇、融连疙瘩坨块与流挂坨粒，绝非规则锤纹凹坑）
//   3. beads_bubbles   : 源自粗糙廉价施工工艺的偶发次级微凸起（骑跨于流动坨块与漆膜之上）：
//                        - 偶发油漆小圆粒（未过滤漆渣/飞溅凝结的小圆珠，饱满小圆顶）
//                        - 偶发气泡小凸起（粗糙刷涂裹入空气形成的饱满绷紧小气泡鼓包，
//                          其中少数表皮微塌/微破，呈现带微小凹心针眼的圆形气泡环凸）
//   4. dry_paint_crust : 廉价防锈漆（高比例哑光体质填料）固化后的干哑微糙漆皮微肌理
//   5. macro_coat_warp : 非周期 3D 涂布厚薄不均（厚涂密坨区 vs 较平流平区）与垂坠流挂缓浪
//   6. sparse_3d_defects: 非周期 3D 稀疏独立厚漆坨、零星圆漆粒与小气泡凸起（打破一切周期重复）
//   7. pure_dielectric : 实拍提取的冷调银灰/铁灰纯非金属廉价防锈漆光学模型（零金属光泽层，
//                        以银灰漫反射立体明暗 + 高粗糙度低 F0 纯电介质宽柔掠射还原实拍色阶）
//
// 宿主精度适配（零修改 src/renderer.rs 与 shaders/core/）：
//   - 法线采用 NORMAL_PACK_SCALE = 1.25 打包进 Rgba8Unorm（最大坡度 ±0.800 ≈ ±38.7°），
//     完整保留饱满漆坨、小圆漆粒与绷紧气泡肩坡不裁切；WebGPU 渲染目标 tex_v = 1 - in.uv.y，
//     故烘焙法线 Y 分量取 +∂H/∂in.uv.y = -∂H/∂tex_v，确保全向严格呈真实 3D 凸起极性
//   - Albedo 在 fs_bake 中按 sRGB 编码存储并在 fs_main 解回线性，保护暗部夹缝色阶精度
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
// 可调核心参数（方便按实拍图精细微调）
// ==========================================
const BASE_PAINT_SRGB: vec3<f32> = vec3<f32>(0.150, 0.152, 0.156); // 按支架实拍图提取的深炭灰/偏黑银灰廉价防锈漆基色 (sRGB，纯非金属哑漆)
const BASE_ROUGHNESS: f32        = 0.565;  // 纯非金属廉价防锈漆干哑～微蛋壳粗糙度（无湿亮与金属光泽）
const PAINT_REPEAT_M = 0.150;
const DEFECT_DOMAIN_M = 0.159;
const NORMAL_PACK_SCALE: f32     = 1.25;   // 法线 8-bit 打包缩放（最大坡度 ±0.800 ≈ ±38.7°，完整保留气泡与小圆粒坡度）

const LUMP_RELIEF_AMP: f32       = 1.44;   // 流动结坨凸粒与融连坨块的饱满立体起伏强度
const FLOW_CURD_AMP: f32         = 1.16;   // 黏稠漆膜流动汇集厚漆坨底与连续起伏浪块强度
const BEAD_BUBBLE_AMP: f32       = 1.04;   // 流动坨块之上偶发油漆小圆粒与气泡小凸起强度（粗糙廉价工艺特征）
const DRY_CRUST_AMP: f32         = 1.00;   // 廉价油漆固化干哑微糙漆皮与坨面不规则微肌理强度
const CREVICE_AO_STRENGTH: f32   = 0.44;   // 密集漆坨夹缝自然环境微遮挡（平滑区与掠射顶边保持干净无灰斑）
const MACRO_UNEVEN_AMP: f32      = 0.68;   // 3D 非周期涂布厚薄不均（密坨区 vs 较平流平区）调制强度
const SPARSE_3D_AMP: f32         = 0.62;   // 3D 非周期稀疏圆漆粒与气泡小凸起强度
const WEAR_DUST_AMP: f32         = 0.44;   // 3D 轻薄浮尘发哑斑驳与柔和手蹭哑光差强度

@group(0) @binding(1) var paint_tex: texture_2d<f32>;
@group(0) @binding(2) var paint_sampler: sampler;
@group(0) @binding(3) var paint_normal_tex: texture_2d<f32>;
@group(0) @binding(4) var paint_mask_tex: texture_2d<f32>;

// ==========================================
// 1. 严格无缝正交旋转整数晶格 + 流动融连漆坨 + 偶发圆粒/气泡凸起 MRT 烘焙（2048×2048）
// ==========================================

fn linear_to_srgb(c: vec3<f32>) -> vec3<f32> {
    return pow(clamp(c, vec3<f32>(0.0), vec3<f32>(1.0)), vec3<f32>(1.0 / 2.2));
}

// 整数位混合 2D 哈希（显式括号兼容 Chromium Tint 与原生 Naga，零浮点 FMA 跳变）
fn hash21_int(ip: vec2<i32>, seed: i32) -> f32 {
    var h = (bitcast<u32>(ip.x) * 374761393u)
          ^ (bitcast<u32>(ip.y) * 668265263u)
          ^ (bitcast<u32>(seed) * 2147483647u);
    h = (h ^ (h >> 13u)) * 1274126177u;
    h = h ^ (h >> 16u);
    return f32(h & 0x00ffffffu) * (1.0 / 16777216.0);
}

fn hash22_int(ip: vec2<i32>, seed: i32) -> vec2<f32> {
    return vec2<f32>(
        hash21_int(ip, seed),
        hash21_int(ip + vec2<i32>(137, 293), seed + 97),
    );
}

// 精确正交整数矩阵 M = [[a, -b], [b, a]] 的环面取模（无符号 u32 偏移规避 DX12 负余数接缝）
fn wrap_rot_cell(c: vec2<i32>, a: i32, b: i32) -> vec2<i32> {
    let det = a * a + b * b;
    let u_num = a * c.x + b * c.y;
    let v_num = -b * c.x + a * c.y;
    let det_u = u32(det);
    let u_mod = i32(u32(u_num + det * 256) % det_u);
    let v_mod = i32(u32(v_num + det * 256) % det_u);
    return vec2<i32>(u_mod, v_mod);
}

fn rot_uv(uv: vec2<f32>, a: i32, b: i32) -> vec2<f32> {
    let af = f32(a);
    let bf = f32(b);
    return vec2<f32>(af * uv.x - bf * uv.y, bf * uv.x + af * uv.y);
}

// 旋转无缝 C2 五次平滑值噪声（各层独立旋转角，彻底消除横竖网格方向感）
fn tile_noise_rot(uv: vec2<f32>, a: i32, b: i32, seed: i32) -> f32 {
    let p = rot_uv(uv, a, b);
    let i = floor(p);
    let f = p - i;
    let w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    let ii = vec2<i32>(i);

    let n00 = hash21_int(wrap_rot_cell(ii + vec2<i32>(0, 0), a, b), seed);
    let n10 = hash21_int(wrap_rot_cell(ii + vec2<i32>(1, 0), a, b), seed);
    let n01 = hash21_int(wrap_rot_cell(ii + vec2<i32>(0, 1), a, b), seed);
    let n11 = hash21_int(wrap_rot_cell(ii + vec2<i32>(1, 1), a, b), seed);
    return mix(mix(n00, n10, w.x), mix(n01, n11, w.x), w.y);
}

// 精确上三角整数剪切矩阵 M = [[fx, sx], [0, fy]] 的各向异性环面取模（无符号 u32 偏移规避 DX12 负余数接缝）
// 用于构造沿重力竖直拉长且微微斜摆的严格无缝流挂纹理与「向下流动→底部结坨」单元晶格
fn wrap_aniso_cell(c: vec2<i32>, fx: i32, fy: i32, sx: i32) -> vec2<i32> {
    let cy_pos = u32(c.y + fy * 256);
    let fy_u = u32(fy);
    let q_y = i32(cy_pos / fy_u) - 256;
    let cy_w = i32(cy_pos % fy_u);
    let cx_shift = c.x - q_y * sx;
    let cx_w = i32(u32(cx_shift + fx * 1024) % u32(fx));
    return vec2<i32>(cx_w, cy_w);
}

fn aniso_uv(uv: vec2<f32>, fx: i32, fy: i32, sx: i32) -> vec2<f32> {
    return vec2<f32>(f32(fx) * uv.x + f32(sx) * uv.y, f32(fy) * uv.y);
}

// 各向异性无缝 C2 五次平滑值噪声（fx > fy 时沿重力纵向拉长，形成自然流挂帷幕与垂坠流道）
fn tile_noise_aniso(uv: vec2<f32>, fx: i32, fy: i32, sx: i32, seed: i32) -> f32 {
    let p = aniso_uv(uv, fx, fy, sx);
    let i = floor(p);
    let f = p - i;
    let w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    let ii = vec2<i32>(i);

    let n00 = hash21_int(wrap_aniso_cell(ii + vec2<i32>(0, 0), fx, fy, sx), seed);
    let n10 = hash21_int(wrap_aniso_cell(ii + vec2<i32>(1, 0), fx, fy, sx), seed);
    let n01 = hash21_int(wrap_aniso_cell(ii + vec2<i32>(0, 1), fx, fy, sx), seed);
    let n11 = hash21_int(wrap_aniso_cell(ii + vec2<i32>(1, 1), fx, fy, sx), seed);
    return mix(mix(n00, n10, w.x), mix(n01, n11, w.x), w.y);
}

// 各向异性平滑凸起 Billow 场（构造沿重力纵向流淌的黏稠漆流带与窄流沟）
fn smooth_billow_aniso(uv: vec2<f32>, fx: i32, fy: i32, sx: i32, softness: f32, seed: i32) -> f32 {
    let v = tile_noise_aniso(uv, fx, fy, sx, seed) * 2.0 - 1.0;
    let b_raw = sqrt(v * v + softness);
    let b_min = sqrt(softness);
    let b_max = sqrt(1.0 + softness);
    return clamp((b_raw - b_min) / max(b_max - b_min, 0.001), 0.0, 1.0);
}

// 无奇点重力主导向流场：
// 因 WebGPU 渲染目标中 tex_v = 1.0 - in.uv.y，fs_main 竖直面上世界重力向下(-Y)严格对应 fs_bake 的 +in.uv.y (ang = +π/2)。
// 角度随黏稠流挂在 ±16° 内连贯缓摆，保证所有流痕、垂坠结坨与气泡均受同一重力方向牵引。
fn paint_flow_dir(uv: vec2<f32>) -> vec2<f32> {
    let a1 = (tile_noise_aniso(uv + vec2<f32>(0.17, 0.39), 5, 3, 1, 101) - 0.5) * 0.42;
    let a2 = (tile_noise_aniso(uv + vec2<f32>(0.63, 0.21), 9, 5, -2, 211) - 0.5) * 0.18;
    let ang = 1.5707963 + a1 + a2;
    return vec2<f32>(cos(ang), sin(ang));
}

// 重力下坠流挂域扭曲（水平有机缓摆 meander + 竖直下垂帷幕拉扯 festoon + 细粒度流体揉捏，严格非折叠）
// 采样 y 减去正的下垂量，使较厚流道中心将上方漆膜向 +in.uv.y（世界下方）拖出自然 U 形流挂舌与连贯波浪
fn paint_flow_warp(uv: vec2<f32>) -> vec2<f32> {
    let mx1 = tile_noise_aniso(uv + vec2<f32>(0.13, 0.41), 6, 3, 1, 307) - 0.5;
    let mx2 = tile_noise_aniso(uv + vec2<f32>(0.37, 0.83), 13, 7, -2, 521) - 0.5;
    let mx3 = tile_noise_rot(uv + vec2<f32>(0.23, 0.67), 19, 13, 733) - 0.5;
    let sag1 = tile_noise_aniso(uv + vec2<f32>(0.67, 0.19), 7, 3, -1, 419) - 0.5;
    let sag2 = tile_noise_aniso(uv + vec2<f32>(0.89, 0.27), 15, 6, 2, 631) - 0.5;
    let sag3 = tile_noise_rot(uv + vec2<f32>(0.51, 0.14), 17, 11, 829) - 0.5;
    let wx = mx1 * 0.022 + mx2 * 0.0085 + mx3 * 0.0038;
    let wy = -(sag1 * 0.028 + sag2 * 0.0105 + sag3 * 0.0042);
    return vec2<f32>(wx, wy);
}

// 区域流挂结坨疏密场（沿重力纵向拉长，呈现竖向流道厚涂汇集带与较平流平带交替）
fn eval_clump_density(uv: vec2<f32>) -> f32 {
    let d1 = tile_noise_aniso(uv + vec2<f32>(0.29, 0.71), 5, 3, 1, 911);
    let d2 = tile_noise_aniso(uv + vec2<f32>(0.81, 0.17), 10, 5, -2, 977);
    let d3 = tile_noise_rot(uv + vec2<f32>(0.43, 0.54), 11, 8, 1031);
    let raw = d1 * 0.50 + d2 * 0.32 + d3 * 0.18;
    return mix(0.46, 1.0, smoothstep(0.16, 0.84, raw));
}

// 1) 各向异性无缝「向下流动 → 底部汇集结坨」黏稠漆流 Metaball 凸起场
//    采用物理毛细垂坠映射 g(u_s) = u_s - k_sag / (1 + u_s^2)：
//      - 轮廓上下两端严格圆润光滑（C∞ 表面张力圆弧，彻底杜绝尖头三角锥/水滴贴纸感）；
//      - 上半段坡度平缓拉长，与上方连续流挂漆膜自然融接（低后退接触角）；
//      - 最高厚点顺重力下沉至下半腹并微鼓出圆润垂坠下唇（高前进接触角），形成真实的「流挂最后结坨」；
//    大半径高重叠 + 表面张力指数融连，使相邻流痕自然聚合成连片不规则流挂疙瘩与垂坠波浪。
// 返回 vec2(h_lump, head_pool_sum)
fn tile_flow_runs_aniso(
    uv: vec2<f32>,
    fx: i32,
    fy: i32,
    sx: i32,
    density: f32,
    base_occ: f32,
    rad_min: f32,
    rad_max: f32,
    elong_min: f32,
    elong_max: f32,
    k_plump: f32,
    flow_uv: vec2<f32>,
    seed: i32
) -> vec2<f32> {
    let p = aniso_uv(uv, fx, fy, sx);
    let i = floor(p);
    let f = p - i;
    let ii = vec2<i32>(i);

    let aniso = f32(fx) / f32(fy);
    let shear_ratio = f32(sx) / f32(fy);

    var m_sum: f32 = 0.0;
    var head_sum: f32 = 0.0;

    for (var y: i32 = -1; y <= 1; y++) {
        for (var x: i32 = -1; x <= 1; x++) {
            let off_i = vec2<i32>(x, y);
            let cell = wrap_aniso_cell(ii + off_i, fx, fy, sx);

            let occ_rnd = hash21_int(cell, seed + 13);
            if (occ_rnd > base_occ) { continue; }

            let prio = occ_rnd / max(base_occ, 0.001);
            let dens_gate = smoothstep(prio * 0.56 - 0.18, prio * 0.56 + 0.34, density);
            if (dens_gate < 0.004) { continue; }

            let jitter = hash22_int(cell, seed + 79);
            let center = vec2<f32>(f32(x), f32(y)) + 0.18 + jitter * 0.64;
            let rel = f - center;

            // 将各向异性格点偏移映射回水平尺度为 1 的物理各向同性位移（d_phys.y = + 为世界重力向下）
            let d_phys = vec2<f32>(rel.x - shear_ratio * rel.y, rel.y * aniso);

            let r_sz   = hash21_int(cell, seed + 193);
            let r_el   = hash21_int(cell, seed + 311);
            let r_ang  = hash21_int(cell, seed + 439);
            let r_skw  = hash21_int(cell, seed + 577);
            let r_amp  = hash21_int(cell, seed + 709);
            let r_bend = hash21_int(cell, seed + 827);

            // 顺重力主方向流动并带自然微偏摆（±13°），不同流束可相互错位汇合结坨
            let ang_j = (r_ang - 0.5) * 0.46;
            let cj = cos(ang_j);
            let sj = sin(ang_j);
            let axis = vec2<f32>(flow_uv.x * cj - flow_uv.y * sj, flow_uv.x * sj + flow_uv.y * cj);
            let perp = vec2<f32>(-axis.y, axis.x);

            let s = dot(d_phys, axis);
            let t = dot(d_phys, perp);

            let rad = mix(rad_min, rad_max, r_sz) * mix(0.88, 1.10, dens_gate);
            let elong = mix(elong_min, elong_max, r_el);
            let rad_s = min(rad * elong, 0.72 * aniso);
            let rad_t = min(rad * mix(0.86, 1.14, jitter.x), 0.94);

            // 归一化顺流坐标 u_s（+ 向下）与带柔和有机弯曲的横向坐标 u_t
            let u_s = s / max(rad_s, 0.06);
            let bend1 = (r_bend - 0.5) * 0.34;
            let bend2 = (r_skw - 0.5) * 0.22;
            let u_s_cl = u_s / sqrt(1.0 + 0.55 * u_s * u_s);
            // 仅作极克制 ±8% 梨形丰满度调制，保持轮廓完全圆润不尖锐
            let pear_w = 1.0 + 0.08 * u_s_cl;
            let t_m = t - (bend1 * u_s_cl + bend2 * u_s_cl * u_s_cl) * rad_t;
            let u_t = t_m / max(rad_t * pear_w, 0.06);

            // 毛细垂坠映射：峰值自然沉降至下半腹（u_s ≈ +0.42），上坡缓长融进漆膜，下唇饱满圆陡
            let k_sag = mix(0.36, 0.56, r_skw);
            let g_s = u_s - k_sag / (1.0 + u_s * u_s);
            let u_body = g_s * g_s + u_t * u_t;

            var k_body: f32 = 0.0;
            if (u_body < 1.0) {
                let omb = 1.0 - u_body;
                // 柔润饱满的圆丘截面（(1-u)^2 与 (1-u)^3 混合，表面张力平滑融合无硬圈边）
                k_body = omb * omb * (0.42 + 0.58 * omb);
            }

            // 底部汇集结坨微膨隆：在流痕下腹（s ≈ +0.36*rad_s）叠加饱满圆润结坨，强化「流到最后结坨」厚重感
            let s_p = (s - rad_s * 0.36) / max(rad * mix(0.84, 1.08, r_skw), 0.06);
            let t_p = t_m / max(rad_t * 1.06, 0.06);
            let g_p = s_p - 0.34 / (1.0 + s_p * s_p);
            let u_pool = g_p * g_p + t_p * t_p;
            var k_pool: f32 = 0.0;
            if (u_pool < 1.0) {
                let omp = 1.0 - u_pool;
                k_pool = omp * omp * (0.35 + 0.65 * omp);
            }

            // 上方柔和宽晕流道引痕（低矮圆润地融进漆膜，呈现上方油漆向下滑落的连贯流路而非尖刺）
            let s_tr = (s + rad_s * 0.54) / max(min(rad_s * 0.96, 0.74 * aniso), 0.08);
            let t_tr = t_m / max(rad_t * 0.76, 0.06);
            let u_tr = s_tr * s_tr + t_tr * t_tr;
            var k_tr: f32 = 0.0;
            if (u_tr < 1.0) {
                let omt = 1.0 - u_tr;
                k_tr = omt * omt * omt * 0.44;
            }

            let k_run = k_body * 0.68 + k_pool * 0.62 * (1.0 - 0.34 * k_body) + k_tr * (1.0 - 0.62 * k_body);
            if (k_run <= 0.0005) { continue; }

            let amp = mix(0.54, 1.08, r_amp) * dens_gate;
            m_sum += amp * k_run;
            head_sum += amp * (k_pool * 0.76 + k_body * 0.24);
        }
    }

    let h_sat = 1.0 - exp(-k_plump * m_sum);
    let h_soft_cap = m_sum / (1.0 + 0.50 * m_sum);
    let h_lump = h_sat * 0.78 + h_soft_cap * 0.22;
    let h_pool = 1.0 - exp(-2.0 * head_sum);
    return vec2<f32>(h_lump, h_pool);
}

// 2) 偶发「重力微坠油漆颗粒」与「受剪切变形圆润气泡」层（骑跨于流挂坨块之上的粗糙廉价工艺微缺陷）
//    - 仅以低占空比偶发出现（prob ~ 0.075~0.088），绝不密铺成麻点
//    - 同样采用 C∞ 圆润毛细垂坠映射 g(u_s) = u_s - k_sag / (1 + u_s^2) + 左右有机非对称 + 漆膜包裹流尾：
//      * 流坠漆粒（~48%）：圆润拉长的垂坠油漆小珠（上坡顺流带漆膜拖尾融进下方流痕，下腹微鼓微弯，零尖角零正圆）
//      * 变形气泡鼓包（~43%）：被流动厚漆包裹并受重力剪切拉长的圆润软梨/弯卵泡，边缘软融无玻璃珠硬环
//      * 极偶发微塌流挂气泡（~9%）：因气泡上壁被重力拉薄，浅凹心略偏中上部，下缘挂圆润厚唇
// 返回 vec3(height_delta, bead_bubble_mask, bubble_pinhole_mask)
fn tile_beads_and_bubbles_flow(
    uv: vec2<f32>,
    fx: i32,
    fy: i32,
    sx: i32,
    prob: f32,
    rad_min: f32,
    rad_max: f32,
    amp_scale: f32,
    flow_uv: vec2<f32>,
    seed: i32
) -> vec3<f32> {
    let p = aniso_uv(uv, fx, fy, sx);
    let i = floor(p);
    let f = p - i;
    let ii = vec2<i32>(i);

    let aniso = f32(fx) / f32(fy);
    let shear_ratio = f32(sx) / f32(fy);

    var h_acc: f32 = 0.0;
    var mask_acc: f32 = 0.0;
    var pin_acc: f32 = 0.0;

    for (var y: i32 = -1; y <= 1; y++) {
        for (var x: i32 = -1; x <= 1; x++) {
            let off_i = vec2<i32>(x, y);
            let cell = wrap_aniso_cell(ii + off_i, fx, fy, sx);

            let rnd = hash21_int(cell, seed + 17);
            if (rnd > prob) { continue; }

            let jitter = hash22_int(cell, seed + 83);
            let center = vec2<f32>(f32(x), f32(y)) + 0.20 + jitter * 0.60;
            let rel = f - center;
            let d_phys = vec2<f32>(rel.x - shear_ratio * rel.y, rel.y * aniso);

            let r_sz   = hash21_int(cell, seed + 197);
            let r_kind = hash21_int(cell, seed + 313);
            let r_amp  = hash21_int(cell, seed + 443);
            let r_el   = hash21_int(cell, seed + 587);
            let r_ang  = hash21_int(cell, seed + 719);
            let r_bend = hash21_int(cell, seed + 863);
            let r_asym = hash21_int(cell, seed + 991);

            // 顺重力方向微斜（±13°），每颗具备独特有机微弯与轻度左右不对称
            let ang_j = (r_ang - 0.5) * 0.44;
            let cj = cos(ang_j);
            let sj = sin(ang_j);
            let axis = vec2<f32>(flow_uv.x * cj - flow_uv.y * sj, flow_uv.x * sj + flow_uv.y * cj);
            let perp = vec2<f32>(-axis.y, axis.x);

            let s = dot(d_phys, axis);
            let t = dot(d_phys, perp);

            let rad = mix(rad_min, rad_max, r_sz);
            let amp = mix(0.68, 1.12, r_amp) * amp_scale;

            let lean = (r_bend - 0.5) * 0.34;
            let side_asym = (r_asym - 0.5) * 0.28;

            if (r_kind < 0.48) {
                // A) 偶发重力流坠油漆颗粒：圆润拉长垂坠漆珠（重心明显下沉、左右微不对称，上方带漆膜拖拽柔尾）
                let elong = mix(1.32, 1.72, r_el);
                let rad_s = min(rad * elong, 0.74 * aniso);
                let rad_t = rad * mix(0.86, 1.05, jitter.x);
                let u_s = s / max(rad_s, 0.04);
                let u_s_cl = u_s / sqrt(1.0 + 0.55 * u_s * u_s);
                let t_b = t - (lean * u_s_cl + side_asym * 0.45 * u_s_cl * u_s_cl) * rad_t * 0.65;
                // C∞ 左右轻微鼓度不对称（打破镜像几何椭圆感）
                let lr_skew = 1.0 + side_asym * 0.24 * (t_b / sqrt(t_b * t_b + rad_t * rad_t * 0.45));
                let u_t = t_b / max(rad_t * lr_skew * (1.0 + 0.08 * u_s_cl), 0.04);

                let k_sag = mix(0.34, 0.48, r_el);
                let g_s = u_s - k_sag / (1.0 + u_s * u_s);
                let u_r = g_s * g_s + u_t * u_t;

                // 漆膜包裹颗粒向下滑移形成的柔和上方流尾（宽圆无缝融进下方漆膜，营造自然厚漆流动感）
                let s_w = (s + rad_s * 0.62) / max(min(rad_s * 0.96, 0.74 * aniso), 0.05);
                let t_w = t_b / max(rad_t * 0.88, 0.04);
                let u_w = s_w * s_w + t_w * t_w;

                var bead: f32 = 0.0;
                if (u_r < 1.0) {
                    let sr = 1.0 - u_r;
                    bead = (1.0 - exp(-2.1 * sr * sr * sr)) / (1.0 - exp(-2.1));
                }
                var wake: f32 = 0.0;
                if (u_w < 1.0) {
                    let sw = 1.0 - u_w;
                    wake = sw * sw * sw * 0.36;
                }
                let prof = bead + wake * (1.0 - 0.68 * bead);
                if (prof > 0.001) {
                    h_acc += prof * amp * 0.92;
                    mask_acc = max(mask_acc, clamp(bead + wake * 0.45, 0.0, 1.0));
                }
            } else {
                // B) 偶发重力变形气泡凸起：被流动漆膜包裹并剪切拉长的软梨/弯卵泡（软裙融接，彻底告别玻璃珠正圆）
                let elong = mix(1.22, 1.54, r_el);
                let rad_s = min(rad * elong, 0.74 * aniso);
                let rad_t = rad * mix(0.86, 1.06, jitter.y);
                let u_s = s / max(rad_s, 0.04);
                let u_s_cl = u_s / sqrt(1.0 + 0.55 * u_s * u_s);
                let t_b = t - (lean * u_s_cl + side_asym * 0.42 * u_s_cl * u_s_cl) * rad_t * 0.60;
                let lr_skew = 1.0 + side_asym * 0.22 * (t_b / sqrt(t_b * t_b + rad_t * rad_t * 0.45));
                let u_t = t_b / max(rad_t * lr_skew * (1.0 + 0.07 * u_s_cl), 0.04);

                let k_sag = mix(0.26, 0.40, r_el);
                let g_s = u_s - k_sag / (1.0 + u_s * u_s);
                let u_r = g_s * g_s + u_t * u_t;

                // 气泡上方流动漆皮轻微拖拽尾裙（让气泡看起来真正在厚漆膜下被重力向下牵引）
                let s_sk = (s + rad_s * 0.52) / max(min(rad_s * 0.88, 0.74 * aniso), 0.05);
                let t_sk = t_b / max(rad_t * 0.88, 0.04);
                let u_sk = s_sk * s_sk + t_sk * t_sk;

                var blister: f32 = 0.0;
                if (u_r < 1.0) {
                    let sr = 1.0 - u_r;
                    let sr2 = sr * sr;
                    blister = (1.0 - exp(-2.2 * sr2 * (0.24 + 0.76 * sr))) / (1.0 - exp(-2.2));
                }
                var skirt: f32 = 0.0;
                if (u_sk < 1.0) {
                    let ssk = 1.0 - u_sk;
                    skirt = ssk * ssk * ssk * 0.26;
                }
                let blister_flow = blister + skirt * (1.0 - 0.72 * blister);
                if (blister_flow <= 0.001) { continue; }

                if (r_kind > 0.91) {
                    // 极偶发微塌小气泡：上壁受重力拉薄优先微塌，圆润浅凹心略偏中上部，下腹保持饱满厚唇
                    let s_d = (s + rad_s * 0.16) / max(rad_s * 0.48, 0.03);
                    let t_d = t_b / max(rad_t * 0.46, 0.03);
                    let u_d = s_d * s_d + t_d * t_d;
                    let dimple = exp(-u_d * 2.4);
                    let dimple_k = mix(0.20, 0.34, fract(r_kind * 37.1));
                    let prof = blister_flow - dimple_k * dimple;
                    h_acc += prof * amp * 0.96;
                    mask_acc = max(mask_acc, clamp(blister_flow, 0.0, 1.0));
                    pin_acc = max(pin_acc, clamp(dimple * dimple_k * 0.54, 0.0, 1.0));
                } else {
                    h_acc += blister_flow * amp * 0.96;
                    mask_acc = max(mask_acc, clamp(blister_flow, 0.0, 1.0));
                }
            }
        }
    }

    return vec3<f32>(h_acc, clamp(mask_acc, 0.0, 1.0), clamp(pin_acc, 0.0, 1.0));
}

// 3) 连续黏稠向下流挂厚漆帷幕底（纵向流带 + 横向汇集波 + 双尺度下缘垂坠厚唇）
fn eval_flowed_curd_sheet(w_uv: vec2<f32>, density: f32) -> vec2<f32> {
    // 纵向流挂带（厚漆沿重力滑落形成的连续垂坠帷幕）
    let b1 = smooth_billow_aniso(w_uv + vec2<f32>(0.15, 0.43), 9, 4, 1, 0.080, 5003);
    let b2 = smooth_billow_aniso(w_uv + vec2<f32>(0.59, 0.19), 15, 7, -2, 0.072, 5113);
    // 稍宽的横向/斜向淤积结坨浪（油漆流动遇阻相互挤堆成的连片波浪坨群）
    let b3 = smooth_billow_aniso(w_uv + vec2<f32>(0.27, 0.77), 18, 12, 3, 0.078, 5231);
    let b4 = smooth_billow_aniso(w_uv + vec2<f32>(0.73, 0.51), 27, 16, -3, 0.082, 5417);

    // 双尺度向下流挂底部堆积重唇：仅在厚漆波浪下缘自然堆出圆润垂坠厚坨唇
    let b1_up = smooth_billow_aniso(w_uv + vec2<f32>(0.15, 0.43 - 0.024), 9, 4, 1, 0.080, 5003);
    let b2_up = smooth_billow_aniso(w_uv + vec2<f32>(0.59, 0.19 - 0.016), 15, 7, -2, 0.072, 5113);
    let b3_up = smooth_billow_aniso(w_uv + vec2<f32>(0.27, 0.77 - 0.012), 18, 12, 3, 0.078, 5231);
    let d1 = b1_up - b1;
    let d2 = b2_up - b2;
    let d3 = b3_up - b3;
    let lip1 = 0.5 * (d1 + sqrt(d1 * d1 + 0.014));
    let lip2 = 0.5 * (d2 + sqrt(d2 * d2 + 0.014));
    let lip3 = 0.5 * (d3 + sqrt(d3 * d3 + 0.014));
    let sag_lip = clamp((lip1 * 0.44 + lip2 * 0.34 + lip3 * 0.22) * 1.60, 0.0, 0.48);

    let curd_val = clamp(b1 * 0.30 + b2 * 0.28 + b3 * 0.22 + b4 * 0.12 + sag_lip * 0.60, 0.0, 1.0);
    let swell = tile_noise_aniso(w_uv + vec2<f32>(0.72, 0.31), 6, 3, -1, 5351) - 0.5;
    let curd_h = (curd_val * 0.185 * mix(0.74, 1.16, density) + swell * 0.050) * FLOW_CURD_AMP;
    return vec2<f32>(curd_h, curd_val);
}

// 4) 组合连续黏稠流挂漆膜 + 融连型「向下流动最后结坨」厚坨 + 重力微坠圆润颗粒与变形气泡
struct PaintRelief {
    height: f32,
    lump_crown: f32,
    crevice: f32,
    bead_bubble: f32,
    bubble_pin: f32,
};

fn eval_flowed_paint_relief(uv: vec2<f32>) -> PaintRelief {
    let density = eval_clump_density(uv);
    let flow_uv = paint_flow_dir(uv);
    let warp = paint_flow_warp(uv);
    let w_uv = uv + warp;

    // 连续向下流挂黏稠漆帷幕底（形成大面积连贯流动与波状垂坠基底）
    let curd = eval_flowed_curd_sheet(w_uv, density);

    // 层 0：粗厚下坠流挂浪坨（大半径高重叠，与帷幕底融为一体）
    let c_coarse = tile_flow_runs_aniso(
        w_uv + vec2<f32>(0.11, 0.27),
        9, 5, 1,
        clamp(density * 0.88 + 0.16, 0.0, 1.0),
        0.88, 0.42, 0.66, 1.30, 1.95, 1.95,
        flow_uv, 1103
    );

    // 层 1A：主层融连流动结坨（上方平缓流入、下方圆润厚结，立体层次分明不发平）
    let c_main_a = tile_flow_runs_aniso(
        w_uv + vec2<f32>(0.37, 0.61),
        16, 9, -2,
        density,
        0.94, 0.40, 0.64, 1.35, 2.15, 2.25,
        flow_uv, 2029
    );

    // 层 1B：错位交叠次主结坨群（稍偏圆胖的底部淤积坨块，丰富高低起伏与聚簇节奏）
    let c_main_b = tile_flow_runs_aniso(
        w_uv + vec2<f32>(0.73, 0.19),
        23, 14, 3,
        clamp(density * 0.94 + 0.08, 0.0, 1.0),
        0.90, 0.38, 0.58, 1.22, 1.85, 2.05,
        flow_uv, 3109
    );

    // 顺流微拉长的干结漆皮次级起伏
    let curd_detail_1 = smooth_billow_aniso(w_uv + vec2<f32>(0.41, 0.82), 35, 21, -2, 0.13, 4217);
    let curd_detail_2 = smooth_billow_aniso(w_uv + vec2<f32>(0.83, 0.29), 47, 29, 3, 0.15, 4339);
    let lump_crust = (curd_detail_1 * 0.60 + curd_detail_2 * 0.40 - 0.5) * 0.056 * DRY_CRUST_AMP;

    // 融连型细小次级流挂小坨
    let c_speck = tile_flow_runs_aniso(
        w_uv + vec2<f32>(0.53, 0.83),
        36, 22, -3,
        clamp(density * 0.84 + 0.16, 0.0, 1.0),
        0.84, 0.34, 0.52, 1.18, 1.72, 1.45,
        flow_uv, 4513
    );

    // 保留底部结坨的饱满动态余量（不让 curd.y 过度压扁 primary_h 的起伏，同时保持连续流挂融接）
    let primary_raw = c_main_a.x * 0.84 + c_main_b.x * 0.62 + curd.y * 0.30 + c_speck.x * 0.28;
    let primary_h = 1.0 - exp(-1.58 * primary_raw);
    let pool_lump = clamp(c_main_a.y * 0.60 + c_main_b.y * 0.46 + c_coarse.y * 0.36, 0.0, 1.0);

    // 层 2（偶发重力微坠工艺微凸）：骑跨在流挂坨块之上的稀疏垂坠颗粒与流动变形气泡
    // 随漆膜流场深度扭曲（warp * 0.85），与周围流挂漆皮浑然一体，绝非圆规正圆或硬边水珠
    let bb_uv = uv + warp * 0.85;
    let bb_md = tile_beads_and_bubbles_flow(bb_uv + vec2<f32>(0.19, 0.47), 27, 19, 2, 0.086, 0.24, 0.36, 0.068, flow_uv, 7109);
    let bb_sm = tile_beads_and_bubbles_flow(bb_uv + vec2<f32>(0.67, 0.23), 41, 29, -3, 0.076, 0.21, 0.32, 0.042, flow_uv, 7433);
    let bb_h = (bb_md.x + bb_sm.x) * BEAD_BUBBLE_AMP;
    let bead_bubble = clamp(max(bb_md.y, bb_sm.y) * BEAD_BUBBLE_AMP, 0.0, 1.0);
    let bubble_pin = clamp(max(bb_md.z, bb_sm.z) * BEAD_BUBBLE_AMP, 0.0, 1.0);

    let total_h = curd.x
                + (c_coarse.x * 0.102 + primary_h * 0.245 + pool_lump * 0.042) * LUMP_RELIEF_AMP
                + lump_crust * (0.52 + 0.48 * primary_h)
                + bb_h;

    let lump_crown = clamp(primary_h * 0.58 + pool_lump * 0.28 + c_coarse.x * 0.14 + bead_bubble * 0.26, 0.0, 1.0);

    // 真实物理夹缝遮挡：仅在密集流挂坨块与下垂厚唇之间的窄缝低谷处自然压暗
    let valley_shape = 1.0 - smoothstep(0.18, 0.70, primary_h * 0.72 + curd.y * 0.34);
    let surrounded = smoothstep(0.30, 0.80, density * 0.50 + c_coarse.x * 0.40 + pool_lump * 0.30 + curd.y * 0.22);
    let crevice = clamp(valley_shape * surrounded * (1.0 - bead_bubble * 0.75), 0.0, 1.0);

    return PaintRelief(total_h, lump_crown, crevice, bead_bubble, bubble_pin);
}

// 5) 廉价防锈漆干哑微糙漆皮微肌理
fn eval_dry_paint_skin(uv: vec2<f32>) -> vec2<f32> {
    let s1 = tile_noise_rot(uv + vec2<f32>(0.31, 0.73), 67, 33, 6007) - 0.5;
    let s2 = tile_noise_rot(uv + vec2<f32>(0.77, 0.14), 113, 127, 6121) - 0.5;
    let s3 = tile_noise_rot(uv + vec2<f32>(0.52, 0.46), 239, 137, 6229) - 0.5;
    let skin_mod = 0.76 + 0.48 * tile_noise_rot(uv + vec2<f32>(0.11, 0.62), 19, 15, 6337);
    let skin_h = (s1 * 0.0125 + s2 * 0.0072 + s3 * 0.0034) * skin_mod * DRY_CRUST_AMP;
    let micro_skin = clamp(0.5 + (s1 * 0.96 + s2 * 0.80 + s3 * 0.56) * skin_mod, 0.0, 1.0);
    return vec2<f32>(skin_h, micro_skin);
}

fn baked_surface_height(uv: vec2<f32>) -> f32 {
    let rl = eval_flowed_paint_relief(uv);
    let sk = eval_dry_paint_skin(uv);
    return 0.20 + rl.height + sk.x;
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
    let rl = eval_flowed_paint_relief(uv);
    let sk = eval_dry_paint_skin(uv);
    let h = 0.20 + rl.height + sk.x;

    // 中心差分求全频立体法线（eps ≈ 1.0 texel @ 2048）
    // WebGPU 渲染目标中 NDC +1 对应 tex_v = 0，即 tex_v = 1.0 - in.uv.y，
    // 故 -∂H/∂tex_v = +∂H/∂in.uv.y，确保所有凸起漆坨、圆粒与气泡严格呈真实 3D 凸起极性。
    let eps = 0.00050;
    let hx = baked_surface_height(uv + vec2<f32>(eps, 0.0)) - baked_surface_height(uv - vec2<f32>(eps, 0.0));
    let hy = baked_surface_height(uv + vec2<f32>(0.0, eps)) - baked_surface_height(uv - vec2<f32>(0.0, eps));
    let normal_scale = 0.0275;
    let raw_nx = -hx / (2.0 * eps) * normal_scale;
    let raw_ny =  hy / (2.0 * eps) * normal_scale;

    let max_slope = 0.96 / NORMAL_PACK_SCALE;
    let nx = max_slope * raw_nx / sqrt(max_slope * max_slope + raw_nx * raw_nx);
    let ny = max_slope * raw_ny / sqrt(max_slope * max_slope + raw_ny * raw_ny);

    let lump_crown = rl.lump_crown;
    let crevice = rl.crevice;
    let bead_bubble = rl.bead_bubble;
    let bubble_pin = rl.bubble_pin;
    let micro_skin = sk.y;

    // 实拍冷调银灰廉价防锈漆基色（纯非金属均匀颜料，仅轻微厚薄色差、微糙漆皮扰动与微破气泡针眼暗心）
    let mottle_lo = tile_noise_rot(uv + vec2<f32>(0.29, 0.61), 7, 5, 7001) - 0.5;
    let skin_col = (micro_skin - 0.5) * 0.070 * DRY_CRUST_AMP;

    var col_lin = srgb_to_linear(BASE_PAINT_SRGB);
    col_lin *= 1.0 + mottle_lo * 0.08 + skin_col;

    // 密集漆坨夹缝与极偶发微塌气泡凹心处的克制物理微遮挡（避免浅银灰在掠射顶边显灰暗色斑）
    let ao = clamp(1.0 - crevice * 0.34 * CREVICE_AO_STRENGTH - bubble_pin * 0.18, 0.68, 1.0);
    col_lin *= ao;

    // 廉价银灰防锈漆干哑～微蛋壳粗糙度（0.48 ~ 0.82，彻底无金属与湿漆光泽）
    // 气泡与小圆漆粒表皮因张力略微绷紧匀净，微降约 0.04 粗糙度但仍保持纯哑光漆感
    let slope_len = length(vec2<f32>(nx, ny));
    let rough = clamp(
        BASE_ROUGHNESS
        - lump_crown * 0.026
        - bead_bubble * 0.036
        + crevice * 0.095 * CREVICE_AO_STRENGTH
        + bubble_pin * 0.16
        + (micro_skin - 0.5) * 0.105 * DRY_CRUST_AMP
        + mottle_lo * 0.040
        + slope_len * 0.026,
        0.48,
        0.82
    );

    let albedo_srgb_packed = linear_to_srgb(col_lin);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(albedo_srgb_packed, rough);
    out.normal_height = vec4<f32>(
        clamp(nx * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        clamp(ny * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        1.0,
        clamp(h, 0.0, 1.0)
    );
    // aniso_data 通道定义：R=crevice, G=bead_bubble, B=bubble_pin, A=ao
    out.aniso_data = vec4<f32>(crevice, bead_bubble, bubble_pin, ao);
    return out;
}

// ==========================================
// 2. 三平面无极点采样 + 3D 非周期涂布不均、零星圆粒/气泡凸起与浮尘老化
// ==========================================

struct SampledPaint {
    albedo: vec3<f32>,
    roughness: f32,
    dn_obj: vec3<f32>,
    crevice: f32,
    bead_bubble: f32,
    bubble_pin: f32,
    ao: f32,
};

fn sample_paint_3d(p: vec3<f32>, nrot: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> SampledPaint {
    let w_raw = pow(abs(nrot), vec3<f32>(12.0));
    let w = w_raw / max(w_raw.x + w_raw.y + w_raw.z, 0.0001);

    let uv_x = vec2<f32>(p.z, p.y) + vec2<f32>(0.13, 0.37);
    let dx_x = vec2<f32>(dpx.z, dpx.y);
    let dy_x = vec2<f32>(dpy.z, dpy.y);

    let uv_y = vec2<f32>(p.x, p.z) + vec2<f32>(0.51, 0.23);
    let dx_y = vec2<f32>(dpx.x, dpx.z);
    let dy_y = vec2<f32>(dpy.x, dpy.z);

    let uv_z = vec2<f32>(p.x, p.y);
    let dx_z = vec2<f32>(dpx.x, dpx.y);
    let dy_z = vec2<f32>(dpy.x, dpy.y);

    let ar_x = textureSampleGrad(paint_tex, paint_sampler, uv_x, dx_x, dy_x);
    let ar_y = textureSampleGrad(paint_tex, paint_sampler, uv_y, dx_y, dy_y);
    let ar_z = textureSampleGrad(paint_tex, paint_sampler, uv_z, dx_z, dy_z);
    let ar = ar_x * w.x + ar_y * w.y + ar_z * w.z;

    let nh_x = textureSampleGrad(paint_normal_tex, paint_sampler, uv_x, dx_x, dy_x);
    let nh_y = textureSampleGrad(paint_normal_tex, paint_sampler, uv_y, dx_y, dy_y);
    let nh_z = textureSampleGrad(paint_normal_tex, paint_sampler, uv_z, dx_z, dy_z);

    let mk_x = textureSampleGrad(paint_mask_tex, paint_sampler, uv_x, dx_x, dy_x);
    let mk_y = textureSampleGrad(paint_mask_tex, paint_sampler, uv_y, dx_y, dy_y);
    let mk_z = textureSampleGrad(paint_mask_tex, paint_sampler, uv_z, dx_z, dy_z);
    let mk = mk_x * w.x + mk_y * w.y + mk_z * w.z;

    let s_x = (nh_x.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;
    let s_y = (nh_y.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;
    let s_z = (nh_z.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;

    let gx_obj = vec3<f32>(1.0, 0.0, 0.0) - nrot * nrot.x;
    let gy_obj = vec3<f32>(0.0, 1.0, 0.0) - nrot * nrot.y;
    let gz_obj = vec3<f32>(0.0, 0.0, 1.0) - nrot * nrot.z;

    let dn_x = gz_obj * s_x.x + gy_obj * s_x.y;
    let dn_y = gx_obj * s_y.x + gz_obj * s_y.y;
    let dn_z = gx_obj * s_z.x + gy_obj * s_z.y;
    let dn_obj = dn_x * w.x + dn_y * w.y + dn_z * w.z;

    let albedo_lin = srgb_to_linear(clamp(ar.rgb, vec3<f32>(0.0), vec3<f32>(1.0)));
    return SampledPaint(albedo_lin, ar.a, dn_obj, mk.r, mk.g, mk.b, mk.a);
}

// 整数位混合 3D 晶格哈希与 C2 五次平滑值噪声（规避原生 wgpu FMA fract 跳变，安全用于有限差分法线）
fn hash31_int(ip: vec3<i32>) -> f32 {
    var h = (bitcast<u32>(ip.x) * 374761393u)
          ^ (bitcast<u32>(ip.y) * 668265263u)
          ^ (bitcast<u32>(ip.z) * 2147483647u);
    h = (h ^ (h >> 13u)) * 1274126177u;
    h = h ^ (h >> 16u);
    return f32(h & 0x00ffffffu) * (1.0 / 16777216.0);
}

fn hash33_int(ip: vec3<i32>) -> vec3<f32> {
    return vec3<f32>(
        hash31_int(ip + vec3<i32>(17, 53, 97)),
        hash31_int(ip + vec3<i32>(131, 19, 43)),
        hash31_int(ip + vec3<i32>(71, 163, 29)),
    );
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

// 3D 非周期厚涂漆层垂坠流挂缓浪与底部堆积起伏（C2 连续，带向下流挂重唇不对称）
fn eval_macro_coat_height(nrot: vec3<f32>) -> f32 {
    let w = vec3<f32>(
        smooth_noise3(nrot * 2.3 + vec3<f32>(2.1, 7.3, 4.9)) - 0.5,
        smooth_noise3(nrot * 2.3 + vec3<f32>(11.4, 3.2, 8.7)) - 0.5,
        smooth_noise3(nrot * 2.3 + vec3<f32>(6.3, 13.8, 1.9)) - 0.5,
    ) * 0.36;
    let broad = smooth_fbm3(vec3<f32>(nrot.x * 2.8, nrot.y * 2.0, nrot.z * 2.8) + w + vec3<f32>(4.2, 9.1, 6.7)) - 0.47;
    let p_sag = vec3<f32>(nrot.x * 5.8, nrot.y * 2.6, nrot.z * 5.8) + w * 1.25 + vec3<f32>(18.3, 5.4, 12.1);
    let sag = smooth_fbm3(p_sag) - 0.47;
    let sag_up = smooth_fbm3(p_sag + vec3<f32>(0.0, 0.22, 0.0)) - 0.47;
    let d_sag = sag_up - sag;
    let sag_lip = 0.5 * (d_sag + sqrt(d_sag * d_sag + 0.012)) * 0.75;
    return broad * 0.50 + sag * 0.38 + sag_lip * 0.22;
}

// 3D 非周期稀疏工艺缺陷：受表面重力牵引的垂坠漆粒与拉伸变形气泡（绝非完美圆形）
// 严格 C1 紧支集截断半径 r_max = 1.14 + 精确解析切向梯度 + 像素足迹抗锯齿
struct Defect3DResult {
    grad_obj: vec3<f32>,
    bump_mask: f32,
    pin_mask: f32,
};

fn eval_paint_defects_3d(
    ng: vec3<f32>,
    nrot: vec3<f32>,
    scale: f32,
    prob: f32,
    seed: vec3<i32>,
    px_size: f32
) -> Defect3DResult {
    let px_cell = px_size * scale;
    let aa_fade = 1.0 - smoothstep(0.16, 0.50, px_cell);
    if (aa_fade < 0.004) {
        return Defect3DResult(vec3<f32>(0.0), 0.0, 0.0);
    }

    // 物体空间重力 (-Y) 投影到局部球面切平面：竖直侧面重力剪切最强，近顶面仍保留轻度刷涂流动感
    let g_tan_raw = vec3<f32>(0.0, -1.0, 0.0) - ng * (-ng.y);
    let g_tan_len = length(g_tan_raw);
    let grav_slope = clamp(g_tan_len, 0.0, 1.0);
    let s_flow = mix(0.34, 1.0, grav_slope);
    let fallback_t = normalize(vec3<f32>(1.0, 0.0, 0.0) - ng * ng.x + vec3<f32>(0.0, 0.0, 1e-4));
    let down_tan = select(fallback_t, g_tan_raw / max(g_tan_len, 1e-4), g_tan_len > 0.02);
    let side_tan = normalize(cross(ng, down_tan));

    let p = nrot * scale;
    let i = floor(p);
    let f = p - i;
    let ii = vec3<i32>(i);

    let r_max = 1.14;
    let inv_rmax2 = 1.0 / (r_max * r_max);

    var acc_grad = vec3<f32>(0.0);
    var acc_bump: f32 = 0.0;
    var acc_pin: f32 = 0.0;

    for (var z: i32 = -1; z <= 1; z++) {
        for (var y: i32 = -1; y <= 1; y++) {
            for (var x: i32 = -1; x <= 1; x++) {
                let off_i = vec3<i32>(x, y, z);
                let cell = ii + off_i;
                let rnd = hash31_int(cell + seed);
                if (rnd > prob) { continue; }

                let h3 = hash33_int(cell + seed);
                let kind = hash31_int(cell + seed + vec3<i32>(149, 73, 223));
                let r_flow = hash31_int(cell + seed + vec3<i32>(251, 131, 67));
                let center = vec3<f32>(f32(x), f32(y), f32(z)) + 0.22 + h3 * 0.56;
                let rel = f - center;
                let u_cut = dot(rel, rel) * inv_rmax2;
                if (u_cut >= 1.0) { continue; }
                let one_m_u = 1.0 - u_cut;
                let win = one_m_u * one_m_u;

                // 三类稀疏 3D 重力流坠工艺特征：流坠漆粒(0..0.48)、重力变形气泡(0.48..0.92)、微塌气泡(0.92..1.0)
                let rad_raw = select(
                    mix(0.120, 0.205, h3.y),
                    mix(0.140, 0.220, h3.y),
                    kind >= 0.48
                );
                let rad = max(rad_raw, px_cell * 0.85);
                let ratio = clamp(rad_raw / rad, 0.0, 1.0);
                let gain = ratio * ratio * aa_fade;
                if (gain < 0.004) { continue; }

                // 每颗缺陷沿重力下坡方向微摆（±12°），采用圆润毛细垂坠映射 + 有机弧弯 + 漆膜拖拽柔尾
                let ang_j = (h3.z - 0.5) * 0.42;
                let cj = cos(ang_j);
                let sj = sin(ang_j);
                let axis_d = down_tan * cj + side_tan * sj;
                let perp_d = -down_tan * sj + side_tan * cj;

                let s = dot(rel, axis_d);
                let t = dot(rel, perp_d);
                let n = dot(rel, ng);

                let elong_base = select(
                    mix(1.28, 1.64, r_flow),
                    mix(1.20, 1.50, r_flow),
                    kind >= 0.48
                );
                let elong = mix(1.0, elong_base, s_flow);
                let k_sag = select(
                    mix(0.32, 0.45, h3.x),
                    mix(0.24, 0.36, h3.x),
                    kind >= 0.48
                ) * s_flow;
                let bend = (fract(r_flow * 17.3) - 0.5) * 0.30 * s_flow;
                let curve = (fract(rnd * 131.7) - 0.5) * 0.18 * s_flow;

                let rad_s = max(rad * elong, 0.03);
                let rad_t = max(rad * mix(0.86, 1.05, fract(rnd * 83.7)), 0.03);
                let u_s = s / rad_s;
                let inv_1u2 = 1.0 / (1.0 + u_s * u_s);
                let g_s = u_s - k_sag * inv_1u2;
                let dg_dus = 1.0 + 2.0 * k_sag * u_s * inv_1u2 * inv_1u2;

                // 有机二次弯曲 t_b = t - bend*s - curve*(s^2/rad_s)，打破对称椭圆感
                let t_b = t - bend * s - curve * u_s * s;
                let dtb_ds = -bend - 2.0 * curve * u_s;
                let u_t = t_b / rad_t;
                let u_n = n / max(rad, 0.03);
                let q = g_s * g_s + u_t * u_t + u_n * u_n;

                // 上方柔和漆膜拖拽尾裙（与主体共用精确解析梯度，让 3D 气泡与颗粒自然融进流动漆面）
                let r_ws = max(rad_s * 0.84, 0.03);
                let r_wt = max(rad_t * 0.76, 0.03);
                let u_ws = (s + rad_s * 0.56) / r_ws;
                let u_wt = t_b / r_wt;
                let q_w = u_ws * u_ws + u_wt * u_wt + u_n * u_n;

                let g1 = exp(-q);
                let gw = exp(-q_w);
                if (g1 < 0.002 && gw < 0.004) { continue; }

                // 精确解析切向梯度 ∇_tan q 与 ∇_tan q_w
                let dq_ds = 2.0 * g_s * (dg_dus / rad_s) + 2.0 * u_t * (dtb_ds / rad_t);
                let dq_dt = 2.0 * u_t / rad_t;
                let grad_q_tan = dq_ds * axis_d + dq_dt * perp_d;

                let dqw_ds = 2.0 * u_ws / r_ws + 2.0 * u_wt * (dtb_ds / r_wt);
                let dqw_dt = 2.0 * u_wt / r_wt;
                let grad_qw_tan = dqw_ds * axis_d + dqw_dt * perp_d;

                let amp_mask = mix(0.62, 1.05, fract(rnd * 59.1)) * gain;
                let amp_h = amp_mask * rad;

                let wake_k = select(0.32, 0.22, kind >= 0.48) * s_flow;
                var f_prof: f32 = g1 + wake_k * gw;
                var grad_f: vec3<f32> = (-g1) * grad_q_tan + wake_k * (-gw) * grad_qw_tan;

                if (kind >= 0.48) {
                    // 重力变形气泡鼓包：柔裙漆膜包裹穹顶 (1.14*g1 - 0.14*g1^2)，消除玻璃珠硬圈边
                    let g1_sq = g1 * g1;
                    f_prof = 1.14 * g1 - 0.14 * g1_sq + wake_k * gw;
                    let df_dg1 = 1.14 - 0.28 * g1;
                    grad_f = df_dg1 * (-g1) * grad_q_tan + wake_k * (-gw) * grad_qw_tan;

                    if (kind > 0.92) {
                        // 极偶发微塌小气泡：上壁拉薄处微偏上方的克制浅凹心
                        let s_d = s + rad * 0.16 * s_flow;
                        let r_ps = rad * 0.46 * mix(1.0, 1.24, s_flow);
                        let r_pt = rad * 0.42;
                        let ups = s_d / max(r_ps, 0.02);
                        let upt = t_b / max(r_pt, 0.02);
                        let upn = n / max(rad * 0.46, 0.02);
                        let q_pin = ups * ups + upt * upt + upn * upn;
                        let gp = exp(-q_pin);
                        let dq_pin_ds = 2.0 * ups / max(r_ps, 0.02) + 2.0 * upt * (dtb_ds / max(r_pt, 0.02));
                        let dq_pin_dt = 2.0 * upt / max(r_pt, 0.02);
                        let grad_q_pin = dq_pin_ds * axis_d + dq_pin_dt * perp_d;
                        let pk = mix(0.22, 0.36, h3.x);
                        f_prof -= pk * gp;
                        grad_f -= pk * (-gp) * grad_q_pin;
                        acc_pin = max(acc_pin, clamp(gp * pk * amp_mask * 0.62, 0.0, 1.0));
                    }
                }

                let grad_w = (-4.0 * one_m_u * inv_rmax2) * rel;
                acc_grad += (-amp_h) * (win * grad_f + f_prof * grad_w);
                acc_bump = max(acc_bump, clamp(max(f_prof, 0.0) * amp_mask, 0.0, 1.0));
            }
        }
    }

    let tangent_grad = acc_grad - ng * dot(acc_grad, ng);
    let g_len = length(tangent_grad);
    let max_g = 0.44;
    let clamped_grad = select(tangent_grad, tangent_grad * (max_g / max(g_len, 1e-5)), g_len > max_g);
    return Defect3DResult(clamped_grad, clamp(acc_bump, 0.0, 1.0), clamp(acc_pin, 0.0, 1.0));
}

const MATERIAL_MODEL = MODEL_PAINT;

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let Ng = input.normal;
    let V = input.view;
    let defects = material_coords(input, params, DEFECT_DOMAIN_M);
    let P = defects.p;
    let px_size = defects.footprint;
    let uv = material_coords(input, params, PAINT_REPEAT_M);
    let mat = sample_paint_3d(uv.p, Ng, uv.dx, uv.dy);
    let view_aa = smoothstep(0.06, 0.24, max(dot(Ng, V), 0.0));

    let gx_obj = vec3<f32>(1.0, 0.0, 0.0) - Ng * Ng.x;
    let gz_obj = vec3<f32>(0.0, 0.0, 1.0) - Ng * Ng.z;
    let tu_obj = normalize(select(gx_obj, gz_obj, abs(Ng.x) > 0.99) + vec3<f32>(1e-6, 0.0, 0.0));
    let tv_obj = normalize(cross(Ng, tu_obj));

    // ------------------------------------------------------------------
    // A. 非周期 3D 涂布厚薄与局部密坨/较平流平起伏调制
    // ------------------------------------------------------------------
    let thickness_f = smooth_fbm3(P * 1.85 + vec3<f32>(7.3, 14.2, 5.1));
    let relief_mod = mix(0.74, 1.30, smoothstep(0.22, 0.78, thickness_f));
    let relief_gain = mix(1.0, relief_mod, clamp(MACRO_UNEVEN_AMP, 0.0, 1.0));

    let e_m = 0.008;
    let mh0 = eval_macro_coat_height(P);
    let mhu = eval_macro_coat_height(P + tu_obj * e_m);
    let mhv = eval_macro_coat_height(P + tv_obj * e_m);
    let macro_dn_obj = (tu_obj * ((mh0 - mhu) / e_m) + tv_obj * ((mh0 - mhv) / e_m)) * (0.054 * MACRO_UNEVEN_AMP * view_aa);

    // ------------------------------------------------------------------
    // B. 非周期 3D 稀疏重力流坠漆粒与变形气泡小凸起（偶发骑跨于流挂坨块之上的粗糙廉价工艺细节）
    // ------------------------------------------------------------------
    let d3_md = eval_paint_defects_3d(Ng, P, 9.5, 0.068, vec3<i32>(19, 47, 83), px_size);
    let d3_sm = eval_paint_defects_3d(Ng, P + vec3<f32>(0.37, 0.61, 0.19), 18.5, 0.062, vec3<i32>(107, 29, 61), px_size);
    let d3_dn_obj = (d3_md.grad_obj * 0.33 + d3_sm.grad_obj * 0.22) * SPARSE_3D_AMP * view_aa;
    let d3_bump = clamp((d3_md.bump_mask * 0.85 + d3_sm.bump_mask * 0.68) * SPARSE_3D_AMP * view_aa, 0.0, 1.0);
    let d3_pin = clamp((d3_md.pin_mask * 0.70 + d3_sm.pin_mask * 0.50) * SPARSE_3D_AMP * view_aa, 0.0, 1.0);

    // ------------------------------------------------------------------
    // C. 非周期 3D 轻薄浮尘发哑斑驳与柔和手蹭哑光差
    // ------------------------------------------------------------------
    let w_warp = vec3<f32>(
        smooth_fbm3(P * 1.7 + vec3<f32>(3.1, 12.7, 8.4)) - 0.47,
        smooth_fbm3(P * 1.7 + vec3<f32>(19.2, 4.3, 15.1)) - 0.47,
        smooth_fbm3(P * 1.7 + vec3<f32>(8.9, 21.4, 2.7)) - 0.47,
    ) * 0.38;
    let dust_lo = smooth_fbm3(P * 2.2 + w_warp + vec3<f32>(11.5, 6.2, 19.3));
    let dust_hi = smooth_fbm3(P * 6.8 + w_warp * 1.3 + vec3<f32>(27.1, 9.8, 4.6));
    let dust_patch = smoothstep(0.46, 0.80, dust_lo * 0.68 + dust_hi * 0.32) * WEAR_DUST_AMP;
    let rub_patch = (1.0 - smoothstep(0.24, 0.50, dust_lo)) * WEAR_DUST_AMP;

    let dn_total_obj = mat.dn_obj * relief_gain + macro_dn_obj + d3_dn_obj;
    let N = normalize(Ng + dn_total_obj);

    // 合成最终纯非金属银灰廉价漆 Albedo / Roughness / 物理夹缝与气泡针眼微遮挡
    let total_crevice = clamp(mat.crevice * relief_gain, 0.0, 1.0);
    let total_pin = clamp(mat.bubble_pin + d3_pin, 0.0, 1.0);
    let total_bb = clamp(mat.bead_bubble + d3_bump, 0.0, 1.0);

    var albedo = mat.albedo;
    albedo *= 1.0 - d3_pin * 0.22;
    // 轻薄楼梯间灰尘略微发哑（贴近支架旧防锈漆落灰感）
    let dust_col = srgb_to_linear(vec3<f32>(0.215, 0.216, 0.215));
    albedo = mix(albedo, dust_col, dust_patch * 0.14 * (0.45 + 0.55 * total_crevice));

    var rough = mat.roughness
              - rub_patch * 0.030
              - d3_bump * 0.025
              + dust_patch * 0.095
              + d3_pin * 0.12;
    rough += (relief_gain - 1.0) * 0.016;
    rough = clamp(rough, 0.47, 0.82);

    // ------------------------------------------------------------------
    // D. 纯非金属干哑银灰廉价防锈漆物理着色（零金属光泽，靠漫反射立体明暗 + 极克制低 F0 电介质掠射）
    // ------------------------------------------------------------------
    var surface = material_surface(params, Ng, albedo, rough, N, tu_obj);
    surface.ao = clamp(mat.ao * (1.0 - d3_pin * 0.14), 0.64, 1.0);
    surface.specular_ao = clamp(1.0 - total_crevice * 0.52 * CREVICE_AO_STRENGTH - total_pin * 0.22, 0.50, 1.0);
    surface.specular_mask = 0.74 + 0.05 * total_bb;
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
