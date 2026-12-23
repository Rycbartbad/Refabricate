// @static-preview
// materials/terrazzo/_volume.wgsl — 统一 3D 体积水磨石核心引擎
// 特性：
//   - 三层级配真 3D 凸多面体碎石（大/中/小连续级配 + 质心排斥 + 幂平面隔离：零凹角啃切、零虚边、零拼图感）
//   - 差异化磨耗微浮雕（石子微倒角解析法线 + 逐粒微倾角 + 水泥下凹 + ITZ 界面过渡区微暗边）
//   - 天然石材矿物结构（定向细矿脉、花岗斑晶、白石/石英微半透纵深、按岩种分级粗糙度）
//   - 预设定制棱角细砂、锐缘立体凹碗气孔、极稀疏底浆干缩发丝裂纹
//   - 物理化微弱行星磨痕与稀疏砂粒划痕（无黑条纹压暗、修正垂直各向异性轴向）
//   - 能量守恒双层 PBR（Smith 各向异性 GGX + 磨损不均的石材固化剂/打蜡 Clearcoat，单次核心求值）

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
fn quat_rotate(q: vec4<f32>, v: vec3<f32>) -> vec3<f32> {
    let t = 2.0 * cross(q.xyz, v);
    return v + q.w * t + cross(q.xyz, t);
}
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
// Nominal Voronoi cell pitch, not the diameter of the cut stone.
const TERRAZZO_VOLUME_M = 0.76;
// Scale aggregate spacing independently of surface wear.
const AGGREGATE_DENSITY = 2.0;

fn aggregate_pitch_m(preset: i32) -> vec3<f32> {
    var cells = vec3f(76, 104, 176);
    if (preset == 1) { cells = vec3f(80, 120, 196); }
    if (preset == 2) { cells = vec3f(76, 108, 180); }
    return (2.0 * TERRAZZO_VOLUME_M) / (cells * AGGREGATE_DENSITY);
}

struct Terrazzo3DConfig {
    preset_id: i32,          // 0 = gray_white, 1 = white_color, 2 = white_black
    binder_srgb: vec3<f32>,
    dirt_amount: f32,
    crack_amount: f32,
    sealer_strength: f32,
    dens1: f32,
    dens2: f32,
    dens3: f32,
    dirt_binder_srgb: vec3<f32>,
    dirt_chip_srgb: vec3<f32>,
    chip_porosity: f32,
    dirt_mix_w: f32,
    dirt_cap: f32,
    pit_dark: f32,
};

struct ChipHit3D {
    sd: f32,             // 有符号距离（< 0 在石子内部，0 为锐利边界）
    edge_grad: vec3<f32>,// 物体空间指向石子外侧的局部边缘梯度（用于解析微倒角法线）
    color_id: f32,
    cell_id: vec3<f32>,
    center: vec3<f32>,   // 物体空间（p3 坐标系）石子质心
    radius: f32,         // 物体空间（p3 坐标系）近似半径
    local_pos: vec3<f32>,// 归一化局部坐标（用于定向渐变/矿脉）
};

struct SandSample3D {
    mask: f32,
    color: vec3<f32>,
    rough: f32,
};

struct PinholeSample3D {
    mask: f32,
    depth: f32,
    grad: vec3<f32>,     // 指向气孔外缘的 3D 梯度（用于凹碗法线）
};

struct ScratchSample3D {
    mask: f32,           // 综合磨痕/划痕遮罩
    grit_mask: f32,      // 较锐利的鞋底砂粒拖痕遮罩
    slope: f32,          // 极克制的微槽法线坡度
    dir: vec3<f32>,      // 物体空间划痕切线方向
};

struct SurfaceSample3D {
    albedo: vec3<f32>,
    roughness: f32,
    normal_delta: vec3<f32>, // 物体空间微浮雕/微倒角/气孔/裂纹/逐粒倾角法线偏移
    chip_mask: f32,
    scratch_mask: f32,
    scratch_slope: f32,
    scratch_dir: vec3<f32>,
    clearcoat: f32,
    clearcoat_rough: f32,
};

// 固定精确单位四元数旋转（打破不同级配层之间的网格轴向对齐，且逆旋转严格无误差）
fn rot_layer2(p: vec3<f32>) -> vec3<f32> {
    let q = vec4<f32>(0.35355339, 0.50000000, -0.35355339, 0.70710678);
    return quat_rotate(q, p);
}

fn rot_layer2_inv(v: vec3<f32>) -> vec3<f32> {
    let q_inv = vec4<f32>(-0.35355339, -0.50000000, 0.35355339, 0.70710678);
    return quat_rotate(q_inv, v);
}

fn rot_layer3(p: vec3<f32>) -> vec3<f32> {
    let q = vec4<f32>(-0.48000000, 0.36000000, 0.60000000, 0.52915026);
    return quat_rotate(q, p);
}

fn rot_layer3_inv(v: vec3<f32>) -> vec3<f32> {
    let q_inv = vec4<f32>(0.48000000, -0.36000000, -0.60000000, 0.52915026);
    return quat_rotate(q_inv, v);
}

// 轻量 3D 体积 Voronoi 活跃石子距离查询（用于上层碎石质心安全距剔除，零颜色/矿脉开销）
fn query_voronoi_clearance_3d(
    p_layer: vec3<f32>,
    density: f32,
    shrink_base: f32,
    shrink_var: f32,
    seed: vec3<f32>
) -> f32 {
    let i = floor(p_layer);
    let f = fract(p_layer);

    var f1: f32 = 8.0;
    var f2: f32 = 8.0;
    var f1_chip: f32 = 8.0;
    var min_cell = vec3<f32>(0.0);

    for (var z: i32 = -1; z <= 1; z++) {
        for (var y: i32 = -1; y <= 1; y++) {
            for (var x: i32 = -1; x <= 1; x++) {
                let neighbor = vec3<f32>(f32(x), f32(y), f32(z));
                let cell = i + neighbor;
                let diff = neighbor + dh_hash33(cell + seed) - f;
                let d = dot(diff, diff);

                if (dh_hash31(cell + seed) < density && d < f1_chip) {
                    f1_chip = d;
                }

                if (d < f1) {
                    f2 = f1;
                    f1 = d;
                    min_cell = cell;
                } else if (d < f2) {
                    f2 = d;
                }
            }
        }
    }

    let cell_rnd = dh_hash31(min_cell + seed);
    if (cell_rnd >= density) {
        // 返回距离最近活跃石子单元的近似外部距离（> 0 表示处于空水泥区）
        return max(sqrt(f1_chip) - sqrt(f1), 0.0) + shrink_base * 0.5;
    }

    let raw_edge = sqrt(f2) - sqrt(f1);
    let shrink = shrink_base + (dh_hash31(min_cell + seed + vec3<f32>(23.1, 79.3, 41.7)) - 0.5) * shrink_var;
    return shrink - raw_edge; // < 0 表示在活跃石子内部
}

