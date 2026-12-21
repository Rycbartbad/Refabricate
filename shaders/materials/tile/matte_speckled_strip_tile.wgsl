// =========================================================================
// shaders/materials/tile/matte_speckled_strip_tile.wgsl
// 哑光灰色通体麻点条形砖（外墙/楼梯间墙裙通体条砖）
//
// 物理制作过程：
//   1. 干压/挤出细长条形通体坯体（~1:4 比例），直角微倒边，无亮面釉层
//   2. 坯料混入天然黑色/深灰铁矿砂粒，烧结后呈双尺度不规则麻点与轻微晕边
//   3. 表面具干爽哑光的细陶微粒肌理与轻微窑变批次色差
//   4. 宽而粗的深凹灰水泥砂浆勾缝（含粗砂粒、抹缝起伏、砖边残余薄灰）
//   5. 随球体旋转的切线基 (Tu, Tv) 与解析频率过滤，保证动态凹槽阴影与零摩尔纹
// =========================================================================

// #include "core/noise.wgsl"
// #include "core/pbr.wgsl"

struct Uniforms {
    resolution: vec2<f32>,
    time: f32,
    delta_time: f32,
    mouse: vec4<f32>,
    frame: u32,
    zoom: f32,
    quat: vec4<f32>,
};

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var tile_tex: texture_2d<f32>;
@group(0) @binding(2) var tile_sampler: sampler;
@group(0) @binding(3) var tile_normal_tex: texture_2d<f32>;
@group(0) @binding(4) var tile_aniso_tex: texture_2d<f32>;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vertex_index: u32) -> VertexOutput {
    var pos = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0)
    );
    var out: VertexOutput;
    out.position = vec4<f32>(pos[vertex_index], 0.0, 1.0);
    out.uv = pos[vertex_index] * 0.5 + 0.5;
    return out;
}

// ==========================================
// 1. 周期无缝噪声与烧结铁矿麻点（Bake 阶段）
// ==========================================

// 周期性不规则烧结铁矿麻点（双尺度：密微点 + 疏粗斑，带轻微烧结晕边）
fn eval_speck_layer(uv: vec2<f32>, cells: f32, prob: f32, r_min: f32, r_max: f32, seed: vec2<f32>) -> vec2<f32> {
    let p = uv * cells;
    let i = floor(p);
    let f = fract(p);

    let i_wrap = i - cells * floor(i / cells);
    let rnd_p = dh_hash21(i_wrap + seed);
    if (rnd_p < 1.0 - prob) {
        return vec2<f32>(0.0, 0.0);
    }

    let j = dh_hash22(i_wrap + seed + vec2<f32>(13.7, 41.3));
    let center = 0.22 + j * 0.56;
    let dv = f - center;
    // 轻微拉伸与角度随机，避免完美圆点
    let ang = dh_hash21(i_wrap + seed + vec2<f32>(5.9, 27.1)) * 6.28318;
    let ca = cos(ang);
    let sa = sin(ang);
    let rot_d = vec2<f32>(dv.x * ca - dv.y * sa, (dv.x * sa + dv.y * ca) * (0.72 + j.x * 0.55));
    let dist = length(rot_d);

    let radius = mix(r_min, r_max, dh_hash21(i_wrap + seed + vec2<f32>(71.2, 3.8)));
    let core = 1.0 - smoothstep(radius * 0.48, radius, dist);
    let halo = (1.0 - smoothstep(radius * 0.7, radius * 2.1, dist)) * 0.28;
    let shade = 0.55 + 0.45 * dh_hash21(i_wrap + seed + vec2<f32>(19.4, 63.1));
    return vec2<f32>(core * shade, halo * shade);
}

struct BakeOutput {
    @location(0) albedo_rough: vec4<f32>,
    @location(1) normal_height: vec4<f32>,
    @location(2) aniso_data: vec4<f32>,
};

const TILE_COLS: f32 = 2.0;          // 无缝平铺横向砖数
const TILE_ROWS: f32 = 8.0;          // 无缝平铺纵向砖数（1:4 比例条形砖）
const GROUT_HALF_W: f32 = 0.0145;    // 较宽但不过分厚重的灰水泥勾缝半宽
const BEVEL_W: f32 = 0.0080;         // 干压通体砖利落微倒边宽度

