use shader_playground::{MaterialPipeline, Uniforms, wgsl_include};
use std::fs::{self, File};
use std::io::{BufWriter, Write};
use std::path::Path;

fn align_to(value: u32, alignment: u32) -> u32 {
    value.div_ceil(alignment) * alignment
}

async fn export(
    shader_path: &str,
    out_path: &str,
    size: u32,
    time: f32,
    geometry: u32,
    material_scale: f32,
) {
    let wgsl = wgsl_include::load_wgsl_with_includes(Path::new(shader_path))
        .expect("Failed to load WGSL file with includes");

    let instance = wgpu::Instance::new(&wgpu::InstanceDescriptor {
        backends: wgpu::Backends::PRIMARY,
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

    println!("Using GPU: {}", adapter.get_info().name);

    let (device, queue) = adapter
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
        .expect("Failed to create device");

    let uniforms = Uniforms {
        resolution: [size as f32, size as f32],
        time,
        delta_time: 0.016,
        geometry,
        material_scale,
        quat: if geometry == 1 {
            [0.0, 0.25881904, 0.0, 0.9659258]
        } else {
            Uniforms::default().quat
        },
        ..Default::default()
    };

    let format = wgpu::TextureFormat::Rgba8UnormSrgb;
    let material = MaterialPipeline::new(&device, &queue, format, &wgsl, None, &uniforms)
        .expect("Invalid material");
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

    let data = slice.get_mapped_range();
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
        let row_start = y * padded_bytes_per_row as usize;
        let row = &data[row_start..row_start + unpadded_bytes_per_row as usize];
        for x in 0..size as usize {
            row_rgb[x * 3] = row[x * 4];
            row_rgb[x * 3 + 1] = row[x * 4 + 1];
            row_rgb[x * 3 + 2] = row[x * 4 + 2];
        }
        writer.write_all(&row_rgb).unwrap();
    }
    writer.flush().unwrap();

    drop(data);
    readback.unmap();
    println!("Exported {}x{} -> {}", size, size, out_path);
}

fn main() -> Result<(), String> {
    let args: Vec<String> = std::env::args().collect();
    let shader = args
        .get(1)
        .map(|s| s.as_str())
        .unwrap_or("shaders/main.wgsl");
    let out = args
        .get(2)
        .map(|s| s.as_str())
        .unwrap_or("preview/export.ppm");
    let size: u32 = args.get(3).and_then(|s| s.parse().ok()).unwrap_or(8192);
    let time: f32 = args.get(4).and_then(|s| s.parse().ok()).unwrap_or(0.0);
    let geometry = match args.get(5).map(String::as_str).unwrap_or("sphere") {
        "sphere" => 0,
        "box" => 1,
        _ => return Err("Expected sphere or box".into()),
    };
    let scale = args
        .get(6)
        .map(String::as_str)
        .unwrap_or("1")
        .parse::<f32>()
        .ok()
        .filter(|n| n.is_finite() && *n > 0.0)
        .ok_or("Material scale must be positive and finite")?;
    pollster::block_on(export(shader, out, size, time, geometry, scale));
    Ok(())
}
