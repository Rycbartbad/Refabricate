use shader_playground::{MaterialPipeline, Uniforms, wgsl_include::Scene};
use std::fs::{self, File};
use std::io::{BufWriter, Write};
use std::path::Path;

fn align_to(value: u32, alignment: u32) -> u32 {
    value.div_ceil(alignment) * alignment
}

async fn gpu() -> (wgpu::Device, wgpu::Queue) {
    let instance = wgpu::Instance::new(&wgpu::InstanceDescriptor {
        backends: wgpu::Backends::from_env().unwrap_or(wgpu::Backends::PRIMARY),
        ..Default::default()
    });

    let adapter = instance
        .request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: None,
            force_fallback_adapter: false,
        })
        .await
        .expect("Failed to find a GPU adapter");

    let info = adapter.get_info();
    println!("Using GPU: {} ({:?})", info.name, info.backend);

    adapter
        .request_device(
            &wgpu::DeviceDescriptor {
                label: Some("Export 8K Device"),
                required_features: wgpu::Features::empty(),
                required_limits: wgpu::Limits::default(),
                memory_hints: Default::default(),
            },
            None,
        )
        .await
        .expect("Failed to create device")
}

async fn export(
    scene: Scene,
    out_path: &str,
    size: u32,
    time: f32,
    preview_flags: u32,
    material_scale: f32,
) {
    let wgsl = scene
        .load(&mut Default::default())
        .expect("Failed to load scene");
    let (device, queue) = gpu().await;

    let uniforms = Uniforms {
        resolution: [size as f32, size as f32],
        time,
        delta_time: 0.016,
        preview_flags,
        material_scale,
        quat: if preview_flags & 1 != 0 {
            [0.0, 0.25881904, 0.0, 0.9659258]
        } else {
            Uniforms::default().quat
        },
        ..Default::default()
    };

    let format = wgpu::TextureFormat::Rgba8UnormSrgb;
    let material = MaterialPipeline::new(&device, &queue, format, &wgsl, None, &uniforms)
        .expect("Invalid material");
    let (readback, stride) = render(&device, &queue, &material, format, size);
    write_ppm(
        out_path,
        size,
        &readback.slice(..).get_mapped_range(),
        stride,
    );
    readback.unmap();
    println!("Exported {}x{} -> {}", size, size, out_path);
}

fn render(
    device: &wgpu::Device,
    queue: &wgpu::Queue,
    material: &MaterialPipeline,
    format: wgpu::TextureFormat,
    size: u32,
) -> (wgpu::Buffer, usize) {
    let texture = device.create_texture(&wgpu::TextureDescriptor {
        label: Some("Export Texture"),
        size: wgpu::Extent3d {
            width: size,
            height: size,
            depth_or_array_layers: 1,
        },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
        view_formats: &[],
    });

    let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
    let unpadded_bytes_per_row = size * 4;
    let padded_bytes_per_row = align_to(unpadded_bytes_per_row, wgpu::COPY_BYTES_PER_ROW_ALIGNMENT);
    let buffer_size = padded_bytes_per_row as u64 * size as u64;

    let readback = device.create_buffer(&wgpu::BufferDescriptor {
        label: Some("Readback Buffer"),
        size: buffer_size,
        usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
        mapped_at_creation: false,
    });

    let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
        label: Some("Export Encoder"),
    });
    material.draw(&mut encoder, &view);
    encoder.copy_texture_to_buffer(
        wgpu::TexelCopyTextureInfo {
            texture: &texture,
            mip_level: 0,
            origin: wgpu::Origin3d::ZERO,
            aspect: wgpu::TextureAspect::All,
        },
        wgpu::TexelCopyBufferInfo {
            buffer: &readback,
            layout: wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(padded_bytes_per_row),
                rows_per_image: Some(size),
            },
        },
        wgpu::Extent3d {
            width: size,
            height: size,
            depth_or_array_layers: 1,
        },
    );

    queue.submit(Some(encoder.finish()));

    let slice = readback.slice(..);
    let (tx, rx) = std::sync::mpsc::channel();
    slice.map_async(wgpu::MapMode::Read, move |res| {
        tx.send(res).unwrap();
    });
    device.poll(wgpu::Maintain::Wait);
    rx.recv().unwrap().expect("Failed to map readback buffer");

    (readback, padded_bytes_per_row as usize)
}

