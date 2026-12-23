// #include "core/material.wgsl"
// #include "core/noise.wgsl"
// #include "geometry/_preview_sizes.wgsl"

// Matte black paint: periodic flow and pores combined with sparse 3D defects at bake time.
const BASE_PAINT_SRGB: vec3<f32> = vec3<f32>(0.150, 0.152, 0.156);
const BASE_ROUGHNESS: f32        = 0.565;
const PAINT_REPEAT_M = 0.150;
const DEFECT_DOMAIN_M = 0.159;
const NORMAL_PACK_SCALE: f32     = 1.25;

const LUMP_RELIEF_AMP: f32       = 1.16;
const FLOW_CURD_AMP: f32         = 1.16;
const BEAD_BUBBLE_AMP: f32       = 1.04;
const DRY_CRUST_AMP: f32         = 1.00;
const CREVICE_AO_STRENGTH: f32   = 0.44;
const MACRO_UNEVEN_AMP: f32      = 0.68;
const SPARSE_3D_AMP: f32         = 0.62;
const WEAR_DUST_AMP: f32         = 0.44;
const PORE_THRESHOLD = 0.60;
const PORE_DECAY_LENGTHS = vec2f(0.00180, 0.00322);
const PORE_BLEND_WIDTHS = vec2f(0.00020, 0.00110);
const PORE_SPECULAR_RETENTION = 0.50;

@group(0) @binding(1) var paint_tex: texture_2d<f32>;
@group(0) @binding(2) var paint_sampler: sampler;
@group(0) @binding(3) var paint_normal_tex: texture_2d<f32>;
@group(0) @binding(4) var paint_mask_tex: texture_2d<f32>;

fn linear_to_srgb(c: vec3<f32>) -> vec3<f32> {
    return pow(clamp(c, vec3<f32>(0.0), vec3<f32>(1.0)), vec3<f32>(1.0 / 2.2));
}

fn seeded_hash(ip: vec2i, seed: i32) -> f32 {
    return dh_hash31(vec3f(vec2f(ip), f32(seed)));
}

fn seeded_jitter(ip: vec2i, seed: i32) -> vec2f {
    return dh_hash33(vec3f(vec2f(ip), f32(seed))).xy;
}

// Unsigned offset avoids negative-remainder seams on DX12.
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

fn tile_noise_rot(uv: vec2<f32>, a: i32, b: i32, seed: i32) -> f32 {
    let p = rot_uv(uv, a, b);
    let i = floor(p);
    let f = p - i;
    let w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    let ii = vec2<i32>(i);

    let n00 = seeded_hash(wrap_rot_cell(ii + vec2<i32>(0, 0), a, b), seed);
    let n10 = seeded_hash(wrap_rot_cell(ii + vec2<i32>(1, 0), a, b), seed);
    let n01 = seeded_hash(wrap_rot_cell(ii + vec2<i32>(0, 1), a, b), seed);
    let n11 = seeded_hash(wrap_rot_cell(ii + vec2<i32>(1, 1), a, b), seed);
    return mix(mix(n00, n10, w.x), mix(n01, n11, w.x), w.y);
}

// Wrap the sheared lattice with M = [[fx, sx], [0, fy]].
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

fn tile_noise_aniso(uv: vec2<f32>, fx: i32, fy: i32, sx: i32, seed: i32) -> f32 {
    let p = aniso_uv(uv, fx, fy, sx);
    let i = floor(p);
    let f = p - i;
    let w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    let ii = vec2<i32>(i);

    let n00 = seeded_hash(wrap_aniso_cell(ii + vec2<i32>(0, 0), fx, fy, sx), seed);
    let n10 = seeded_hash(wrap_aniso_cell(ii + vec2<i32>(1, 0), fx, fy, sx), seed);
    let n01 = seeded_hash(wrap_aniso_cell(ii + vec2<i32>(0, 1), fx, fy, sx), seed);
    let n11 = seeded_hash(wrap_aniso_cell(ii + vec2<i32>(1, 1), fx, fy, sx), seed);
    return mix(mix(n00, n10, w.x), mix(n01, n11, w.x), w.y);
}

fn smooth_billow_aniso(uv: vec2<f32>, fx: i32, fy: i32, sx: i32, softness: f32, seed: i32) -> f32 {
    let v = tile_noise_aniso(uv, fx, fy, sx, seed) * 2.0 - 1.0;
    let b_raw = sqrt(v * v + softness);
    let b_min = sqrt(softness);
    let b_max = sqrt(1.0 + softness);
    return clamp((b_raw - b_min) / max(b_max - b_min, 0.001), 0.0, 1.0);
}

// Gravity points toward +Y in bake UVs.
fn paint_flow_dir(uv: vec2<f32>) -> vec2<f32> {
    let a1 = (tile_noise_aniso(uv + vec2<f32>(0.17, 0.39), 5, 3, 1, 101) - 0.5) * 0.42;
    let a2 = (tile_noise_aniso(uv + vec2<f32>(0.63, 0.21), 9, 5, -2, 211) - 0.5) * 0.18;
    let ang = 1.5707963 + a1 + a2;
    return vec2<f32>(cos(ang), sin(ang));
}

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

fn eval_clump_density(uv: vec2<f32>) -> f32 {
    let d1 = tile_noise_aniso(uv + vec2<f32>(0.29, 0.71), 5, 3, 1, 911);
    let d2 = tile_noise_aniso(uv + vec2<f32>(0.81, 0.17), 10, 5, -2, 977);
    let d3 = tile_noise_rot(uv + vec2<f32>(0.43, 0.54), 11, 8, 1031);
    let raw = d1 * 0.50 + d2 * 0.32 + d3 * 0.18;
    return mix(0.46, 1.0, smoothstep(0.16, 0.84, raw));
}

