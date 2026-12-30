// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// A bounded preview raster in author coordinates. Core Graphics has a bottom-
// left origin; skin manifests use a top-left origin. No view transforms needed.
struct ImportedSkinPreviewLayout {
    let size: CGSize
    private let source: CGSize
    init?(width: Double, height: Double, maximumDimension: Int) {
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              width <= 4096, height <= 4096, maximumDimension > 0 else { return nil }
        let limit = Double(min(1600, maximumDimension))
        let scale = limit / max(width, height)
        size = CGSize(width: max(1, (width * scale).rounded()), height: max(1, (height * scale).rounded()))
        source = CGSize(width: width, height: height)
    }
    func drawingRect(_ frame: SkinRect) -> CGRect {
        let x = size.width / source.width, y = size.height / source.height
        return CGRect(x: frame.x * x, y: size.height - (frame.y + frame.height) * y,
                      width: frame.width * x, height: frame.height * y)
    }
}

private func containsFrame(_ frame: CGRect, in area: CGRect) -> Bool {
    // Check the edges directly so rounding the intersection size cannot reject
    // an otherwise valid subpixel frame.
    frame.minX >= area.minX && frame.maxX <= area.maxX &&
    frame.minY >= area.minY && frame.maxY <= area.maxY
}

extension DeltaSkinVariant {
    // Preserve the entire authored canvas, including decorative edges and
    // controls. Edge-to-edge selects the physical display as the fitting area;
    // it must never mean aspect-fill, which clips the top/bottom on phones
    // whose aspect ratio differs from the author's device.
    func layout(in safe: CGRect, bounds: CGRect? = nil, mainAspect: CGFloat,
                hasSecondScreen: Bool, edgeToEdge: Bool = false,
                fold: FoldGeometry = .none, adaptToFold: Bool = true,
                isNativeDuo: Bool = false) -> ControllerSkinLayout? {
        guard safe.width > 0, safe.height > 0, safe.width.isFinite, safe.height.isFinite,
              width > 0, height > 0, width.isFinite, height.isFinite,
              screens.count == (hasSecondScreen ? 2 : 1) else { return nil }
        if !isNativeDuo, let (first, second) = fold.split(in: safe) {
            if fold.isHorizontalFold {
                if adaptToFold {
                    return horizontalFoldAdaptedLayout(upper: first, lower: second,
                        mainAspect: mainAspect, hasSecondScreen: hasSecondScreen)
                }
            } else {
                // Keep non-Duo skins cleanly inside one leaf rather than splitting across a vertical crease.
                return layoutSingleArea(in: first, area: first, mainAspect: mainAspect, hasSecondScreen: hasSecondScreen)
            }
        }
        let bounds = bounds ?? safe
        let areaBase = edgeToEdge ? bounds : safe
        let keepFullEdgeToEdge = edgeToEdge && fold.division == nil
        // Non-folded edge-to-edge skins own the entire physical display (including
        // the Dynamic Island and home-indicator areas); do not shrink for .occlusion.
        var area: CGRect
        if keepFullEdgeToEdge {
            area = areaBase
        } else {
            area = fold.occlusions.isEmpty ? areaBase
                : FoldGeometry.trim(areaBase, avoiding: fold.occlusions, minWidth: 120, minHeight: 120)
        }
        if !edgeToEdge && fold.division == nil {
            area = bounds.intersection(area)
            guard !area.isEmpty else { return nil }
            // Mirror the larger inset on each axis to keep standard skins centered.
            let mirrored = area.offsetBy(dx: 2 * (bounds.midX - area.midX),
                                         dy: 2 * (bounds.midY - area.midY))
            area = area.intersection(mirrored)
        }
        return layoutSingleArea(in: safe, area: area, mainAspect: mainAspect, hasSecondScreen: hasSecondScreen,
                                allowNearAspectFill: keepFullEdgeToEdge, occlusions: fold.occlusions)
    }

