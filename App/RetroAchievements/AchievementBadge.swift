// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

// NSCache is safe to use from any thread.
private final class BadgeMemoryCache: @unchecked Sendable {
    private let images = NSCache<NSURL, UIImage>()

    init() { images.countLimit = 500 }

    func image(for url: URL) -> UIImage? { images.object(forKey: url as NSURL) }
    func store(_ image: UIImage, for url: URL) { images.setObject(image, forKey: url as NSURL) }
}

// Downloads and decodes badges away from the main and emulation threads. Each
// badge is fetched once, then served from memory or, after a relaunch, disk.
actor AchievementBadgeLoader {
    static let shared = AchievementBadgeLoader()

    private let memory = BadgeMemoryCache()
    private let session: URLSession
    private var loads: [URL: Task<UIImage?, Never>] = [:]

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AchievementBadges", isDirectory: true)
        configuration.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 32 << 20, directory: folder)
        session = URLSession(configuration: configuration)
    }

    nonisolated func cachedImage(for url: URL) -> UIImage? { memory.image(for: url) }

    func image(for url: URL) async -> UIImage? {
        if let cached = memory.image(for: url) { return cached }
        if let running = loads[url] { return await running.value }
        let load = Task { [memory, session] () -> UIImage? in
            let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 12)
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = UIImage(data: data) else { return nil }
            let decoded = await image.byPreparingForDisplay() ?? image
            memory.store(decoded, for: url)
            return decoded
        }
        loads[url] = load
        let image = await load.value
        loads[url] = nil // A failed download is tried again next time.
        return image
    }
}

@MainActor
struct AchievementBadgeView: View {
    let url: URL?
    let accent: Color
    var size: CGFloat = 44
    var cornerRadius: CGFloat = 10
    var locked = false
    var fallbackSymbol = "trophy.fill"
    @State private var loaded: (url: URL, image: UIImage)?

    private var image: UIImage? {
        guard let url else { return nil }
        if let loaded, loaded.url == url { return loaded.image }
        return AchievementBadgeLoader.shared.cachedImage(for: url)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(accent.opacity(0.14))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(accent)
            }
        }
        .frame(width: size, height: size)
        .grayscale(locked ? 1 : 0)
        .opacity(locked ? 0.45 : 1)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(ClawPalette.border, lineWidth: 0.7)
        )
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url, image == nil,
                  let fetched = await AchievementBadgeLoader.shared.image(for: url),
                  !Task.isCancelled else { return }
            loaded = (url, fetched)
        }
    }
}
