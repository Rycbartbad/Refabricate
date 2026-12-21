mod renderer;
mod wgsl_include;

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

use notify::{EventKind, RecursiveMode, Watcher};
use renderer::{Renderer, Uniforms};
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
    let len = (q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]).sqrt().max(1e-6);
    [q[0] / len, q[1] / len, q[2] / len, q[3] / len]
}

fn patch_preset_const(source: &str, preset: i32) -> String {
    let key = "const PRESET: i32 = ";
    if let Some(start) = source.find(key) {
        let after_key = start + key.len();
        if let Some(rel_end) = source[after_key..].find(';') {
            let mut out = String::with_capacity(source.len());
            out.push_str(&source[..after_key]);
            out.push_str(&preset.to_string());
            out.push_str(&source[after_key + rel_end..]);
            return out;
        }
    }
    source.to_string()
}

fn preset_label(preset: i32) -> &'static str {
    match preset {
        1 => "terrazzo_white_color (白底彩石)",
        2 => "terrazzo_white_black (白底黑石)",
        _ => "terrazzo_gray_white (灰底白石)",
    }
}

struct App {
    shader_path: PathBuf,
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
    preset: i32,
    _watcher: Option<notify::RecommendedWatcher>,
}

impl App {
    fn new(shader_path: PathBuf) -> Self {
        let reload_flag = Arc::new(AtomicBool::new(false));
        let watcher = Self::setup_watcher(&shader_path, Arc::clone(&reload_flag));

        Self {
            shader_path,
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
            preset: 0,
            _watcher: watcher,
        }
    }

    fn setup_watcher(
        shader_path: &PathBuf,
        reload_flag: Arc<AtomicBool>,
    ) -> Option<notify::RecommendedWatcher> {
        let watch_dir = shader_path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| std::path::Path::new("."))
            .to_path_buf();

        let target_name = shader_path.file_name().map(|n| n.to_os_string());

        let mut watcher =
            notify::recommended_watcher(move |res: Result<notify::Event, notify::Error>| {
                if let Ok(event) = res {
                    let is_modify = matches!(
                        event.kind,
                        EventKind::Modify(_) | EventKind::Create(_) | EventKind::Any
                    );
                    if !is_modify {
                        return;
                    }
                    let matches_file = target_name.as_ref().is_none_or(|name| {
                        event.paths.iter().any(|p| {
                            p.file_name() == Some(name)
                                || p.components().any(|c| c.as_os_str() == "core")
                        })
                    });
                    if matches_file {
                        reload_flag.store(true, Ordering::SeqCst);
                    }
                }
            })
            .ok()?;

        if let Err(e) = watcher.watch(&watch_dir, RecursiveMode::Recursive) {
            eprintln!("[Watcher Warning] Failed to watch {:?}: {e}", watch_dir);
            return None;
        }
        let core_dir = std::path::Path::new("shaders/core");
        if core_dir.exists() && core_dir != watch_dir {
            let _ = watcher.watch(core_dir, RecursiveMode::Recursive);
        }

        println!("[Watcher] Watching {:?}", shader_path);
        Some(watcher)
    }

    fn try_reload_shader(&mut self) {
        let Some(renderer) = self.renderer.as_mut() else {
            return;
        };

        match wgsl_include::load_wgsl_with_includes(&self.shader_path) {
            Ok(source) => {
                // Skip empty reads that can happen mid-save on Windows.
                if source.trim().is_empty() {
                    return;
                }
                let final_src = if source.contains("const PRESET: i32 = ") {
                    patch_preset_const(&source, self.preset)
                } else {
                    source
                };
                match renderer.reload_shader(&final_src) {
                    Ok(()) => {
                        println!("[Reload] Shader reloaded: {:?}", self.shader_path);
                    }
                    Err(err) => {
                        eprintln!("[Shader Error] Keeping previous pipeline:\n{err}");
                    }
                }
            }
            Err(err) => {
                eprintln!("[Read Error] {err}");
            }
        }
    }

    fn switch_preset(&mut self, preset: i32) {
        self.preset = preset;
        let Some(renderer) = self.renderer.as_mut() else {
            return;
        };

        if let Ok(source) = wgsl_include::load_wgsl_with_includes(&self.shader_path) {
            if source.contains("const PRESET: i32 = ") {
                let patched = patch_preset_const(&source, preset);
                match renderer.reload_shader(&patched) {
                    Ok(()) => println!("[Preset] {} (PRESET={preset})", preset_label(preset)),
                    Err(err) => eprintln!("[Shader Error] Preset switch failed:\n{err}"),
                }
                return;
            }
        }

        // 单材质球预览模式：按键 1/2/3 直接切换对应预设文件
        let target_path = match preset {
            1 => PathBuf::from("shaders/materials/terrazzo/white_color.wgsl"),
            2 => PathBuf::from("shaders/materials/terrazzo/white_black.wgsl"),
            _ => PathBuf::from("shaders/materials/terrazzo/gray_white.wgsl"),
        };
        if let Ok(source) = wgsl_include::load_wgsl_with_includes(&target_path) {
            match renderer.reload_shader(&source) {
                Ok(()) => println!("[Preset] {} -> {:?}", preset_label(preset), target_path),
                Err(err) => eprintln!("[Shader Error] Preset switch failed:\n{err}"),
            }
        }
    }
}

