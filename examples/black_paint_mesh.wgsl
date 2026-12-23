// Append to the expanded black paint material. UV origin is top left.
struct PaintVertex {
    @builtin(position) clip: vec4f,
    @location(0) position: vec3f,
    @location(1) normal: vec3f,
    @location(2) uv: vec2f,
};

@vertex
fn vs_uv(@location(1) position: vec3f, @location(2) normal: vec3f,
         @location(3) uv: vec2f) -> PaintVertex {
    return PaintVertex(vec4f(uv * vec2f(2, -2) + vec2f(-1, 1), 0, 1), position, normal, uv);
}

@fragment
fn fs_uv(v: PaintVertex) -> BakeOutput {
    let n = normalize(v.normal);
    var params = default_material_params();
    params.scale = SURFACE_SCALE;
    return pack_paint_surface(material_input(v.position, n, n, n), params);
}

@vertex
fn vs_mesh(@location(0) clip: vec4f, @location(1) position: vec3f,
           @location(2) normal: vec3f, @location(3) uv: vec2f) -> PaintVertex {
    return PaintVertex(clip, position, normal, uv);
}

@fragment
fn fs_mesh(v: PaintVertex) -> @location(0) vec4f {
    let s = read_paint_surface(normalize(v.normal), default_material_params(), v.uv, dpdx(v.uv), dpdy(v.uv));
    let light = normalize(vec3f(0.4, 0.6, 0.8));
    return vec4f(s.albedo * (0.18 * s.ao + max(dot(s.normal, light), 0.0)), 1.0);
}
