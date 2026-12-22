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
