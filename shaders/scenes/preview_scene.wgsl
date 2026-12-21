// 通用预览场景（Common Material Sphere Preview）
// 特性：影棚单材质球预览 + 2048×2048 MRT 完整 PBR 烘焙（Albedo/Roughness + Normal/Height + Anisotropy）
//       12 级 Mipmap + 16× 各向异性过滤、四元数 1:1 拖动旋转 + 滚轮缩放 + 1/2/3 预设切换（R 键复位）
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
var terrazzo_tex: texture_2d<f32>;
@group(0) @binding(2)
var terrazzo_sampler: sampler;
@group(0) @binding(3)
var terrazzo_normal_tex: texture_2d<f32>;
@group(0) @binding(4)
var terrazzo_aniso_tex: texture_2d<f32>;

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
// 1. 水磨石材质烘焙（仅在加载/热重载时执行 1 次，自动生成 11 级 Mipmap）
//    PRESET: 0 = 灰底白石 (gray_white), 1 = 白底彩石 (white_color), 2 = 白底黑石 (white_black)
// ==========================================
const PRESET: i32 = 0;

// #include "core/noise.wgsl"
// #include "core/pbr.wgsl"

struct SandResult {
    mask: f32,
    color: vec3<f32>,
    rough: f32,
};

// 可无缝平铺的刚性细砂骨料层：域扭曲 + 大范围随机抖动消除网格感
fn tile_sand_layer(uv: vec2<f32>, scale: f32, density: f32, min_r: f32, max_r: f32, seed: vec2<f32>) -> SandResult {
    let warp = vec2<f32>(
        tile_noise(uv + seed * 0.013, 32.0) - 0.5,
        tile_noise(uv + seed * 0.021 + vec2<f32>(0.31, 0.67), 32.0) - 0.5,
    ) * (1.15 / scale);
    let p = (uv + warp) * scale;
    let i = floor(p);
    let f = fract(p);
    let wi = wrap_cell(i, scale);
    let rnd = dh_hash21(wi + seed);
    if (rnd > density) {
        return SandResult(0.0, vec3<f32>(0.0), 0.74);
    }
    let cid = rnd / density;
    let center = dh_hash22(wi + seed + vec2<f32>(17.3, 41.9)) * 0.66 + 0.17;
    let ang = dh_hash21(wi + seed + vec2<f32>(7.1, 29.3)) * 6.2831853;
    let ca = cos(ang); let sa = sin(ang);
    let rel = f - center;
    let stretch = mix(1.0, 1.38, fract(cid * 19.7));
    let rot = vec2<f32>(rel.x * ca - rel.y * sa, (rel.x * sa + rel.y * ca) * stretch);
    let radius = mix(min_r, max_r, pow(fract(cid * 43.1), 1.8));
    let edge_j = (tile_noise(uv + seed * 0.017, scale * 2.0) - 0.5) * 0.014;
    let d = length(rot) + edge_j;
    let mask = 1.0 - smoothstep(radius * 0.62, radius, d);

    var col = srgb_to_linear(vec3<f32>(0.78, 0.77, 0.74));
    var rough: f32 = 0.38 + fract(cid * 13.3) * 0.12;
    if (cid < 0.15) {
        col = srgb_to_linear(vec3<f32>(0.18, 0.18, 0.17));
        rough = 0.72 + fract(cid * 23.1) * 0.12;
    } else if (cid < 0.40) {
        col = srgb_to_linear(vec3<f32>(0.62, 0.56, 0.48));
        rough = 0.52 + fract(cid * 31.7) * 0.12;
    }
    let shade = 0.88 + fract(cid * 57.9) * 0.24;
    return SandResult(mask, col * shade, rough);
}

fn tile_pinhole_mask(uv: vec2<f32>, scale: f32) -> f32 {
    let p = uv * scale;
    let i = floor(p);
    let f = fract(p);
    let wi = wrap_cell(i, scale);
    let rnd = dh_hash21(wi + vec2<f32>(53.1, 17.9));
    if (rnd > 0.30) { return 0.0; }
    let center = dh_hash22(wi + vec2<f32>(11.3, 41.7)) * 0.42 + 0.29;
    let ang = dh_hash21(wi + vec2<f32>(7.7, 23.1)) * 6.2831853;
    let ca = cos(ang); let sa = sin(ang);
    let rel = f - center;
    let rot = vec2<f32>(rel.x * ca - rel.y * sa, (rel.x * sa + rel.y * ca) * mix(1.0, 1.45, fract(rnd * 13.1)));
    let radius = mix(0.062, 0.140, pow(fract(rnd * 27.3), 1.25));
    let edge_j = (tile_noise(uv + vec2<f32>(0.11, 0.23), scale * 2.0) - 0.5) * 0.022;
    return 1.0 - smoothstep(radius * 0.5, radius, length(rot) + edge_j);
}

