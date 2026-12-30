// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum GameplayOrientation: String, CaseIterable, Identifiable {
    case automatic, landscape, portrait
    var id: String { rawValue }
    var title: String {
        switch self { case .automatic: return "Auto"; case .landscape: return "Landscape"; case .portrait: return "Portrait" }
    }
}

struct FoldGeometry: Equatable, Sendable {
    let division: CGRect?
    let isFoldActive: Bool
    let isHorizontalFold: Bool
    let occlusions: [CGRect]

    init(division: CGRect? = nil, isFoldActive: Bool = false, isHorizontalFold: Bool = false, occlusions: [CGRect] = []) {
        self.division = division
        self.isFoldActive = isFoldActive
        self.isHorizontalFold = isHorizontalFold
        self.occlusions = occlusions
    }

    static let none = FoldGeometry()

    var hasDivision: Bool {
        guard let division else { return false }
        return !division.isNull &&
            division.minX.isFinite && division.minY.isFinite &&
            division.width.isFinite && division.height.isFinite &&
            (division.width > 0 || division.height > 0)
    }

    static func trim(_ rect: CGRect, avoiding occlusions: [CGRect], padding: CGFloat = 4,
                     minWidth: CGFloat = 44, minHeight: CGFloat = 44) -> CGRect {
        var current = rect
        for occlusion in occlusions where occlusion.width > 0 && occlusion.height > 0 {
            let padded = occlusion.insetBy(dx: -padding, dy: -padding)
            guard current.intersects(padded) else { continue }
            let candidates = [
                CGRect(x: current.minX, y: current.minY, width: current.width, height: padded.minY - current.minY),
                CGRect(x: current.minX, y: padded.maxY, width: current.width, height: current.maxY - padded.maxY),
                CGRect(x: current.minX, y: current.minY, width: padded.minX - current.minX, height: current.height),
                CGRect(x: padded.maxX, y: current.minY, width: current.maxX - padded.maxX, height: current.height)
            ].filter { $0.width >= minWidth && $0.height >= minHeight }
            if let best = candidates.max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
                current = best
            }
        }
        return current
    }

    func split(in safe: CGRect, margin: CGFloat = 6) -> (first: CGRect, second: CGRect)? {
        guard let division, hasDivision else { return nil }
        if isHorizontalFold {
            let upperMaxY = min(safe.maxY, division.minY - margin)
            let lowerMinY = max(safe.minY, division.maxY + margin)
            guard upperMaxY > safe.minY + 44, safe.maxY > lowerMinY + 44 else { return nil }
            let upper = Self.trim(CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: upperMaxY - safe.minY),
                                  avoiding: occlusions, minWidth: 80, minHeight: 44)
            let lower = Self.trim(CGRect(x: safe.minX, y: lowerMinY, width: safe.width, height: safe.maxY - lowerMinY),
                                  avoiding: occlusions, minWidth: 80, minHeight: 44)
            guard upper.width >= 80, upper.height >= 44, lower.width >= 80, lower.height >= 44 else { return nil }
            return (upper, lower)
        }
        let leftMaxX = min(safe.maxX, division.minX - margin)
        let rightMinX = max(safe.minX, division.maxX + margin)
        guard leftMaxX > safe.minX + 80, safe.maxX > rightMinX + 80 else { return nil }
        let left = Self.trim(CGRect(x: safe.minX, y: safe.minY, width: leftMaxX - safe.minX, height: safe.height),
                             avoiding: occlusions, minWidth: 80, minHeight: 44)
        let right = Self.trim(CGRect(x: rightMinX, y: safe.minY, width: safe.maxX - rightMinX, height: safe.height),
                              avoiding: occlusions, minWidth: 80, minHeight: 44)
        guard left.width >= 80, left.height >= 44, right.width >= 80, right.height >= 44 else { return nil }
        return (left, right)
    }
}

struct GameplayLayout: Equatable {
    let landscape: Bool
    let top, bottom, circle, dpad, face, leftShoulder, rightShoulder, select, start, hud, gear: CGRect

