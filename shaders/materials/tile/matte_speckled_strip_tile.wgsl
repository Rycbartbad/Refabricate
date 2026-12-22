// @static-preview
// #include "library/tile/matte_speckled_strip_tile.wgsl"
// #include "core/preview.wgsl"

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let pixel = preview_pixel(in.uv, vec3<f32>(0.45, 0.60, 0.66));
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

        let L1 = normalize(vec3<f32>(0.45, 0.60, 0.66));
        let grout_w = 1.0 - s.specular_mask;
        // 哑光陶瓷柔和漫反射 + 极弱非金属 Fresnel（无亮面高光）
        let recess_ao = s.ao;
        let NdotL1 = max(dot(N, L1), 0.0);
        let NdotL_soft = mix(NdotL1, max(NdotL1, max(dot(Ng, L1), 0.0) * 0.45), grout_w);
        let env_n = studio_env_color(N, 1.0);
        let env_bounce = mix(env_n, max(env_n, studio_env_color(Ng, 1.0) * 0.82), grout_w * 0.55);

        let L2 = normalize(vec3<f32>(-0.72, 0.36, 0.58));
        let NdotL2 = max(dot(N, L2), 0.0);
        var shaded = (s.albedo) * recess_ao * (
            vec3<f32>(1.15, 1.12, 1.06) * NdotL_soft * 0.92 * s.light_visibility +
            vec3<f32>(0.42, 0.45, 0.50) * NdotL2 * 0.55 +
            env_bounce * 0.72
        );

        // 极柔和的哑光陶瓷微弱掠射反光（填缝剂几乎无反光）
        let NdotV = max(dot(N, V), 0.001);
        let f_matte = (0.015 + 0.14 * pow(1.0 - NdotV, 5.0)) * (1.0 - s.roughness * 0.72) * s.specular_mask;
        let env_ref = studio_env_color(reflect(-V, N), s.roughness);
        shaded = shaded * (1.0 - f_matte) + env_ref * f_matte;

        shaded += s.albedo * vec3<f32>(0.14, 0.135, 0.13) * max(-Ng.y, 0.0) * 0.38;
        let rim = pow(1.0 - max(dot(Ng, V), 0.0), 3.0);
        shaded += vec3<f32>(0.05, 0.054, 0.06) * rim;
        accum += vec4<f32>(aces_tonemap(shaded), 1.0) * scene.coverage;
    }
    return preview_resolve(pixel, accum);
}
