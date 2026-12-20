//
//  CubeLUTParser.swift
//  DuckSort
//
//  Pure-Swift 3D `.cube` LUT parser and thread-safe cache for CoreImage's
//  `CIColorCubeWithColorSpace`.
//

import Foundation

struct CubeLUTData: Sendable {
    let title: String?
    let dimension: Int
    let rgbaData: Data
}

enum CubeLUTParser {
    private final class CacheBox: @unchecked Sendable {
        let lock = NSLock()
        var entries: [String: (mtime: Date?, data: CubeLUTData)] = [:]
    }

    private static let cache = CacheBox()

    static func cached(path: String) -> CubeLUTData? {
        let url = URL(fileURLWithPath: path)
        let mtime = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        cache.lock.lock()
        if let entry = cache.entries[path], entry.mtime == mtime {
            cache.lock.unlock()
            return entry.data
        }
        cache.lock.unlock()

        guard let parsed = parse(url: url) else { return nil }
        cache.lock.lock()
        cache.entries[path] = (mtime: mtime, data: parsed)
        cache.lock.unlock()
        return parsed
    }

    static func parse(url: URL) -> CubeLUTData? {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parse(string: content)
    }

    static func parse(string: String) -> CubeLUTData? {
        var title: String? = nil
        var dimension: Int? = nil
        var domainMin: (Float, Float, Float) = (0, 0, 0)
        var domainMax: (Float, Float, Float) = (1, 1, 1)
        var floats: [Float] = []

        for rawLine in string.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let commentIdx = line.firstIndex(of: "#") {
                line = line[..<commentIdx].trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
            }

            if line.hasPrefix("TITLE") {
                let rest = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                title = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                continue
            }
            if line.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 2, let n = Int(parts[1]), n >= 2, n <= 65 {
                    dimension = n
                    floats.reserveCapacity(n * n * n * 4)
                } else {
                    return nil
                }
                continue
            }
            if line.hasPrefix("DOMAIN_MIN") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 4,
                   let r = Float(parts[1]), let g = Float(parts[2]), let b = Float(parts[3]) {
                    domainMin = (r, g, b)
                }
                continue
            }
            if line.hasPrefix("DOMAIN_MAX") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 4,
                   let r = Float(parts[1]), let g = Float(parts[2]), let b = Float(parts[3]) {
                    domainMax = (r, g, b)
                }
                continue
            }
            if line.hasPrefix("LUT_1D_SIZE") {
                // 1D LUTs are not supported by 3D colorCube directly.
                return nil
            }

            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count >= 3,
               let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                let spanR = max(domainMax.0 - domainMin.0, 1e-6)
                let spanG = max(domainMax.1 - domainMin.1, 1e-6)
                let spanB = max(domainMax.2 - domainMin.2, 1e-6)
                let nr = min(max((r - domainMin.0) / spanR, 0), 1)
                let ng = min(max((g - domainMin.1) / spanG, 0), 1)
                let nb = min(max((b - domainMin.2) / spanB, 0), 1)
                floats.append(nr)
                floats.append(ng)
                floats.append(nb)
                floats.append(1.0)
            }
        }

        guard let dim = dimension else { return nil }
        let expected = dim * dim * dim * 4
        guard floats.count == expected else { return nil }

        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        return CubeLUTData(title: title, dimension: dim, rgbaData: data)
    }
}
