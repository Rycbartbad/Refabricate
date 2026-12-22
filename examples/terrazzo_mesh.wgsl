// Append to one expanded terrazzo preset. UV origin is top left.
struct StoneVertex {
    @builtin(position) clip: vec4f,
    @location(0) position: vec3f,
    @location(1) normal: vec3f,
    @location(2) uv: vec2f,
};

// Rasterize the same triangles in a non-overlapping UV atlas, without culling.
@vertex
fn vs_uv(@location(1) position: vec3f, @location(2) normal: vec3f,
         @location(3) uv: vec2f) -> StoneVertex {
    let clip = vec4f(uv * vec2f(2, -2) + vec2f(-1, 1), 0, 1);
    return StoneVertex(clip, position, normal, uv);
}

@fragment
fn fs_uv(v: StoneVertex) -> BakeOutput {
    let n = normalize(v.normal);
    let input = material_input(v.position, n, n, n);
    return bake_stone(input, SURFACE_SCALE, vec3f(0), terrazzo_config());
}

@vertex
fn vs_mesh(@location(0) clip: vec4f, @location(1) position: vec3f,
           @location(2) normal: vec3f, @location(3) uv: vec2f) -> StoneVertex {
    return StoneVertex(clip, position, normal, uv);
}

@fragment
fn fs_mesh(v: StoneVertex) -> @location(0) vec4f {
    let s = read_stone(normalize(v.normal), default_material_params(), v.uv, dpdx(v.uv), dpdy(v.uv));
    let light = normalize(vec3f(0.4, 0.6, 0.8));
    return vec4f(s.albedo * (0.18 + max(dot(s.normal, light), 0.0)), 1.0);
}