impl ApplicationHandler for App {
    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.window.is_some() {
            return;
        }

        let title = format!("wgpu Shader Playground - {}", self.shader_path.display());
        let attrs = Window::default_attributes()
            .with_title(title)
            .with_inner_size(LogicalSize::new(1280.0, 720.0));

        let window = Arc::new(
            event_loop
                .create_window(attrs)
                .expect("Failed to create window"),
        );

        let initial_source = wgsl_include::load_wgsl_with_includes(&self.shader_path).unwrap_or_else(|e| {
            eprintln!("[Read Error] {e}");
            String::new()
        });

        let renderer = pollster::block_on(Renderer::new(Arc::clone(&window), &initial_source));
        let size = renderer.size();
        self.uniforms.resolution = [size.width as f32, size.height as f32];
        self.last_frame = Instant::now();

        self.window = Some(window);
        self.renderer = Some(renderer);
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
                    let h = self.uniforms.resolution[1].max(1.0);
                    let zoom = self.uniforms.zoom.max(0.45);

                    // 3D 场景环绕相机（缩放越大/越近，拖动越慢越稳）
                    let orbit_gain = zoom.clamp(0.45, 2.5);
                    self.drag_offset.0 += dx * orbit_gain;
                    self.drag_offset.1 += dy * orbit_gain;

                    // 材质球四元数旋转：按当前缩放下的球面正面投影弧长严格 1:1 跟手
                    // d = 2.75 * zoom, r = 1.0, f = 2.1 => Δθ = (2 / H) * (d - r) / f
                    let front_dist = (2.75 * zoom - 1.0).max(0.18);
                    let rad_per_px = (2.0 / h) * (front_dist / 2.1);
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
            WindowEvent::KeyboardInput { event, .. } if event.state == ElementState::Pressed => {
                if let PhysicalKey::Code(code) = event.physical_key {
                    match code {
                        KeyCode::Escape => event_loop.exit(),
                        KeyCode::Space => {
                            self.paused = !self.paused;
                            println!("[Control] {}", if self.paused { "Paused" } else { "Resumed" });
                        }
                        KeyCode::KeyR => {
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
                    renderer.update_uniforms(&self.uniforms);
                    match renderer.render() {
                        Ok(()) => {}
                        Err(wgpu::SurfaceError::Lost | wgpu::SurfaceError::Outdated) => {
                            let size = renderer.size();
                            renderer.resize(size);
                        }
                        Err(wgpu::SurfaceError::OutOfMemory) => event_loop.exit(),
                        Err(wgpu::SurfaceError::Timeout) => {}
                        Err(wgpu::SurfaceError::Other) => {}
                    }
                }
            }
            _ => {}
        }
    }

    fn about_to_wait(&mut self, _event_loop: &ActiveEventLoop) {
        if let Some(window) = &self.window {
            window.request_redraw();
        }
    }
}

fn main() {
    env_logger::init();

    let shader_path = std::env::args()
        .nth(1)
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("shaders/main.wgsl"));

    let event_loop = EventLoop::new().expect("Failed to create event loop");
    event_loop.set_control_flow(ControlFlow::Poll);

    let mut app = App::new(shader_path);
    event_loop.run_app(&mut app).expect("Event loop error");
}