fn flow_coordinates(rel: vec2f, shear: f32, aspect: f32, flow: vec2f, angle: f32) -> vec2f {
    let p = vec2f(rel.x - shear * rel.y, rel.y * aspect);
    let c = cos(angle);
    let s = sin(angle);
    let axis = vec2f(flow.x * c - flow.y * s, flow.x * s + flow.y * c);
    return vec2f(dot(p, axis), dot(p, vec2f(-axis.y, axis.x)));
}

fn sagged_axis(s: f32, sag: f32) -> f32 {
    return s - sag / (1.0 + s * s);
}

fn rounded_core(radius_sq: f32, shape: vec2f) -> f32 {
    let w = max(1.0 - radius_sq, 0.0);
    return w * w * (shape.x + shape.y * w);
}

fn soft_wake(radius_sq: f32, amplitude: f32) -> f32 {
    let w = max(1.0 - radius_sq, 0.0);
    return w * w * w * amplitude;
}

fn run_cell_fade(rel: vec2f) -> f32 {
    // An outgoing cell is at least 1.18 away along one grid axis.
    let t = clamp((vec2f(1.17) - abs(rel)) / 0.23, vec2f(0.0), vec2f(1.0));
    let fade = t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
    return fade.x * fade.y;
}

// Returns run relief and pooling at the downstream end.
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
    seed: i32,
    irregular: bool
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

            let occ_rnd = seeded_hash(cell, seed + 13);
            if (occ_rnd > base_occ) { continue; }

            let prio = occ_rnd / max(base_occ, 0.001);
            let dens_gate = smoothstep(prio * 0.56 - 0.18, prio * 0.56 + 0.34, density);
            if (dens_gate < 0.004) { continue; }

            let jitter = seeded_jitter(cell, seed + 79);
            let center = vec2<f32>(f32(x), f32(y)) + 0.18 + jitter * 0.64;
            let rel = f - center;

            let r_sz   = seeded_hash(cell, seed + 193);
            let r_el   = seeded_hash(cell, seed + 311);
            let r_ang  = seeded_hash(cell, seed + 439);
            let r_skw  = seeded_hash(cell, seed + 577);
            let r_amp  = seeded_hash(cell, seed + 709);
            let r_bend = seeded_hash(cell, seed + 827);

            let st = flow_coordinates(rel, shear_ratio, aniso, flow_uv, (r_ang - 0.5) * 0.46);
            let s = st.x;
            let t = st.y;

            let rad = mix(rad_min, rad_max, r_sz) * mix(0.88, 1.10, dens_gate);
            let elong = mix(elong_min, elong_max, r_el);
            let rad_s = min(rad * elong, 0.72 * aniso);
            let rad_t = min(rad * mix(0.86, 1.14, jitter.x), 0.94);

            let u_s = s / max(rad_s, 0.06);
            let bend1 = (r_bend - 0.5) * 0.34;
            let bend2 = (r_skw - 0.5) * 0.22;
            let u_s_cl = u_s / sqrt(1.0 + 0.55 * u_s * u_s);
            var pear_w = 1.0 + 0.08 * u_s_cl;
            var t_m = t - (bend1 * u_s_cl + bend2 * u_s_cl * u_s_cl) * rad_t;
            var pool_width = 1.06;
            var pool_shift = 0.36;
            if (irregular) {
                let phase = (u_s + r_bend - 0.5) * mix(3.0, 5.0, r_el);
                let tip = smoothstep(-0.1, 0.85, u_s);
                pear_w *= 1.0 + mix(0.14, 0.28, r_sz) * sin(phase + r_skw * 6.2831853);
                t_m -= rad_t * (sin(phase) * 0.20 + (r_ang - 0.5) * 0.58 * tip);
                pool_width = mix(0.72, 1.21, r_amp);
                pool_shift = mix(0.19, 0.53, r_bend);
            }
            let u_t = t_m / max(rad_t * pear_w, 0.06);

            // Shift the run's peak downstream.
            let k_sag = mix(0.36, 0.56, r_skw);
            let g_s = sagged_axis(u_s, k_sag);
            let k_body = rounded_core(g_s * g_s + u_t * u_t, vec2f(0.42, 0.58));

            let s_p = (s - rad_s * pool_shift) / max(rad * mix(0.84, 1.08, r_skw), 0.06);
            let t_p = t_m / max(rad_t * pool_width, 0.06);
            let g_p = sagged_axis(s_p, 0.34);
            let k_pool = rounded_core(g_p * g_p + t_p * t_p, vec2f(0.35, 0.65));

            // Shallow upstream trail.
            let s_tr = (s + rad_s * 0.54) / max(min(rad_s * 0.96, 0.74 * aniso), 0.08);
            let t_tr = t_m / max(rad_t * 0.76, 0.06);
            let k_tr = soft_wake(s_tr * s_tr + t_tr * t_tr, 0.44);

            let k_run = k_body * 0.68 + k_pool * 0.62 * (1.0 - 0.34 * k_body) + k_tr * (1.0 - 0.62 * k_body);
            if (k_run <= 0.0005) { continue; }

            var amp = mix(0.54, 1.08, r_amp) * dens_gate;
            if (irregular) {
                // Fade before a cell leaves the 3x3 neighborhood (minimum distance 1.18).
                amp *= 1.0 - smoothstep(0.94, 1.17, max(abs(rel.x), abs(rel.y)));
            } else {
                amp *= run_cell_fade(rel);
            }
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