    func proportionalScreens(enabled: Bool) -> GameplayLayout {
        guard enabled, top.width > 0, bottom.width > 0, top.height > 0, bottom.height > 0 else { return self }
        // Fit a common pixels-to-points scale into the authored screen slots.
        // Both displays retain their full 400x240 / 320x240 image; controls
        // never move into a display and a narrow landscape slot cannot crop it.
        let scale = min(top.width / 400, top.height / 240, bottom.width / 320, bottom.height / 240)
        let main = CGRect(x: top.midX - 200 * scale, y: top.midY - 120 * scale,
                          width: 400 * scale, height: 240 * scale)
        let touch = CGRect(x: bottom.midX - 160 * scale, y: bottom.midY - 120 * scale,
                           width: 320 * scale, height: 240 * scale)
        return GameplayLayout(landscape: landscape, top: main, bottom: touch,
            circle: circle, dpad: dpad, face: face, leftShoulder: leftShoulder, rightShoulder: rightShoulder,
            select: select, start: start, hud: hud, gear: gear)
    }

    static func make(in safe: CGRect, largerTouchScreen: Bool = false,
                     mainAspect: CGFloat = 5 / 3, hasSecondScreen: Bool = true,
                     fold: FoldGeometry = .none) -> GameplayLayout {
        if let (first, second) = fold.split(in: safe) {
            return makeFolded(first: first, second: second, horizontal: fold.isHorizontalFold,
                              largerTouchScreen: largerTouchScreen, mainAspect: mainAspect,
                              hasSecondScreen: hasSecondScreen)
        }
        let activeSafe = fold.occlusions.isEmpty ? safe
            : FoldGeometry.trim(safe, avoiding: fold.occlusions, minWidth: 160, minHeight: 160)
        let landscape = activeSafe.width > activeSafe.height
        let b = activeSafe.insetBy(dx: landscape ? 8 : 12, dy: 6)
        if landscape {
            let leftWidth = min(120, max(104, b.height * 0.30))
            let rightWidth = min(largerTouchScreen ? 160 : 144,
                                 max(132, b.height * (largerTouchScreen ? 0.42 : 0.36)))
            let center = CGRect(x: b.minX + leftWidth + 12, y: b.minY,
                                width: b.width - leftWidth - rightWidth - 24, height: b.height)
            // Fit the complete 5:3 main image into its own column. The touch
            // display uses the space below ABXY, never covers the main image.
            let mainArea = CGRect(x: center.minX, y: b.minY + 28,
                                  width: center.width, height: b.height - 80)
            let mainWidth = min(mainArea.width, mainArea.height * mainAspect)
            let mainHeight = mainWidth / mainAspect
            let top = CGRect(x: mainArea.midX - mainWidth / 2, y: mainArea.midY - mainHeight / 2,
                             width: mainWidth, height: mainHeight)
            let movement = min(leftWidth, (b.height - 68) / 2)
            let rightX = b.maxX - rightWidth
            let bottom = hasSecondScreen ? CGRect(x: rightX, y: b.maxY - rightWidth * 0.75,
                                width: rightWidth, height: rightWidth * 0.75) : .zero
            return GameplayLayout(landscape: true, top: top, bottom: bottom,
                circle: CGRect(x: b.minX + (leftWidth - movement) / 2, y: b.maxY - movement - 6, width: movement, height: movement),
                dpad: CGRect(x: b.minX + (leftWidth - movement) / 2, y: b.minY + 52, width: movement, height: movement),
                face: CGRect(x: rightX, y: b.minY + 52, width: rightWidth, height: rightWidth),
                leftShoulder: CGRect(x: b.minX, y: b.minY, width: leftWidth, height: 44),
                rightShoulder: CGRect(x: rightX, y: b.minY, width: rightWidth - 52, height: 44),
                select: CGRect(x: center.midX - 76, y: b.maxY - 44, width: 68, height: 44),
                start: CGRect(x: center.midX + 8, y: b.maxY - 44, width: 68, height: 44),
                hud: CGRect(x: center.minX, y: b.minY, width: center.width, height: 22),
                gear: CGRect(x: b.maxX - 44, y: b.minY, width: 44, height: 44))
        }
        let faceSide: CGFloat = 132
        let movement = min(136, max(60, (b.width - faceSide - 24) / 2))
        let controlsHeight: CGFloat = 44 + 12 + max(faceSide, movement) + 6
        let secondScale = hasSecondScreen ? (4 / 3) / mainAspect : 0
        let heightPerWidth = 1 / mainAspect + secondScale * 0.75
        let width = min(b.width, max(100, (b.height - 52 - 24 - controlsHeight) / heightPerWidth))
        let top = CGRect(x: b.midX - width / 2, y: b.minY + 52, width: width, height: width / mainAspect)
        let secondaryWidth = min(width, width * secondScale)
        let bottom = hasSecondScreen ? CGRect(x: b.midX - secondaryWidth / 2, y: top.maxY + 12,
                                              width: secondaryWidth, height: secondaryWidth * 0.75) : .zero
        let controlY = max((hasSecondScreen ? bottom.maxY : top.maxY) + 12, b.maxY - controlsHeight)
        return GameplayLayout(landscape: false, top: top, bottom: bottom,
            circle: CGRect(x: b.minX, y: controlY + 56, width: movement, height: movement),
            dpad: CGRect(x: b.minX + movement + 12, y: controlY + 56, width: movement, height: movement),
            face: CGRect(x: b.maxX - faceSide, y: controlY + 56, width: faceSide, height: faceSide),
            leftShoulder: CGRect(x: b.minX, y: controlY, width: 64, height: 44),
            rightShoulder: CGRect(x: b.maxX - 64, y: controlY, width: 64, height: 44),
            select: CGRect(x: b.midX - 76, y: controlY, width: 68, height: 44),
            start: CGRect(x: b.midX + 8, y: controlY, width: 68, height: 44),
            hud: CGRect(x: activeSafe.minX, y: activeSafe.minY, width: activeSafe.width - 52, height: 44),
            gear: CGRect(x: activeSafe.maxX - 44, y: activeSafe.minY, width: 44, height: 44))
    }

