// 白底黑石水磨石预设参数（浅灰白水泥基底 + 黑白根/玄武岩密实骨料）
const DIRT_AMOUNT: f32 = 0.48;
const CRACK_AMOUNT: f32 = 0.28;
const SEALER_STRENGTH: f32 = 0.22;

// #include "materials/terrazzo/_volume.wgsl"

fn terrazzo_config() -> Terrazzo3DConfig {
    return Terrazzo3DConfig(
        2,                            // preset_id: white_black
        vec3<f32>(0.56, 0.56, 0.545), // binder_srgb（浅灰白水泥基底）
        DIRT_AMOUNT,
        CRACK_AMOUNT,
        SEALER_STRENGTH,
        38.0, 54.0, 90.0,             // 三档经典碎石级配（大/中/小 Voronoi 尖角碎石）
        0.68, 0.74, 0.46,             // 密实黑石级配（逐颗随机 shrink 打破均缝，留足自然水泥缝）
        vec3<f32>(0.25, 0.22, 0.18),  // dirt_binder_srgb
        vec3<f32>(0.25, 0.22, 0.18),  // dirt_chip_srgb
        0.50,                         // chip_porosity
        0.76,                         // dirt_mix_w
        0.88,                         // dirt_cap
        0.60,                         // pit_dark
    );
}

const MATERIAL_MODEL = MODEL_STONE;

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    return terrazzo_surface(input, params, terrazzo_config());
}
