// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// One retained RGBA snapshot per gameplay controller, bounded to about 16 MiB.
// UIKit supplies displayScale; layout tests can verify the budget without an SDK.
enum SkinRasterBudget {
    static let maxPixels: CGFloat = 4_000_000
    static func scale(for size: CGSize, displayScale: CGFloat) -> CGFloat? {
        guard size.width.isFinite, size.height.isFinite, displayScale.isFinite,
              size.width > 0, size.height > 0, displayScale > 0 else { return nil }
        let area = size.width * size.height
        guard area.isFinite, area > 0 else { return nil }
        return min(displayScale, 3, sqrt(maxPixels / area))
    }
}

struct SkinRect: Codable, Sendable {
    let x, y, width, height: Double
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
struct SkinControl: Decodable {
    let key, asset: String
    let frame: SkinRect
}
struct ControllerSkin: Decodable {
    struct Size: Decodable { let width, height: Double }
    let name, creator, background: String
    let mappingSize: Size
    let screens: [SkinRect]
    let controls: [SkinControl]
    let quickSave, quickLoad: SkinRect

    static let bundled: ControllerSkin? = {
        guard let url = Bundle.main.url(forResource: "control-deck", withExtension: "json",
                                        subdirectory: "ControllerSkin"),
              let data = try? Data(contentsOf: url),
              let skin = try? JSONDecoder().decode(ControllerSkin.self, from: data),
              skin.isValid else { return nil }
        return skin
    }()
    var isValid: Bool {
        let keys = Set(controls.map(\.key))
        let required = Set(["circle", "dpad", "a", "b", "x", "y", "l", "r", "select", "start"])
        guard mappingSize.width.isFinite, mappingSize.height.isFinite,
              mappingSize.width > 0, mappingSize.height > 0, screens.count == 2,
              keys == required, controls.count == required.count else { return false }
        let canvas = CGRect(x: 0, y: 0, width: mappingSize.width, height: mappingSize.height)
        return (screens + controls.map(\.frame) + [quickSave, quickLoad]).allSatisfy {
            let r = $0.rect
            return r.minX.isFinite && r.minY.isFinite && r.width.isFinite && r.height.isFinite &&
                r.width > 0 && r.height > 0 && canvas.contains(r)
        }
    }
}

struct ControllerSkinLayout: Equatable {
    static let minimalFloatingID = "minimal-floating"
    let isMinimalFloating: Bool
    let canvas: CGRect
    let gameplay: GameplayLayout
    let artFrames: [String: CGRect]
    let hitFrames: [String: CGRect]
    let quickSave, quickLoad: CGRect
    // Imported skins may contain more than one visual region for the same
    // input. This array preserves every region in author order for drawing;
    // artFrames/hitFrames still provide one primary frame per gameplay control.
    let importedFrames: [CGRect]
    // Region where the skin background should be drawn (equals canvas by default,
    // or the lower/secondary leaf when a horizontal fold splits screens & deck)
    // and normalized [0, 1] top-left crop rect within the background image.
    let backgroundRect: CGRect
    let backgroundCropRect: CGRect

    func proportionalScreens(enabled: Bool) -> ControllerSkinLayout {
        ControllerSkinLayout(canvas: canvas, gameplay: gameplay.proportionalScreens(enabled: enabled),
            artFrames: artFrames, hitFrames: hitFrames, quickSave: quickSave, quickLoad: quickLoad,
            importedFrames: importedFrames, backgroundRect: backgroundRect, backgroundCropRect: backgroundCropRect,
            isMinimalFloating: isMinimalFloating)
    }

    init(canvas: CGRect, gameplay: GameplayLayout, artFrames: [String: CGRect],
         hitFrames: [String: CGRect], quickSave: CGRect, quickLoad: CGRect,
         importedFrames: [CGRect] = [], backgroundRect: CGRect? = nil,
         backgroundCropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
         isMinimalFloating: Bool = false) {
        self.isMinimalFloating = isMinimalFloating
        self.canvas = canvas
        self.gameplay = gameplay
        self.artFrames = artFrames
        self.hitFrames = hitFrames
        self.quickSave = quickSave
        self.quickLoad = quickLoad
        self.importedFrames = importedFrames
        self.backgroundRect = backgroundRect ?? canvas
        self.backgroundCropRect = backgroundCropRect
    }

