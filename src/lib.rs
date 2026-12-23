use std::collections::HashMap;
use wgpu::naga;
use wgpu::util::DeviceExt;
pub mod wgsl_include;

#[repr(C)]
#[derive(Copy, Clone, Debug, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Uniforms {
    pub resolution: [f32; 2],
    pub time: f32,
    pub delta_time: f32,
    pub mouse: [f32; 4],
    pub frame: u32,
    pub zoom: f32,
    pub preview_flags: u32,
    pub material_scale: f32,
    pub quat: [f32; 4],
}

impl Default for Uniforms {
    fn default() -> Self {
        Self {
            resolution: [1280.0, 720.0],
            time: 0.0,
            delta_time: 0.0,
            mouse: [0.0; 4],
            frame: 0,
            zoom: 1.0,
            preview_flags: 0,
            material_scale: 1.0,
            quat: [0.0, 0.0, 0.0, 1.0],
        }
    }
}

pub struct MaterialPipeline {
    pipeline: wgpu::RenderPipeline,
    bindings: wgpu::BindGroup,
    uniform_buffer: wgpu::Buffer,
    surface_bake: Option<SurfaceBake>,
    pub has_presets: bool,
    pub animated: bool,
}

struct SurfaceBake {
    source: String,
    format: wgpu::TextureFormat,
    preset: Option<i32>,
    key: (bool, f32),
}

fn surface_key(u: &Uniforms) -> (bool, f32) {
    (u.preview_flags & 1 != 0, u.material_scale.max(0.0001))
}

fn bake_dimensions(source: &str, limit: u32) -> Result<[u32; 2], String> {
    let Some(size) = source
        .lines()
        .rev()
        .find_map(|line| line.trim().strip_prefix("// @bake-size "))
    else {
        return Ok([2048; 2]); // Standalone shaders without core/bake.wgsl.
    };
    let dimension = |s: &str| s.parse::<u32>().ok().filter(|n| (1..=limit).contains(n));
    size.split_once('x')
        .and_then(|(w, h)| Some([dimension(w)?, dimension(h)?]))
        .ok_or_else(|| format!("Invalid @bake-size {size} (device limit: {limit})"))
}

fn bake_count(module: &naga::Module) -> Result<usize, String> {
    let Some(entry) = module
        .entry_points
        .iter()
        .find(|e| e.name == "fs_bake" && e.stage == naga::ShaderStage::Fragment)
    else {
        return Ok(0);
    };
    let result = entry
        .function
        .result
        .as_ref()
        .ok_or("fs_bake needs a color output")?;
    let locations: Vec<_> = match &module.types[result.ty].inner {
        naga::TypeInner::Struct { members, .. } => members.iter().map(|m| &m.binding).collect(),
        _ => vec![&result.binding],
    };
    if !matches!(locations.len(), 1..=3)
        || !(0..locations.len()).all(|i| {
            locations.iter().any(
            |b| matches!(b, Some(naga::Binding::Location{location,..}) if *location == i as u32),
        )
        })
    {
        return Err("Expected one to three consecutive fs_bake outputs from @location(0)".into());
    }
    Ok(locations.len())
}

