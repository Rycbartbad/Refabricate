// #include "core/material.wgsl"
// #include "core/noise.wgsl"

@group(0) @binding(1) var tile_tex: texture_2d<f32>;
@group(0) @binding(2) var tile_sampler: sampler;
@group(0) @binding(3) var tile_normal_tex: texture_2d<f32>;
@group(0) @binding(4) var tile_aniso_tex: texture_2d<f32>;

// #include "core/bake.wgsl"

struct TileJoint {
    grout_mask: f32,
    bevel_slope: vec2<f32>,
    bevel_ao: f32,
    tile_id: vec2<f32>,
    grout_u_x: f32,
    grout_u_y: f32,
    d_x: f32,
    d_y: f32,
    edge_smudge: f32,
};

// Round to whole cells per repeat so the mortar wraps across texture edges.
fn mortar_noise(uv: vec2f, frequency: f32, seed: vec2f) -> f32 {
    let cells = max(1.0, round(frequency));
    return tile_noise(uv + seed / cells, cells) - 0.5;
}

fn mortar_pair(uv: vec2f, freq: f32, seed: vec4f) -> vec2f {
    return vec2f(mortar_noise(uv, freq, seed.xy), mortar_noise(uv, freq, seed.zw));
}

struct TileConfig {
    repeat_m: f32,
    half_width: f32,
    normal_scale: f32,
    glazed: bool,
};

fn bake_tile(cfg: TileConfig, uv: vec2f, tj: TileJoint, color: vec3f, rough: f32, slope: vec2f, height: f32) -> BakeOutput {
    var grout = vec2f(0.0);
    var lip = vec2f(0.0);
    var brightness = 1.0;
    if (tj.grout_mask > 0.0) {
        let m = cfg.repeat_m;
        let asym = mortar_noise(uv, m * select(42.0, 48.0, cfg.glazed), vec2f(2.3, 8.7));
        let prof = mortar_noise(uv, m * select(120.0, 135.0, cfg.glazed), vec2f(5.2, 11.8));
        let depth = 0.5 + mortar_noise(uv, m * select(68.0, 76.0, cfg.glazed), vec2f(13.5, 1.9));
        let offset = vec2f(asym, prof) * select(0.38, 0.42, cfg.glazed) + vec2f(prof, asym) * 0.16;
        let u = clamp(vec2f(tj.grout_u_x, tj.grout_u_y) + offset, vec2f(-1), vec2f(1));

        // Taper each wall through the crossing independently of the tile edge mask.
        let d = vec2f(tj.d_x, tj.d_y) / cfg.half_width;
        let relief = smoothstep(vec2f(0.55), vec2f(1.75), d.yx)
                   * (1.0 - smoothstep(vec2f(0.60), vec2f(1.35), d));
        let edge = smoothstep(vec2f(select(0.74, 0.72, cfg.glazed)), vec2f(1), abs(u));
        let wall = -sin(u * 2.55) * (1.0 - edge * select(0.48, 0.55, cfg.glazed)) * relief;
        lip = sign(u) * smoothstep(vec2f(0), vec2f(0.78), abs(u)) * relief * (0.72 + 0.50 * depth);

        let coarse = mortar_pair(uv, m * select(145.0, 185.0, cfg.glazed), vec4f(4.7, 9.2, 15.1, 3.6));
        let mid = mortar_pair(uv, m * select(280.0, 310.0, cfg.glazed), vec4f(7.3, 14.2, 21.4, 6.1));
        let sand = mortar_pair(uv, m * select(520.0, 620.0, cfg.glazed), vec4f(3.1, 7.4, 19.2, 5.1));
        let fine = mortar_pair(uv, m * select(1050.0, 1300.0, cfg.glazed), vec4f(11.3, 2.7, 6.8, 17.9));
        if (cfg.glazed) {
            grout = wall * (0.42 + 0.28 * depth) + coarse * 0.40 + mid * 0.28 + sand * 0.42 + fine * 0.28;
            brightness += 0.045 * coarse.x + 0.08 * sand.x + 0.055 * fine.x;
        } else {
            // Sharpen the finest slopes only, not the mortar color.
            let grain = fine * (1.5 - 2.0 * fine * fine);
            grout = wall * (0.22 + 0.14 * depth) + coarse * 0.48 + mid * 0.36 + sand * 0.46 + grain * 0.30;
            brightness += 0.08 * coarse.x + 0.11 * sand.x + 0.07 * fine.x;
        }
    }

    // Premultiply before mip generation. Separate slopes preserve glaze precision.
    // Encode signed values around byte 128 for an exactly flat neutral texel.
    let packed = vec4f(grout, lip) * (tj.grout_mask * 100.0 / 255.0) + 128.0 / 255.0;
    var out: BakeOutput;
    out.albedo_rough = vec4f(color * mix(1.0, brightness, tj.grout_mask), rough);
    out.normal_height = vec4f(slope * cfg.normal_scale * 0.5 + 0.5, packed.z, height);
    out.aniso_data = vec4f(packed.xyw, 1.0 - tj.grout_mask);
    return out;
}