struct ChipResult {
    mask: f32,
    color_id: f32,
    available: f32,
    cell_id: vec2<f32>,
    edge_fade: f32,
    local_pos: vec2<f32>,
};

fn terrazzo_layer(uv: vec2<f32>, scale: f32, density: f32, shrink: f32) -> ChipResult {
    let p = uv * scale;
    let i = floor(p);
    let f = fract(p);

    var f1: f32 = 8.0;
    var f2: f32 = 8.0;
    var f1_chip: f32 = 8.0;
    var min_cell = vec2<f32>(0.0);
    var min_diff = vec2<f32>(0.0);

    // 5×5 邻域 + 周期包裹，保证 f2 与 f1_chip 处处连续无缝
    for (var y: i32 = -2; y <= 2; y++) {
        for (var x: i32 = -2; x <= 2; x++) {
            let neighbor = vec2<f32>(f32(x), f32(y));
            let cell = wrap_cell(i + neighbor, scale);
            let diff = neighbor + dh_hash22(cell) - f;
            let d = dot(diff, diff);

            if (dh_hash21(cell) < density && d < f1_chip) {
                f1_chip = d;
            }

            if (d < f1) {
                f2 = f1;
                f1 = d;
                min_cell = cell;
                min_diff = diff;
            } else if (d < f2) {
                f2 = d;
            }
        }
    }

    // 低频折线 ridged 边缘扰动（周期噪声保证平铺无缝）
    let raw_edge_dist = sqrt(f2) - sqrt(f1);
    let n1 = abs(tile_noise(uv + vec2<f32>(0.13, 0.27), scale * 2.0) * 2.0 - 1.0) - 0.5;
    let n2 = abs(tile_noise(uv + vec2<f32>(0.41, 0.19), scale * 5.0) * 2.0 - 1.0) - 0.5;
    let edge_noise = n1 * 0.095 + n2 * 0.035;
    let edge_dist = raw_edge_dist + edge_noise;
    let aa = 1.2 * scale / 2048.0;
    let cell_rnd = dh_hash21(min_cell);

    if (cell_rnd >= density) {
        let dist_to_chip = sqrt(f1_chip) - sqrt(f1);
        let avail = smoothstep(0.0, max(aa * 2.0, 0.04), dist_to_chip);
        return ChipResult(0.0, 0.0, avail, min_cell, 1.0, -min_diff);
    }

    let cell_guard = smoothstep(0.0, aa * 1.5, raw_edge_dist);
    let mask = smoothstep(shrink, shrink + aa, edge_dist) * cell_guard;
    let edge_fade = smoothstep(shrink, shrink + 0.18, edge_dist);
    return ChipResult(mask, cell_rnd / density, 0.0, min_cell, edge_fade, -min_diff);
}