impl MaterialPipeline {
    pub fn new(
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        format: wgpu::TextureFormat,
        source: &str,
        preset: Option<i32>,
        uniforms: &Uniforms,
    ) -> Result<Self, String> {
        let module = naga::front::wgsl::parse_str(source).map_err(|e| e.emit_to_string(source))?;
        let count = bake_count(&module)?;
        let bake_size = bake_dimensions(source, device.limits().max_texture_dimension_2d)?;
        let has_presets = module
            .overrides
            .iter()
            .any(|(_, o)| o.name.as_deref() == Some("PRESET"));
        let mut constants = HashMap::new();
        let surface_bake = module
            .overrides
            .iter()
            .any(|(_, o)| o.name.as_deref() == Some("SURFACE_BOX"))
            .then(|| {
                let key = surface_key(uniforms);
                constants.insert("SURFACE_BOX".into(), f64::from(u8::from(key.0)));
                constants.insert("SURFACE_SCALE".into(), f64::from(key.1));
                SurfaceBake {
                    source: source.to_owned(),
                    format,
                    preset,
                    key,
                }
            });
        if let Some(value) = preset.filter(|_| has_presets) {
            constants.insert("PRESET".into(), value as f64);
        }
        let animated = !source
            .lines()
            .any(|line| line.trim() == "// @static-preview");
        device.push_error_scope(wgpu::ErrorFilter::Validation);
        let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("Material"),
            source: wgpu::ShaderSource::Wgsl(source.into()),
        });
        let uniform_buffer = device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("Uniforms"),
            contents: bytemuck::bytes_of(uniforms),
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
        });
        let bind_group_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("Uniform Bind Group Layout"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::VERTEX_FRAGMENT,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: wgpu::BufferSize::new(size_of::<Uniforms>() as u64),
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 2,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 3,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 4,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
            ],
        });

        let layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("Material"),
            bind_group_layouts: &[&bind_group_layout],
            push_constant_ranges: &[],
        });
        let pipeline = fullscreen_pipeline(
            device,
            &shader,
            Some(&layout),
            "fs_main",
            &[format],
            &constants,
        );
        let bake = (count > 0).then(|| {
            // Baking has no bound inputs. Reject resource reads before recording a draw.
            let bake_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some("Bake layout"),
                bind_group_layouts: &[],
                push_constant_ranges: &[],
            });
            fullscreen_pipeline(
                device,
                &shader,
                Some(&bake_layout),
                "fs_bake",
                &vec![BAKE_FORMAT; count],
                &constants,
            )
        });
        check_validation(device)?;

        // Keep the previous pipeline's textures intact until the whole bake succeeds.
        device.push_error_scope(wgpu::ErrorFilter::Validation);
        let textures: Vec<_> = (0..count)
            .map(|_| create_baked_texture_views(device, "Baked Material", bake_size))
            .collect();
        let fallback = (count < 3).then(|| create_baked_texture_views(device, "Unused", [1; 2]).0);
        let view = |i: usize| {
            textures
                .get(i)
                .map(|t| &t.0)
                .unwrap_or_else(|| fallback.as_ref().unwrap())
        };
        let baked_sampler = material_sampler(device);
        let bindings = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("Uniform Bind Group"),
            layout: &bind_group_layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: wgpu::BindingResource::TextureView(view(0)),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: wgpu::BindingResource::Sampler(&baked_sampler),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: wgpu::BindingResource::TextureView(view(1)),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: wgpu::BindingResource::TextureView(view(2)),
                },
            ],
        });
        if let Some(bake) = bake {
            let mut encoder = device.create_command_encoder(&Default::default());
            let targets: Vec<_> = textures
                .iter()
                .map(|(_, mips)| attachment(&mips[0]))
                .collect();
            {
                let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                    color_attachments: &targets,
                    ..Default::default()
                });
                pass.set_pipeline(&bake);
                pass.draw(0..3, 0..1);
            }
            generate_mipmaps(device, &mut encoder, &textures);
            let commands = encoder.finish();
            check_validation(device)?;
            device.push_error_scope(wgpu::ErrorFilter::Validation);
            queue.submit([commands]);
        }
        check_validation(device)?;
        Ok(Self {
            pipeline,
            bindings,
            uniform_buffer,
            surface_bake,
            has_presets,
            animated,
        })
    }

    pub fn update(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        uniforms: &Uniforms,
    ) -> Result<(), String> {
        if let Some(bake) = &self.surface_bake
            && bake.key != surface_key(uniforms)
        {
            // Both passes must agree on the atlas projection. Swap only after baking succeeds.
            *self = Self::new(
                device,
                queue,
                bake.format,
                &bake.source,
                bake.preset,
                uniforms,
            )?;
            return Ok(());
        }
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(uniforms));
        Ok(())
    }

    pub fn draw(&self, encoder: &mut wgpu::CommandEncoder, view: &wgpu::TextureView) {
        let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
            color_attachments: &[attachment(view)],
            ..Default::default()
        });
        pass.set_pipeline(&self.pipeline);
        pass.set_bind_group(0, &self.bindings, &[]);
        pass.draw(0..3, 0..1);
    }
}

fn check_validation(device: &wgpu::Device) -> Result<(), String> {
    match pollster::block_on(device.pop_error_scope()) {
        Some(err) => Err(err.to_string()),
        None => Ok(()),
    }
}

