"""Validate WGSL shaders against real Chromium WebGPU (Dawn/Tint).

Expands `// #include "..."` directives identically to the native Rust host and
the live gallery, then compiles every shader module and render pipeline inside
headless Chrome/Edge WebGPU so strict W3C WGSL errors (which Naga may permit)
are caught locally and in CI.
"""

from __future__ import annotations

import argparse
import http.server
import json
import os
import pathlib
import re
import shutil
import socketserver
import subprocess
import sys
import tempfile
import threading

INCLUDE_RE = re.compile(r'^\s*//\s*#(include|material)\s+"([^"]+)"\s*$')
REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
SHADERS_ROOT = REPO_ROOT / "shaders"
PREVIEW = SHADERS_ROOT / "scenes/preview.wgsl"


def is_material(path: pathlib.Path) -> bool:
    return path.resolve().is_relative_to(SHADERS_ROOT / "materials") and not path.name.startswith("_")


def expand_wgsl(
    path: pathlib.Path,
    visited: set[pathlib.Path] | None = None,
    stack: list[pathlib.Path] | None = None,
    material: pathlib.Path | None = None,
) -> tuple[str, list[tuple[str, int]]]:
    """Return expanded WGSL text and a 1-indexed source-map `(rel_file, line)`."""
    if visited is None:
        visited = set()
    if stack is None:
        stack = []

    resolved = path.resolve()
    if resolved in stack:
        cycle = " -> ".join(str(p) for p in stack + [resolved])
        raise ValueError(f"Circular include detected: {cycle}")
    if not resolved.is_file():
        raise FileNotFoundError(f"Missing shader/include file: {path}")
    if resolved in visited:
        return "", []
    if len(stack) >= 64:
        raise ValueError(f"Include nesting exceeds 64 files at {path}")
    visited.add(resolved)

    try:
        rel_display = resolved.relative_to(REPO_ROOT).as_posix()
    except ValueError:
        rel_display = str(resolved)

    out_lines: list[str] = []
    source_map: list[tuple[str, int]] = []
    text = resolved.read_text(encoding="utf-8")

    for lineno, line in enumerate(text.splitlines(), 1):
        m = INCLUDE_RE.match(line)
        if m:
            directive, inc_rel = m.groups()
            candidate = resolved.parent / inc_rel
            target = candidate if candidate.is_file() else (SHADERS_ROOT / inc_rel)
            if directive == "material" and material is not None:
                target = material
            inc_text, inc_map = expand_wgsl(target, visited, stack + [resolved])
            if inc_text:
                out_lines.extend(inc_text.splitlines())
                source_map.extend(inc_map)
        else:
            out_lines.append(line)
            source_map.append((rel_display, lineno))

    return "\n".join(out_lines) + "\n", source_map


def find_browser(explicit: str | None) -> str:
    if explicit:
        if pathlib.Path(explicit).is_file() or shutil.which(explicit):
            return explicit
        raise FileNotFoundError(f"Browser not found: {explicit}")

    env_bin = os.environ.get("CHROME_BIN") or os.environ.get("WEBGPU_BROWSER")
    if env_bin and (pathlib.Path(env_bin).is_file() or shutil.which(env_bin)):
        return env_bin

    candidates: list[str] = []
    if sys.platform == "win32":
        local_app = os.environ.get("LOCALAPPDATA", "")
        candidates.extend([
            "chrome",
            "msedge",
            "chromium",
            r"C:\Program Files\Google\Chrome\Application\chrome.exe",
            r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
            str(pathlib.Path(local_app) / r"Google\Chrome\Application\chrome.exe") if local_app else "",
            r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
            r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        ])
    elif sys.platform == "darwin":
        candidates.extend([
            "google-chrome",
            "chromium",
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
        ])
    else:
        candidates.extend([
            "google-chrome",
            "google-chrome-stable",
            "chromium",
            "chromium-browser",
            "microsoft-edge",
        ])

    for cand in candidates:
        if not cand:
            continue
        found = shutil.which(cand)
        if found:
            return found
        if pathlib.Path(cand).is_file():
            return cand

    raise FileNotFoundError(
        "No Chromium-based browser (Chrome / Edge / Chromium) found. "
        "Pass --browser <path> or set CHROME_BIN."
    )


