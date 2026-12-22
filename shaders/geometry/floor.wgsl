fn floor_distance(ro: vec3<f32>, rd: vec3<f32>) -> f32 {
    if (rd.y >= -0.0005) { return 0.0; }
    let t = -ro.y / rd.y;
    return select(0.0, t, t > 0.0 && t < 40.0);
}