// 带解析梯度的 3D Value Noise（复用同一批 8 顶点哈希，零额外哈希开销）
fn noise3_grad(p: vec3<f32>) -> vec4<f32> {
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);
    let dw = 6.0 * f * (1.0 - f);

    let n000 = dh_hash31(i + vec3<f32>(0.0, 0.0, 0.0));
    let n100 = dh_hash31(i + vec3<f32>(1.0, 0.0, 0.0));
    let n010 = dh_hash31(i + vec3<f32>(0.0, 1.0, 0.0));
    let n110 = dh_hash31(i + vec3<f32>(1.0, 1.0, 0.0));
    let n001 = dh_hash31(i + vec3<f32>(0.0, 0.0, 1.0));
    let n101 = dh_hash31(i + vec3<f32>(1.0, 0.0, 1.0));
    let n011 = dh_hash31(i + vec3<f32>(0.0, 1.0, 1.0));
    let n111 = dh_hash31(i + vec3<f32>(1.0, 1.0, 1.0));

    let k0 = n000;
    let k1 = n100 - n000;
    let k2 = n010 - n000;
    let k3 = n001 - n000;
    let k4 = n000 - n100 - n010 + n110;
    let k5 = n000 - n010 - n001 + n011;
    let k6 = n000 - n100 - n001 + n101;
    let k7 = -n000 + n100 + n010 - n110 + n001 - n101 - n011 + n111;

    let val = k0 + k1 * w.x + k2 * w.y + k3 * w.z
            + k4 * w.x * w.y + k5 * w.y * w.z + k6 * w.z * w.x
            + k7 * w.x * w.y * w.z;
    let gx = dw.x * (k1 + k4 * w.y + k6 * w.z + k7 * w.y * w.z);
    let gy = dw.y * (k2 + k5 * w.z + k4 * w.x + k7 * w.z * w.x);
    let gz = dw.z * (k3 + k6 * w.x + k5 * w.y + k7 * w.x * w.y);
    return vec4<f32>(val, gx, gy, gz);
}

// 真 3D 体积 Voronoi 碎石层（3×3×3 共 27 邻域 + 逐颗随机收缩 + ridged 碎石断口 + 精确解析表面梯度）
fn voronoi_stone_layer_3d(
    p_layer: vec3<f32>,
    scale: f32,
    density: f32,
    shrink_base: f32,
    shrink_var: f32,
    min_guard: f32,
    seed: vec3<f32>
) -> ChipHit3D {
    let i = floor(p_layer);
    let f = fract(p_layer);

    var f1: f32 = 8.0;
    var f2: f32 = 8.0;
    var min_cell = vec3<f32>(0.0);
    var min_diff = vec3<f32>(0.0);
    var sec_diff = vec3<f32>(1.0, 0.0, 0.0);

    for (var z: i32 = -1; z <= 1; z++) {
        for (var y: i32 = -1; y <= 1; y++) {
            for (var x: i32 = -1; x <= 1; x++) {
                let neighbor = vec3<f32>(f32(x), f32(y), f32(z));
                let cell = i + neighbor;
                let diff = neighbor + dh_hash33(cell + seed) - f;
                let d = dot(diff, diff);

                if (d < f1) {
                    f2 = f1;
                    sec_diff = min_diff;
                    f1 = d;
                    min_cell = cell;
                    min_diff = diff;
                } else if (d < f2) {
                    f2 = d;
                    sec_diff = diff;
                }
            }
        }
    }

    let cell_rnd = dh_hash31(min_cell + seed);
    let center_layer = min_cell + dh_hash33(min_cell + seed);
    let r1 = sqrt(max(f1, 1e-8));
    let r2 = sqrt(max(f2, 1e-8));
    let raw_edge_dist = r2 - r1;
    // raw_edge_dist = |p - c2| - |p - c1| => ∇_p(-raw_edge_dist) = sec_diff/r2 - min_diff/r1
    let grad_sd_raw = sec_diff / r2 - min_diff / r1;

    if (cell_rnd >= density) {
        return ChipHit3D(4.0, grad_sd_raw, 0.0, min_cell + seed, center_layer / scale, 0.35 / scale, -min_diff);
    }

    // 原版经典低频折线/棱角碎石断口扰动（带精确解析 3D 梯度，消除掠射切面与褶皱处虚影）
    let n1g = noise3_grad(p_layer * 2.2 + vec3<f32>(4.2, 8.1, 13.7));
    let n2g = noise3_grad(p_layer * 5.0 + vec3<f32>(17.3, 5.9, 2.4));
    let n1 = abs(n1g.x * 2.0 - 1.0) - 0.5;
    let n2 = abs(n2g.x * 2.0 - 1.0) - 0.5;
    let grad_n1 = select(-2.0, 2.0, n1g.x >= 0.5) * 2.2 * n1g.yzw;
    let grad_n2 = select(-2.0, 2.0, n2g.x >= 0.5) * 5.0 * n2g.yzw;
    let edge_noise = n1 * 0.095 + n2 * 0.035;
    let grad_noise = grad_n1 * 0.095 + grad_n2 * 0.035;

    let edge_dist = raw_edge_dist + edge_noise;
    let shrink = clamp(shrink_base + (dh_hash31(min_cell + seed + vec3<f32>(23.1, 79.3, 41.7)) - 0.5) * shrink_var, min_guard + 0.04, 0.38);

    // 有符号距离（< 0 在石子内部），并用 min_guard 保证同层相邻石子间始终留足自然水泥缝宽
    let sd_edge = shrink - edge_dist;
    let sd_guard = min_guard - raw_edge_dist;
    let use_guard = sd_guard > sd_edge;
    let sd_cell = select(sd_edge, sd_guard, use_guard);
    let sd_grad = select(grad_sd_raw - grad_noise, grad_sd_raw, use_guard);
    // 独立色彩哈希（与 density、shrink 完全解耦，保证色彩比例绝对精准无偏）
    let cid = dh_hash31(min_cell + seed + vec3<f32>(67.9, 13.7, 91.3));
    let approx_rad = clamp(0.46 - shrink * 0.65, 0.18, 0.42) / scale;
    return ChipHit3D(sd_cell / scale, sd_grad, cid, min_cell + seed, center_layer / scale, approx_rad, -min_diff);
}

// 物理化微弱行星磨痕 + 极稀疏随机砂粒直划痕（无黑条纹压暗，仅在高光掠射时细腻可见）
fn grinding_scratches_3d(p: vec3<f32>) -> ScratchSample3D {
    var total_swirl: f32 = 0.0;
    var total_slope: f32 = 0.0;
    var best_w: f32 = 0.0;
    var dom_dir = normalize(cross(select(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(1.0, 0.0, 0.0), abs(p.y) > 0.9), p));

    // 1. 极微弱的高频行星抛光弧痕（非等距随机轨道，极低法线倾角）
    var axes = array<vec3<f32>, 3>(
        normalize(vec3<f32>(0.62, 0.48, -0.62)),
        normalize(vec3<f32>(-0.55, 0.72, 0.42)),
        normalize(vec3<f32>(0.18, -0.64, 0.75)),
    );
    var seeds = array<f32, 3>(1.7, 11.3, 23.9);

    for (var i: i32 = 0; i < 3; i++) {
        let axis = axes[i];
        let proj = dot(p, axis);
        let r_vec = p - axis * proj;
        if (length(r_vec) < 0.08) { continue; }
        let t_dir = normalize(cross(axis, p));

        let patch_mask = smoothstep(0.52, 0.72, noise3(p * 3.8 + vec3<f32>(seeds[i], seeds[i] * 1.37, seeds[i] * 0.61)));
        let seg_gate = smoothstep(0.42, 0.66, noise3(p * 8.5 + axis * seeds[i] * 0.4));
        let local_gate = patch_mask * seg_gate;
        if (local_gate < 0.002) { continue; }

        // 高频 + 非均匀随机轨道偏移，打破“黑胶唱片/瓦楞纸”等距条纹感
        let freq = 860.0 + f32(i) * 135.0;
        let phase_n = noise3(p * 18.0 + vec3<f32>(seeds[i], 3.1, 7.4)) * 6.0;
        let track = acos(clamp(proj, -1.0, 1.0)) * freq + phase_n;
        let id = floor(track);
        let track_rnd = dh_hash21(vec2<f32>(id, f32(i) * 19.3 + 4.1));
        if (track_rnd < 0.52) { continue; }

        let jitter = (fract(track_rnd * 37.3) - 0.5) * 0.55;
        let f_track = fract(track) - 0.5 - jitter;
        let width = mix(0.055, 0.115, fract(track_rnd * 17.3));
        let g = exp(-(f_track * f_track) / (width * width)) * local_gate * (0.45 + 0.55 * fract(track_rnd * 53.1));
        let sl = (-f_track / width) * g;

        total_swirl += g * 0.65;
        total_slope += sl * 0.55;
        if (g > best_w) {
            best_w = g;
            dom_dir = t_dir;
        }
    }

    // 2. 极稀疏随机短直划痕（鞋底硬砂粒拖擦痕，仅 ~2% 局部出现）
    let gs = p * 26.0;
    let gi = floor(gs);
    let gf = fract(gs);
    var grit_m: f32 = 0.0;
    var grit_sl: f32 = 0.0;
    let grnd = dh_hash31(gi + vec3<f32>(91.7, 13.3, 47.1));
    if (grnd < 0.24) {
        let ctr = dh_hash33(gi + vec3<f32>(5.3, 41.9, 17.1)) * 0.50 + 0.25;
        let raw_d = normalize(dh_hash33(gi + vec3<f32>(23.1, 71.7, 83.9)) - 0.5 + vec3<f32>(0.001));
        let s_dir = normalize(raw_d - p * dot(raw_d, p) + vec3<f32>(0.0001, 0.0002, 0.0));
        let s_bit = normalize(cross(p, s_dir));
        let rel = gf - ctr;
        let along = dot(rel, s_dir);
        let across = dot(rel, s_bit);
        let half_len = mix(0.14, 0.34, fract(grnd * 41.3));
        let end_fade = 1.0 - smoothstep(half_len * 0.55, half_len, abs(along));
        let sw = mix(0.006, 0.013, fract(grnd * 19.7));
        let line_g = exp(-(across * across) / (sw * sw)) * end_fade;
        if (line_g > 0.01) {
            grit_m = line_g * 0.85;
            grit_sl = clamp(-across / sw, -1.5, 1.5) * grit_m;
            if (grit_m > best_w) {
                best_w = grit_m;
                dom_dir = s_dir;
            }
        }
    }

    let mask = clamp(total_swirl + grit_m, 0.0, 1.0);
    let slope = clamp(total_slope + grit_sl * 1.1, -1.5, 1.5);
    return ScratchSample3D(mask, clamp(grit_m, 0.0, 1.0), slope, dom_dir);
}