    private static func makeFolded(first: CGRect, second: CGRect, horizontal: Bool,
                                   largerTouchScreen: Bool, mainAspect: CGFloat,
                                   hasSecondScreen: Bool) -> GameplayLayout {
        func fit(_ area: CGRect, aspect: CGFloat) -> CGRect {
            guard area.width > 0, area.height > 0, aspect > 0 else { return .zero }
            let width = min(area.width, area.height * aspect), height = width / aspect
            return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
        }
        if horizontal {
            let upper = first.insetBy(dx: 8, dy: 4)
            let lower = second.insetBy(dx: 8, dy: 4)
            let top = fit(upper, aspect: mainAspect)
            let shoulderW = min(84, max(56, lower.width * 0.14))
            let leftShoulder = CGRect(x: lower.minX, y: lower.minY, width: shoulderW, height: 44)
            let rightShoulder = CGRect(x: lower.maxX - shoulderW, y: lower.minY, width: shoulderW, height: 44)
            var gear = CGRect(x: lower.maxX - shoulderW - 50, y: lower.minY, width: 44, height: 44)
            var hud = CGRect(x: lower.minX + shoulderW + 8, y: lower.minY,
                             width: max(0, gear.minX - (lower.minX + shoulderW + 16)), height: 22)
            let bodyMinY = lower.minY + 50
            let bodyH = max(44, lower.maxY - bodyMinY)
            if !hasSecondScreen {
                let reserveFooter: CGFloat = bodyH >= 140 ? 50 : 0
                let padH = max(44, bodyH - reserveFooter)
                let sideCap = min(lower.width * 0.30, padH * 0.78)
                let dpadSide = min(168, max(76, sideCap))
                let faceSide = min(156, max(76, sideCap))
                let dpad = CGRect(x: lower.minX + 8, y: bodyMinY + (padH - dpadSide) / 2,
                                  width: dpadSide, height: dpadSide)
                let face = CGRect(x: lower.maxX - faceSide - 8, y: bodyMinY + (padH - faceSide) / 2,
                                  width: faceSide, height: faceSide)
                let ssY = reserveFooter > 0 ? lower.maxY - 44 : lower.minY
                let select = CGRect(x: lower.midX - 70, y: ssY, width: 64, height: 44)
                let start = CGRect(x: lower.midX + 6, y: ssY, width: 64, height: 44)
                return GameplayLayout(landscape: upper.width >= upper.height, top: top, bottom: .zero,
                    circle: .zero, dpad: dpad, face: face,
                    leftShoulder: leftShoulder, rightShoulder: rightShoulder,
                    select: select, start: start, hud: hud, gear: gear)
            }
            if lower.width >= 480 {
                let leftWidth = min(132, max(88, lower.width * 0.22))
                let rightWidth = min(largerTouchScreen ? 156 : 140, max(112, lower.width * 0.23))
                let showFooterRow = bodyH >= 190
                let centerArea = CGRect(x: lower.minX + leftWidth + 8, y: bodyMinY,
                                        width: max(80, lower.width - leftWidth - rightWidth - 16),
                                        height: max(44, bodyH - (showFooterRow ? 50 : 0)))
                let bottom = fit(centerArea, aspect: 4 / 3)
                let movement = min(leftWidth, max(56, (bodyH - 8) / 2))
                let dpad = CGRect(x: lower.minX + (leftWidth - movement) / 2, y: bodyMinY,
                                  width: movement, height: movement)
                let circle = CGRect(x: lower.minX + (leftWidth - movement) / 2, y: lower.maxY - movement,
                                    width: movement, height: movement)
                let faceSide = min(rightWidth, max(96, min(132, bodyH)))
                let face = CGRect(x: lower.maxX - rightWidth + (rightWidth - faceSide) / 2,
                                  y: bodyMinY + (bodyH - faceSide) / 2, width: faceSide, height: faceSide)
                let select: CGRect
                let start: CGRect
                if showFooterRow {
                    select = CGRect(x: centerArea.midX - 70, y: lower.maxY - 44, width: 64, height: 44)
                    start = CGRect(x: centerArea.midX + 6, y: lower.maxY - 44, width: 64, height: 44)
                } else {
                    select = CGRect(x: leftShoulder.maxX + 6, y: lower.minY, width: 60, height: 44)
                    start = CGRect(x: rightShoulder.minX - 66, y: lower.minY, width: 60, height: 44)
                    gear = CGRect(x: start.minX - 50, y: lower.minY, width: 44, height: 44)
                    hud = CGRect(x: select.maxX + 6, y: lower.minY, width: max(0, gear.minX - select.maxX - 12), height: 22)
                }
                return GameplayLayout(landscape: upper.width >= upper.height, top: top, bottom: bottom,
                    circle: circle, dpad: dpad, face: face,
                    leftShoulder: leftShoulder, rightShoulder: rightShoulder,
                    select: select, start: start, hud: hud, gear: gear)
            }
            // Narrow horizontal fold fallback: stacked bottom screen + compact controls in lower leaf.
            let faceSide: CGFloat = min(124, max(96, lower.width * 0.32))
            let movement = min(96, max(56, (lower.width - faceSide - 20) / 2))
            let controlsH = max(faceSide, movement)
            let bottomArea = CGRect(x: lower.minX, y: bodyMinY, width: lower.width,
                                    height: max(54, bodyH - controlsH - 54))
            let bottom = fit(bottomArea, aspect: 4 / 3)
            let ctrlY = bottom.maxY + 6
            let circle = CGRect(x: lower.minX, y: ctrlY, width: movement, height: movement)
            let dpad = CGRect(x: lower.minX + movement + 8, y: ctrlY, width: movement, height: movement)
            let face = CGRect(x: lower.maxX - faceSide, y: ctrlY, width: faceSide, height: faceSide)
            let select = CGRect(x: lower.midX - 70, y: lower.maxY - 44, width: 64, height: 44)
            let start = CGRect(x: lower.midX + 6, y: lower.maxY - 44, width: 64, height: 44)
            return GameplayLayout(landscape: false, top: top, bottom: bottom, circle: circle, dpad: dpad, face: face,
                leftShoulder: leftShoulder, rightShoulder: rightShoulder, select: select, start: start,
                hud: hud, gear: gear)
        }

        // Vertical fold (Book pose): primary display on first leaf, secondary/controls on second leaf,
        // and no screen or hitbox crossing the vertical crease.
        let left = first.insetBy(dx: 8, dy: 6)
        let right = second.insetBy(dx: 8, dy: 6)
        let shoulderW = min(76, max(52, right.width * 0.20))
        if !hasSecondScreen {
            let top = fit(left, aspect: mainAspect)
            let leftShoulder = CGRect(x: right.minX, y: right.minY, width: shoulderW, height: 44)
            let rightShoulder = CGRect(x: right.maxX - shoulderW, y: right.minY, width: shoulderW, height: 44)
            let gear = CGRect(x: rightShoulder.minX - 50, y: right.minY, width: 44, height: 44)
            let hud = CGRect(x: leftShoulder.maxX + 8, y: right.minY,
                             width: max(0, gear.minX - leftShoulder.maxX - 16), height: 22)
            let dpadSide = min(148, max(76, (right.width - 16) * 0.44))
            let faceSide = min(140, max(76, (right.width - 16) * 0.44))
            let padCenterY = right.minY + 52 + max(dpadSide, faceSide) / 2 + max(0, (right.height - 108 - max(dpadSide, faceSide)) / 2)
            let dpad = CGRect(x: right.minX, y: padCenterY - dpadSide / 2, width: dpadSide, height: dpadSide)
            let face = CGRect(x: right.maxX - faceSide, y: padCenterY - faceSide / 2, width: faceSide, height: faceSide)
            let select = CGRect(x: right.midX - 70, y: right.maxY - 44, width: 64, height: 44)
            let start = CGRect(x: right.midX + 6, y: right.maxY - 44, width: 64, height: 44)
            return GameplayLayout(landscape: true, top: top, bottom: .zero, circle: .zero, dpad: dpad, face: face,
                leftShoulder: leftShoulder, rightShoulder: rightShoulder, select: select, start: start,
                hud: hud, gear: gear)
        }
        let movement = min(116, max(60, (left.width - 12) / 2))
        let faceSide = min(132, max(96, right.width * 0.42))
        let controlReserve = max(movement, faceSide) + 58
        let displayH = max(60, min(left.height, right.height) - 52 - controlReserve)
        let top = fit(CGRect(x: left.minX, y: left.minY + 50, width: left.width, height: displayH), aspect: mainAspect)
        let bottom = fit(CGRect(x: right.minX, y: right.minY + 50, width: right.width, height: displayH), aspect: 4 / 3)
        let leftShoulder = CGRect(x: left.minX, y: left.minY, width: shoulderW, height: 44)
        let dpad = CGRect(x: left.minX, y: left.maxY - 52 - movement, width: movement, height: movement)
        let circle = CGRect(x: left.maxX - movement, y: left.maxY - 52 - movement, width: movement, height: movement)
        let select = CGRect(x: left.midX - 34, y: left.maxY - 44, width: 68, height: 44)
        let gear = CGRect(x: right.minX, y: right.minY, width: 44, height: 44)
        let rightShoulder = CGRect(x: right.maxX - shoulderW, y: right.minY, width: shoulderW, height: 44)
        let hud = CGRect(x: gear.maxX + 8, y: right.minY,
                         width: max(0, rightShoulder.minX - gear.maxX - 16), height: 22)
        let face = CGRect(x: right.maxX - faceSide, y: right.maxY - 52 - faceSide, width: faceSide, height: faceSide)
        let start = CGRect(x: right.midX - 34, y: right.maxY - 44, width: 68, height: 44)
        return GameplayLayout(landscape: true, top: top, bottom: bottom, circle: circle, dpad: dpad, face: face,
            leftShoulder: leftShoulder, rightShoulder: rightShoulder, select: select, start: start,
            hud: hud, gear: gear)
    }

