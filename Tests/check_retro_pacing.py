# SPDX-License-Identifier: GPL-3.0-or-later
"""Check that the retro display host uses the pacing rules, and only for retro games."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
host = (ROOT / "Native/Retro/RetroCore.mm").read_text(encoding="utf-8")
screen = (ROOT / "App/GameScreen.swift").read_text(encoding="utf-8")

initialize = host.split("void initialize() {", 1)[1].split("void wait(", 1)[0]
rule = "if (dual) bottom.maximumDrawableCount = SecondScreenDrawables;"
assert rule in initialize, "DS must give its second screen a spare drawable"
assert initialize.index(rule) < initialize.index("produceVideo"), "before the first frame is drawn"

render = host.split("void renderFrame(", 1)[1].split("void suspendPresentation(", 1)[0]
assert "core->frameToPresent(presentedSequence)" in render, "frames must be chosen by the pacing rule"
assert "core->frame()" not in render, "always taking the newest frame brings the short dips back"

# The view shared with 3DS keeps its own setting.
assert screen.count("metalLayer.maximumDrawableCount = 2") == 1

print("Retro pacing checks passed.")