// Returns height delta, bead/blister coverage, and collapsed-blister coverage.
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

            if (seeded_hash(cell, seed + 17) > prob) { continue; }

            let jitter = seeded_jitter(cell, seed + 83);
            let center = vec2<f32>(f32(x), f32(y)) + 0.20 + jitter * 0.60;
            let kind = seeded_hash(cell, seed + 313);
            let blister = kind >= 0.48;
            let stretch = seeded_hash(cell, seed + 587);
            let radius = mix(rad_min, rad_max, seeded_hash(cell, seed + 197));
            let tilt = (seeded_hash(cell, seed + 719) - 0.5) * 0.44;
            let local_pos = flow_coordinates(f - center, shear_ratio, aniso, flow_uv, tilt);
            let radii = vec2f(
                min(radius * select(mix(1.32, 1.72, stretch), mix(1.22, 1.54, stretch), blister), 0.74 * aniso),
                radius * select(mix(0.86, 1.05, jitter.x), mix(0.86, 1.06, jitter.y), blister)
            );

            let along = local_pos.x / max(radii.x, 0.04);
            let softened_along = along / sqrt(1.0 + 0.55 * along * along);
            let lean = (seeded_hash(cell, seed + 863) - 0.5) * 0.34;
            let asymmetry = (seeded_hash(cell, seed + 991) - 0.5) * 0.28;
            let bend = lean * softened_along
                     + asymmetry * select(0.45, 0.42, blister) * softened_along * softened_along;
            let across = local_pos.y - bend * radii.y * select(0.65, 0.60, blister);
            let side = across / sqrt(across * across + radii.y * radii.y * 0.45);
            let width_skew = 1.0 + asymmetry * select(0.24, 0.22, blister) * side;
            let taper = 1.0 + select(0.08, 0.07, blister) * softened_along;
            let dome_uv = vec2f(
                sagged_axis(along, select(mix(0.34, 0.48, stretch), mix(0.26, 0.40, stretch), blister)),
                across / max(radii.y * width_skew * taper, 0.04)
            );
            let core = max(1.0 - dot(dome_uv, dome_uv), 0.0);
            let shape = select(core, 0.24 + 0.76 * core, blister);
            let dome_curve = select(2.1, 2.2, blister);
            let dome = (1.0 - exp(-dome_curve * (core * core) * shape)) / (1.0 - exp(-dome_curve));

            let wake_uv = vec2f(
                (local_pos.x + radii.x * select(0.62, 0.52, blister))
                    / max(min(radii.x * select(0.96, 0.88, blister), 0.74 * aniso), 0.05),
                across / max(radii.y * 0.88, 0.04)
            );
            let wake = soft_wake(dot(wake_uv, wake_uv), select(0.36, 0.26, blister));
            let raised = dome + wake * (1.0 - select(0.68, 0.72, blister) * dome);
            if (raised <= 0.001) { continue; }

            var profile = raised;
            if (kind > 0.91) {
                let pin_uv = vec2f(local_pos.x + radii.x * 0.16, across) / max(radii * vec2f(0.48, 0.46), vec2f(0.03));
                let dimple = mix(0.20, 0.34, fract(kind * 37.1)) * exp(-dot(pin_uv, pin_uv) * 2.4);
                profile -= dimple;
                pin_acc = max(pin_acc, clamp(dimple * 0.54, 0.0, 1.0));
            }
            let amplitude = mix(0.68, 1.12, seeded_hash(cell, seed + 443)) * amp_scale;
            h_acc += profile * amplitude * select(0.92, 0.96, blister);
            mask_acc = max(mask_acc, clamp(select(dome + wake * 0.45, raised, blister), 0.0, 1.0));
        }
    }

    return vec3<f32>(h_acc, clamp(mask_acc, 0.0, 1.0), clamp(pin_acc, 0.0, 1.0));
}

struct CurdSheet {
    height: f32,
    coverage: f32,
    swell_noise: f32,
};

fn eval_flowed_curd_sheet(w_uv: vec2<f32>, density: f32) -> CurdSheet {
    let b1 = smooth_billow_aniso(w_uv + vec2<f32>(0.15, 0.43), 9, 4, 1, 0.080, 5003);
    let b2 = smooth_billow_aniso(w_uv + vec2<f32>(0.59, 0.19), 15, 7, -2, 0.072, 5113);
    let b3 = smooth_billow_aniso(w_uv + vec2<f32>(0.27, 0.77), 18, 12, 3, 0.078, 5231);
    let b4 = smooth_billow_aniso(w_uv + vec2<f32>(0.73, 0.51), 27, 16, -3, 0.082, 5417);

    // Upstream offsets shift relief toward the downstream crests.
    let b1_up = smooth_billow_aniso(w_uv + vec2<f32>(0.15, 0.43 - 0.024), 9, 4, 1, 0.080, 5003);
    let b2_up = smooth_billow_aniso(w_uv + vec2<f32>(0.59, 0.19 - 0.016), 15, 7, -2, 0.072, 5113);
    let b3_up = smooth_billow_aniso(w_uv + vec2<f32>(0.27, 0.77 - 0.012), 18, 12, 3, 0.078, 5231);
    let d1 = b1_up - b1;
    let d2 = b2_up - b2;
    let d3 = b3_up - b3;
    let sag_transfer = (d1 * 0.44 + d2 * 0.34 + d3 * 0.22) * 0.48;
    let curd_val = b1 * 0.30 + b2 * 0.28 + b3 * 0.22 + b4 * 0.12;
    let swell = tile_noise_aniso(w_uv + vec2<f32>(0.72, 0.31), 6, 3, -1, 5351) - 0.5;
    let curd_h = ((curd_val * mix(0.74, 1.16, density) + sag_transfer) * 0.185 + swell * 0.050) * FLOW_CURD_AMP;
    return CurdSheet(curd_h, curd_val, swell + 0.5);
}

fn coarse_run(w_uv: vec2f, density: f32, flow_uv: vec2f) -> vec2f {
    return tile_flow_runs_aniso(w_uv + vec2f(0.11, 0.27), 9, 5, 1,
        clamp(density * 0.88 + 0.16, 0.0, 1.0),
        0.88, 0.42, 0.66, 1.30, 1.95, 1.95, flow_uv, 1103, true);
}

struct PaintRelief {
    height: f32,
    pore_level: f32,
    pore_decay_length: f32,
    crust_height: f32,
    lump_crown: f32,
    crevice: f32,
    bead_bubble: f32,
    bubble_pin: f32,
};

struct MainPaintRuns {
    a: vec2f,
    b: vec2f,
    crust_height: f32,
    pore_level: f32,
};