    private func layoutSingleArea(in safe: CGRect, area: CGRect, mainAspect: CGFloat,
                                  hasSecondScreen: Bool, allowNearAspectFill: Bool = false,
                                  occlusions: [CGRect] = []) -> ControllerSkinLayout? {
        guard area.width > 0, area.height > 0, area.width.isFinite, area.height.isFinite else { return nil }
        let sourceWidth = CGFloat(width), sourceHeight = CGFloat(height)
        let fitX = area.width / sourceWidth
        let fitY = area.height / sourceHeight
        let uniform = min(fitX, fitY)
        guard uniform.isFinite, uniform > 0 else { return nil }
        let ratio = max(fitX, fitY) / uniform
        let fillAxes = allowNearAspectFill && ratio.isFinite && ratio <= 1.06
        let scaleX = fillAxes ? fitX : uniform
        let scaleY = fillAxes ? fitY : uniform
        let canvasWidth = sourceWidth * uniform
        let canvasHeight = sourceHeight * uniform
        let gearSafe = occlusions.isEmpty ? safe
            : FoldGeometry.trim(safe, avoiding: occlusions, minWidth: 80, minHeight: 80)

        let canvas = fillAxes ? area : CGRect(x: area.midX - canvasWidth / 2,
                                              y: area.midY - canvasHeight / 2,
                                              width: canvasWidth, height: canvasHeight)
        func converted(_ frame: SkinRect) -> CGRect {
            CGRect(x: canvas.minX + CGFloat(frame.x) * scaleX,
                   y: canvas.minY + CGFloat(frame.y) * scaleY,
                   width: CGFloat(frame.width) * scaleX, height: CGFloat(frame.height) * scaleY)
        }
        func fitted(_ frame: CGRect, _ aspect: CGFloat) -> CGRect {
            let w = min(frame.width, frame.height * aspect)
            return CGRect(x: frame.midX - w / 2, y: frame.midY - w / aspect / 2,
                          width: w, height: w / aspect)
        }
        let screenFrames = screens.map(converted)
        let top = fitted(screenFrames[0], mainAspect)
        let bottom = hasSecondScreen ? fitted(screenFrames[1], 4 / 3) : .zero

        // The first occurrence of a key is the primary hit target. Every
        // occurrence remains in importedFrames for artwork drawing.
        var frames: [String: CGRect] = [:]
        let importedFrames = controls.map { converted($0.frame) }
        for (control, frame) in zip(controls, importedFrames) where frames[control.key] == nil {
            frames[control.key] = frame
        }
        guard let dpad = frames["dpad"], let a = frames["a"], let b = frames["b"],
              let start = frames["start"], let select = frames["select"] else { return nil }
        var face = a.union(b)
        for key in ["x", "y"] { if let frame = frames[key] { face = face.union(frame) } }
        // A menu mapping is preferred. Valid skins that omit it still get
        // a reachable built-in menu in the occlusion-safe corner.
        let menuCandidate = CGRect(x: min(gearSafe.maxX, area.maxX) - 48, y: max(gearSafe.minY, area.minY) + 4,
                                   width: 44, height: 44)
        let gear = frames["menu"] ?? menuCandidate
        let quickSave = frames["save"] ?? .zero
        let quickLoad = frames["load"] ?? .zero
        let gameplay = GameplayLayout(landscape: area.width > area.height, top: top, bottom: bottom,
            circle: frames["circle"] ?? .zero, dpad: dpad, face: face,
            leftShoulder: frames["l"] ?? .zero, rightShoulder: frames["r"] ?? .zero,
            select: select, start: start, hud: .zero, gear: gear)

        let visible = area.insetBy(dx: -0.001, dy: -0.001)
        guard containsFrame(canvas, in: visible),
              screenFrames.allSatisfy({ containsFrame($0, in: visible) }),
              importedFrames.allSatisfy({ containsFrame($0, in: visible) }),
              containsFrame(gear, in: gearSafe) || containsFrame(gear, in: visible) else { return nil }
        return ControllerSkinLayout(canvas: canvas, gameplay: gameplay,
            artFrames: frames, hitFrames: frames, quickSave: quickSave, quickLoad: quickLoad,
            importedFrames: importedFrames)
    }

