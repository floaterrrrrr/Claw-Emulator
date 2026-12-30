#!/usr/bin/env python3
"""Source contract: save backups are cleaned up without cutting off AirDrop."""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
library = (ROOT / "App/Library.swift").read_text(encoding="utf-8")
app = (ROOT / "App/ClawApp.swift").read_text(encoding="utf-8")

cleanup = library.split("static func removeSaveExports()", 1)[1].split("static func exportSaves()", 1)[0]
export = library.split("static func exportSaves()", 1)[1]
# Only backup archives in the temporary folder may ever be deleted.
assert "FileManager.default.temporaryDirectory" in cleanup
assert "hasPrefix(saveExportPrefix)" in cleanup and 'pathExtension == "zip"' in cleanup
# An earlier copy goes before the next one is made.
assert export.index("removeSaveExports()") < export.index("NSFileCoordinator()")
assert "coreDirectory" not in cleanup and "documents" not in cleanup
assert '"\\(saveExportPrefix)\\(UUID().uuidString).zip"' in export

launch = app.split("@main struct ClawApp", 1)[1].split("var body", 1)[0]
assert "DiskStore.removeSaveExports()" in launch
assert "ShareSheet(url: $0.url, onFinished: DiskStore.removeSaveExports)" in app
assert "onDismiss: DiskStore.removeSaveExports" not in app  # Would cut off AirDrop.
sheet = app.split("struct ShareSheet", 1)[1]
airdrop = sheet.index("if activity == .airDrop { coordinator.usedAirDrop = true }")
keep = sheet.index("guard !coordinator.usedAirDrop, completed || activity == nil else { return }")
assert airdrop < keep < sheet.index("onFinished?()")
failure = app.split("try DiskStore.exportSaves()", 1)[1].split("exporting = false", 1)[0]
assert "DiskStore.removeSaveExports()" in failure
print("PASS: save backups are removed after sharing, a failure, at launch and before the next; AirDrop is not cut off")