struct TileJoint {
    grout_mask: f32,
    bevel_slope: vec2<f32>,
    bevel_ao: f32,
    tile_id: vec2<f32>,
    grout_u_x: f32,
    grout_u_y: f32,
    in_gx: f32,
    in_gy: f32,
    d_x: f32,
    d_y: f32,
    edge_smudge: f32,
};

fn eval_tile_joint(uv: vec2<f32>) -> TileJoint {
    let g = uv * vec2<f32>(TILE_COLS, TILE_ROWS);
    let id_x = floor(g.x) - TILE_COLS * floor(floor(g.x) / TILE_COLS);
    let id_y = floor(g.y) - TILE_ROWS * floor(floor(g.y) / TILE_ROWS);
    let f = fract(g);

    // 换算到等距物理比例（X:Y = 4:1，保证横竖灰缝等宽）
    let d_x_raw = min(f.x, 1.0 - f.x);
    let d_y_raw = min(f.y, 1.0 - f.y) * (TILE_COLS / TILE_ROWS);

    // 水泥粗勾缝轻微不规则锯齿边缘
    let j_x = (tile_noise(uv + vec2<f32>(0.13, 0.37), 84.0) - 0.5) * 0.0022
            + (tile_noise(uv + vec2<f32>(0.61, 0.19), 220.0) - 0.5) * 0.0014;
    let j_y = (tile_noise(uv + vec2<f32>(0.47, 0.11), 84.0) - 0.5) * 0.0022
            + (tile_noise(uv + vec2<f32>(0.23, 0.83), 220.0) - 0.5) * 0.0014;
    let d_x = max(d_x_raw + j_x, 0.0);
    let d_y = max(d_y_raw + j_y, 0.0);
    let d_min = min(d_x, d_y);

    let in_gx = 1.0 - smoothstep(GROUT_HALF_W - 0.0018, GROUT_HALF_W + 0.0018, d_x);
    let in_gy = 1.0 - smoothstep(GROUT_HALF_W - 0.0018, GROUT_HALF_W + 0.0018, d_y);
    let grout_mask = max(in_gx, in_gy);

    // 通体砖直角微倒边
    let bx_t = clamp((d_x - GROUT_HALF_W) / BEVEL_W, 0.0, 1.0);
    let by_t = clamp((d_y - GROUT_HALF_W) / BEVEL_W, 0.0, 1.0);
    let bx_amt = (1.0 - smoothstep(0.0, 1.0, bx_t)) * (1.0 - grout_mask);
    let by_amt = (1.0 - smoothstep(0.0, 1.0, by_t)) * (1.0 - grout_mask);
    let sx = select(1.0, -1.0, f.x < 0.5) * bx_amt * 0.22;
    let sy = select(1.0, -1.0, f.y < 0.5) * by_amt * 0.22;

    let bevel_t = clamp((d_min - GROUT_HALF_W) / BEVEL_W, 0.0, 1.0);
    let bevel_ao = mix(0.91, 1.0, smoothstep(0.0, 0.90, bevel_t));

    // 砖缝横截面位置 (-1 = 左/上砖唇, 0 = 缝中心, +1 = 右/下砖唇)
    let grout_u_x = clamp(select(
        -((1.0 - f.x) / GROUT_HALF_W),
        f.x / GROUT_HALF_W,
        f.x < 0.5
    ), -1.0, 1.0);
    let grout_u_y = clamp(select(
        -((1.0 - f.y) * (TILE_COLS / TILE_ROWS) / GROUT_HALF_W),
        f.y * (TILE_COLS / TILE_ROWS) / GROUT_HALF_W,
        f.y < 0.5
    ), -1.0, 1.0);

    // 勾缝抹灰后残留在砖边的轻微水泥浮灰
    let smudge_n = tile_fbm(uv + vec2<f32>(0.27, 0.71), 40.0);
    let edge_smudge = (1.0 - smoothstep(0.0, 1.8, (d_min - GROUT_HALF_W) / 0.012)) * (1.0 - grout_mask) * smoothstep(0.32, 0.72, smudge_n);
    return TileJoint(grout_mask, vec2<f32>(sx, sy), bevel_ao, vec2<f32>(id_x, id_y), grout_u_x, grout_u_y, in_gx, in_gy, d_x, d_y, edge_smudge);
}

