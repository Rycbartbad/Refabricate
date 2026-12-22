// Nominal Voronoi cell pitch, not the diameter of the cut stone.
const TERRAZZO_VOLUME_M = 0.76;
// Scale aggregate spacing independently of surface wear.
const AGGREGATE_DENSITY = 2.0;

fn aggregate_pitch_m(preset: i32) -> vec3<f32> {
    var cells = vec3f(76, 104, 176);
    if (preset == 1) { cells = vec3f(80, 120, 196); }
    if (preset == 2) { cells = vec3f(76, 108, 180); }
    return (2.0 * TERRAZZO_VOLUME_M) / (cells * AGGREGATE_DENSITY);
}