fn eval_main_paint_runs(w_uv: vec2f, density: f32, flow_uv: vec2f) -> MainPaintRuns {
    let c_main_a = tile_flow_runs_aniso(
        w_uv + vec2<f32>(0.37, 0.61),
        16, 9, -2,
        density,
        0.94, 0.40, 0.64, 1.35, 2.15, 2.25,
        flow_uv, 2029, false
    );

    let c_main_b = tile_flow_runs_aniso(
        w_uv + vec2<f32>(0.73, 0.19),
        23, 14, 3,
        clamp(density * 0.94 + 0.08, 0.0, 1.0),
        0.90, 0.38, 0.58, 1.22, 1.85, 2.05,
        flow_uv, 3109, false
    );

    let curd_detail_1 = smooth_billow_aniso(w_uv + vec2<f32>(0.41, 0.82), 35, 21, -2, 0.13, 4217);
    let curd_detail_2 = smooth_billow_aniso(w_uv + vec2<f32>(0.83, 0.29), 47, 29, 3, 0.15, 4339);
    let lump_crust = (curd_detail_1 * 0.60 + curd_detail_2 * 0.40 - 0.5) * 0.056 * DRY_CRUST_AMP;
    let overlap = c_main_a.x * c_main_b.x * smoothstep(0.32, 0.58, density);
    let edge_variation = 1.0 + 0.85 * (curd_detail_1 - curd_detail_2);
    return MainPaintRuns(c_main_a, c_main_b, lump_crust, overlap * edge_variation - PORE_THRESHOLD);
}

fn eval_pore_level(uv: vec2f) -> f32 {
    return eval_main_paint_runs(uv + paint_flow_warp(uv), eval_clump_density(uv), paint_flow_dir(uv)).pore_level;
}

fn eval_flowed_paint_relief(uv: vec2f) -> PaintRelief {
    let density = eval_clump_density(uv);
    let flow_uv = paint_flow_dir(uv);
    let warp = paint_flow_warp(uv);
    let w_uv = uv + warp;
    let curd = eval_flowed_curd_sheet(w_uv, density);
    let runs = eval_main_paint_runs(w_uv, density, flow_uv);
    let c_main_a = runs.a;
    let c_main_b = runs.b;
    let lump_crust = runs.crust_height;

    // Translate the whole periodic field so deposition and removal integrate equally.
    let c_coarse = coarse_run(w_uv, density, flow_uv);
    let source_uv = uv + vec2f(0.0, 0.048);
    let c_source = coarse_run(source_uv + paint_flow_warp(source_uv),
        eval_clump_density(source_uv), paint_flow_dir(source_uv));
    let coarse_transfer = dot(c_coarse - c_source, vec2f(0.102, 0.01512));

    let c_speck = tile_flow_runs_aniso(
        w_uv + vec2<f32>(0.53, 0.83),
        36, 22, -3,
        clamp(density * 0.84 + 0.16, 0.0, 1.0),
        0.84, 0.34, 0.52, 1.18, 1.72, 1.45,
        flow_uv, 4513, false
    );

    let primary_raw = c_main_a.x * 0.84 + c_main_b.x * 0.62 + curd.coverage * 0.30 + c_speck.x * 0.28;
    let primary_h = 1.0 - exp(-1.58 * primary_raw);
    let fine_pool = c_main_a.y * 0.60 + c_main_b.y * 0.46;
    let pool_lump = clamp(fine_pool + c_coarse.y * 0.36, 0.0, 1.0);

    let bb_uv = uv + warp * 0.85;
    let bb_md = tile_beads_and_bubbles_flow(bb_uv + vec2<f32>(0.19, 0.47), 27, 19, 2, 0.086, 0.24, 0.36, 0.068, flow_uv, 7109);
    let bb_sm = tile_beads_and_bubbles_flow(bb_uv + vec2<f32>(0.67, 0.23), 41, 29, -3, 0.076, 0.21, 0.32, 0.042, flow_uv, 7433);
    let bb_h = (bb_md.x + bb_sm.x) * BEAD_BUBBLE_AMP;
    let bead_bubble = clamp(max(bb_md.y, bb_sm.y) * BEAD_BUBBLE_AMP, 0.0, 1.0);
    let bubble_pin = clamp(max(bb_md.z, bb_sm.z) * BEAD_BUBBLE_AMP, 0.0, 1.0);

    let buildup = (primary_h * 0.245 + clamp(fine_pool, 0.0, 1.0) * 0.042) * LUMP_RELIEF_AMP
                + lump_crust * (0.52 + 0.48 * primary_h) + bb_h;
    let total_h = curd.height + coarse_transfer * LUMP_RELIEF_AMP + buildup;

    let lump_crown = clamp(primary_h * 0.58 + pool_lump * 0.28 + c_coarse.x * 0.14 + bead_bubble * 0.26, 0.0, 1.0);

    let valley_shape = 1.0 - smoothstep(0.18, 0.70, primary_h * 0.72 + curd.coverage * 0.34);
    let surrounded = smoothstep(0.30, 0.80, density * 0.50 + c_coarse.x * 0.40 + pool_lump * 0.30 + curd.coverage * 0.22);
    let crevice = clamp(valley_shape * surrounded * (1.0 - bead_bubble * 0.75), 0.0, 1.0);

    let pore_decay_length = mix(PORE_DECAY_LENGTHS.x, PORE_DECAY_LENGTHS.y, smoothstep(0.25, 0.75, curd.swell_noise));
    return PaintRelief(total_h, runs.pore_level, pore_decay_length, lump_crust, lump_crown, crevice, bead_bubble, bubble_pin);
}

fn eval_dry_paint_skin(uv: vec2<f32>) -> vec2<f32> {
    let s1 = tile_noise_rot(uv + vec2<f32>(0.31, 0.73), 67, 33, 6007) - 0.5;
    let s2 = tile_noise_rot(uv + vec2<f32>(0.77, 0.14), 113, 127, 6121) - 0.5;
    let s3 = tile_noise_rot(uv + vec2<f32>(0.52, 0.46), 239, 137, 6229) - 0.5;
    let skin_mod = 0.76 + 0.48 * tile_noise_rot(uv + vec2<f32>(0.11, 0.62), 19, 15, 6337);
    let skin_h = (s1 * 0.0125 + s2 * 0.0072 + s3 * 0.0034) * skin_mod * DRY_CRUST_AMP;
    let micro_skin = clamp(0.5 + (s1 * 0.96 + s2 * 0.80 + s3 * 0.56) * skin_mod, 0.0, 1.0);
    return vec2<f32>(skin_h, micro_skin);
}

