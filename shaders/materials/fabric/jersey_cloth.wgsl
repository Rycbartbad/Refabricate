// #include "core/material.wgsl"
// materials/fabric/jersey_cloth.wgsl — 深灰佳积布（Single Jersey 纬编针织 + 热压定型）
// 接入通用预览场景（2048×2048 MRT 完整 PBR 烘焙 + 12 级 Mipmap + 16× 各向异性过滤，消除摩尔纹）
//
// 制作工艺 → 物理建模：
//   1. 纺丝加捻：多股超细长丝平行微纹理，高光沿纱线纵向拉长
//   2. 圆机纬编成型：紧密咬合的 V 字形线圈（左斜臂 / 右斜臂 ±28° 切线方向）
//   3. 热压贴合与高温辊压定型：线圈顶部呈压扁高原截面（平滑低粗糙度），凹谷深陷哑光
//   4. 染整、压痕与静电微尘：轻微横列染整色差、微弱定型压痕、极稀疏浮尘

@group(0) @binding(1)
var cloth_tex: texture_2d<f32>;
@group(0) @binding(2)
var cloth_sampler: sampler;
@group(0) @binding(3)
var cloth_normal_tex: texture_2d<f32>;
@group(0) @binding(4)
var cloth_aniso_tex: texture_2d<f32>;

// #include "core/noise.wgsl"

const WALES: f32 = 96.0;    // 纵行数量（每线圈 ~21px，保证 2048 贴图锐利清晰）
const COURSES: f32 = 96.0;  // 横列数量（整数保证无缝平铺）
const STITCH_PITCH_M = 0.001;
const WEAR_REPEAT_M = 0.480; // 大尺度磨损低频查表周期（米，避免 96mm 平铺重复且运行时零 fbm3）

// 计算点到线段的最短距离与切线参数，用于构造真实 V 字针织线圈臂
struct SegHit {
    dist: f32,
    t: f32,
    side: f32, // 有符号侧向偏移（用于解析法线与长丝捻度）
    dir: vec2<f32>,
};

fn seg_dist(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>) -> SegHit {
    let ab = b - a;
    let len_ab = max(length(ab), 0.0001);
    let dir = ab / len_ab;
    let t = clamp(dot(p - a, ab) / (len_ab * len_ab), 0.0, 1.0);
    let proj = a + ab * t;
    let diff = p - proj;
    let perp = vec2<f32>(-dir.y, dir.x);
    return SegHit(length(diff), t, dot(diff, perp), dir);
}

struct JerseyEval {
    height: f32,
    slope: vec2<f32>,
    fiber_dir: vec2<f32>,
    loop_mask: f32,
    ao: f32,
    course_id: f32,
    wale_id: f32,
    fiber_twist: f32,
};

fn s_max(a: f32, b: f32, k: f32) -> f32 {
    let h = clamp(0.5 + 0.5 * (a - b) / max(k, 0.0001), 0.0, 1.0);
    return mix(b, a, h) + k * h * (1.0 - h);
}