fn attachment(view: &wgpu::TextureView) -> Option<wgpu::RenderPassColorAttachment<'_>> {
    Some(wgpu::RenderPassColorAttachment {
        view,
        resolve_target: None,
        ops: wgpu::Operations {
            load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
            store: wgpu::StoreOp::Store,
        },
    })
}

fn fullscreen_pipeline(
    device: &wgpu::Device,
    module: &wgpu::ShaderModule,
    layout: Option<&wgpu::PipelineLayout>,
    entry: &str,
    formats: &[wgpu::TextureFormat],
    constants: &HashMap<String, f64>,
) -> wgpu::RenderPipeline {
    let targets: Vec<_> = formats.iter().map(|&format| Some(format.into())).collect();
    device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: Some(entry),
        layout,
        vertex: wgpu::VertexState {
            module,
            entry_point: Some("vs_main"),
            buffers: &[],
            compilation_options: wgpu::PipelineCompilationOptions {
                constants,
                ..Default::default()
            },
        },
        fragment: Some(wgpu::FragmentState {
            module,
            entry_point: Some(entry),
            targets: &targets,
            compilation_options: wgpu::PipelineCompilationOptions {
                constants,
                ..Default::default()
            },
        }),
        primitive: Default::default(),
        depth_stencil: None,
        multisample: Default::default(),
        multiview: None,
        cache: None,
    })
}

fn generate_levels(
    device: &wgpu::Device,
    blit_pipeline: &wgpu::RenderPipeline,
    mip_sampler: &wgpu::Sampler,
    encoder: &mut wgpu::CommandEncoder,
    views: &[wgpu::TextureView],
) {
    let blit_bgl = blit_pipeline.get_bind_group_layout(0);
    for level in 1..views.len() {
        let bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("Mipmap Blit Bind Group"),
            layout: &blit_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::TextureView(&views[level - 1]),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: wgpu::BindingResource::Sampler(mip_sampler),
                },
            ],
        });

        let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
            label: Some("Generate Mipmap Level"),
            color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                view: &views[level],
                resolve_target: None,
                ops: wgpu::Operations {
                    load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                    store: wgpu::StoreOp::Store,
                },
            })],
            depth_stencil_attachment: None,
            occlusion_query_set: None,
            timestamp_writes: None,
        });
        pass.set_pipeline(blit_pipeline);
        pass.set_bind_group(0, &bind_group, &[]);
        pass.draw(0..3, 0..1);
    }
}
const BAKE_FORMAT: wgpu::TextureFormat = wgpu::TextureFormat::Rgba8Unorm;

fn create_baked_texture_views(
    device: &wgpu::Device,
    label: &str,
    [width, height]: [u32; 2],
) -> (wgpu::TextureView, Vec<wgpu::TextureView>) {
    let mip_level_count = width.max(height).ilog2() + 1;
    let format = BAKE_FORMAT;

    let texture = device.create_texture(&wgpu::TextureDescriptor {
        label: Some(label),
        size: wgpu::Extent3d {
            width,
            height,
            depth_or_array_layers: 1,
        },
        mip_level_count,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING,
        view_formats: &[],
    });

    let mip_views: Vec<wgpu::TextureView> = (0..mip_level_count)
        .map(|level| {
            texture.create_view(&wgpu::TextureViewDescriptor {
                label: Some(label),
                base_mip_level: level,
                mip_level_count: Some(1),
                ..Default::default()
            })
        })
        .collect();

    let full_view = texture.create_view(&wgpu::TextureViewDescriptor::default());
    (full_view, mip_views)
}
fn generate_mipmaps(
    device: &wgpu::Device,
    encoder: &mut wgpu::CommandEncoder,
    textures: &[(wgpu::TextureView, Vec<wgpu::TextureView>)],
) {
    let blit_shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
        label: Some("Mipmap Blit Shader"),
        source: wgpu::ShaderSource::Wgsl(MIPMAP_BLIT_WGSL.into()),
    });
    let mip_sampler = device.create_sampler(&wgpu::SamplerDescriptor {
        label: Some("Mipmap Gen Sampler"),
        address_mode_u: wgpu::AddressMode::Repeat,
        address_mode_v: wgpu::AddressMode::Repeat,
        mag_filter: wgpu::FilterMode::Linear,
        min_filter: wgpu::FilterMode::Linear,
        mipmap_filter: wgpu::FilterMode::Nearest,
        ..Default::default()
    });

    let blit = fullscreen_pipeline(
        device,
        &blit_shader,
        None,
        "fs_main",
        &[BAKE_FORMAT],
        &HashMap::new(),
    );
    for (_, views) in textures {
        generate_levels(device, &blit, &mip_sampler, encoder, views);
    }
}