struct TileSample {
    base: vec4f,
    slope: vec2f,
    lip: vec2f,
    mask: f32,
};

fn sample_tile(cfg: TileConfig, p: vec2f, dx: vec2f, dy: vec2f) -> TileSample {
    let base = textureSampleGrad(tile_tex, tile_sampler, p, dx, dy);
    let nh = textureSampleGrad(tile_normal_tex, tile_sampler, p, dx, dy);
    let aux = textureSampleGrad(tile_aniso_tex, tile_sampler, p, dx, dy);
    let grout = (vec4f(aux.xy, nh.z, aux.z) * 255.0 - 128.0) / 100.0;
    let slope = (nh.xy * 2.0 - 1.0) / cfg.normal_scale + grout.xy;
    return TileSample(base, slope, grout.zw, aux.a);
}

fn evaluate_tile(cfg: TileConfig, input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    let uv = material_coords(input, params, cfg.repeat_m);
    let dx = uv.dx * select(0.8, 1.0, cfg.glazed);
    let dy = uv.dy * select(0.8, 1.0, cfg.glazed);
    let n = input.normal;
    let w_raw = pow(abs(n), vec3f(select(28.0, 10.0, cfg.glazed)));
    let w_norm = w_raw / (w_raw.x + w_raw.y + w_raw.z);
    let w_cut = w_norm * smoothstep(vec3f(0.0001), vec3f(0.001), w_norm);
    let weights = w_cut / (w_cut.x + w_cut.y + w_cut.z);

    var base = vec4f(0.0);
    var mask = 0.0;
    var sx = vec2f(0.0);
    var sy = vec2f(0.0);
    var sz = vec2f(0.0);
    var lx = vec2f(0.0);
    var ly = vec2f(0.0);
    var lz = vec2f(0.0);

    if (weights.x > 0.0) {
        let x = sample_tile(cfg, uv.p.zy, dx.zy, dy.zy);
        base += x.base * weights.x;
        mask += x.mask * weights.x;
        sx = x.slope;
        lx = x.lip;
    }
    if (weights.y > 0.0) {
        let y = sample_tile(cfg, uv.p.xz, dx.xz, dy.xz);
        base += y.base * weights.y;
        mask += y.mask * weights.y;
        sy = y.slope;
        ly = y.lip;
    }
    if (weights.z > 0.0) {
        let z = sample_tile(cfg, uv.p.xy, dx.xy, dy.xy);
        base += z.base * weights.z;
        mask += z.mask * weights.z;
        sz = z.slope;
        lz = z.lip;
    }

    let slope = plane_vector(sx, sy, sz, weights);
    let normal = normalize(n + slope - n * dot(n, slope));
    let tangent = surface_tangent(n, vec3f(1, 0, 0));
    var surface = material_surface(params, n, base.rgb, base.a, normal, tangent);
    surface.ao = mix(select(0.93, 0.89, cfg.glazed), 1.0, mask);
    surface.specular_mask = mask;

    // Only the incident direction and visibility fade depend on the current frame.
    let lip = plane_vector(lx, ly, lz, weights);
    let light = input.light - n * dot(n, input.light);
    let view_aa = smoothstep(0.10, 0.28, dot(n, input.view));
    let limit = select(0.005, 0.004, cfg.glazed);
    let fade = view_aa * (1.0 - smoothstep(limit, limit * 3.0, uv.footprint));
    surface.light_visibility = 1.0 - select(0.12, 0.24, cfg.glazed) * saturate(dot(lip, light)) * fade;
    return surface;
}
