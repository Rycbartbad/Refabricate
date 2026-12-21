// core/terrazzo_2d.wgsl — 统一 2D 无缝平铺水磨石烘焙、采样（含正确三平面法线）与双层 PBR 核心
// 特性：
//   - 三层级配 2D 无缝凸多边形碎石（质心排斥 + 环形幂平面隔离：零凹角啃切、零拼图感、零平铺接缝）
//   - 局部石子坐标定向大理石细脉、花岗斑晶、半透石英纵深、按岩种分级粗糙度与逐粒微倾角
//   - 预设定制棱角细砂、锐缘立体凹碗气孔、极稀疏无缝底浆发丝裂纹
//   - 100% 可无缝平铺的微弱行星弧痕与稀疏砂粒划痕（无黑条纹、无 UV 接缝）
//   - 修复 Triplanar 切线空间法线与各向异性切线映射；支持金属度 + 垂直各向异性 + 固化剂 Clearcoat

// #include "core/noise.wgsl"
// #include "core/pbr.wgsl"

struct BakeOutput {
    @location(0) albedo_rough: vec4<f32>,
    @location(1) normal_height: vec4<f32>,
    @location(2) aniso_data: vec4<f32>,
};

struct ChipHit2D {
    sd: f32,              // UV 空间有符号距离（< 0 在石子内部）
    edge_grad: vec2<f32>, // UV 空间指向石子外侧的局部边缘梯度
    color_id: f32,
    cell_id: vec2<f32>,
    center_uv: vec2<f32>, // [0, 1) 空间石子质心
    radius_uv: f32,       // UV 空间近似半径
    local_pos: vec2<f32>, // 归一化局部坐标（天然跨 UV 边界连续）
};

struct SandSample2D {
    mask: f32,
    color: vec3<f32>,
    rough: f32,
};

struct PinholeSample2D {
    mask: f32,
    depth: f32,
    grad: vec2<f32>,
};

struct ScratchSample2D {
    mask: f32,
    grit_mask: f32,
    slope: f32,
    dir: vec2<f32>,
};

struct TerrazzoMat2D {
    albedo: vec3<f32>,
    roughness: f32,
    metallic: f32,
    normal_ts: vec3<f32>,
    scratch_dir: vec2<f32>,
    scratch_mask: f32,
    chip_mask: f32,
};

struct TerrazzoTriplanarSample {
    albedo: vec3<f32>,
    roughness: f32,
    normal_obj: vec3<f32>,
    scratch_dir_obj: vec3<f32>,
    scratch_mask: f32,
    chip_mask: f32,
};