fn material_sampler(device: &wgpu::Device) -> wgpu::Sampler {
    device.create_sampler(&wgpu::SamplerDescriptor {
        label: Some("Material Anisotropic Sampler"),
        address_mode_u: wgpu::AddressMode::Repeat,
        address_mode_v: wgpu::AddressMode::Repeat,
        mag_filter: wgpu::FilterMode::Linear,
        min_filter: wgpu::FilterMode::Linear,
        mipmap_filter: wgpu::FilterMode::Linear,
        anisotropy_clamp: 16,
        ..Default::default()
    })
}
const MIPMAP_BLIT_WGSL: &str = r#"
@group(0) @binding(0) var src_tex: texture_2d<f32>;
@group(0) @binding(1) var src_sampler: sampler;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VertexOutput {
    var pos = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>( 3.0, -1.0),
        vec2<f32>(-1.0,  3.0),
    );
    var out: VertexOutput;
    let p = pos[vid];
    out.position = vec4<f32>(p, 0.0, 1.0);
    out.uv = vec2<f32>(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    return out;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    return textureSample(src_tex, src_sampler, in.uv);
}
"#;

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn uniform_layout_matches_wgsl() {
        assert_eq!(size_of::<Uniforms>(), 64);
        assert_eq!(std::mem::offset_of!(Uniforms, preview_flags), 40);
        assert_eq!(std::mem::offset_of!(Uniforms, material_scale), 44);
        assert_eq!(std::mem::offset_of!(Uniforms, quat), 48);
    }

    #[test]
    fn bake_outputs_follow_entry_points_not_comments() {
        let parse = |s| bake_count(&naga::front::wgsl::parse_str(s).unwrap());
        assert_eq!(parse("// fn fs_bake() -> BakeOutput").unwrap(), 0);
        assert_eq!(
            parse("@fragment fn  fs_bake()->@location(0) vec4f{return vec4f(0.0);}").unwrap(),
            1
        );
        assert!(parse("@fragment fn fs_bake()->@location(1) vec4f{return vec4f(0.0);}").is_err());
    }

    #[test]
    fn surface_bake_key_ignores_view_and_light() {
        let mut u = Uniforms::default();
        let key = surface_key(&u);
        u.preview_flags = (2 << 8) | (1 << 16);
        u.quat = [0.0, 1.0, 0.0, 0.0];
        u.zoom = 2.0;
        assert_eq!(surface_key(&u), key);
        u.preview_flags |= 1;
        assert_ne!(surface_key(&u), key);
        u.preview_flags = 0;
        u.material_scale = 2.0;
        assert_ne!(surface_key(&u), key);
    }

    #[test]
    fn every_material_supports_a_custom_mesh() {
        let root = Path::new("shaders/materials");
        for category in root
            .read_dir()
            .unwrap()
            .flatten()
            .filter(|f| f.path().is_dir())
        {
            for entry in category.path().read_dir().unwrap() {
                let entry = entry.unwrap().path();
                if entry.extension().is_none_or(|e| e != "wgsl")
                    || entry
                        .file_name()
                        .unwrap()
                        .to_string_lossy()
                        .starts_with('_')
                {
                    continue;
                }
                let mut deps = Default::default();
                let preview = wgsl_include::Scene::Preview(entry.clone())
                    .load(&mut deps)
                    .unwrap();
                assert!(deps.contains(&entry.canonicalize().unwrap()));
                assert!(deps.contains(&Path::new(wgsl_include::PREVIEW).canonicalize().unwrap()));
                let module = naga::front::wgsl::parse_str(&preview)
                    .unwrap_or_else(|e| panic!("{entry:?}: {}", e.emit_to_string(&preview)));
                naga::valid::Validator::new(
                    naga::valid::ValidationFlags::all(),
                    naga::valid::Capabilities::empty(),
                )
                .validate(&module)
                .unwrap_or_else(|e| panic!("{entry:?}: {e:?}"));
                let mut source = wgsl_include::load_wgsl_with_includes(&entry).unwrap();
                let stone = entry.starts_with("shaders/materials/terrazzo");
                let expected = if stone { [6720, 4480] } else { [2048; 2] };
                assert_eq!(
                    bake_dimensions(&preview, 8192).unwrap(),
                    expected,
                    "{entry:?}"
                );
                source.push_str(if stone {
                    include_str!("../examples/terrazzo_mesh.wgsl")
                } else {
                    include_str!("../examples/mesh.wgsl")
                });
                let module = naga::front::wgsl::parse_str(&source)
                    .unwrap_or_else(|e| panic!("{entry:?}: {}", e.emit_to_string(&source)));
                assert!(module.entry_points.iter().all(|e| matches!(
                    e.name.as_str(),
                    "vs_mesh" | "fs_mesh" | "fs_bake"
                ) || stone
                    && matches!(e.name.as_str(), "vs_uv" | "fs_uv")));
                assert_eq!(bake_count(&module).unwrap(), 3, "{entry:?}");
                assert!(
                    !module
                        .global_variables
                        .iter()
                        .any(|(_, v)| v.space == naga::AddressSpace::Uniform)
                );
                naga::valid::Validator::new(
                    naga::valid::ValidationFlags::all(),
                    naga::valid::Capabilities::empty(),
                )
                .validate(&module)
                .unwrap_or_else(|e| panic!("{entry:?}: {e:?}"));
            }
        }
    }

    #[test]
    fn validate_shader_library() {
        fn validate(path: &Path) {
            if path.is_dir() {
                for entry in path.read_dir().unwrap() {
                    validate(&entry.unwrap().path());
                }
            } else if path.extension().is_some_and(|e| e == "wgsl") {
                let source = wgsl_include::load_wgsl_with_includes(path).unwrap();
                let module = naga::front::wgsl::parse_str(&source)
                    .unwrap_or_else(|err| panic!("{path:?}: {}", err.emit_to_string(&source)));
                naga::valid::Validator::new(
                    naga::valid::ValidationFlags::all(),
                    naga::valid::Capabilities::empty(),
                )
                .validate(&module)
                .unwrap_or_else(|err| panic!("{path:?}: {err:?}"));
                bake_count(&module).unwrap();
                if path.starts_with("shaders/scenes") {
                    for name in ["vs_main", "fs_main"] {
                        assert!(
                            module.entry_points.iter().any(|e| e.name == name),
                            "{path:?} missing {name}"
                        );
                    }
                }
            }
        }
        validate(Path::new("shaders"));
    }

    #[test]
    #[ignore = "Requires a GPU adapter"]
    fn gpu_rejects_invalid_bake_and_accepts_presets() {
        let instance = wgpu::Instance::new(&wgpu::InstanceDescriptor {
            backends: wgpu::Backends::PRIMARY,
            ..Default::default()
        });
        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            ..Default::default()
        }))
        .unwrap();
        eprintln!("Testing {:?}", adapter.get_info());
        let (device, queue) =
            pollster::block_on(adapter.request_device(&Default::default(), None)).unwrap();
        let compile = |source: &str| {
            MaterialPipeline::new(
                &device,
                &queue,
                BAKE_FORMAT,
                source,
                Some(2),
                &Uniforms::default(),
            )
        };
        let source =
            wgsl_include::load_wgsl_with_includes(Path::new("shaders/scenes/terrazzo_floor.wgsl"))
                .unwrap();
        let valid = compile(&source).unwrap();
        assert!(valid.has_presets && !valid.animated);
        let invalid = source.replace("stone_preset(PRESET)", "stone_preset(i32(u.time))");
        assert_ne!(invalid, source);
        assert!(compile(&invalid).is_err());
        let texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("Regression test"),
            size: wgpu::Extent3d {
                width: 64,
                height: 64,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: BAKE_FORMAT,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            view_formats: &[],
        });
        let mut encoder = device.create_command_encoder(&Default::default());
        valid.draw(&mut encoder, &texture.create_view(&Default::default()));
        queue.submit([encoder.finish()]);
        device.poll(wgpu::Maintain::Wait);
    }
}