fn pore_rough_zones(distance: f32) -> f32 {
    let rim = 1.0 - smoothstep(0.00025, 0.00135, abs(distance));
    let center = smoothstep(0.00120, 0.00280, distance);
    return rim + center * (1.0 - rim);
}

struct PoreSurface {
    height: f32,
    rough_zone: f32,
};

fn eval_pore_surface(rl: PaintRelief, skin_height: f32, distance: f32) -> PoreSurface {
    let floor_height = 0.29 + (rl.height - 0.24) * 0.28
                     + rl.crust_height * 0.85 + skin_height * 0.80;
    let rough_zone = pore_rough_zones(distance);
    let grain = skin_height * 0.65 * rough_zone;
    if (distance >= 0.0) { return PoreSurface(floor_height + grain, rough_zone); }

    let outward_distance = -distance;
    let falloff = 1.0 + outward_distance / rl.pore_decay_length;
    let quadratic = 1.0 / (falloff * falloff);
    let film_height = 0.20 + rl.height + skin_height;
    let shallow = 1.0 - smoothstep(0.025, 0.065, abs(film_height - floor_height));
    // Match height and slope at the floor and at the inverse-square tail.
    let collar_width = mix(PORE_BLEND_WIDTHS.x, PORE_BLEND_WIDTHS.y, shallow);
    let recess_weight = mix(1.0, quadratic, smoothstep(0.0, collar_width, outward_distance));
    return PoreSurface(mix(film_height, floor_height, recess_weight) + grain, rough_zone);
}

fn pore_sample_height(rl: PaintRelief, uv: vec2f, gradient_scale: f32) -> f32 {
    return eval_pore_surface(rl, eval_dry_paint_skin(uv).x, rl.pore_level / gradient_scale).height;
}

fn limit_slope(slope: vec2f) -> vec2f {
    let limit = 0.96 / NORMAL_PACK_SCALE;
    return limit * slope / sqrt(limit * limit + slope * slope);
}

fn pore_gradient_scale(gradient: vec2f) -> f32 {
    return sqrt(dot(gradient, gradient) + 9.0);
}

fn pore_neighbor_scales(uv: vec2f, eps: f32, level: f32, axial: vec4f, gradient: vec2f, center_scale: f32) -> vec4f {
    let near_pore = 1.0 - smoothstep(0.010, 0.020, abs(level) / center_scale);
    if (near_pore <= 0.0) { return vec4f(center_scale); }

    // Use a 3x3 stencil for the gradient at each axial sample. Corners only need the pore field.
    let pp = eval_pore_level(uv + vec2f(eps, eps));
    let pm = eval_pore_level(uv + vec2f(eps, -eps));
    let mp = eval_pore_level(uv + vec2f(-eps, eps));
    let mm = eval_pore_level(uv - vec2f(eps, eps));
    let inv_span = 0.5 / eps;
    let axial_change = (axial.xz + axial.yw - 2.0 * level) / eps;
    let scales = vec4f(
        pore_gradient_scale(vec2f(gradient.x + axial_change.x, (pp - pm) * inv_span)),
        pore_gradient_scale(vec2f(gradient.x - axial_change.x, (mp - mm) * inv_span)),
        pore_gradient_scale(vec2f((pp - mp) * inv_span, gradient.y + axial_change.y)),
        pore_gradient_scale(vec2f((pm - mm) * inv_span, gradient.y - axial_change.y))
    );
    return mix(vec4f(center_scale), scales, near_pore);
}

// #include "core/bake.wgsl"

fn bake_paint_tile(uv: vec2f) -> BakeOutput {
    let rl = eval_flowed_paint_relief(uv);
    let sk = eval_dry_paint_skin(uv);

    // Render-target V is flipped relative to bake UV.y.
    let eps = 0.00050;
    let xp = uv + vec2f(eps, 0.0);
    let xm = uv - vec2f(eps, 0.0);
    let yp = uv + vec2f(0.0, eps);
    let ym = uv - vec2f(0.0, eps);
    let rxp = eval_flowed_paint_relief(xp);
    let rxm = eval_flowed_paint_relief(xm);
    let ryp = eval_flowed_paint_relief(yp);
    let rym = eval_flowed_paint_relief(ym);
    let axial = vec4f(rxp.pore_level, rxm.pore_level, ryp.pore_level, rym.pore_level);
    let gradient = (axial.xz - axial.yw) / (2.0 * eps);
    let level_gradient = pore_gradient_scale(gradient);
    let neighbor_scales = pore_neighbor_scales(uv, eps, rl.pore_level, axial, gradient, level_gradient);
    let pore_distance = rl.pore_level / level_gradient;
    let pore = eval_pore_surface(rl, sk.x, pore_distance);
    let hx = pore_sample_height(rxp, xp, neighbor_scales.x) - pore_sample_height(rxm, xm, neighbor_scales.y);
    let hy = pore_sample_height(ryp, yp, neighbor_scales.z) - pore_sample_height(rym, ym, neighbor_scales.w);
    let normal_scale = 0.0275;
    let slope = limit_slope(vec2f(-hx, hy) / (2.0 * eps) * normal_scale);

    let lump_crown = rl.lump_crown;
    let crevice = rl.crevice;
    let bead_bubble = rl.bead_bubble;
    let bubble_pin = rl.bubble_pin;
    let micro_skin = sk.y;

    let mottle_lo = tile_noise_rot(uv + vec2<f32>(0.29, 0.61), 7, 5, 7001) - 0.5;
    let skin_col = (micro_skin - 0.5) * 0.070 * DRY_CRUST_AMP;

    var col_lin = srgb_to_linear(BASE_PAINT_SRGB);
    col_lin *= 1.0 + mottle_lo * 0.08 + skin_col;

    let ao = clamp(1.0 - crevice * 0.34 * CREVICE_AO_STRENGTH - bubble_pin * 0.18, 0.68, 1.0);
    col_lin *= ao;

    let slope_len = length(slope);
    let rough = clamp(
        BASE_ROUGHNESS
        - lump_crown * 0.026
        - bead_bubble * 0.036
        + crevice * 0.095 * CREVICE_AO_STRENGTH
        + bubble_pin * 0.16
        + (micro_skin - 0.5) * 0.105 * DRY_CRUST_AMP
        + mottle_lo * 0.040
        + slope_len * 0.026
        + pore.rough_zone * (0.08 + 0.05 * micro_skin),
        0.48,
        0.82
    );

    let albedo_srgb_packed = linear_to_srgb(col_lin);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(albedo_srgb_packed, rough);
    out.normal_height = vec4<f32>(
        clamp(slope * NORMAL_PACK_SCALE, vec2f(-1.0), vec2f(1.0)) * 0.5 + 0.5,
        // Spare channel: pore coverage for specular attenuation.
        smoothstep(-0.0018, 0.0, pore_distance),
        clamp(pore.height, 0.0, 1.0)
    );
    // Mask RGBA: crevice, bead/blister coverage, pinhole, AO.
    out.aniso_data = vec4<f32>(crevice, bead_bubble, bubble_pin, ao);
    return out;
}