fn chip_color(color_id: f32, uv: vec2<f32>, cell_id: vec2<f32>, edge_fade: f32, local_pos: vec2<f32>, binder_col: vec3<f32>) -> vec3<f32> {
    var base = srgb_to_linear(vec3<f32>(0.92, 0.92, 0.88));
    if (PRESET == 1) {
        // 白底彩石：保持原有大类比例（深色 3% / 暖彩石 13% / 灰石 18% / 浅白与米白 66%），类内细分矿石色
        base = srgb_to_linear(vec3<f32>(0.75, 0.74, 0.69));
        if (color_id < 0.004) { base = srgb_to_linear(vec3<f32>(0.20, 0.22, 0.22)); }
        else if (color_id < 0.030) { base = srgb_to_linear(vec3<f32>(0.22, 0.27, 0.26)); }
        else if (color_id < 0.090) { base = srgb_to_linear(vec3<f32>(0.55, 0.38, 0.31)); }
        else if (color_id < 0.125) { base = srgb_to_linear(vec3<f32>(0.68, 0.54, 0.49)); }
        else if (color_id < 0.160) { base = srgb_to_linear(vec3<f32>(0.65, 0.54, 0.39)); }
        else if (color_id < 0.240) { base = srgb_to_linear(vec3<f32>(0.58, 0.61, 0.62)); }
        else if (color_id < 0.280) { base = srgb_to_linear(vec3<f32>(0.63, 0.66, 0.59)); }
        else if (color_id < 0.340) { base = srgb_to_linear(vec3<f32>(0.66, 0.64, 0.61)); }
        else if (color_id < 0.650) { base = srgb_to_linear(vec3<f32>(0.82, 0.81, 0.77)); }
    } else if (PRESET == 2) {
        // 白底黑石
        base = srgb_to_linear(vec3<f32>(0.15, 0.15, 0.15));
        if (color_id < 0.08) { base = srgb_to_linear(vec3<f32>(0.23, 0.23, 0.23)); }
        else if (color_id < 0.22) { base = srgb_to_linear(vec3<f32>(0.19, 0.19, 0.20)); }
    } else {
        // 灰底白石
        if (color_id < 0.001) { base = srgb_to_linear(vec3<f32>(0.22, 0.24, 0.23)); }
        else if (color_id < 0.02) { base = srgb_to_linear(vec3<f32>(0.71, 0.61, 0.48)); }
        else if (color_id < 0.12) { base = srgb_to_linear(vec3<f32>(0.68, 0.68, 0.68)); }
    }

    let cell_off = dh_hash22(cell_id + vec2<f32>(19.3, 47.1));
    let shade = (fract(color_id * 37.13) - 0.5) * 0.28;
    let warm = (dh_hash21(cell_id + vec2<f32>(3.7, 9.2)) - 0.5) * 0.08;
    let tint = vec3<f32>(1.0 + warm, 1.0, 1.0 - warm);

    // 每颗石子独立的矿脉斑驳频率与强度（纯乘法着色，避免发白边）
    let vein_period = mix(48.0, 112.0, dh_hash21(cell_id + vec2<f32>(41.2, 11.8)));
    let vein_amp = mix(0.08, 0.42, dh_hash21(cell_id + vec2<f32>(53.7, 29.4)));
    let vein = tile_fbm(uv + cell_off, floor(vein_period));
    let mineral = tile_noise(uv + cell_off * 1.7, 256.0);

    // 每颗石子随机的渐变强度与方向
    let ang = dh_hash21(cell_id + vec2<f32>(7.1, 13.3)) * 6.2831853;
    let grad_amp = mix(0.02, 0.24, pow(dh_hash21(cell_id + vec2<f32>(23.9, 61.5)), 1.4));
    let dir_t = clamp(dot(local_pos, vec2<f32>(cos(ang), sin(ang))) * 1.6 + 0.5, 0.0, 1.0);
    let dir_grad = mix(1.0 - grad_amp, 1.0 + grad_amp * 0.85, dir_t);

    // 每颗石子随机的边缘→核心明暗倾向
    let radial_bias = (dh_hash21(cell_id + vec2<f32>(71.3, 19.7)) - 0.5) * 0.16;
    let depth_grad = smoothstep(0.0, 1.0, edge_fade);
    let radial_mod = mix(1.0 + radial_bias, 1.0 - radial_bias, depth_grad);

    let core_col = base * tint * (1.0 + shade) * (1.0 + (vein - 0.5) * vein_amp * 2.0) * (0.94 + 0.12 * mineral) * dir_grad;
    var stone = core_col * radial_mod;

    if (PRESET == 0) {
        // 白石灰褐/土黄云斑脏点
        let stain_n = tile_fbm(uv + cell_off * 2.3, 64.0);
        let stain_mask = smoothstep(0.48, 0.80, stain_n) * mix(0.0, 0.45, dh_hash21(cell_id + vec2<f32>(91.4, 17.2)));
        let stain_col = srgb_to_linear(vec3<f32>(0.54, 0.49, 0.42));
        stone = mix(stone, stain_col, stain_mask);
    } else if (PRESET == 2) {
        // 黑石柔和板岩斑驳（无斑马条纹）
        let mottle_b = tile_fbm(uv + cell_off * 1.9, 48.0);
        stone *= 0.84 + 0.34 * mottle_b;
    }

    let rim_bleed = smoothstep(0.0, 0.20, edge_fade);
    let bleed_amt = mix(0.0, 0.12, dh_hash21(cell_id + vec2<f32>(83.1, 37.9)));
    stone = mix(mix(stone, binder_col, bleed_amt), stone, rim_bleed);
    return stone;
}

