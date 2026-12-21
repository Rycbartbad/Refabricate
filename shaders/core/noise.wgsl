// core/noise.wgsl — 通用 2D/3D 哈希、连续噪声、周期无缝噪声与色彩转换

fn dh_hash21(p: vec2<f32>) -> f32 {
    var p3 = fract(p.xyx * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

fn dh_hash22(p: vec2<f32>) -> vec2<f32> {
    var p3 = fract(p.xyx * vec3<f32>(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

fn dh_hash31(p: vec3<f32>) -> f32 {
    var p3 = fract(p * 0.1031);
    p3 += dot(p3, p3.zyx + 31.32);
    return fract((p3.x + p3.y) * p3.z);
}

fn dh_hash33(p: vec3<f32>) -> vec3<f32> {
    var p3 = fract(p * vec3<f32>(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yxx) * p3.zyx);
}

fn srgb_to_linear(c: vec3<f32>) -> vec3<f32> {
    return pow(c, vec3<f32>(2.2));
}

fn wrap_cell(cell: vec2<f32>, period: f32) -> vec2<f32> {
    return cell - period * floor(cell / period);
}

fn value_noise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);
    let a = dh_hash21(i);
    let b = dh_hash21(i + vec2<f32>(1.0, 0.0));
    let c = dh_hash21(i + vec2<f32>(0.0, 1.0));
    let d = dh_hash21(i + vec2<f32>(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fn fbm(p: vec2<f32>) -> f32 {
    var sum = 0.0;
    var amp = 0.5;
    var pos = p;
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * value_noise(pos);
        pos = pos * 2.03 + vec2<f32>(17.1, 31.7);
        amp *= 0.5;
    }
    return sum;
}

fn tile_noise(uv: vec2<f32>, period: f32) -> f32 {
    let p = uv * period;
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);

    let i00 = wrap_cell(i, period);
    let i10 = wrap_cell(i + vec2<f32>(1.0, 0.0), period);
    let i01 = wrap_cell(i + vec2<f32>(0.0, 1.0), period);
    let i11 = wrap_cell(i + vec2<f32>(1.0, 1.0), period);

    let a = dh_hash21(i00);
    let b = dh_hash21(i10);
    let c = dh_hash21(i01);
    let d = dh_hash21(i11);
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fn tile_fbm(uv: vec2<f32>, base_period: f32) -> f32 {
    var sum = 0.0;
    var amp = 0.5;
    var period = base_period;
    var off = vec2<f32>(0.0);
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * tile_noise(uv + off, period);
        period *= 2.0;
        off += vec2<f32>(0.37, 0.61);
        amp *= 0.5;
    }
    return sum;
}

fn noise3(p: vec3<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);

    let n000 = dh_hash31(i + vec3<f32>(0.0, 0.0, 0.0));
    let n100 = dh_hash31(i + vec3<f32>(1.0, 0.0, 0.0));
    let n010 = dh_hash31(i + vec3<f32>(0.0, 1.0, 0.0));
    let n110 = dh_hash31(i + vec3<f32>(1.0, 1.0, 0.0));
    let n001 = dh_hash31(i + vec3<f32>(0.0, 0.0, 1.0));
    let n101 = dh_hash31(i + vec3<f32>(1.0, 0.0, 1.0));
    let n011 = dh_hash31(i + vec3<f32>(0.0, 1.0, 1.0));
    let n111 = dh_hash31(i + vec3<f32>(1.0, 1.0, 1.0));

    let nx00 = mix(n000, n100, w.x);
    let nx10 = mix(n010, n110, w.x);
    let nx01 = mix(n001, n101, w.x);
    let nx11 = mix(n011, n111, w.x);
    let nxy0 = mix(nx00, nx10, w.y);
    let nxy1 = mix(nx01, nx11, w.y);
    return mix(nxy0, nxy1, w.z);
}

fn fbm3(p: vec3<f32>) -> f32 {
    var sum = 0.0;
    var amp = 0.5;
    var pos = p;
    for (var i: i32 = 0; i < 4; i++) {
        sum += amp * noise3(pos);
        pos = pos * 2.03 + vec3<f32>(17.1, 31.7, 9.3);
        amp *= 0.5;
    }
    return sum;
}