    private func horizontalFoldAdaptedLayout(upper: CGRect, lower: CGRect,
                                             mainAspect: CGFloat,
                                             hasSecondScreen: Bool) -> ControllerSkinLayout? {
        guard upper.width > 0, upper.height > 0, lower.width > 0, lower.height > 0 else { return nil }
        let sourceWidth = CGFloat(width), sourceHeight = CGFloat(height)
        let topAuthor = screens[0].rect
        var lowerAuthorFrames = controls.map(\.frame.rect)
        if hasSecondScreen { lowerAuthorFrames.append(screens[1].rect) }
        guard let firstLower = lowerAuthorFrames.first else { return nil }
        let itemsBox = lowerAuthorFrames.dropFirst().reduce(firstLower) { $0.union($1) }
        // Only adapt vertically layered skins whose controls/bottom screen lie below the primary screen.
        guard itemsBox.minY >= topAuthor.maxY - 12 else { return nil }
        let authorSplitY = max(0, min(itemsBox.minY, topAuthor.maxY))
        let lowerAuthorHeight = sourceHeight - authorSplitY
        guard lowerAuthorHeight > 0 else { return nil }

        let upperFit = upper.insetBy(dx: 4, dy: 4)
        let topW = min(upperFit.width, upperFit.height * mainAspect)
        let top = CGRect(x: upperFit.midX - topW / 2, y: upperFit.midY - (topW / mainAspect) / 2,
                         width: topW, height: topW / mainAspect)

        let scale = min(lower.width / sourceWidth, lower.height / lowerAuthorHeight)
        guard scale.isFinite, scale > 0 else { return nil }
        let lowerCanvas = CGRect(x: lower.midX - sourceWidth * scale / 2,
                                 y: lower.midY - lowerAuthorHeight * scale / 2,
                                 width: sourceWidth * scale, height: lowerAuthorHeight * scale)
        func convertedLower(_ frame: SkinRect) -> CGRect {
            CGRect(x: lowerCanvas.minX + CGFloat(frame.x) * scale,
                   y: lowerCanvas.minY + (CGFloat(frame.y) - authorSplitY) * scale,
                   width: CGFloat(frame.width) * scale, height: CGFloat(frame.height) * scale)
        }
        func fitted(_ frame: CGRect, _ aspect: CGFloat) -> CGRect {
            let w = min(frame.width, frame.height * aspect)
            return CGRect(x: frame.midX - w / 2, y: frame.midY - w / aspect / 2,
                          width: w, height: w / aspect)
        }
        let bottomScreenFrame = hasSecondScreen ? convertedLower(screens[1]) : .zero
        let bottom = hasSecondScreen ? fitted(bottomScreenFrame, 4 / 3) : .zero

        var frames: [String: CGRect] = [:]
        let importedFrames = controls.map { convertedLower($0.frame) }
        for (control, frame) in zip(controls, importedFrames) where frames[control.key] == nil {
            frames[control.key] = frame
        }
        guard let dpad = frames["dpad"], let a = frames["a"], let b = frames["b"],
              let start = frames["start"], let select = frames["select"] else { return nil }
        var face = a.union(b)
        for key in ["x", "y"] { if let frame = frames[key] { face = face.union(frame) } }
        let gear = frames["menu"] ?? CGRect(x: lower.maxX - 48, y: lower.minY + 4, width: 44, height: 44)
        let quickSave = frames["save"] ?? .zero
        let quickLoad = frames["load"] ?? .zero
        let visibleLower = lower.insetBy(dx: -0.001, dy: -0.001)
        guard containsFrame(lowerCanvas, in: visibleLower),
              importedFrames.allSatisfy({ containsFrame($0, in: visibleLower) }),
              !hasSecondScreen || containsFrame(bottomScreenFrame, in: visibleLower),
              containsFrame(gear, in: visibleLower) else { return nil }
        let gameplay = GameplayLayout(landscape: upper.width > upper.height, top: top, bottom: bottom,
            circle: frames["circle"] ?? .zero, dpad: dpad, face: face,
            leftShoulder: frames["l"] ?? .zero, rightShoulder: frames["r"] ?? .zero,
            select: select, start: start, hud: .zero, gear: gear)
        let crop = CGRect(x: 0, y: authorSplitY / sourceHeight,
                          width: 1, height: lowerAuthorHeight / sourceHeight)
        return ControllerSkinLayout(canvas: upper.union(lowerCanvas), gameplay: gameplay,
            artFrames: frames, hitFrames: frames, quickSave: quickSave, quickLoad: quickLoad,
            importedFrames: importedFrames, backgroundRect: lowerCanvas, backgroundCropRect: crop)
    }
}

