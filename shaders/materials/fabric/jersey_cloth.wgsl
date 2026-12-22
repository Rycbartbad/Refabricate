// @static-preview
// #include "library/fabric/jersey_cloth.wgsl"
// #include "core/preview.wgsl"

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let pixel = preview_pixel(in.uv, vec3<f32>(0.62, 0.72, 0.60));
    var accum = vec4<f32>(0.0);
    for (var i = 0u; i < pixel.face_count; i++) {
        let sample = preview_face(pixel, i);
        let scene = sample.hit;
        if (scene.coverage <= 0.0) { continue; }
        let s = evaluate_material(sample.surface_input, pixel.params);
        let Ng = scene.normal;
        let V = scene.view;
        let q_inv = vec4<f32>(-u.quat.xyz, u.quat.w);
        let N = normalize(quat_rotate(q_inv, s.normal));
        let T_s = normalize(quat_rotate(q_inv, s.tangent));
        let B_s = cross(N, T_s);
        let key_dir = vec3<f32>(0.62, 0.72, 0.60);
        let fill_dir = vec3<f32>(-0.85, 0.35, 0.30);
        var shaded = eval_aniso_ggx(N, T_s, B_s, V, key_dir, vec3<f32>(2.45, 2.30, 2.08), s.albedo, s.roughness, s.anisotropy);
        shaded += eval_aniso_ggx(N, T_s, B_s, V, fill_dir, vec3<f32>(0.75, 0.88, 1.05), s.albedo, s.roughness, s.anisotropy * 0.8);

        // 织物微纤维 Sheen 掠射绒光
        let NdotV = max(dot(N, V), 0.001);
        let LdotN_k = max(dot(Ng, normalize(key_dir)), 0.0);
        let sheen = pow(1.0 - NdotV, 3.0) * s.sheen * (0.35 + 0.65 * LdotN_k);
        shaded += vec3<f32>(0.22, 0.215, 0.205) * sheen * s.ao;

        let R = reflect(-V, N);
        let f_ibl = 0.04 + (max((1.0 - s.roughness) * 0.68 + 0.12, 0.04) - 0.04) * pow(1.0 - NdotV, 5.0);
        shaded += studio_env_color(R, s.roughness) * f_ibl * (1.0 - s.roughness * 0.58) * 0.85 * s.ao;
        shaded += s.albedo * studio_env_color(N, 1.0) * 0.55 * s.ao;
        shaded += s.albedo * vec3<f32>(0.16, 0.15, 0.14) * max(-Ng.y, 0.0) * 0.45;

        let rim = pow(1.0 - max(dot(Ng, V), 0.0), 3.0);
        shaded += vec3<f32>(0.08, 0.085, 0.095) * rim;
        accum += vec4<f32>(aces_tonemap(shaded), 1.0) * scene.coverage;
    }
    return preview_resolve(pixel, accum);
}
