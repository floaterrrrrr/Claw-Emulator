#!/usr/bin/env python3
"""Load and save 1.3.0 save-state RAM with the production serialize method."""
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / "ThirdParty/Cytrus"


def main():
    source = (CORE / "core/memory.cpp").read_text(encoding="utf-8")
    implementation = source[source.index("class MemorySystem::Impl {"):]
    start = implementation.index("    template <class Archive>\n    void serialize(")
    method = implementation[start:implementation.index("\n    }\n", start) + 7]
    header = (CORE / "include/core/memory.h").read_text(encoding="utf-8")
    sizes = []
    for name in ("VRAM_SIZE", "FCRAM_SIZE", "FCRAM_N3DS_SIZE", "N3DS_EXTRA_RAM_SIZE", "DSP_RAM_SIZE"):
        value = re.search(rf"^\s*{name} = (0x[0-9A-Fa-f]+),", header, re.MULTILINE)
        assert value, f"core/memory.h no longer defines {name}"
        sizes.append(f"-DCLAW_{name}={value.group(1)}")
    with tempfile.TemporaryDirectory(prefix="claw-guest-ram-") as directory:
        (Path(directory) / "guest_ram_state_method.inc").write_text(method, encoding="utf-8")
        binary = Path(directory) / ("tests.exe" if os.name == "nt" else "tests")
        subprocess.run([os.environ.get("CXX", "c++"), "-std=c++20", "-O2", "-Wall", "-Wextra",
                        "-Werror", "-Wno-unused-parameter", *sizes, f"-I{directory}",
                        "-IThirdParty/Cytrus/include", "Tests/guest_ram_state_tests.cpp",
                        "-o", str(binary)], cwd=ROOT, check=True)
        subprocess.run([str(binary)], cwd=ROOT, check=True, timeout=120)


if __name__ == "__main__":
    main()