    // Two 44pt face buttons fit across the right margin. A matching left
    // margin keeps the touch display centered below the main display.
    static func minimalFloating(in safe: CGRect, bounds: CGRect? = nil,
                                largerTouchScreen: Bool = false,
                                showStats: Bool = true,
                                fold: FoldGeometry = .none) -> ControllerSkinLayout? {
        let canvas = bounds ?? safe
        guard safe.width.isFinite, safe.height.isFinite, safe.minX.isFinite, safe.minY.isFinite,
              !safe.isEmpty, canvas.contains(safe) else { return nil }
        let split = fold.split(in: safe)
        let area = FoldGeometry.trim(safe, avoiding: fold.occlusions, minWidth: 160, minHeight: 160)
        let stacked = split == nil ? area.width <= area.height : fold.isHorizontalFold
        let gap: CGFloat = 4
        let rail = min(108, max(90, min(safe.width, safe.height) * 0.16))
        let inset = rail + gap
        let minDeck: CGFloat = 230  // shoulders, three face rows, footer, and gaps
        func fit(_ slot: CGRect, aspect: CGFloat) -> CGRect {
            let w = min(slot.width, slot.height * aspect)
            let h = w / aspect
            return CGRect(x: slot.midX - w / 2, y: slot.midY - h / 2, width: w, height: h)
        }
        var top: CGRect
        let bottom: CGRect, left: CGRect, right: CGRect
        if stacked {
            let deck: CGRect
            if let (first, second) = split {
                top = fit(first, aspect: 5 / 3)
                deck = second
            } else {
                guard area.width >= 2 * inset + 80, area.height >= minDeck + 80 + gap else { return nil }
                // On tall phones keep the displays together and the controls
                // within thumb reach. Near square, share height between displays.
                let mainHeight = min(area.width * 3 / 5, (area.height - gap) / 2, area.height - gap - minDeck)
                let touchHeight = (area.width - 2 * inset) * 3 / 4
                let deckHeight = min(area.height - gap - mainHeight, max(272, touchHeight + 96))
                let y = area.midY - (mainHeight + gap + deckHeight) / 2
                top = fit(CGRect(x: area.minX, y: y, width: area.width, height: mainHeight), aspect: 5 / 3)
                deck = CGRect(x: area.minX, y: y + mainHeight + gap, width: area.width, height: deckHeight)
            }
            guard deck.width >= 2 * inset + 80 else { return nil }
            left = deck
            right = deck
            bottom = fit(deck.insetBy(dx: inset, dy: 0), aspect: 4 / 3)
        } else if let (first, second) = split {
            guard min(first.width, second.width) >= inset + 80 else { return nil }
            left = first
            right = second
            top = fit(first.divided(atDistance: inset, from: .minXEdge).remainder, aspect: 5 / 3)
            bottom = fit(second.divided(atDistance: inset, from: .maxXEdge).remainder, aspect: 4 / 3)
        } else {
            let width = area.width - 2 * inset - gap
            guard width >= 200 else { return nil }
            left = area
            right = area
            // Give the main display priority unless equal pixel scale is requested.
            let main = min(area.height * 5 / 3, width * (largerTouchScreen ? 5 / 9 : 0.65))
            top = fit(CGRect(x: area.minX + inset, y: area.minY, width: main, height: area.height), aspect: 5 / 3)
            bottom = fit(CGRect(x: area.minX + inset + main + gap, y: area.minY,
                                width: width - main, height: area.height), aspect: 4 / 3)
        }
        let height = min(352, left.height, right.height)
        guard height >= minDeck else { return nil }
        let lx = left.minX + rail / 2, rx = right.maxX - rail / 2
        let dy = height / 2 - 22
        func target(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 44, _ h: CGFloat = 44) -> CGRect {
            CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
        }
        let l = target(lx, left.midY - dy, rail - 8)
        let r = target(rx, right.midY - dy, rail - 8)
        let size = min(rail - 4, (height - 100) / 2)
        let offset = min((height - 96 - size) / 2, size / 2 + 12)
        let circle = target(lx, left.midY - offset, size, size)
        let dpad = target(lx, left.midY + offset, size, size)
        let step = min(52, (height - 140) / 2)
        let x = target(rx, right.midY - step), b = target(rx, right.midY + step)
        let y = target(rx - rail / 4, right.midY), a = target(rx + rail / 4, right.midY)
        let select = target(lx, left.midY + dy, rail - 8)
        // Tall portrait layouts have room under the touch screen. Otherwise
        // share the right margin with Start, keeping Menu off the hinge.
        let centerMenu = stacked && bottom.maxY + gap <= right.midY + dy - 22
        let start = centerMenu ? target(rx, right.midY + dy, rail - 8)
                               : target(rx + rail / 4, right.midY + dy)
        let menu = target(centerMenu ? bottom.midX : rx - rail / 4, right.midY + dy)
        // The performance label is tappable. Use the letterbox where possible,
        // reserving space only when enabled and the upper panel is full.
        let panel = split?.first ?? area
        let hudHeight: CGFloat = 24
        if showStats && top.minY < panel.minY + hudHeight {
            let end = stacked && split == nil ? top.maxY : panel.maxY
            top = fit(CGRect(x: top.minX, y: panel.minY + hudHeight, width: top.width,
                             height: end - panel.minY - hudHeight), aspect: 5 / 3)
        }
        let hud = CGRect(x: top.midX - min(top.width, 220) / 2, y: max(panel.minY, top.minY - hudHeight),
                         width: min(top.width, 220), height: hudHeight)
        let layout = GameplayLayout(landscape: !stacked, top: top, bottom: bottom, circle: circle, dpad: dpad,
            face: a.union(b).union(x).union(y), leftShoulder: l, rightShoulder: r,
            select: select, start: start, hud: hud, gear: menu)
        let hits = ["circle": circle, "dpad": dpad, "l": l, "r": r, "a": a, "b": b, "x": x, "y": y,
                    "select": select, "start": start, "menu": menu]
        return ControllerSkinLayout(canvas: canvas, gameplay: layout, artFrames: hits, hitFrames: hits,
                                    quickSave: .zero, quickLoad: .zero, isMinimalFloating: true)
    }

