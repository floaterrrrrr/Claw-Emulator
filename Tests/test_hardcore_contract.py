#!/usr/bin/env python3
"""Source contract: every save-state restore path honours Hardcore Mode."""

from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def require(condition, message):
    if not condition:
        raise SystemExit(f"Hardcore contract: {message}")


def body(source, signature):
    start = source.index(signature)
    opening = source.index("{", start + len(signature) - 1)
    depth = 0
    for index in range(opening, len(source)):
        depth += {"{": 1, "}": -1}.get(source[index], 0)
        if depth == 0:
            return source[opening:index + 1]
    raise SystemExit(f"Hardcore contract: unterminated {signature}")


screen = read("App/GameScreen.swift")
sources = {path.relative_to(ROOT).as_posix(): path.read_text(encoding="utf-8")
           for path in (ROOT / "App").rglob("*.swift")}

# One funnel: only GameScreen.requestState may reach the engine's restore.
callers = [name for name, text in sources.items() if "engine.restore(" in text]
require(callers == ["App/GameScreen.swift"], f"unexpected restore callers: {callers}")
require(screen.count("engine.restore(") == 1, "engine.restore must have one call site")
request = body(screen, "private func requestState(restore: Bool")
require(request.index("!hardcorePolicy.allowsStateLoading") < request.index("engine.restore("),
        "requestState must check Hardcore before restoring")
require("hardcorePolicy.allowsStateLoading" in body(screen, "private func confirmRestore("),
        "confirmRestore must refuse before prompting")

# Raw native restore calls stay behind GameEngine.
for symbol in ("ClawRetroState(", "Claw3DSLoadState("):
    users = [name for name, text in sources.items() if symbol in text]
    require(users == ["App/GameEngine.swift"], f"{symbol} used outside GameEngine: {users}")

# Launch: no explicit slot, auto-resume or Continue prompt in Hardcore.
boot = screen[screen.index("RetroAchievementsManager.shared.beginSession(hardcorePolicy)"):]
require(boot.index("if !hardcorePolicy.allowsStateLoading {") < boot.index("checkPreviousSession()"),
        "Hardcore must be decided before the previous-session prompt")
require("let launchSlot = hardcorePolicy.launchSlot(initialStateSlot)" in screen,
        "the launch slot must be filtered")
require("if let slot = initialStateSlot" not in screen, "unfiltered launch restore")
require("engine.blockStateLoading()" in screen, "native latch is not applied")
require(".launchSlot(request.slot)" in read("App/ClawApp.swift"), "library launches must be filtered")
require(len(re.findall(r"loadBlockedStatus: ", read("App/LibrarySavesView.swift"))) == 1,
        "the Saves tab must disable Load")
require(".disabled(model.stateLoadingBlocked)" in read("App/GameUtilitiesOverlay.swift"),
        "the in-game Load tile must be disabled")

runtime = body(read("Native/Retro/RetroRuntime.cpp"), "bool Runtime::state(int slot, bool restore)")
require("if (restore && restoreBlocked.load()) return false;" in runtime,
        "the runtime must reject blocked restores")
require(runtime.index("restoreBlocked") < runtime.index("request.store"),
        "the runtime check must precede queuing")

# Claw has no rewind or slow motion. Fail if either appears without review.
for name, text in sources.items():
    require(not re.search(r"(?i)\brewind|slow[ _]?motion", text), f"review rewind/slow motion in {name}")

print("Hardcore contract passed.")