def build_harness_html(payload: list[dict]) -> str:
    payload_json = json.dumps(payload, ensure_ascii=False)
    return f"""<!doctype html>
<html>
<body>
<script>
const SHADERS = {payload_json};

async function sendReport(obj) {{
  await fetch("/report", {{
    method: "POST",
    headers: {{ "Content-Type": "application/json" }},
    body: JSON.stringify(obj),
  }});
}}

(async () => {{
  try {{
    if (!navigator.gpu) {{
      await sendReport({{ fatal: "navigator.gpu is unavailable in this browser session." }});
      return;
    }}
    let adapter = await navigator.gpu.requestAdapter();
    if (!adapter) {{
      adapter = await navigator.gpu.requestAdapter({{ forceFallbackAdapter: true }});
    }}
    if (!adapter) {{
      await sendReport({{ fatal: "navigator.gpu.requestAdapter() returned null." }});
      return;
    }}

    const device = await adapter.requestDevice();
    const adapterInfo = adapter.info
      ? `${{adapter.info.vendor || ""}} ${{adapter.info.architecture || ""}} ${{adapter.info.device || ""}}`.trim()
      : "unknown";
    const results = [];

    for (const item of SHADERS) {{
      const mod = device.createShaderModule({{ label: item.name, code: item.code }});
      const info = await mod.getCompilationInfo();
      const messages = info.messages.map(m => ({{
        type: m.type,
        line: m.lineNum,
        col: m.linePos,
        message: m.message,
      }}));
      const hasError = messages.some(m => m.type === "error");

      let bakeError = null;
      let mainError = null;

      if (!hasError && item.has_vs && item.has_fs) {{
        if (item.has_bake) {{
          const targets = item.is_mrt
            ? [{{ format: "rgba8unorm" }}, {{ format: "rgba8unorm" }}, {{ format: "rgba8unorm" }}]
            : [{{ format: "rgba8unorm" }}];
          try {{
            await device.createRenderPipelineAsync({{
              layout: "auto",
              vertex: {{ module: mod, entryPoint: "vs_main" }},
              fragment: {{ module: mod, entryPoint: "fs_bake", targets }},
              primitive: {{ topology: "triangle-list" }},
            }});
          }} catch (e) {{
            bakeError = String(e);
          }}
        }}

        try {{
          await device.createRenderPipelineAsync({{
            layout: "auto",
            vertex: {{ module: mod, entryPoint: "vs_main" }},
            fragment: {{
              module: mod,
              entryPoint: "fs_main",
              targets: [{{ format: "bgra8unorm-srgb" }}],
            }},
            primitive: {{ topology: "triangle-list" }},
          }});
        }} catch (e) {{
          mainError = String(e);
        }}
      }}

      results.push({{
        name: item.name,
        messages,
        bakeError,
        mainError,
      }});
    }}

    await sendReport({{ adapter: adapterInfo, results }});
  }} catch (e) {{
    await sendReport({{ fatal: String(e && e.stack ? e.stack : e) }});
  }}
}})();
</script>
</body>
</html>
"""


def _run_browser_once(
    browser: str,
    html_bytes: bytes,
    extra_flags: list[str],
    extra_env: dict[str, str] | None,
    timeout_sec: int,
) -> tuple[dict, str]:
    done = threading.Event()
    holder: dict[str, dict] = {}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html_bytes)))
            self.end_headers()
            self.wfile.write(html_bytes)

        def do_POST(self) -> None:
            length = int(self.headers.get("Content-Length", "0"))
            body = self.rfile.read(length).decode("utf-8")
            holder["report"] = json.loads(body)
            self.send_response(200)
            self.end_headers()
            done.set()

        def log_message(self, *args) -> None:
            pass

    with tempfile.TemporaryDirectory(
        prefix="refabricate_webgpu_", ignore_cleanup_errors=True
    ) as profile_dir:
        with socketserver.TCPServer(("127.0.0.1", 0), Handler) as httpd:
            port = httpd.server_address[1]
            server_thread = threading.Thread(target=httpd.serve_forever, daemon=True)
            server_thread.start()

            cmd = [
                browser,
                "--headless=new",
                f"--user-data-dir={profile_dir}",
                "--no-first-run",
                "--no-default-browser-check",
                "--disable-gpu-sandbox",
                "--enable-unsafe-webgpu",
                "--ignore-gpu-blocklist",
                *extra_flags,
                f"http://127.0.0.1:{port}/",
            ]

            env = os.environ.copy()
            if extra_env:
                env.update(extra_env)

            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
                text=True,
                encoding="utf-8",
                errors="replace",
            )
            finished = done.wait(timeout=timeout_sec)
            proc.terminate()
            try:
                _, stderr = proc.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                _, stderr = proc.communicate()
            httpd.shutdown()

            if not finished or "report" not in holder:
                tail = (stderr or "")[-1200:]
                raise RuntimeError(
                    f"Timed out after {timeout_sec}s waiting for Chromium WebGPU report.\n"
                    f"Browser stderr tail:\n{tail}"
                )
            return holder["report"], (stderr or "")


