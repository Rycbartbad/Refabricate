// materials/fabric/jersey_cloth.wgsl — 深灰佳积布（Single Jersey 纬编针织 + 热压定型）
// 接入通用预览场景（2048×2048 MRT 完整 PBR 烘焙 + 12 级 Mipmap + 16× 各向异性过滤，消除摩尔纹）
//
// 制作工艺 → 物理建模：
//   1. 纺丝加捻：多股超细长丝平行微纹理，高光沿纱线纵向拉长
//   2. 圆机纬编成型：紧密咬合的 V 字形线圈（左斜臂 / 右斜臂 ±28° 切线方向）
//   3. 热压贴合与高温辊压定型：线圈顶部呈压扁高原截面（平滑低粗糙度），凹谷深陷哑光
//   4. 染整、压痕与静电微尘：轻微横列染整色差、微弱定型压痕、极稀疏浮尘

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
var cloth_tex: texture_2d<f32>;
@group(0) @binding(2)
var cloth_sampler: sampler;
@group(0) @binding(3)
var cloth_normal_tex: texture_2d<f32>;
@group(0) @binding(4)
var cloth_aniso_tex: texture_2d<f32>;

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
// 1. 佳积布 MRT 无缝烘焙（2048×2048 + 12 级 Mipmap）
// ==========================================

const WALES: f32 = 96.0;    // 纵行数量（每线圈 ~21px，保证 2048 贴图锐利清晰）
const COURSES: f32 = 96.0;  // 横列数量（整数保证无缝平铺）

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

struct BakeOutput {
    @location(0) albedo_rough: vec4<f32>,
    @location(1) normal_height: vec4<f32>,
    @location(2) aniso_data: vec4<f32>,
};

@fragment
fn fs_bake(in: VertexOutput) -> BakeOutput {
    let uv = in.uv;
    let j = eval_single_jersey(uv);

    // 深炭黑分散染料底色 + 横列/纵行微弱染整吸色差
    var col = srgb_to_linear(vec3<f32>(0.125, 0.122, 0.118));
    col *= 0.94 + 0.12 * j.course_id;
    col *= 0.96 + 0.08 * j.wale_id;
    // 凹谷阴影 + 多股长丝微明暗
    col *= mix(0.68, 1.04, j.ao);
    col *= 0.96 + 0.08 * j.fiber_twist * j.loop_mask;

    // 干爽哑光织物粗糙度（大尺度磨损与稀疏浮尘移到 fs_main 3D 非周期空间计算，避免平铺重复点阵）
    let sparkle = tile_noise(uv + vec2<f32>(0.31, 0.83), 256.0);
    let glint = smoothstep(0.78, 0.96, sparkle) * 0.16;
    let rough_top = 0.66 - (j.fiber_twist - 0.5) * 0.06 - glint;
    let rough = clamp(mix(0.86, rough_top, j.loop_mask), 0.38, 0.94);

    let t_normal = normalize(vec3<f32>(j.slope.x, j.slope.y, 1.0));
    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(col, rough);
    out.normal_height = vec4<f32>(t_normal * 0.5 + 0.5, j.height);
    out.aniso_data = vec4<f32>(j.fiber_dir * 0.5 + 0.5, j.loop_mask, j.ao);
    return out;
}

// ==========================================
// 2. 通用材质球预览场景（与 terrazzo_*.png 一致的影棚材质球 + MRT 12 级 Mipmap）
// ==========================================

struct Material {
    albedo: vec3<f32>,
    roughness: f32,
    normal_ts: vec3<f32>,
    fiber_dir: vec2<f32>,
    aniso_mask: f32,
    ao: f32,
};