struct SampledPaint {
    albedo: vec3<f32>,
    roughness: f32,
    dn_obj: vec3<f32>,
    crevice: f32,
    bead_bubble: f32,
    bubble_pin: f32,
    ao: f32,
    pore_coverage: f32,
};

fn project_paint_tile(uv: vec2f, weight: f32) -> BakeOutput {
    if (weight == 0.0) { return BakeOutput(vec4f(0), vec4f(0), vec4f(0)); }
    return bake_paint_tile(fract(vec2f(uv.x, -uv.y)));
}

fn bake_paint_3d(p: vec3f, nrot: vec3f) -> SampledPaint {
    let w_raw = pow(abs(nrot), vec3f(12.0));
    let w_normalized = w_raw / dot(w_raw, vec3f(1.0));
    let weights = w_normalized * smoothstep(vec3f(0.0001), vec3f(0.001), w_normalized);
    let w = weights / dot(weights, vec3f(1.0));
    let x = project_paint_tile(p.zy + vec2f(0.13, 0.37), w.x);
    let y = project_paint_tile(p.xz + vec2f(0.51, 0.23), w.y);
    let z = project_paint_tile(p.xy, w.z);
    let ar = x.albedo_rough * w.x + y.albedo_rough * w.y + z.albedo_rough * w.z;
    let mk = x.aniso_data * w.x + y.aniso_data * w.y + z.aniso_data * w.z;
    let nh_x = x.normal_height;
    let nh_y = y.normal_height;
    let nh_z = z.normal_height;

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
    let pore_coverage = dot(vec3f(nh_x.z, nh_y.z, nh_z.z), w);
    return SampledPaint(albedo_lin, ar.a, dn_obj, mk.r, mk.g, mk.b, mk.a, pore_coverage);
}

struct Defect3DResult {
    grad_obj: vec3<f32>,
    bump_mask: f32,
    pin_mask: f32,
};

struct DefectProfile {
    height: f32,
    slope: vec2f,
    pin: f32,
};

fn defect_bell(uv: vec2f, normal_offset: f32) -> f32 {
    return exp(-(dot(uv, uv) + normal_offset * normal_offset));
}

// Convert the bell's slope back to the local paint coordinates, including the bend.
fn defect_bell_slope(
    bell: f32, uv: vec2f, radii: vec2f, along_rate: f32, bend_rate: f32
) -> vec2f {
    let distance_slope = 2.0 * uv / radii;
    return -bell * vec2f(distance_slope.x * along_rate + distance_slope.y * bend_rate, distance_slope.y);
}