    static func makeFullscreen(in safe: CGRect, largerTouchScreen: Bool = false,
                               mainAspect: CGFloat = 5 / 3, hasSecondScreen: Bool = true,
                               fold: FoldGeometry = .none) -> GameplayLayout {
        func fit(_ area: CGRect, aspect: CGFloat) -> CGRect {
            guard area.width > 0, area.height > 0, aspect > 0 else { return .zero }
            let width = min(area.width, area.height * aspect), height = width / aspect
            return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
        }
        if let (first, second) = fold.split(in: safe) {
            let top = fit(first.insetBy(dx: 4, dy: 4), aspect: mainAspect)
            let bottom = hasSecondScreen ? fit(second.insetBy(dx: 4, dy: 4), aspect: 4 / 3) : .zero
            let hudArea = hasSecondScreen ? second : first
            return GameplayLayout(landscape: first.width >= first.height, top: top, bottom: bottom,
                circle: .zero, dpad: .zero, face: .zero, leftShoulder: .zero, rightShoulder: .zero,
                select: .zero, start: .zero,
                hud: CGRect(x: hudArea.minX + 8, y: hudArea.minY + 4, width: min(220, max(44, hudArea.width - 16)), height: 28),
                gear: .zero)
        }
        let activeSafe = fold.occlusions.isEmpty ? safe
            : FoldGeometry.trim(safe, avoiding: fold.occlusions, minWidth: 160, minHeight: 160)
        let landscape = activeSafe.width > activeSafe.height
        let hud = CGRect(x: activeSafe.minX + 8, y: activeSafe.minY + 4,
                         width: min(220, max(44, activeSafe.width - 16)), height: 28)
        guard hasSecondScreen else {
            let top = fit(activeSafe, aspect: mainAspect)
            return GameplayLayout(landscape: landscape, top: top, bottom: .zero,
                circle: .zero, dpad: .zero, face: .zero, leftShoulder: .zero, rightShoulder: .zero,
                select: .zero, start: .zero, hud: hud, gear: .zero)
        }
        let gap: CGFloat = 8
        if landscape {
            let bottomFraction: CGFloat = largerTouchScreen ? 0.42 : 0.34
            let topAvailW = max(80, (activeSafe.width - gap) * (1 - bottomFraction))
            let bottomAvailW = max(80, activeSafe.width - gap - topAvailW)
            let topSize = fit(CGRect(x: 0, y: 0, width: topAvailW, height: activeSafe.height), aspect: mainAspect).size
            let bottomSize = fit(CGRect(x: 0, y: 0, width: bottomAvailW, height: activeSafe.height), aspect: 4 / 3).size
            let totalW = topSize.width + gap + bottomSize.width
            let startX = activeSafe.midX - totalW / 2
            let top = CGRect(x: startX, y: activeSafe.midY - topSize.height / 2,
                             width: topSize.width, height: topSize.height)
            let bottom = CGRect(x: top.maxX + gap, y: activeSafe.midY - bottomSize.height / 2,
                                width: bottomSize.width, height: bottomSize.height)
            return GameplayLayout(landscape: true, top: top, bottom: bottom,
                circle: .zero, dpad: .zero, face: .zero, leftShoulder: .zero, rightShoulder: .zero,
                select: .zero, start: .zero, hud: hud, gear: .zero)
        }
        let bottomFraction: CGFloat = largerTouchScreen ? 0.48 : 0.42
        let topAvailH = max(80, (activeSafe.height - gap) * (1 - bottomFraction))
        let bottomAvailH = max(80, activeSafe.height - gap - topAvailH)
        let topSize = fit(CGRect(x: 0, y: 0, width: activeSafe.width, height: topAvailH), aspect: mainAspect).size
        let bottomSize = fit(CGRect(x: 0, y: 0, width: activeSafe.width, height: bottomAvailH), aspect: 4 / 3).size
        let totalH = topSize.height + gap + bottomSize.height
        let startY = activeSafe.midY - totalH / 2
        let top = CGRect(x: activeSafe.midX - topSize.width / 2, y: startY,
                         width: topSize.width, height: topSize.height)
        let bottom = CGRect(x: activeSafe.midX - bottomSize.width / 2, y: top.maxY + gap,
                            width: bottomSize.width, height: bottomSize.height)
        return GameplayLayout(landscape: false, top: top, bottom: bottom,
            circle: .zero, dpad: .zero, face: .zero, leftShoulder: .zero, rightShoulder: .zero,
            select: .zero, start: .zero, hud: hud, gear: .zero)
    }
}

struct CleanControllerViewState: Equatable, Sendable {
    let hideOnScreenControls: Bool
    let expandHandsetScreens: Bool
    let allowsSkin: Bool

    init(hideControlsWithController: Bool, controllerConnected: Bool, externalDisplayConnected: Bool) {
        let active = hideControlsWithController && controllerConnected
        self.hideOnScreenControls = active
        self.expandHandsetScreens = active && !externalDisplayConnected
        self.allowsSkin = !active && !externalDisplayConnected
    }
}

struct DPadAxes: Equatable {
    let horizontal, vertical: Int
    static func at(_ point: CGPoint, size: CGSize) -> DPadAxes {
        guard point.x.isFinite, point.y.isFinite, size.width > 0, size.height > 0 else {
            return DPadAxes(horizontal: 0, vertical: 0)
        }
        let x = (point.x / size.width - 0.5) * 2
        let y = (point.y / size.height - 0.5) * 2
        return DPadAxes(horizontal: x < -0.28 ? -1 : x > 0.28 ? 1 : 0,
                        vertical: y < -0.28 ? 1 : y > 0.28 ? -1 : 0)
    }
}