fn sample_cloth_3d(p: vec3<f32>, n: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> Material {
    let w = pow(abs(n), vec3<f32>(10.0));
    let weights = w / (w.x + w.y + w.z);

    let ar = textureSampleGrad(cloth_tex, cloth_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(cloth_tex, cloth_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(cloth_tex, cloth_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
    let nh = textureSampleGrad(cloth_normal_tex, cloth_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(cloth_normal_tex, cloth_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(cloth_normal_tex, cloth_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
    let ad = textureSampleGrad(cloth_aniso_tex, cloth_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(cloth_aniso_tex, cloth_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(cloth_aniso_tex, cloth_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;

    let n_ts = normalize(nh.xyz * 2.0 - 1.0);
    let dir_raw = ad.xy * 2.0 - 1.0;
    let f_dir = dir_raw / max(length(dir_raw), 0.0001);
    return Material(ar.rgb, ar.a, n_ts, f_dir, ad.b, ad.a);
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

    // 影棚灰渐变背景 + 底部接触阴影（与水磨石 preview 保持完全一致）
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

    // 在 uniform control flow 中计算偏导数，供硬件 12 级 Mipmap 与各向异性过滤使用
    let tile = 2.45;
    let p_obj = Nrot * tile;
    let dpx = dpdx(p_obj);
    let dpy = dpdy(p_obj);

    if (hit && t > 0.0) {
        let V = -rd;
        var mat = sample_cloth_3d(p_obj, Nrot, dpx, dpy);

        // 非周期 3D 球面空间的大尺度自然摩擦磨损（光泽差 + 轻微磨亮发泛）与细密静电浮尘
        let wear3 = fbm3(Nrot * 2.1 + vec3<f32>(4.7, 12.1, 2.3));
        let wear_m3 = smoothstep(0.40, 0.58, wear3);
        mat.roughness = clamp(mat.roughness - wear_m3 * 0.14, 0.28, 0.94);
        mat.albedo *= 1.0 + wear_m3 * 0.12;
        mat.aniso_mask = clamp(mat.aniso_mask + wear_m3 * 0.18, 0.0, 1.0);

        let dust_p = Nrot * 135.0;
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

        let up_ref = select(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(0.0, 0.0, 1.0), abs(Ng.y) > 0.99);
        let T = normalize(cross(up_ref, Ng));
        let B = cross(Ng, T);
        let N = normalize(T * mat.normal_ts.x + B * mat.normal_ts.y + Ng * mat.normal_ts.z);
        let T_s = normalize(T * mat.fiber_dir.x + B * mat.fiber_dir.y);
        let B_s = normalize(cross(N, T_s));

        let key_dir = vec3<f32>(0.62, 0.72, 0.60);
        let fill_dir = vec3<f32>(-0.85, 0.35, 0.30);
        var shaded = eval_aniso_ggx(N, T_s, B_s, V, key_dir, vec3<f32>(2.45, 2.30, 2.08), mat.albedo, mat.roughness, 0.60);
        shaded += eval_aniso_ggx(N, T_s, B_s, V, fill_dir, vec3<f32>(0.75, 0.88, 1.05), mat.albedo, mat.roughness, 0.48);

        // 织物微纤维 Sheen 掠射绒光
        let NdotV = max(dot(N, V), 0.001);
        let LdotN_k = max(dot(Ng, normalize(key_dir)), 0.0);
        let sheen = pow(1.0 - NdotV, 3.0) * mat.aniso_mask * (0.35 + 0.65 * LdotN_k);
        shaded += vec3<f32>(0.22, 0.215, 0.205) * sheen * mat.ao;

        let R = reflect(-V, N);
        let f_ibl = 0.04 + (max((1.0 - mat.roughness) * 0.68 + 0.12, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
        shaded += studio_env_color(R, mat.roughness) * f_ibl * (1.0 - mat.roughness * 0.58) * 0.85 * mat.ao;
        shaded += mat.albedo * studio_env_color(N, 1.0) * 0.55 * mat.ao;
        shaded += mat.albedo * vec3<f32>(0.16, 0.15, 0.14) * max(-Ng.y, 0.0) * 0.45;

        let rim = pow(1.0 - max(dot(Ng, V), 0.0), 3.0);
        shaded += vec3<f32>(0.08, 0.085, 0.095) * rim;
        col = shaded;
    }

    return vec4<f32>(aces_tonemap(col), 1.0);
}
