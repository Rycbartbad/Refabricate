// @static-preview
// #include "library/terrazzo/white_color.wgsl"
// #include "core/terrazzo_preview.wgsl"

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let pixel = preview_pixel(in.uv, vec3<f32>(0.62, 0.72, 0.60));
    var accum = vec4<f32>(0.0);
    for (var i = 0u; i < pixel.face_count; i++) {
        let sample = preview_face(pixel, i);
        let scene = sample.hit;
        if (scene.coverage <= 0.0) { continue; }
        let s = evaluate_material(sample.surface_input, pixel.params);
        accum += vec4<f32>(aces_tonemap(shade_terrazzo(scene, s)), 1.0) * scene.coverage;
    }
    return preview_resolve(pixel, accum);
}