def run_browser_validation(
    browser: str,
    payload: list[dict],
    use_swiftshader: bool,
    timeout_sec: int,
) -> dict:
    html_bytes = build_harness_html(payload).encode("utf-8")
    linux_base = [
        "--no-sandbox",
        "--disable-setuid-sandbox",
        "--disable-dev-shm-usage",
        "--enable-features=Vulkan",
        "--use-angle=vulkan",
        "--disable-vulkan-surface",
    ]

    attempts: list[tuple[str, list[str], dict[str, str] | None]] = []
    if sys.platform.startswith("linux") or use_swiftshader:
        swiftshader_flags = [
            *linux_base,
            "--enable-unsafe-swiftshader",
            "--use-vulkan=swiftshader",
            "--use-webgpu-adapter=swiftshader",
        ]
        attempts.append(("swiftshader", swiftshader_flags, None))
        if sys.platform.startswith("linux"):
            lvp_icd = "/usr/share/vulkan/icd.d/lvp_icd.x86_64.json"
            lvp_env = {"VK_ICD_FILENAMES": lvp_icd} if pathlib.Path(lvp_icd).is_file() else None
            attempts.append(("vulkan-lavapipe", linux_base, lvp_env))
    else:
        attempts.append(("default", [], None))

    last_report: dict = {}
    last_stderr = ""
    for mode, flags, env in attempts:
        report, stderr = _run_browser_once(browser, html_bytes, flags, env, timeout_sec)
        if "fatal" not in report:
            return report
        last_report = report
        last_stderr = stderr
        if len(attempts) > 1:
            print(f"  [retry] WebGPU backend '{mode}' unavailable ({report['fatal']}), trying next...")

    if last_stderr:
        last_report["stderr_tail"] = last_stderr[-1200:]
    return last_report


def collect_shaders(args_paths: list[str]) -> list[pathlib.Path]:
    if args_paths:
        files = [pathlib.Path(p) for p in args_paths]
    else:
        files = sorted(SHADERS_ROOT.rglob("*.wgsl"))
    if not files:
        raise RuntimeError("No .wgsl files found to validate.")
    return files


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Validate WGSL shaders with Chromium WebGPU (Dawn/Tint)."
    )
    parser.add_argument("shaders", nargs="*", help="Specific .wgsl files to validate (default: all under shaders/)")
    parser.add_argument("--browser", default=None, help="Path to Chrome/Edge/Chromium binary")
    parser.add_argument(
        "--swiftshader",
        action="store_true",
        help="Force SwiftShader software Vulkan adapter (enabled automatically on Linux)",
    )
    parser.add_argument("--timeout", type=int, default=120, help="Timeout in seconds (default: 120)")
    args = parser.parse_args()

    browser = find_browser(args.browser)
    files = collect_shaders(args.shaders)

    payload: list[dict] = []
    source_maps: dict[str, tuple[list[tuple[str, int]], list[str]]] = {}

    variants = [(f, None) for f in files] + [(PREVIEW, f) for f in files if is_material(f)]
    for f, material in variants:
        code, smap = expand_wgsl(f, material=material)
        try:
            name = f.resolve().relative_to(REPO_ROOT).as_posix()
        except ValueError:
            name = str(f)
        if material:
            name += f" [{material.stem}]"
        has_vs = "fn vs_main" in code
        has_fs = "fn fs_main" in code
        has_bake = "fn fs_bake" in code
        is_mrt = has_bake and ("struct BakeOutput" in code)
        payload.append({
            "name": name,
            "code": code,
            "has_vs": has_vs,
            "has_fs": has_fs,
            "has_bake": has_bake,
            "is_mrt": is_mrt,
        })
        source_maps[name] = (smap, code.splitlines())

    print(f"Validating {len(payload)} WGSL shader(s) with Chromium WebGPU ({browser})...")
    report = run_browser_validation(browser, payload, args.swiftshader, args.timeout)

    if "fatal" in report:
        print(f"FATAL: {report['fatal']}", file=sys.stderr)
        if report.get("stderr_tail"):
            print(f"Browser stderr tail:\n{report['stderr_tail']}", file=sys.stderr)
        return 1

    print(f"WebGPU adapter: {report.get('adapter', 'unknown')}")

    failures = 0
    for res in report.get("results", []):
        name = res["name"]
        msgs = res.get("messages", [])
        bake_err = res.get("bakeError")
        main_err = res.get("mainError")
        errors = [m for m in msgs if m.get("type") == "error"]
        warnings = [m for m in msgs if m.get("type") == "warning"]

        failed = bool(errors or bake_err or main_err)
        status = "FAIL" if failed else "PASS"
        print(f"  [{status}] {name}")

        smap, expanded_lines = source_maps[name]
        for m in errors + warnings:
            ln = m.get("line", 0)
            col = m.get("col", 0)
            loc = f"expanded L{ln}:{col}"
            src_line = ""
            if 1 <= ln <= len(smap):
                orig_file, orig_ln = smap[ln - 1]
                loc = f"{orig_file}:{orig_ln}:{col} (expanded L{ln})"
                src_line = expanded_lines[ln - 1]
            print(f"    {m['type']} at {loc}: {m['message']}")
            if src_line:
                print(f"      > {src_line}")

        if bake_err:
            print(f"    fs_bake pipeline error: {bake_err}")
        if main_err:
            print(f"    fs_main pipeline error: {main_err}")

        if failed:
            failures += 1

    if failures:
        print(f"\nWebGPU WGSL validation failed: {failures}/{len(payload)} shader(s) had errors.", file=sys.stderr)
        return 1

    print(f"\nAll {len(payload)} WGSL shader(s) passed Chromium WebGPU (Tint) validation.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
