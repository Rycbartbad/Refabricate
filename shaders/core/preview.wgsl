// #include "core/material.wgsl"
// #include "core/studio.wgsl"
// #include "core/pbr.wgsl"

struct Uniforms {
    resolution: vec2<f32>,
    time: f32,
    delta_time: f32,
    mouse: vec4<f32>,
    frame: u32,
    zoom: f32,
    geometry: u32,
    material_scale: f32,
    quat: vec4<f32>,
};
@group(0) @binding(0) var<uniform> u: Uniforms;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VertexOutput {
    var pos = array<vec2<f32>, 3>(vec2<f32>(-1, -1), vec2<f32>(3, -1), vec2<f32>(-1, 3));
    let p = pos[vid];
    return VertexOutput(vec4<f32>(p, 0, 1), p * 0.5 + 0.5);
}

struct PreviewSample {
    hit: StudioHit,
    surface_input: MaterialInput,
};

struct PreviewPixel {
    sphere: PreviewSample,
    params: MaterialParams,
    origin: vec3<f32>,
    view_dx: vec3<f32>,
    view_dy: vec3<f32>,
    face_count: u32,
};

fn preview_pixel(uv: vec2<f32>, key: vec3<f32>) -> PreviewPixel {
    let hit = studio_sphere(uv, u.resolution, u.zoom);
    let n = normalize(quat_rotate(u.quat, hit.normal));
    let v = quat_rotate(u.quat, hit.view);
    var params = default_material_params();
    // Older gallery hosts leave the two padding slots zeroed.
    if (u.material_scale > 0.0) { params.scale = u.material_scale; }
    let input = material_input(n, n, v, quat_rotate(u.quat, key));
    return PreviewPixel(PreviewSample(hit, input), params, quat_rotate(u.quat, studio_origin(u.zoom)),
        dpdx(input.view), dpdy(input.view), select(1u, 3u, u.geometry == 1u));
}

fn preview_face(pixel: PreviewPixel, i: u32) -> PreviewSample {
    var sample = pixel.sphere;
    if (u.geometry != 1u) { return sample; }

    // Each axis has at most one front face. Adjacent faces share edge pixels.
    let extent = vec3<f32>(0.78, 0.72, 0.54);
    let ro = pixel.origin;
    let v = sample.surface_input.view;
    let side = sign(ro[i]);
    let gap = abs(ro[i]) - extent[i];
    let den = side * v[i];
    sample.hit.coverage = 0.0;
    if (gap <= 0.0 || den <= 1e-7) { return sample; }

    // Test projected edges before perspective division so both faces get the same filter width.
    let q = ro * den - v * gap;
    let edge = ro - sign(q) * extent;
    let dx = pixel.view_dx;
    let dy = pixel.view_dy;
    let width = abs(edge * (side * dx[i]) - dx * gap) + abs(edge * (side * dy[i]) - dy * gap);
    let margin = extent * den - abs(q);
    let w = saturate(vec3<f32>(0.5) + margin / max(width, vec3<f32>(1e-8)));
    sample.hit.coverage = w[(i + 1u) % 3u] * w[(i + 2u) % 3u];

    var n = vec3<f32>(0.0);
    n[i] = side;
    sample.hit.normal = quat_rotate(vec4<f32>(-u.quat.xyz, u.quat.w), n);
    sample.surface_input.normal = n;
    sample.surface_input.position = clamp(q / den, -extent, extent);
    let t = gap / den;
    sample.surface_input.dx = t * (v * (dx[i] / v[i]) - dx);
    sample.surface_input.dy = t * (v * (dy[i] / v[i]) - dy);
    return sample;
}

fn preview_resolve(pixel: PreviewPixel, accum: vec4<f32>) -> vec4<f32> {
    let bg = aces_tonemap(pixel.sphere.hit.background);
    let rgb = accum.rgb + bg * max(1.0 - accum.a, 0.0);
    return vec4<f32>(rgb / max(1.0, accum.a), 1.0);
}