struct ScratchResult {
    mask: f32,
    slope: f32,
    dir: vec2<f32>,
};

// 极稀疏局部细环磨痕（烘焙到 Normal / Anisotropy 通道，不污染 Albedo）
fn grinding_scratches(uv: vec2<f32>) -> ScratchResult {
    var total_mask: f32 = 0.0;
    var total_slope: f32 = 0.0;
    var dom_gate: f32 = 0.0;
    var dom_dir = vec2<f32>(0.85, 0.52);

    var centers = array<vec2<f32>, 3>(
        vec2<f32>(-0.35, -0.25),
        vec2<f32>(1.45, 0.15),
        vec2<f32>(0.25, 1.55),
    );
    var seeds = array<f32, 3>(1.7, 11.3, 23.9);

    for (var i: i32 = 0; i < 3; i++) {
        let rel = uv - centers[i];
        let r = length(rel);
        let ang = atan2(rel.y, rel.x);
        let t_dir = vec2<f32>(-rel.y, rel.x) / max(r, 0.0001);

        let patch_mask = smoothstep(0.67, 0.79, tile_noise(uv + vec2<f32>(seeds[i] * 0.037, seeds[i] * 0.053), 6.0));
        let seg_gate = smoothstep(0.54, 0.70, tile_noise(vec2<f32>(ang * 0.85 + seeds[i] * 0.11, r * 3.0 + seeds[i] * 0.07), 6.0));
        let local_gate = patch_mask * seg_gate;
        if (local_gate < 0.001) { continue; }

        let freq = 980.0 + f32(i) * 110.0;
        let phase_n = tile_noise(vec2<f32>(r * 4.5 + seeds[i] * 0.13, ang * 0.25 + seeds[i] * 0.09), 6.0) * 4.5;
        let track = r * freq + phase_n;
        let f_track = fract(track) - 0.5;
        let track_rnd = dh_hash21(vec2<f32>(floor(track), f32(i) * 19.3 + 4.1));
        let track_on = select(0.0, 1.0, track_rnd > 0.18);

        let width = mix(0.075, 0.145, fract(track_rnd * 17.3));
        let groove = exp(-(f_track * f_track) / (width * width)) * local_gate * track_on;
        let slope = (-f_track / width) * groove;

        if (local_gate > dom_gate) {
            dom_gate = local_gate;
            total_mask = groove;
            total_slope = slope;
            dom_dir = t_dir;
        }
    }

    return ScratchResult(clamp(total_mask, 0.0, 1.0), clamp(total_slope, -2.2, 2.2), normalize(dom_dir));
}

struct BakeOutput {
    @location(0) albedo_rough: vec4<f32>,
    @location(1) normal_height: vec4<f32>,
    @location(2) aniso_data: vec4<f32>,
};