// 预设定制棱角细砂骨料（安全留白杜绝跨格硬切 + 拉伸棱角形态 + 锐利边缘）
fn sand_layer_3d(
    p3: vec3<f32>,
    scale: f32,
    density: f32,
    min_r: f32,
    max_r: f32,
    seed: vec3<f32>,
    preset_id: i32
) -> SandSample3D {
    let p0 = p3 * scale;
    let warp = vec3<f32>(
        noise3(p0 * 0.24 + seed * 0.37) - 0.5,
        noise3(p0 * 0.24 + seed * 0.71 + vec3<f32>(11.3, 4.7, 2.9)) - 0.5,
        noise3(p0 * 0.24 + seed * 0.53 + vec3<f32>(6.1, 14.3, 8.2)) - 0.5,
    ) * 0.95;
    let p = p0 + warp;
    let i = floor(p);
    let f = fract(p);
    let rnd = dh_hash31(i + seed);
    if (rnd > density) {
        return SandSample3D(0.0, vec3<f32>(0.0), 0.55);
    }

    let cid = rnd / density;
    // 严格保证 center 离单元格边界留足 max_r + 扰动余量，永不出现“切半圆点”
    let margin = max_r * 1.25 + 0.04;
    let center = dh_hash33(i + seed + vec3<f32>(17.3, 41.9, 9.7)) * (1.0 - 2.0 * margin) + margin;
    let rel = f - center;

    // 棱角与各向异性拉伸（真实碎石英/大理石细砂不是正圆斑点）
    let ax = normalize(dh_hash33(i + seed + vec3<f32>(5.9, 63.1, 29.7)) - 0.5 + vec3<f32>(0.001));
    let stretch = mix(1.0, 1.65, fract(cid * 23.7));
    let rel_s = rel + ax * (dot(rel, ax) * (stretch - 1.0));
    let radius = mix(min_r, max_r, pow(fract(cid * 43.1), 1.65));
    let ridged = abs(noise3(p * 4.5 + i * 1.9) * 2.0 - 1.0) - 0.5;
    let d = length(rel_s) + ridged * (radius * 0.34);
    let mask = 1.0 - smoothstep(radius * 0.76, radius, d);
    if (mask < 0.001) {
        return SandSample3D(0.0, vec3<f32>(0.0), 0.55);
    }

    var col = srgb_to_linear(vec3<f32>(0.64, 0.62, 0.58));
    var rough: f32 = 0.34 + fract(cid * 13.3) * 0.14;
    if (preset_id == 0) {
        // 灰底白石：清晰分散的微石英亮粒 + 暖灰砂粒 + 暗炭粉粒（嵌入式实体小颗粒）
        if (cid < 0.24) {
            col = srgb_to_linear(vec3<f32>(0.17, 0.17, 0.16));
            rough = 0.68 + fract(cid * 23.1) * 0.12;
        } else if (cid < 0.54) {
            col = srgb_to_linear(vec3<f32>(0.56, 0.52, 0.46));
            rough = 0.48 + fract(cid * 31.7) * 0.12;
        } else {
            col = srgb_to_linear(vec3<f32>(0.80, 0.79, 0.75));
            rough = 0.30 + fract(cid * 13.3) * 0.12;
        }
    } else if (preset_id == 1) {
        // 白底彩石：暖灰/暗粉粒 + 浅驼石英砂 + 亮微石英颗粒
        if (cid < 0.22) {
            col = srgb_to_linear(vec3<f32>(0.36, 0.35, 0.33));
            rough = 0.62 + fract(cid * 23.1) * 0.12;
        } else if (cid < 0.56) {
            col = srgb_to_linear(vec3<f32>(0.65, 0.62, 0.56));
            rough = 0.46 + fract(cid * 31.7) * 0.12;
        } else {
            col = srgb_to_linear(vec3<f32>(0.90, 0.89, 0.85));
            rough = 0.28 + fract(cid * 13.3) * 0.10;
        }
    } else {
        // 白底黑石：暗玄武岩粉粒 + 中灰石英粒 + 少量浅灰石英微粒
        if (cid < 0.44) {
            col = srgb_to_linear(vec3<f32>(0.20, 0.20, 0.21));
            rough = 0.46 + fract(cid * 23.1) * 0.14;
        } else if (cid < 0.78) {
            col = srgb_to_linear(vec3<f32>(0.42, 0.42, 0.41));
            rough = 0.48 + fract(cid * 31.7) * 0.14;
        } else {
            col = srgb_to_linear(vec3<f32>(0.73, 0.72, 0.69));
            rough = 0.32 + fract(cid * 13.3) * 0.12;
        }
    }

    let shade = 0.88 + fract(cid * 57.9) * 0.24;
    return SandSample3D(mask, col * shade, rough);
}

// 锐利断口立体微气孔（切开的气泡边缘清晰 + 解析凹碗法线）
fn pinhole_layer_3d(p3: vec3<f32>, scale: f32, prob: f32, min_r: f32, max_r: f32, seed: vec3<f32>) -> PinholeSample3D {
    let p = p3 * scale;
    let i = floor(p);
    let f = fract(p);
    let rnd = dh_hash31(i + seed);
    if (rnd > prob) {
        return PinholeSample3D(0.0, 0.0, vec3<f32>(0.0));
    }

    let margin = max_r * 1.25 + 0.05;
    let center = dh_hash33(i + seed + vec3<f32>(11.3, 41.7, 23.9)) * (1.0 - 2.0 * margin) + margin;
    let rel = f - center;
    let radius = mix(min_r, max_r, pow(fract(rnd * 27.3), 1.35));
    let edge_j = (noise3(p * 3.8 + i * 1.7) - 0.5) * (radius * 0.16);
    let raw_d = length(rel);
    let d = raw_d + edge_j;
    // 锐利切口气泡边缘（不再是模糊灰点）
    let mask = 1.0 - smoothstep(radius * 0.82, radius, d);
    if (mask < 0.001) {
        return PinholeSample3D(0.0, 0.0, vec3<f32>(0.0));
    }

    let t = clamp(d / max(radius, 0.001), 0.0, 1.0);
    // 凹碗深度与碗壁斜率（内壁靠近孔缘陡峭，迎光侧可捕捉一条极细的亮边！）
    let depth = sqrt(max(1.0 - t * t, 0.0)) * mask;
    let rim_slope = smoothstep(0.15, 0.92, t) * mask;
    let grad = (rel / max(raw_d, 0.001)) * rim_slope;
    return PinholeSample3D(mask, depth, grad);
}