// 轻量 2D 周期 Voronoi 活跃石子距离查询（用于上层碎石质心安全距剔除）
fn query_voronoi_clearance_2d(
    uv: vec2<f32>,
    scale: f32,
    density: f32,
    shrink_base: f32,
    shrink_var: f32,
    seed: vec2<f32>
) -> f32 {
    let p = uv * scale;
    let i = floor(p);
    let f = fract(p);

    var f1: f32 = 8.0;
    var f2: f32 = 8.0;
    var f1_chip: f32 = 8.0;
    var min_cell = vec2<f32>(0.0);

    for (var y: i32 = -2; y <= 2; y++) {
        for (var x: i32 = -2; x <= 2; x++) {
            let neighbor = vec2<f32>(f32(x), f32(y));
            let cell = wrap_cell(i + neighbor, scale);
            let diff = neighbor + dh_hash22(cell + seed) - f;
            let d = dot(diff, diff);

            if (dh_hash21(cell + seed) < density && d < f1_chip) {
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

    let cell_rnd = dh_hash21(min_cell + seed);
    if (cell_rnd >= density) {
        return max(sqrt(f1_chip) - sqrt(f1), 0.0) + shrink_base * 0.5;
    }

    let raw_edge = sqrt(f2) - sqrt(f1);
    let shrink = shrink_base + (dh_hash21(min_cell + seed + vec2<f32>(23.1, 79.3)) - 0.5) * shrink_var;
    return shrink - raw_edge;
}

// 2D 周期无缝 Voronoi 碎石层（5×5 周期包裹 + ridged 天然碎石断口 + 安全最小缝宽约束）
fn voronoi_stone_layer_2d(
    uv: vec2<f32>,
    scale: f32,
    density: f32,
    shrink_base: f32,
    shrink_var: f32,
    min_guard: f32,
    seed: vec2<f32>
) -> ChipHit2D {
    let p = uv * scale;
    let i = floor(p);
    let f = fract(p);

    var f1: f32 = 8.0;
    var f2: f32 = 8.0;
    var min_cell = vec2<f32>(0.0);
    var min_nb = vec2<f32>(0.0);
    var min_diff = vec2<f32>(0.0);
    var sec_diff = vec2<f32>(1.0, 0.0);

    for (var y: i32 = -2; y <= 2; y++) {
        for (var x: i32 = -2; x <= 2; x++) {
            let neighbor = vec2<f32>(f32(x), f32(y));
            let cell = wrap_cell(i + neighbor, scale);
            let diff = neighbor + dh_hash22(cell + seed) - f;
            let d = dot(diff, diff);

            if (d < f1) {
                f2 = f1;
                sec_diff = min_diff;
                f1 = d;
                min_cell = cell;
                min_nb = neighbor;
                min_diff = diff;
            } else if (d < f2) {
                f2 = d;
                sec_diff = diff;
            }
        }
    }

    let cell_rnd = dh_hash21(min_cell + seed);
    let center_uv = fract((i + min_nb + dh_hash22(min_cell + seed)) / scale);
    let raw_edge_dist = sqrt(f2) - sqrt(f1);
    let edge_grad = normalize(sec_diff - min_diff + vec2<f32>(0.0001, 0.0));

    if (cell_rnd >= density) {
        return ChipHit2D(4.0, edge_grad, 0.0, min_cell + seed, center_uv, 0.35 / scale, -min_diff);
    }

    let n1 = abs(tile_noise(uv + vec2<f32>(0.13, 0.27), scale * 2.0) * 2.0 - 1.0) - 0.5;
    let n2 = abs(tile_noise(uv + vec2<f32>(0.41, 0.19), scale * 5.0) * 2.0 - 1.0) - 0.5;
    let edge_noise = n1 * 0.095 + n2 * 0.035;
    let edge_dist = raw_edge_dist + edge_noise;
    let shrink = clamp(shrink_base + (dh_hash21(min_cell + seed + vec2<f32>(23.1, 79.3)) - 0.5) * shrink_var, min_guard + 0.04, 0.40);

    let sd_cell = max(shrink - edge_dist, min_guard - raw_edge_dist);
    let cid = dh_hash21(min_cell + seed + vec2<f32>(67.9, 13.7));
    let approx_rad = clamp(0.46 - shrink * 0.65, 0.18, 0.42) / scale;
    return ChipHit2D(sd_cell / scale, edge_grad, cid, min_cell + seed, center_uv, approx_rad, -min_diff);
}

// 2D 周期棱角细砂（安全留白杜绝切边 + 预设矿物配色）
fn tile_sand_layer_2d(
    uv: vec2<f32>,
    scale: f32,
    density: f32,
    min_r: f32,
    max_r: f32,
    seed: vec2<f32>,
    preset_id: i32
) -> SandSample2D {
    let warp = vec2<f32>(
        tile_noise(uv + seed * 0.013, 32.0) - 0.5,
        tile_noise(uv + seed * 0.021 + vec2<f32>(0.31, 0.67), 32.0) - 0.5,
    ) * (0.95 / scale);
    let p = (uv + warp) * scale;
    let i = floor(p);
    let f = fract(p);
    let wi = wrap_cell(i, scale);
    let rnd = dh_hash21(wi + seed);
    if (rnd > density) {
        return SandSample2D(0.0, vec3<f32>(0.0), 0.55);
    }

    let cid = rnd / density;
    let margin = max_r * 1.30 + 0.04;
    let center = dh_hash22(wi + seed + vec2<f32>(17.3, 41.9)) * (1.0 - 2.0 * margin) + margin;
    let ang = dh_hash21(wi + seed + vec2<f32>(7.1, 29.3)) * 6.2831853;
    let ca = cos(ang);
    let sa = sin(ang);
    let rel = f - center;
    let stretch = mix(1.0, 1.60, fract(cid * 19.7));
    let rot = vec2<f32>(rel.x * ca - rel.y * sa, (rel.x * sa + rel.y * ca) * stretch);
    let radius = mix(min_r, max_r, pow(fract(cid * 43.1), 1.65));
    let ridged = abs(value_noise(rot * 16.0 + wi * 1.7) * 2.0 - 1.0) - 0.5;
    let d = length(rot) + ridged * (radius * 0.32);
    let mask = 1.0 - smoothstep(radius * 0.76, radius, d);
    if (mask < 0.001) {
        return SandSample2D(0.0, vec3<f32>(0.0), 0.55);
    }

    var col = srgb_to_linear(vec3<f32>(0.64, 0.62, 0.58));
    var rough: f32 = 0.34 + fract(cid * 13.3) * 0.14;
    if (preset_id == 0) {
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
    return SandSample2D(mask, col * shade, rough);
}

// 2D 周期锐缘立体微气孔（带解析凹碗梯度）
fn tile_pinhole_layer_2d(
    uv: vec2<f32>,
    scale: f32,
    prob: f32,
    min_r: f32,
    max_r: f32,
    seed: vec2<f32>
) -> PinholeSample2D {
    let p = uv * scale;
    let i = floor(p);
    let f = fract(p);
    let wi = wrap_cell(i, scale);
    let rnd = dh_hash21(wi + seed);
    if (rnd > prob) {
        return PinholeSample2D(0.0, 0.0, vec2<f32>(0.0));
    }

    let margin = max_r * 1.30 + 0.05;
    let center = dh_hash22(wi + seed + vec2<f32>(11.3, 41.7)) * (1.0 - 2.0 * margin) + margin;
    let ang = dh_hash21(wi + seed + vec2<f32>(7.7, 23.1)) * 6.2831853;
    let ca = cos(ang);
    let sa = sin(ang);
    let rel = f - center;
    let stretch = mix(1.0, 1.32, fract(rnd * 13.1));
    let rot = vec2<f32>(rel.x * ca - rel.y * sa, (rel.x * sa + rel.y * ca) * stretch);
    let radius = mix(min_r, max_r, pow(fract(rnd * 27.3), 1.35));
    let edge_j = (value_noise(rot * 14.0 + wi * 2.1) - 0.5) * (radius * 0.16);
    let raw_d = length(rot);
    let d = raw_d + edge_j;
    let mask = 1.0 - smoothstep(radius * 0.82, radius, d);
    if (mask < 0.001) {
        return PinholeSample2D(0.0, 0.0, vec2<f32>(0.0));
    }

    let t = clamp(d / max(radius, 0.001), 0.0, 1.0);
    let depth = sqrt(max(1.0 - t * t, 0.0)) * mask;
    let rim_slope = smoothstep(0.15, 0.92, t) * mask;
    let grad = (rel / max(length(rel), 0.001)) * rim_slope;
    return PinholeSample2D(mask, depth, grad);
}

// 2D 周期无缝发丝裂纹（严格包裹整数周期，跨 tile 无缝连续）
fn tile_craze_cracks_2d(uv: vec2<f32>, crack_amount: f32) -> vec2<f32> {
    if (crack_amount <= 0.001) {
        return vec2<f32>(0.0, 0.0);
    }
    let gate = smoothstep(0.62, 0.78, tile_fbm(uv + vec2<f32>(0.19, 0.63), 3.0));
    if (gate < 0.002) {
        return vec2<f32>(0.0, 0.0);
    }

    let w = vec2<f32>(
        tile_fbm(uv + vec2<f32>(0.11, 0.47), 10.0) - 0.5,
        tile_fbm(uv + vec2<f32>(0.73, 0.29), 10.0) - 0.5,
    ) * 0.055;
    let field = tile_fbm(uv + w + vec2<f32>(0.41, 0.17), 6.0) - 0.485;
    let dist = abs(field);
    let width = mix(0.0016, 0.0034, gate);
    let mask = (1.0 - smoothstep(width * 0.35, width, dist)) * gate * crack_amount;
    let sign_s = select(-1.0, 1.0, field >= 0.0) * (1.0 - smoothstep(0.0, width * 1.2, dist)) * gate * crack_amount;
    return vec2<f32>(clamp(mask, 0.0, 1.0), sign_s);
}

// 100% 无缝平铺的微弱行星弧痕 + 稀疏随机砂粒直划痕（修复原固定圆心接缝问题，去除黑条纹）
fn tile_grinding_scratches_2d(uv: vec2<f32>) -> ScratchSample2D {
    var total_swirl: f32 = 0.0;
    var total_slope: f32 = 0.0;
    var best_w: f32 = 0.0;
    var dom_dir = vec2<f32>(0.85, 0.52);

    // 1. 周期网格随机圆心行星弧痕（3×3 周期邻域确保弧线完美跨边平铺）
    let period: f32 = 3.0;
    let p = uv * period;
    let i = floor(p);
    for (var y: i32 = -1; y <= 1; y++) {
        for (var x: i32 = -1; x <= 1; x++) {
            let neighbor = vec2<f32>(f32(x), f32(y));
            let cell = wrap_cell(i + neighbor, period);
            let rnd = dh_hash21(cell + vec2<f32>(17.3, 41.9));
            if (rnd > 0.58) { continue; }

            let c_local = dh_hash22(cell + vec2<f32>(5.7, 23.1)) * 0.70 + 0.15;
            let rel = p - (i + neighbor + c_local);
            let r = length(rel);
            if (r < 0.22 || r > 1.25) { continue; }

            let t_dir = vec2<f32>(-rel.y, rel.x) / r;
            let radial_env = smoothstep(0.22, 0.45, r) * (1.0 - smoothstep(0.85, 1.25, r));
            let ang = atan2(rel.y, rel.x);
            let seg = smoothstep(0.46, 0.70, value_noise(vec2<f32>(ang * 1.4 + cell.x * 3.1, r * 3.5 + cell.y * 5.7)));
            let local_gate = radial_env * seg;
            if (local_gate < 0.002) { continue; }

            let freq = 260.0 + fract(rnd * 13.7) * 90.0;
            let track = r * freq + value_noise(vec2<f32>(r * 5.0 + cell.x, ang * 0.6 + cell.y)) * 3.2;
            let tid = floor(track);
            let trnd = dh_hash21(vec2<f32>(tid, rnd * 97.3));
            if (trnd < 0.52) { continue; }

            let jitter = (fract(trnd * 31.7) - 0.5) * 0.55;
            let f_track = fract(track) - 0.5 - jitter;
            let width = mix(0.055, 0.115, fract(trnd * 17.3));
            let g = exp(-(f_track * f_track) / (width * width)) * local_gate * (0.45 + 0.55 * fract(trnd * 53.1));
            let sl = (-f_track / width) * g;

            total_swirl += g * 0.65;
            total_slope += sl * 0.55;
            if (g > best_w) {
                best_w = g;
                dom_dir = t_dir;
            }
        }
    }

    // 2. 周期稀疏随机短直划痕（鞋底硬砂粒拖痕）
    let g_scale: f32 = 28.0;
    let gp = uv * g_scale;
    let gi = floor(gp);
    let gf = fract(gp);
    let gwi = wrap_cell(gi, g_scale);
    let grnd = dh_hash21(gwi + vec2<f32>(91.7, 13.3));
    var grit_m: f32 = 0.0;
    var grit_sl: f32 = 0.0;
    if (grnd < 0.22) {
        let ctr = dh_hash22(gwi + vec2<f32>(5.3, 41.9)) * 0.44 + 0.28;
        let gang = dh_hash21(gwi + vec2<f32>(23.1, 71.7)) * 6.2831853;
        let s_dir = vec2<f32>(cos(gang), sin(gang));
        let s_bit = vec2<f32>(-s_dir.y, s_dir.x);
        let rel = gf - ctr;
        let along = dot(rel, s_dir);
        let across = dot(rel, s_bit);
        let half_len = mix(0.12, 0.25, fract(grnd * 41.3));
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
    return ScratchSample2D(mask, clamp(grit_m, 0.0, 1.0), slope, normalize(dom_dir));
}

struct StoneMat2D {
    albedo: vec3<f32>,
    roughness: f32,
};

// 原版风格 2D 石子着色：逐颗定向渐变 + 径向边缘明暗倾向 + 柔和斑驳 + 边缘微浸润（跨 UV 边界连续）
fn stone_material_2d(
    hit: ChipHit2D,
    edge_fade: f32,
    binder_col: vec3<f32>,
    preset_id: i32
) -> StoneMat2D {
    let cid = hit.color_id;
    let cell_id = hit.cell_id;

    var base = srgb_to_linear(vec3<f32>(0.92, 0.92, 0.88));
    var rough_base: f32 = 0.25;

    if (preset_id == 0) {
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

    let cell_off = dh_hash22(cell_id + vec2<f32>(19.3, 47.1)) * 19.0;
    let shade = (fract(cid * 37.13) - 0.5) * 0.28;
    let warm = (dh_hash21(cell_id + vec2<f32>(3.7, 9.2)) - 0.5) * 0.08;
    let tint = vec3<f32>(1.0 + warm, 1.0, 1.0 - warm);

    let lp = hit.local_pos;
    let vein_freq = mix(1.2, 2.8, dh_hash21(cell_id + vec2<f32>(41.2, 11.8)));
    let vein_amp = mix(0.08, 0.42, dh_hash21(cell_id + vec2<f32>(53.7, 29.4)));
    let vein = fbm(lp * vein_freq + cell_off);
    let mineral = value_noise(lp * 7.5 + cell_off * 1.7);

    let ang = dh_hash21(cell_id + vec2<f32>(7.1, 13.3)) * 6.2831853;
    let grad_amp = mix(0.02, 0.24, pow(dh_hash21(cell_id + vec2<f32>(23.9, 61.5)), 1.4));
    let dir_t = clamp(dot(lp, vec2<f32>(cos(ang), sin(ang))) * 1.6 + 0.5, 0.0, 1.0);
    let dir_grad = mix(1.0 - grad_amp, 1.0 + grad_amp * 0.85, dir_t);

    let radial_bias = (dh_hash21(cell_id + vec2<f32>(71.3, 19.7)) - 0.5) * 0.16;
    let depth_grad = smoothstep(0.0, 1.0, edge_fade);
    let radial_mod = mix(1.0 + radial_bias, 1.0 - radial_bias, depth_grad);

    let core_col = base * tint * (1.0 + shade) * (1.0 + (vein - 0.5) * vein_amp * 2.0) * (0.94 + 0.12 * mineral) * dir_grad;
    var stone = core_col * radial_mod;

    if (preset_id == 0) {
        let stain_n = fbm(lp * 2.4 + cell_off * 2.3);
        let stain_mask = smoothstep(0.48, 0.80, stain_n) * mix(0.0, 0.45, dh_hash21(cell_id + vec2<f32>(91.4, 17.2)));
        let stain_col = srgb_to_linear(vec3<f32>(0.54, 0.49, 0.42));
        stone = mix(stone, stain_col, stain_mask);
    } else if (preset_id == 2) {
        let mottle_b = fbm(lp * 1.8 + cell_off * 1.9);
        stone *= 0.84 + 0.34 * mottle_b;
    }

    let rim_bleed = smoothstep(0.0, 0.20, edge_fade);
    let bleed_amt = mix(0.0, 0.12, dh_hash21(cell_id + vec2<f32>(83.1, 37.9)));
    stone = mix(mix(stone, binder_col, bleed_amt), stone, rim_bleed);

    let rough = rough_base + fract(cid * 13.7) * 0.10 + (mineral - 0.5) * 0.04;
    return StoneMat2D(stone, clamp(rough, 0.18, 0.48));
}

// 统一 2048×2048 MRT 水磨石烘焙（floor 传 bake_dirt = 0.0 以在世界空间做连续无重复脏污；preview_scene 传 >0）
fn bake_terrazzo_2d(uv: vec2<f32>, preset_id: i32, enable_tile_dirt: bool) -> BakeOutput {
    let aa_uv: f32 = 1.15 / 2048.0;

    // 1. 预设参数（还原经典 Voronoi 碎石密实级配与实拍配色）
    var base_col = srgb_to_linear(vec3<f32>(0.34, 0.32, 0.30));
    var d1: f32 = 0.62; var d2: f32 = 0.86; var d3: f32 = 0.56;
    var dirt_amount: f32 = 0.58;
    var crack_amount: f32 = 0.42;
    var chip_porosity: f32 = 0.62;
    var dirt_mix_w: f32 = 0.88;
    var dirt_cap: f32 = 0.92;
    var pit_dark: f32 = 0.64;
    var dirt_binder_srgb = vec3<f32>(0.10, 0.08, 0.06);
    var dirt_chip_srgb = vec3<f32>(0.36, 0.30, 0.22);

    if (preset_id == 1) {
        base_col = srgb_to_linear(vec3<f32>(0.84, 0.84, 0.80));
        d1 = 0.58; d2 = 0.88; d3 = 0.88;
        dirt_amount = 0.30;
        crack_amount = 0.14;
        chip_porosity = 0.42;
        dirt_mix_w = 0.52;
        dirt_cap = 0.72;
        pit_dark = 0.56;
        dirt_binder_srgb = vec3<f32>(0.56, 0.50, 0.41);
        dirt_chip_srgb = vec3<f32>(0.56, 0.50, 0.41);
    } else if (preset_id == 2) {
        base_col = srgb_to_linear(vec3<f32>(0.56, 0.56, 0.545));
        d1 = 0.68; d2 = 0.74; d3 = 0.46;
        dirt_amount = 0.48;
        crack_amount = 0.28;
        chip_porosity = 0.50;
        dirt_mix_w = 0.76;
        dirt_cap = 0.88;
        pit_dark = 0.60;
        dirt_binder_srgb = vec3<f32>(0.25, 0.22, 0.18);
        dirt_chip_srgb = vec3<f32>(0.25, 0.22, 0.18);
    }

    // 2. 水化水泥石基体（温和连续多频矿粉底纹 + 后文 3 层离散实体细砂）
    var col = base_col;
    let mottle = tile_fbm(uv + vec2<f32>(0.11, 0.43), 6.0);
    let mottle2 = tile_fbm(uv + vec2<f32>(0.67, 0.23), 14.0);
    let micro1 = tile_noise(uv + vec2<f32>(0.29, 0.71), 96.0);
    let grain_mid = tile_noise(uv + vec2<f32>(0.53, 0.19), 256.0);
    let grain_fine = tile_noise(uv + vec2<f32>(0.37, 0.81), 512.0);
    let grain_micro = tile_noise(uv + vec2<f32>(0.71, 0.43), 1024.0);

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

    // 3. 三档连续级配 2D 无缝 Voronoi 碎石（整数周期 76 / 108 / 172 + 质心排斥零虚边零凹咬）
    let s1: f32 = 76.0;
    let s2: f32 = 108.0;
    let s3: f32 = 172.0;
    let seed1 = vec2<f32>(0.0, 0.0);
    let seed2 = vec2<f32>(31.7, 17.3);
    let seed3 = vec2<f32>(73.1, 41.9);

    let tight_pack = preset_id == 1;
    let is_gray_white = preset_id == 0;
    let sh1 = select(select(0.215, 0.198, is_gray_white), 0.170, tight_pack);
    let sh2 = select(select(0.275, 0.260, is_gray_white), 0.215, tight_pack);
    let sh3 = select(select(0.305, 0.292, is_gray_white), 0.250, tight_pack);
    let sh_var = select(0.075, 0.065, tight_pack);
    let min_guard = select(select(0.060, 0.056, is_gray_white), 0.046, tight_pack);
    let cl_min1 = select(select(0.18, 0.155, is_gray_white), 0.125, tight_pack);
    let cl_min2 = select(select(0.15, 0.135, is_gray_white), 0.105, tight_pack);
    let cg1_2d = select(select(0.0022, 0.0020, is_gray_white), 0.0015, tight_pack);
    let cg2_2d = select(select(0.0018, 0.0016, is_gray_white), 0.0012, tight_pack);

    let hit1 = voronoi_stone_layer_2d(uv, s1, d1, sh1, sh_var, min_guard, seed1);
    let m1 = 1.0 - smoothstep(-aa_uv, aa_uv, hit1.sd);

    let off2 = vec2<f32>(0.37, 0.61);
    let uv2 = fract(uv + off2);
    var m2: f32 = 0.0;
    var hit2 = ChipHit2D(4.0, vec2<f32>(0.0), 0.0, vec2<f32>(0.0), vec2<f32>(0.0), 0.01, vec2<f32>(0.0));
    if (m1 < 0.995) {
        let cand2 = voronoi_stone_layer_2d(uv2, s2, d2, sh2, sh_var, min_guard, seed2);
        if (cand2.sd < max(aa_uv * 3.0, 0.0024)) {
            let c2_uv = fract(cand2.center_uv - off2);
            let l1_cl = query_voronoi_clearance_2d(c2_uv, s1, d1, sh1, sh_var, seed1);
            if (l1_cl > cl_min1) {
                var sd2_eff = cand2.sd;
                var g2 = cand2.edge_grad;
                let cross1 = cg1_2d - hit1.sd;
                if (cross1 > sd2_eff) {
                    sd2_eff = cross1;
                    g2 = -hit1.edge_grad;
                }
                hit2 = ChipHit2D(sd2_eff, g2, cand2.color_id, cand2.cell_id, c2_uv, cand2.radius_uv, cand2.local_pos);
                m2 = (1.0 - smoothstep(-aa_uv, aa_uv, sd2_eff)) * (1.0 - m1);
            }
        }
    }

    let off3 = vec2<f32>(0.71, 0.23);
    let uv3 = fract(uv + off3);
    var m3: f32 = 0.0;
    var hit3 = ChipHit2D(4.0, vec2<f32>(0.0), 0.0, vec2<f32>(0.0), vec2<f32>(0.0), 0.005, vec2<f32>(0.0));
    let m12 = clamp(m1 + m2, 0.0, 1.0);
    if (m12 < 0.995) {
        let cand3 = voronoi_stone_layer_2d(uv3, s3, d3, sh3, sh_var, min_guard, seed3);
        if (cand3.sd < max(aa_uv * 3.0, 0.0018)) {
            let c3_uv = fract(cand3.center_uv - off3);
            let l1_cl = query_voronoi_clearance_2d(c3_uv, s1, d1, sh1, sh_var, seed1);
            if (l1_cl > cl_min1) {
                let c3_uv2 = fract(c3_uv + off2);
                let l2_cl = query_voronoi_clearance_2d(c3_uv2, s2, d2, sh2, sh_var, seed2);
                if (l2_cl > cl_min2) {
                    var sd3_eff = cand3.sd;
                    var g3 = cand3.edge_grad;
                    let cross1 = cg2_2d - hit1.sd;
                    if (cross1 > sd3_eff) {
                        sd3_eff = cross1;
                        g3 = -hit1.edge_grad;
                    }
                    let cross2 = cg2_2d - hit2.sd;
                    if (cross2 > sd3_eff) {
                        sd3_eff = cross2;
                        g3 = -hit2.edge_grad;
                    }
                    hit3 = ChipHit2D(sd3_eff, g3, cand3.color_id, cand3.cell_id, c3_uv, cand3.radius_uv, cand3.local_pos);
                    m3 = (1.0 - smoothstep(-aa_uv, aa_uv, sd3_eff)) * (1.0 - m12);
                }
            }
        }
    }

    var n_xy = vec2<f32>(0.0);
    let chip_total = clamp(m1 + m2 + m3, 0.0, 1.0);
    let exposed_binder = 1.0 - smoothstep(0.0, 0.35, chip_total);

    if (m1 > 0.001) {
        let ef1 = smoothstep(0.0, hit1.radius_uv * 0.55, -hit1.sd);
        let sm1 = stone_material_2d(hit1, ef1, clean_binder, preset_id);
        col = mix(col, sm1.albedo, m1);
        rough = mix(rough, sm1.roughness, m1);
        let bev = smoothstep(0.0008, 0.0, -hit1.sd) * m1;
        let tilt = (dh_hash22(hit1.cell_id + vec2<f32>(61.7, 13.9)) - 0.5) * 0.024;
        n_xy += hit1.edge_grad * bev * 0.042 + tilt * m1;
    }
    if (m2 > 0.001) {
        let ef2 = smoothstep(0.0, hit2.radius_uv * 0.55, -hit2.sd);
        let sm2 = stone_material_2d(hit2, ef2, clean_binder, preset_id);
        col = mix(col, sm2.albedo, m2);
        rough = mix(rough, sm2.roughness + 0.02, m2);
        let bev = smoothstep(0.0006, 0.0, -hit2.sd) * m2;
        let tilt = (dh_hash22(hit2.cell_id + vec2<f32>(61.7, 13.9)) - 0.5) * 0.024;
        n_xy += hit2.edge_grad * bev * 0.036 + tilt * m2;
    }
    if (m3 > 0.001) {
        let ef3 = smoothstep(0.0, hit3.radius_uv * 0.55, -hit3.sd);
        let sm3 = stone_material_2d(hit3, ef3, clean_binder, preset_id);
        col = mix(col, sm3.albedo, m3);
        rough = mix(rough, sm3.roughness + 0.04, m3);
        let bev = smoothstep(0.0005, 0.0, -hit3.sd) * m3;
        let tilt = (dh_hash22(hit3.cell_id + vec2<f32>(61.7, 13.9)) - 0.5) * 0.020;
        n_xy += hit3.edge_grad * bev * 0.028 + tilt * m3;
    }

    // 4. 界面过渡区（ITZ）极窄毛细暗边
    let near_chip_sd = min(hit1.sd, min(hit2.sd, hit3.sd));
    let itz_band = smoothstep(0.0010, 0.0, max(near_chip_sd, 0.0)) * exposed_binder;
    col *= 1.0 - (0.035 + 0.065 * dirt_amount) * itz_band;
    rough = clamp(rough + itz_band * 0.06, 0.16, 0.96);

    // 5. 暴露底浆中的离散实体细砂与微石英/暗粉粒（3 层密实无缝平铺）
    if (exposed_binder > 0.002) {
        let sand1 = tile_sand_layer_2d(uv, 310.0, 0.82, 0.080, 0.185, vec2<f32>(13.7, 29.1), preset_id);
        let sm1 = sand1.mask * exposed_binder;
        col = mix(col, sand1.color, sm1 * 0.86);
        rough = mix(rough, sand1.rough, sm1 * 0.74);

        let sand2 = tile_sand_layer_2d(uv + vec2<f32>(0.41, 0.73), 560.0, 0.90, 0.085, 0.185, vec2<f32>(71.3, 19.7), preset_id);
        let sm2 = sand2.mask * exposed_binder * (1.0 - sm1);
        col = mix(col, sand2.color, sm2 * 0.80);
        rough = mix(rough, sand2.rough, sm2 * 0.68);

        let sand3 = tile_sand_layer_2d(uv + vec2<f32>(0.19, 0.53), 900.0, 0.93, 0.088, 0.188, vec2<f32>(37.9, 61.4), preset_id);
        let sm3 = sand3.mask * exposed_binder * (1.0 - clamp(sm1 + sm2, 0.0, 1.0));
        col = mix(col, sand3.color, sm3 * 0.72);
        rough = mix(rough, sand3.rough, sm3 * 0.60);
    }

    // 6. 锐利断口立体微气孔（偏向聚集在石子周边，带解析凹碗法线）
    let near_bias = 1.0 + 0.55 * smoothstep(0.008, 0.0, max(near_chip_sd, 0.0));
    let cluster = smoothstep(0.36, 0.78, tile_noise(uv + vec2<f32>(0.23, 0.61), 11.0) * near_bias);
    var pit_mask: f32 = 0.0;
    var pit_depth: f32 = 0.0;
    if (exposed_binder > 0.002 && cluster > 0.01) {
        let p_med = tile_pinhole_layer_2d(uv, 118.0, 0.24, 0.070, 0.145, vec2<f32>(53.1, 17.9));
        let p_fine = tile_pinhole_layer_2d(uv + vec2<f32>(0.29, 0.61), 220.0, 0.28, 0.065, 0.140, vec2<f32>(19.7, 73.1));
        let pm1 = p_med.mask * exposed_binder * cluster;
        let pm2 = p_fine.mask * exposed_binder * cluster * (1.0 - pm1);
        pit_mask = clamp(pm1 + pm2, 0.0, 1.0);
        pit_depth = p_med.depth * exposed_binder * cluster + p_fine.depth * exposed_binder * cluster * (1.0 - pm1);
        col *= 1.0 - pit_depth * pit_dark;
        rough = mix(rough, 0.95, pit_mask);
        // 凹碗内壁法线指向孔心（-grad），呈现真实下凹针孔
        n_xy -= p_med.grad * exposed_binder * cluster * 0.40 + p_fine.grad * exposed_binder * cluster * 0.28;
    }

    // 7. 极稀疏底浆干缩发丝裂纹
    let cr = tile_craze_cracks_2d(uv, crack_amount);
    let crack_m = cr.x * exposed_binder;
    if (crack_m > 0.002) {
        let crack_col = srgb_to_linear(dirt_binder_srgb) * 0.55;
        col = mix(col, crack_col, crack_m * 0.72);
        rough = mix(rough, 0.94, crack_m);
        let cr_ang = tile_noise(uv + vec2<f32>(0.13, 0.57), 24.0) * 6.2831853;
        n_xy += vec2<f32>(cos(cr_ang), sin(cr_ang)) * cr.y * exposed_binder * 0.22;
    }

    // 8. 水泥底浆温和双频微细触感法线（适度石质磨砂微起伏，克制不噪）
    if (exposed_binder > 0.002) {
        let eb1: f32 = 1.0 / 2048.0;
        let gx1 = tile_noise(uv + vec2<f32>(0.17 + eb1, 0.63), 512.0) - tile_noise(uv + vec2<f32>(0.17 - eb1, 0.63), 512.0);
        let gy1 = tile_noise(uv + vec2<f32>(0.17, 0.63 + eb1), 512.0) - tile_noise(uv + vec2<f32>(0.17, 0.63 - eb1), 512.0);
        let eb2: f32 = 0.5 / 2048.0;
        let gx2 = tile_noise(uv + vec2<f32>(0.61 + eb2, 0.29), 1024.0) - tile_noise(uv + vec2<f32>(0.61 - eb2, 0.29), 1024.0);
        let gy2 = tile_noise(uv + vec2<f32>(0.61, 0.29 + eb2), 1024.0) - tile_noise(uv + vec2<f32>(0.61, 0.29 - eb2), 1024.0);
        n_xy -= (vec2<f32>(gx1, gy1) * 0.095 + vec2<f32>(gx2, gy2) * 0.048) * exposed_binder;
    }

    // 9. 可选块内脏污（preview_scene 开启；terrazzo_floor 关闭以在世界空间连续计算，零冗余开销）
    if (enable_tile_dirt) {
        let g_warp = vec2<f32>(
            tile_fbm(uv + vec2<f32>(0.17, 0.41), 2.0) - 0.47,
            tile_fbm(uv + vec2<f32>(0.73, 0.19), 2.0) - 0.47,
        ) * 0.18;
        let macro_n = tile_fbm(uv + g_warp + vec2<f32>(0.31, 0.57), 2.0);
        let mid_n = tile_fbm(uv + g_warp * 1.2 + vec2<f32>(0.63, 0.29), 5.0);
        let combined_n = macro_n * 0.72 + mid_n * 0.28;
        let grime_field = smoothstep(0.41, 0.53, combined_n);
        let porosity = mix(1.0, chip_porosity, chip_total);
        let dirt_w = clamp((grime_field + itz_band * 0.22 + pit_mask * 0.30) * dirt_amount * porosity, 0.0, dirt_cap);
        let dirt_col = mix(srgb_to_linear(dirt_binder_srgb), srgb_to_linear(dirt_chip_srgb), chip_total);
        col = mix(col, dirt_col, dirt_w * dirt_mix_w);
        let traffic_polish = (1.0 - grime_field) * dirt_amount * 0.09;
        rough = clamp(rough + dirt_w * 0.32 - traffic_polish, 0.14, 0.96);
    }

    // 10. 无缝微弱行星弧痕 + 稀疏砂粒划痕（极轻法线倾斜 + 提高粗糙度，永不画黑条纹）
    let sc = tile_grinding_scratches_2d(uv);
    let b_dir = vec2<f32>(-sc.dir.y, sc.dir.x);
    let groove_tilt = sc.slope * mix(0.025, 0.055, chip_total);
    n_xy += b_dir * groove_tilt;

    let chalk_w = sc.grit_mask * chip_total * (1.0 - clamp(dot(col, vec3<f32>(0.333)) * 2.2, 0.0, 0.85));
    col = mix(col, col + vec3<f32>(0.032), chalk_w * 0.35);

    let eff_rough = clamp(rough + sc.mask * mix(0.05, 0.11, chip_total) + sc.grit_mask * 0.14, 0.14, 0.96);
    let t_normal = normalize(vec3<f32>(clamp(n_xy.x, -0.55, 0.55), clamp(n_xy.y, -0.55, 0.55), 1.0));
    let height = clamp(0.50 + chip_total * 0.06 - pit_depth * 0.30 - crack_m * 0.18, 0.0, 1.0);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(col, eff_rough);
    out.normal_height = vec4<f32>(t_normal * 0.5 + 0.5, height);
    out.aniso_data = vec4<f32>(sc.dir * 0.5 + 0.5, sc.mask, chip_total);
    return out;
}

// 2D 烘焙贴图采样（硬件 Mipmap + 16x 各向异性过滤）
fn sample_terrazzo_baked_2d(
    albedo_tex: texture_2d<f32>,
    normal_tex: texture_2d<f32>,
    aniso_tex: texture_2d<f32>,
    samp: sampler,
    uv: vec2<f32>,
    ddx: vec2<f32>,
    ddy: vec2<f32>
) -> TerrazzoMat2D {
    let ar = textureSampleGrad(albedo_tex, samp, uv, ddx, ddy);
    let nh = textureSampleGrad(normal_tex, samp, uv, ddx, ddy);
    let ad = textureSampleGrad(aniso_tex, samp, uv, ddx, ddy);
    let n_ts = normalize(nh.xyz * 2.0 - 1.0);
    let s_dir_raw = ad.xy * 2.0 - 1.0;
    let s_dir = s_dir_raw / max(length(s_dir_raw), 0.0001);
    return TerrazzoMat2D(ar.rgb, ar.a, 0.0, n_ts, s_dir, ad.b, ad.a);
}

// 修复版三平面采样：把三个投影平面的切线法线与磨痕切线正确转换到物体空间后再加权混合
fn sample_terrazzo_triplanar(
    albedo_tex: texture_2d<f32>,
    normal_tex: texture_2d<f32>,
    aniso_tex: texture_2d<f32>,
    samp: sampler,
    p: vec3<f32>,
    n_obj: vec3<f32>,
    dpx: vec3<f32>,
    dpy: vec3<f32>
) -> TerrazzoTriplanarSample {
    let w = pow(abs(n_obj), vec3<f32>(6.0));
    let weights = w / (w.x + w.y + w.z);

    // 三个正交投影平面采样
    let ar_x = textureSampleGrad(albedo_tex, samp, p.zy, dpx.zy, dpy.zy);
    let ar_y = textureSampleGrad(albedo_tex, samp, p.xz, dpx.xz, dpy.xz);
    let ar_z = textureSampleGrad(albedo_tex, samp, p.xy, dpx.xy, dpy.xy);
    let ar = ar_x * weights.x + ar_y * weights.y + ar_z * weights.z;

    let nh_x = textureSampleGrad(normal_tex, samp, p.zy, dpx.zy, dpy.zy).xyz * 2.0 - 1.0;
    let nh_y = textureSampleGrad(normal_tex, samp, p.xz, dpx.xz, dpy.xz).xyz * 2.0 - 1.0;
    let nh_z = textureSampleGrad(normal_tex, samp, p.xy, dpx.xy, dpy.xy).xyz * 2.0 - 1.0;

    // UDN 物体空间切线法线展开（正负六面方向均一致，且不衰减凹凸强度）
    let nx_obj = vec3<f32>(n_obj.x, n_obj.y + nh_x.y, n_obj.z + nh_x.x);
    let ny_obj = vec3<f32>(n_obj.x + nh_y.x, n_obj.y, n_obj.z + nh_y.y);
    let nz_obj = vec3<f32>(n_obj.x + nh_z.x, n_obj.y + nh_z.y, n_obj.z);
    let normal_obj = normalize(nx_obj * weights.x + ny_obj * weights.y + nz_obj * weights.z);

    let ad_x = textureSampleGrad(aniso_tex, samp, p.zy, dpx.zy, dpy.zy);
    let ad_y = textureSampleGrad(aniso_tex, samp, p.xz, dpx.xz, dpy.xz);
    let ad_z = textureSampleGrad(aniso_tex, samp, p.xy, dpx.xy, dpy.xy);
    let sx = ad_x.xy * 2.0 - 1.0;
    let sy = ad_y.xy * 2.0 - 1.0;
    let sz = ad_z.xy * 2.0 - 1.0;

    // 将三平面的 2D 划痕方向映射到对应物体空间切平面再混合
    let tx_obj = vec3<f32>(0.0, sx.y, sx.x);
    let ty_obj = vec3<f32>(sy.x, 0.0, sy.y);
    let tz_obj = vec3<f32>(sz.x, sz.y, 0.0);
    let t_blend = tx_obj * weights.x + ty_obj * weights.y + tz_obj * weights.z;
    let fallback_t = cross(select(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(1.0, 0.0, 0.0), abs(normal_obj.y) > 0.9), normal_obj);
    let t_proj = t_blend - normal_obj * dot(t_blend, normal_obj);
    let scratch_dir_obj = normalize(select(fallback_t, t_proj, length(t_proj) > 0.001));

    let scratch_mask = ad_x.b * weights.x + ad_y.b * weights.y + ad_z.b * weights.z;
    let chip_mask = ad_x.a * weights.x + ad_y.a * weights.y + ad_z.a * weights.z;

    return TerrazzoTriplanarSample(ar.rgb, ar.a, normal_obj, scratch_dir_obj, scratch_mask, chip_mask);
}

// 统一直接光各向异性 PBR（支持金属度 + 正确垂直划痕展宽 ab > at + 固化剂 Clearcoat）
fn eval_terrazzo_pbr_2d(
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
