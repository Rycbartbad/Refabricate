"""Validate WGSL includes and optionally publish a self-contained gallery."""

import json
import sys
from pathlib import Path

from validate_webgpu import PREVIEW, expand_wgsl, is_material
SHADERS_ROOT = Path("shaders")
MATERIALS_ROOT = SHADERS_ROOT / "materials"


def validate_all() -> list[Path]:
    files = sorted(SHADERS_ROOT.rglob("*.wgsl"))
    if not files:
        raise RuntimeError("No .wgsl files found under shaders/")
    for f in files:
        expand_wgsl(f)
    return files


def build_manifest(existing_images_dir: Path | None) -> list[dict]:
    assets = []
    for f in sorted(MATERIALS_ROOT.rglob("*.wgsl")):
        if not is_material(f):
            continue
        rel = f.relative_to(MATERIALS_ROOT)
        cat = rel.parts[0] if len(rel.parts) > 1 else "other"
        stem = f.stem
        img_name = f"{cat}_{stem}.webp"
        # Preserve legacy naming where terrazzo_gray_white.webp matches gray_white.wgsl, etc.
        if existing_images_dir:
            if (existing_images_dir / f"{stem}.webp").is_file():
                img_name = f"{stem}.webp"
            elif (existing_images_dir / f"{cat}_{stem}.webp").is_file():
                img_name = f"{cat}_{stem}.webp"
            else:
                img_name = ""
        title = f"{cat.title()} {stem.replace('_', ' ').title()}" if cat != "fabric" else stem.replace("_", " ").title()
        if stem == "lacquered_red_handrail":
            title = "Lacquered Red Handrail"
        elif stem == "glazed_wall_tile":
            title = "Glazed Wall Tile"
        elif stem == "matte_speckled_strip_tile":
            title = "Matte Speckled Strip Tile"
        elif stem == "hammered_black_paint":
            title = "Hammered Black Paint"
        assets.append({
            "id": len(assets),
            "title": title,
            "cat": cat,
            "img": f"images/{img_name}" if img_name else "",
            "src": f.as_posix(),
        })
    return assets


def main() -> int:
    files = validate_all()
    print(f"Validated {len(files)} WGSL shaders (all #include references OK).")

    if "--manifest" in sys.argv:
        idx = sys.argv.index("--manifest")
        out_path = Path(sys.argv[idx + 1])
        img_dir = None
        if "--images-dir" in sys.argv:
            img_dir = Path(sys.argv[sys.argv.index("--images-dir") + 1])
        manifest = build_manifest(img_dir)
        if "--bundle-dir" in sys.argv:
            bundle_dir = Path(sys.argv[sys.argv.index("--bundle-dir") + 1])
            for asset in manifest:
                source = Path(asset["src"])
                dest = bundle_dir / source.relative_to(MATERIALS_ROOT)
                dest.parent.mkdir(parents=True, exist_ok=True)
                code, _ = expand_wgsl(PREVIEW, material=source)
                dest.write_text(code, encoding="utf-8", newline="\n")
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"Wrote {len(manifest)} entries to {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
