mod renderer;

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

use notify::{EventKind, RecursiveMode, Watcher};
use renderer::Renderer;
use shader_playground::{
    Uniforms,
    wgsl_include::{PREVIEW, Scene},
};
use winit::application::ApplicationHandler;
use winit::dpi::LogicalSize;
use winit::event::{ElementState, MouseButton, MouseScrollDelta, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop};
use winit::keyboard::{KeyCode, PhysicalKey};
use winit::window::{Window, WindowId};

fn quat_from_axis_angle(axis: [f32; 3], angle: f32) -> [f32; 4] {
    let half = angle * 0.5;
    let s = half.sin();
    [axis[0] * s, axis[1] * s, axis[2] * s, half.cos()]
}

fn quat_mul(a: [f32; 4], b: [f32; 4]) -> [f32; 4] {
    [
        a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1],
        a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0],
        a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3],
        a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2],
    ]
}

fn quat_normalize(q: [f32; 4]) -> [f32; 4] {
    let len = (q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3])
        .sqrt()
        .max(1e-6);
    [q[0] / len, q[1] / len, q[2] / len, q[3] / len]
}

fn preset_file(path: &Path, preset: i32) -> Option<PathBuf> {
    let files = ["gray_white.wgsl", "white_color.wgsl", "white_black.wgsl"];
    let dir = Path::new("shaders/materials/terrazzo");
    let current = path.canonicalize().ok()?;
    let matches = |p: PathBuf| p.canonicalize().as_ref().ok() == Some(&current);
    if matches(PREVIEW.into()) || files.iter().any(|f| matches(dir.join(f))) {
        Some(dir.join(files.get(preset as usize)?))
    } else {
        None
    }
}

struct App {
    scene: Scene,
    reload_flag: Arc<AtomicBool>,
    window: Option<Arc<Window>>,
    renderer: Option<Renderer>,
    uniforms: Uniforms,
    last_frame: Instant,
    paused: bool,
    mouse_pressed: bool,
    last_cursor: (f32, f32),
    drag_offset: (f32, f32),
    drag_quat: [f32; 4],
    preset: Option<i32>,
    minimized: bool,
    _watcher: Option<notify::RecommendedWatcher>,
}

impl App {
    fn new(scene: Scene) -> Self {
        let reload_flag = Arc::new(AtomicBool::new(false));

        Self {
            scene,
            reload_flag,
            window: None,
            renderer: None,
            uniforms: Uniforms::default(),
            last_frame: Instant::now(),
            paused: false,
            mouse_pressed: false,
            last_cursor: (0.0, 0.0),
            drag_offset: (0.0, 0.0),
            drag_quat: [0.0, 0.0, 0.0, 1.0],
            preset: None,
            minimized: false,
            _watcher: None,
        }
    }

    fn watch(&mut self, paths: HashSet<PathBuf>) -> notify::Result<()> {
        let dirs: HashSet<_> = paths
            .iter()
            .filter_map(|p| p.parent().map(Path::to_path_buf))
            .collect();
        let flag = self.reload_flag.clone();
        let window = self.window.as_ref().unwrap().clone();
        let mut watcher =
            notify::recommended_watcher(move |event: notify::Result<notify::Event>| {
                let Ok(event) = event else { return };
                if !matches!(event.kind, EventKind::Access(_))
                    && event.paths.iter().any(|p| {
                        paths.contains(p) || p.canonicalize().is_ok_and(|p| paths.contains(&p))
                    })
                {
                    flag.store(true, Ordering::Release);
                    window.request_redraw();
                }
            })?;
        for dir in dirs {
            watcher.watch(&dir, RecursiveMode::NonRecursive)?;
        }
        self._watcher = Some(watcher);
        Ok(())
    }

    fn load(&mut self, scene: Scene, preset: Option<i32>) {
        let mut paths = HashSet::new();
        let result = scene.load(&mut paths).and_then(|source| {
            self.renderer
                .as_mut()
                .unwrap()
                .reload(&source, preset, &self.uniforms)
        });
        if let Err(err) = result {
            eprintln!("[Shader Error] {scene:?}: {err}");
            if self.scene != scene {
                return;
            }
        } else {
            self.window
                .as_ref()
                .unwrap()
                .set_title(&format!("wgpu Shader Playground - {}", scene.display()));
            self.scene = scene;
            self.preset = preset;
            println!("[Reload] {:?} preset={preset:?}", self.scene);
        }
        if let Err(err) = self.watch(paths) {
            eprintln!("[Watcher] {err}");
        }
        self.last_frame = Instant::now();
    }

