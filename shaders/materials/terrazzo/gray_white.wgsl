// #include "_atlas.wgsl"

fn terrazzo_config() -> Terrazzo3DConfig {
    return stone_preset(0);
}

const MATERIAL_MODEL = MODEL_STONE;

@fragment
fn fs_bake(@location(0) uv: vec2f) -> BakeOutput {
    return bake_atlas(uv, terrazzo_config());
}
