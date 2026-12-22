// @static-preview
// #include "library/wood/lacquered_red_handrail.wgsl"
// #include "core/preview.wgsl"

// 柔和楼梯间窗光/长条柔光箱反射环境（让透漆木纹、流平波纹与浅磕坑自然显形）
fn rect_soft_light(rd: vec3<f32>, dir: vec3<f32>, up_hint: vec3<f32>, half_size: vec2<f32>, feather: f32) -> f32 {
    let fwd = normalize(dir);
    let side = normalize(cross(up_hint, fwd));
    let up = cross(fwd, side);
    let z = dot(rd, fwd);
    if (z <= 0.1) { return 0.0; }
    let proj = vec2<f32>(dot(rd, side) / z, dot(rd, up) / z);
    let d = abs(proj) - half_size;
    let box_d = max(d.x, d.y);
    return 1.0 - smoothstep(0.0, feather, box_d);
}

fn handrail_env_color(rd: vec3<f32>, rough: f32) -> vec3<f32> {
    let y = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
    let horizon = vec3<f32>(0.46, 0.455, 0.45);
    let zenith  = vec3<f32>(0.27, 0.285, 0.31);
    let ground  = vec3<f32>(0.16, 0.155, 0.15);
    var col = select(
        mix(ground, horizon, pow(y * 2.0, 1.15)),
        mix(horizon, zenith, pow(clamp(rd.y, 0.0, 1.0), 0.7)),
        rd.y >= 0.0
    );

    // 柔和连续的楼梯间天光/长条窗反射（稍宽柔和亮区，让漆面流平波浪、磕坑、微裂痕与木纤维在更宽角度内清晰显形）
    let panel_gain = 1.0 - smoothstep(0.44, 0.96, rough);
    let feather = 0.26 + rough * 0.54;

    let p1 = rect_soft_light(rd, vec3<f32>(0.46, 0.65, 0.60), vec3<f32>(0.0, 1.0, 0.0), vec2<f32>(0.46, 0.24), feather);
    let s1_dir = normalize(vec3<f32>(0.46, 0.65, 0.60));
    let lobe1 = pow(max(dot(rd, s1_dir), 0.0), max(2.8, 30.0 * pow(1.0 - rough, 2.1)));
    col += vec3<f32>(1.52, 1.54, 1.62) * (p1 * 0.48 + lobe1 * 0.86) * panel_gain;

    let p2 = rect_soft_light(rd, vec3<f32>(-0.74, 0.42, 0.50), vec3<f32>(0.0, 1.0, 0.0), vec2<f32>(0.28, 0.30), feather * 1.35);
    let s2_dir = normalize(vec3<f32>(-0.74, 0.42, 0.50));
    let lobe2 = pow(max(dot(rd, s2_dir), 0.0), max(2.0, 18.0 * pow(1.0 - rough, 1.9)));
    col += vec3<f32>(0.76, 0.82, 0.92) * (p2 * 0.48 + lobe2 * 0.62) * panel_gain;

    let s3_dir = normalize(vec3<f32>(0.02, 0.95, 0.30));
    let lobe3 = pow(max(dot(rd, s3_dir), 0.0), max(1.4, 8.5 * pow(1.0 - rough, 1.7)));
    col += vec3<f32>(0.58, 0.59, 0.63) * lobe3;

    return col;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let pixel = preview_pixel(in.uv, vec3<f32>(0.50, 0.67, 0.60));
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
        let rough = s.roughness;
        let albedo = s.albedo;
        let aniso = s.anisotropy;
        let key_dir = vec3<f32>(0.50, 0.67, 0.60);
        let fill_dir = vec3<f32>(-0.80, 0.38, 0.42);

        var shaded = eval_aniso_ggx(N, T_s, B_s, V, key_dir, vec3<f32>(2.05, 2.02, 1.98), albedo, rough, aniso);
        shaded += eval_aniso_ggx(N, T_s, B_s, V, fill_dir, vec3<f32>(0.82, 0.88, 0.96), albedo, rough, aniso * 0.85);

        let R = reflect(-V, N);
        let NdotV = clamp(dot(N, V), 0.001, 1.0);
        // 醇酸树脂清漆面反射：主宽光泽 + 细腻清漆锐利层（还原厚漆润泽感同时凸显木纹、凹凸与微裂）
        let f_coat = 0.045 + (max((1.0 - rough) * 0.92 + 0.06, 0.045) - 0.045) * pow(max(1.0 - NdotV, 0.0), 5.0);
        let coat_rough = s.clearcoat_roughness;
        let env_spec = mix(handrail_env_color(R, rough), handrail_env_color(R, coat_rough), s.clearcoat);
        let env_diff = handrail_env_color(N, 1.0);

        shaded += env_spec * f_coat * (1.0 - rough * 0.30) * 1.24;
        shaded += albedo * env_diff * 0.65 * s.ao;
        shaded += albedo * vec3<f32>(0.18, 0.165, 0.155) * max(-Ng.y, 0.0) * 0.45;

        let rim = pow(1.0 - clamp(dot(Ng, V), 0.0, 1.0), 3.0);
        shaded += vec3<f32>(0.072, 0.076, 0.085) * rim;
        accum += vec4<f32>(aces_tonemap(shaded), 1.0) * scene.coverage;
    }
    return preview_resolve(pixel, accum);
}