    fn try_reload_shader(&mut self) {
        self.load(self.scene.clone(), self.preset);
    }

    fn switch_preset(&mut self, preset: i32) {
        if self
            .renderer
            .as_ref()
            .and_then(|r| r.material.as_ref())
            .is_some_and(|m| m.has_presets)
        {
            self.load(self.scene.clone(), Some(preset));
        } else {
            let (Scene::File(path) | Scene::Preview(path)) = &self.scene;
            if let Some(path) = preset_file(path, preset) {
                self.load(Scene::Preview(path), None);
            }
        }
    }
}

impl ApplicationHandler for App {
    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.window.is_some() {
            return;
        }

        let title = format!("wgpu Shader Playground - {}", self.scene.display());
        let attrs = Window::default_attributes()
            .with_title(title)
            .with_inner_size(LogicalSize::new(1280.0, 720.0));

        let window = Arc::new(
            event_loop
                .create_window(attrs)
                .expect("Failed to create window"),
        );

        let renderer = pollster::block_on(Renderer::new(Arc::clone(&window)));
        let size = renderer.size();
        self.minimized = size.width == 0 || size.height == 0;
        self.uniforms.resolution = [size.width.max(1) as f32, size.height.max(1) as f32];
        self.last_frame = Instant::now();

        window.request_redraw();
        self.window = Some(window);
        self.renderer = Some(renderer);
        self.try_reload_shader();
    }

    fn window_event(
        &mut self,
        event_loop: &ActiveEventLoop,
        _window_id: WindowId,
        event: WindowEvent,
    ) {
        match event {
            WindowEvent::CloseRequested => event_loop.exit(),
            WindowEvent::Resized(new_size) => {
                self.minimized = new_size.width == 0 || new_size.height == 0;
                if self.minimized {
                    return;
                }
                self.last_frame = Instant::now();
                if let Some(renderer) = self.renderer.as_mut() {
                    renderer.resize(new_size);
                    self.uniforms.resolution = [new_size.width as f32, new_size.height as f32];
                }
            }
            WindowEvent::CursorMoved { position, .. } => {
                let x = position.x as f32;
                let y = position.y as f32;
                if self.mouse_pressed {
                    let dx = x - self.last_cursor.0;
                    let dy = y - self.last_cursor.1;
                    let [width, height] = self.uniforms.resolution;
                    let short_side = width.min(height).max(1.0);
                    let zoom = self.uniforms.zoom.max(0.45);

                    // 3D 场景环绕相机（缩放越大/越近，拖动越慢越稳）
                    let orbit_gain = zoom.clamp(0.45, 2.5);
                    self.drag_offset.0 += dx * orbit_gain;
                    self.drag_offset.1 += dy * orbit_gain;

                    // Match the preview camera distance in units of the shared half-size.
                    let distance = if self.uniforms.preview_flags & 1 != 0 {
                        4.3
                    } else {
                        2.75
                    };
                    let front_dist = (distance * zoom - 1.0).max(0.18);
                    let rad_per_px = (2.0 / short_side) * (front_dist / 2.1);
                    let q_y = quat_from_axis_angle([0.0, 1.0, 0.0], -dx * rad_per_px);
                    let q_x = quat_from_axis_angle([1.0, 0.0, 0.0], -dy * rad_per_px);
                    // 右乘屏幕空间增量四元数：无万向锁，任意 360° 翻滚拖动方向始终与屏幕一致
                    self.drag_quat = quat_normalize(quat_mul(self.drag_quat, quat_mul(q_y, q_x)));
                }
                self.last_cursor = (x, y);
                self.uniforms.mouse[0] = x;
                self.uniforms.mouse[1] = y;
                self.uniforms.mouse[2] = self.drag_offset.0;
                self.uniforms.mouse[3] = self.drag_offset.1;
                self.uniforms.quat = self.drag_quat;
                if !self.mouse_pressed
                    && self
                        .renderer
                        .as_ref()
                        .and_then(|r| r.material.as_ref())
                        .is_some_and(|m| !m.animated)
                {
                    return;
                }
            }
            WindowEvent::MouseInput {
                state,
                button: MouseButton::Left,
                ..
            } => {
                self.mouse_pressed = state == ElementState::Pressed;
                self.last_cursor = (self.uniforms.mouse[0], self.uniforms.mouse[1]);
            }
            WindowEvent::MouseWheel { delta, .. } => {
                let scroll = match delta {
                    MouseScrollDelta::LineDelta(_, y) => y,
                    MouseScrollDelta::PixelDelta(pos) => (pos.y / 60.0) as f32,
                };
                self.uniforms.zoom = (self.uniforms.zoom * (1.0 - scroll * 0.12)).clamp(0.45, 3.0);
            }
            WindowEvent::KeyboardInput { event, .. }
                if event.state == ElementState::Pressed && !event.repeat =>
            {
                if let PhysicalKey::Code(code) = event.physical_key {
                    match code {
                        KeyCode::Escape => event_loop.exit(),
                        KeyCode::Space => {
                            self.paused = !self.paused;
                            self.last_frame = Instant::now();
                            println!(
                                "[Control] {}",
                                if self.paused { "Paused" } else { "Resumed" }
                            );
                        }
                        KeyCode::KeyR => {
                            self.uniforms.material_scale = 1.0;
                            self.last_frame = Instant::now();
                            self.uniforms.time = 0.0;
                            self.uniforms.frame = 0;
                            self.drag_offset = (0.0, 0.0);
                            self.drag_quat = [0.0, 0.0, 0.0, 1.0];
                            self.uniforms.mouse[2] = 0.0;
                            self.uniforms.mouse[3] = 0.0;
                            self.uniforms.zoom = 1.0;
                            self.uniforms.quat = self.drag_quat;
                            println!("[Control] Time, frame & camera reset");
                        }
                        KeyCode::KeyG => self.uniforms.preview_flags ^= 1,
                        KeyCode::KeyL => {
                            let flags = &mut self.uniforms.preview_flags;
                            let rig = ((*flags >> 8) + 1) % 3;
                            *flags = (*flags & 1) | (rig << 8);
                            println!("[Light] {}", ["studio", "neutral", "raking"][rig as usize]);
                        }
                        KeyCode::Equal | KeyCode::NumpadAdd => {
                            self.uniforms.material_scale =
                                (self.uniforms.material_scale * 1.25).min(16.0)
                        }
                        KeyCode::Minus | KeyCode::NumpadSubtract => {
                            self.uniforms.material_scale =
                                (self.uniforms.material_scale / 1.25).max(0.0625)
                        }
                        KeyCode::Digit1 => self.switch_preset(0),
                        KeyCode::Digit2 => self.switch_preset(1),
                        KeyCode::Digit3 => self.switch_preset(2),
                        KeyCode::F5 => {
                            self.try_reload_shader();
                        }
                        _ => {}
                    }
                }
            }
            WindowEvent::RedrawRequested => {
                if self.minimized {
                    return;
                }
                if self.reload_flag.swap(false, Ordering::SeqCst) {
                    self.try_reload_shader();
                }

                let now = Instant::now();
                let dt = (now - self.last_frame).as_secs_f32();
                self.last_frame = now;

                if !self.paused {
                    self.uniforms.delta_time = dt;
                    self.uniforms.time += dt;
                    self.uniforms.frame = self.uniforms.frame.wrapping_add(1);
                } else {
                    self.uniforms.delta_time = 0.0;
                }

                if let Some(renderer) = self.renderer.as_mut() {
                    match renderer.render(&self.uniforms) {
                        Ok(()) => {
                            if self.paused
                                || !renderer.material.as_ref().is_some_and(|m| m.animated)
                            {
                                return;
                            }
                        }
                        Err(wgpu::SurfaceError::Lost | wgpu::SurfaceError::Outdated) => {
                            let size = renderer.size();
                            renderer.resize(size);
                        }
                        Err(wgpu::SurfaceError::OutOfMemory) => event_loop.exit(),
                        Err(wgpu::SurfaceError::Timeout) => {}
                        Err(wgpu::SurfaceError::Other) => return,
                    }
                }
            }
            _ => return,
        }
        if let Some(window) = &self.window {
            window.request_redraw();
        }
    }
}

fn main() {
    env_logger::init();

    let scene = Scene::parse(&mut std::env::args().skip(1)).expect("Invalid scene");

    let event_loop = EventLoop::new().expect("Failed to create event loop");
    event_loop.set_control_flow(ControlFlow::Wait);

    let mut app = App::new(scene);
    event_loop.run_app(&mut app).expect("Event loop error");
}

#[test]
fn preset_keys_only_switch_terrazzo_files() {
    let second = preset_file(Path::new(PREVIEW), 1).unwrap();
    assert_eq!(
        second,
        Path::new("shaders/materials/terrazzo/white_color.wgsl")
    );
    assert!(
        preset_file(&second, 2)
            .unwrap()
            .ends_with("white_black.wgsl")
    );
    assert!(preset_file(Path::new("shaders/materials/fabric/jersey_cloth.wgsl"), 1).is_none());
}