fn eval_single_jersey(uv: vec2<f32>) -> JerseyEval {
    // 极微弱织机张力偏移（严控在 0.02 线圈内，杜绝大尺度摩尔纹）
    let warp_off = vec2<f32>(
        tile_noise(uv + vec2<f32>(0.13, 0.41), 6.0) - 0.5,
        tile_noise(uv + vec2<f32>(0.67, 0.29), 6.0) - 0.5,
    ) * 0.0002;
    let q = fract(uv + warp_off);

    let g = q * vec2<f32>(WALES, COURSES);
    let cell = floor(g);
    let f = fract(g);

    // 连续平滑场（smooth-max 融合左右斜臂与上下邻行，饱满圆润、零生硬切线、零水波纹）
    var field_h: f32 = 0.0;
    var sum_w: f32 = 0.0001;
    var acc_dir = vec2<f32>(0.0);
    var acc_slope = vec2<f32>(0.0);
    var acc_twist: f32 = 0.0;
    var acc_course: f32 = 0.0;
    var acc_wale: f32 = 0.0;

    for (var dy: i32 = -1; dy <= 1; dy++) {
        for (var dx: i32 = -1; dx <= 1; dx++) {
            let off = vec2<f32>(f32(dx), f32(dy));
            let nc = wrap_cell(cell + off, WALES);
            let rnd2 = dh_hash22(nc + vec2<f32>(7.3, 19.1));
            let rnd_h = dh_hash21(nc + vec2<f32>(31.7, 5.3));
            let c_r = dh_hash21(vec2<f32>(nc.y, 13.7));
            let w_r = dh_hash21(vec2<f32>(nc.x, 29.1));

            let jitter = (rnd2 - 0.5) * vec2<f32>(0.08, 0.07);
            let lp = (f - off) - jitter;
            let r_leg = 0.315 + (rnd_h - 0.5) * 0.035; // 饱满粗实的针织纱线截面
            let h_gain = 0.92 + 0.16 * rnd_h;
            let row_shift = ((nc.y - 2.0 * floor(nc.y * 0.5)) - 0.5) * 0.05;

            let left_a = vec2<f32>(0.18 + row_shift, 0.02);
            let left_b = vec2<f32>(0.42 + row_shift, 0.98);
            let right_a = vec2<f32>(0.82 + row_shift, 0.02);
            let right_b = vec2<f32>(0.58 + row_shift, 0.98);

            let sl = seg_dist(lp, left_a, left_b);
            let sr = seg_dist(lp, right_a, right_b);

            let arch_l = pow(max(sin(clamp(sl.t, 0.0, 1.0) * 3.14159265), 0.0), 0.32);
            let arch_r = pow(max(sin(clamp(sr.t, 0.0, 1.0) * 3.14159265), 0.0), 0.32);

            let dl_n = clamp(sl.dist / r_leg, 0.0, 1.0);
            let dr_n = clamp(sr.dist / r_leg, 0.0, 1.0);
            let hl = pow(max(1.0 - dl_n * dl_n, 0.0), 0.42) * arch_l * h_gain;
            let hr = pow(max(1.0 - dr_n * dr_n, 0.0), 0.42) * arch_r * h_gain;

            // 左臂贡献（解析法线 + 多股平行螺旋细丝）
            if (hl > 0.001) {
                let w = pow(hl, 4.0);
                let perp_l = vec2<f32>(-sl.dir.y, sl.dir.x);
                let side_ln = clamp(sl.side / r_leg, -1.0, 1.0);
                let fil_l = sin((sl.side / r_leg) * 28.0 + sl.t * 4.2 + (c_r + w_r) * 6.28);
                let slope_l = perp_l * (-side_ln * 0.58 - fil_l * 0.09);
                field_h = s_max(field_h, hl, 0.08);
                sum_w += w;
                acc_dir += sl.dir * w;
                acc_slope += slope_l * w;
                acc_twist += (fil_l * 0.5 + 0.5) * w;
                acc_course += c_r * w;
                acc_wale += w_r * w;
            }
            // 右臂贡献（解析法线 + 多股平行螺旋细丝）
            if (hr > 0.001) {
                let w = pow(hr, 4.0);
                let perp_r = vec2<f32>(-sr.dir.y, sr.dir.x);
                let side_rn = clamp(sr.side / r_leg, -1.0, 1.0);
                let fil_r = sin((sr.side / r_leg) * 28.0 - sr.t * 4.2 + (c_r + w_r) * 6.28);
                let slope_r = perp_r * (-side_rn * 0.58 - fil_r * 0.09);
                field_h = s_max(field_h, hr, 0.08);
                sum_w += w;
                acc_dir += sr.dir * w;
                acc_slope += slope_r * w;
                acc_twist += (fil_r * 0.5 + 0.5) * w;
                acc_course += c_r * w;
                acc_wale += w_r * w;
            }
        }
    }

    let h = clamp(max(field_h, 0.22), 0.0, 1.0);
    let ao = mix(0.64, 1.0, smoothstep(0.18, 0.74, h));
    let loop_mask = smoothstep(0.28, 0.68, h);
    let fiber_dir = normalize(acc_dir / sum_w + vec2<f32>(0.0, 0.0001));
    let slope = (acc_slope / sum_w) * loop_mask;
    let fiber_twist = acc_twist / sum_w;
    let course_rnd = acc_course / sum_w;
    let wale_rnd = acc_wale / sum_w;

    return JerseyEval(h, slope, fiber_dir, loop_mask, ao, course_rnd, wale_rnd, fiber_twist);
}

// #include "core/bake.wgsl"