// 极稀疏底浆干缩发丝裂纹（仅在暴露水泥基体中蜿蜒，遇到硬石子自动避让/终止）
fn craze_cracks_3d(p3: vec3<f32>, crack_amount: f32) -> vec2<f32> {
    if (crack_amount <= 0.001) {
        return vec2<f32>(0.0, 0.0);
    }
    let gate = smoothstep(0.60, 0.78, fbm3(p3 * 1.55 + vec3<f32>(13.2, 4.7, 29.1)));
    if (gate < 0.002) {
        return vec2<f32>(0.0, 0.0);
    }

    let w = vec3<f32>(
        fbm3(p3 * 5.2 + vec3<f32>(3.1, 17.4, 8.9)) - 0.5,
        fbm3(p3 * 5.2 + vec3<f32>(19.7, 2.3, 11.5)) - 0.5,
        fbm3(p3 * 5.2 + vec3<f32>(7.8, 23.1, 4.2)) - 0.5,
    ) * 0.36;
    let field = fbm3(p3 * 3.4 + w + vec3<f32>(41.2, 11.7, 6.3)) - 0.485;
    let dist = abs(field);
    let width = mix(0.0022, 0.0046, gate);
    let mask = (1.0 - smoothstep(width * 0.35, width, dist)) * gate * crack_amount;
    let sign_s = select(-1.0, 1.0, field >= 0.0) * (1.0 - smoothstep(0.0, width * 1.2, dist)) * gate * crack_amount;
    return vec2<f32>(clamp(mask, 0.0, 1.0), sign_s);
}

struct StoneMat3D {
    albedo: vec3<f32>,
    roughness: f32,
};

// 原版风格石子着色：逐颗定向渐变 + 径向边缘明暗倾向 + 柔和矿脉斑驳 + 边缘微浸润
fn stone_material_3d(
    hit: ChipHit3D,
    p3: vec3<f32>,
    edge_fade: f32,
    binder_col: vec3<f32>,
    preset_id: i32
) -> StoneMat3D {
    let cid = hit.color_id;
    let cell_id = hit.cell_id;

    var base = srgb_to_linear(vec3<f32>(0.92, 0.92, 0.88));
    var rough_base: f32 = 0.25;

    if (preset_id == 0) {
        // 灰底白石（深灰 0.1% / 暖米黄 1.9% / 中灰 10% / 经典白石 88%）
        if (cid < 0.001) {
            base = srgb_to_linear(vec3<f32>(0.22, 0.24, 0.23));
            rough_base = 0.28;
        } else if (cid < 0.020) {
            base = srgb_to_linear(vec3<f32>(0.71, 0.61, 0.48));
            rough_base = 0.34;
        } else if (cid < 0.120) {
            base = srgb_to_linear(vec3<f32>(0.68, 0.68, 0.68));
            rough_base = 0.26;
        } else {
            base = srgb_to_linear(vec3<f32>(0.92, 0.92, 0.88));
            rough_base = 0.24;
        }
    } else if (preset_id == 1) {
        // 白底彩石（按实拍原图色阶与占比标定）
        if (cid < 0.020) {
            base = srgb_to_linear(vec3<f32>(0.28, 0.30, 0.30));
            rough_base = 0.30;
        } else if (cid < 0.048) {
            base = srgb_to_linear(vec3<f32>(0.35, 0.40, 0.37));
            rough_base = 0.29;
        } else if (cid < 0.098) {
            base = srgb_to_linear(vec3<f32>(0.56, 0.41, 0.36));
            rough_base = 0.34;
        } else if (cid < 0.138) {
            base = srgb_to_linear(vec3<f32>(0.67, 0.55, 0.49));
            rough_base = 0.30;
        } else if (cid < 0.168) {
            base = srgb_to_linear(vec3<f32>(0.64, 0.56, 0.44));
            rough_base = 0.32;
        } else if (cid < 0.280) {
            base = srgb_to_linear(vec3<f32>(0.55, 0.57, 0.57));
            rough_base = 0.28;
        } else if (cid < 0.340) {
            base = srgb_to_linear(vec3<f32>(0.64, 0.67, 0.61));
            rough_base = 0.28;
        } else if (cid < 0.460) {
            base = srgb_to_linear(vec3<f32>(0.60, 0.58, 0.54));
            rough_base = 0.28;
        } else if (cid < 0.720) {
            base = srgb_to_linear(vec3<f32>(0.66, 0.66, 0.63));
            rough_base = 0.25;
        } else if (cid < 0.880) {
            base = srgb_to_linear(vec3<f32>(0.72, 0.70, 0.65));
            rough_base = 0.26;
        } else {
            base = srgb_to_linear(vec3<f32>(0.81, 0.81, 0.77));
            rough_base = 0.24;
        }
    } else {
        // 白底黑石（浅炭灰 8% / 中炭黑 14% / 深黑石 78%）
        if (cid < 0.080) {
            base = srgb_to_linear(vec3<f32>(0.23, 0.23, 0.23));
            rough_base = 0.28;
        } else if (cid < 0.220) {
            base = srgb_to_linear(vec3<f32>(0.19, 0.19, 0.20));
            rough_base = 0.24;
        } else {
            base = srgb_to_linear(vec3<f32>(0.15, 0.15, 0.15));
            rough_base = 0.22;
        }
    }

    let cell_off = dh_hash33(cell_id + vec3<f32>(19.3, 47.1, 7.3)) * 17.0;
    let shade = (fract(cid * 37.13) - 0.5) * 0.28;
    let warm = (dh_hash31(cell_id + vec3<f32>(3.7, 9.2, 5.1)) - 0.5) * 0.08;
    let tint = vec3<f32>(1.0 + warm, 1.0, 1.0 - warm);

    let vein_scale = mix(31.0, 84.0, dh_hash31(cell_id + vec3<f32>(41.2, 11.8, 6.4)));
    let vein_amp = mix(0.08, 0.42, dh_hash31(cell_id + vec3<f32>(53.7, 29.4, 15.2)));
    let vein = fbm3(p3 * vein_scale + cell_off);
    let mineral = noise3(p3 * 155.0 + cell_off * 1.7);

    let grad_dir = normalize(dh_hash33(cell_id + vec3<f32>(7.1, 13.3, 21.7)) - 0.5 + vec3<f32>(0.001));
    let grad_amp = mix(0.02, 0.24, pow(dh_hash31(cell_id + vec3<f32>(23.9, 61.5, 9.8)), 1.4));
    let dir_t = clamp(dot(hit.local_pos, grad_dir) * 1.6 + 0.5, 0.0, 1.0);
    let dir_grad = mix(1.0 - grad_amp, 1.0 + grad_amp * 0.85, dir_t);

    let radial_bias = (dh_hash31(cell_id + vec3<f32>(71.3, 19.7, 3.3)) - 0.5) * 0.16;
    let depth_grad = smoothstep(0.0, 1.0, edge_fade);
    let radial_mod = mix(1.0 + radial_bias, 1.0 - radial_bias, depth_grad);

    let core_col = base * tint * (1.0 + shade) * (1.0 + (vein - 0.5) * vein_amp * 2.0) * (0.94 + 0.12 * mineral) * dir_grad;
    var stone = core_col * radial_mod;

    if (preset_id == 0) {
        // 白石增加灰褐/土黄云斑脏点
        let stain_n = fbm3(p3 * mix(22.0, 58.0, dh_hash31(cell_id + vec3<f32>(15.2, 7.8, 4.9))) + cell_off * 2.3);
        let stain_mask = smoothstep(0.48, 0.80, stain_n) * mix(0.0, 0.45, dh_hash31(cell_id + vec3<f32>(91.4, 17.2, 2.7)));
        let stain_col = srgb_to_linear(vec3<f32>(0.54, 0.49, 0.42));
        stone = mix(stone, stain_col, stain_mask);
    } else if (preset_id == 2) {
        // 黑石柔和板岩斑驳（无斑马条纹）
        let mottle_b = fbm3(p3 * 24.0 + cell_off * 1.9);
        stone *= 0.84 + 0.34 * mottle_b;
    }

    let rim_bleed = smoothstep(0.0, 0.20, edge_fade);
    let bleed_amt = mix(0.0, 0.12, dh_hash31(cell_id + vec3<f32>(83.1, 37.9, 11.5)));
    stone = mix(mix(stone, binder_col, bleed_amt), stone, rim_bleed);

    let rough = rough_base + fract(cid * 13.7) * 0.10 + (mineral - 0.5) * 0.04;
    return StoneMat3D(stone, clamp(rough, 0.18, 0.48));
}