fn write_ppm(out_path: &str, size: u32, data: &[u8], stride: usize) {
    if let Some(parent) = Path::new(out_path)
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
    {
        fs::create_dir_all(parent).expect("Failed to create output directory");
    }

    let file = File::create(out_path).expect("Failed to create output file");
    let mut writer = BufWriter::with_capacity(4 * 1024 * 1024, file);
    write!(writer, "P6\n{} {}\n255\n", size, size).unwrap();

    let mut row_rgb = vec![0u8; size as usize * 3];
    for y in 0..size as usize {
        let row_start = y * stride;
        let row = &data[row_start..row_start + size as usize * 4];
        for x in 0..size as usize {
            row_rgb[x * 3] = row[x * 4];
            row_rgb[x * 3 + 1] = row[x * 4 + 1];
            row_rgb[x * 3 + 2] = row[x * 4 + 2];
        }
        writer.write_all(&row_rgb).unwrap();
    }
    writer.flush().unwrap();
}

fn main() -> Result<(), String> {
    let mut args = std::env::args().skip(1);
    let scene = Scene::parse(&mut args)?;
    let out = args.next().unwrap_or_else(|| "preview/export.ppm".into());
    let size: u32 = args.next().and_then(|s| s.parse().ok()).unwrap_or(8192);
    let time: f32 = args.next().and_then(|s| s.parse().ok()).unwrap_or(0.0);
    let geometry = match args.next().as_deref().unwrap_or("sphere") {
        "sphere" => 0,
        "box" => 1,
        _ => return Err("Expected sphere or box".into()),
    };
    let scale = args
        .next()
        .as_deref()
        .unwrap_or("1")
        .parse::<f32>()
        .ok()
        .filter(|n| n.is_finite() && *n > 0.0)
        .ok_or("Material scale must be positive and finite")?;
    let rig = match args.next().as_deref().unwrap_or("studio") {
        "studio" => 0,
        "neutral" => 1,
        "raking" => 2,
        _ => return Err("Expected studio, neutral or raking".into()),
    };
    pollster::block_on(export(
        scene,
        &out,
        size,
        time,
        geometry | (rig << 8),
        scale,
    ));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const SIZE: u32 = 384;

    // Position is encoded as (meters + 0.5) in linear RGBA8: +/- 1.96 mm per axis.
    fn check_geometry(positions: &[u8], normals: &[u8], is_box: bool, name: &str) {
        let mut count = 0;
        let mut joints = Vec::new();
        let pitch = match name {
            "glazed_wall_tile" => Some(0.150),
            "matte_speckled_strip_tile" => Some(0.060),
            _ => None,
        };
        for (p, n) in positions
            .as_chunks::<4>()
            .0
            .iter()
            .zip(normals.as_chunks::<4>().0)
        {
            if p[3] == 0 {
                continue;
            }
            let [x, y, z] = [p[0], p[1], p[2]].map(|v| v as f32 / 255.0 - 0.5);
            if is_box {
                let edge = x.abs().max(y.abs()).max(z.abs()) - 0.300;
                assert!(edge.abs() < 0.0021, "box surface error: {edge}");
            } else {
                assert!(((x * x + y * y + z * z).sqrt() - 0.300).abs() < 0.0035);
            }
            count += 1;
            // Sample the first horizontal joint on the front projection, away from crossings.
            if let Some(step) = pitch
                && n[3] < 128
                && (0.025..0.105).contains(&x)
                && z > 0.15
                && (y - step).abs() < 0.024
            {
                joints.push(y);
            }
        }
        assert!(count > (SIZE * SIZE / 4) as usize);
        if let Some(step) = pitch {
            assert!(joints.len() >= 10, "{name}: missing grout on box={is_box}");
            let measured = joints.iter().sum::<f32>() / joints.len() as f32;
            eprintln!(
                "{name} box={is_box}: first joint {:.2} mm",
                measured * 1000.0
            );
            assert!((measured - step).abs() < 0.003);
        }
    }

    #[test]
    #[ignore = "Requires a GPU; renders all three floor cuts"]
    fn floor_presets() {
        let (device, queue) = pollster::block_on(gpu());
        let format = wgpu::TextureFormat::Rgba8UnormSrgb;
        let source = Scene::File("shaders/scenes/terrazzo_floor.wgsl".into())
            .load(&mut Default::default())
            .unwrap();
        let size = 1024;
        let u = Uniforms {
            resolution: [size as f32; 2],
            zoom: 0.55,
            ..Default::default()
        };
        let mut images: Vec<Vec<u8>> = Vec::new();
        for preset in 0..3 {
            let pipeline =
                MaterialPipeline::new(&device, &queue, format, &source, Some(preset), &u).unwrap();
            let (buf, stride) = render(&device, &queue, &pipeline, format, size);
            let pixels = buf.slice(..).get_mapped_range();
            let start = (size as usize * 3 / 4) * stride;
            let row = &pixels[start..start + size as usize * 4];
            let red: Vec<_> = row.as_chunks::<4>().0.iter().map(|p| p[0]).collect();
            assert!(red.iter().max().unwrap() - red.iter().min().unwrap() > 10);
            for other in &images {
                let changed = red
                    .iter()
                    .zip(other)
                    .filter(|(a, b)| a.abs_diff(**b) > 4)
                    .count();
                assert!(
                    changed > red.len() / 4,
                    "indistinguishable floor preset {preset}"
                );
            }
            images.push(red);
            if let Some(out) = std::env::var_os("MATERIAL_PREVIEW_DIR") {
                let dest = Path::new(&out).join(format!("floor-{preset}.ppm"));
                write_ppm(dest.to_str().unwrap(), size, &pixels, stride);
            }
        }
    }

    #[test]
    #[ignore = "Requires a GPU; compares cached cuts against the 3D field"]
    fn terrazzo_atlas_matches_volume() {
        let (device, queue) = pollster::block_on(gpu());
        let format = wgpu::TextureFormat::Rgba8Unorm;
        let source = Scene::Preview("shaders/materials/terrazzo/gray_white.wgsl".into())
            .load(&mut Default::default())
            .unwrap();
        let source = source.replace(
            "var s = evaluate_material(input, params);",
            "
            var s = evaluate_material(input, params);
            if (channel == 4u && coverage >= 1.0) {
                let direct = terrazzo_surface(input, params, terrazzo_config());
                return vec4f(direct.albedo, direct.roughness);
            }",
        );
        let mut u = Uniforms {
            resolution: [SIZE as f32; 2],
            quat: [0.0, 0.25881904, 0.0, 0.9659258],
            ..Default::default()
        };
        let mut pipeline =
            MaterialPipeline::new(&device, &queue, format, &source, None, &u).unwrap();
        for (shape, scale) in [(0, 1.0), (1, 1.0), (1, 0.5)] {
            u.material_scale = scale;
            let mut draw = |channel: u32| {
                u.preview_flags = shape | (channel << 16);
                pipeline.update(&device, &queue, &u).unwrap();
                let (buf, _) = render(&device, &queue, &pipeline, format, SIZE);
                let data = buf.slice(..).get_mapped_range().to_vec();
                buf.unmap();
                data
            };
            let cached = draw(1);
            let direct = draw(4);
            // Different filtering footprints soften the smallest chips. Compare placement
            // against a shifted control instead of requiring byte-identical edges.
            let mut error = 0u64;
            let mut shifted = 0u64;
            let pixels = direct.as_chunks::<4>().0;
            for ((a, b), control) in cached
                .as_chunks::<4>()
                .0
                .iter()
                .zip(pixels)
                .zip(pixels.iter().skip(16))
            {
                if a[3] > 0 && b[3] > 0 && control[3] > 0 {
                    error += u64::from(a[0].abs_diff(b[0]));
                    shifted += u64::from(a[0].abs_diff(control[0]));
                }
            }
            eprintln!("shape={shape} scale={scale} error={error} shifted={shifted}");
            assert!(error * 2 < shifted);
        }
    }

    #[test]
    #[ignore = "Requires a GPU; renders every material under three lights"]
    fn metric_previews() {
        let (device, queue) = pollster::block_on(gpu());
        let format = wgpu::TextureFormat::Rgba8Unorm;
        let mut tested = 0;
        for dir in fs::read_dir("shaders/materials").unwrap() {
            let dir = dir.unwrap().path();
            if !dir.is_dir() {
                continue;
            }
            for file in fs::read_dir(dir).unwrap() {
                let path = file.unwrap().path();
                let name = path.file_stem().unwrap().to_str().unwrap();
                if name.starts_with('_') || path.extension().is_none_or(|x| x != "wgsl") {
                    continue;
                }
                let source = Scene::Preview(path.clone())
                    .load(&mut Default::default())
                    .unwrap();
                let mut u = Uniforms {
                    resolution: [SIZE as f32; 2],
                    ..Default::default()
                };
                let mut pipeline =
                    MaterialPipeline::new(&device, &queue, format, &source, None, &u).unwrap();
                for shape in 0..=1 {
                    if shape == 1 {
                        u.quat = [0.0, 0.25881904, 0.0, 0.9659258];
                    }
                    let mut draw = |rig: u32, channel: u32| {
                        u.preview_flags = shape | (rig << 8) | (channel << 16);
                        pipeline.update(&device, &queue, &u).unwrap();
                        let (buf, stride) = render(&device, &queue, &pipeline, format, SIZE);
                        assert_eq!(stride, SIZE as usize * 4);
                        let bytes = buf.slice(..).get_mapped_range().to_vec();
                        buf.unmap();
                        bytes
                    };
                    let positions = draw(0, 3);
                    let albedo_roughness = draw(0, 1);
                    let normals = draw(0, 2);
                    check_geometry(&positions, &normals, shape == 1, name);
                    let mut lit = Vec::new();
                    for rig in 0..=2 {
                        if rig != 0 {
                            assert!(
                                albedo_roughness == draw(rig, 1),
                                "{name} albedo/roughness changed"
                            );
                            assert!(normals == draw(rig, 2), "{name} normals/mask changed");
                        }
                        let rgb = draw(rig, 0);
                        if let Some(out) = std::env::var_os("MATERIAL_PREVIEW_DIR") {
                            let dest = Path::new(&out).join(format!("{name}-{shape}-{rig}.ppm"));
                            let srgb: Vec<_> = rgb
                                .iter()
                                .map(|&v| {
                                    let x = v as f32 / 255.0;
                                    let c = if x <= 0.0031308 {
                                        12.92 * x
                                    } else {
                                        1.055 * x.powf(1.0 / 2.4) - 0.055
                                    };
                                    (255.0 * c).round() as u8
                                })
                                .collect();
                            write_ppm(dest.to_str().unwrap(), SIZE, &srgb, SIZE as usize * 4);
                        }
                        lit.push(rgb);
                    }
                    let changed = lit[1]
                        .as_chunks::<4>()
                        .0
                        .iter()
                        .zip(lit[2].as_chunks::<4>().0)
                        .filter(|(a, b)| a != b)
                        .count();
                    assert!(
                        changed > (SIZE * SIZE / 10) as usize,
                        "{name}: light had little effect"
                    );
                }
                tested += 1;
                eprintln!("{name}: passed both shapes and all three rigs");
            }
        }
        assert!(tested >= 8);
    }
}