#if canImport(UIKit)
import UIKit
import ImageIO

final class ImportedSkinSessionCache: @unchecked Sendable {
    static let shared = ImportedSkinSessionCache()
    private struct CacheKey: Hashable {
        let id: String
        let orientation: String
        let displayForm: SkinDisplayForm
    }
    private let lock = NSLock()
    private var entries: [CacheKey: ImportedSkinSession] = [:]
    private var order: [CacheKey] = []
    private let maxEntries = 6
    private var observers: [NSObjectProtocol] = []

    init() {
        let memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            self?.invalidateAll()
        }
        let changeObserver = NotificationCenter.default.addObserver(
            forName: ImportedSkinStore.didChangeNotification,
            object: nil, queue: nil
        ) { [weak self] notification in
            if let id = notification.object as? String {
                self?.invalidate(id: id)
            } else {
                self?.invalidateAll()
            }
        }
        observers = [memoryObserver, changeObserver]
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func cached(id: String, orientation: String, displayForm: SkinDisplayForm) -> ImportedSkinSession? {
        let key = CacheKey(id: id, orientation: orientation, displayForm: displayForm)
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func store(_ session: ImportedSkinSession, id: String, orientation: String, displayForm: SkinDisplayForm) {
        let key = CacheKey(id: id, orientation: orientation, displayForm: displayForm)
        lock.lock()
        entries[key] = session
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        lock.unlock()
    }

    func invalidate(id: String) {
        lock.lock()
        entries = entries.filter { $0.key.id != id }
        order.removeAll { $0.id == id }
        lock.unlock()
    }

    func invalidateAll() {
        lock.lock()
        entries.removeAll()
        order.removeAll()
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}

// Immutable decoded images are prepared off-main once per chosen skin, never
// during a frame update. UIKit only reads them for artwork and input feedback.
struct ImportedSkinSession: @unchecked Sendable {
    let variant: DeltaSkinVariant
    let images: [String: UIImage]
    // Whether the actual selected variant was an edge-to-edge canvas. A
    // standard fallback must stay fitted even on a tall phone.
    let edgeToEdge: Bool
    let nativeDuo: Bool
    static func load(id: String, orientation: String, edgeToEdge: Bool) async throws -> ImportedSkinSession? {
        try await load(id: id, orientation: orientation, displayForm: edgeToEdge ? .edgeToEdge : .standard)
    }
    static func load(id: String, orientation: String, displayForm: SkinDisplayForm) async throws -> ImportedSkinSession? {
        if let cached = ImportedSkinSessionCache.shared.cached(id: id, orientation: orientation, displayForm: displayForm) {
            return cached
        }
        guard let definition = try await ImportedSkinStore.shared.load(id),
              let key = definition.variantKey(orientation: orientation, displayForm: displayForm),
              let variant = definition.variants[key] else { return nil }
        let nativeDuo = ImportedSkin.isNativeDuoKey(key)
        let usesEdgeToEdge = key.hasPrefix("edgeToEdge.") || nativeDuo || key.hasPrefix("outer.")
            || key.hasPrefix("cover.") || key.hasPrefix("outie.")
        let directory = await ImportedSkinStore.shared.directory(id)
        let session = try await Task.detached(priority: .utility) {
            var images: [String: UIImage] = [:]
            for name in Set([variant.background] + variant.controls.compactMap(\.asset)) {
                let url = directory.appendingPathComponent(name)
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
                    throw SkinImportError("The selected skin is missing an image. Import it again.")
                }
                images[name] = UIImage(cgImage: cg)
            }
            return ImportedSkinSession(variant: variant, images: images, edgeToEdge: usesEdgeToEdge, nativeDuo: nativeDuo)
        }.value
        ImportedSkinSessionCache.shared.store(session, id: id, orientation: orientation, displayForm: displayForm)
        return session
    }
}
#endif
