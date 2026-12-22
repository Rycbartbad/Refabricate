use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

pub const PREVIEW: &str = "shaders/scenes/preview.wgsl";

#[derive(Clone, Debug, PartialEq)]
pub enum Scene {
    File(PathBuf),
    Preview(PathBuf),
}

impl Scene {
    pub fn parse(args: &mut impl Iterator<Item = String>) -> Result<Self, String> {
        match args.next().as_deref() {
            None => Ok(Self::File(PREVIEW.into())),
            Some("--material") => args
                .next()
                .map(|s| Self::Preview(s.into()))
                .ok_or_else(|| "Expected a material path after --material".into()),
            Some(path) => Ok(Self::File(path.into())),
        }
    }

    pub fn display(&self) -> std::path::Display<'_> {
        match self {
            Self::File(p) | Self::Preview(p) => p.display(),
        }
    }

    pub fn load(&self, dependencies: &mut HashSet<PathBuf>) -> Result<String, String> {
        dependencies.clear();
        let (path, material) = match self {
            Self::File(path) => (path.as_path(), None),
            Self::Preview(material) => (Path::new(PREVIEW), Some(material.as_path())),
        };
        expand_file(path, dependencies, &mut Vec::new(), material)
    }
}

/// 读取并递归展开 WGSL 文件中的 `// #include "relative/path.wgsl"` 指令。
/// 自动去重（等价于 `#pragma once`），支持相对于当前文件目录或 `shaders/` 目录解析。
pub fn load_wgsl_with_includes(path: &Path) -> Result<String, String> {
    expand_file(path, &mut HashSet::new(), &mut Vec::new(), None)
}

fn expand_file(
    path: &Path,
    visited: &mut HashSet<PathBuf>,
    stack: &mut Vec<PathBuf>,
    material: Option<&Path>,
) -> Result<String, String> {
    let canonical = fs::canonicalize(path).unwrap_or_else(|_| {
        // A file can disappear briefly during an editor's atomic save.
        match (
            path.parent().and_then(|dir| dir.canonicalize().ok()),
            path.file_name(),
        ) {
            (Some(dir), Some(name)) => dir.join(name),
            _ => std::path::absolute(path).unwrap_or_else(|_| path.to_path_buf()),
        }
    });
    if stack.contains(&canonical) {
        return Err(format!("Circular include: {stack:?} -> {path:?}"));
    }
    if stack.len() >= 64 {
        return Err(format!("Include nesting exceeds 64 files at {path:?}"));
    }
    if !visited.insert(canonical.clone()) {
        return Ok(String::new());
    }
    stack.push(canonical);

    let source =
        fs::read_to_string(path).map_err(|e| format!("Failed to read shader {:?}: {e}", path))?;

    let base_dir = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));

    let mut out = String::with_capacity(source.len());
    for line in source.lines() {
        let slot = parse_directive(line, "#material");
        if let Some(inc_rel) = slot.or_else(|| parse_directive(line, "#include")) {
            let candidate = base_dir.join(inc_rel);
            let resolved = if candidate.is_file() {
                candidate
            } else {
                Path::new("shaders").join(inc_rel)
            };
            let target = slot.and(material).unwrap_or(&resolved);
            let expanded = expand_file(target, visited, stack, None)?;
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

    stack.pop();
    Ok(out)
}

fn parse_directive<'a>(line: &'a str, directive: &str) -> Option<&'a str> {
    let rest = line
        .trim()
        .strip_prefix("//")?
        .trim_start()
        .strip_prefix(directive)?;
    if !rest.starts_with(char::is_whitespace) {
        return None;
    }
    let rest = rest.trim();
    let path = rest.strip_prefix('"')?.strip_suffix('"')?;
    (!path.is_empty() && !path.contains('"')).then_some(path)
}

#[test]
fn handles_relative_includes_duplicates_and_cycles() {
    let dir = std::env::temp_dir().join(format!("shader-includes-{}", std::process::id()));
    fs::create_dir(&dir).unwrap();
    let root = dir.join("root.wgsl");
    let child = dir.join("child.wgsl");
    fs::write(
        &root,
        "//   #include  \"child.wgsl\"\n//#include \"./child.wgsl\"",
    )
    .unwrap();
    fs::write(&child, "const VALUE = 1;").unwrap();
    let mut files = HashSet::new();
    let source = Scene::File(root.clone()).load(&mut files).unwrap();
    assert_eq!(source.matches("const VALUE").count(), 1);
    assert_eq!(files.len(), 2);
    fs::write(&child, "// #include \"root.wgsl\"").unwrap();
    assert!(
        load_wgsl_with_includes(&root)
            .unwrap_err()
            .contains("Circular include")
    );
    fs::remove_file(root).unwrap();
    fs::remove_file(child).unwrap();
    fs::remove_dir(dir).unwrap();
}