    static func make(skin: ControllerSkin, in safe: CGRect, bounds: CGRect? = nil,
                     mainAspect: CGFloat = 5 / 3, hasSecondScreen: Bool = true,
                     largerTouchScreen: Bool = false, hasAnalog: Bool = true,
                     fold: FoldGeometry = .none) -> ControllerSkinLayout? {
        let canvas = bounds ?? safe
        guard skin.isValid, safe.width.isFinite, safe.height.isFinite,
              safe.minX.isFinite, safe.minY.isFinite, canvas.contains(safe) else { return nil }
        if let (first, second) = fold.split(in: safe) {
            return folded(in: safe, canvas: canvas, first: first, second: second,
                          horizontal: fold.isHorizontalFold, mainAspect: mainAspect,
                          hasSecondScreen: hasSecondScreen, largerTouchScreen: largerTouchScreen,
                          hasAnalog: hasAnalog)
        }
        let activeSafe = fold.occlusions.isEmpty ? safe
            : FoldGeometry.trim(safe, avoiding: fold.occlusions, minWidth: 160, minHeight: 160)
        if activeSafe.width <= activeSafe.height {
            return portrait(in: activeSafe, canvas: canvas, mainAspect: mainAspect,
                            hasSecondScreen: hasSecondScreen, hasAnalog: hasAnalog)
        }
        // The shell fills the physical display. Only interactive content avoids
        // the cutout and home indicator; fitting the entire old 896x414 drawing
        // inside that rectangle creates a second, unnecessary border on phones.
        let content = activeSafe.insetBy(dx: 8, dy: 4)
        let leftWidth = min(104, max(100, content.height * 0.26))
        let rightWidth = min(largerTouchScreen ? 216 : 204,
                             max(largerTouchScreen ? 192 : 180, content.height * 0.51))
        let center = CGRect(x: content.minX + leftWidth + 8, y: content.minY,
                            width: content.width - leftWidth - rightWidth - 16, height: content.height)
        guard content.height >= 310, center.width >= 3 * 44 + 24 else { return nil }
        func fitted(_ area: CGRect, aspect: CGFloat) -> CGRect {
            let width = min(area.width, area.height * aspect), height = width / aspect
            return CGRect(x: area.midX - width / 2, y: area.midY - height / 2,
                          width: width, height: height)
        }
        let rightX = content.maxX - rightWidth
        let headerY = content.minY
        let movement = min(leftWidth, (content.height - 60) / 2)
        // One vertical centerline for both movement controls. Bias the stack
        // toward the outer edge as in the reference, keeping its hit areas safe.
        let movementCenterX = max(activeSafe.minX + movement / 2 + 2,
                                  content.minX + leftWidth / 2 - 12)
        let movementX = movementCenterX - movement / 2
        // Group the two movement controls around the thumb's resting area,
        // instead of pinning one to the header and the other to the bottom.
        let movementGap: CGFloat = 24
        let movementY = headerY + 56 + max(0, (content.height - 68 - movement * 2 - movementGap) / 2)
        let bottomY = content.maxY - rightWidth * 0.75
        // Lower ABXY while preserving an 8pt gap above the enlarged touch
        // screen. Compact phones clamp the shift to avoid losing touch area.
        let controlsY = min(headerY + 76, bottomY - 132 - 8)
        let shoulderWidth = min(64, leftWidth - 48)
        // Independent of the touch screen size: larger touch artwork must not
        // push ABXY into it or shrink the physical buttons below 44pt.
        let faceButton: CGFloat = 44
        let face = CGRect(x: rightX + (rightWidth - 132) / 2, y: controlsY, width: 132, height: 132)
        var hits: [String: CGRect] = [
            "l": CGRect(x: content.minX, y: headerY, width: shoulderWidth, height: 44),
            "select": CGRect(x: content.minX + leftWidth - 44, y: headerY, width: 44, height: 44),
            "start": CGRect(x: rightX, y: headerY, width: 44, height: 44),
            "r": CGRect(x: content.maxX - 68, y: headerY, width: 68, height: 44),
            "dpad": CGRect(x: movementX, y: movementY,
                           width: movement, height: movement),
            "circle": CGRect(x: movementX, y: movementY + movement + movementGap,
                             width: movement, height: movement),
            "x": CGRect(x: face.minX + faceButton, y: controlsY, width: faceButton, height: faceButton),
            "y": CGRect(x: face.minX, y: controlsY + faceButton, width: faceButton, height: faceButton),
            "a": CGRect(x: face.minX + 2 * faceButton, y: controlsY + faceButton, width: faceButton, height: faceButton),
            "b": CGRect(x: face.minX + faceButton, y: controlsY + 2 * faceButton, width: faceButton, height: faceButton)
        ]
        if !hasAnalog {
            hits.removeValue(forKey: "circle")
            hits["dpad"] = CGRect(x: movementX, y: content.midY - movement / 2, width: movement, height: movement)
        }
        if !hasSecondScreen { compactAB(in: face, frames: &hits) }
        let mainArea = CGRect(x: center.minX, y: center.minY + 52,
                              width: center.width, height: content.height - 56)
        let top = fitted(mainArea, aspect: mainAspect)
        let bottom = hasSecondScreen ? CGRect(x: rightX, y: bottomY,
                            width: rightWidth, height: rightWidth * 0.75) : .zero
        let save = CGRect(x: center.maxX - 144, y: headerY, width: 44, height: 44)
        let gear = CGRect(x: center.maxX - 94, y: headerY, width: 44, height: 44)
        let load = CGRect(x: center.maxX - 44, y: headerY, width: 44, height: 44)
        let gameplay = GameplayLayout(landscape: true, top: top, bottom: bottom,
            circle: hits["circle"] ?? .zero, dpad: hits["dpad"]!, face: face,
            leftShoulder: hits["l"]!, rightShoulder: hits["r"]!,
            select: hits["select"]!, start: hits["start"]!,
            hud: CGRect(x: center.minX, y: center.minY, width: max(0, center.width - 152), height: 22), gear: gear)
        var targets = hits
        targets["topScreen"] = top
        if hasSecondScreen { targets["bottomScreen"] = bottom }
        targets["gear"] = gear; targets["quickSave"] = save; targets["quickLoad"] = load
        let frames = Array(targets)
        let circular = Set(["a", "b", "x", "y"])
        guard frames.allSatisfy({ safe.contains($0.value) }) else { return nil }
        for (index, target) in frames.enumerated() {
            for other in frames.dropFirst(index + 1) {
                let frame = target.value
                if circular.contains(target.key) && circular.contains(other.key) {
                    // Face buttons use circles, not overlapping 44pt squares.
                    let distance = hypot(frame.midX - other.value.midX, frame.midY - other.value.midY)
                    if distance < (frame.width + other.value.width) / 2 - 0.01 { return nil }
                    continue
                }
                let overlap = frame.intersection(other.value)
                if !overlap.isNull && overlap.width > 0.01 && overlap.height > 0.01 { return nil }
            }
        }
        return ControllerSkinLayout(canvas: canvas, gameplay: gameplay, artFrames: hits,
                                    hitFrames: hits, quickSave: save, quickLoad: load)
    }