// 把 3D 精确有符号距离按球面切向真梯度换算为沿球面的真实表面距离（消除任何缩放/低分辨率下的掠射虚影）
fn surface_sd_3d(sd: f32, sd_grad: vec3<f32>, surf_n: vec3<f32>) -> f32 {
    let g_tan = sd_grad - surf_n * dot(sd_grad, surf_n);
    return sd / max(length(g_tan), 0.008);
}

// 核心单次求值：三层级配碎石 + 差异化磨耗微浮雕 + 3 层棱角细砂 + 立体气孔 + 发丝裂纹 + 分层做旧 + 磨痕
fn eval_terrazzo_3d(p3: vec3<f32>, ng: vec3<f32>, cfg: Terrazzo3DConfig, px_world: f32) -> SurfaceSample3D {
    let aa_world = clamp(px_world * 0.65, 0.00004, 0.0045);

    // 1. 水化水泥石基体（保留温和细腻的连续多频微矿砂底纹，再由后文 3 层离散实体细砂撑起清晰颗粒感）
    var col = srgb_to_linear(cfg.binder_srgb);
    let mottle = fbm3(p3 * 2.6 + vec3<f32>(2.1, 7.3, 4.5));
    let mottle2 = fbm3(p3 * 6.8 + vec3<f32>(11.4, 3.8, 9.1));
    let micro1 = noise3(p3 * 48.0 + vec3<f32>(5.2, 9.7, 1.3));
    let grain_mid = noise3(p3 * 220.0 + vec3<f32>(17.4, 3.1, 21.8));
    let grain_fine = noise3(p3 * 520.0 + vec3<f32>(43.2, 19.6, 8.7));
    let grain_micro = noise3(p3 * 980.0 + vec3<f32>(71.5, 62.3, 31.4));

    let binder_tint = mix(vec3<f32>(0.93, 0.94, 0.96), vec3<f32>(1.06, 1.03, 0.96), mottle);
    col *= binder_tint * (0.89 + 0.22 * mottle2);
    col *= 0.94 + 0.10 * micro1;

    // 克制的连续多频水泥矿粉底纹（提供自然哑光石质底韵，不制造强烈噪点雪花）
    let grit_val = (grain_mid - 0.5) * 0.085 + (grain_fine - 0.5) * 0.13 + (grain_micro - 0.5) * 0.10;
    let grit_warm = (grain_fine - grain_micro) * 0.032;
    col *= vec3<f32>(1.0 + grit_val + grit_warm, 1.0 + grit_val, 1.0 + grit_val - grit_warm);

    // 极轻度水泥基体明暗微粉起伏
    let dark_silt = smoothstep(0.66, 0.88, 1.0 - grain_fine) * 0.075;
    let pale_dust = smoothstep(0.68, 0.90, grain_micro) * 0.050;
    col *= 1.0 - dark_silt;
    col = mix(col, col * 1.18 + vec3<f32>(0.025), pale_dust);
    let clean_binder = col;

    var rough: f32 = clamp(
        0.61 + (mottle - 0.5) * 0.12 + (grain_fine - 0.5) * 0.09 + (grain_micro - 0.5) * 0.07,
        0.42, 0.88
    );

    // 2. 三层级配 3D 体积 Voronoi 碎石（还原经典尖角棱面碎石廓形 + 质心排斥杜绝 V/L 啃切 + 表面投影锐利 AA）
    let tight_pack = cfg.preset_id == 1;
    let is_gray_white = cfg.preset_id == 0;
    let cells = TERRAZZO_VOLUME_M / aggregate_pitch_m(cfg.preset_id);
    let s1 = cells.x;
    let s2 = cells.y;
    let s3 = cells.z;
    let seed1 = vec3<f32>(0.0, 0.0, 0.0);
    let seed2 = vec3<f32>(31.7, 17.3, 53.9);
    let seed3 = vec3<f32>(73.1, 41.9, 13.7);
    let sh1 = select(select(0.185, 0.168, is_gray_white), 0.150, tight_pack);
    let sh2 = select(select(0.245, 0.232, is_gray_white), 0.195, tight_pack);
    let sh3 = select(select(0.275, 0.265, is_gray_white), 0.230, tight_pack);
    let sh_var = select(0.075, 0.065, tight_pack);
    let min_guard = select(select(0.056, 0.054, is_gray_white), 0.042, tight_pack);
    let cl_min1 = select(select(0.18, 0.155, is_gray_white), 0.125, tight_pack);
    let cl_min2 = select(select(0.15, 0.135, is_gray_white), 0.105, tight_pack);
    let cross_gap1 = select(select(0.0038, 0.0036, is_gray_white), 0.0026, tight_pack) / AGGREGATE_DENSITY;
    let cross_gap2 = select(select(0.0032, 0.0030, is_gray_white), 0.0022, tight_pack) / AGGREGATE_DENSITY;

    let hit1 = voronoi_stone_layer_3d(p3 * s1, s1, cfg.dens1, sh1, sh_var, min_guard, seed1);
    let sd1_surf = surface_sd_3d(hit1.sd, hit1.edge_grad, ng);
    let m1 = 1.0 - smoothstep(-aa_world, aa_world, sd1_surf);

    // 第 2 层（中等碎石）：质心落在第 1 层实石安全距离外才保留，留足真实水泥浆缝宽
    let p2_rot = rot_layer2(p3) + vec3<f32>(1.37, 0.42, 0.89);
    var m2: f32 = 0.0;
    var sd2_surf: f32 = 4.0;
    var hit2 = ChipHit3D(4.0, vec3<f32>(0.0), 0.0, vec3<f32>(0.0), vec3<f32>(0.0), 0.01, vec3<f32>(0.0));
    if (m1 < 0.995) {
        let cand2 = voronoi_stone_layer_3d(p2_rot * s2, s2, cfg.dens2, sh2, sh_var, min_guard, seed2);
        if (cand2.sd < max(aa_world * 3.0, 0.0038)) {
            let c2_p3 = rot_layer2_inv(cand2.center - vec3<f32>(1.37, 0.42, 0.89));
            let l1_clear = query_voronoi_clearance_3d(c2_p3 * s1, cfg.dens1, sh1, sh_var, seed1);
            if (l1_clear > cl_min1) {
                var g2_world = rot_layer2_inv(cand2.edge_grad);
                var sd2_eff = surface_sd_3d(cand2.sd, g2_world, ng);
                let cross_sd = cross_gap1 - sd1_surf;
                if (cross_sd > sd2_eff) {
                    sd2_eff = cross_sd;
                    g2_world = -hit1.edge_grad;
                }
                sd2_surf = sd2_eff;
                hit2 = ChipHit3D(cand2.sd, g2_world, cand2.color_id, cand2.cell_id, c2_p3, cand2.radius, cand2.local_pos);
                m2 = (1.0 - smoothstep(-aa_world, aa_world, sd2_surf)) * (1.0 - m1);
            }
        }
    }

    // 第 3 层（小碎石级配）：填补大/中碎石缝隙，形成连续自然碎石级配
    let p3_rot = rot_layer3(p3) + vec3<f32>(2.11, 1.73, 0.61);
    var m3: f32 = 0.0;
    var sd3_surf: f32 = 4.0;
    var hit3 = ChipHit3D(4.0, vec3<f32>(0.0), 0.0, vec3<f32>(0.0), vec3<f32>(0.0), 0.005, vec3<f32>(0.0));
    let m12 = clamp(m1 + m2, 0.0, 1.0);
    if (m12 < 0.995) {
        let cand3 = voronoi_stone_layer_3d(p3_rot * s3, s3, cfg.dens3, sh3, sh_var, min_guard, seed3);
        if (cand3.sd < max(aa_world * 3.0, 0.0030)) {
            let c3_p3 = rot_layer3_inv(cand3.center - vec3<f32>(2.11, 1.73, 0.61));
            let l1_cl = query_voronoi_clearance_3d(c3_p3 * s1, cfg.dens1, sh1, sh_var, seed1);
            if (l1_cl > cl_min1) {
                let c3_p2 = rot_layer2(c3_p3) + vec3<f32>(1.37, 0.42, 0.89);
                let l2_cl = query_voronoi_clearance_3d(c3_p2 * s2, cfg.dens2, sh2, sh_var, seed2);
                if (l2_cl > cl_min2) {
                    var g3_world = rot_layer3_inv(cand3.edge_grad);
                    var sd3_eff = surface_sd_3d(cand3.sd, g3_world, ng);
                    let cross1 = cross_gap2 - sd1_surf;
                    if (cross1 > sd3_eff) {
                        sd3_eff = cross1;
                        g3_world = -hit1.edge_grad;
                    }
                    let cross2 = cross_gap2 - sd2_surf;
                    if (cross2 > sd3_eff) {
                        sd3_eff = cross2;
                        g3_world = -hit2.edge_grad;
                    }
                    sd3_surf = sd3_eff;
                    hit3 = ChipHit3D(cand3.sd, g3_world, cand3.color_id, cand3.cell_id, c3_p3, cand3.radius, cand3.local_pos);
                    m3 = (1.0 - smoothstep(-aa_world, aa_world, sd3_surf)) * (1.0 - m12);
                }
            }
        }
    }

    // 合成石子颜色、粗糙度、极克制的机械磨平微倒角与逐粒微倾角（保持机械磨平的平整感，不鼓包）
    var normal_delta = vec3<f32>(0.0);
    let chip_total = clamp(m1 + m2 + m3, 0.0, 1.0);
    let exposed_binder = 1.0 - smoothstep(0.0, 0.35, chip_total);

    if (m1 > 0.001) {
        let ef1 = smoothstep(0.0, hit1.radius * 0.55, -sd1_surf);
        let sm1 = stone_material_3d(hit1, p3, ef1, clean_binder, cfg.preset_id);
        col = mix(col, sm1.albedo, m1);
        rough = mix(rough, sm1.roughness, m1);
        let bev = smoothstep(0.0010, 0.0, -sd1_surf) * m1;
        let facet_tilt = (dh_hash33(hit1.cell_id + vec3<f32>(61.7, 13.9, 89.3)) - 0.5) * 0.024;
        let g1_dir = normalize(hit1.edge_grad + vec3<f32>(0.0001, 0.0, 0.0));
        normal_delta += (g1_dir * bev * 0.042 + facet_tilt * m1);
    }
    if (m2 > 0.001) {
        let ef2 = smoothstep(0.0, hit2.radius * 0.55, -sd2_surf);
        let sm2 = stone_material_3d(hit2, p3, ef2, clean_binder, cfg.preset_id);
        col = mix(col, sm2.albedo, m2);
        rough = mix(rough, sm2.roughness + 0.02, m2);
        let bev = smoothstep(0.0008, 0.0, -sd2_surf) * m2;
        let facet_tilt = (dh_hash33(hit2.cell_id + vec3<f32>(61.7, 13.9, 89.3)) - 0.5) * 0.024;
        let g2_dir = normalize(hit2.edge_grad + vec3<f32>(0.0001, 0.0, 0.0));
        normal_delta += (g2_dir * bev * 0.036 + facet_tilt * m2);
    }
    if (m3 > 0.001) {
        let ef3 = smoothstep(0.0, hit3.radius * 0.55, -sd3_surf);
        let sm3 = stone_material_3d(hit3, p3, ef3, clean_binder, cfg.preset_id);
        col = mix(col, sm3.albedo, m3);
        rough = mix(rough, sm3.roughness + 0.04, m3);
        let bev = smoothstep(0.0006, 0.0, -sd3_surf) * m3;
        let facet_tilt = (dh_hash33(hit3.cell_id + vec3<f32>(61.7, 13.9, 89.3)) - 0.5) * 0.020;
        let g3_dir = normalize(hit3.edge_grad + vec3<f32>(0.0001, 0.0, 0.0));
        normal_delta += (g3_dir * bev * 0.028 + facet_tilt * m3);
    }

    // 3. 界面过渡区（ITZ）：仅 1~2px 极窄毛细暗边（按表面真实距离计算，清晰克制）
    let near_chip_sd = min(sd1_surf, min(sd2_surf, sd3_surf));
    let itz_band = smoothstep(0.0014, 0.0, max(near_chip_sd, 0.0)) * exposed_binder;
    let itz_dark = (0.035 + 0.065 * cfg.dirt_amount) * itz_band;
    col *= 1.0 - itz_dark;
    rough = clamp(rough + itz_band * 0.06, 0.16, 0.96);

    // 4. 暴露底浆中的离散实体细砂与微石英/暗粉粒（3 层逐级细化，颗颗独立清晰而非背景噪点）
    if (exposed_binder > 0.002) {
        let sand1 = sand_layer_3d(p3, 160.0, 0.82, 0.090, 0.205, vec3<f32>(13.7, 29.1, 4.3), cfg.preset_id);
        let sm1 = sand1.mask * exposed_binder;
        col = mix(col, sand1.color, sm1 * 0.86);
        rough = mix(rough, sand1.rough, sm1 * 0.74);

        let sand2 = sand_layer_3d(p3 + vec3<f32>(0.41, 0.73, 0.19), 295.0, 0.90, 0.095, 0.205, vec3<f32>(71.3, 19.7, 11.2), cfg.preset_id);
        let sm2 = sand2.mask * exposed_binder * (1.0 - sm1);
        col = mix(col, sand2.color, sm2 * 0.80);
        rough = mix(rough, sand2.rough, sm2 * 0.68);

        let sand3 = sand_layer_3d(p3 + vec3<f32>(0.19, 0.53, 0.67), 480.0, 0.93, 0.098, 0.208, vec3<f32>(37.9, 61.4, 29.8), cfg.preset_id);
        let sm3 = sand3.mask * exposed_binder * (1.0 - clamp(sm1 + sm2, 0.0, 1.0));
        col = mix(col, sand3.color, sm3 * 0.72);
        rough = mix(rough, sand3.rough, sm3 * 0.60);
    }

    // 5. 锐利断口立体微气孔（仅暴露底浆，略微偏向聚集在石子周边，带解析凹碗法线）
    let near_bias = 1.0 + 0.55 * smoothstep(0.012, 0.0, max(near_chip_sd, 0.0));
    let cluster = smoothstep(0.36, 0.78, noise3(p3 * 5.2 + vec3<f32>(3.7, 9.1, 6.2)) * near_bias);
    var pit_mask: f32 = 0.0;
    if (exposed_binder > 0.002 && cluster > 0.01) {
        let p_med = pinhole_layer_3d(p3, 62.0, 0.24, 0.075, 0.155, vec3<f32>(53.1, 17.9, 31.4));
        let p_fine = pinhole_layer_3d(p3 + vec3<f32>(0.29, 0.61, 0.17), 118.0, 0.28, 0.070, 0.145, vec3<f32>(19.7, 73.1, 41.3));
        let pm1 = p_med.mask * exposed_binder * cluster;
        let pm2 = p_fine.mask * exposed_binder * cluster * (1.0 - pm1);
        pit_mask = clamp(pm1 + pm2, 0.0, 1.0);
        let pit_depth = p_med.depth * exposed_binder * cluster + p_fine.depth * exposed_binder * cluster * (1.0 - pm1);
        col *= 1.0 - pit_depth * cfg.pit_dark;
        rough = mix(rough, 0.95, pit_mask);
        // 凹碗内壁法线指向孔心（-grad）：迎光对侧内壁提亮、近光内壁压暗，呈现真实下凹气孔
        normal_delta -= (p_med.grad * exposed_binder * cluster * 0.42 + p_fine.grad * exposed_binder * cluster * 0.30);
    }

    // 6. 极稀疏底浆干缩发丝裂纹（自动在硬石子边缘中止）
    let cr = craze_cracks_3d(p3, cfg.crack_amount);
    let crack_m = cr.x * exposed_binder;
    if (crack_m > 0.002) {
        let crack_col = srgb_to_linear(cfg.dirt_binder_srgb) * 0.55;
        col = mix(col, crack_col, crack_m * 0.72);
        rough = mix(rough, 0.94, crack_m);
        let cr_dir = normalize(vec3<f32>(
            noise3(p3 * 12.0 + vec3<f32>(1.1, 5.2, 8.3)) - 0.5,
            noise3(p3 * 12.0 + vec3<f32>(9.4, 2.7, 3.1)) - 0.5,
            noise3(p3 * 12.0 + vec3<f32>(4.6, 8.9, 1.7)) - 0.5,
        ) + vec3<f32>(0.001));
        normal_delta += cr_dir * cr.y * exposed_binder * 0.24;
    }

    // 7. 水泥底浆温和双频微细触感法线（适度石质磨砂微起伏，克制不噪）
    if (exposed_binder > 0.002) {
        let e1 = 0.0006;
        let n0 = noise3(p3 * 460.0 + vec3<f32>(33.7, 11.2, 7.9));
        let g1 = vec3<f32>(
            noise3((p3 + vec3<f32>(e1, 0.0, 0.0)) * 460.0 + vec3<f32>(33.7, 11.2, 7.9)) - n0,
            noise3((p3 + vec3<f32>(0.0, e1, 0.0)) * 460.0 + vec3<f32>(33.7, 11.2, 7.9)) - n0,
            noise3((p3 + vec3<f32>(0.0, 0.0, e1)) * 460.0 + vec3<f32>(33.7, 11.2, 7.9)) - n0,
        ) / e1;

        let e2 = 0.0003;
        let n1 = noise3(p3 * 920.0 + vec3<f32>(61.3, 27.8, 19.4));
        let g2 = vec3<f32>(
            noise3((p3 + vec3<f32>(e2, 0.0, 0.0)) * 920.0 + vec3<f32>(61.3, 27.8, 19.4)) - n1,
            noise3((p3 + vec3<f32>(0.0, e2, 0.0)) * 920.0 + vec3<f32>(61.3, 27.8, 19.4)) - n1,
            noise3((p3 + vec3<f32>(0.0, 0.0, e2)) * 920.0 + vec3<f32>(61.3, 27.8, 19.4)) - n1,
        ) / e2;

        normal_delta -= (g1 * 0.000115 + g2 * 0.000052) * exposed_binder;
    }

    // 8. 3D 连续无边界分层脏污/包浆场（致密石子抗污强，污垢主要吃进水泥底浆、气孔与 ITZ）
    let g_warp = vec3<f32>(
        fbm3(p3 * 0.85 + vec3<f32>(4.7, 12.1, 2.3)) - 0.47,
        fbm3(p3 * 0.85 + vec3<f32>(19.3, 3.8, 7.6)) - 0.47,
        fbm3(p3 * 0.85 + vec3<f32>(8.2, 5.1, 16.4)) - 0.47,
    ) * 0.42;
    let macro_n = fbm3(p3 * 1.15 + g_warp + vec3<f32>(21.3, 14.8, 5.7));
    let mid_n = fbm3(p3 * 2.5 + g_warp * 1.2 + vec3<f32>(33.1, 7.4, 19.2));
    let combined_n = macro_n * 0.72 + mid_n * 0.28;
    let grime_field = smoothstep(0.41, 0.53, combined_n);
    let porosity = mix(1.0, cfg.chip_porosity, chip_total);
    let dirt_w = clamp((grime_field + itz_band * 0.22 + pit_mask * 0.30) * cfg.dirt_amount * porosity, 0.0, cfg.dirt_cap);
    let dirt_col = mix(
        srgb_to_linear(cfg.dirt_binder_srgb),
        srgb_to_linear(cfg.dirt_chip_srgb),
        chip_total
    );
    col = mix(col, dirt_col, dirt_w * cfg.dirt_mix_w);

    let traffic_polish = (1.0 - grime_field) * cfg.dirt_amount * 0.09;
    rough = clamp(rough + dirt_w * 0.32 - traffic_polish, 0.14, 0.96);

    // 9. 物理化微磨痕与稀疏砂粒划痕（提高划痕粗糙度，深色石材砂粒划痕带极淡泛白微雾，永不画黑线）
    let sc = grinding_scratches_3d(p3);
    rough = clamp(rough + sc.mask * mix(0.05, 0.11, chip_total) + sc.grit_mask * 0.14, 0.14, 0.96);
    // 深色石子上的锐利砂粒划痕产生极微弱的方解石微粉泛白
    let chalk_w = sc.grit_mask * chip_total * (1.0 - clamp(dot(col, vec3<f32>(0.333)) * 2.2, 0.0, 0.85));
    col = mix(col, col + vec3<f32>(0.035), chalk_w * 0.35);

    // 10. 薄石材固化剂 / 磨光蜡膜（水泥底浆保持颗粒亚光，石子略润泽）
    let wear_mask = clamp(1.0 - grime_field * cfg.dirt_amount * 0.85, 0.15, 1.0);
    let clearcoat = cfg.sealer_strength * wear_mask * (1.0 - pit_mask) * (1.0 - crack_m) * mix(0.18, 0.92, chip_total);
    let clearcoat_rough = clamp(0.22 + grime_field * 0.14 + sc.mask * 0.10, 0.18, 0.48);

    return SurfaceSample3D(col, rough, normal_delta, chip_total, sc.mask, sc.slope, sc.dir, clearcoat, clearcoat_rough);
}

