# SPDX-License-Identifier: GPL-3.0-or-later
"""Check how the achievement list, unlock banner and pause notice are wired up."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def read(name):
    return (ROOT / name).read_text(encoding="utf-8")


def body(text, start, end="\n    }\n"):
    return text.split(start, 1)[1].split(end, 1)[0]


folder = "App/RetroAchievements/"
manager = read(folder + "RetroAchievementsManager.swift")
overlay = read(folder + "GameAchievementsOverlayView.swift")
badge = read(folder + "AchievementBadge.swift")
toast = read(folder + "AchievementToastView.swift")
screen = read("App/GameScreen.swift")
bridge = read("Native/RetroAchievements/ClawRAClient.mm")

# The list refreshes on load, on every unlock and when the menu or page opens.
assert "refreshAchievements()" in body(manager, "private func handleUnlock(")
assert "refreshAchievements()" in body(manager, "func attachGame(")
assert "activeAchievements = []" in body(manager, "func detachGame()")
assert "RetroAchievementsManager.shared.refreshAchievements()" in read("App/GameUtilitiesOverlay.swift")
assert ".onAppear { manager.refreshAchievements() }" in overlay
assert "Task.detached" in body(manager, "func refreshAchievements()"), "never read the list on the main thread"
assert "LazyVStack" in overlay

# The game cannot be unloaded while its list is being read.
for function, call in (
    ("bool ClawRAEnumerateAchievements(", "ForEach("),
    ("void ClawRAEnumerateUnlockedAchievements(", "ForEach("),
    ("void ClawRALogout(", "rc_client_logout("),
    ("void ClawRALoadGame(", "rc_client_begin_identify_and_load_game("),
    ("void ClawRAUnloadGame(", "rc_client_unload_game("),
):
    code = body(bridge, function, "\n}\n")
    assert 0 <= code.find("gameLock(g_loadedGameMutex)") < code.index(call), function

# One badge loader for the list, the recent page and the banner.
assert "actor AchievementBadgeLoader" in badge and "diskCapacity" in badge
for view in (overlay, toast, read(folder + "RetroAchievementsSettingsView.swift")):
    assert "AchievementBadgeView(url:" in view and "URLSession" not in view

# The banner is centered, and the FPS readout fades out behind it.
assert ".frame(maxWidth: .infinity, alignment: .center)" in toast and ".trailing" not in toast
fade = body(screen, "private func fadePerformanceHUD(")
assert "performanceHUD.alpha = hidden ? 0 : 1" in fade and "!displayRoute.usesTV" in fade
assert "$activeToast" in screen and "fadePerformanceHUD(behindToast: shown)" in screen

# The resume notice stays hidden for as long as the pause menu is up.
assert "|| menuHost != nil" in body(screen, "private func layoutPauseNotice(", "guard ")
assert "didSet { viewIfLoaded?.setNeedsLayout() }" in body(screen, "private var menuHost: GameMenuHost?")

# Nesting every pause menu piece in one type overflowed the stack.
overlay = read("App/GameUtilitiesOverlay.swift")
pieces = overlay[overlay.index("private func menu(wide:"):overlay.index("private extension View")]
assert "some View" not in pieces, "pause menu pieces must return AnyView"

print("Achievement screen checks passed.")
