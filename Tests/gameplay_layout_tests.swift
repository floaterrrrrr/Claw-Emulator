// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@main struct LayoutTests {
    static func main() {
        // Physical safe rectangles: small iPhone, iPhone 17, Max; both rotations.
        let sizes = [CGSize(width: 375, height: 647), CGSize(width: 402, height: 778),
                     CGSize(width: 440, height: 860), CGSize(width: 667, height: 354),
                     CGSize(width: 750, height: 381), CGSize(width: 832, height: 419)]
        for size in sizes {
            for larger in [false, true] {
                let safe = CGRect(origin: CGPoint(x: 62, y: 24), size: size)
                let layout = GameplayLayout.make(in: safe, largerTouchScreen: larger)
                let proportional = layout.proportionalScreens(enabled: true)
                precondition(abs(proportional.top.width / 400 - proportional.bottom.width / 320) < 0.001)
                precondition(abs(proportional.top.height - proportional.bottom.height) < 0.001)
                for (slot, display) in [(layout.top, proportional.top), (layout.bottom, proportional.bottom)] {
                    precondition(display.minX >= slot.minX - 0.001 && display.maxX <= slot.maxX + 0.001 &&
                                 display.minY >= slot.minY - 0.001 && display.maxY <= slot.maxY + 0.001)
                }
                precondition(proportional.face == layout.face && proportional.dpad == layout.dpad)
                precondition(layout.proportionalScreens(enabled: false) == layout)
                let frames = [layout.top, layout.bottom, layout.circle, layout.dpad, layout.face,
                              layout.leftShoulder, layout.rightShoulder, layout.select, layout.start, layout.gear]
                for frame in frames {
                    precondition(frame.width >= 44 && frame.height >= 44, "Small touch target: \(size), \(frame)")
                    precondition(safe.contains(frame), "Unsafe frame: \(size), \(frame)")
                }
                for i in frames.indices {
                    for j in frames.indices where j > i {
                        let intersection = frames[i].intersection(frames[j])
                        precondition(intersection.isNull || intersection.width < 0.01 || intersection.height < 0.01,
                                     "Overlapping controls/screens: \(size), \(i), \(j)")
                    }
                }
                precondition(abs(layout.top.width / layout.top.height - 5.0 / 3.0) < 0.001)
                precondition(abs(layout.bottom.width / layout.bottom.height - 4.0 / 3.0) < 0.001)
                if layout.landscape {
                    precondition(layout.top.maxX <= layout.bottom.minX)
                    precondition(layout.face.maxY <= layout.bottom.minY)
                    precondition(layout.dpad.maxY <= layout.circle.minY)
                    precondition(layout.circle.maxX <= layout.top.minX)
                    precondition(layout.top.width * layout.top.height > layout.bottom.width * layout.bottom.height * 3)
                } else {
                    precondition(layout.top.maxY <= layout.bottom.minY)
                }
            }
        }
        let directions: [(CGPoint, DPadAxes)] = [
            (CGPoint(x: 50, y: 50), DPadAxes(horizontal: 0, vertical: 0)),
            (CGPoint(x: 0, y: 50), DPadAxes(horizontal: -1, vertical: 0)),
            (CGPoint(x: 100, y: 50), DPadAxes(horizontal: 1, vertical: 0)),
            (CGPoint(x: 50, y: 0), DPadAxes(horizontal: 0, vertical: 1)),
            (CGPoint(x: 50, y: 100), DPadAxes(horizontal: 0, vertical: -1)),
            (CGPoint(x: 0, y: 0), DPadAxes(horizontal: -1, vertical: 1)),
            (CGPoint(x: 100, y: 100), DPadAxes(horizontal: 1, vertical: -1))]
        for (point, expected) in directions { precondition(DPadAxes.at(point, size: CGSize(width: 100, height: 100)) == expected) }
        precondition(DPadAxes.at(CGPoint(x: Double.nan, y: 0), size: .zero) == DPadAxes(horizontal: 0, vertical: 0))

        // iPhone Duo horizontal folds (active thick crease + flat zero-thickness crease + camera occlusion)
        let duoBounds = CGRect(x: 0, y: 0, width: 820, height: 740)
        let horizontalCases = [
            FoldGeometry(division: CGRect(x: 0, y: 366, width: 820, height: 8), isFoldActive: true,
                         isHorizontalFold: true, occlusions: [CGRect(x: 380, y: 0, width: 60, height: 28)]),
            FoldGeometry(division: CGRect(x: 0, y: 370, width: 820, height: 0), isFoldActive: false,
                         isHorizontalFold: true, occlusions: [])
        ]
        for fold in horizontalCases {
            for dual in [true, false] {
                let layout = GameplayLayout.make(in: duoBounds, largerTouchScreen: false,
                                               mainAspect: dual ? 5.0 / 3.0 : 3.0 / 2.0,
                                               hasSecondScreen: dual, fold: fold)
                let crease = fold.division!
                let (upper, lower) = fold.split(in: duoBounds)!
                precondition(upper.contains(layout.top), "Top screen escaped upper leaf")
                for occ in fold.occlusions { precondition(!layout.top.intersects(occ)) }
                var targets = [layout.dpad, layout.face, layout.leftShoulder, layout.rightShoulder,
                               layout.select, layout.start, layout.gear]
                if dual {
                    targets.append(contentsOf: [layout.bottom, layout.circle])
                    precondition(abs(layout.bottom.width / layout.bottom.height - 4.0 / 3.0) < 0.001)
                    let prop = layout.proportionalScreens(enabled: true)
                    precondition(abs(prop.top.height - prop.bottom.height) < 0.001)
                    precondition(upper.contains(prop.top) && lower.contains(prop.bottom))
                } else {
                    precondition(layout.bottom == .zero)
                }
                for frame in targets {
                    precondition(lower.contains(frame), "Lower deck item escaped lower leaf: \(frame)")
                    precondition(frame.width >= 44 && frame.height >= 44)
                    precondition(!frame.intersects(crease))
                }
                let all = [layout.top] + targets
                for i in all.indices {
                    for j in all.indices where j > i {
                        let overlap = all[i].intersection(all[j])
                        precondition(overlap.isNull || overlap.width < 0.01 || overlap.height < 0.01)
                    }
                }
            }
        }

        // iPhone Duo vertical fold (Book pose): zero screens/controls cross the crease.
        let verticalFold = FoldGeometry(division: CGRect(x: 406, y: 0, width: 8, height: 740),
                                        isFoldActive: true, isHorizontalFold: false, occlusions: [])
        let (leftLeaf, rightLeaf) = verticalFold.split(in: duoBounds)!
        for dual in [true, false] {
            let layout = GameplayLayout.make(in: duoBounds, mainAspect: dual ? 5.0 / 3.0 : 3.0 / 2.0,
                                           hasSecondScreen: dual, fold: verticalFold)
            precondition(leftLeaf.contains(layout.top))
            var all = [layout.top, layout.dpad, layout.face, layout.leftShoulder, layout.rightShoulder,
                       layout.select, layout.start, layout.gear]
            if dual { all.append(contentsOf: [layout.bottom, layout.circle]) }
            for frame in all {
                precondition(frame.width >= 44 && frame.height >= 44)
                precondition(leftLeaf.contains(frame) || rightLeaf.contains(frame),
                             "Book pose control/screen straddled vertical crease: \(frame)")
            }
            for i in all.indices {
                for j in all.indices where j > i {
                    let overlap = all[i].intersection(all[j])
                    precondition(overlap.isNull || overlap.width < 0.01 || overlap.height < 0.01)
                }
            }
        }
        // Clean controller view state and fullscreen layout without touch control reservations.
        let cleanOff = CleanControllerViewState(hideControlsWithController: false, controllerConnected: true, externalDisplayConnected: false)
        precondition(!cleanOff.hideOnScreenControls && !cleanOff.expandHandsetScreens)
        let cleanDisconnected = CleanControllerViewState(hideControlsWithController: true, controllerConnected: false, externalDisplayConnected: false)
        precondition(!cleanDisconnected.hideOnScreenControls && !cleanDisconnected.expandHandsetScreens)
        let cleanHandset = CleanControllerViewState(hideControlsWithController: true, controllerConnected: true, externalDisplayConnected: false)
        precondition(cleanHandset.hideOnScreenControls && cleanHandset.expandHandsetScreens)
        let cleanTV = CleanControllerViewState(hideControlsWithController: true, controllerConnected: true, externalDisplayConnected: true)
        precondition(cleanTV.hideOnScreenControls && !cleanTV.expandHandsetScreens)
        // All skins, including Minimal Floating, share the same visibility gate.
        precondition(cleanOff.allowsSkin && cleanDisconnected.allowsSkin)
        precondition(!cleanHandset.allowsSkin && !cleanTV.allowsSkin)
        let externalOnly = CleanControllerViewState(hideControlsWithController: false,
                                                   controllerConnected: false, externalDisplayConnected: true)
        precondition(!externalOnly.allowsSkin && !externalOnly.hideOnScreenControls)

        let phonePortrait = CGRect(x: 0, y: 59, width: 393, height: 759)
        let standardDual = GameplayLayout.make(in: phonePortrait, mainAspect: 5.0 / 3.0, hasSecondScreen: true)
        let fullscreenDual = GameplayLayout.makeFullscreen(in: phonePortrait, mainAspect: 5.0 / 3.0, hasSecondScreen: true)
        precondition(phonePortrait.contains(fullscreenDual.top) && phonePortrait.contains(fullscreenDual.bottom))
        precondition(fullscreenDual.top.width * fullscreenDual.top.height > standardDual.top.width * standardDual.top.height)
        precondition(fullscreenDual.dpad == .zero && fullscreenDual.face == .zero && fullscreenDual.gear == .zero)
        let dualOverlap = fullscreenDual.top.intersection(fullscreenDual.bottom)
        precondition(dualOverlap.isNull || dualOverlap.width < 0.01 || dualOverlap.height < 0.01)

        let phoneLandscape = CGRect(x: 59, y: 0, width: 734, height: 372)
        let fullscreenSingle = GameplayLayout.makeFullscreen(in: phoneLandscape, mainAspect: 3.0 / 2.0, hasSecondScreen: false)
        precondition(phoneLandscape.contains(fullscreenSingle.top) && fullscreenSingle.bottom == .zero)
        precondition(fullscreenSingle.dpad == .zero && fullscreenSingle.face == .zero && fullscreenSingle.gear == .zero)

        let proportionalFull = fullscreenDual.proportionalScreens(enabled: true)
        precondition(phonePortrait.contains(proportionalFull.top) && phonePortrait.contains(proportionalFull.bottom))

        let horizontalFold = FoldGeometry(division: CGRect(x: 0, y: 366, width: 820, height: 8),
                                          isFoldActive: true, isHorizontalFold: true, occlusions: [])
        let (topLeaf, bottomLeaf) = horizontalFold.split(in: duoBounds)!
        let foldFull = GameplayLayout.makeFullscreen(in: duoBounds, mainAspect: 5.0 / 3.0, hasSecondScreen: true, fold: horizontalFold)
        precondition(topLeaf.contains(foldFull.top) && bottomLeaf.contains(foldFull.bottom))

        print("PASS: six phone safe areas, Duo horizontal/vertical fold geometry with occlusions, clean controller fullscreen layout, no overlap, 44pt targets, aspect ratios, diagonal/neutral input")
    }
}