fn terrazzo_surface(input: MaterialInput, params: MaterialParams, cfg: Terrazzo3DConfig) -> MaterialSurface {
    let coords = material_coords(input, params, TERRAZZO_VOLUME_M);
    let s = eval_terrazzo_3d(coords.p, input.normal, cfg, coords.footprint);
    return finish_terrazzo(s, input.normal, params);
}

fn finish_terrazzo(s: SurfaceSample3D, ng: vec3f, params: MaterialParams) -> MaterialSurface {
    let delta = s.normal_delta - ng * dot(s.normal_delta, ng);
    let tangent = surface_tangent(ng, s.scratch_dir);
    let groove = s.scratch_slope * mix(0.025, 0.055, s.chip_mask);
    let n = normalize(ng + clamp(delta, vec3<f32>(-0.42), vec3<f32>(0.42)) + cross(ng, tangent) * groove);
    var surface = material_surface(params, ng, s.albedo, s.roughness, n, tangent);
    surface.anisotropy = mix(0.02, 0.42, s.scratch_mask * mix(0.45, 1.0, s.chip_mask));
    surface.clearcoat = s.clearcoat;
    surface.clearcoat_roughness = s.clearcoat_rough;
    return surface;
}

fn stone_preset(id: i32) -> Terrazzo3DConfig {
    switch id {
        case 1: { // White binder, colored chips
            return Terrazzo3DConfig(1, vec3f(0.84, 0.84, 0.80),
                0.30, 0.14, 0.15, 0.58, 0.88, 0.85,
                vec3f(0.56, 0.50, 0.41), vec3f(0.56, 0.50, 0.41),
                0.42, 0.52, 0.72, 0.56);
        }
        case 2: { // White binder, black chips
            return Terrazzo3DConfig(2, vec3f(0.56, 0.56, 0.545),
                0.48, 0.28, 0.22, 0.68, 0.74, 0.46,
                vec3f(0.25, 0.22, 0.18), vec3f(0.25, 0.22, 0.18),
                0.50, 0.76, 0.88, 0.60);
        }
        default: { // Gray binder, white chips
            return Terrazzo3DConfig(0, vec3f(0.34, 0.32, 0.30),
                0.58, 0.45, 0.20, 0.62, 0.86, 0.56,
                vec3f(0.10, 0.08, 0.06), vec3f(0.36, 0.30, 0.22),
                0.62, 0.88, 0.92, 0.64);
        }
    }
}
// Default for both native and gallery previews. A later directive overrides it.
// @bake-size 2048x2048
struct BakeOutput {
    @location(0) albedo_rough: vec4<f32>,
    @location(1) normal_height: vec4<f32>,
    @location(2) aniso_data: vec4<f32>,
};

