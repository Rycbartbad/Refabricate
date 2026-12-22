// #include "_volume.wgsl"

fn stone_preset(id: i32) -> Terrazzo3DConfig {
    switch id {
        case 1: { // White binder, colored chips
            return Terrazzo3DConfig(1, vec3f(0.84, 0.84, 0.80),
                0.30, 0.14, 0.15, 0.58, 0.88, 0.85,
                vec3f(0.56, 0.50, 0.41), vec3f(0.56, 0.50, 0.41),
                0.42, 0.52, 0.72, 0.56);
        }
        case 2: { // White binder, black chips
            return Terrazzo3DConfig(2, vec3f(0.56, 0.56, 0.545),
                0.48, 0.28, 0.22, 0.68, 0.74, 0.46,
                vec3f(0.25, 0.22, 0.18), vec3f(0.25, 0.22, 0.18),
                0.50, 0.76, 0.88, 0.60);
        }
        default: { // Gray binder, white chips
            return Terrazzo3DConfig(0, vec3f(0.34, 0.32, 0.30),
                0.58, 0.45, 0.20, 0.62, 0.86, 0.56,
                vec3f(0.10, 0.08, 0.06), vec3f(0.36, 0.30, 0.22),
                0.62, 0.88, 0.92, 0.64);
        }
    }
}
