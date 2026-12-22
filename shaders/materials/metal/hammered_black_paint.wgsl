// @static-preview
// #include "library/metal/hammered_black_paint.wgsl"
// #include "core/preview.wgsl"

// 柔和楼梯间漫射自然光环境（宽广柔和的中性略冷白墙/天窗散射光，贴合支架实拍的中性偏黑深灰观感）
fn antirust_paint_env_color(rd: vec3<f32>, rough: f32) -> vec3<f32> {
    let y = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
    let horizon = vec3<f32>(0.33, 0.332, 0.338);
    let zenith  = vec3<f32>(0.25, 0.256, 0.268);
    let ground  = vec3<f32>(0.155, 0.154, 0.151);
    var col = select(
        mix(ground, horizon, pow(max(y * 2.0, 0.0), 1.12)),
        mix(horizon, zenith, pow(clamp(rd.y, 0.0, 1.0), 0.72)),
        rd.y >= 0.0
    );

    let lobe_damp = 1.0 - smoothstep(0.68, 1.0, rough) * 0.40;

    // 宽广柔和楼梯间天光方向（塑造深炭灰防锈漆立体坨块、小圆粒与气泡明暗，无金属湿亮反光）
    let s1_dir = normalize(vec3<f32>(0.48, 0.60, 0.64));
    let p1 = max(1.6, 6.4 * pow(max(1.0 - rough, 0.0), 1.55));
    col += vec3<f32>(1.04, 1.05, 1.08) * pow(max(dot(rd, s1_dir), 0.0), p1) * lobe_damp;

    // 柔和左侧漫反射墙面补光
    let s2_dir = normalize(vec3<f32>(-0.78, 0.44, 0.44));
    let p2 = max(1.4, 4.6 * pow(max(1.0 - rough, 0.0), 1.45));
    col += vec3<f32>(0.44, 0.45, 0.48) * pow(max(dot(rd, s2_dir), 0.0), p2) * lobe_damp;

    // 顶部柔和白墙天光（呼应实拍上方掠射端温和发灰的漫反光）
    let s3_dir = normalize(vec3<f32>(0.0, 0.95, 0.31));
    let p3 = max(1.3, 3.8 * pow(max(1.0 - rough, 0.0), 1.40));
    col += vec3<f32>(0.50, 0.51, 0.54) * pow(max(dot(rd, s3_dir), 0.0), p3);

    return col;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let pixel = preview_pixel(in.uv, vec3<f32>(0.48, 0.60, 0.64));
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
        let key_dir  = vec3<f32>(0.48, 0.60, 0.64);
        let fill_dir = vec3<f32>(-0.78, 0.44, 0.44);

        let spec_ao = s.specular_ao;
        let diff_ao = s.ao;

        // 1) 纯电介质干哑直接光（复用 core/pbr.wgsl eval_aniso_ggx，aniso = 0，无金属或湿亮高光）
        let key_lit  = eval_aniso_ggx(N, T_s, B_s, V, key_dir,  vec3<f32>(1.84, 1.85, 1.88), albedo, rough, 0.0);
        let fill_lit = eval_aniso_ggx(N, T_s, B_s, V, fill_dir, vec3<f32>(0.54, 0.55, 0.58), albedo, rough, 0.0);
        var shaded = (key_lit + fill_lit) * mix(diff_ao, spec_ao, 0.46);

        // 2) 深炭灰哑漆漫反射主导 + 极克制低 F0 粗糙电介质掠射（绝不发金属银光）
        let R = reflect(-V, N);
        let NdotV = clamp(dot(N, V), 0.001, 1.0);
        let f0_paint = 0.028;
        let f_max = max(f0_paint, pow(max(1.0 - rough, 0.0), 1.50) * 0.42 + 0.09);
        let f_env = f0_paint + (f_max - f0_paint) * pow(max(1.0 - NdotV, 0.0), 4.4);

        let env_spec = antirust_paint_env_color(R, rough);
        let env_diff = antirust_paint_env_color(N, 1.0);

        shaded += albedo * env_diff * 0.90 * diff_ao;
        shaded += env_spec * f_env * spec_ao * s.specular_mask;
        // 底部柔和地面漫反射反弹
        shaded += albedo * vec3<f32>(0.22, 0.22, 0.215) * max(-Ng.y, 0.0) * 0.48;

        // 柔和中性灰轮廓环境散射
        let rim_glow = pow(max(1.0 - clamp(dot(Ng, V), 0.0, 1.0), 0.0), 3.3);
        shaded += vec3<f32>(0.032, 0.033, 0.036) * rim_glow * spec_ao;
        accum += vec4<f32>(aces_tonemap(shaded), 1.0) * scene.coverage;
    }
    return preview_resolve(pixel, accum);
}