// MRT 完整 PBR 烘焙入口：
//   @location(0): RGB = 线性 Albedo, A = Roughness
//   @location(1): RGB = 切线空间 Normal (0..1), A = Height (0..1)
//   @location(2): RG  = 磨痕切线方向 (0..1), B = 磨痕各向异性强度, A = 石子遮罩
@fragment
fn fs_bake(in: VertexOutput) -> BakeOutput {
    let uv = in.uv;

    // 1. 水化水泥石基体（按 PRESET 切换底色与脏污参数）
    var base_col = srgb_to_linear(vec3<f32>(0.33, 0.31, 0.29));
    var d1: f32 = 0.4; var s1: f32 = 0.18;
    var d2: f32 = 0.85; var s2: f32 = 0.28;
    var sand_d1: f32 = 0.72; var sand_d2: f32 = 0.85;
    var dirt_amount: f32 = 0.58;
    var dirt_porosity_chip: f32 = 0.62;
    var dirt_mix_w: f32 = 0.88;
    var dirt_cap: f32 = 0.92;
    var pit_dark: f32 = 0.62;

    if (PRESET == 1) {
        base_col = srgb_to_linear(vec3<f32>(0.86, 0.85, 0.81));
        dirt_amount = 0.30;
        dirt_porosity_chip = 0.42;
        dirt_mix_w = 0.52;
        dirt_cap = 0.72;
        pit_dark = 0.52;
    } else if (PRESET == 2) {
        base_col = srgb_to_linear(vec3<f32>(0.54, 0.54, 0.53));
        d1 = 0.8; s1 = 0.23;
        d2 = 0.6; s2 = 0.28;
        sand_d1 = 0.74; sand_d2 = 0.86;
        dirt_amount = 0.48;
        dirt_porosity_chip = 0.50;
        dirt_mix_w = 0.76;
        dirt_cap = 0.88;
        pit_dark = 0.58;
    }

    var col = base_col;
    let mottle = tile_fbm(uv + vec2<f32>(0.11, 0.43), 6.0);
    let mottle2 = tile_fbm(uv + vec2<f32>(0.67, 0.23), 14.0);
    let micro = tile_noise(uv + vec2<f32>(0.29, 0.71), 96.0);

    let binder_tint = mix(vec3<f32>(0.91, 0.92, 0.95), vec3<f32>(1.07, 1.03, 0.95), mottle);
    col *= binder_tint * (0.86 + 0.26 * mottle2);
    col *= 0.95 + 0.10 * micro;
    let clean_binder = col;

    // 机械磨平：底浆哑光 (0.66~0.86)，石子温润 (0.28~0.46)
    let scratch = (tile_noise(uv + vec2<f32>(0.17, 0.59), 180.0) - 0.5) * 0.05;
    var rough: f32 = 0.74 + (mottle - 0.5) * 0.16 + scratch;

    // 2. 第一层大石子
    let layer1 = terrazzo_layer(uv, 80.0, d1, s1);
    let c1 = chip_color(layer1.color_id, uv, layer1.cell_id, layer1.edge_fade, layer1.local_pos, clean_binder);
    col = mix(col, c1, layer1.mask);
    let r1 = 0.28 + fract(layer1.color_id * 13.7) * 0.12 + scratch;
    rough = mix(rough, r1, layer1.mask);

    // 3. 第二层小石子
    let uv2 = uv + vec2<f32>(0.37, 0.61);
    let layer2 = terrazzo_layer(uv2, 100.0, d2, s2);
    let m2 = layer2.mask * layer1.available;
    let c2 = chip_color(layer2.color_id, uv2, layer2.cell_id, layer2.edge_fade, layer2.local_pos, clean_binder);
    col = mix(col, c2, m2);
    let r2 = 0.32 + fract(layer2.color_id * 13.7) * 0.12 + scratch;
    rough = mix(rough, r2, m2);

    // 4. 暴露底浆中的刚性细砂骨料（3 层无缝平铺）
    let chip_total = clamp(layer1.mask + m2, 0.0, 1.0);
    let exposed_binder = 1.0 - smoothstep(0.0, 0.35, chip_total);

    let sand1 = tile_sand_layer(uv, 310.0, sand_d1, 0.060, 0.160, vec2<f32>(13.7, 29.1));
    let sm1 = sand1.mask * exposed_binder;
    col = mix(col, sand1.color, sm1 * 0.78);
    rough = mix(rough, sand1.rough, sm1 * 0.75);

    let sand2 = tile_sand_layer(uv + vec2<f32>(0.41, 0.73), 560.0, sand_d2, 0.060, 0.160, vec2<f32>(71.3, 19.7));
    let sm2 = sand2.mask * exposed_binder * (1.0 - sm1);
    col = mix(col, sand2.color, sm2 * 0.72);
    rough = mix(rough, sand2.rough, sm2 * 0.68);

    let sand3 = tile_sand_layer(uv + vec2<f32>(0.19, 0.53), 860.0, 0.88, 0.065, 0.155, vec2<f32>(37.9, 61.4));
    let sm3 = sand3.mask * exposed_binder * (1.0 - clamp(sm1 + sm2, 0.0, 1.0));
    col = mix(col, sand3.color, sm3 * 0.60);
    rough = mix(rough, sand3.rough, sm3 * 0.55);

    // 5. 成片聚集的椭圆微气孔（仅在暴露底浆处出现）
    let cluster = smoothstep(0.38, 0.78, tile_noise(uv + vec2<f32>(0.23, 0.61), 11.0));
    let pit = tile_pinhole_mask(uv, 125.0) * exposed_binder * cluster;
    col *= 1.0 - pit * pit_dark;
    rough = mix(rough, 0.94, pit);

    // 6. 连续无边界的大片脏污渐变场（按基底调整强度与色相，无硬边缘与水渍环）
    let g_warp = vec2<f32>(
        tile_fbm(uv + vec2<f32>(0.17, 0.41), 2.0) - 0.47,
        tile_fbm(uv + vec2<f32>(0.73, 0.19), 2.0) - 0.47,
    ) * 0.18;
    let macro_n = tile_fbm(uv + g_warp + vec2<f32>(0.31, 0.57), 2.0);
    let mid_n = tile_fbm(uv + g_warp * 1.2 + vec2<f32>(0.63, 0.29), 5.0);
    let combined_n = macro_n * 0.72 + mid_n * 0.28;
    let grime_field = smoothstep(0.41, 0.53, combined_n);
    let porosity = mix(1.0, dirt_porosity_chip, chip_total);
    let dirt_w = clamp(grime_field * dirt_amount * porosity, 0.0, dirt_cap);

    var dirt_col = mix(
        srgb_to_linear(vec3<f32>(0.10, 0.08, 0.06)),
        srgb_to_linear(vec3<f32>(0.36, 0.30, 0.22)),
        chip_total
    );
    if (PRESET == 1) {
        dirt_col = srgb_to_linear(vec3<f32>(0.56, 0.50, 0.41));
    } else if (PRESET == 2) {
        dirt_col = srgb_to_linear(vec3<f32>(0.25, 0.22, 0.18));
    }
    col = mix(col, dirt_col, dirt_w * dirt_mix_w);
    let traffic_polish = (1.0 - grime_field) * dirt_amount * 0.09;
    rough = clamp(rough + dirt_w * 0.32 - traffic_polish, 0.20, 0.96);

    // 7. 计算切线空间法线（微气孔凹陷 + 磨痕凹槽倾斜）与各向异性方向图
    let eps = 0.0005;
    let pit_dx = (tile_pinhole_mask(uv + vec2<f32>(eps, 0.0), 125.0) - tile_pinhole_mask(uv - vec2<f32>(eps, 0.0), 125.0)) * exposed_binder * cluster;
    let pit_dy = (tile_pinhole_mask(uv + vec2<f32>(0.0, eps), 125.0) - tile_pinhole_mask(uv - vec2<f32>(0.0, eps), 125.0)) * exposed_binder * cluster;
    let sc = grinding_scratches(uv);
    let b_dir = vec2<f32>(-sc.dir.y, sc.dir.x);
    let groove_tilt = sc.slope * mix(0.32, 0.68, chip_total);

    let nx = clamp(-pit_dx * 0.35 + b_dir.x * groove_tilt, -0.85, 0.85);
    let ny = clamp(-pit_dy * 0.35 + b_dir.y * groove_tilt, -0.85, 0.85);
    let t_normal = normalize(vec3<f32>(nx, ny, 1.0));
    let height = clamp(0.50 - pit * 0.25 + sc.mask * 0.05, 0.0, 1.0);
    let eff_rough = clamp(rough - sc.mask * 0.12 * chip_total, 0.14, 0.96);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(col, eff_rough);
    out.normal_height = vec4<f32>(t_normal * 0.5 + 0.5, height);
    out.aniso_data = vec4<f32>(sc.dir * 0.5 + 0.5, sc.mask, chip_total);
    return out;
}