@fragment
fn fs_bake(@location(0) uv: vec2<f32>) -> BakeOutput {
    let j = eval_single_jersey(uv);

    // 深炭黑分散染料底色 + 横列/纵行微弱染整吸色差
    var col = srgb_to_linear(vec3<f32>(0.125, 0.122, 0.118));
    col *= 0.94 + 0.12 * j.course_id;
    col *= 0.96 + 0.08 * j.wale_id;
    // 凹谷阴影 + 多股长丝微明暗
    col *= mix(0.68, 1.04, j.ao);
    col *= 0.96 + 0.08 * j.fiber_twist * j.loop_mask;

    // 干爽哑光织物粗糙度（大尺度磨损写入 normal_height.a 低频查表，稀疏浮尘由运行时单次哈希生成）
    let sparkle = tile_noise(uv + vec2<f32>(0.31, 0.83), 256.0);
    let glint = smoothstep(0.78, 0.96, sparkle) * 0.16;
    let rough_top = 0.66 - (j.fiber_twist - 0.5) * 0.06 - glint;
    let rough = clamp(mix(0.86, rough_top, j.loop_mask), 0.38, 0.94);

    let t_normal = normalize(vec3<f32>(j.slope.x, j.slope.y, 1.0));
    // 利用法线贴图闲置的 alpha 通道预烘焙大尺度磨损噪声场（匹配 3D fbm3 方差分布）
    let wear_macro = clamp(0.47 + (tile_fbm(vec2<f32>(uv.x, 1.0 - uv.y) + vec2<f32>(0.19, 0.43), 4.0) - 0.47) * 0.78, 0.0, 1.0);
    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(col, rough);
    out.normal_height = vec4<f32>(t_normal * 0.5 + 0.5, wear_macro);
    // Double angle keeps opposite fiber directions equivalent during mip filtering.
    let d = j.fiber_dir;
    let axis = vec2<f32>(d.x * d.x - d.y * d.y, 2.0 * d.x * d.y);
    out.aniso_data = vec4<f32>(axis * 0.5 + 0.5, j.loop_mask, j.ao);
    return out;
}

struct Material {
    albedo: vec3<f32>,
    roughness: f32,
    normal_obj: vec3<f32>,
    fiber_obj: vec3<f32>,
    aniso_mask: f32,
    ao: f32,
    wear: f32,
};

fn fiber_axis(encoded: vec2<f32>) -> vec2<f32> {
    let d = encoded * 2.0 - 1.0;
    let a = 0.5 * atan2(d.y, d.x);
    return vec2<f32>(cos(a), sin(a));
}

