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
