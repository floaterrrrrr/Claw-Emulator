// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// Read only container headers. Never decrypt, scan a multi-GB ROM, or involve
// the live core just to identify games in the library.
enum GameFileIdentity {
    // Archives sometimes contain a playable image named .bin or .rom. Trust
    // recognizable cartridge headers, never the archive entry's unknown suffix.
    static func extensionForUnknownROM(at url: URL) throws -> String? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let bytes = Array(try file.read(upToCount: 0x200) ?? Data())
        func matches(_ offset: Int, _ signature: [UInt8]) -> Bool {
            bytes.count >= offset + signature.count &&
                Array(bytes[offset..<offset + signature.count]) == signature
        }
        if matches(0x100, Array("NCSD".utf8)) { return "3ds" }
        if matches(0x100, Array("NCCH".utf8)) { return "cxi" }
        if matches(0, Array("3DSX".utf8)) { return "3dsx" }
        if matches(0, [0x4E, 0x45, 0x53, 0x1A]) || matches(0, Array("UNIF".utf8)) { return "nes" }
        let logo: [UInt8] = [0x24, 0xFF, 0xAE, 0x51]
        if matches(0xC0, logo) { return "nds" }
        if matches(4, logo) { return "gba" }
        if matches(0x104, [0xCE, 0xED, 0x66, 0x66]) {
            return bytes.count > 0x143 && bytes[0x143] & 0x80 != 0 ? "gbc" : "gb"
        }
        return nil
    }

    static func titleID(at url: URL) throws -> UInt64? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        func bytes(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
            try file.seek(toOffset: offset)
            return Array(try file.read(upToCount: count) ?? Data())
        }
        func little(_ data: [UInt8]) -> UInt64 {
            data.enumerated().reduce(0) { $0 | UInt64($1.element) << ($1.offset * 8) }
        }
        let header = try bytes(0x100, 0x30)
        guard header.count == 0x30 else { return nil }
        let magic = String(bytes: header.prefix(4), encoding: .ascii)
        var base: UInt64 = 0
        if magic == "NCSD" {
            base = little(Array(header[0x20..<0x24])) * 0x200
            guard base >= 0x200 else { return nil }
        } else if magic != "NCCH" { return nil }
        guard try bytes(base + 0x100, 4) == Array("NCCH".utf8) else { return nil }
        let id = try bytes(base + 0x118, 8)
        guard id.count == 8 else { return nil }
        let value = little(id)
        return value == 0 ? nil : value
    }
}

