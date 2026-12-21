// =========================================================================
// shaders/materials/wood/lacquered_red_handrail.wgsl
// 深枣红/猪肝红厚涂木器漆实木楼梯扶手（醇酸调和漆 + 透漆木纹 + 长期手扶包浆）
//
// 物理制作工艺与使用老化层级：
//   1. wood_grain   : 实木基材细密纵向木纤维束、早晚材起伏与狭长导管微沟（厚涂漆下透出的纤维纹路感）
//   2. leveling     : 厚涂醇酸调和漆流平波纹、手工刷涂起伏与细腻微橘皮表面噪点
//   3. brush_streak : 手工刷涂留下的克制沿纹微痕（辅助纤维方向感而不发金属拉丝感）
//   4. wood_dents   : 非周期 3D 实木浅磕碰凹坑（带微凸受压肩边）、漆面小凹凸与手工打磨宏观波浪不平度
//   5. hand_wear    : 非周期 3D 长期手扶抛光包浆（低粗糙度亮区）与手汗/氧化泛雾（微哑区）
//   6. wood_cracks  : 非周期 3D 顺木纹细微干裂/漆裂与局部老化微龟裂（暗色裂隙芯 + 漆膜卷边法线反光）
//   7. micro_defects: 非周期 3D 日常微划痕、针眼漆坑、漆膜包裹微凸粒、零星浅色微斑与漆面细腻噪点
//
// 宿主精度适配（零修改 src/renderer.rs）：
//   - 法线采用 NORMAL_PACK_SCALE 放大打包进 Rgba8Unorm，兼顾清晰木纹导管斜率与无等高线色带精度
//   - Albedo 在 fs_bake 中按 sRGB 编码存储并在 fs_main 解回线性，避免深枣红暗部 G/B 通道截断量化
// =========================================================================

// #include "core/noise.wgsl"
// #include "core/pbr.wgsl"

// ==========================================
// 可调核心参数（方便后期合并前按实拍图微调）
// ==========================================
const BASE_PAINT_SRGB: vec3<f32> = vec3<f32>(0.422, 0.135, 0.150); // 猪肝红/深枣红基准漆色 (sRGB，沉稳略冷旧褐红调)
const BASE_ROUGHNESS: f32 = 0.210;         // 漆膜基础半亮～亮光粗糙度 (0.12 ~ 0.36)
const TILE_SCALE: f32 = 0.88;              // 三平面平铺密度
const NORMAL_PACK_SCALE: f32 = 5.0;        // 漆面法线 8-bit 放大打包系数（最大坡度 ±0.20 ≈ ±11.3°，等效 ~10.3-bit）

const GRAIN_HEIGHT_AMP: f32 = 0.44;        // 透漆实木细密纤维束与导管微沟起伏强度
const LEVELING_AMP: f32 = 0.72;            // 厚涂漆膜液态流平波浪与橘皮不平度强度（自然起伏不发疙瘩）
const BRUSH_SLOPE_AMP: f32 = 0.12;         // 纵向克制毛刷微槽强度
const DENT_AMP: f32 = 0.44;                // 3D 实木浅磕碰凹坑与漆面小凹凸法线偏折强度
const MACRO_WARP_AMP: f32 = 0.24;          // 手工打磨/木坯宏观缓起伏与跨纹微浪不平度
const WEAR_AMOUNT: f32 = 0.84;             // 长期手扶抛光 vs 局部泛雾粗糙度对比
const CRACK_AMOUNT: f32 = 0.92;            // 实木顺纹微裂痕与局部漆膜老化微裂纹强度
const SCRATCH_AMOUNT: f32 = 0.42;          // 日常细微划痕强度
const DEFECT_AMOUNT: f32 = 0.96;           // 漆面针眼凹坑、微凸粒、浅色斑点与浮尘强度
const SURFACE_GRAIN_AMP: f32 = 0.92;       // 漆膜细腻表面微颗粒噪点与微橘皮粗糙噪点强度

struct Uniforms {
    resolution: vec2<f32>,
    time: f32,
    delta_time: f32,
    mouse: vec4<f32>,
    frame: u32,
    zoom: f32,
    quat: vec4<f32>,
};

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var paint_tex: texture_2d<f32>;
@group(0) @binding(2) var paint_sampler: sampler;
@group(0) @binding(3) var paint_normal_tex: texture_2d<f32>;
@group(0) @binding(4) var paint_aniso_tex: texture_2d<f32>;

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
// 1. 无缝周期各向异性工艺场与 MRT 烘焙（2048×2048 + 12 级 Mipmap）
// ==========================================

fn linear_to_srgb(c: vec3<f32>) -> vec3<f32> {
    return pow(clamp(c, vec3<f32>(0.0), vec3<f32>(1.0)), vec3<f32>(1.0 / 2.2));
}

fn wrap_cell_2d(cell: vec2<f32>, period: vec2<f32>) -> vec2<f32> {
    return cell - period * floor(cell / period);
}

// 支持非等比整数周期 (period.x, period.y) 的无缝平滑噪声（用于纵向木纹与刷痕）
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

