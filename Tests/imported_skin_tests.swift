// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
enum DiskStore {
    static let gamesDirectory = URL(fileURLWithPath: "/tmp")
    static let coverDirectory = gamesDirectory
}
@main enum ImportedSkinTests {
    private static func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ context: String,
                                                  line: UInt = #line) {
        precondition(actual == expected,
                     "\(context) expected \(String(reflecting: expected)), got \(String(reflecting: actual))",
                     line: line)
    }

    private static func requireValue<T>(_ value: T?, _ context: String, line: UInt = #line) -> T {
        guard let value else { preconditionFailure("\(context) returned nil", line: line) }
        return value
    }

    private static func testAssignments(imported: ImportedSkin, store: ImportedSkinStore) async throws {
        let suite = "ClawSkinTests." + UUID().uuidString
        let defaults = requireValue(UserDefaults(suiteName: suite), "Opening defaults suite \(suite)")
        defer { defaults.removePersistentDomain(forName: suite) }

        // Per-game keys include the game's UUID and orientation, but no system.
        // Keep both games' preferences live to catch interference between them.
        let threeDSGame = UUID()
        let gbGame = UUID()
        let floating = ControllerSkinLayout.minimalFloatingID
        func expectSelection(_ system: GameSystem, _ orientation: String, game: UUID? = nil,
                             available: [ImportedSkin]? = nil, expected: String, line: UInt = #line) {
            let value = ImportedSkin.selected(system: system, orientation: orientation, game: game,
                                              defaults: defaults, available: available)
            let key = ImportedSkin.assignmentKey(system: system, orientation: orientation, game: game)
            expectEqual(value, expected, "\(system.rawValue) selection for \(key)", line: line)
        }

        defaults.set(floating, forKey: ImportedSkin.assignmentKey(system: .threeDS, orientation: "portrait"))
        expectSelection(.threeDS, "portrait", game: threeDSGame, available: [], expected: floating)
        expectSelection(.threeDS, "landscape", game: threeDSGame, available: [], expected: "obsidian")
        defaults.set(floating, forKey: ImportedSkin.assignmentKey(system: .threeDS, orientation: "landscape", game: threeDSGame))
        expectSelection(.threeDS, "landscape", game: threeDSGame, available: [], expected: floating)
        defaults.set("obsidian", forKey: ImportedSkin.assignmentKey(system: .threeDS, orientation: "portrait", game: threeDSGame))
        expectSelection(.threeDS, "portrait", game: threeDSGame, available: [], expected: "obsidian")
        defaults.set(floating, forKey: ImportedSkin.assignmentKey(system: .ds, orientation: "portrait"))
        expectSelection(.ds, "portrait", available: [], expected: "obsidian")

        let gbOverride = ImportedSkin.assignmentKey(system: .gb, orientation: "portrait", game: gbGame)
        defaults.set(imported.id, forKey: ImportedSkin.assignmentKey(system: .gb, orientation: "portrait"))
        expectEqual(defaults.string(forKey: gbOverride), nil, "Fresh Game Boy override \(gbOverride)")
        expectSelection(.gb, "portrait", game: gbGame, expected: imported.id)
        expectSelection(.gb, "portrait", game: gbGame, available: [imported], expected: imported.id)
        expectSelection(.gb, "landscape", expected: "obsidian")
        defaults.set("standard", forKey: gbOverride)
        expectSelection(.gb, "portrait", game: gbGame, expected: "obsidian")
        defaults.set("standard", forKey: ImportedSkin.assignmentKey(system: .gb, orientation: "landscape"))
        expectSelection(.gb, "landscape", expected: "obsidian")

        let stale = UUID().uuidString
        defaults.set(stale, forKey: gbOverride)
        expectSelection(.gb, "portrait", game: gbGame, available: [imported], expected: imported.id)
        ImportedSkin.clearAssignments(for: stale, defaults: defaults)
        expectEqual(defaults.string(forKey: gbOverride), nil, "Cleared stale override \(gbOverride)")
        expectSelection(.gb, "portrait", game: gbGame, available: [imported], expected: imported.id)
        expectSelection(.threeDS, "portrait", game: threeDSGame, available: [], expected: "obsidian")
        expectSelection(.threeDS, "portrait", available: [], expected: floating)

        try await store.remove(imported.id)
        let remaining = try await store.list()
        expectEqual(remaining.map(\.id), [], "Installed skins after removing \(imported.id)")
        expectSelection(.gb, "portrait", game: gbGame, available: remaining, expected: "obsidian")
    }

    static func testManicPackages(at source: URL) async throws {
        expectEqual(Set(ImportedSkin.packageExtensions), ["deltaskin", "manicskin"], "Skin extensions")
        for name in ["skin.DELTASKIN", "skin.MaNiCsKiN"] {
            precondition(ImportedSkin.isPackage(source.appendingPathComponent(name)), "Rejected skin filename \(name)")
        }
        for name in ["skin.zip", "skin.manicskin.zip", "skin.manicemuskin", "skin.3ds"] {
            precondition(!ImportedSkin.isPackage(source.appendingPathComponent(name)), "Accepted unsupported filename \(name)")
        }
        let aliases: [GameSystem: [String]] = [
            .threeDS: ["3DS", "n3Ds", "com.rileytestut.delta.game.3ds", "COM.MANIC.Nintendo-3DS",
                       "com.manicemu.game.3ds.skin", "com.manic.game3ds", "public.aoshuang.game.3DS",
                       "com.manicemu.v2Nintendo3DSXL", "com.manic.3dsPro.game"],
            .ds: ["DS", "nDs", "com.Manic.NintendoDS", "com.manicemu.core.nds.v1"],
            .gba: ["GBA", "com.Manic.game.GbA", "com.manicemu.GameBoyAdvance"],
            .gbc: ["GBC", "com.manic.game.gbc", "com.ManicEmu.game.GameBoyColor"],
            .gb: ["GB", "com.Manic.game.gb", "com.ManicEmu.game.GameBoy"],
            .nes: ["NES", "com.manic.game.nes", "com.manicemu.game.Famicom"]
        ]
        for (system, names) in aliases {
            for identifier in names {
                expectEqual(ImportedSkin.gameSystem(for: identifier), system, "System for alias '\(identifier)'")
            }
        }
        for invalid in ["", "com.manic.snes", "com.manic.3ds.nds", "com.manicemu.game.psp",
                        "unknown.not3ds", "com.manic.gbc.", "com.manic.unknown"] {
            expectEqual(ImportedSkin.gameSystem(for: invalid), nil, "System for invalid alias '\(invalid)'")
        }

        let root = source.appendingPathComponent("manic-cache", isDirectory: true)
        let store = ImportedSkinStore(root: root)
        for system in GameSystem.allCases {
            var suffixes = [".MaNiCsKiN", "-wrapped.manicskin"]
#if canImport(ImageIO) && canImport(CoreGraphics)
            if system == .threeDS { suffixes.append("-pdf.manicskin") }
#endif
            for suffix in suffixes {
                let url = source.appendingPathComponent(system.rawValue + suffix)
                let skin = try await store.importFile(url)
                let name = url.lastPathComponent
                expectEqual(skin.system, system, "\(name) imported system")
                expectEqual(skin.variants.count, 4, "\(name) imported variant count")
                let reloaded = try await ImportedSkinStore(root: root).load(skin.id)
                let cached = requireValue(reloaded, "Reloading \(name) with ID \(skin.id)")
                expectEqual(cached.system, system, "\(name) cached system")
                expectEqual(cached.assets, skin.assets, "\(name) cached assets")
                expectEqual(cached.assets.count, 2, "\(name) distinct asset count")
                let directory = await store.directory(skin.id)
                let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                expectEqual(Set(files), cached.assets.union(["skin.json"]), "\(name) installed files")
                for asset in cached.assets {
                    precondition(asset.hasPrefix("asset-") && asset.hasSuffix(".png"),
                                 "\(name) expected asset-*.png, got \(asset)")
                    let bytes = try Data(contentsOf: directory.appendingPathComponent(asset))
                    expectEqual(Array(bytes.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10], "\(name) \(asset) PNG signature")
                }
                for (key, variant) in cached.variants {
                    let context = "\(name) \(key)"
                    let artwork = variant.controls.compactMap(\.asset)
                    precondition(artwork.count == 2 && Set(artwork).count == 1,
                                 "\(context) expected two controls sharing one image, got \(artwork)")
                    precondition(!artwork.contains(variant.background),
                                 "\(context) used background \(variant.background) for a control")
                    expectEqual(variant.screens.count, system.dualScreen ? 2 : 1, "\(context) screen count")
                    if system == .threeDS {
                        let keys = Set(variant.controls.map(\.key))
                        let missing = Set(["circle", "l", "r", "dpad"]).subtracting(keys)
                        precondition(missing.isEmpty, "\(context) missing controls \(missing.sorted())")
                    }
                }
                try await store.remove(skin.id)
            }
        }
        for name in ["unsupported.manicskin", "ambiguous.manicskin", "missing-art.manicskin"] {
            do {
                _ = try await store.importFile(source.appendingPathComponent(name))
                preconditionFailure("Accepted invalid Manic package \(name)")
            } catch is SkinImportError {}
        }
        let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
        precondition(remaining.isEmpty, "Manic import cleanup left \(remaining) in \(root.path)")
    }

    static func main() async throws {
        for (w, h) in [(2048, 2048), (1242, 2688)] {
            precondition(SkinImageCodec.acceptsSource(width: w, height: h), "Rejected valid \(w)x\(h) image")
        }
        for (w, h) in [(8192, 4096), (2048, 2049), (Int.max, 1), (1, Int.max), (0, 1), (1, 0)] {
            precondition(!SkinImageCodec.acceptsSource(width: w, height: h), "Accepted invalid \(w)x\(h) image")
        }
        precondition(CommandLine.arguments.count > 1, "Expected a skin fixture directory argument")
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        try await testManicPackages(at: source)
#if canImport(ImageIO) && canImport(CoreGraphics)
        let oversized = try Data(contentsOf: source.appendingPathComponent("oversized-source.png"))
        do {
            _ = try SkinImageCodec.normalize(oversized, extension: "png")
            preconditionFailure("Normalized oversized-source.png despite its 8192x4096 dimensions")
        } catch is SkinImportError {}
#endif
        func archive(_ name: String) throws -> DeltaSkinArchive {
            try DeltaSkinArchive(data: Data(contentsOf: source.appendingPathComponent(name + ".deltaskin")))
        }
        for system in GameSystem.allCases {
            let name = system == .ds ? "ds" : system.rawValue
            let skin = try ImportedSkin.parse(archive(name))
            expectEqual(skin.system, system, "\(name).deltaskin system")
            expectEqual(skin.variants.count, 2, "\(name).deltaskin variant count")
            for orientation in ["portrait", "landscape"] {
                let context = "\(name).deltaskin \(orientation)"
                let variant = requireValue(skin.variant(orientation: orientation, edgeToEdge: true), "\(context) variant")
                for limit in [64, 384, 1024, 1600, 4096] {
                    let label = "\(context) preview at limit \(limit)"
                    let preview = requireValue(ImportedSkinPreviewLayout(width: variant.width, height: variant.height,
                                                                         maximumDimension: limit), label)
                    let canvas = CGRect(origin: .zero, size: preview.size)
                    let maxDimension = CGFloat(min(1600, limit))
                    precondition(max(preview.size.width, preview.size.height) <= maxDimension,
                                 "\(label) exceeded \(maxDimension) with size \(preview.size)")
                    let aspect = variant.width / variant.height
                    precondition(abs(preview.size.width / preview.size.height - aspect) < 0.04,
                                 "\(label) expected aspect \(aspect) within 0.04, got size \(preview.size)")
                    for frame in variant.screens + variant.controls.map(\.frame) {
                        let drawn = preview.drawingRect(frame)
                        precondition(canvas.insetBy(dx: -0.001, dy: -0.001).contains(drawn),
                                     "\(label) mapped \(frame) to \(drawn) outside \(canvas)")
                        precondition(drawn.width > 0 && drawn.height > 0,
                                     "\(label) expected positive dimensions for \(frame), got \(drawn)")
                    }
                    // Top/bottom author coordinates must not be transposed or
                    // centered a second time by a view-level scale transform.
                    let marker = SkinRect(x: 0, y: 0, width: variant.width / 4, height: variant.height / 4)
                    let drawn = preview.drawingRect(marker)
                    precondition(drawn.minX == 0 && abs(drawn.maxY - preview.size.height) < 0.001,
                                 "\(label) expected marker at x=0 ending at y=\(preview.size.height), got \(drawn)")
                }
                let safe = orientation == "portrait" ? CGRect(x: 12, y: 62, width: 378, height: 778) : CGRect(x: 62, y: 4, width: 750, height: 377)
                let layout = requireValue(variant.layout(in: safe, mainAspect: system.aspect, hasSecondScreen: system.dualScreen),
                                          "\(context) layout in \(safe)")
                let top = layout.gameplay.top
                precondition(abs(top.width / top.height - system.aspect) < 0.001,
                             "\(context) expected top aspect \(system.aspect), got \(top)")
                precondition(safe.contains(layout.canvas) && safe.contains(layout.gameplay.gear),
                             "\(context) expected canvas \(layout.canvas) and gear \(layout.gameplay.gear) inside \(safe)")
                let bottom = layout.gameplay.bottom
                if system.dualScreen {
                    precondition(abs(bottom.width / bottom.height - 4 / 3) < 0.001,
                                 "\(context) expected 4:3 bottom display, got \(bottom)")
                } else {
                    expectEqual(bottom, .zero, "\(context) bottom display")
                    expectEqual(layout.hitFrames["x"], nil, "\(context) X hit target")
                }
            }
        }
        let directional = try ImportedSkin.parse(archive("digital-thumbstick"))
        for (key, variant) in directional.variants {
            let context = "digital-thumbstick.deltaskin \(key)"
            let controls = variant.controls.map(\.key)
            precondition(controls.contains("dpad"), "\(context) missing D-pad in \(controls)")
            precondition(variant.controls.contains { $0.key == "circle" && $0.digitalDirections == true },
                         "\(context) expected a digital circle pad, got \(variant.controls)")
            let bounds = CGRect(x: 0, y: 0, width: variant.width, height: variant.height)
            let layout = requireValue(variant.layout(in: bounds, mainAspect: GameSystem.ds.aspect, hasSecondScreen: true),
                                      "\(context) layout in \(bounds)")
            precondition(!layout.gameplay.circle.isEmpty && !layout.gameplay.dpad.isEmpty,
                         "\(context) expected nonempty circle \(layout.gameplay.circle) and D-pad \(layout.gameplay.dpad)")
        }
        if CommandLine.arguments.count > 2 {
            let supplied = try ImportedSkin.parse(DeltaSkinArchive(data: Data(contentsOf:
                URL(fileURLWithPath: CommandLine.arguments[2]))))
            if supplied.system == .threeDS {
                expectEqual(supplied.variants.count, 4, "Supplied 3DS variant count")
                for (key, variant) in supplied.variants {
                    let keys = variant.controls.map(\.key)
                    precondition(keys.contains("circle"), "Supplied 3DS \(key) missing circle pad in \(keys)")
                }
                print("PASS: real 3DS skin package, four iPhone variants and standard controls")
            } else {
                expectEqual(supplied.system, .ds, "Supplied dual-screen skin system")
                let landscape = requireValue(supplied.variant(orientation: "landscape", edgeToEdge: true),
                                             "Supplied DS landscape variant")
                precondition(landscape.controls.contains { $0.key == "circle" && $0.digitalDirections == true },
                             "Supplied DS landscape expected digital circle pad, got \(landscape.controls)")
                precondition(landscape.controls.contains { $0.key == "dpad" },
                             "Supplied DS landscape missing D-pad in \(landscape.controls.map(\.key))")
                let bounds = CGRect(x: 0, y: 0, width: 874, height: 402)
                _ = requireValue(landscape.layout(in: bounds, mainAspect: GameSystem.ds.aspect, hasSecondScreen: true),
                                 "Supplied DS landscape layout in \(bounds)")
                print("PASS: supplied Atomic NDS skin metadata and landscape layout")
            }
        }
        let stored = try ImportedSkin.parse(archive("stored"))
        for (width, height, limit) in [(Double.nan, 100.0, 900), (100.0, 0.0, 900), (100.0, 100.0, 0)] {
            let preview = ImportedSkinPreviewLayout(width: width, height: height, maximumDimension: limit)
            precondition(preview == nil,
                         "Expected no preview for \(width)x\(height) at limit \(limit), got \(String(describing: preview))")
        }
        expectEqual(stored.system, .gb, "Uncompressed stored.deltaskin system")
        for name in ["traversal", "duplicate", "corrupt", "oversized", "symlink", "not-a-skin", "wrong-system", "resource-traversal", "bad-frame"] {
            do {
                _ = try ImportedSkin.parse(archive(name))
                preconditionFailure("Accepted malformed fixture \(name).deltaskin")
            } catch is SkinImportError {}
        }
        // A missing menu is optional: the app supplies its own gear button.
        let noMenu = try ImportedSkin.parse(archive("missing-menu"))
        precondition(noMenu.warnings.contains { $0.localizedCaseInsensitiveContains("menu") },
                     "missing-menu.deltaskin expected a menu warning, got \(noMenu.warnings)")
        let noMenuVariant = requireValue(noMenu.variant(orientation: "portrait", edgeToEdge: false),
                                         "missing-menu.deltaskin portrait variant")
        let noMenuBounds = CGRect(x: 0, y: 0, width: noMenuVariant.width, height: noMenuVariant.height)
        let noMenuLayout = requireValue(noMenuVariant.layout(in: noMenuBounds, mainAspect: GameSystem.gb.aspect,
                                                             hasSecondScreen: false), "Missing-menu portrait layout")
        precondition(!noMenuLayout.gameplay.gear.isEmpty,
                     "Expected a fallback menu button, got \(noMenuLayout.gameplay.gear)")

        // Duplicate visual regions for one input are valid. Every authored
        // frame must survive; the first remains the primary hit target.
        let duplicates = try ImportedSkin.parse(archive("duplicate-controls"))
        for (key, variant) in duplicates.variants {
            let context = "duplicate-controls.deltaskin \(key)"
            let aControls = variant.controls.enumerated().filter { $0.element.key == "a" }
            expectEqual(aControls.count, 2, "\(context) A button count")
            let bounds = CGRect(x: 0, y: 0, width: variant.width, height: variant.height)
            let layout = requireValue(variant.layout(in: bounds, mainAspect: GameSystem.gb.aspect, hasSecondScreen: false),
                                      "\(context) layout in \(bounds)")
            expectEqual(layout.importedFrames.count, variant.controls.count, "\(context) imported frame count")
            let primary = requireValue(layout.hitFrames["a"], "\(context) primary A hit target")
            let first = layout.importedFrames[aControls[0].offset]
            let second = layout.importedFrames[aControls[1].offset]
            expectEqual(primary, first, "\(context) primary A hit target")
            precondition(second != first, "\(context) both A controls mapped to \(first)")
            for frame in layout.importedFrames {
                precondition(bounds.contains(frame), "\(context) control \(frame) outside \(bounds)")
            }
        }

        // Edge-to-edge canvases fit the full display; standard canvases stay
        // inside the safe area. Both orientations exercise a notch/home
        // indicator-sized safe inset.
        let edgeSkin = try ImportedSkin.parse(archive("edge-to-edge"))
        // Fill validation must include every duplicate, not just the first
        // region for an input. A second A region at the edge of a square canvas
        // would be entirely outside this tall phone if fill were accepted.
        func control(_ key: String, _ x: Double, _ y: Double, _ w: Double = 60, _ h: Double = 60) -> DeltaSkinControl {
            DeltaSkinControl(key: key, frame: SkinRect(x: x, y: y, width: w, height: h))
        }
        let croppedDuplicate = DeltaSkinVariant(width: 1000, height: 1000, background: "background.png",
            screens: [SkinRect(x: 400, y: 100, width: 200, height: 160)],
            controls: [control("dpad", 400, 600), control("a", 550, 600), control("b", 450, 700),
                       control("start", 450, 850, 40, 40), control("select", 500, 850, 40, 40),
                       control("a", 0, 600, 50, 50)])
        let phoneBounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        let duplicateLayout = requireValue(croppedDuplicate.layout(in: CGRect(x: 0, y: 59, width: 390, height: 751),
            bounds: phoneBounds, mainAspect: GameSystem.gb.aspect, hasSecondScreen: false, edgeToEdge: true),
            "Cropped duplicate layout in \(phoneBounds)")
        for frame in duplicateLayout.importedFrames {
            precondition(phoneBounds.contains(frame), "Duplicate control \(frame) outside \(phoneBounds)")
        }
        precondition(duplicateLayout.canvas.width <= phoneBounds.width,
                     "Duplicate canvas width \(duplicateLayout.canvas.width) exceeds \(phoneBounds.width)")
        // A taller authored canvas can have all its mapped buttons on-screen
        // with aspect-fill while still losing its decorative top/bottom edges.
        // Preserve those edges too, as on imported portrait 3DS skins.
        let tallCanvas = DeltaSkinVariant(width: 390, height: 960, background: "background.png",
            screens: [SkinRect(x: 40, y: 100, width: 300, height: 200)],
            controls: [control("dpad", 20, 700), control("a", 280, 700), control("b", 220, 760),
                       control("start", 190, 800), control("select", 120, 800)])
        let uncropped = requireValue(tallCanvas.layout(in: CGRect(x: 0, y: 59, width: 390, height: 751),
            bounds: phoneBounds, mainAspect: GameSystem.gb.aspect, hasSecondScreen: false, edgeToEdge: true),
            "Tall artwork layout in \(phoneBounds)")
        precondition(phoneBounds.insetBy(dx: -0.001, dy: -0.001).contains(uncropped.canvas),
                     "Tall artwork \(uncropped.canvas) outside \(phoneBounds)")
        precondition(abs(uncropped.canvas.minY) < 0.001 && abs(uncropped.canvas.maxY - phoneBounds.maxY) < 0.001,
                     "Tall artwork expected y=0 through \(phoneBounds.maxY), got \(uncropped.canvas)")
        precondition(uncropped.canvas.width < phoneBounds.width,
                     "Tall artwork width \(uncropped.canvas.width) should be less than \(phoneBounds.width)")
        precondition(abs(uncropped.canvas.midX - phoneBounds.midX) < 0.001,
                     "Tall artwork expected center x=\(phoneBounds.midX), got \(uncropped.canvas.midX)")
        expectEqual(edgeSkin.variants.count, 4, "edge-to-edge.deltaskin variant count")
        let portraitSafe = CGRect(x: 0, y: 59, width: 390, height: 750)
        let portraitBounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        let landscapeSafe = CGRect(x: 59, y: 0, width: 750, height: 390)
        let landscapeBounds = CGRect(x: 0, y: 0, width: 844, height: 390)
        for (orientation, safe, bounds) in [("portrait", portraitSafe, portraitBounds),
                                           ("landscape", landscapeSafe, landscapeBounds)] {
            let label = "edge-to-edge.deltaskin \(orientation)"
            let edge = requireValue(edgeSkin.variant(orientation: orientation, edgeToEdge: true), "\(label) edge variant")
            let filled = requireValue(edge.layout(in: safe, bounds: bounds, mainAspect: GameSystem.gb.aspect,
                                                  hasSecondScreen: false, edgeToEdge: true), "\(label) edge layout")
            precondition(bounds.insetBy(dx: -0.001, dy: -0.001).contains(filled.canvas),
                         "\(label) edge canvas \(filled.canvas) outside \(bounds)")
            precondition(abs(filled.canvas.width - bounds.width) < 0.5 || abs(filled.canvas.height - bounds.height) < 0.5,
                         "\(label) expected one full dimension of \(bounds), got \(filled.canvas)")
            let aspect = CGFloat(edge.width / edge.height)
            precondition(abs(filled.canvas.width / filled.canvas.height - aspect) < 0.001,
                         "\(label) expected aspect \(aspect), got \(filled.canvas)")
            precondition(bounds.contains(filled.gameplay.top), "\(label) screen \(filled.gameplay.top) outside \(bounds)")
            let standard = requireValue(edgeSkin.variant(orientation: orientation, edgeToEdge: false), "\(label) standard variant")
            let fitted = requireValue(standard.layout(in: safe, bounds: bounds, mainAspect: GameSystem.gb.aspect,
                                                      hasSecondScreen: false, edgeToEdge: false), "\(label) standard layout")
            precondition(safe.contains(fitted.canvas), "\(label) standard canvas \(fitted.canvas) outside \(safe)")
            // Layout is derived from the current safe area, not a size captured
            // once in viewDidLoad. A safe-area change must move/resize controls.
            let insetSafe = safe.insetBy(dx: 12, dy: 12)
            let refitted = requireValue(standard.layout(in: insetSafe, bounds: bounds, mainAspect: GameSystem.gb.aspect,
                                                        hasSecondScreen: false, edgeToEdge: false), "\(label) inset layout")
            precondition(refitted.canvas != fitted.canvas, "\(label) canvas stayed at \(fitted.canvas) after inset to \(insetSafe)")
            precondition(refitted.gameplay.dpad != fitted.gameplay.dpad,
                         "\(label) D-pad stayed at \(fitted.gameplay.dpad) after inset to \(insetSafe)")
            precondition(insetSafe.contains(refitted.canvas), "\(label) refitted canvas \(refitted.canvas) outside \(insetSafe)")
        }
        // The camera occlusion can extend past the safe-area inset. Test that
        // only the app's fallback gear and standard skins honor that extra strip.
        let modernPhones = [
            (orientation: "portrait", bounds: CGRect(x: 0, y: 0, width: 402, height: 874),
             safe: CGRect(x: 0, y: 59, width: 402, height: 781),
             camera: CGRect(x: 135, y: 0, width: 132, height: 62)),
            (orientation: "landscape", bounds: CGRect(x: 0, y: 0, width: 874, height: 402),
             safe: CGRect(x: 59, y: 0, width: 781, height: 381),
             camera: CGRect(x: 0, y: 135, width: 62, height: 132))
        ]
        func encloses(_ outer: CGRect, _ inner: CGRect) -> Bool {
            outer.minX - 0.001 <= inner.minX && inner.maxX <= outer.maxX + 0.001 &&
            outer.minY - 0.001 <= inner.minY && inner.maxY <= outer.maxY + 0.001
        }
        for phone in modernPhones {
            let authored = requireValue(edgeSkin.variant(orientation: phone.orientation, edgeToEdge: true),
                                        "Camera cutout \(phone.orientation) variant")
            let fold = FoldGeometry(occlusions: [phone.camera])
            let controlsSafe = FoldGeometry.trim(phone.safe, avoiding: [phone.camera], minWidth: 120, minHeight: 120)
            let secondSlot = SkinRect(x: 120, y: 230, width: 120, height: 70)
            let scaleX = phone.bounds.width / CGFloat(authored.width)
            let scaleY = phone.bounds.height / CGFloat(authored.height)
            func mapped(_ frame: SkinRect) -> CGRect {
                CGRect(x: frame.x * scaleX, y: frame.y * scaleY,
                       width: frame.width * scaleX, height: frame.height * scaleY)
            }
            func checkScreen(_ frame: CGRect, in slot: SkinRect, aspect: CGFloat) {
                let box = mapped(slot)
                let context = "\(phone.orientation) screen \(frame) in slot \(box)"
                precondition(encloses(box, frame), "\(context) exceeds the slot at aspect \(aspect)")
                precondition(abs(frame.midX - box.midX) < 0.001 && abs(frame.midY - box.midY) < 0.001,
                             "\(context) should be centered")
                precondition(abs(frame.width / frame.height - aspect) < 0.001,
                             "\(context) expected aspect \(aspect), got \(frame.width / frame.height)")
                precondition(abs(frame.width - box.width) < 0.001 || abs(frame.height - box.height) < 0.001,
                             "\(context) should fill at least one slot dimension")
            }
            for system in [GameSystem.gba, .ds, .threeDS] {
                let dual = system.dualScreen
                let variant = DeltaSkinVariant(width: authored.width, height: authored.height,
                    background: authored.background, screens: dual ? authored.screens + [secondSlot] : authored.screens,
                    controls: authored.controls.filter { $0.key != "menu" })
                let context = "\(system.rawValue) \(phone.orientation) with camera cutout"
                let filled = requireValue(variant.layout(in: phone.safe, bounds: phone.bounds, mainAspect: system.aspect,
                    hasSecondScreen: dual, edgeToEdge: true, fold: fold), "\(context) edge layout")
                expectEqual(filled.canvas, phone.bounds, "\(context) canvas")
                expectEqual(filled.backgroundRect, phone.bounds, "\(context) background")
                expectEqual(filled.importedFrames, variant.controls.map { mapped($0.frame) }, "\(context) controls")
                for control in variant.controls {
                    let hit = requireValue(filled.hitFrames[control.key], "\(context) \(control.key) hit target")
                    expectEqual(hit, mapped(control.frame), "\(context) \(control.key) hit target")
                    expectEqual(filled.artFrames[control.key], hit, "\(context) \(control.key) artwork frame")
                }
                checkScreen(filled.gameplay.top, in: authored.screens[0], aspect: system.aspect)
                if dual {
                    checkScreen(filled.gameplay.bottom, in: secondSlot, aspect: 4 / 3)
                } else {
                    precondition(filled.gameplay.bottom.isEmpty, "\(context) unexpected lower display \(filled.gameplay.bottom)")
                }
                let gear = filled.gameplay.gear
                precondition(controlsSafe.contains(gear), "\(context) menu \(gear) outside \(controlsSafe)")
                precondition(!phone.camera.intersects(gear), "\(context) menu \(gear) overlaps camera \(phone.camera)")
            }

            let standard = requireValue(authored.layout(in: phone.safe, bounds: phone.bounds, mainAspect: GameSystem.gb.aspect,
                hasSecondScreen: false, fold: fold), "\(phone.orientation) standard layout with camera cutout")
            precondition(encloses(controlsSafe, standard.canvas),
                         "\(phone.orientation) standard canvas \(standard.canvas) outside \(controlsSafe)")
            precondition(abs(standard.canvas.midX - phone.bounds.midX) < 0.001,
                         "\(phone.orientation) expected center x=\(phone.bounds.midX), got \(standard.canvas.midX)")
            precondition(abs(standard.canvas.midY - phone.bounds.midY) < 0.001,
                         "\(phone.orientation) expected center y=\(phone.bounds.midY), got \(standard.canvas.midY)")
        }
        let optional = try ImportedSkin.parse(archive("optional-action"))
        precondition(!optional.warnings.isEmpty, "optional-action.deltaskin accepted an unknown action without warning")
        let root = source.appendingPathComponent("installed")
        let store = ImportedSkinStore(root: root)
        let manicStore = ImportedSkinStore(root: source.appendingPathComponent("installed-manic"))
        let manic = try await manicStore.importFile(source.appendingPathComponent("manic.manicskin"))
        expectEqual(manic.system, .gb, "manic.manicskin system")
        expectEqual(manic.variants.count, 2, "manic.manicskin variant count")
        let imported = try await store.importFile(source.appendingPathComponent("gb.deltaskin"))
        expectEqual(imported.system, .gb, "gb.deltaskin system")
        let installed = try await store.list()
        expectEqual(installed.map(\.id), [imported.id], "Installed skins after importing gb.deltaskin")
        do {
            _ = try await store.importFile(source.appendingPathComponent("bad-image.deltaskin"))
            preconditionFailure("Accepted bad-image.deltaskin with an invalid PNG")
        } catch is SkinImportError {}
        let stillInstalled = try await store.list()
        expectEqual(stillInstalled.map(\.id), [imported.id], "Installed skins after rejecting bad-image.deltaskin")
        let dirs = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        expectEqual(dirs.map(\.lastPathComponent), [imported.id], "Skin directories after the failed import")
        try await testAssignments(imported: imported, store: store)

        // Delta 2.0 Duo trait selection & unknown-key fallback.
        let standardVar = DeltaSkinVariant(width: 390, height: 844, background: "std.png",
            screens: [SkinRect(x: 20, y: 40, width: 350, height: 210),
                      SkinRect(x: 55, y: 270, width: 280, height: 210)],
            controls: [control("dpad", 20, 560), control("a", 300, 560), control("b", 240, 620),
                       control("start", 200, 720, 44, 44), control("select", 120, 720, 44, 44)])
        let innerVar = DeltaSkinVariant(width: 820, height: 740, background: "inner.png",
            screens: [SkinRect(x: 110, y: 20, width: 600, height: 320),
                      SkinRect(x: 250, y: 400, width: 320, height: 240)],
            controls: [control("dpad", 40, 500), control("a", 700, 500), control("b", 640, 560),
                       control("start", 420, 660, 44, 44), control("select", 340, 660, 44, 44)])
        let coverVar = DeltaSkinVariant(width: 390, height: 844, background: "cover.png",
            screens: standardVar.screens, controls: standardVar.controls)
        let duoSkin = ImportedSkin(id: UUID().uuidString, name: "Duo Test", system: .ds,
            variants: ["standard.portrait": standardVar, "splitView.landscape": innerVar,
                       "innie.portrait": innerVar, "outie.portrait": coverVar, "cover.landscape": coverVar],
            warnings: [])
        expectEqual(duoSkin.variantKey(orientation: "landscape", displayForm: .inner), "splitView.landscape", "Duo inner landscape")
        expectEqual(duoSkin.variantKey(orientation: "portrait", displayForm: .inner), "innie.portrait", "Duo inner portrait")
        expectEqual(duoSkin.variantKey(orientation: "portrait", displayForm: .outer), "outie.portrait", "Duo outer portrait")
        expectEqual(duoSkin.variantKey(orientation: "landscape", displayForm: .outer), "cover.landscape", "Duo outer landscape")
        for key in ["inner.landscape", "splitView.portrait", "innie.portrait"] {
            precondition(ImportedSkin.isNativeDuoKey(key), "Rejected native Duo key \(key)")
        }
        precondition(!ImportedSkin.isNativeDuoKey("edgeToEdge.portrait"), "Classified edgeToEdge.portrait as native Duo")

        // Parse real in-memory .deltaskin manifest using Delta 2.0 innie/outie traits and .jxl asset names.
        let jxlManifest: [String: Any] = [
            "name": "Duo JXL Test",
            "identifier": "com.claw.duo.jxl",
            "gameTypeIdentifier": "com.rileytestut.delta.game.gba",
            "representations": [
                "iphone": [
                    "innie": [
                        "landscape": [
                            "mappingSize": ["width": 820, "height": 740],
                            "assets": ["resizable": "deck.jxl"],
                            "screens": [["outputFrame": ["x": 110, "y": 20, "width": 600, "height": 360]]],
                            "items": [
                                ["inputs": ["up": "up", "down": "down", "left": "left", "right": "right"], "frame": ["x": 40, "y": 460, "width": 140, "height": 140]],
                                ["inputs": ["a"], "frame": ["x": 700, "y": 460, "width": 60, "height": 60]],
                                ["inputs": ["b"], "frame": ["x": 620, "y": 520, "width": 60, "height": 60]],
                                ["inputs": ["l"], "frame": ["x": 40, "y": 390, "width": 80, "height": 44]],
                                ["inputs": ["r"], "frame": ["x": 700, "y": 390, "width": 80, "height": 44]],
                                ["inputs": ["select"], "frame": ["x": 320, "y": 660, "width": 60, "height": 44]],
                                ["inputs": ["start"], "frame": ["x": 440, "y": 660, "width": 60, "height": 44]]
                            ]
                        ]
                    ],
                    "outie": [
                        "portrait": [
                            "mappingSize": ["width": 390, "height": 844],
                            "assets": ["resizable": "deck.jxl"],
                            "screens": [["outputFrame": ["x": 35, "y": 60, "width": 320, "height": 213]]],
                            "items": [
                                ["inputs": ["up": "up", "down": "down", "left": "left", "right": "right"], "frame": ["x": 30, "y": 500, "width": 120, "height": 120]],
                                ["inputs": ["a"], "frame": ["x": 290, "y": 500, "width": 60, "height": 60]],
                                ["inputs": ["b"], "frame": ["x": 220, "y": 560, "width": 60, "height": 60]],
                                ["inputs": ["l"], "frame": ["x": 30, "y": 420, "width": 70, "height": 44]],
                                ["inputs": ["r"], "frame": ["x": 290, "y": 420, "width": 70, "height": 44]],
                                ["inputs": ["select"], "frame": ["x": 120, "y": 720, "width": 60, "height": 44]],
                                ["inputs": ["start"], "frame": ["x": 210, "y": 720, "width": 60, "height": 44]]
                            ]
                        ]
                    ],
                    "futureTrait": ["portrait": [:]]
                ]
            ]
        ]
        func crc32(_ data: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in data {
                crc ^= UInt32(byte)
                for _ in 0..<8 {
                    let mask = UInt32(bitPattern: -Int32(crc & 1))
                    crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
                }
            }
            return ~crc
        }
        func makeStoredZip(_ entries: [(String, Data)]) -> Data {
            func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8)]) }
            func le32(_ v: UInt32) -> Data {
                Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
            }
            var body = Data()
            var central = Data()
            for (name, bytes) in entries {
                let nameData = Data(name.utf8)
                let offset = UInt32(body.count)
                let crc = crc32(bytes)
                let size = UInt32(bytes.count)
                let nlen = UInt16(nameData.count)
                body.append(Data([0x50, 0x4B, 0x03, 0x04]))
                body.append(le16(20)); body.append(le16(0)); body.append(le16(0))
                body.append(le16(0)); body.append(le16(0))
                body.append(le32(crc)); body.append(le32(size)); body.append(le32(size))
                body.append(le16(nlen)); body.append(le16(0))
                body.append(nameData); body.append(bytes)
                central.append(Data([0x50, 0x4B, 0x01, 0x02]))
                central.append(le16(20)); central.append(le16(20)); central.append(le16(0)); central.append(le16(0))
                central.append(le16(0)); central.append(le16(0))
                central.append(le32(crc)); central.append(le32(size)); central.append(le32(size))
                central.append(le16(nlen)); central.append(le16(0)); central.append(le16(0))
                central.append(le16(0)); central.append(le16(0)); central.append(le32(0)); central.append(le32(offset))
                central.append(nameData)
            }
            let cdOffset = UInt32(body.count)
            let count = UInt16(entries.count)
            body.append(central)
            body.append(Data([0x50, 0x4B, 0x05, 0x06]))
            body.append(le16(0)); body.append(le16(0))
            body.append(le16(count)); body.append(le16(count))
            body.append(le32(UInt32(central.count))); body.append(le32(cdOffset)); body.append(le16(0))
            return body
        }
        let jxlJSON = try JSONSerialization.data(withJSONObject: jxlManifest)
        let jxlZip = makeStoredZip([("info.json", jxlJSON), ("deck.jxl", Data([0xFF, 0x0A, 0x00, 0x00]))])
        let parsedJXL = try ImportedSkin.parse(DeltaSkinArchive(data: jxlZip))
        expectEqual(parsedJXL.variantKey(orientation: "landscape", displayForm: .inner), "innie.landscape", "JXL inner landscape")
        expectEqual(parsedJXL.variantKey(orientation: "portrait", displayForm: .outer), "outie.portrait", "JXL outer portrait")
        precondition(parsedJXL.assets.contains("deck.jxl"), "Expected deck.jxl in \(parsedJXL.assets)")

        // Horizontal-fold adapter for standard dual-screen and single-screen skins.
        let duoBounds = CGRect(x: 0, y: 0, width: 820, height: 740)
        let horizontalFold = FoldGeometry(division: CGRect(x: 0, y: 366, width: 820, height: 8),
                                          isFoldActive: true, isHorizontalFold: true, occlusions: [])
        let (upperLeaf, lowerLeaf) = requireValue(horizontalFold.split(in: duoBounds), "Horizontal split in \(duoBounds)")
        let adaptedDual = requireValue(standardVar.layout(in: duoBounds, bounds: duoBounds,
            mainAspect: GameSystem.ds.aspect, hasSecondScreen: true,
            fold: horizontalFold, adaptToFold: true, isNativeDuo: false), "Adapted dual-screen Duo layout")
        precondition(upperLeaf.contains(adaptedDual.gameplay.top),
                     "Duo main screen \(adaptedDual.gameplay.top) outside upper leaf \(upperLeaf)")
        precondition(lowerLeaf.contains(adaptedDual.gameplay.bottom),
                     "Duo touch screen \(adaptedDual.gameplay.bottom) outside lower leaf \(lowerLeaf)")
        precondition(lowerLeaf.contains(adaptedDual.backgroundRect),
                     "Duo background \(adaptedDual.backgroundRect) outside lower leaf \(lowerLeaf)")
        let crop = adaptedDual.backgroundCropRect
        precondition(crop.minY > 0 && crop.maxY <= 1.0001, "Duo crop expected 0 < minY and maxY <= 1.0001, got \(crop)")
        for frame in adaptedDual.importedFrames {
            precondition(encloses(adaptedDual.backgroundRect, frame),
                         "Duo control \(frame) outside adapted background \(adaptedDual.backgroundRect)")
        }

        let singleStandard = DeltaSkinVariant(width: 390, height: 844, background: "gb.png",
            screens: [SkinRect(x: 35, y: 50, width: 320, height: 288)],
            controls: [control("dpad", 20, 520), control("a", 300, 520), control("b", 230, 580),
                       control("start", 200, 720, 44, 44), control("select", 120, 720, 44, 44)])
        let adaptedSingle = requireValue(singleStandard.layout(in: duoBounds, bounds: duoBounds,
            mainAspect: GameSystem.gb.aspect, hasSecondScreen: false,
            fold: horizontalFold, adaptToFold: true, isNativeDuo: false), "Adapted single-screen Duo layout")
        precondition(upperLeaf.contains(adaptedSingle.gameplay.top),
                     "Game Boy screen \(adaptedSingle.gameplay.top) outside upper leaf \(upperLeaf)")
        expectEqual(adaptedSingle.gameplay.bottom, .zero, "Game Boy lower display on Duo")
        precondition(lowerLeaf.contains(adaptedSingle.backgroundRect),
                     "Game Boy background \(adaptedSingle.backgroundRect) outside lower leaf \(lowerLeaf)")
        let unadaptedSingle = requireValue(singleStandard.layout(in: duoBounds, bounds: duoBounds,
            mainAspect: GameSystem.gb.aspect, hasSecondScreen: false,
            fold: horizontalFold, adaptToFold: false, isNativeDuo: false), "Unadapted single-screen Duo layout")
        expectEqual(unadaptedSingle.backgroundCropRect, CGRect(x: 0, y: 0, width: 1, height: 1), "Unadapted Duo crop")

        let verticalFold = FoldGeometry(division: CGRect(x: 406, y: 0, width: 8, height: 740),
                                        isFoldActive: true, isHorizontalFold: false, occlusions: [])
        let (leftLeaf, _) = requireValue(verticalFold.split(in: duoBounds), "Vertical split in \(duoBounds)")
        let verticalStd = requireValue(singleStandard.layout(in: duoBounds, bounds: duoBounds,
            mainAspect: GameSystem.gb.aspect, hasSecondScreen: false,
            fold: verticalFold, adaptToFold: true, isNativeDuo: false), "Vertical Duo layout")
        precondition(leftLeaf.contains(verticalStd.canvas), "Vertical Duo canvas \(verticalStd.canvas) outside left leaf \(leftLeaf)")

        // Non-folded edge-to-edge skins on Dynamic Island phones (402x874 / 874x402 with 62pt occlusion):
        // canvas must fill full bounds (zero asymmetric gap or perpendicular bars) while keeping screen aspect intact.
        let p402Bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
        let p402Safe = CGRect(x: 0, y: 62, width: 402, height: 778)
        let p402Occlusion = FoldGeometry(division: nil, isFoldActive: false, isHorizontalFold: false,
                                         occlusions: [CGRect(x: 138, y: 11, width: 126, height: 37),
                                                      CGRect(x: 0, y: 0, width: 402, height: 62)])
        let edgePortrait3DS = DeltaSkinVariant(width: 390, height: 844, background: "p.png",
            screens: [SkinRect(x: 15, y: 80, width: 360, height: 216),
                      SkinRect(x: 55, y: 316, width: 280, height: 210)],
            controls: [control("dpad", 20, 560), control("a", 300, 560), control("b", 240, 620),
                       control("start", 200, 720, 44, 44), control("select", 120, 720, 44, 44),
                       control("menu", 170, 780, 44, 44)])
        let pEdgeLayout = requireValue(edgePortrait3DS.layout(in: p402Safe, bounds: p402Bounds,
            mainAspect: GameSystem.threeDS.aspect, hasSecondScreen: true,
            edgeToEdge: true, fold: p402Occlusion, adaptToFold: true, isNativeDuo: false), "402x874 3DS layout")
        expectEqual(pEdgeLayout.canvas, p402Bounds, "402x874 edge canvas")
        expectEqual(pEdgeLayout.backgroundRect, p402Bounds, "402x874 edge background")
        let portraitTop = pEdgeLayout.gameplay.top
        let portraitBottom = pEdgeLayout.gameplay.bottom
        precondition(abs(portraitTop.width / portraitTop.height - CGFloat(GameSystem.threeDS.aspect)) < 0.001,
                     "402x874 expected 5:3 top display, got \(portraitTop)")
        precondition(abs(portraitBottom.width / portraitBottom.height - 4.0 / 3.0) < 0.001,
                     "402x874 expected 4:3 lower display, got \(portraitBottom)")
        precondition(p402Bounds.contains(portraitTop), "Top display \(portraitTop) outside \(p402Bounds)")

        let l874Bounds = CGRect(x: 0, y: 0, width: 874, height: 402)
        let l874Safe = CGRect(x: 62, y: 0, width: 750, height: 381)
        let l874Occlusion = FoldGeometry(division: nil, isFoldActive: false, isHorizontalFold: false,
                                         occlusions: [CGRect(x: 0, y: 0, width: 62, height: 402)])
        let edgeLandscape3DS = DeltaSkinVariant(width: 844, height: 390, background: "l.png",
            screens: [SkinRect(x: 200, y: 20, width: 444, height: 266),
                      SkinRect(x: 650, y: 210, width: 140, height: 105)],
            controls: [control("dpad", 40, 140), control("a", 740, 80), control("b", 680, 130),
                       control("start", 460, 320, 44, 44), control("select", 360, 320, 44, 44),
                       control("menu", 550, 320, 44, 44)])
        let lEdgeLayout = requireValue(edgeLandscape3DS.layout(in: l874Safe, bounds: l874Bounds,
            mainAspect: GameSystem.threeDS.aspect, hasSecondScreen: true,
            edgeToEdge: true, fold: l874Occlusion, adaptToFold: true, isNativeDuo: false), "874x402 3DS layout")
        expectEqual(lEdgeLayout.canvas, l874Bounds, "874x402 edge canvas")
        expectEqual(lEdgeLayout.backgroundRect, l874Bounds, "874x402 edge background")
        let landscapeTop = lEdgeLayout.gameplay.top
        precondition(abs(landscapeTop.width / landscapeTop.height - CGFloat(GameSystem.threeDS.aspect)) < 0.001,
                     "874x402 expected 5:3 top display, got \(landscapeTop)")
        let dpad = requireValue(lEdgeLayout.hitFrames["dpad"], "874x402 D-pad target")
        precondition(l874Bounds.contains(dpad), "D-pad \(dpad) outside \(l874Bounds)")
        for frame in lEdgeLayout.importedFrames {
            precondition(encloses(lEdgeLayout.backgroundRect, frame),
                         "874x402 control \(frame) outside \(lEdgeLayout.backgroundRect)")
        }

        print("PASS: Delta/Manic stored/deflate/CRC, Duo inner/outer/splitView/cover selection, horizontal-fold skin adapter, vertical leaf isolation, edgeToEdge Dynamic Island bounds alignment, six-system metadata and aspect-correct layouts")
    }
}
