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

// Default for both native and gallery previews. A later directive overrides it.
// @bake-size 2048x2048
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
