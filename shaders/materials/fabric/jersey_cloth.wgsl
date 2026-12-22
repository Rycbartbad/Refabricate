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
fn fs_bake(@location(0) uv: vec2<f32>) -> BakeOutput {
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
    // Double angle keeps opposite fiber directions equivalent during mip filtering.
    let d = j.fiber_dir;
    let axis = vec2<f32>(d.x * d.x - d.y * d.y, 2.0 * d.x * d.y);
    out.aniso_data = vec4<f32>(axis * 0.5 + 0.5, j.loop_mask, j.ao);
    return out;
}

// ==========================================
// 2. 通用材质球预览场景（与 terrazzo_*.png 一致的影棚材质球 + MRT 12 级 Mipmap）
// ==========================================

struct Material {
    albedo: vec3<f32>,
    roughness: f32,
    normal_obj: vec3<f32>,
    fiber_obj: vec3<f32>,
    aniso_mask: f32,
    ao: f32,
};

fn fiber_axis(encoded: vec2<f32>) -> vec2<f32> {
    let d = encoded * 2.0 - 1.0;
    let a = 0.5 * atan2(d.y, d.x);
    return vec2<f32>(cos(a), sin(a));
}

fn sample_cloth_3d(p: vec3<f32>, n: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> Material {
    let w = pow(abs(n), vec3<f32>(10.0));
    let weights = w / (w.x + w.y + w.z);

    let ar = textureSampleGrad(cloth_tex, cloth_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(cloth_tex, cloth_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(cloth_tex, cloth_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
    let normal = projected_normal(cloth_normal_tex, cloth_sampler, p, dpx, dpy, n, weights, 1.0);
    let x = textureSampleGrad(cloth_aniso_tex, cloth_sampler, p.zy, dpx.zy, dpy.zy);
    let y = textureSampleGrad(cloth_aniso_tex, cloth_sampler, p.xz, dpx.xz, dpy.xz);
    let z = textureSampleGrad(cloth_aniso_tex, cloth_sampler, p.xy, dpx.xy, dpy.xy);
    let ad = x * weights.x + y * weights.y + z * weights.z;
    let fiber = plane_vector(fiber_axis(x.xy), fiber_axis(y.xy), fiber_axis(z.xy), weights);
    return Material(ar.rgb, ar.a, normal, surface_tangent(normal, fiber), ad.b, ad.a);
}

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let scale = max(params.scale, 0.0001);
    let Ng = input.normal;
    let P = input.position * scale + params.offset;
    let tile = 2.45;
    let p_obj = P * tile;
    let dpx = input.dx * (scale * tile);
    let dpy = input.dy * (scale * tile);

    var mat = sample_cloth_3d(p_obj, Ng, dpx, dpy);

    // 非周期 3D 物体空间的大尺度自然摩擦磨损与细密静电浮尘
    let wear3 = fbm3(P * 2.1 + vec3<f32>(4.7, 12.1, 2.3));
    let wear_m3 = smoothstep(0.40, 0.58, wear3);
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
    let pixel = preview_pixel(in.uv, vec3<f32>(0.62, 0.72, 0.60));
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
        let T_s = normalize(quat_rotate(q_inv, s.tangent));
        let B_s = cross(N, T_s);
        let key_dir = vec3<f32>(0.62, 0.72, 0.60);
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
        accum += vec4<f32>(aces_tonemap(shaded), 1.0) * scene.coverage;
    }
    return preview_resolve(pixel, accum);
}
