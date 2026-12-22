// Append to one expanded shaders/materials module. No studio uniforms required.
struct MeshVertex {
    @builtin(position) clip: vec4<f32>,
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
};

// Supply positions in meters after model scaling. Clip positions are independent of this mapping.
@vertex
fn vs_mesh(@location(0) clip: vec4<f32>, @location(1) position: vec3<f32>,
           @location(2) normal: vec3<f32>) -> MeshVertex {
    return MeshVertex(clip, position, normal);
}

@fragment
fn fs_mesh(mesh: MeshVertex) -> @location(0) vec4<f32> {
    let light = normalize(vec3<f32>(0.4, 0.6, 0.8));
    let eye = vec3<f32>(0, 0, 4);
    let input = material_input(mesh.position, mesh.normal, eye - mesh.position, light);
    var params = default_material_params();
    params.scale = 1.0;
    params.offset = vec3<f32>(0.125, 0, 0);
    params.tint = vec3<f32>(1.0, 0.95, 0.90);
    params.roughness_bias = 0.05;
    params.normal_strength = 0.8;
    let s = evaluate_material(input, params);
    let diffuse = max(dot(s.normal, light), 0.0) * s.light_visibility;
    return vec4<f32>(s.albedo * (0.18 * s.ao + diffuse), 1.0);
}
