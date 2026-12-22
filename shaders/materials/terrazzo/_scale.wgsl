// Nominal Voronoi cell pitch, not the diameter of the cut stone.
// The 2D bake needs an integer number of cells at every grade.
const TERRAZZO_REPEAT_M = 1.52;
const TERRAZZO_VOLUME_M = TERRAZZO_REPEAT_M * 0.5;

fn aggregate_pitch_m(preset: i32) -> vec3<f32> {
    switch preset {
        case 1: { return TERRAZZO_REPEAT_M / vec3<f32>(80, 120, 196); }
        case 2: { return TERRAZZO_REPEAT_M / vec3<f32>(76, 108, 180); }
        default: { return TERRAZZO_REPEAT_M / vec3<f32>(76, 104, 176); }
    }
}