// ==========================================
// 2. 烘焙水磨石纹理采样（硬件 Mipmap + 16x 各向异性过滤）
// ==========================================

struct Material {
    albedo: vec3<f32>,
    roughness: f32,
    metallic: f32,
    normal_ts: vec3<f32>,
    scratch_dir: vec2<f32>,
    scratch_mask: f32,
    chip_mask: f32,
};

fn sample_terrazzo_2d(uv: vec2<f32>, ddx: vec2<f32>, ddy: vec2<f32>) -> Material {
    let ar = textureSampleGrad(terrazzo_tex, terrazzo_sampler, uv, ddx, ddy);
    let nh = textureSampleGrad(terrazzo_normal_tex, terrazzo_sampler, uv, ddx, ddy);
    let ad = textureSampleGrad(terrazzo_aniso_tex, terrazzo_sampler, uv, ddx, ddy);
    let n_ts = normalize(nh.xyz * 2.0 - 1.0);
    let s_dir_raw = ad.xy * 2.0 - 1.0;
    let s_dir = s_dir_raw / max(length(s_dir_raw), 0.0001);
    return Material(ar.rgb, ar.a, 0.0, n_ts, s_dir, ad.b, ad.a);
}

// 三平面映射（Triplanar Mapping），采样全套 PBR 贴图并使用硬件偏导数自动选 Mipmap
fn sample_terrazzo_3d(p: vec3<f32>, n: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> Material {
    let w = pow(abs(n), vec3<f32>(6.0));
    let weights = w / (w.x + w.y + w.z);

    let ar = textureSampleGrad(terrazzo_tex, terrazzo_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(terrazzo_tex, terrazzo_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(terrazzo_tex, terrazzo_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
    let nh = textureSampleGrad(terrazzo_normal_tex, terrazzo_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(terrazzo_normal_tex, terrazzo_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(terrazzo_normal_tex, terrazzo_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
    let ad = textureSampleGrad(terrazzo_aniso_tex, terrazzo_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(terrazzo_aniso_tex, terrazzo_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(terrazzo_aniso_tex, terrazzo_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;

    let n_ts = normalize(nh.xyz * 2.0 - 1.0);
    let s_dir_raw = ad.xy * 2.0 - 1.0;
    let s_dir = s_dir_raw / max(length(s_dir_raw), 0.0001);
    return Material(ar.rgb, ar.a, 0.0, n_ts, s_dir, ad.b, ad.a);
}

// ==========================================
// 2. 影棚单材质球预览（无静物展台，与 preview/*.png 统一）
// ==========================================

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
    let hit = disc >= 0.0;
    let t = select(0.0, -b - sqrt(max(disc, 0.0)), hit);
    let pos = ro + rd * t;
    let Ng = normalize(pos);
    let Nrot = normalize(quat_rotate(u.quat, Ng));

    let tile = 0.55;
    let p_obj = Nrot * tile;
    let dpx = dpdx(p_obj);
    let dpy = dpdy(p_obj);

    if (hit && t > 0.0) {
        let V = -rd;
        let mat = sample_terrazzo_3d(p_obj, Nrot, dpx, dpy);

        let up_ref = select(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(0.0, 0.0, 1.0), abs(Ng.y) > 0.99);
        let T = normalize(cross(up_ref, Ng));
        let B = cross(Ng, T);
        let N = normalize(T * mat.normal_ts.x + B * mat.normal_ts.y + Ng * mat.normal_ts.z);
        let T_s = normalize(T * mat.scratch_dir.x + B * mat.scratch_dir.y);
        let B_s = normalize(cross(N, T_s));

        let aniso = mix(0.08, 0.78, mat.scratch_mask * mat.chip_mask);
        let key_dir = vec3<f32>(0.62, 0.72, 0.60);
        var shaded = eval_aniso_ggx(N, T_s, B_s, V, key_dir, vec3<f32>(2.45, 2.30, 2.08), mat.albedo, mat.roughness, aniso);
        shaded += eval_aniso_ggx(N, T_s, B_s, V, vec3<f32>(-0.85, 0.35, 0.30), vec3<f32>(0.75, 0.88, 1.05), mat.albedo, mat.roughness, aniso);

        let R = reflect(-V, N);
        let NdotV = max(dot(N, V), 0.001);
        let f_ibl = 0.04 + (max((1.0 - mat.roughness) * 0.86 + 0.14, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
        shaded += studio_env_color(R, mat.roughness) * f_ibl * (1.0 - mat.roughness * 0.62) * 1.18;
        shaded += mat.albedo * studio_env_color(N, 1.0) * 0.42;
        shaded += mat.albedo * vec3<f32>(0.16, 0.15, 0.14) * max(-Ng.y, 0.0) * 0.45;

        let rim = pow(1.0 - max(dot(Ng, V), 0.0), 3.0);
        shaded += vec3<f32>(0.08, 0.085, 0.095) * rim;
        col = shaded;
    }

    return vec4<f32>(aces_tonemap(col), 1.0);
}