fn body_height(uv: vec2<f32>) -> f32 {
    let macro_warp = (tile_fbm(uv + vec2<f32>(0.17, 0.43), 4.0) - 0.5) * 0.04;
    let fine_clay = (tile_noise(uv + vec2<f32>(0.31, 0.67), 180.0) - 0.5) * 0.025
                  + (tile_noise(uv + vec2<f32>(0.73, 0.19), 420.0) - 0.5) * 0.018;
    return 0.5 + macro_warp + fine_clay;
}

const NORMAL_PACK_SCALE: f32 = 4.0;

@fragment
fn fs_bake(in: VertexOutput) -> BakeOutput {
    let uv = in.uv;
    let h = body_height(uv);
    let tj = eval_tile_joint(uv);

    // 单砖轻微窑变倾角（压制/贴装误差）
    let tilt_rnd = dh_hash22(tj.tile_id + vec2<f32>(11.7, 29.3)) - 0.5;
    let tile_tilt = tilt_rnd * 0.014 * (1.0 - tj.grout_mask);

    let eps = 0.0009;
    let hx = body_height(uv + vec2<f32>(eps, 0.0)) - body_height(uv - vec2<f32>(eps, 0.0));
    let hy = body_height(uv + vec2<f32>(0.0, eps)) - body_height(uv - vec2<f32>(0.0, eps));
    let normal_scale = 0.0042;
    var nx = clamp(-hx / (2.0 * eps) * normal_scale, -0.45, 0.45);
    var ny = clamp(-hy / (2.0 * eps) * normal_scale, -0.45, 0.45);

    nx = (nx * (1.0 - tj.grout_mask) + tile_tilt.x + tj.bevel_slope.x) * (1.0 - tj.grout_mask);
    ny = (ny * (1.0 - tj.grout_mask) + tile_tilt.y + tj.bevel_slope.y) * (1.0 - tj.grout_mask);

    // 坯体中性浅灰 + 单砖极轻微批次色差 + 干压粉质肌理
    let cloud_n = tile_fbm(uv + vec2<f32>(0.29, 0.61), 6.0) - 0.5;
    let sand_n = tile_noise(uv + vec2<f32>(0.51, 0.17), 260.0) - 0.5;
    let batch_lum = 0.955 + dh_hash21(tj.tile_id + vec2<f32>(5.1, 17.9)) * 0.085;
    let batch_warm = (dh_hash21(tj.tile_id + vec2<f32>(23.4, 7.2)) - 0.5) * 0.025;
    let batch_tint = vec3<f32>(1.0 + batch_warm, 1.0, 1.0 - batch_warm) * batch_lum;
    var tile_col = srgb_to_linear(vec3<f32>(0.41, 0.40, 0.38)) * batch_tint * (1.0 + cloud_n * 0.06 + sand_n * 0.045);

    // 混料烧结黑色/深灰铁矿麻点（密细点 + 疏粗斑 + 极细白石英点）
    let sp_sml = eval_speck_layer(uv, 72.0, 0.34, 0.055, 0.13, vec2<f32>(3.1, 11.7));
    let sp_mid = eval_speck_layer(uv, 38.0, 0.24, 0.042, 0.105, vec2<f32>(17.3, 5.9));
    let sp_big = eval_speck_layer(uv, 20.0, 0.16, 0.036, 0.088, vec2<f32>(31.5, 23.1));
    let sp_dark = clamp(sp_sml.x + sp_mid.x * 1.1 + sp_big.x * 1.2, 0.0, 1.0);
    let sp_halo = clamp(sp_sml.y + sp_mid.y + sp_big.y, 0.0, 1.0);
    let speck_col = srgb_to_linear(vec3<f32>(0.08, 0.08, 0.075));
    let halo_col = srgb_to_linear(vec3<f32>(0.29, 0.285, 0.27));
    tile_col = mix(tile_col, halo_col, sp_halo * 0.50);
    tile_col = mix(tile_col, speck_col, sp_dark * 0.92);

    // 极少量微小白石英粒（增加天然坯料真实感）
    let sp_wht = eval_speck_layer(uv, 52.0, 0.06, 0.04, 0.085, vec2<f32>(43.2, 19.8));
    tile_col = mix(tile_col, srgb_to_linear(vec3<f32>(0.58, 0.57, 0.54)), sp_wht.x * 0.40);

    // 砖边轻度水泥浮灰与边缘微弱暗角
    tile_col *= tj.bevel_ao;
    let mortar_dust_col = srgb_to_linear(vec3<f32>(0.42, 0.405, 0.375));
    tile_col = mix(tile_col, mortar_dust_col, tj.edge_smudge * 0.20);

    // 连续欧氏距离：消除十字交界方形硬边界
    let dx_in = max(GROUT_HALF_W - tj.d_x, 0.0);
    let dy_in = max(GROUT_HALF_W - tj.d_y, 0.0);
    let dist_from_lip = length(vec2<f32>(dx_in, dy_in)) / GROUT_HALF_W;

    // 浅凹偏暖灰水泥砂浆基底（与砖体色调和谐统一，避免过深发黑）
    let g_s1 = tile_noise(uv + vec2<f32>(0.37, 0.81), 220.0);
    let g_s2 = tile_noise(uv + vec2<f32>(0.13, 0.61), 520.0);
    let g_mott = tile_fbm(uv + vec2<f32>(0.59, 0.23), 24.0) - 0.5;
    let grout_grain = 0.93 + 0.09 * g_s1 + 0.06 * g_s2 + g_mott * 0.08;
    let depth_ao_var = 0.85 + 0.30 * tile_noise(uv + vec2<f32>(0.53, 0.29), 34.0);
    let lip_shadow = mix(clamp(0.80 / depth_ao_var, 0.76, 0.92), 1.0, smoothstep(0.0, 0.52, dist_from_lip));
    let grout_col = srgb_to_linear(vec3<f32>(0.40, 0.385, 0.355)) * grout_grain * lip_shadow;

    let albedo = mix(tile_col, grout_col, tj.grout_mask);

    // 全哑光粗糙度：坯体 ~0.82，铁斑略玻璃化 ~0.64，粗水泥砂浆 ~0.95
    let tile_rough = clamp(0.82 + cloud_n * 0.06 + sand_n * 0.05 - sp_dark * 0.18 + tj.edge_smudge * 0.08, 0.58, 0.94);
    let rough = mix(tile_rough, 0.95, tj.grout_mask);
    let final_h = mix(clamp(h, 0.0, 1.0), 0.04, tj.grout_mask);

    var out: BakeOutput;
    out.albedo_rough = vec4<f32>(albedo, rough);
    out.normal_height = vec4<f32>(
        clamp(nx * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        clamp(ny * NORMAL_PACK_SCALE, -1.0, 1.0) * 0.5 + 0.5,
        1.0,
        final_h
    );
    out.aniso_data = vec4<f32>(0.5, 1.0, 0.0, 1.0 - tj.grout_mask);
    return out;
}

// ==========================================
// 2. 统一单材质球影棚预览
// ==========================================

struct Material {
    albedo: vec3<f32>,
    roughness: f32,
    normal_ts: vec3<f32>,
    tile_mask: f32,
};

fn sample_tile_3d(p: vec3<f32>, n: vec3<f32>, dpx: vec3<f32>, dpy: vec3<f32>) -> Material {
    let w = pow(abs(n), vec3<f32>(28.0));
    let weights = w / (w.x + w.y + w.z);

    let ar = textureSampleGrad(tile_tex, tile_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(tile_tex, tile_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(tile_tex, tile_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
    let nh = textureSampleGrad(tile_normal_tex, tile_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(tile_normal_tex, tile_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(tile_normal_tex, tile_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;
    let ad = textureSampleGrad(tile_aniso_tex, tile_sampler, p.zy, dpx.zy, dpy.zy) * weights.x
           + textureSampleGrad(tile_aniso_tex, tile_sampler, p.xz, dpx.xz, dpy.xz) * weights.y
           + textureSampleGrad(tile_aniso_tex, tile_sampler, p.xy, dpx.xy, dpy.xy) * weights.z;

    let nxy = (nh.xy * 2.0 - 1.0) / NORMAL_PACK_SCALE;
    let n_ts = normalize(vec3<f32>(nxy.x, nxy.y, 1.0));
    return Material(ar.rgb, ar.a, n_ts, ad.a);
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let aspect = u.resolution.x / u.resolution.y;
    let ndc = in.uv * 2.0 - 1.0;
    let p = vec2<f32>(ndc.x * aspect, ndc.y);

    let ro = vec3<f32>(0.0, 0.22, 2.75) * max(u.zoom, 0.45);
    let cw = normalize(-ro);
    let cu = normalize(cross(cw, vec3<f32>(0.0, 1.0, 0.0)));
    let cv = cross(cu, cw);
    let rd = normalize(p.x * cu + p.y * cv + 2.1 * cw);

    // 统一影棚灰渐变背景 + 底部接触阴影
    let bg_t = clamp(p.y * 0.5 + 0.5, 0.0, 1.0);
    let bg_rad = clamp(1.0 - 0.35 * dot(p, p), 0.55, 1.0);
    var col = mix(vec3<f32>(0.22, 0.215, 0.205), vec3<f32>(0.12, 0.125, 0.135), bg_t) * bg_rad;

    if (rd.y < -0.0001) {
        let t_floor = (-1.0 - ro.y) / rd.y;
        if (t_floor > 0.0 && t_floor < 20.0) {
            let fp = ro + rd * t_floor;
            let dist2 = fp.x * fp.x + (fp.z + 0.15) * (fp.z + 0.15);
            let floor_fade = exp(-0.08 * t_floor * t_floor);
            let contact = clamp(1.0 - 0.65 * exp(-dist2 * 1.25), 0.0, 1.0);
            let floor_col = vec3<f32>(0.21, 0.205, 0.195) * contact;
            col = mix(col, floor_col, floor_fade);
        }
    }

    let b = dot(ro, rd);
    let c = dot(ro, ro) - 1.0;
    let disc = b * b - c;
    let hit = disc >= 0.0;
    let t = select(0.0, -b - sqrt(max(disc, 0.0)), hit);
    let pos = ro + rd * t;
    let Ng = normalize(pos);
    let Nrot = normalize(quat_rotate(u.quat, Ng));

    let tile = 0.68;
    let p_obj = Nrot * tile;
    let dpx = dpdx(p_obj);
    let dpy = dpdy(p_obj);
    let px_size = max(length(dpdx(Nrot)), length(dpdy(Nrot)));

    if (hit && t > 0.0) {
        let V = -rd;
        let mat = sample_tile_3d(p_obj, Nrot, dpx, dpy);

        let up_ref = select(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(0.0, 0.0, 1.0), abs(Ng.y) > 0.99);
        let T = normalize(cross(up_ref, Ng));
        let B = cross(Ng, T);
        var N = normalize(T * mat.normal_ts.x + B * mat.normal_ts.y + Ng * mat.normal_ts.z);

        let grout_w = 1.0 - mat.tile_mask;
        var grout_albedo_detail: f32 = 1.0;
        var lip_cast_shadow: f32 = 1.0;
        let L1 = normalize(vec3<f32>(0.45, 0.60, 0.66));

        // 实时细陶干爽微粒法线（正视清晰，远景/掠射角平滑衰减）
        let view_aa = smoothstep(0.10, 0.28, max(dot(Ng, V), 0.0));
        let w_clay = (1.0 - smoothstep(0.32, 0.92, px_size * 520.0)) * view_aa;
        let cn1 = (noise3(Nrot * 520.0 + vec3<f32>(2.1, 9.4, 5.7)) - 0.5) * w_clay;
        let cn2 = (noise3(Nrot * 520.0 + vec3<f32>(14.3, 3.8, 11.2)) - 0.5) * w_clay;
        N = normalize(N + (T * cn1 + B * cn2) * 0.085 * mat.tile_mask);

        if (grout_w > 0.02) {
            let is_x = abs(Nrot.x) >= abs(Nrot.y) && abs(Nrot.x) >= abs(Nrot.z);
            let is_y = !is_x && abs(Nrot.y) >= abs(Nrot.z);
            let uv_dom = select(select(p_obj.xy, p_obj.xz, is_y), p_obj.zy, is_x);
            let obj_u = select(select(vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(1.0, 0.0, 0.0), is_y), vec3<f32>(0.0, 0.0, 1.0), is_x);
            let obj_v = select(select(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(0.0, 0.0, 1.0), is_y), vec3<f32>(0.0, 1.0, 0.0), is_x);

            // 逆四元数旋转得到真实随球体旋转的切线基 (Tu, Tv)
            let q_inv = vec4<f32>(-u.quat.xyz, u.quat.w);
            let axis_u_w = quat_rotate(q_inv, obj_u);
            let axis_v_w = quat_rotate(q_inv, obj_v);
            let Tu = normalize((axis_u_w - Ng * dot(axis_u_w, Ng)) + vec3<f32>(1e-6));
            let Tv = normalize((axis_v_w - Ng * dot(axis_v_w, Ng)) + vec3<f32>(1e-6));

            let tj_r = eval_tile_joint(uv_dom);
            let g_asym = noise3(Nrot * 42.0 + vec3<f32>(2.3, 8.7, 4.1));
            let g_depth = noise3(Nrot * 68.0 + vec3<f32>(13.5, 1.9, 6.4));
            let g_prof = noise3(Nrot * 120.0 + vec3<f32>(5.2, 11.8, 3.3));
            let u_x_irr = clamp(tj_r.grout_u_x + (g_asym - 0.5) * 0.38 + (g_prof - 0.5) * 0.16, -1.0, 1.0);
            let u_y_irr = clamp(tj_r.grout_u_y + (g_prof - 0.5) * 0.38 + (g_asym - 0.5) * 0.16, -1.0, 1.0);

            let w_wall = (1.0 - smoothstep(0.0050, 0.015, px_size * tile)) * view_aa;
            let w_gm1 = (1.0 - smoothstep(0.38, 1.05, px_size * 145.0)) * view_aa;
            let w_gm3 = (1.0 - smoothstep(0.35, 0.98, px_size * 280.0)) * view_aa;
            let w_gn1 = (1.0 - smoothstep(0.34, 0.95, px_size * 520.0)) * view_aa;
            let w_gn2 = (1.0 - smoothstep(0.30, 0.88, px_size * 1050.0)) * view_aa;

            // 浅凹柔和的灰水泥槽坡度（不过深、不过陡）
            let wall_amp = (0.22 + 0.14 * g_depth) * w_wall;
            let s_x = sin(abs(u_x_irr) * 2.55) * mix(1.0, 0.52, smoothstep(0.74, 1.0, abs(u_x_irr)));
            let s_y = sin(abs(u_y_irr) * 2.55) * mix(1.0, 0.52, smoothstep(0.74, 1.0, abs(u_y_irr)));
            let wall_x = -sign(u_x_irr) * max(s_x, 0.0) * wall_amp * tj_r.in_gx * (1.0 - tj_r.in_gy);
            let wall_y = -sign(u_y_irr) * max(s_y, 0.0) * wall_amp * tj_r.in_gy * (1.0 - tj_r.in_gx);

            // 粗砂水泥砂浆三层起伏
            let gm1 = (noise3(Nrot * 145.0 + vec3<f32>(4.7, 9.2, 2.5)) - 0.5) * w_gm1;
            let gm2 = (noise3(Nrot * 145.0 + vec3<f32>(15.1, 3.6, 11.8)) - 0.5) * w_gm1;
            let gm3 = (noise3(Nrot * 280.0 + vec3<f32>(7.3, 14.2, 8.9)) - 0.5) * w_gm3;
            let gm4 = (noise3(Nrot * 280.0 + vec3<f32>(21.4, 6.1, 1.7)) - 0.5) * w_gm3;
            let gn1 = (noise3(Nrot * 520.0 + vec3<f32>(3.1, 7.4, 1.9)) - 0.5) * w_gn1;
            let gn2 = (noise3(Nrot * 1050.0 + vec3<f32>(11.3, 2.7, 9.5)) - 0.5) * w_gn2;
            let gn3 = (noise3(Nrot * 520.0 + vec3<f32>(19.2, 5.1, 14.3)) - 0.5) * w_gn1;
            let gn4 = (noise3(Nrot * 1050.0 + vec3<f32>(6.8, 17.9, 4.2)) - 0.5) * w_gn2;

            let gx_g = wall_x + gm1 * 0.48 + gm3 * 0.36 + gn1 * 0.46 + gn2 * 0.30;
            let gy_g = wall_y + gm2 * 0.48 + gm4 * 0.36 + gn3 * 0.46 + gn4 * 0.30;
            let grout_n_w = normalize(Ng + Tu * gx_g + Tv * gy_g);
            N = normalize(mix(N, grout_n_w, grout_w));

            grout_albedo_detail = mix(1.0, 1.0 + 0.08 * gm1 + 0.11 * gn1 + 0.07 * gn2, grout_w);

            // 随球体旋转的真实砖唇遮挡阴影
            let l_u = dot(L1, Tu);
            let l_v = dot(L1, Tv);
            let occ_x = smoothstep(-0.20, 0.78, u_x_irr * sign(l_u)) * abs(l_u) * tj_r.in_gx * (1.0 - tj_r.in_gy);
            let occ_y = smoothstep(-0.20, 0.78, u_y_irr * sign(l_v)) * abs(l_v) * tj_r.in_gy * (1.0 - tj_r.in_gx);
            let occ = clamp(max(occ_x, occ_y) * (0.72 + 0.50 * g_depth), 0.0, 1.0) * w_wall;
            lip_cast_shadow = mix(1.0, 1.0 - 0.12 * occ, grout_w);
        }

        // 哑光陶瓷柔和漫反射 + 极弱非金属 Fresnel（无亮面高光）
        let recess_ao = mix(1.0, 0.93, grout_w);
        let NdotL1 = max(dot(N, L1), 0.0);
        let NdotL_soft = mix(NdotL1, max(NdotL1, max(dot(Ng, L1), 0.0) * 0.45), grout_w);
        let env_n = studio_env_color(N, 1.0);
        let env_bounce = mix(env_n, max(env_n, studio_env_color(Ng, 1.0) * 0.82), grout_w * 0.55);

        let L2 = normalize(vec3<f32>(-0.72, 0.36, 0.58));
        let NdotL2 = max(dot(N, L2), 0.0);
        var shaded = (mat.albedo * grout_albedo_detail) * recess_ao * (
            vec3<f32>(1.15, 1.12, 1.06) * NdotL_soft * 0.92 * lip_cast_shadow +
            vec3<f32>(0.42, 0.45, 0.50) * NdotL2 * 0.55 +
            env_bounce * 0.72
        );

        // 极柔和的哑光陶瓷微弱掠射反光（填缝剂几乎无反光）
        let NdotV = max(dot(N, V), 0.001);
        let f_matte = (0.015 + 0.14 * pow(1.0 - NdotV, 5.0)) * (1.0 - mat.roughness * 0.72) * mat.tile_mask;
        let env_ref = studio_env_color(reflect(-V, N), mat.roughness);
        shaded = shaded * (1.0 - f_matte) + env_ref * f_matte;

        shaded += mat.albedo * vec3<f32>(0.14, 0.135, 0.13) * max(-Ng.y, 0.0) * 0.38;
        let rim = pow(1.0 - max(dot(Ng, V), 0.0), 3.0);
        shaded += vec3<f32>(0.05, 0.054, 0.06) * rim;
        col = shaded;
    }

    return vec4<f32>(aces_tonemap(col), 1.0);
}
