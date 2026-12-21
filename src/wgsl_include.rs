use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

/// 读取并递归展开 WGSL 文件中的 `// #include "relative/path.wgsl"` 指令。
/// 自动去重（等价于 `#pragma once`），支持相对于当前文件目录或 `shaders/` 目录解析。
pub fn load_wgsl_with_includes(path: &Path) -> Result<String, String> {
    let mut visited = HashSet::new();
    expand_file(path, &mut visited, 0)
}

fn expand_file(path: &Path, visited: &mut HashSet<PathBuf>, depth: usize) -> Result<String, String> {
    if depth > 16 {
        return Err(format!("Include depth limit exceeded while loading {:?}", path));
    }

    let canonical = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    if !visited.insert(canonical) {
        return Ok(String::new());
    }

    let source = fs::read_to_string(path)
        .map_err(|e| format!("Failed to read shader {:?}: {e}", path))?;

    // Windows 保存瞬间可能读到空文件，直接透传交由调用方跳过
    if source.trim().is_empty() {
        return Ok(source);
    }

    let base_dir = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));

    let mut out = String::with_capacity(source.len());
    for line in source.lines() {
        if let Some(inc_rel) = parse_include_line(line) {
            let candidate = base_dir.join(inc_rel);
            let resolved = if candidate.exists() {
                candidate
            } else {
                Path::new("shaders").join(inc_rel)
            };
            let expanded = expand_file(&resolved, visited, depth + 1)?;
            if !expanded.is_empty() {
                out.push_str(&format!("// --- begin include: {inc_rel} ---\n"));
                out.push_str(&expanded);
                if !expanded.ends_with('\n') {
                    out.push('\n');
                }
                out.push_str(&format!("// --- end include: {inc_rel} ---\n"));
            }
        } else {
            out.push_str(line);
            out.push('\n');
        }
    }

    Ok(out)
}

fn parse_include_line(line: &str) -> Option<&str> {
    let trimmed = line.trim();
    let rest = trimmed
        .strip_prefix("// #include ")
        .or_else(|| trimmed.strip_prefix("//#include "))?;
    let rest = rest.trim();
    rest.strip_prefix('"')?.strip_suffix('"')
}
