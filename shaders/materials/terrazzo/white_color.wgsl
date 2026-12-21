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

    // 脏污/做旧程度（白底保持明亮清爽，轻柔暖灰包浆）：0.0 = 全新，0.30 = 轻微自然做旧
    const DIRT_AMOUNT: f32 = 0.30;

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
        var uv = p * 0.5 + 0.5;
        uv.x *= u.resolution.x / u.resolution.y;
        out.uv = uv;
        return out;
    }

    struct SurfaceSample {
        albedo: vec3<f32>,
        roughness: f32,
        height: f32,
        chip_mask: f32,
        scratch_mask: f32,
        scratch_slope: f32,
        scratch_dir: vec3<f32>,
    };

    struct ScratchResult {
        mask: f32,
        slope: f32,
        dir: vec3<f32>,
    };

    // #include "core/noise.wgsl"
    // #include "core/pbr.wgsl"

    // 3D 球面极稀疏局部细环磨痕：绕三个偏心 3D 轴形成无缝圆弧，零极点、零接缝
    fn grinding_scratches_3d(p: vec3<f32>) -> ScratchResult {
        var total_mask: f32 = 0.0;
        var total_slope: f32 = 0.0;
        var dom_gate: f32 = 0.0;
        var dom_dir = vec3<f32>(1.0, 0.0, 0.0);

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
            let r = length(r_vec);
            if (r < 0.05) { continue; }
            let t_dir = normalize(cross(axis, p));

            let patch_mask = smoothstep(0.56, 0.67, noise3(p * 3.2 + vec3<f32>(seeds[i], seeds[i] * 1.37, seeds[i] * 0.61)));
            let seg_gate = smoothstep(0.46, 0.58, noise3(p * 6.5 + axis * seeds[i] * 0.4));
            let local_gate = patch_mask * seg_gate;
            if (local_gate < 0.001) { continue; }

            let freq = 460.0 + f32(i) * 55.0;
            let phase_n = noise3(p * 12.0 + vec3<f32>(seeds[i], 3.1, 7.4)) * 4.5;
            let track = acos(clamp(proj, -1.0, 1.0)) * freq + phase_n;
            let f_track = fract(track) - 0.5;
            let track_rnd = dh_hash21(vec2<f32>(floor(track), f32(i) * 19.3 + 4.1));
            let track_on = select(0.0, 1.0, track_rnd > 0.18);

            let width = mix(0.090, 0.160, fract(track_rnd * 17.3));
            let groove = exp(-(f_track * f_track) / (width * width)) * local_gate * track_on;
            let slope = (-f_track / width) * groove;

            if (local_gate > dom_gate) {
                dom_gate = local_gate;
                total_mask = groove;
                total_slope = slope;
                dom_dir = t_dir;
            }
        }

        return ScratchResult(clamp(total_mask, 0.0, 1.0), clamp(total_slope, -2.2, 2.2), dom_dir);
    }

    struct SandResult {
        mask: f32,
        color: vec3<f32>,
        rough: f32,
    };

    // 真 3D 刚性细砂骨料：域扭曲 + 大范围随机抖动，零网格、零接缝、零极点
    fn sand_layer_3d(p3: vec3<f32>, scale: f32, density: f32, min_r: f32, max_r: f32, seed: vec3<f32>) -> SandResult {
        let p0 = p3 * scale;
        let warp = vec3<f32>(
            noise3(p0 * 0.22 + seed * 0.37) - 0.5,
            noise3(p0 * 0.22 + seed * 0.71 + vec3<f32>(11.3, 4.7, 2.9)) - 0.5,
            noise3(p0 * 0.22 + seed * 0.53 + vec3<f32>(6.1, 14.3, 8.2)) - 0.5,
        ) * 1.15;
        let p = p0 + warp;
        let i = floor(p);
        let f = fract(p);
        let rnd = dh_hash31(i + seed);
        if (rnd > density) {
            return SandResult(0.0, vec3<f32>(0.0), 0.74);
        }
        let cid = rnd / density;
        let center = dh_hash33(i + seed + vec3<f32>(17.3, 41.9, 9.7)) * 0.66 + 0.17;
        let rel = f - center;
        let radius = mix(min_r, max_r, pow(fract(cid * 43.1), 1.8));
        let edge_j = (noise3(p * 3.0 + i * 1.3) - 0.5) * 0.018;
        let d = length(rel) + edge_j;
        let mask = 1.0 - smoothstep(radius * 0.58, radius, d);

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

    fn pinhole_mask_3d(p3: vec3<f32>, scale: f32) -> f32 {
        let p = p3 * scale;
        let i = floor(p);
        let f = fract(p);
        let rnd = dh_hash31(i + vec3<f32>(53.1, 17.9, 31.4));
        if (rnd > 0.30) { return 0.0; }
        let center = dh_hash33(i + vec3<f32>(11.3, 41.7, 23.9)) * 0.42 + 0.29;
        let rel = f - center;
        let radius = mix(0.085, 0.185, pow(fract(rnd * 27.3), 1.25));
        let edge_j = (noise3(p * 3.5 + i * 1.7) - 0.5) * 0.025;
        return 1.0 - smoothstep(radius * 0.5, radius, length(rel) + edge_j);
    }

    struct ChipResult3D {
        mask: f32,
        color_id: f32,
        available: f32,
        cell_id: vec3<f32>,
        edge_fade: f32,
        local_pos: vec3<f32>,
    };

    // 真 3D 体积 Voronoi（3×3×3 共 27 邻域）：零接缝、零极点、全 360° 锐利切割
    fn terrazzo_layer_3d(p3: vec3<f32>, scale: f32, density: f32, shrink: f32) -> ChipResult3D {
        let p = p3 * scale;
        let i = floor(p);
        let f = fract(p);

        var f1: f32 = 8.0;
        var f2: f32 = 8.0;
        var f1_chip: f32 = 8.0;
        var min_cell = vec3<f32>(0.0);
        var min_diff = vec3<f32>(0.0);

        for (var z: i32 = -1; z <= 1; z++) {
            for (var y: i32 = -1; y <= 1; y++) {
                for (var x: i32 = -1; x <= 1; x++) {
                    let neighbor = vec3<f32>(f32(x), f32(y), f32(z));
                    let cell = i + neighbor;
                    let diff = neighbor + dh_hash33(cell) - f;
                    let d = dot(diff, diff);

                    if (dh_hash31(cell) < density && d < f1_chip) {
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
        }

        // 低频折线/棱角断口扰动（3D ridged 噪声）
        let raw_edge_dist = sqrt(f2) - sqrt(f1);
        let n1 = abs(noise3(p * 2.2 + vec3<f32>(4.2, 8.1, 13.7)) * 2.0 - 1.0) - 0.5;
        let n2 = abs(noise3(p * 5.0 + vec3<f32>(17.3, 5.9, 2.4)) * 2.0 - 1.0) - 0.5;
        let edge_noise = n1 * 0.095 + n2 * 0.035;
        let edge_dist = raw_edge_dist + edge_noise;
        let aa = 1.0 * scale / max(u.resolution.y, 512.0);
        let cell_rnd = dh_hash31(min_cell);

        if (cell_rnd >= density) {
            let dist_to_chip = sqrt(f1_chip) - sqrt(f1);
            let avail = smoothstep(0.0, max(aa * 2.0, 0.04), dist_to_chip);
            return ChipResult3D(0.0, 0.0, avail, min_cell, 1.0, -min_diff);
        }

        let cell_guard = smoothstep(0.0, aa * 1.5, raw_edge_dist);
        let mask = smoothstep(shrink, shrink + aa, edge_dist) * cell_guard;
        let edge_fade = smoothstep(shrink, shrink + 0.18, edge_dist);
        return ChipResult3D(mask, cell_rnd / density, 0.0, min_cell, edge_fade, -min_diff);
    }

    fn chip_color_3d(color_id: f32, p3: vec3<f32>, cell_id: vec3<f32>, edge_fade: f32, local_pos: vec3<f32>, binder_col: vec3<f32>) -> vec3<f32> {
        // 保持原有大类比例（深色 3% / 暖彩石 13% / 灰石 18% / 浅白与米白 66%），类内细分矿石色
        var base = srgb_to_linear(vec3<f32>(0.75, 0.74, 0.69));
        if (color_id < 0.004) { base = srgb_to_linear(vec3<f32>(0.20, 0.22, 0.22)); }
        else if (color_id < 0.030) { base = srgb_to_linear(vec3<f32>(0.22, 0.27, 0.26)); }
        else if (color_id < 0.090) { base = srgb_to_linear(vec3<f32>(0.55, 0.38, 0.31)); }
        else if (color_id < 0.125) { base = srgb_to_linear(vec3<f32>(0.68, 0.54, 0.49)); }
        else if (color_id < 0.160) { base = srgb_to_linear(vec3<f32>(0.65, 0.54, 0.39)); }
        else if (color_id < 0.240) { base = srgb_to_linear(vec3<f32>(0.58, 0.61, 0.62)); }
        else if (color_id < 0.280) { base = srgb_to_linear(vec3<f32>(0.63, 0.66, 0.59)); }
        else if (color_id < 0.340) { base = srgb_to_linear(vec3<f32>(0.66, 0.64, 0.61)); }
        else if (color_id < 0.650) { base = srgb_to_linear(vec3<f32>(0.82, 0.81, 0.77)); }

        let cell_off = dh_hash33(cell_id + vec3<f32>(19.3, 47.1, 7.3)) * 17.0;
        let shade = (fract(color_id * 37.13) - 0.5) * 0.28;
        let warm = (dh_hash31(cell_id + vec3<f32>(3.7, 9.2, 5.1)) - 0.5) * 0.08;
        let tint = vec3<f32>(1.0 + warm, 1.0, 1.0 - warm);

        let vein_scale = mix(31.0, 84.0, dh_hash31(cell_id + vec3<f32>(41.2, 11.8, 6.4)));
        let vein_amp = mix(0.08, 0.42, dh_hash31(cell_id + vec3<f32>(53.7, 29.4, 15.2)));
        let vein = fbm3(p3 * vein_scale + cell_off);
        let mineral = noise3(p3 * 155.0 + cell_off * 1.7);

        let grad_dir = normalize(dh_hash33(cell_id + vec3<f32>(7.1, 13.3, 21.7)) - 0.5 + vec3<f32>(0.001));
        let grad_amp = mix(0.02, 0.24, pow(dh_hash31(cell_id + vec3<f32>(23.9, 61.5, 9.8)), 1.4));
        let dir_t = clamp(dot(local_pos, grad_dir) * 1.6 + 0.5, 0.0, 1.0);
        let dir_grad = mix(1.0 - grad_amp, 1.0 + grad_amp * 0.85, dir_t);

        let radial_bias = (dh_hash31(cell_id + vec3<f32>(71.3, 19.7, 3.3)) - 0.5) * 0.16;
        let depth_grad = smoothstep(0.0, 1.0, edge_fade);
        let radial_mod = mix(1.0 + radial_bias, 1.0 - radial_bias, depth_grad);

        let core_col = base * tint * (1.0 + shade) * (1.0 + (vein - 0.5) * vein_amp * 2.0) * (0.94 + 0.12 * mineral) * dir_grad;
        var stone = core_col * radial_mod;

        let rim_bleed = smoothstep(0.0, 0.20, edge_fade);
        let bleed_amt = mix(0.0, 0.12, dh_hash31(cell_id + vec3<f32>(83.1, 37.9, 11.5)));
        stone = mix(mix(stone, binder_col, bleed_amt), stone, rim_bleed);
        return stone;
    }

    fn eval_terrazzo_3d(p3: vec3<f32>) -> SurfaceSample {
        // 1. 水化水泥石基体（3D 无缝斑驳）
        var col = srgb_to_linear(vec3<f32>(0.86, 0.85, 0.81));
        let mottle = fbm3(p3 * 2.7 + vec3<f32>(2.1, 7.3, 4.5));
        let mottle2 = fbm3(p3 * 6.8 + vec3<f32>(11.4, 3.8, 9.1));
        let micro = noise3(p3 * 46.0 + vec3<f32>(5.2, 9.7, 1.3));

        let binder_tint = mix(vec3<f32>(0.91, 0.92, 0.95), vec3<f32>(1.07, 1.03, 0.95), mottle);
        col *= binder_tint * (0.86 + 0.26 * mottle2);
        col *= 0.95 + 0.10 * micro;
        let clean_binder = col;

        let scratch = (noise3(p3 * 88.0 + vec3<f32>(3.1, 17.4, 8.2)) - 0.5) * 0.05;
        var rough: f32 = 0.74 + (mottle - 0.5) * 0.16 + scratch;
        var height: f32 = 0.50 + (mottle2 - 0.5) * 0.008;

        // 2. 第一层大石子（机械磨平，与底浆齐平）
        let layer1 = terrazzo_layer_3d(p3, 38.0, 0.42, 0.14);
        let c1 = chip_color_3d(layer1.color_id, p3, layer1.cell_id, layer1.edge_fade, layer1.local_pos, clean_binder);
        col = mix(col, c1, layer1.mask);
        let r1 = 0.28 + fract(layer1.color_id * 13.7) * 0.12 + scratch;
        height = mix(height, 0.50, layer1.mask);
        rough = mix(rough, r1, layer1.mask);

        // 3. 第二层小石子（填补空隙）
        let p3_2 = p3 + vec3<f32>(13.7, 4.2, 8.9);
        let layer2 = terrazzo_layer_3d(p3_2, 48.0, 0.85, 0.22);
        let m2 = layer2.mask * layer1.available;
        let c2 = chip_color_3d(layer2.color_id, p3_2, layer2.cell_id, layer2.edge_fade, layer2.local_pos, clean_binder);
        col = mix(col, c2, m2);
        let r2 = 0.32 + fract(layer2.color_id * 13.7) * 0.12 + scratch;
        height = mix(height, 0.50, m2);
        rough = mix(rough, r2, m2);

        // 4. 暴露底浆中的刚性细砂骨料（3 层真 3D 散点）
        let chip_total = clamp(layer1.mask + m2, 0.0, 1.0);
        let exposed_binder = 1.0 - smoothstep(0.0, 0.35, chip_total);

        let sand1 = sand_layer_3d(p3, 148.0, 0.72, 0.095, 0.220, vec3<f32>(13.7, 29.1, 4.3));
        let sm1 = sand1.mask * exposed_binder;
        col = mix(col, sand1.color, sm1 * 0.78);
        rough = mix(rough, sand1.rough, sm1 * 0.75);

        let sand2 = sand_layer_3d(p3 + vec3<f32>(0.41, 0.73, 0.19), 268.0, 0.85, 0.095, 0.220, vec3<f32>(71.3, 19.7, 11.2));
        let sm2 = sand2.mask * exposed_binder * (1.0 - sm1);
        col = mix(col, sand2.color, sm2 * 0.72);
        rough = mix(rough, sand2.rough, sm2 * 0.68);

        let sand3 = sand_layer_3d(p3 + vec3<f32>(0.19, 0.53, 0.67), 412.0, 0.88, 0.100, 0.215, vec3<f32>(37.9, 61.4, 29.8));
        let sm3 = sand3.mask * exposed_binder * (1.0 - clamp(sm1 + sm2, 0.0, 1.0));
        col = mix(col, sand3.color, sm3 * 0.60);
        rough = mix(rough, sand3.rough, sm3 * 0.55);

        // 5. 成片聚集的微气孔（仅在暴露底浆处出现）
        let cluster = smoothstep(0.38, 0.78, noise3(p3 * 5.5 + vec3<f32>(3.7, 9.1, 6.2)));
        let pit = pinhole_mask_3d(p3, 60.0) * exposed_binder * cluster;
        col *= 1.0 - pit * 0.58;
        rough = mix(rough, 0.94, pit);
        height -= pit * 0.020;

        // 6. 3D 连续无边界大片脏污渐变场（强度 0→1，无硬边缘与水渍环）
        let g_warp = vec3<f32>(
            fbm3(p3 * 0.85 + vec3<f32>(4.7, 12.1, 2.3)) - 0.47,
            fbm3(p3 * 0.85 + vec3<f32>(19.3, 3.8, 7.6)) - 0.47,
            fbm3(p3 * 0.85 + vec3<f32>(8.2, 5.1, 16.4)) - 0.47,
        ) * 0.42;
        let macro_n = fbm3(p3 * 1.15 + g_warp + vec3<f32>(21.3, 14.8, 5.7));
        let mid_n = fbm3(p3 * 2.5 + g_warp * 1.2 + vec3<f32>(33.1, 7.4, 19.2));
        let combined_n = macro_n * 0.72 + mid_n * 0.28;
        let grime_field = smoothstep(0.41, 0.53, combined_n);
        let porosity = mix(1.0, 0.42, chip_total);
        let dirt_w = clamp(grime_field * DIRT_AMOUNT * porosity, 0.0, 0.72);
        let dirt_col = srgb_to_linear(vec3<f32>(0.56, 0.50, 0.41));
        col = mix(col, dirt_col, dirt_w * 0.52);
        let traffic_polish = (1.0 - grime_field) * DIRT_AMOUNT * 0.09;
        rough = clamp(rough + dirt_w * 0.32 - traffic_polish, 0.20, 0.96);

        let sc = grinding_scratches_3d(p3);
        return SurfaceSample(col, rough, height, chip_total, sc.mask, sc.slope, sc.dir);
    }

    @fragment
    fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
        let aspect = u.resolution.x / u.resolution.y;
        let ndc = vec2<f32>((in.uv.x / aspect) * 2.0 - 1.0, in.uv.y * 2.0 - 1.0);
        let p = vec2<f32>(ndc.x * aspect, ndc.y);

        let ro = vec3<f32>(0.0, 0.22, 2.75) * max(u.zoom, 0.45);
        let cw = normalize(-ro);
        let cu = normalize(cross(cw, vec3<f32>(0.0, 1.0, 0.0)));
        let cv = cross(cu, cw);
        let rd = normalize(p.x * cu + p.y * cv + 2.1 * cw);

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
        if (disc >= 0.0) {
            let t = -b - sqrt(disc);
            if (t > 0.0) {
                let pos = ro + rd * t;
                let Ng = normalize(pos);
                let V = -rd;

                // 四元数旋转 + 真 3D 体积水磨石采样：零极点、零接缝、全 360° 锐利
                let Nrot = normalize(quat_rotate(u.quat, Ng));
                let s = eval_terrazzo_3d(Nrot);

                let up_ref = select(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(0.0, 0.0, 1.0), abs(Ng.y) > 0.99);
                let T = normalize(cross(up_ref, Ng));
                let B = cross(Ng, T);
                let T_obj = quat_rotate(u.quat, T);
                let B_obj = quat_rotate(u.quat, B);

                let eps = 0.0005;
                let hx = eval_terrazzo_3d(normalize(Nrot + T_obj * eps)).height;
                let hy = eval_terrazzo_3d(normalize(Nrot + B_obj * eps)).height;
                let n_strength = 0.003;
                let gx = clamp((s.height - hx) / eps * n_strength, -0.18, 0.18);
                let gy = clamp((s.height - hy) / eps * n_strength, -0.18, 0.18);

                // 把物体空间磨痕切线逆旋转回世界空间
                let q_inv = vec4<f32>(-u.quat.xyz, u.quat.w);
                let T_s_raw = quat_rotate(q_inv, s.scratch_dir);
                let T_s = normalize(T_s_raw - Ng * dot(T_s_raw, Ng) + vec3<f32>(0.0001, 0.0, 0.0));
                let B_s = normalize(cross(Ng, T_s));
                let groove_tilt = s.scratch_slope * mix(0.40, 0.82, s.chip_mask);
                let N = normalize(Ng + T * gx + B * gy + B_s * groove_tilt);

                let eff_rough = clamp(s.roughness - s.scratch_mask * 0.16 * s.chip_mask, 0.12, 0.96);
                let groove_ao = 1.0 - s.scratch_mask * mix(0.06, 0.14, s.chip_mask);
                let base_albedo = s.albedo * groove_ao;
                let aniso = mix(0.08, 0.78, s.scratch_mask * s.chip_mask);

                let key_dir = vec3<f32>(0.62, 0.72, 0.60);
                var shaded = eval_aniso_ggx(N, T_s, B_s, V, key_dir, vec3<f32>(2.45, 2.30, 2.08), base_albedo, eff_rough, aniso);
                shaded += eval_aniso_ggx(N, T_s, B_s, V, vec3<f32>(-0.85, 0.35, 0.30), vec3<f32>(0.75, 0.88, 1.05), base_albedo, eff_rough, aniso);

                let R = reflect(-V, N);
                let NdotV = max(dot(N, V), 0.001);
                let f_ibl = 0.04 + (max((1.0 - eff_rough) * 0.86 + 0.14, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
                shaded += studio_env_color(R, eff_rough) * f_ibl * (1.0 - eff_rough * 0.62) * 1.18;
                shaded += base_albedo * studio_env_color(N, 1.0) * 0.42;
                shaded += base_albedo * vec3<f32>(0.16, 0.15, 0.14) * max(-Ng.y, 0.0) * 0.45;

                let rim = pow(1.0 - max(dot(Ng, V), 0.0), 3.0);
                shaded += vec3<f32>(0.08, 0.085, 0.095) * rim;
                col = shaded;
            }
        }

        return vec4<f32>(aces_tonemap(col), 1.0);
    }