fn defect_profile(
    local_pos: vec3f, radius: f32, kind: f32, flow_seed: f32,
    shape_seed: f32, cell_seed: f32, flow_strength: f32
) -> DefectProfile {
    let blister = kind >= 0.48;
    let stretch = select(mix(1.28, 1.64, flow_seed), mix(1.20, 1.50, flow_seed), blister);
    let body_radii = max(radius * vec2f(
        mix(1.0, stretch, flow_strength), mix(0.86, 1.05, fract(cell_seed * 83.7))
    ), vec2f(0.03));
    let normal_offset = local_pos.z / max(radius, 0.03);

    let along = local_pos.x / body_radii.x;
    let sag = select(mix(0.32, 0.45, shape_seed), mix(0.24, 0.36, shape_seed), blister) * flow_strength;
    let sag_falloff = 1.0 / (1.0 + along * along);
    let lean = (fract(flow_seed * 17.3) - 0.5) * 0.30 * flow_strength;
    let curve = (fract(cell_seed * 131.7) - 0.5) * 0.18 * flow_strength;
    let across = local_pos.y - lean * local_pos.x - curve * along * local_pos.x;

    let body_uv = vec2f(along - sag * sag_falloff, across / body_radii.y);
    let wake_radii = max(body_radii * vec2f(0.84, 0.76), vec2f(0.03));
    let wake_uv = vec2f(local_pos.x + body_radii.x * 0.56, across) / wake_radii;
    let body = defect_bell(body_uv, normal_offset);
    let wake = defect_bell(wake_uv, normal_offset);
    if (body < 0.002 && wake < 0.004) { return DefectProfile(0.0, vec2f(0.0), 0.0); }

    let sag_rate = 1.0 + 2.0 * sag * along * sag_falloff * sag_falloff;
    let bend_rate = -lean - 2.0 * curve * along;
    let wake_strength = select(0.32, 0.22, blister) * flow_strength;
    var height = select(body, 1.14 * body - 0.14 * (body * body), blister) + wake_strength * wake;
    var slope = select(1.0, 1.14 - 0.28 * body, blister) * defect_bell_slope(body, body_uv, body_radii, sag_rate, bend_rate)
              + wake_strength * defect_bell_slope(wake, wake_uv, wake_radii, 1.0, bend_rate);
    var pin = 0.0;
    if (kind > 0.92) {
        let pin_radii = max(vec2f(radius * 0.46 * mix(1.0, 1.24, flow_strength), radius * 0.42), vec2f(0.02));
        let pin_uv = vec2f(local_pos.x + radius * 0.16 * flow_strength, across) / pin_radii;
        pin = mix(0.22, 0.36, shape_seed) * defect_bell(pin_uv, local_pos.z / max(radius * 0.46, 0.02));
        height -= pin;
        slope -= defect_bell_slope(pin, pin_uv, pin_radii, 1.0, bend_rate);
    }
    return DefectProfile(height, slope, pin);
}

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
                let key = vec3f(cell + seed);
                let rnd = dh_hash31(key);
                if (rnd > prob) { continue; }

                let h3 = dh_hash33(key);
                let kind = dh_hash31(key + vec3f(149.0, 73.0, 223.0));
                let r_flow = dh_hash31(key + vec3f(251.0, 131.0, 67.0));
                let center = vec3<f32>(f32(x), f32(y), f32(z)) + 0.22 + h3 * 0.56;
                let rel = f - center;
                let u_cut = dot(rel, rel) * inv_rmax2;
                if (u_cut >= 1.0) { continue; }
                let one_m_u = 1.0 - u_cut;
                let win = one_m_u * one_m_u;

                let rad_raw = select(
                    mix(0.120, 0.205, h3.y),
                    mix(0.140, 0.220, h3.y),
                    kind >= 0.48
                );
                let rad = max(rad_raw, px_cell * 0.85);
                let ratio = clamp(rad_raw / rad, 0.0, 1.0);
                let gain = ratio * ratio * aa_fade;
                if (gain < 0.004) { continue; }

                let ang_j = (h3.z - 0.5) * 0.42;
                let cj = cos(ang_j);
                let sj = sin(ang_j);
                let axis_d = down_tan * cj + side_tan * sj;
                let perp_d = -down_tan * sj + side_tan * cj;

                let s = dot(rel, axis_d);
                let t = dot(rel, perp_d);
                let n = dot(rel, ng);

                let profile = defect_profile(vec3f(s, t, n), rad, kind, r_flow, h3.x, rnd, s_flow);
                let grad_f = profile.slope.x * axis_d + profile.slope.y * perp_d;
                let amp_mask = mix(0.62, 1.05, fract(rnd * 59.1)) * gain;
                let amp_h = amp_mask * rad;
                acc_pin = max(acc_pin, clamp(profile.pin * amp_mask * 0.62, 0.0, 1.0));

                let grad_w = (-4.0 * one_m_u * inv_rmax2) * rel;
                acc_grad += (-amp_h) * (win * grad_f + profile.height * grad_w);
                acc_bump = max(acc_bump, clamp(max(profile.height, 0.0) * amp_mask, 0.0, 1.0));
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

fn paint_tangent(n: vec3f) -> vec3f {
    let x = vec3f(1, 0, 0) - n * n.x;
    let z = vec3f(0, 0, 1) - n * n.z;
    return normalize(select(x, z, abs(n.x) > 0.99) + vec3f(1e-6, 0, 0));
}

fn bake_paint_surface(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let Ng = input.normal;
    let defects = material_coords(input, params, DEFECT_DOMAIN_M);
    let P = defects.p;
    let px_size = defects.footprint;
    let uv = material_coords(input, params, PAINT_REPEAT_M);
    let mat = bake_paint_3d(uv.p, Ng);

    let thickness_f = fbm3(P * 1.85 + vec3<f32>(7.3, 14.2, 5.1));
    let relief_mod = mix(0.74, 1.30, smoothstep(0.22, 0.78, thickness_f));
    let relief_gain = mix(1.0, relief_mod, clamp(MACRO_UNEVEN_AMP, 0.0, 1.0));

    let d3_md = eval_paint_defects_3d(Ng, P, 9.5, 0.068, vec3<i32>(19, 47, 83), px_size);
    let d3_sm = eval_paint_defects_3d(Ng, P + vec3<f32>(0.37, 0.61, 0.19), 18.5, 0.062, vec3<i32>(107, 29, 61), px_size);
    let d3_dn_obj = (d3_md.grad_obj * 0.33 + d3_sm.grad_obj * 0.22) * SPARSE_3D_AMP;
    let d3_bump = clamp((d3_md.bump_mask * 0.85 + d3_sm.bump_mask * 0.68) * SPARSE_3D_AMP, 0.0, 1.0);
    let d3_pin = clamp((d3_md.pin_mask * 0.70 + d3_sm.pin_mask * 0.50) * SPARSE_3D_AMP, 0.0, 1.0);

    let w_warp = vec3<f32>(
        fbm3(P * 1.7 + vec3<f32>(3.1, 12.7, 8.4)) - 0.47,
        fbm3(P * 1.7 + vec3<f32>(19.2, 4.3, 15.1)) - 0.47,
        fbm3(P * 1.7 + vec3<f32>(8.9, 21.4, 2.7)) - 0.47,
    ) * 0.38;
    let dust_lo = fbm3(P * 2.2 + w_warp + vec3<f32>(11.5, 6.2, 19.3));
    let dust_hi = fbm3(P * 6.8 + w_warp * 1.3 + vec3<f32>(27.1, 9.8, 4.6));
    let dust_patch = smoothstep(0.46, 0.80, dust_lo * 0.68 + dust_hi * 0.32) * WEAR_DUST_AMP;
    let rub_patch = (1.0 - smoothstep(0.24, 0.50, dust_lo)) * WEAR_DUST_AMP;

    let dn_total_obj = mat.dn_obj * relief_gain + d3_dn_obj;
    let N = normalize(Ng + dn_total_obj);

    let total_crevice = clamp(mat.crevice * relief_gain, 0.0, 1.0);
    let total_pin = clamp(mat.bubble_pin + d3_pin, 0.0, 1.0);
    let total_bb = clamp(mat.bead_bubble + d3_bump, 0.0, 1.0);

    var albedo = mat.albedo;
    albedo *= 1.0 - d3_pin * 0.22;
    let dust_col = srgb_to_linear(vec3<f32>(0.215, 0.216, 0.215));
    albedo = mix(albedo, dust_col, dust_patch * 0.14 * (0.45 + 0.55 * total_crevice));

    var rough = mat.roughness
              - rub_patch * 0.030
              - d3_bump * 0.025
              + dust_patch * 0.095
              + d3_pin * 0.12;
    rough += (relief_gain - 1.0) * 0.016;
    rough = clamp(rough, 0.47, 0.82);

    var surface = material_surface(params, Ng, albedo, rough, N, paint_tangent(Ng));
    surface.ao = clamp(mat.ao * (1.0 - d3_pin * 0.14), 0.64, 1.0);
    surface.specular_ao = clamp(1.0 - total_crevice * 0.52 * CREVICE_AO_STRENGTH - total_pin * 0.22, 0.50, 1.0);
    surface.specular_mask = (0.74 + 0.05 * total_bb) * mix(1.0, PORE_SPECULAR_RETENTION, mat.pore_coverage);
    return surface;
}