// 1) 实木基材透漆木纹纤维与狭长导管微沟（紧致细密的直纹硬木纤维丝 + 短促断续微导管孔）
// 返回 vec3(height_delta, pore_depth, fiber_tone)
fn eval_wood_grain(uv: vec2<f32>) -> vec3<f32> {
    // 克制自然的实木年轮走向微弯曲（整数周期保证严格无缝平铺）
    let bend_lo = (tile_fbm_aniso(uv + vec2<f32>(0.17, 0.43), vec2<f32>(2.0, 5.0)) - 0.5) * 0.017;
    let bend_hi = (tile_noise_aniso(uv + vec2<f32>(0.71, 0.29), vec2<f32>(5.0, 16.0)) - 0.5) * 0.004;
    let g_uv = vec2<f32>(uv.x, uv.y + bend_lo + bend_hi);

    // 早晚材柔和宽带与紧致交织的硬木纤维束
    let ring_wave = tile_fbm_aniso(g_uv + vec2<f32>(0.31, 0.11), vec2<f32>(2.0, 22.0)) - 0.5;
    let early_band = smoothstep(0.22, 0.78, ring_wave + 0.5);

    // 多尺度紧密排列的实木纵向纤维丝（在亮区呈清晰发丝级实木肌理，在暗部透出温润纤维感）
    let fiber_coarse = tile_noise_aniso(g_uv + vec2<f32>(0.23, 0.51), vec2<f32>(8.0, 112.0)) - 0.5;
    let fiber_mid = tile_noise_aniso(g_uv + vec2<f32>(0.61, 0.23), vec2<f32>(16.0, 236.0)) - 0.5;
    let fiber_fine = tile_noise_aniso(g_uv + vec2<f32>(0.19, 0.79), vec2<f32>(32.0, 448.0)) - 0.5;
    // 紧致细密的脊状木纤维丝，强化实木特有的干爽纤维纹路感
    let ridge_fiber1 = (1.0 - abs(tile_noise_aniso(g_uv + vec2<f32>(0.37, 0.89), vec2<f32>(12.0, 260.0)) * 2.0 - 1.0)) - 0.5;
    let ridge_fiber2 = (1.0 - abs(tile_noise_aniso(g_uv + vec2<f32>(0.73, 0.14), vec2<f32>(24.0, 420.0)) * 2.0 - 1.0)) - 0.5;

    // 紧致短促的硬木微导管凹沟：窄等值线凹槽 + 较密轴向断续门控，杜绝宽波带胶感
    let v1 = tile_noise_aniso(g_uv + vec2<f32>(0.47, 0.37), vec2<f32>(14.0, 192.0));
    let dash1 = smoothstep(0.36, 0.78, tile_noise_aniso(g_uv + vec2<f32>(0.13, 0.59), vec2<f32>(30.0, 56.0)));
    let groove1 = (1.0 - smoothstep(0.0, 0.105, abs(v1 - 0.5))) * dash1 * (0.35 + 0.65 * early_band);

    let v2 = tile_noise_aniso(g_uv + vec2<f32>(0.83, 0.67), vec2<f32>(28.0, 384.0));
    let dash2 = smoothstep(0.38, 0.80, tile_noise_aniso(g_uv + vec2<f32>(0.53, 0.17), vec2<f32>(52.0, 96.0)));
    let groove2 = (1.0 - smoothstep(0.0, 0.115, abs(v2 - 0.5))) * dash2 * (0.45 + 0.55 * early_band);

    // 细碎断续木纤维短孔（贴近实拍高光带中的针尖级导管纹理）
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

    // 中低频厚漆自流平波纹（自然打散生硬几何高光而不显发疙瘩）
    let coat_wave = tile_fbm(uv + warp + vec2<f32>(0.21, 0.53), 5.0) - 0.47;
    let peel_med = tile_noise(uv + warp * 1.3 + vec2<f32>(0.73, 0.29), 14.0) - 0.5;
    let peel_fine = tile_noise(uv + warp * 1.5 + vec2<f32>(0.39, 0.81), 34.0) - 0.5;
    // 细腻漆面微橘皮与细颗粒微凹凸（提供真实摄影级表面微噪点肌理）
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

struct BakeOutput {
    @location(0) albedo_rough: vec4<f32>,
    @location(1) normal_height: vec4<f32>,
    @location(2) aniso_data: vec4<f32>,
};

@fragment
fn fs_bake(in: VertexOutput) -> BakeOutput {
    let uv = in.uv;
    let grain = eval_wood_grain(uv);
    let lv = eval_paint_leveling(uv);
    let brush = eval_brush_streaks(uv);
    let h = 0.5 + grain.x + lv + brush.x;

    // 中心差分求平滑精确的漆面与透漆木纹斜率（eps ≈ 1.0 texel @ 2048，精准解析细密木纤维与微颗粒）
    let eps = 0.00050;
    let hx = paint_surface_height(uv + vec2<f32>(eps, 0.0)) - paint_surface_height(uv - vec2<f32>(eps, 0.0));
    let hy = paint_surface_height(uv + vec2<f32>(0.0, eps)) - paint_surface_height(uv - vec2<f32>(0.0, eps));
    let normal_scale = 0.0118;
    let nx = clamp(-hx / (2.0 * eps) * normal_scale, -0.45, 0.45);
    let ny = clamp(-hy / (2.0 * eps) * normal_scale, -0.45, 0.45);

    // 厚涂深枣红/猪肝红调和漆色底 + 含蓄木纤维色阶与多频细腻表面噪点
    let coat_n = tile_fbm(uv + vec2<f32>(0.29, 0.61), 4.0) - 0.47;
    let streak_col_n = tile_noise_aniso(uv + vec2<f32>(0.43, 0.17), vec2<f32>(10.0, 148.0)) - 0.5;
    let surf_grain1 = tile_noise(uv + vec2<f32>(0.17, 0.83), 140.0) - 0.5;
    let surf_grain2 = tile_noise(uv + vec2<f32>(0.63, 0.27), 320.0) - 0.5;
    let surf_grain3 = tile_noise(uv + vec2<f32>(0.39, 0.51), 580.0) - 0.5;
    let surf_noise = surf_grain1 * 0.42 + surf_grain2 * 0.36 + surf_grain3 * 0.22;

    let warm_shift = vec3<f32>(1.0 + coat_n * 0.036, 1.0 - coat_n * 0.014, 1.0 - coat_n * 0.022);
    let pore_ao = 1.0 - grain.y * 0.075;

    var col_lin = srgb_to_linear(BASE_PAINT_SRGB) * warm_shift;
    col_lin *= (1.0 + coat_n * 0.058 + grain.z * 0.032 + streak_col_n * 0.018 + surf_noise * 0.078 * SURFACE_GRAIN_AMP) * pore_ao;

    // 基础漆膜粗糙度（导管沟底与微颗粒噪点略哑，厚涂自流平区域圆润光亮）
    let micro_r = (surf_grain1 * 0.052 + surf_grain2 * 0.044 + surf_grain3 * 0.034) * SURFACE_GRAIN_AMP;
    let rough = clamp(BASE_ROUGHNESS + grain.y * 0.105 + abs(grain.z) * 0.020 + brush.y * 0.016 + coat_n * 0.042 + micro_r, 0.11, 0.64);

    // 关键精度保护：sRGB 编码存储暗枣红 Albedo，避免 Rgba8Unorm 线性量化色带
    let albedo_srgb_packed = linear_to_srgb(col_lin);
    let aniso_strength = clamp(0.18 + brush.y * 0.34 + grain.y * 0.32, 0.0, 1.0);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(albedo_srgb_packed, rough);
    out.normal_height = vec4<f32>(
        clamp(nx * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        clamp(ny * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        1.0,
        clamp(h, 0.0, 1.0)
    );
    out.aniso_data = vec4<f32>(1.0, 0.5, aniso_strength, pore_ao);
    return out;
}

// ==========================================
// 2. 统一单材质球预览 + 3D 非周期实木磕坑、包浆与使用微痕
// ==========================================

struct SampledPaint {
    albedo: vec3<f32>,
    roughness: f32,
    dn_obj: vec3<f32>,
    aniso_strength: f32,
    pore_ao: f32,
    tangent_u_obj: vec3<f32>,
};

// 链式法则精确三平面采样：
//   - Z/Y 面统一沿实木扶手主轴 (+X) 连续流动，消除正/顶/底/背面交界错向
//   - ±X 端面模拟实木横截面厚涂漆膜（方向性纤维自然收束为柔和漆膜流平，彻底消除旋转时 90° 交叉网格感）
fn sample_handrail_3d(p: vec3<f32>, nrot: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> SampledPaint {
    let w_raw = pow(abs(nrot), vec3<f32>(12.0));
    let w = w_raw / max(w_raw.x + w_raw.y + w_raw.z, 0.0001);

    let uv_x1 = vec2<f32>(p.z, p.y);
    let dx_x1 = vec2<f32>(dpx.z, dpx.y);
    let dy_x1 = vec2<f32>(dpy.z, dpy.y);
    let uv_x2 = vec2<f32>(p.y, p.z);
    let dx_x2 = vec2<f32>(dpx.y, dpx.z);
    let dy_x2 = vec2<f32>(dpy.y, dpy.z);

    let uv_y = vec2<f32>(p.x, p.z);
    let dx_y = vec2<f32>(dpx.x, dpx.z);
    let dy_y = vec2<f32>(dpy.x, dpy.z);

    let uv_z = vec2<f32>(p.x, p.y);
    let dx_z = vec2<f32>(dpx.x, dpx.y);
    let dy_z = vec2<f32>(dpy.x, dpy.y);

    let ar_x = 0.5 * (
        textureSampleGrad(paint_tex, paint_sampler, uv_x1, dx_x1, dy_x1) +
        textureSampleGrad(paint_tex, paint_sampler, uv_x2, dx_x2, dy_x2)
    );
    let ar_y = textureSampleGrad(paint_tex, paint_sampler, uv_y, dx_y, dy_y);
    let ar_z = textureSampleGrad(paint_tex, paint_sampler, uv_z, dx_z, dy_z);
    let ar = ar_x * w.x + ar_y * w.y + ar_z * w.z;

    let nh_x1 = textureSampleGrad(paint_normal_tex, paint_sampler, uv_x1, dx_x1, dy_x1);
    let nh_x2 = textureSampleGrad(paint_normal_tex, paint_sampler, uv_x2, dx_x2, dy_x2);
    let nh_y = textureSampleGrad(paint_normal_tex, paint_sampler, uv_y, dx_y, dy_y);
    let nh_z = textureSampleGrad(paint_normal_tex, paint_sampler, uv_z, dx_z, dy_z);

    let ad_y = textureSampleGrad(paint_aniso_tex, paint_sampler, uv_y, dx_y, dy_y);
    let ad_z = textureSampleGrad(paint_aniso_tex, paint_sampler, uv_z, dx_z, dy_z);
    let aniso_yz = ad_y.b * w.y + ad_z.b * w.z;
    let pore_ao = mix(1.0, ad_y.a * (w.y / max(w.y + w.z, 0.0001)) + ad_z.a * (w.z / max(w.y + w.z, 0.0001)), 1.0 - w.x);

    let s_x1 = (nh_x1.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;
    let s_x2 = (nh_x2.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;
    let s_y = (nh_y.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;
    let s_z = (nh_z.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;

    // 物体空间各轴在球面切平面上的精确梯度投影（无极点奇异性）
    let gx_obj = vec3<f32>(1.0, 0.0, 0.0) - nrot * nrot.x;
    let gy_obj = vec3<f32>(0.0, 1.0, 0.0) - nrot * nrot.y;
    let gz_obj = vec3<f32>(0.0, 0.0, 1.0) - nrot * nrot.z;

    // ±X 端面各向同性混合保留漆膜流平起伏，减弱横向条纹冲突
    let dn_x = ((gz_obj * s_x1.x + gy_obj * s_x1.y) + (gy_obj * s_x2.x + gz_obj * s_x2.y)) * 0.42;
    let dn_y = gx_obj * s_y.x + gz_obj * s_y.y;
    let dn_z = gx_obj * s_z.x + gy_obj * s_z.y;
    let dn_obj = dn_x * w.x + dn_y * w.y + dn_z * w.z;

    // 沿木纹主轴 (+X) 的平滑切线基：仅在 ±X 极点回落至有效正交切线，避免 (±X, ±Z) 45° 处与 gz_obj 线性抵消
    let tu_fallback = select(gz_obj, gy_obj, length(gz_obj) < 0.1);
    let tu_obj = select(gx_obj, tu_fallback, abs(nrot.x) > 0.995);
    let tu_norm = normalize(tu_obj + vec3<f32>(1e-5, 0.0, 0.0));

    let albedo_lin = srgb_to_linear(clamp(ar.rgb, vec3<f32>(0.0), vec3<f32>(1.0)));
    return SampledPaint(albedo_lin, ar.a, dn_obj, aniso_yz, pore_ao, tu_norm);
}

// 4) 非周期 3D 实木浅磕碰凹坑与漆面小凹凸（解析梯度 + 紧支集 C1 截断 + 受压微凸肩边）
struct DentResult {
    grad_obj: vec3<f32>,
    depth: f32,
};

fn eval_wood_dents_3d(nrot: vec3<f32>, scale: f32, prob: f32, seed: vec3<f32>) -> DentResult {
    let p = nrot * scale;
    let i = floor(p);
    let f = fract(p);

    // 紧支集截断半径 r_max = 1.15 < 1.21（3×3×3 邻域最小边界距离），确保深度与解析梯度在边界处 C1 平滑归零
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

                let center = off + dh_hash33(cell + seed + vec3<f32>(17.3, 41.9, 9.7)) * 0.58 + 0.21;
                let rel = f - center;
                let u_cut = dot(rel, rel) * inv_rmax2;
                if (u_cut >= 1.0) { continue; }
                let one_m_u = 1.0 - u_cut;
                let win = one_m_u * one_m_u;

                // 随机旋转椭圆形变（模拟柔和真实的实木浅磕痕与轻微漆面小凹凸，避免发硬锤纹）
                let rad = mix(0.24, 0.46, pow(fract(rnd * 37.3), 1.15));
                let ang = fract(rnd * 67.9) * 3.1415926;
                let ca = cos(ang);
                let sa = sin(ang);
                let rx = rel.x * ca - rel.y * sa;
                let ry = rel.x * sa + rel.y * ca;
                let sx = mix(0.68, 1.08, fract(rnd * 43.7));
                let sy = mix(0.88, 1.55, fract(rnd * 83.1));
                let sz = mix(0.82, 1.12, fract(rnd * 29.3));

                let rel_s = vec3<f32>(rx * sx, ry * sy, rel.z * sz);
                let r2 = dot(rel_s, rel_s);
                let inv_rad2 = 1.0 / (rad * rad);
                let g1 = exp(-r2 * inv_rad2);
                if (g1 < 0.0015) { continue; }

                // ~76% 浅磕碰凹坑（带克制受压隆起肩边），~24% 厚漆/木节微凸起
                let is_bump = fract(rnd * 113.7) > 0.76;
                let sign_pol = select(-1.0, 0.56, is_bump);
                let rim_k = select(0.14, 0.0, is_bump);
                let g2 = exp(-r2 * (0.48 * inv_rad2));
                let f_prof = g1 - rim_k * g2;

                let amp = mix(0.42, 0.96, fract(rnd * 59.7));
                // 链式法则精确解析梯度：d(r2)/d(rel) = 2 * d_vec
                let gx_rot = rx * (sx * sx);
                let gy_rot = ry * (sy * sy);
                let d_vec = vec3<f32>(
                    gx_rot * ca + gy_rot * sa,
                    -gx_rot * sa + gy_rot * ca,
                    rel.z * (sz * sz)
                );
                // h = sign_pol * amp * f_prof * win  =>  -∇h = -sign_pol * amp * (win * ∇f_prof + f_prof * ∇win)
                let grad_f = (-2.0 * inv_rad2 * (g1 - rim_k * 0.48 * g2)) * d_vec;
                let grad_w = (-4.0 * one_m_u * inv_rmax2) * rel;
                acc_grad += (-sign_pol * amp) * (win * grad_f + f_prof * grad_w);
                if (!is_bump) {
                    acc_depth += amp * max(f_prof, 0.0) * win;
                }
            }
        }
    }

    // 投影到球面切平面
    let tangent_grad = acc_grad - nrot * dot(acc_grad, nrot);
    return DentResult(tangent_grad, clamp(acc_depth, 0.0, 1.0));
}

// 4b) 手工木坯打磨与厚漆涂装宏观/中观不平度高度场（3D 非周期，自然打弯高光）
fn eval_macro_uneven_height(nrot: vec3<f32>) -> f32 {
    let w = vec3<f32>(
        noise3(nrot * 2.2 + vec3<f32>(1.7, 5.3, 9.1)) - 0.5,
        noise3(nrot * 2.2 + vec3<f32>(8.4, 2.1, 4.6)) - 0.5,
        noise3(nrot * 2.2 + vec3<f32>(3.9, 7.8, 1.3)) - 0.5,
    ) * 0.36;
    let broad = fbm3(nrot * 2.5 + w + vec3<f32>(3.1, 8.7, 5.2)) - 0.47;
    // 局部跨木纹/斜向手磨波纹（复刻实拍图左下与中左高光带里的手工作业微起伏）
    let ripple_gate = smoothstep(0.30, 0.74, noise3(nrot * 2.2 + vec3<f32>(14.2, 6.7, 19.3)));
    let ripple = (noise3(vec3<f32>(nrot.x * 8.2, nrot.y * 4.2, nrot.z * 4.2) + w * 1.8 + vec3<f32>(11.5, 2.9, 7.4)) - 0.5) * ripple_gate;
    // 中高频局部漆膜流挂厚薄微起伏
    let swell = (fbm3(nrot * 6.4 + w * 1.1 + vec3<f32>(21.3, 13.7, 4.9)) - 0.47) * 0.44;
    return broad * 0.62 + ripple * 0.44 + swell * 0.34;
}

// 5) 非周期实木顺纹微裂痕与局部漆膜老化细裂纹（曲折路径 + 暗色裂隙芯 + 双侧漆膜卷边法线）
struct CrackEval {
    core: f32,
    lip: f32,
    grad: vec2<f32>,
};

fn eval_wood_crack_layer(
    uv: vec2<f32>,
    cells: vec2<f32>,
    prob: f32,
    seed: vec2<f32>,
    angle_spread: f32,
    w_min: f32,
    w_max: f32,
    jagged: f32,
    px_uv: f32
) -> CrackEval {
    let p = uv * cells;
    let i = floor(p);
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

    // 多频曲折自然裂纹轨迹（两端渐缩收尖，打破生硬直线感）
    let ph1 = dh_hash21(i + seed + vec2<f32>(13.1, 37.9)) * 6.2831853;
    let ph2 = dh_hash21(i + seed + vec2<f32>(41.7, 23.3)) * 6.2831853;
    let ph3 = dh_hash21(i + seed + vec2<f32>(67.3, 9.7)) * 6.2831853;
    let bend = (sin(local.x * 7.5 + ph1) * 0.55
              + sin(local.x * 19.0 + ph2) * 0.30
              + sin(local.x * 39.0 + ph3) * 0.15) * jagged;
    let signed_perp = local.y - off - bend;
    let d_perp = abs(signed_perp);

    // 沿裂纹长度的自然宽窄起伏与两端收尖
    let tip_taper = 1.0 - smoothstep(0.35, 1.0, d_along);
    let width_mod = (0.62 + 0.38 * sin(local.x * 13.0 + ph2)) * (0.28 + 0.72 * tip_taper);
    let px_cell = px_uv * max(cells.x, cells.y);
    let w_base = mix(w_min, w_max, pow(fract(r * 53.7), 1.25)) * width_mod;
    let w_eff = max(w_base, px_cell * 0.72);
    let aa_gain = clamp(w_base / w_eff, 0.0, 1.0) * (1.0 - smoothstep(0.055, 0.165, px_cell));
    if (aa_gain < 0.002) { return CrackEval(0.0, 0.0, vec2<f32>(0.0)); }

    let core = exp(-(d_perp * d_perp) / max(w_eff * w_eff, 1e-6)) * tip_taper * aa_gain;
    let w_lip = w_eff * 2.45;
    let lip_env = exp(-(d_perp * d_perp) / max(w_lip * w_lip, 1e-6)) * tip_taper * aa_gain;
    let weight = 0.55 + 0.45 * dh_hash21(i + seed + vec2<f32>(71.3, 15.1));

    // 双侧向裂隙中心凹陷倾斜的法线梯度（按非等比 cells 比例精确映射回 UV 切空间）
    let slope = clamp(-signed_perp / max(w_lip * 0.62, 0.004), -2.0, 2.0) * lip_env * weight;
    let g_rot = vec2<f32>(sa * (cells.x / max(cells.y, 1.0)), ca) * slope;
    return CrackEval(core * weight, lip_env * weight, g_rot);
}

fn eval_wood_cracks_face(uv: vec2<f32>, px_uv: f32, is_endcap: bool) -> CrackEval {
    // 顺木纹狭长干裂/漆膜微裂（沿 U 轴拉长，局部自然出现，近看与全图均可辨认）
    let c1 = eval_wood_crack_layer(
        uv,
        select(vec2<f32>(4.0, 14.0), vec2<f32>(10.0, 10.0), is_endcap),
        select(0.26, 0.14, is_endcap),
        vec2<f32>(17.3, 31.7),
        select(0.16, 2.8, is_endcap),
        0.0085, 0.0185,
        0.036,
        px_uv
    );
    // 细密短小老化漆膜微裂（轻微斜向曲折）
    let c2 = eval_wood_crack_layer(
        uv + vec2<f32>(0.37, 0.61),
        select(vec2<f32>(8.0, 22.0), vec2<f32>(16.0, 16.0), is_endcap),
        select(0.20, 0.12, is_endcap),
        vec2<f32>(53.9, 11.2),
        select(0.45, 3.14, is_endcap),
        0.0070, 0.0155,
        0.048,
        px_uv
    );
    let core = clamp(c1.core * 0.98 + c2.core * 0.74, 0.0, 1.0);
    let lip = clamp(c1.lip * 0.92 + c2.lip * 0.70, 0.0, 1.0);
    let grad = clamp(c1.grad * 1.10 + c2.grad * 0.82, vec2<f32>(-2.0), vec2<f32>(2.0));
    return CrackEval(core, lip, grad);
}

// 6) 非周期细微划痕（2D 旋转法线梯度 + 按单元像素足迹能量守恒抗锯齿）
struct ScratchEval {
    mask: f32,
    grad: vec2<f32>,
};

fn eval_handrail_scratch(uv: vec2<f32>, cells: f32, prob: f32, seed: vec2<f32>, angle_spread: f32, px_cell: f32) -> ScratchEval {
    let p = uv * cells;
    let i = floor(p);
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
    let signed_perp = (local.y - off - curve);
    let d_perp = abs(signed_perp);

    let w_base = mix(0.008, 0.017, fract(r * 47.3));
    let w_eff = max(w_base, px_cell * 0.65);
    let aa_gain = clamp(w_base / w_eff, 0.0, 1.0) * (1.0 - smoothstep(0.045, 0.145, px_cell));
    if (aa_gain < 0.002) { return ScratchEval(0.0, vec2<f32>(0.0)); }

    let along_fade = 1.0 - smoothstep(0.55, 1.0, d_along);
    let line = exp(-(d_perp * d_perp) / (w_eff * w_eff)) * along_fade;
    let weight = 0.45 + 0.55 * dh_hash21(i + seed + vec2<f32>(61.7, 9.3));
    let mask = line * weight * aa_gain;
    let slope = clamp(-signed_perp / max(w_eff, 0.005), -1.5, 1.5) * mask;
    return ScratchEval(mask, vec2<f32>(sa, ca) * slope);
}

fn eval_scratches_face(uv: vec2<f32>, px_uv: f32) -> ScratchEval {
    let sc1 = eval_handrail_scratch(uv, 10.0, 0.34, vec2<f32>(5.2, 13.9), 0.75, px_uv * 10.0);
    let sc2 = eval_handrail_scratch(uv, 20.0, 0.26, vec2<f32>(29.1, 4.6), 1.40, px_uv * 20.0);
    let sc3 = eval_handrail_scratch(uv, 32.0, 0.18, vec2<f32>(43.7, 19.2), 3.14, px_uv * 32.0);
    let m = clamp(sc1.mask * 0.85 + sc2.mask * 0.70 + sc3.mask * 0.55, 0.0, 1.0);
    let g = sc1.grad + sc2.grad * 0.8 + sc3.grad * 0.6;
    return ScratchEval(m, clamp(g, vec2<f32>(-1.5), vec2<f32>(1.5)));
}

// 7) 稀疏针眼漆坑 / 漆泡微凸 / 浅色微尘漆点（带像素足迹能量守恒抗锯齿）
struct MicroSpot {
    mask: f32,
    grad_obj: vec3<f32>,
    rnd: f32,
};

fn eval_sparse_spot_3d(nrot: vec3<f32>, scale: f32, prob: f32, r_min: f32, r_max: f32, seed: vec3<f32>, px_size: f32) -> MicroSpot {
    let p = nrot * scale;
    let i = floor(p);
    let f = fract(p);
    let rnd = dh_hash31(i + seed);
    if (rnd > prob) { return MicroSpot(0.0, vec3<f32>(0.0), 0.0); }

    let center = dh_hash33(i + seed + vec3<f32>(13.7, 29.1, 7.3)) * 0.54 + 0.23;
    let rel = f - center;
    let rad = mix(r_min, r_max, pow(fract(rnd * 73.1), 1.3));
    let px_cell = px_size * scale;
    let rad_eff = max(rad, px_cell * 0.85);
    let ratio = clamp(rad / rad_eff, 0.0, 1.0);
    let aa_gain = ratio * ratio * (1.0 - smoothstep(0.16, 0.44, px_cell));
    if (aa_gain < 0.004) { return MicroSpot(0.0, vec3<f32>(0.0), 0.0); }

    let d = length(rel);
    let mask = (1.0 - smoothstep(rad_eff * 0.30, rad_eff, d)) * aa_gain;
    let dir = rel / max(d, 0.0001);
    let rim_prof = (1.0 - smoothstep(0.0, rad_eff, d)) * smoothstep(0.0, rad_eff * 0.45, d);
    let grad = (dir - nrot * dot(dir, nrot)) * rim_prof * aa_gain;
    return MicroSpot(mask, grad, fract(rnd * 97.3));
}

// 柔和楼梯间窗光/长条柔光箱反射环境（让透漆木纹、流平波纹与浅磕坑自然显形）
fn rect_soft_light(rd: vec3<f32>, dir: vec3<f32>, up_hint: vec3<f32>, half_size: vec2<f32>, feather: f32) -> f32 {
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

    let p1 = rect_soft_light(rd, vec3<f32>(0.46, 0.65, 0.60), vec3<f32>(0.0, 1.0, 0.0), vec2<f32>(0.46, 0.24), feather);
    let s1_dir = normalize(vec3<f32>(0.46, 0.65, 0.60));
    let lobe1 = pow(max(dot(rd, s1_dir), 0.0), max(2.8, 30.0 * pow(1.0 - rough, 2.1)));
    col += vec3<f32>(1.52, 1.54, 1.62) * (p1 * 0.48 + lobe1 * 0.86) * panel_gain;

    let p2 = rect_soft_light(rd, vec3<f32>(-0.74, 0.42, 0.50), vec3<f32>(0.0, 1.0, 0.0), vec2<f32>(0.28, 0.30), feather * 1.35);
    let s2_dir = normalize(vec3<f32>(-0.74, 0.42, 0.50));
    let lobe2 = pow(max(dot(rd, s2_dir), 0.0), max(2.0, 18.0 * pow(1.0 - rough, 1.9)));
    col += vec3<f32>(0.76, 0.82, 0.92) * (p2 * 0.48 + lobe2 * 0.62) * panel_gain;

    let s3_dir = normalize(vec3<f32>(0.02, 0.95, 0.30));
    let lobe3 = pow(max(dot(rd, s3_dir), 0.0), max(1.4, 8.5 * pow(1.0 - rough, 1.7)));
    col += vec3<f32>(0.58, 0.59, 0.63) * lobe3;

    return col;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let aspect = u.resolution.x / u.resolution.y;
    let ndc = in.uv * 2.0 - 1.0;
    let p = vec2<f32>(ndc.x * aspect, ndc.y);

    // 与 Refabricate 全库完全一致的影棚相机与视角
    let ro = vec3<f32>(0.0, 0.22, 2.75) * max(u.zoom, 0.45);
    let cw = normalize(-ro);
    let cu = normalize(cross(cw, vec3<f32>(0.0, 1.0, 0.0)));
    let cv = cross(cu, cw);
    let rd = normalize(p.x * cu + p.y * cv + 2.1 * cw);

    // 统一影棚灰渐变背景 + 底部接触阴影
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

    // 在 uniform control flow 中计算所有偏导数，确保 Naga/wgpu 与硬件 Mipmap 100% 兼容
    let p_obj = Nrot * TILE_SCALE;
    let dpx = dpdx(p_obj);
    let dpy = dpdy(p_obj);
    let px_size = max(length(dpdx(Nrot)), length(dpdy(Nrot)));

    if (hit && t > 0.0) {
        let V = -rd;
        let q_inv = vec4<f32>(-u.quat.xyz, u.quat.w);

        let mat = sample_handrail_3d(p_obj, Nrot, dpx, dpy);
        let view_aa = smoothstep(0.08, 0.26, max(dot(Ng, V), 0.0));

        // 物体空间切线基逆旋回世界空间：保证任意四元数旋转下法线、刷痕高光与划痕严格跟手
        let dn_baked_w = quat_rotate(q_inv, mat.dn_obj);
        let Tu_raw = quat_rotate(q_inv, mat.tangent_u_obj);
        let Tu = normalize((Tu_raw - Ng * dot(Tu_raw, Ng)) + vec3<f32>(1e-5, 0.0, 0.0));

        // ------------------------------------------------------------------
        // A. 非周期 3D 实木浅磕碰凹坑、小凹凸 + 手工打磨/涂装宏观波浪不平度
        // ------------------------------------------------------------------
        let w_dent = (1.0 - smoothstep(0.08, 0.28, px_size * 3.5)) * view_aa;
        let w_dent_fine = (1.0 - smoothstep(0.12, 0.42, px_size * 14.0)) * view_aa;
        let dent1 = eval_wood_dents_3d(Nrot, 3.3, 0.30, vec3<f32>(5.3, 17.1, 11.7));
        let dent2 = eval_wood_dents_3d(Nrot + vec3<f32>(0.37, 0.19, 0.61), 7.4, 0.26, vec3<f32>(29.4, 7.8, 21.3));
        let dent3 = eval_wood_dents_3d(Nrot + vec3<f32>(0.63, 0.41, 0.27), 15.0, 0.22, vec3<f32>(47.1, 19.3, 8.9));
        let dent_grad_obj = (dent1.grad_obj * 0.135 + dent2.grad_obj * 0.075) * DENT_AMP * w_dent
                          + dent3.grad_obj * (0.042 * DENT_AMP * w_dent_fine);

        // 手磨木坯宏观缓起伏 + 局部涂装横斜波纹不平度
        let e_m = 0.008;
        let tv_obj = normalize(cross(Nrot, mat.tangent_u_obj));
        let mw_0 = eval_macro_uneven_height(Nrot);
        let mw_u = eval_macro_uneven_height(normalize(Nrot + mat.tangent_u_obj * e_m));
        let mw_v = eval_macro_uneven_height(normalize(Nrot + tv_obj * e_m));
        let macro_dn_obj = (mat.tangent_u_obj * ((mw_0 - mw_u) / e_m) + tv_obj * ((mw_0 - mw_v) / e_m)) * MACRO_WARP_AMP * 0.078 * view_aa;

        let dent_w = quat_rotate(q_inv, dent_grad_obj + macro_dn_obj);

        // ------------------------------------------------------------------
        // B. 非周期 3D 长期手扶抛光包浆 vs 手汗/氧化泛雾 + 漆面细腻 3D 表面噪点
        // ------------------------------------------------------------------
        let w_warp = vec3<f32>(
            fbm3(Nrot * 1.4 + vec3<f32>(4.1, 11.3, 2.7)) - 0.47,
            fbm3(Nrot * 1.4 + vec3<f32>(17.9, 3.2, 8.4)) - 0.47,
            fbm3(Nrot * 1.4 + vec3<f32>(7.6, 5.8, 15.1)) - 0.47,
        ) * 0.35;
        let polish_n = fbm3(Nrot * 1.85 + w_warp + vec3<f32>(13.2, 6.4, 19.7));
        let haze_mid = fbm3(Nrot * 4.6 + w_warp * 1.2 + vec3<f32>(27.5, 9.1, 4.3));
        let wear_field = smoothstep(0.32, 0.70, polish_n * 0.70 + haze_mid * 0.30);

        // 非周期 3D 漆膜微噪点（中频斑驳 + 高频细腻表面微颗粒，随距离平滑抗锯齿）
        let w_gn1 = 1.0 - smoothstep(0.16, 0.52, px_size * 34.0);
        let w_gn2 = 1.0 - smoothstep(0.16, 0.52, px_size * 110.0);
        let w_gn3 = 1.0 - smoothstep(0.16, 0.52, px_size * 240.0);
        let grain3_lo = (noise3(Nrot * 34.0 + vec3<f32>(9.3, 21.7, 4.1)) - 0.5) * w_gn1;
        let grain3_md = (noise3(Nrot * 110.0 + vec3<f32>(37.1, 12.9, 53.7)) - 0.5) * w_gn2;
        let grain3_hi = (noise3(Nrot * 240.0 + vec3<f32>(61.7, 29.4, 17.3)) - 0.5) * w_gn3;
        let surf_noise_3d = (grain3_lo * 0.40 + grain3_md * 0.36 + grain3_hi * 0.24) * SURFACE_GRAIN_AMP;

        // 手扶区更光滑油润 (-0.075)，泛雾/氧化区更偏缎面哑光 (+0.155)
        let dent_depth_all = clamp(dent1.depth * 0.60 + dent2.depth * 0.42 + dent3.depth * 0.28, 0.0, 1.0);
        var rough = mat.roughness + mix(-0.075, 0.155, wear_field) * WEAR_AMOUNT + surf_noise_3d * 0.088 + dent_depth_all * 0.026;
        var albedo = mat.albedo * (1.0 + surf_noise_3d * 0.072);
        // 浅磕坑凹底有轻微积尘与微暗阴影，泛雾区轻微降低色彩饱和度并偏灰粉褐
        albedo *= 1.0 - dent_depth_all * 0.036;
        let haze_tint = srgb_to_linear(vec3<f32>(0.44, 0.180, 0.194));
        albedo = mix(albedo, haze_tint, wear_field * WEAR_AMOUNT * 0.16);

        // ------------------------------------------------------------------
        // C. 非周期顺纹小裂痕、老化漆裂与细微划痕（三平面平滑混合 + 2D 旋转法线梯度 + 每层足迹 AA）
        // ------------------------------------------------------------------
        let px_uv = px_size * TILE_SCALE;
        let ws_raw = pow(abs(Nrot), vec3<f32>(12.0));
        let ws = ws_raw / max(ws_raw.x + ws_raw.y + ws_raw.z, 0.0001);
        let gx_s = vec3<f32>(1.0, 0.0, 0.0) - Nrot * Nrot.x;
        let gy_s = vec3<f32>(0.0, 1.0, 0.0) - Nrot * Nrot.y;
        let gz_s = vec3<f32>(0.0, 0.0, 1.0) - Nrot * Nrot.z;

        // 局部老化裂纹分布门控（避免整球均匀布满裂纹，使小裂痕自然聚落于局部旧漆区）
        let crack_patch = smoothstep(0.36, 0.72, fbm3(Nrot * 2.6 + vec3<f32>(31.4, 7.2, 18.9)));

        var scr_m_acc: f32 = 0.0;
        var scr_dn_obj = vec3<f32>(0.0);
        var crk_core_acc: f32 = 0.0;
        var crk_lip_acc: f32 = 0.0;
        var crk_dn_obj = vec3<f32>(0.0);

        if (ws.x > 0.01) {
            let uv_sx = vec2<f32>(p_obj.z, p_obj.y);
            let sx_sc = eval_scratches_face(uv_sx, px_uv);
            scr_m_acc += sx_sc.mask * ws.x;
            scr_dn_obj += (gz_s * sx_sc.grad.x + gy_s * sx_sc.grad.y) * ws.x;

            let sx_crk = eval_wood_cracks_face(uv_sx, px_uv, true);
            crk_core_acc += sx_crk.core * ws.x;
            crk_lip_acc += sx_crk.lip * ws.x;
            crk_dn_obj += (gz_s * sx_crk.grad.x + gy_s * sx_crk.grad.y) * ws.x;
        }
        if (ws.y > 0.01) {
            let uv_sy = vec2<f32>(p_obj.x, p_obj.z);
            let sy_sc = eval_scratches_face(uv_sy, px_uv);
            scr_m_acc += sy_sc.mask * ws.y;
            scr_dn_obj += (gx_s * sy_sc.grad.x + gz_s * sy_sc.grad.y) * ws.y;

            let sy_crk = eval_wood_cracks_face(uv_sy, px_uv, false);
            crk_core_acc += sy_crk.core * ws.y;
            crk_lip_acc += sy_crk.lip * ws.y;
            crk_dn_obj += (gx_s * sy_crk.grad.x + gz_s * sy_crk.grad.y) * ws.y;
        }
        if (ws.z > 0.01) {
            let uv_sz = vec2<f32>(p_obj.x, p_obj.y);
            let sz_sc = eval_scratches_face(uv_sz, px_uv);
            scr_m_acc += sz_sc.mask * ws.z;
            scr_dn_obj += (gx_s * sz_sc.grad.x + gy_s * sz_sc.grad.y) * ws.z;

            let sz_crk = eval_wood_cracks_face(uv_sz, px_uv, false);
            crk_core_acc += sz_crk.core * ws.z;
            crk_lip_acc += sz_crk.lip * ws.z;
            crk_dn_obj += (gx_s * sz_crk.grad.x + gy_s * sz_crk.grad.y) * ws.z;
        }
        let scratch_m = clamp(scr_m_acc, 0.0, 1.0) * view_aa * SCRATCH_AMOUNT;
        let scratch_dn_w = quat_rotate(q_inv, scr_dn_obj * (0.090 * view_aa * SCRATCH_AMOUNT));

        let crack_gate = (0.40 + 0.60 * crack_patch) * view_aa * CRACK_AMOUNT;
        let crack_core = clamp(crk_core_acc, 0.0, 1.0) * crack_gate;
        let crack_lip = clamp(crk_lip_acc, 0.0, 1.0) * crack_gate;
        let crack_dn_w = quat_rotate(q_inv, crk_dn_obj * (0.29 * crack_gate));

        // 裂隙内部显深暗木影与极高哑光粗糙度，裂口微边略带旧漆发灰感
        albedo *= 1.0 - crack_core * 0.80;
        let crack_edge_col = srgb_to_linear(vec3<f32>(0.29, 0.100, 0.112));
        albedo = mix(albedo, crack_edge_col, clamp(crack_lip - crack_core, 0.0, 1.0) * 0.38);
        rough = clamp(rough + crack_core * 0.66 + crack_lip * 0.16 + scratch_m * 0.30, 0.13, 0.89);

        // 醇酸漆微刮痕处轻微发白泛粉（参考图右下方细划痕质感）
        let craze_col = srgb_to_linear(vec3<f32>(0.56, 0.27, 0.285));
        albedo = mix(albedo, craze_col, scratch_m * 0.24);

        // ------------------------------------------------------------------
        // D. 针眼漆坑、漆面微粒凸点、零星浅色小斑点与细腻微尘噪点
        // ------------------------------------------------------------------
        let pit1 = eval_sparse_spot_3d(Nrot, 18.0, 0.095, 0.044, 0.092, vec3<f32>(11.7, 37.3, 19.1), px_size);
        let pit2 = eval_sparse_spot_3d(Nrot, 44.0, 0.088, 0.046, 0.098, vec3<f32>(63.5, 14.9, 27.7), px_size);
        let pit_m = clamp((pit1.mask * 1.0 + pit2.mask * 0.86) * view_aa * DEFECT_AMOUNT, 0.0, 1.0);
        albedo *= 1.0 - pit_m * 0.80;
        rough = mix(rough, 0.88, pit_m);

        // 漆膜包裹的小颗粒微凸（参考图右侧与中下部偶尔可见的细小漆泡/尘粒）
        let nib1 = eval_sparse_spot_3d(Nrot, 24.0, 0.082, 0.048, 0.100, vec3<f32>(53.1, 7.9, 41.2), px_size);
        let nib2 = eval_sparse_spot_3d(Nrot, 56.0, 0.088, 0.048, 0.096, vec3<f32>(23.7, 61.3, 15.9), px_size);

        // 零星墙漆浅色微斑点、微粉红漆点与细微浮尘噪点（复刻参考图中右侧分散的小浅点与细腻微尘）
        let fleck = eval_sparse_spot_3d(Nrot, 34.0, 0.082, 0.036, 0.074, vec3<f32>(71.3, 19.7, 3.3), px_size);
        let fleck_m = fleck.mask * view_aa * DEFECT_AMOUNT;
        let fleck_col = mix(
            srgb_to_linear(vec3<f32>(0.78, 0.74, 0.71)),
            srgb_to_linear(vec3<f32>(0.84, 0.34, 0.42)),
            step(0.74, fleck.rnd)
        );
        albedo = mix(albedo, fleck_col, fleck_m * 0.74);
        rough = mix(rough, 0.68, fleck_m * 0.58);

        let dust = eval_sparse_spot_3d(Nrot, 88.0, 0.135, 0.044, 0.092, vec3<f32>(41.2, 19.7, 7.3), px_size);
        let dust_m = dust.mask * view_aa * DEFECT_AMOUNT;
        albedo = mix(albedo, srgb_to_linear(vec3<f32>(0.74, 0.71, 0.69)), dust_m * 0.45);
        rough = mix(rough, 0.64, dust_m * 0.38);

        let micro_speck = eval_sparse_spot_3d(Nrot, 155.0, 0.145, 0.055, 0.115, vec3<f32>(87.4, 33.1, 59.2), px_size);
        let speck_m = micro_speck.mask * view_aa * DEFECT_AMOUNT;
        let speck_col = select(
            srgb_to_linear(vec3<f32>(0.24, 0.075, 0.085)),
            srgb_to_linear(vec3<f32>(0.68, 0.62, 0.60)),
            micro_speck.rnd > 0.42
        );
        albedo = mix(albedo, speck_col, speck_m * 0.38);
        rough = mix(rough, 0.72, speck_m * 0.30);

        let defect_dn_w = quat_rotate(
            q_inv,
            (-pit1.grad_obj * 0.62 - pit2.grad_obj * 0.46 + nib1.grad_obj * 0.42 + nib2.grad_obj * 0.30) * view_aa * DEFECT_AMOUNT
        );

        // 合成最终世界法线与切线帧（沿木纹轴向）
        let N = normalize(Ng + dn_baked_w + dent_w + crack_dn_w + defect_dn_w + scratch_dn_w);
        let T_s = normalize((Tu - N * dot(Tu, N)) + vec3<f32>(1e-5, 0.0, 0.0));
        let B_s = normalize(cross(N, T_s));

        // ------------------------------------------------------------------
        // E. 物理着色：清漆介质高光为主 + 极克制微各向异性（由真实木纤维法线而非假拉丝驱动高光质感）
        // ------------------------------------------------------------------
        let aniso = clamp(mat.aniso_strength * 0.09 * (1.0 - scratch_m * 0.5), 0.01, 0.11);
        let key_dir = vec3<f32>(0.50, 0.67, 0.60);
        let fill_dir = vec3<f32>(-0.80, 0.38, 0.42);

        var shaded = eval_aniso_ggx(N, T_s, B_s, V, key_dir, vec3<f32>(2.05, 2.02, 1.98), albedo, rough, aniso);
        shaded += eval_aniso_ggx(N, T_s, B_s, V, fill_dir, vec3<f32>(0.82, 0.88, 0.96), albedo, rough, aniso * 0.85);

        let R = reflect(-V, N);
        let NdotV = clamp(dot(N, V), 0.001, 1.0);
        // 醇酸树脂清漆面反射：主宽光泽 + 细腻清漆锐利层（还原厚漆润泽感同时凸显木纹、凹凸与微裂）
        let f_coat = 0.045 + (max((1.0 - rough) * 0.92 + 0.06, 0.045) - 0.045) * pow(max(1.0 - NdotV, 0.0), 5.0);
        let coat_rough = clamp(rough * 0.68, 0.075, 0.44);
        let env_spec = mix(handrail_env_color(R, rough), handrail_env_color(R, coat_rough), 0.48);
        let env_diff = handrail_env_color(N, 1.0);

        shaded += env_spec * f_coat * (1.0 - rough * 0.30) * 1.24;
        shaded += albedo * env_diff * 0.65 * mat.pore_ao;
        shaded += albedo * vec3<f32>(0.18, 0.165, 0.155) * max(-Ng.y, 0.0) * 0.45;

        let rim = pow(1.0 - clamp(dot(Ng, V), 0.0, 1.0), 3.0);
        shaded += vec3<f32>(0.072, 0.076, 0.085) * rim;
        col = shaded;
    }

    return vec4<f32>(aces_tonemap(col), 1.0);
}
