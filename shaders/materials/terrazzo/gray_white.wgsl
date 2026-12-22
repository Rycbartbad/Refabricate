// 灰底白石经典水磨石预设参数（0.0 = 全新，0.58 = 自然岁月做旧）
const DIRT_AMOUNT: f32 = 0.58;
const CRACK_AMOUNT: f32 = 0.45;
const SEALER_STRENGTH: f32 = 0.20;

// #include "materials/terrazzo/_volume.wgsl"

fn terrazzo_config() -> Terrazzo3DConfig {
    return Terrazzo3DConfig(
        0,                            // preset_id: gray_white
        vec3<f32>(0.34, 0.32, 0.30),  // binder_srgb（水化深灰水泥）
        DIRT_AMOUNT,
        CRACK_AMOUNT,
        SEALER_STRENGTH,
        38.0, 52.0, 88.0,             // 三档经典碎石级配（大/中/小 Voronoi 尖角碎石）
        0.62, 0.86, 0.56,             // 三层密度（提升大石料密实度，保留自然水泥缝与层次）
        vec3<f32>(0.10, 0.08, 0.06),  // dirt_binder_srgb
        vec3<f32>(0.36, 0.30, 0.22),  // dirt_chip_srgb
        0.62,                         // chip_porosity（还原原版石子表面包浆与做旧污渍层次）
        0.88,                         // dirt_mix_w
        0.92,                         // dirt_cap
        0.64,                         // pit_dark
    );
}

const MATERIAL_MODEL = MODEL_STONE;

fn evaluate_material(input: MaterialInput, params: MaterialParams) -> MaterialSurface {
    return terrazzo_surface(input, params, terrazzo_config());
}
