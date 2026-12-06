#!/usr/bin/env python3
"""Render docs/source/*.md into GitHub-readable docs/*.md with docu.md."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile
import struct
from urllib.parse import urlsplit

FIGURE = re.compile(r"<!-- figure: ([a-z0-9-]+) \| (.+?) -->\n```(plantuml|puml|vega|vega-lite|echarts|infographic)\n.*?\n```", re.S)
LINK = re.compile(r"(!?\[[^\]\n]*\]\()([^\s)]+)(\))")


def rebase_links(text, source, output):
    """Keep local destinations correct when moving prose up from source/."""
    def replace(match):
        target = match[2]
        if target.startswith(("#", "/")) or urlsplit(target).scheme:
            return match[0]
        path, separator, anchor = target.partition("#")
        relative = os.path.relpath(source.parent / path, output.parent)
        return match[1] + Path(relative).as_posix() + separator + anchor + match[3]

    parts = re.split(r"(^```[^\n]*\n.*?^```[^\n]*$)", text, flags=re.M | re.S)
    return "".join(part if index % 2 else LINK.sub(replace, part)
                   for index, part in enumerate(parts))


def render(source):
    source = source.resolve()
    if source.parent.name != "source":
        raise ValueError("Expected a Markdown document inside a source/ directory")
    output = source.parent.parent / source.name
    images = output.parent / "images"
    text = source.read_text()
    figures = list(FIGURE.finditer(text))
    diagram_count = len(re.findall(r"^```(?:plantuml|puml|vega|vega-lite|echarts|infographic)\b", text, re.M))
    if diagram_count != len(figures):
        raise ValueError("Every diagram block needs a named figure marker")
    names = [figure[1] for figure in figures]
    if len(names) != len(set(names)):
        raise ValueError("Each figure needs a unique name")
    rendered = {}
    if figures:
        with tempfile.TemporaryDirectory(dir=os.environ.get("AGENT_TMPDIR")) as temp:
            assets = Path(temp) / "svg"
            subprocess.run(["documd", str(source), "--assets", str(assets),
                            "--kind", "diagrams", "--format", "svg"], check=True)
            png_assets = Path(temp) / "png"
            subprocess.run(["documd", str(source), "--assets", str(png_assets),
                            "--kind", "diagrams", "--format", "png"], check=True)
            files = sorted(assets.glob("*.svg"))
            png_files = sorted(png_assets.glob("*.png"))
            if len(files) != len(figures) or len(png_files) != len(figures):
                raise ValueError("Every diagram block needs a named figure marker")
            for name, asset, png_asset in zip(names, files, png_files):
                rendered[name, "svg"] = asset.read_bytes()
                width, height = struct.unpack(">II", png_asset.read_bytes()[16:24])
                size = f"{width}x{height}"
                png = Path(temp) / f"{name}.png"
                subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i",
                                f"color=c=white:s={size}", "-i", str(png_asset),
                                "-filter_complex", "[0:v][1:v]overlay=shortest=1:format=auto,format=rgb24",
                                "-frames:v", "1", str(png)], check=True)
                rendered[name, "png"] = png.read_bytes()
            images.mkdir(exist_ok=True)
            for (name, kind), data in rendered.items():
                (images / f"{name}.{kind}").write_bytes(data)

    # Rebase authored links before introducing output-relative figure links.
    text = rebase_links(text, source, output)
    text = FIGURE.sub(lambda m: f"![{m[2]}](images/{m[1]}.png)\n\n"
                      f"[Scalable SVG](images/{m[1]}.svg)", text)
    notice = f"<!-- Generated from source/{source.name} by make docs. Edit the source. -->\n"
    if text.startswith("---\n"):
        end = text.index("\n---\n", 4) + 5
        text = text[:end] + "\n" + notice + text[end:]
    else:
        text = notice + "\n" + text
    output.write_text(text)
    print(f"Rendered {source.name}: {len(figures)} figures → {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sources", nargs="*", type=Path)
    args = parser.parse_args()
    sources = args.sources or sorted((Path(__file__).resolve().parents[1] / "docs/source").glob("*.md"))
    for document in sources:
        render(document)