    private static func compactAB(in area: CGRect, frames: inout [String: CGRect]) {
        let side: CGFloat = 56
        frames["a"] = CGRect(x: area.maxX - side, y: area.minY + 8, width: side, height: side)
        frames["b"] = CGRect(x: area.minX, y: area.maxY - side - 8, width: side, height: side)
        frames.removeValue(forKey: "x"); frames.removeValue(forKey: "y")
    }

    private static func portrait(in safe: CGRect, canvas: CGRect, mainAspect: CGFloat,
                                 hasSecondScreen: Bool, hasAnalog: Bool) -> ControllerSkinLayout? {
        guard safe.width >= 320, safe.height >= 560 else { return nil }
        // Fit screens into the space above a stable control deck and footer.
        // A 3DS pair keeps equal display heights (400:240 and 320:240), with
        // no stretching, and can grow now that gameplay hides the status bar.
        let content = safe.insetBy(dx: 12, dy: 6)
        let footerY = content.maxY - 44
        let save = CGRect(x: content.minX, y: footerY, width: 80, height: 44)
        let load = CGRect(x: content.maxX - 80, y: footerY, width: 80, height: 44)
        let gear = CGRect(x: content.midX - 22, y: footerY, width: 44, height: 44)
        let faceSide: CGFloat = 132
        let controlY = footerY - 12 - faceSide - 12 - 44
        let face = CGRect(x: content.maxX - faceSide, y: controlY + 56, width: faceSide, height: faceSide)
        let movement = min(100, (content.width - faceSide - 24) / 2)
        let circle = hasAnalog ? CGRect(x: content.minX, y: face.midY - movement / 2, width: movement, height: movement) : .zero
        let dpadSide = hasAnalog ? movement : min(132, content.width - faceSide - 12)
        let dpad = CGRect(x: hasAnalog ? circle.maxX + 12 : content.minX,
                          y: face.midY - dpadSide / 2, width: dpadSide, height: dpadSide)
        let screenArea = CGRect(x: content.minX, y: content.minY + 28,
                                width: content.width, height: controlY - 12 - content.minY - 28)
        let screenGap: CGFloat = hasSecondScreen ? 10 : 0
        let screenHeight = min(content.width / mainAspect, (screenArea.height - screenGap) / (hasSecondScreen ? 2 : 1))
        let topWidth = screenHeight * mainAspect
        let top = CGRect(x: content.midX - topWidth / 2,
                         y: screenArea.midY - (screenHeight * (hasSecondScreen ? 2 : 1) + screenGap) / 2,
                         width: topWidth, height: screenHeight)
        let bottom = hasSecondScreen ? CGRect(x: content.midX - screenHeight * (4 / 3) / 2,
                                              y: top.maxY + screenGap, width: screenHeight * (4 / 3), height: screenHeight) : .zero
        let leftShoulder = CGRect(x: content.minX, y: controlY, width: 64, height: 44)
        let rightShoulder = CGRect(x: content.maxX - 64, y: controlY, width: 64, height: 44)
        let select = CGRect(x: content.midX - 76, y: controlY, width: 68, height: 44)
        let start = CGRect(x: content.midX + 8, y: controlY, width: 68, height: 44)
        let gameplay = GameplayLayout(landscape: false, top: top, bottom: bottom,
            circle: circle, dpad: dpad, face: face,
            leftShoulder: leftShoulder, rightShoulder: rightShoulder,
            select: select, start: start,
            hud: CGRect(x: content.minX, y: content.minY, width: content.width, height: 22), gear: gear)
        let side = face.width / 3
        var hits: [String: CGRect] = [
            "circle": circle, "dpad": dpad,
            "l": leftShoulder, "r": rightShoulder,
            "select": select, "start": start,
            "x": CGRect(x: face.minX + side, y: face.minY, width: side, height: side),
            "y": CGRect(x: face.minX, y: face.minY + side, width: side, height: side),
            "a": CGRect(x: face.minX + 2 * side, y: face.minY + side, width: side, height: side),
            "b": CGRect(x: face.minX + side, y: face.minY + 2 * side, width: side, height: side)
        ]
        if !hasAnalog { hits.removeValue(forKey: "circle") }
        if !hasSecondScreen { compactAB(in: face, frames: &hits) }
        let targets = Array(hits.values) + [top, gear, save, load] + (hasSecondScreen ? [bottom] : [])
        guard targets.allSatisfy({ safe.contains($0) && $0.width >= 44 && $0.height >= 44 }) else { return nil }
        let occupied = targets + [gameplay.hud]
        for i in occupied.indices {
            for j in occupied.indices where j > i {
                let overlap = occupied[i].intersection(occupied[j])
                if !overlap.isNull && overlap.width > 0.01 && overlap.height > 0.01 { return nil }
            }
        }
        return ControllerSkinLayout(canvas: canvas, gameplay: gameplay, artFrames: hits,
                                    hitFrames: hits, quickSave: save, quickLoad: load)
    }