@group(0) @binding(1) var stone_base: texture_2d<f32>;
@group(0) @binding(2) var stone_sampler: sampler;
@group(0) @binding(3) var stone_relief: texture_2d<f32>;
@group(0) @binding(4) var stone_finish: texture_2d<f32>;

// Bake only intrinsic surface data. Tint and normal strength remain draw parameters.
fn bake_stone(input: MaterialInput, scale: f32, offset: vec3f, cfg: Terrazzo3DConfig) -> BakeOutput {
    var params = default_material_params();
    params.scale = scale;
    params.offset = offset;
    let s = terrazzo_surface(input, params, cfg);
    return pack_stone(s, input.normal);
}

fn pack_stone(s: MaterialSurface, n: vec3f) -> BakeOutput {
    let delta = s.normal - n;
    return BakeOutput(vec4f(s.albedo, s.roughness),
        vec4f((delta * 190.0 + 128.0) / 255.0, s.clearcoat),
        vec4f((s.tangent * s.anisotropy * 300.0 + 128.0) / 255.0, s.clearcoat_roughness));
}

fn sample_stone(uv: vec2f, dx: vec2f, dy: vec2f) -> BakeOutput {
    let base = textureSampleGrad(stone_base, stone_sampler, uv, dx, dy);
    let relief = textureSampleGrad(stone_relief, stone_sampler, uv, dx, dy);
    let finish = textureSampleGrad(stone_finish, stone_sampler, uv, dx, dy);
    return BakeOutput(base, relief, finish);
}

