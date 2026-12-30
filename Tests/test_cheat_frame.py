#!/usr/bin/env python3
"""Run the production cheat and VBlank methods against a small emulated clock."""
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / "ThirdParty/Cytrus"


def method(source, signature):
    start = source.index(signature)
    return source[start:source.index("\n}\n", start) + 3]


def main():
    cheats = (CORE / "core/cheats/cheats.cpp").read_text(encoding="utf-8")
    gpu = (CORE / "video_core/gpu.cpp").read_text(encoding="utf-8")
    header = (CORE / "include/video_core/gpu.h").read_text(encoding="utf-8")
    worker = (ROOT / "Native/ClawCore.mm").read_text(encoding="utf-8")
    assert "ApplyFrame()" not in worker, "The worker loop must not apply cheats on every slice"
    # Pausing must skip the only call that advances emulated time, and with it every VBlank.
    assert worker.index("if (paused) { wasPaused = true; continue; }") < worker.index("system.RunLoop()")
    interval = re.search(r"run_interval_ticks = ([\d']+);", cheats).group(1)
    frame = re.search(r"FRAME_TICKS = (\d+)", header).group(1)
    production = "namespace Cheats {\n" + "".join(method(cheats, name) for name in (
        "bool CheatEngine::HasActiveCheats", "void CheatEngine::ApplyFrame",
        "void CheatEngine::RunCallback")) + "}\nnamespace VideoCore {\n" + \
        method(gpu, "void GPU::VBlankCallback") + "}\n"
    with tempfile.TemporaryDirectory(prefix="claw-cheat-frame-") as directory:
        cpp = Path(directory) / "cheat_frame.cpp"
        cpp.write_text((ROOT / "Tests/cheat_frame_tests.cpp").read_text(encoding="utf-8") +
                       "\n" + production, encoding="utf-8")
        binary = Path(directory) / ("tests.exe" if os.name == "nt" else "tests")
        subprocess.run([os.environ.get("CXX", "c++"), "-std=c++20", "-O2", "-Wall", "-Wextra",
                        "-Werror", "-Wno-unused-parameter", f"-DCLAW_FRAME_TICKS={frame}",
                        f"-DCLAW_CHEAT_EVENT_TICKS={interval}", "-IThirdParty/Cytrus/include",
                        str(cpp), "-o", str(binary)], cwd=ROOT, check=True)
        subprocess.run([str(binary)], cwd=ROOT, check=True, timeout=30)


if __name__ == "__main__":
    main()