    private static func folded(in safe: CGRect, canvas: CGRect, first: CGRect, second: CGRect,
                               horizontal: Bool, mainAspect: CGFloat, hasSecondScreen: Bool,
                               largerTouchScreen: Bool, hasAnalog: Bool) -> ControllerSkinLayout? {
        func fit(_ area: CGRect, aspect: CGFloat) -> CGRect {
            guard area.width > 0, area.height > 0, aspect > 0 else { return .zero }
            let width = min(area.width, area.height * aspect), height = width / aspect
            return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
        }
        let fold = FoldGeometry(
            division: horizontal ? CGRect(x: first.minX, y: first.maxY, width: first.width, height: max(1, second.minY - first.maxY))
                                 : CGRect(x: first.maxX, y: first.minY, width: max(1, second.minX - first.maxX), height: first.height),
            isFoldActive: true,
            isHorizontalFold: horizontal)
        let gameplay: GameplayLayout
        let save: CGRect
        let load: CGRect
        let backgroundRect: CGRect

        if horizontal {
            let upper = first.insetBy(dx: 8, dy: 4)
            let lower = second.insetBy(dx: 8, dy: 4)
            let top = fit(upper, aspect: mainAspect)
            let shoulderW = min(76, max(52, lower.width * 0.13))
            let leftShoulder = CGRect(x: lower.minX, y: lower.minY, width: shoulderW, height: 44)
            let rightShoulder = CGRect(x: lower.maxX - shoulderW, y: lower.minY, width: shoulderW, height: 44)
            let loadFrame = CGRect(x: rightShoulder.minX - 50, y: lower.minY, width: 44, height: 44)
            let gear = CGRect(x: loadFrame.minX - 50, y: lower.minY, width: 44, height: 44)
            let saveFrame = CGRect(x: gear.minX - 50, y: lower.minY, width: 44, height: 44)
            let hud = CGRect(x: leftShoulder.maxX + 8, y: lower.minY,
                             width: max(0, saveFrame.minX - leftShoulder.maxX - 16), height: 22)
            let bodyMinY = lower.minY + 50
            let bodyH = max(44, lower.maxY - bodyMinY)
            backgroundRect = second
            save = saveFrame
            load = loadFrame
            if !hasSecondScreen {
                let reserveFooter: CGFloat = bodyH >= 150 ? 50 : 0
                let padH = max(44, bodyH - reserveFooter)
                let dpadSide = min(160, max(76, min(lower.width * 0.28, padH * 0.78)))
                let faceSide: CGFloat = 132
                let dpad = CGRect(x: lower.minX + 8, y: bodyMinY + (padH - dpadSide) / 2,
                                  width: dpadSide, height: dpadSide)
                let face = CGRect(x: lower.maxX - faceSide - 8, y: bodyMinY + (padH - faceSide) / 2,
                                  width: faceSide, height: faceSide)
                let ssY = reserveFooter > 0 ? lower.maxY - 44 : lower.minY
                let select = CGRect(x: lower.midX - 70, y: ssY, width: 64, height: 44)
                let start = CGRect(x: lower.midX + 6, y: ssY, width: 64, height: 44)
                gameplay = GameplayLayout(landscape: upper.width >= upper.height, top: top, bottom: .zero,
                    circle: .zero, dpad: dpad, face: face,
                    leftShoulder: leftShoulder, rightShoulder: rightShoulder,
                    select: select, start: start, hud: hud, gear: gear)
            } else if lower.width >= 480 {
                let leftWidth = min(132, max(88, lower.width * 0.22))
                let rightWidth = min(largerTouchScreen ? 160 : 144, max(132, lower.width * 0.24))
                let showFooterRow = bodyH >= 190
                let centerArea = CGRect(x: lower.minX + leftWidth + 8, y: bodyMinY,
                                        width: max(80, lower.width - leftWidth - rightWidth - 16),
                                        height: max(44, bodyH - (showFooterRow ? 50 : 0)))
                let bottom = fit(centerArea, aspect: 4 / 3)
                let movement = min(leftWidth, max(56, (bodyH - 8) / 2))
                let dpad = CGRect(x: lower.minX + (leftWidth - movement) / 2, y: bodyMinY,
                                  width: movement, height: movement)
                let circle = hasAnalog ? CGRect(x: lower.minX + (leftWidth - movement) / 2,
                                                y: lower.maxY - movement, width: movement, height: movement) : .zero
                let faceSide: CGFloat = 132
                let face = CGRect(x: lower.maxX - rightWidth + (rightWidth - faceSide) / 2,
                                  y: bodyMinY + (bodyH - faceSide) / 2, width: faceSide, height: faceSide)
                let select: CGRect
                let start: CGRect
                if showFooterRow {
                    select = CGRect(x: centerArea.midX - 70, y: lower.maxY - 44, width: 64, height: 44)
                    start = CGRect(x: centerArea.midX + 6, y: lower.maxY - 44, width: 64, height: 44)
                } else {
                    select = CGRect(x: dpad.maxX + 6, y: lower.maxY - 44, width: 60, height: 44)
                    start = CGRect(x: face.minX - 66, y: lower.maxY - 44, width: 60, height: 44)
                }
                gameplay = GameplayLayout(landscape: upper.width >= upper.height, top: top, bottom: bottom,
                    circle: circle, dpad: dpad, face: face,
                    leftShoulder: leftShoulder, rightShoulder: rightShoulder,
                    select: select, start: start, hud: hud, gear: gear)
            } else {
                let faceSide: CGFloat = 132
                let movement = min(96, max(56, (lower.width - faceSide - 20) / 2))
                let controlsH = max(faceSide, movement)
                let bottomArea = CGRect(x: lower.minX, y: bodyMinY, width: lower.width,
                                        height: max(54, bodyH - controlsH - 54))
                let bottom = fit(bottomArea, aspect: 4 / 3)
                let ctrlY = bottom.maxY + 6
                let circle = hasAnalog ? CGRect(x: lower.minX, y: ctrlY, width: movement, height: movement) : .zero
                let dpad = CGRect(x: hasAnalog ? lower.minX + movement + 8 : lower.minX, y: ctrlY,
                                  width: movement, height: movement)
                let face = CGRect(x: lower.maxX - faceSide, y: ctrlY, width: faceSide, height: faceSide)
                let select = CGRect(x: lower.midX - 70, y: lower.maxY - 44, width: 64, height: 44)
                let start = CGRect(x: lower.midX + 6, y: lower.maxY - 44, width: 64, height: 44)
                gameplay = GameplayLayout(landscape: false, top: top, bottom: bottom, circle: circle, dpad: dpad, face: face,
                    leftShoulder: leftShoulder, rightShoulder: rightShoulder, select: select, start: start,
                    hud: hud, gear: gear)
            }
        } else {
            let base = GameplayLayout.make(in: safe, largerTouchScreen: largerTouchScreen,
                                           mainAspect: mainAspect, hasSecondScreen: hasSecondScreen, fold: fold)
            let right = second.insetBy(dx: 8, dy: 6)
            save = CGRect(x: right.minX, y: right.maxY - 44, width: 60, height: 44)
            load = CGRect(x: right.maxX - 60, y: right.maxY - 44, width: 60, height: 44)
            let faceSide: CGFloat = 132
            let adjustedFace = hasSecondScreen
                ? CGRect(x: right.maxX - faceSide, y: right.maxY - 52 - faceSide, width: faceSide, height: faceSide)
                : base.face
            gameplay = GameplayLayout(landscape: base.landscape, top: base.top, bottom: base.bottom,
                circle: hasAnalog ? base.circle : .zero, dpad: base.dpad, face: adjustedFace,
                leftShoulder: base.leftShoulder, rightShoulder: base.rightShoulder,
                select: base.select, start: base.start, hud: base.hud, gear: base.gear)
            backgroundRect = hasSecondScreen ? canvas : second
        }

        let face = gameplay.face
        let side = face.width / 3
        var hits: [String: CGRect] = [
            "dpad": gameplay.dpad,
            "l": gameplay.leftShoulder, "r": gameplay.rightShoulder,
            "select": gameplay.select, "start": gameplay.start,
            "x": CGRect(x: face.minX + side, y: face.minY, width: side, height: side),
            "y": CGRect(x: face.minX, y: face.minY + side, width: side, height: side),
            "a": CGRect(x: face.minX + 2 * side, y: face.minY + side, width: side, height: side),
            "b": CGRect(x: face.minX + side, y: face.minY + 2 * side, width: side, height: side)
        ]
        if hasAnalog && !gameplay.circle.isEmpty { hits["circle"] = gameplay.circle }
        if !hasSecondScreen { compactAB(in: face, frames: &hits) }
        var targets = Array(hits.values) + [gameplay.top, gameplay.gear, save, load]
        if hasSecondScreen { targets.append(gameplay.bottom) }
        guard targets.allSatisfy({ safe.contains($0) && $0.width >= 44 && $0.height >= 44 }) else { return nil }
        // Neither leaf screens nor interactive buttons may overlap each other or cross the crease.
        let occupied = targets + (gameplay.hud.width > 0 ? [gameplay.hud] : [])
        for i in occupied.indices {
            if !first.contains(occupied[i]) && !second.contains(occupied[i]) { return nil }
            for j in occupied.indices where j > i {
                let overlap = occupied[i].intersection(occupied[j])
                if !overlap.isNull && overlap.width > 0.01 && overlap.height > 0.01 { return nil }
            }
        }
        return ControllerSkinLayout(canvas: canvas, gameplay: gameplay, artFrames: hits,
                                    hitFrames: hits, quickSave: save, quickLoad: load,
                                    backgroundRect: backgroundRect)
    }
}