fn unpack_stone(n: vec3f, params: MaterialParams, data: BakeOutput) -> MaterialSurface {
    let base = data.albedo_rough;
    let relief = data.normal_height;
    let finish = data.aniso_data;
    let normal = normalize(n + (relief.rgb * 255.0 - 128.0) / 190.0);
    let tangent = (finish.rgb * 255.0 - 128.0) / 300.0;
    var s = material_surface(params, n, base.rgb, base.a, normal, tangent);
    s.anisotropy = length(tangent);
    s.clearcoat = relief.a;
    s.clearcoat_roughness = finish.a;
    return s;
}

fn read_stone(n: vec3f, params: MaterialParams, uv: vec2f, dx: vec2f, dy: vec2f) -> MaterialSurface {
    return unpack_stone(n, params, sample_stone(uv, dx, dy));
}
const SPHERE_RADIUS_M = 0.300;
const BOX_HALF_SIZE_M = vec3f(SPHERE_RADIUS_M);

override SURFACE_BOX: bool = false;
override SURFACE_SCALE: f32 = 1.0;

// Three axis columns, two sign rows. Extend the sphere into the gutters;
// replicate the boundary on flat faces so filtering cannot cross atlas islands.
const GRID = vec2f(3, 2);
// Each 2240-square cell reserves 96 texels on each edge for filtering.
// @bake-size 6720x4480
const SPAN = 2048.0 / 2240.0;

fn bake_atlas(uv: vec2f, cfg: Terrazzo3DConfig) -> BakeOutput {
    let cell = vec2f(uv.x, 1.0 - uv.y) * GRID;
    let axis = min(u32(cell.x), 2u);
    let side = select(-1.0, 1.0, cell.y >= 1.0);
    let xy = (fract(cell) * 2.0 - 1.0) / SPAN;
    let basis = select(vec3f(0), vec3f(1), vec3u(0, 1, 2) == vec3u(axis));
    let face = basis * side;
    let cube = face + basis.zxy * xy.x + basis.yzx * xy.y;
    let n = select(normalize(cube), face, SURFACE_BOX);
    let p = select(n * SPHERE_RADIUS_M, clamp(cube, vec3f(-1), vec3f(1)) * BOX_HALF_SIZE_M, SURFACE_BOX);
    // Differentiate within a face, not across atlas discontinuities.
    let step = 2.0 * fwidth(uv) * GRID / SPAN;
    let a = basis.zxy * step.x;
    let b = basis.yzx * step.y;
    let dx = select((a - n * dot(n, a)) * SPHERE_RADIUS_M / length(cube), a * BOX_HALF_SIZE_M, SURFACE_BOX);
    let dy = select((b - n * dot(n, b)) * SPHERE_RADIUS_M / length(cube), b * BOX_HALF_SIZE_M, SURFACE_BOX);
    return bake_stone(MaterialInput(p, n, n, dx, dy, n), SURFACE_SCALE, vec3f(0), cfg);
}

fn atlas_gradient(dp: vec3f, cube: vec3f, axis: u32, den: f32) -> vec2f {
    let dq = select((dp - cube * (sign(cube[axis]) * dp[axis])) / den, dp / BOX_HALF_SIZE_M, SURFACE_BOX);
    let g = vec2f(dq[(axis + 1u) % 3u], dq[(axis + 2u) % 3u]) * (0.5 * SPAN);
    return g / GRID * min(1.0, 0.015 / max(length(g), 1e-8));
}

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let n = abs(input.normal);
    let axis = select(select(2u, 1u, n.y >= n.z), 0u, n.x >= max(n.y, n.z));
    let den = max(abs(input.position[axis]), 1e-8);
    let cube = select(input.position / den, input.position / BOX_HALF_SIZE_M, SURFACE_BOX);
    let xy = vec2f(cube[(axis + 1u) % 3u], cube[(axis + 2u) % 3u]);
    let cell = vec2f(f32(axis), select(0.0, 1.0, input.normal[axis] > 0.0));
    let uv = (cell + 0.5 + xy * (0.5 * SPAN)) / GRID;
    return read_stone(input.normal, params, uv, atlas_gradient(input.dx, cube, axis, den),
        atlas_gradient(input.dy, cube, axis, den));
}

fn terrazzo_config() -> Terrazzo3DConfig {
    return stone_preset(0);
}

const MATERIAL_MODEL = MODEL_STONE;

@fragment
fn fs_bake(@location(0) uv: vec2f) -> BakeOutput {
    return bake_atlas(uv, terrazzo_config());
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
