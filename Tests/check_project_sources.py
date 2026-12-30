#!/usr/bin/env python3
"""Validate app, harness and native source phases in the checked-in projects."""

from pathlib import Path
import plistlib
import re

ROOT = Path(__file__).resolve().parents[1]


def source_phase(project, target_name):
    target = re.search(
        rf"[A-F0-9]{{24}} /\* {target_name} \*/ = \{{(.*?)\n\t\t\}};",
        project,
        re.S,
    )
    if not target:
        raise SystemExit(f"Missing project target {target_name}")
    phase = re.search(r"([A-F0-9]{24}) /\* Sources \*/", target[1])
    if not phase:
        raise SystemExit(f"Missing source phase for {target_name}")
    entries = re.search(rf"{phase[1]} /\* Sources \*/ = \{{.*?files = \((.*?)\);", project, re.S)
    if not entries:
        raise SystemExit(f"Missing source entries for {target_name}")
    return sorted(re.findall(r"/\* (.+?) in Sources \*/", entries[1]))


projects = [ROOT / "Claw.xcodeproj/project.pbxproj"]
if not (ROOT / "SOURCE_SNAPSHOT.json").exists():
    projects.append(ROOT / "Kalos3DS.xcodeproj/project.pbxproj")

expected_archives = {"ROMArchiveImport.c"} | {path.name for path in (ROOT / "Native/SevenZipSDK").glob("*.c")}
expected_swift = {"ExternalDisplaySceneDelegate.swift", "ControllerConsole.swift", "ThreeDSDisplay.swift", "PerformanceLog.swift"}
info = plistlib.loads((ROOT / "App/Info.plist").read_bytes())
version = info["CFBundleShortVersionString"]
source_lists = []
for path in projects:
    project = path.read_text(encoding="utf-8")
    native = source_phase(project, "ClawNative")
    app = source_phase(project, "Claw")
    if native.count("MetalPresentation.mm") != 1 or app.count("ThreeDSDisplay.metal") != 1:
        raise SystemExit(f"{path.parent.name} needs the 3DS Metal presenter and shader library")
    versions = re.findall(r'MARKETING_VERSION = "?([\d.]+)"?;', project)
    if not versions or set(versions) != {version}:
        raise SystemExit(f"{path.parent.name} marketing versions must match App/Info.plist ({version})")
    for name in ("fastinterp.cpp", "fastinterp_decode.cpp"):
        flags = rf'/\* {re.escape(name)} in Sources \*/ = .*?COMPILER_FLAGS = "?-O3"?;'
        if native.count(name) != 1 or not re.search(flags, project):
            raise SystemExit(f"{path.parent.name} must compile {name} once in ClawNative with -O3")
    for define in ("HAVE_FASTINTERP=1", "DISABLE_JIT=1", "STRICT_INTERPRETER=1"):
        if project.count(define) < 2:
            raise SystemExit(f"{path.parent.name} needs {define} in Debug and Release")
    if missing := (expected_archives - set(native)) | (expected_swift - set(app)):
        raise SystemExit(f"{path.parent.name} is missing sources: {', '.join(sorted(missing))}")
    if project.count("ThirdParty/SharedDependencies/Sources/miniz/include") != 2:
        raise SystemExit(f"{path.parent.name} needs the ClawNative miniz path in Debug and Release")
    if project.count("CODE_SIGN_ENTITLEMENTS = App/Claw.entitlements;") != 2:
        raise SystemExit(f"{path.parent.name} needs Claw.entitlements in Debug and Release")
    file_refs = dict(re.findall(r"([A-F0-9]{24}) /\* .+? in Sources \*/ = \{isa = PBXBuildFile; fileRef = ([A-F0-9]{24})", project))
    for target_name in ("ClawNative", "Claw"):
        target_block = re.search(rf"[A-F0-9]{{24}} /\* {target_name} \*/ = \{{(.*?)\n\t\t\}};", project, re.S)
        phase_id = re.search(r"([A-F0-9]{24}) /\* Sources \*/", target_block[1])[1]
        entries = re.search(rf"{phase_id} /\* Sources \*/ = \{{.*?files = \((.*?)\);", project, re.S)[1]
        build_ids = re.findall(r"([A-F0-9]{24}) /\* .+? in Sources \*/", entries)
        target_refs = [file_refs.get(bid, bid) for bid in build_ids]
        if len(build_ids) != len(set(build_ids)) or len(target_refs) != len(set(target_refs)):
            raise SystemExit(f"{path.parent.name} has duplicate source entries in {target_name}")
        if target_name == "ClawNative" and re.search(r"/\* Frameworks \*/", target_block[1]):
            raise SystemExit(f"{path.parent.name} static library ClawNative must not have a Frameworks phase")
        if target_name == "Claw":
            fw_phase = re.search(r"([A-F0-9]{24}) /\* Frameworks \*/", target_block[1])[1]
            fw_entries = re.search(rf"{fw_phase} /\* Frameworks \*/ = \{{.*?files = \((.*?)\);", project, re.S)[1]
            fw_names = re.findall(r"/\* (.+?) in Frameworks \*/", fw_entries)
            if fw_names.count("rcheevos") != 1 or len(fw_names) != len(set(fw_names)):
                raise SystemExit(f"{path.parent.name} Claw Frameworks phase must link rcheevos and all libraries once")
    source_lists.append((native, app))
if any(sources != source_lists[0] for sources in source_lists):
    raise SystemExit("The checked-in Xcode projects have different source phases")

spec = (ROOT / "project.yml").read_text(encoding="utf-8")
if f'MARKETING_VERSION: "{version}"' not in spec:
    raise SystemExit(f"project.yml marketing version must match App/Info.plist ({version})")
if 'path: ThirdParty/Cytrus/core/arm/fastinterp\n        compilerFlags: "-O3"' not in spec:
    raise SystemExit("project.yml must compile the ARM11 interpreter with -O3")
if not re.search(r"^      - path: App$", spec, re.M) or "CODE_SIGN_ENTITLEMENTS: App/Claw.entitlements" not in spec:
    raise SystemExit("project.yml must include App sources and Claw.entitlements")
harness = (ROOT / "Tests/FrontendHarness/project.yml").read_text(encoding="utf-8")
if missing := {name for name in expected_swift if f"../../App/{name}" not in harness}:
    raise SystemExit(f"Missing frontend harness sources: {', '.join(sorted(missing))}")
manifest = info["UIApplicationSceneManifest"]
external = {
    "UISceneConfigurationName": "Claw External Display",
    "UISceneClassName": "UIWindowScene",
    "UISceneDelegateClassName": "$(PRODUCT_MODULE_NAME).ExternalDisplaySceneDelegate",
}
if manifest.get("UIApplicationSupportsMultipleScenes") is not True or manifest.get("UISceneConfigurations") != {
    "UIWindowSceneSessionRoleExternalDisplayNonInteractive": [external],
}:
    raise SystemExit("App/Info.plist must configure only the external display scene and allow concurrent scenes")
for source in (ROOT / "App").rglob("*.swift"):
    if re.search(r"\bconfigurationForConnecting(?:\s+\w+)?\s*:", source.read_text(encoding="utf-8")):
        raise SystemExit(f"{source.name} intercepts scene configuration reserved for SwiftUI")
print(f"PASS: checked-in Xcode source phases, {len(expected_archives)} archive sources, entitlements and frontend harness")