extension GameFileIdentity {
    // Optional icon from a decrypted ExeFS. This is a local fallback, never an
    // online cover-art lookup and never a crypto override for encrypted games.
    static func iconRGBA(at url: URL) throws -> Data? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let fileSize = try file.seekToEnd()
        func read(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
            guard offset <= fileSize, UInt64(count) <= fileSize - offset else { return [] }
            try file.seek(toOffset: offset)
            return Array(try file.read(upToCount: count) ?? Data())
        }
        func little(_ bytes: ArraySlice<UInt8>) -> UInt64 {
            bytes.enumerated().reduce(0) { $0 | UInt64($1.element) << ($1.offset * 8) }
        }
        // Homebrew .3dsx files can carry their own SMDH icon. The fixed
        // offsets are checked against the file before reading any icon bytes.
        let homebrew = try read(0, 0x2C)
        if homebrew.count == 0x2C, Array(homebrew.prefix(4)) == Array("3DSX".utf8) {
            let iconOffset = little(homebrew[0x20..<0x24])
            let iconSize = little(homebrew[0x24..<0x28])
            guard iconOffset >= 0x2C, iconSize >= 0x36C0,
                  iconOffset <= fileSize, iconSize <= fileSize - iconOffset,
                  try read(iconOffset, 4) == Array("SMDH".utf8) else { return nil }
            let tiled = try read(iconOffset + 0x24C0, 0x1200)
            return tiled.count == 0x1200 ? decodeIcon(tiled) : nil
        }
        let root = try read(0x100, 0x30)
        guard root.count == 0x30 else { return nil }
        let magic = String(bytes: root.prefix(4), encoding: .ascii)
        let base = magic == "NCSD" ? little(root[0x20..<0x24]) * 0x200 : 0
        guard magic == "NCSD" || magic == "NCCH" else { return nil }
        let header = try read(base + 0x100, 0x100)
        guard header.count == 0x100, Array(header[0..<4]) == Array("NCCH".utf8),
              header[0x8F] & 4 != 0, header[0x8E] <= 8 else { return nil }
        let unit = UInt64(0x200) << UInt64(header[0x8E])
        let exefs = base + little(header[0xA0..<0xA4]) * unit
        guard exefs > base else { return nil }
        let sections = try read(exefs, 0xA0)
        guard sections.count == 0xA0 else { return nil }
        for section in stride(from: 0, to: 0xA0, by: 16) {
            let name = String(bytes: sections[section..<section+8].prefix(while: { $0 != 0 }), encoding: .ascii)
            guard name == "icon", little(sections[section+12..<section+16]) >= 0x36C0 else { continue }
            let offset = exefs + 0x200 + little(sections[section+8..<section+12])
            guard try read(offset, 4) == Array("SMDH".utf8) else { return nil }
            let tiled = try read(offset + 0x24C0, 0x1200)
            guard tiled.count == 0x1200 else { return nil }
            return decodeIcon(tiled)
        }
        return nil
    }
    static func decodeIcon(_ bytes: [UInt8]) -> Data? {
        guard bytes.count == 48 * 48 * 2 else { return nil }
        var rgba = [UInt8](repeating: 255, count: 48 * 48 * 4)
        for y in 0..<48 { for x in 0..<48 {
            var morton = 0
            for bit in 0..<3 {
                morton |= ((x >> bit) & 1) << (bit * 2)
                morton |= ((y >> bit) & 1) << (bit * 2 + 1)
            }
            let source = (morton + (x & ~7) * 8 + (y & ~7) * 48) * 2
            let value = UInt16(bytes[source]) | UInt16(bytes[source+1]) << 8
            let target = (y * 48 + x) * 4
            let red = UInt8((value >> 11) & 31), green = UInt8((value >> 5) & 63), blue = UInt8(value & 31)
            rgba[target] = (red << 3) | (red >> 2)
            rgba[target+1] = (green << 2) | (green >> 4)
            rgba[target+2] = (blue << 3) | (blue >> 2)
        } }
        return Data(rgba)
    }

    struct DecodedIconData: Equatable, Sendable {
        let width: Int
        let height: Int
        let rgba: Data
    }

    // Read a local NDS ROM banner icon (32x32 4bpp tiled bitmap + 16-color BGR555
    // palette). Returns nil on malformed offsets or truncated files.
    static func ndsIconRGBA(at url: URL) throws -> DecodedIconData? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let fileSize = try file.seekToEnd()
        guard fileSize >= 0x360 else { return nil }
        try file.seek(toOffset: 0)
        let header = Array(try file.read(upToCount: 0x100) ?? Data())
        guard header.count == 0x100 else { return nil }
        let logo: [UInt8] = [0x24, 0xFF, 0xAE, 0x51]
        guard Array(header[0xC0..<0xC4]) == logo else { return nil }
        let bannerOffset = UInt64(header[0x68]) | (UInt64(header[0x69]) << 8)
            | (UInt64(header[0x6A]) << 16) | (UInt64(header[0x6B]) << 24)
        guard bannerOffset >= 0x200, bannerOffset <= fileSize, fileSize - bannerOffset >= 0x240 else {
            return nil
        }
        try file.seek(toOffset: bannerOffset)
        let banner = Array(try file.read(upToCount: 0x240) ?? Data())
        guard banner.count == 0x240 else { return nil }
        let version = UInt16(banner[0]) | (UInt16(banner[1]) << 8)
        guard version >= 1 && version <= 0x0200 else { return nil }
        let tiles = Array(banner[0x20..<0x220])
        let palette = Array(banner[0x220..<0x240])
        guard let rgba = decodeNDSIcon(tiles: tiles, palette: palette) else { return nil }
        return DecodedIconData(width: 32, height: 32, rgba: rgba)
    }

    static func decodeNDSIcon(tiles: [UInt8], palette: [UInt8]) -> Data? {
        guard tiles.count == 0x200, palette.count == 0x20 else { return nil }
        var colors = [(UInt8, UInt8, UInt8, UInt8)](repeating: (0, 0, 0, 0), count: 16)
        for index in 1..<16 {
            let value = UInt16(palette[index * 2]) | (UInt16(palette[index * 2 + 1]) << 8)
            let r = UInt8(value & 0x1F)
            let g = UInt8((value >> 5) & 0x1F)
            let b = UInt8((value >> 10) & 0x1F)
            colors[index] = ((r << 3) | (r >> 2), (g << 3) | (g >> 2), (b << 3) | (b >> 2), 255)
        }
        var rgba = [UInt8](repeating: 0, count: 32 * 32 * 4)
        for y in 0..<32 {
            for x in 0..<32 {
                let tileIndex = (y / 8) * 4 + (x / 8)
                let byteOffset = tileIndex * 32 + (y % 8) * 4 + ((x % 8) / 2)
                let nibble = (x % 2 == 0) ? Int(tiles[byteOffset] & 0x0F) : Int(tiles[byteOffset] >> 4)
                let color = colors[nibble]
                let target = (y * 32 + x) * 4
                rgba[target] = color.0
                rgba[target + 1] = color.1
                rgba[target + 2] = color.2
                rgba[target + 3] = color.3
            }
        }
        return Data(rgba)
    }

    static func embeddedIconData(at url: URL) throws -> DecodedIconData? {
        if let threeDS = try iconRGBA(at: url), threeDS.count == 48 * 48 * 4 {
            return DecodedIconData(width: 48, height: 48, rgba: threeDS)
        }
        return try ndsIconRGBA(at: url)
    }

    static func dominantAccentRGB(rgba: Data, width: Int, height: Int) -> UInt32? {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return nil }
        var weightedR = 0.0, weightedG = 0.0, weightedB = 0.0, totalWeight = 0.0
        var fallbackR = 0.0, fallbackG = 0.0, fallbackB = 0.0, fallbackCount = 0.0
        for index in stride(from: 0, to: rgba.count, by: 4) {
            let a = rgba[index + 3]
            guard a >= 128 else { continue }
            let r = Double(rgba[index]), g = Double(rgba[index + 1]), b = Double(rgba[index + 2])
            fallbackR += r; fallbackG += g; fallbackB += b; fallbackCount += 1
            let high = max(r, g, b), low = min(r, g, b)
            let chroma = (high - low) / 255.0
            let lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
            guard chroma >= 0.14, lum >= 0.12, lum <= 0.90 else { continue }
            let weight = chroma * (Double(a) / 255.0)
            weightedR += r * weight
            weightedG += g * weight
            weightedB += b * weight
            totalWeight += weight
        }
        let rr: Double, gg: Double, bb: Double
        if totalWeight > 0 {
            rr = weightedR / totalWeight; gg = weightedG / totalWeight; bb = weightedB / totalWeight
        } else if fallbackCount > 0 {
            rr = fallbackR / fallbackCount; gg = fallbackG / fallbackCount; bb = fallbackB / fallbackCount
        } else {
            return nil
        }
        let ri = UInt32(min(255, max(0, Int(rr.rounded()))))
        let gi = UInt32(min(255, max(0, Int(gg.rounded()))))
        let bi = UInt32(min(255, max(0, Int(bb.rounded()))))
        return (ri << 16) | (gi << 8) | bi
    }

    static func embeddedTitle(at url: URL) throws -> String? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let fileSize = try file.seekToEnd()
        func read(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
            guard offset <= fileSize, UInt64(count) <= fileSize - offset else { return [] }
            try file.seek(toOffset: offset)
            return Array(try file.read(upToCount: count) ?? Data())
        }
        func little(_ bytes: ArraySlice<UInt8>) -> UInt64 {
            bytes.enumerated().reduce(0) { $0 | UInt64($1.element) << ($1.offset * 8) }
        }
        func decodeUTF16LE(_ bytes: ArraySlice<UInt8>) -> String? {
            var units: [UInt16] = []
            units.reserveCapacity(bytes.count / 2)
            var index = bytes.startIndex
            while index + 1 < bytes.endIndex {
                let code = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
                if code == 0 { break }
                units.append(code)
                index += 2
            }
            guard !units.isEmpty else { return nil }
            var lines = String(decoding: units, as: UTF16.self)
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let publishers: Set<String> = [
                "nintendo", "the pokemon company", "the pokémon company", "capcom", "sega",
                "square enix", "konami", "bandai namco", "namco bandai", "atlus", "level-5",
                "game freak", "hal laboratory", "intelligent systems", "monolith soft"
            ]
            if lines.count >= 2, let last = lines.last, publishers.contains(last.lowercased()) {
                lines.removeLast()
            }
            let joined = lines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }
        func extractSMDHTitle(at smdhOffset: UInt64) throws -> String? {
            guard smdhOffset + 0x2008 <= fileSize,
                  try read(smdhOffset, 4) == Array("SMDH".utf8) else { return nil }
            let entries = try read(smdhOffset + 0x08, 0x2000)
            guard entries.count == 0x2000 else { return nil }
            // Prefer English slot (index 1): long title (+0x80..+0x180), then short title (+0x00..+0x80).
            for slot in [1, 0] + Array(2..<16) {
                let base = slot * 0x200
                if let long = decodeUTF16LE(entries[(base + 0x80)..<(base + 0x180)]) { return long }
                if let short = decodeUTF16LE(entries[base..<(base + 0x80)]) { return short }
            }
            return nil
        }

        // 1. 3DSX SMDH header
        let homebrew = try read(0, 0x2C)
        if homebrew.count == 0x2C, Array(homebrew.prefix(4)) == Array("3DSX".utf8) {
            let iconOffset = little(homebrew[0x20..<0x24])
            let iconSize = little(homebrew[0x24..<0x28])
            if iconOffset >= 0x2C, iconSize >= 0x36C0, iconOffset <= fileSize, iconSize <= fileSize - iconOffset {
                if let title = try extractSMDHTitle(at: iconOffset) { return title }
            }
        }

        // 2. NCSD / NCCH decrypted ExeFS SMDH icon section
        let root = try read(0x100, 0x30)
        if root.count == 0x30 {
            let magic = String(bytes: root.prefix(4), encoding: .ascii)
            let base = magic == "NCSD" ? little(root[0x20..<0x24]) * 0x200 : 0
            if magic == "NCSD" || magic == "NCCH" {
                let header = try read(base + 0x100, 0x100)
                if header.count == 0x100, Array(header[0..<4]) == Array("NCCH".utf8),
                   header[0x8F] & 4 != 0, header[0x8E] <= 8 {
                    let unit = UInt64(0x200) << UInt64(header[0x8E])
                    let exefs = base + little(header[0xA0..<0xA4]) * unit
                    if exefs > base {
                        let sections = try read(exefs, 0xA0)
                        if sections.count == 0xA0 {
                            for section in stride(from: 0, to: 0xA0, by: 16) {
                                let name = String(bytes: sections[section..<section+8].prefix(while: { $0 != 0 }), encoding: .ascii)
                                guard name == "icon", little(sections[section+12..<section+16]) >= 0x36C0 else { continue }
                                let offset = exefs + 0x200 + little(sections[section+8..<section+12])
                                if let title = try extractSMDHTitle(at: offset) { return title }
                            }
                        }
                    }
                }
            }
        }

        // 3. NDS banner English title (+0x340..+0x440) / Japanese fallback (+0x240..+0x340)
        let ndsHeader = try read(0, 0x100)
        let logo: [UInt8] = [0x24, 0xFF, 0xAE, 0x51]
        if ndsHeader.count == 0x100, Array(ndsHeader[0xC0..<0xC4]) == logo {
            let bannerOffset = little(ndsHeader[0x68..<0x6C])
            if bannerOffset >= 0x200, bannerOffset <= fileSize, fileSize - bannerOffset >= 0x440 {
                let bannerHeader = try read(bannerOffset, 2)
                if bannerHeader.count == 2 {
                    let version = UInt16(bannerHeader[0]) | (UInt16(bannerHeader[1]) << 8)
                    if version >= 1 && version <= 0x0200 {
                        let eng = try read(bannerOffset + 0x340, 0x100)
                        if eng.count == 0x100, let title = decodeUTF16LE(eng[0..<0x100]) { return title }
                        let jpn = try read(bannerOffset + 0x240, 0x100)
                        if jpn.count == 0x100, let title = decodeUTF16LE(jpn[0..<0x100]) { return title }
                    }
                }
            }
        }
        return nil
    }
}
