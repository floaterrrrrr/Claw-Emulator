// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@main enum SkinTests {
    static func checkMinimalFloating(in safe: CGRect, bounds: CGRect? = nil,
                                     fold: FoldGeometry = .none, expectLarger: Bool = false) {
        guard let normal = ControllerSkinLayout.minimalFloating(in: safe, bounds: bounds, fold: fold),
              let larger = ControllerSkinLayout.minimalFloating(in: safe, bounds: bounds,
                                                               largerTouchScreen: true, fold: fold) else {
            fatalError("Minimal Floating did not fit \(safe) with \(fold)")
        }
        let keys = Set(["circle", "dpad", "l", "r", "x", "y", "a", "b", "start", "select", "menu"])
        let noStats = ControllerSkinLayout.minimalFloating(in: safe, bounds: bounds, showStats: false, fold: fold)!
        precondition(noStats.gameplay.top.width >= normal.gameplay.top.width - 0.001)
        precondition(noStats.hitFrames == normal.hitFrames && noStats.gameplay.bottom == normal.gameplay.bottom)
        if fold == .none && safe.width < safe.height {
            precondition(abs(normal.gameplay.top.width - safe.width) < 0.001)
            precondition(normal.gameplay.circle.maxX < normal.gameplay.bottom.minX)
            precondition(normal.gameplay.bottom.maxX < normal.gameplay.face.minX)
        }
        // A fit through fractional aspect ratios can round a flush edge a
        // fraction of a point past its slot (e.g. a 328pt high Duo leaf).
        func contains(_ area: CGRect, _ frame: CGRect) -> Bool {
            area.insetBy(dx: -0.001, dy: -0.001).contains(frame)
        }
        precondition(larger.gameplay.bottom.width >= normal.gameplay.bottom.width - 0.001)
        if expectLarger {
            precondition(larger.gameplay.bottom.width > normal.gameplay.bottom.width + 0.001,
                         "Larger touch screen had no effect on \(safe)")
        }
        for layout in [normal, larger] {
            precondition(layout.proportionalScreens(enabled: false) == layout)
            let proportional = layout.proportionalScreens(enabled: true)
            precondition(proportional.hitFrames == layout.hitFrames && proportional.artFrames == layout.artFrames)
            precondition(abs(proportional.gameplay.top.height - proportional.gameplay.bottom.height) < 0.001)
            for (slot, image) in [(layout.gameplay.top, proportional.gameplay.top),
                                  (layout.gameplay.bottom, proportional.gameplay.bottom)] {
                precondition(contains(slot, image))
            }
            for variant in [layout, proportional] {
                let game = variant.gameplay
                precondition(variant.isMinimalFloating && variant.quickSave.isEmpty && variant.quickLoad.isEmpty)
                precondition(Set(variant.hitFrames.keys) == keys && Set(variant.artFrames.keys) == keys)
                precondition(variant.hitFrames["menu"] == game.gear)
                precondition(abs(game.top.width / game.top.height - 5.0 / 3) < 0.001)
                precondition(abs(game.bottom.width / game.bottom.height - 4.0 / 3) < 0.001)
                for key in keys {
                    let hit = variant.hitFrames[key]!, art = variant.artFrames[key]!
                    precondition(hit.width >= 44 && hit.height >= 44, "\(key) too small on \(safe)")
                    precondition(!art.isEmpty && hit.contains(CGPoint(x: art.midX, y: art.midY)))
                }
                var frames = variant.hitFrames
                frames["top"] = game.top
                frames["bottom"] = game.bottom
                frames["status"] = game.hud
                if let (first, second) = fold.split(in: safe) {
                    precondition(contains(first, game.top) && contains(second, game.bottom))
                    for frame in frames.values {
                        precondition(contains(first, frame) || contains(second, frame), "Crossed fold: \(frame)")
                    }
                }
                for (name, frame) in frames {
                    precondition(contains(safe, frame) && !frame.isEmpty, "Unsafe \(name) on \(safe)")
                    for occlusion in fold.occlusions {
                        precondition(!frame.intersects(occlusion), "\(name) intersects cutout \(occlusion)")
                    }
                    for (other, target) in frames where name < other {
                        let overlap = frame.intersection(target)
                        precondition(overlap.isNull || overlap.width < 0.01 || overlap.height < 0.01,
                                     "\(name) and \(other) overlap on \(safe)")
                    }
                }
            }
        }
    }

    static func main() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let skin = try JSONDecoder().decode(ControllerSkin.self, from: data)
        precondition(skin.isValid)
        let sizes = [CGSize(width: 667, height: 354), CGSize(width: 700, height: 340),
                     CGSize(width: 750, height: 381), CGSize(width: 832, height: 419)]
        for size in sizes {
            let safe = CGRect(origin: CGPoint(x: 62, y: 24), size: size)
            guard let layout = ControllerSkinLayout.make(skin: skin, in: safe) else {
                fatalError("Skin does not fit \(size)")
            }
            precondition(!layout.isMinimalFloating)
            for control in skin.controls {
                let art = layout.artFrames[control.key]!, hit = layout.hitFrames[control.key]!
                precondition(abs(art.midX - hit.midX) < 0.001 && abs(art.midY - hit.midY) < 0.001)
                precondition(hit.width >= 44 && hit.height >= 44 && safe.contains(hit))
            }
            let game = layout.gameplay
            let proportional = layout.proportionalScreens(enabled: true)
            precondition(proportional.hitFrames == layout.hitFrames)
            precondition(abs(proportional.gameplay.top.width / 400 - proportional.gameplay.bottom.width / 320) < 0.001)
            for (slot, display) in [(game.top, proportional.gameplay.top), (game.bottom, proportional.gameplay.bottom)] {
                precondition(display.minX >= slot.minX - 0.001 && display.maxX <= slot.maxX + 0.001 &&
                             display.minY >= slot.minY - 0.001 && display.maxY <= slot.maxY + 0.001)
            }
            precondition(abs(game.top.width / game.top.height - 5.0 / 3) < 0.001)
            precondition(abs(game.bottom.width / game.bottom.height - 4.0 / 3) < 0.001)
            precondition(game.top.maxX < game.bottom.minX)
            precondition(game.dpad.maxY <= game.circle.minY)
            precondition(game.face.maxY <= game.bottom.minY)
            precondition(layout.quickSave.width >= 44 && layout.quickSave.height >= 44)
            precondition(layout.quickLoad.width >= 44 && layout.quickLoad.height >= 44)
            precondition(layout.quickSave.maxX < game.gear.minX && game.gear.maxX < layout.quickLoad.minX)
            precondition(layout.quickSave.maxY < game.top.minY)
            precondition(game.circle.maxX < game.top.minX)
            precondition(game.top.width * game.top.height > game.bottom.width * game.bottom.height * 2.5)
            precondition(game.bottom.width >= 168, "Touch display regressed to the old narrow column")
            precondition(abs(game.circle.minY - game.dpad.maxY - 24) < 0.001)
            precondition(abs(game.circle.midX - game.dpad.midX) < 0.001,
                         "Movement controls lost their common vertical centerline")
            precondition(game.face.minY >= safe.minY + 40, "ABXY collided with the header")
            precondition(game.face.width == 132, "Touch display size changed the ABXY targets")
            precondition(abs(game.face.midX - game.bottom.midX) < 0.001,
                         "ABXY should align with the touch display below it")
            precondition(safe.contains(layout.canvas))
            precondition(safe.contains(layout.quickSave) && safe.contains(layout.quickLoad))
        }
        for size in [CGSize(width: 320, height: 560), CGSize(width: 375, height: 647), CGSize(width: 402, height: 778), CGSize(width: 440, height: 860)] {
            let safe = CGRect(origin: CGPoint(x: 12, y: 62), size: size)
            let portrait = ControllerSkinLayout.make(skin: skin, in: safe)!
            precondition(!portrait.gameplay.landscape)
            precondition(portrait.gameplay.top.maxY < portrait.gameplay.bottom.minY)
            precondition(portrait.gameplay.face.maxY < portrait.quickLoad.minY)
            precondition(portrait.hitFrames.count == 10)
            precondition(portrait.gameplay.gear.width == 44)
            precondition(abs(portrait.gameplay.top.height - portrait.gameplay.bottom.height) < 0.001,
                         "3DS displays should retain matching physical heights")
            precondition(abs(portrait.gameplay.top.midX - safe.midX) < 0.001)
            precondition(abs(portrait.gameplay.bottom.midX - safe.midX) < 0.001)
        }
        precondition(ControllerSkinLayout.make(skin: skin, in: CGRect(x: 0, y: 0, width: 568, height: 300)) == nil)
        for size in sizes {
            let safe = CGRect(origin: CGPoint(x: 62, y: 24), size: size)
            let normal = ControllerSkinLayout.make(skin: skin, in: safe)!
            let larger = ControllerSkinLayout.make(skin: skin, in: safe, largerTouchScreen: true)!
            precondition(larger.gameplay.bottom.width > normal.gameplay.bottom.width)
            precondition(larger.gameplay.face == normal.gameplay.face || larger.gameplay.face.size == normal.gameplay.face.size)
        }
        // The shell must fill the display without shrinking the safe controls
        // into the fixed artwork aspect ratio. Exercise both cutout sides and
        // a nonzero container origin, as well as the iPhone 14/17/Max sizes.
        let phones: [(CGSize, CGFloat, CGFloat)] = [
            (CGSize(width: 667, height: 375), 0, 21),
            (CGSize(width: 844, height: 390), 59, 21),
            (CGSize(width: 874, height: 402), 62, 21),
            (CGSize(width: 956, height: 440), 62, 21)
        ]
        for (size, cutout, home) in phones {
            for cutoutOnLeft in [false, true] {
                let bounds = CGRect(origin: CGPoint(x: 11, y: 17), size: size)
                let left = cutoutOnLeft ? cutout : max(0, cutout - 3)
                let right = cutoutOnLeft ? max(0, cutout - 3) : cutout
                let safe = CGRect(x: bounds.minX + left, y: bounds.minY,
                                  width: bounds.width - left - right, height: bounds.height - home)
                let layout = ControllerSkinLayout.make(skin: skin, in: safe, bounds: bounds)!
                precondition(layout.canvas == bounds, "Shell left an avoidable outer border")
                let game = layout.gameplay
                let targets = Array(layout.hitFrames.values) + [game.top, game.bottom, game.hud,
                                                               game.gear, layout.quickSave, layout.quickLoad]
                precondition(targets.allSatisfy { safe.contains($0) }, "Content crossed a physical safe area")
                precondition(abs(game.top.width / game.top.height - 5.0 / 3) < 0.001)
                precondition(abs(game.bottom.width / game.bottom.height - 4.0 / 3) < 0.001)
                // Preserve the main display's dominance while allocating more
                // width to the requested larger touch display.
                if size.width == 874 { precondition(game.top.width > safe.width * 0.55) }
                for i in targets.indices {
                    for j in targets.indices where j > i {
                        let overlap = targets[i].intersection(targets[j])
                        precondition(overlap.isNull || overlap.width < 0.01 || overlap.height < 0.01,
                                     "Overlapping screens or controls on \(size)")
                    }
                }
            }
        }
        // Keep static skin artwork at Retina scale on phones, with a bounded
        // backing bitmap even for unexpectedly large viewports/display scales.
        for size in [CGSize(width: 402, height: 874), CGSize(width: 956, height: 440),
                     CGSize(width: 4096, height: 4096)] {
            for requested in [CGFloat(1), 2, 3, 4] {
                let scale = SkinRasterBudget.scale(for: size, displayScale: requested)!
                precondition(scale > 0 && scale <= requested && scale <= 3)
                precondition(size.width * size.height * scale * scale <= SkinRasterBudget.maxPixels + 0.001)
            }
        }
        precondition(SkinRasterBudget.scale(for: CGSize(width: 402, height: 874), displayScale: 3) == 3)
        precondition(SkinRasterBudget.scale(for: .zero, displayScale: 3) == nil)
        precondition(SkinRasterBudget.scale(for: CGSize(width: CGFloat.infinity, height: 10), displayScale: 3) == nil)
        precondition(SkinRasterBudget.scale(for: CGSize(width: 100, height: 100), displayScale: .nan) == nil)

        // Built-in Obsidian layout across iPhone Duo horizontal and vertical folds.
        let duoBounds = CGRect(x: 0, y: 0, width: 820, height: 740)
        let horizontalFold = FoldGeometry(division: CGRect(x: 0, y: 366, width: 820, height: 8),
                                          isFoldActive: true, isHorizontalFold: true, occlusions: [])
        let verticalFold = FoldGeometry(division: CGRect(x: 406, y: 0, width: 8, height: 740),
                                        isFoldActive: true, isHorizontalFold: false, occlusions: [])
        for (fold, label) in [(horizontalFold, "horizontal"), (verticalFold, "vertical")] {
            let (first, second) = fold.split(in: duoBounds)!
            for dual in [true, false] {
                let layout = ControllerSkinLayout.make(skin: skin, in: duoBounds, bounds: duoBounds,
                                                       mainAspect: dual ? 5.0 / 3 : 3.0 / 2,
                                                       hasSecondScreen: dual, hasAnalog: dual, fold: fold)!
                let prop = layout.proportionalScreens(enabled: dual)
                precondition(prop.backgroundRect == layout.backgroundRect)
                precondition(prop.backgroundCropRect == layout.backgroundCropRect)
                if label == "horizontal" {
                    precondition(layout.backgroundRect == second)
                }
                var targets = Array(layout.hitFrames.values) + [layout.gameplay.top, layout.gameplay.gear,
                                                               layout.quickSave, layout.quickLoad]
                if dual { targets.append(layout.gameplay.bottom) }
                for t in targets {
                    precondition(t.width >= 44 && t.height >= 44)
                    precondition(first.contains(t) || second.contains(t),
                                 "Obsidian Duo \(label) crossed crease: \(t)")
                }
                for i in targets.indices {
                    for j in targets.indices where j > i {
                        let overlap = targets[i].intersection(targets[j])
                        precondition(overlap.isNull || overlap.width < 0.01 || overlap.height < 0.01)
                    }
                }
            }
        }
        precondition(ControllerSkinLayout.minimalFloating(in: .zero) == nil)
        precondition(ControllerSkinLayout.minimalFloating(in: duoBounds, bounds: .zero) == nil)
        let floatingSizes = [CGSize(width: 320, height: 560), CGSize(width: 375, height: 647),
                             CGSize(width: 402, height: 778), CGSize(width: 440, height: 860),
                             CGSize(width: 568, height: 300), CGSize(width: 667, height: 354),
                             CGSize(width: 750, height: 381), CGSize(width: 832, height: 419)]
        for size in floatingSizes {
            let safe = CGRect(origin: CGPoint(x: 62, y: 24), size: size)
            checkMinimalFloating(in: safe, bounds: safe.insetBy(dx: -48, dy: -20),
                                 expectLarger: size.width == 750)
        }
        let camera = CGRect(x: 380, y: 0, width: 60, height: 28)
        for fold in [horizontalFold, verticalFold] {
            checkMinimalFloating(in: duoBounds, fold: fold)
            let cutout = fold.isHorizontalFold ? camera : camera.offsetBy(dx: 220, dy: 0)
            let occluded = FoldGeometry(division: fold.division, isFoldActive: true,
                                        isHorizontalFold: fold.isHorizontalFold, occlusions: [cutout])
            checkMinimalFloating(in: duoBounds, fold: occluded)
        }
        checkMinimalFloating(in: duoBounds, fold: FoldGeometry(occlusions: [camera]))
        if let overlay = try? String(contentsOfFile: "App/VirtualSkinOverlay.swift", encoding: .utf8) {
            precondition(!overlay.contains("line.3.horizontal"),
                         "Minimal Floating menu must not render hamburger lines alongside gearshape")
            precondition(overlay.contains("\"gearshape\""),
                         "Minimal Floating menu must render a single centered gearshape icon")
        }
        if let screen = try? String(contentsOfFile: "App/GameScreen.swift", encoding: .utf8) {
            precondition(screen.contains("button.setImage(nil, for: .normal)"),
                         "GameController.configureFooter must clear legacy UIButton image when custom menu art is used")
        }
        print("PASS: Obsidian and Minimal Floating layouts, single gearshape menu icon, Duo folds, cutouts, proportional screens, 44pt targets, aspect ratios and Retina skin raster budget")
    }
}