fn sample_cloth_3d(p: vec3<f32>, n: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> Material {
    let w_raw = pow(abs(n), vec3<f32>(10.0));
    let w_norm = w_raw / max(w_raw.x + w_raw.y + w_raw.z, 0.0001);
    let w_cut = w_norm * smoothstep(vec3<f32>(0.0001), vec3<f32>(0.001), w_norm);
    let weights = w_cut / max(w_cut.x + w_cut.y + w_cut.z, 0.0001);

    let m_ratio = (STITCH_PITCH_M * WALES) / WEAR_REPEAT_M;
    let mp = p * m_ratio;
    let mdx = dpx * m_ratio;
    let mdy = dpy * m_ratio;

    var ar = vec4<f32>(0.0);
    var ad = vec4<f32>(0.0);
    var sx = vec2<f32>(0.0);
    var sy = vec2<f32>(0.0);
    var sz = vec2<f32>(0.0);
    var fx = vec2<f32>(0.0);
    var fy = vec2<f32>(0.0);
    var fz = vec2<f32>(0.0);
    var wear: f32 = 0.0;

    if (weights.x > 0.0) {
        ar += textureSampleGrad(cloth_tex, cloth_sampler, p.zy, dpx.zy, dpy.zy) * weights.x;
        let nx = textureSampleGrad(cloth_normal_tex, cloth_sampler, p.zy, dpx.zy, dpy.zy).xyz * 2.0 - 1.0;
        sx = nx.xy / max(nx.z, 0.01);
        let ax = textureSampleGrad(cloth_aniso_tex, cloth_sampler, p.zy, dpx.zy, dpy.zy);
        ad += ax * weights.x;
        fx = fiber_axis(ax.xy);
        wear += textureSampleGrad(cloth_normal_tex, cloth_sampler, mp.zy + vec2<f32>(0.17, 0.31), mdx.zy, mdy.zy).a * weights.x;
    }
    if (weights.y > 0.0) {
        ar += textureSampleGrad(cloth_tex, cloth_sampler, p.xz, dpx.xz, dpy.xz) * weights.y;
        let ny = textureSampleGrad(cloth_normal_tex, cloth_sampler, p.xz, dpx.xz, dpy.xz).xyz * 2.0 - 1.0;
        sy = ny.xy / max(ny.z, 0.01);
        let ay = textureSampleGrad(cloth_aniso_tex, cloth_sampler, p.xz, dpx.xz, dpy.xz);
        ad += ay * weights.y;
        fy = fiber_axis(ay.xy);
        wear += textureSampleGrad(cloth_normal_tex, cloth_sampler, mp.xz + vec2<f32>(0.43, 0.19), mdx.xz, mdy.xz).a * weights.y;
    }
    if (weights.z > 0.0) {
        ar += textureSampleGrad(cloth_tex, cloth_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
        let nz = textureSampleGrad(cloth_normal_tex, cloth_sampler, p.xy, dpx.xy, dpy.xy).xyz * 2.0 - 1.0;
        sz = nz.xy / max(nz.z, 0.01);
        let az = textureSampleGrad(cloth_aniso_tex, cloth_sampler, p.xy, dpx.xy, dpy.xy);
        ad += az * weights.z;
        fz = fiber_axis(az.xy);
        wear += textureSampleGrad(cloth_normal_tex, cloth_sampler, mp.xy, mdx.xy, mdy.xy).a * weights.z;
    }

    let slope = plane_vector(sx, sy, sz, weights);
    let normal = normalize(n + (slope - n * dot(n, slope)));
    let fiber = plane_vector(fx, fy, fz, weights);
    return Material(ar.rgb, ar.a, normal, surface_tangent(normal, fiber), ad.b, ad.a, wear);
}

const MATERIAL_MODEL = MODEL_FABRIC;

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let Ng = input.normal;
    let uv = material_coords(input, params, STITCH_PITCH_M * WALES);
    var mat = sample_cloth_3d(uv.p, Ng, uv.dx, uv.dy);
    let P = material_coords(input, params, 0.24).p;

    // 低频烘焙磨损查表（零 fbm3）+ 单次哈希稀疏 3D 静电浮尘（96.2% 像素跳过）
    let wear_m3 = smoothstep(0.40, 0.58, mat.wear);
    mat.roughness = clamp(mat.roughness - wear_m3 * 0.14, 0.28, 0.94);
    mat.albedo *= 1.0 + wear_m3 * 0.12;
    mat.aniso_mask = clamp(mat.aniso_mask + wear_m3 * 0.18, 0.0, 1.0);

    let dust_p = P * 135.0;
    let di3 = floor(dust_p);
    let df3 = fract(dust_p);
    let d_rnd3 = dh_hash31(di3 + vec3<f32>(41.2, 19.7, 7.3));
    if (d_rnd3 > 0.962) {
        let dc3 = dh_hash33(di3 + vec3<f32>(7.3, 29.1, 13.7)) * 0.5 + 0.25;
        let dr3 = mix(0.085, 0.160, fract(d_rnd3 * 173.1));
        let dm3 = 1.0 - smoothstep(dr3 * 0.35, dr3, length(df3 - dc3));
        // 幂律随机亮度：多数偏暗灰隐匿于绒面中，少数受光较亮
        let b_rnd = fract(d_rnd3 * 97.3 + 0.17);
        let dust_bri = mix(0.28, 0.92, pow(b_rnd, 1.4));
        let dust_alpha = mix(0.20, 0.72, pow(fract(d_rnd3 * 53.1), 1.3));
        mat.albedo = mix(mat.albedo, srgb_to_linear(vec3<f32>(0.78, 0.76, 0.72) * dust_bri), dm3 * dust_alpha);
    }

    let N = normalize(mat.normal_obj);
    let T_s = normalize(mat.fiber_obj);
    var surface = material_surface(params, Ng, mat.albedo, mat.roughness, N, T_s);
    surface.ao = mat.ao;
    surface.anisotropy = 0.60;
    surface.sheen = mat.aniso_mask;
    return surface;
}