override SURFACE_BOX: bool = false;
override SURFACE_SCALE: f32 = 1.0;

// @bake-size 3264x2176
// Six 1024-square faces, with 32 texels of padding on each side.
const PAINT_GRID = vec2f(3, 2);
const PAINT_SPAN = 1024.0 / 1088.0;

fn paint_face_derivative(v: vec3f, n: vec3f, radius: f32) -> vec3f {
    return select((v - n * dot(n, v)) * (SPHERE_RADIUS_M / radius), v * BOX_HALF_SIZE_M, SURFACE_BOX);
}

fn pack_paint_surface(input: MaterialInput, params: MaterialParams) -> BakeOutput {
    let s = bake_paint_surface(input, params);
    return BakeOutput(vec4f(linear_to_srgb(s.albedo), s.roughness),
        vec4f(((s.normal - input.normal) * 127.0 + 128.0) / 255.0, s.ao),
        vec4f(s.specular_ao, s.specular_mask, 0, 0));
}

@fragment
fn fs_bake(@location(0) uv: vec2f) -> BakeOutput {
    let cell = vec2f(uv.x, 1.0 - uv.y) * PAINT_GRID;
    let axis = min(u32(cell.x), 2u);
    let side = select(-1.0, 1.0, cell.y >= 1.0);
    let xy = (fract(cell) * 2.0 - 1.0) / PAINT_SPAN;
    let basis = select(vec3f(0), vec3f(1), vec3u(0, 1, 2) == vec3u(axis));
    let face = basis * side;
    let cube = face + basis.zxy * xy.x + basis.yzx * xy.y;
    let n = select(normalize(cube), face, SURFACE_BOX);
    let p = select(n * SPHERE_RADIUS_M, clamp(cube, vec3f(-1), vec3f(1)) * BOX_HALF_SIZE_M, SURFACE_BOX);
    let step = 2.0 * fwidth(uv) * PAINT_GRID / PAINT_SPAN;
    let dx = paint_face_derivative(basis.zxy * step.x, n, length(cube));
    let dy = paint_face_derivative(basis.yzx * step.y, n, length(cube));
    var params = default_material_params();
    params.scale = SURFACE_SCALE;
    return pack_paint_surface(MaterialInput(p, n, n, dx, dy, n), params);
}

fn paint_atlas_gradient(dp: vec3f, cube: vec3f, axis: u32, den: f32) -> vec2f {
    let dq = select((dp - cube * (sign(cube[axis]) * dp[axis])) / den, dp / BOX_HALF_SIZE_M, SURFACE_BOX);
    let g = vec2f(dq[(axis + 1u) % 3u], dq[(axis + 2u) % 3u]) * (0.5 * PAINT_SPAN);
    return g / PAINT_GRID * min(1.0, 0.015 / max(length(g), 1e-8));
}

fn read_paint_surface(n: vec3f, params: MaterialParams, uv: vec2f, dx: vec2f, dy: vec2f) -> MaterialSurface {
    let base = textureSampleGrad(paint_tex, paint_sampler, uv, dx, dy);
    let relief = textureSampleGrad(paint_normal_tex, paint_sampler, uv, dx, dy);
    let mask = textureSampleGrad(paint_mask_tex, paint_sampler, uv, dx, dy);
    let normal = normalize(n + (relief.rgb * 255.0 - 128.0) / 127.0);
    var s = material_surface(params, n, srgb_to_linear(base.rgb), base.a, normal, paint_tangent(n));
    s.ao = relief.a;
    s.specular_ao = mask.r;
    s.specular_mask = mask.g;
    return s;
}

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let n = input.normal;
    let a = abs(n);
    let axis = select(select(2u, 1u, a.y >= a.z), 0u, a.x >= max(a.y, a.z));
    let den = max(abs(input.position[axis]), 1e-8);
    let cube = select(input.position / den, input.position / BOX_HALF_SIZE_M, SURFACE_BOX);
    let xy = vec2f(cube[(axis + 1u) % 3u], cube[(axis + 2u) % 3u]);
    let cell = vec2f(f32(axis), select(0.0, 1.0, n[axis] > 0.0));
    let uv = (cell + 0.5 + xy * (0.5 * PAINT_SPAN)) / PAINT_GRID;
    let dx = paint_atlas_gradient(input.dx, cube, axis, den);
    let dy = paint_atlas_gradient(input.dy, cube, axis, den);
    return read_paint_surface(n, params, uv, dx, dy);
}
