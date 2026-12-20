//
//  FujifilmLensProfileParser.swift
//  DuckSort
//
//  Zero-dependency pure-Swift parser for embedded Fujifilm `.RAF` lens correction
//  metadata tables stored inside the RAF raw TIFF SubIFD (`0xF000`):
//  - `0xF00B`: GeometricDistortionParams (19 SRATIONALs)
//  - `0xF00F`: ChromaticAberrationParams (29 SRATIONALs)
//  - `0xF010`: VignettingParams (19 SRATIONALs)
//

import Foundation

struct FujifilmLensProfile: Sendable, Equatable {
    let distortionKnots: [Double]
    let distortionPercent: [Double]

    let vignettingKnots: [Double]
    let vignettingPercent: [Double]

    let caKnots: [Double]
    let caRedShift: [Double]
    let caBlueShift: [Double]

    var hasDistortion: Bool {
        distortionKnots.count >= 2 &&
        distortionPercent.count == distortionKnots.count &&
        distortionPercent.contains { abs($0) > 0.001 }
    }

    var hasVignetting: Bool {
        vignettingKnots.count >= 2 &&
        vignettingPercent.count == vignettingKnots.count &&
        vignettingPercent.contains { abs($0 - 100.0) > 0.05 }
    }

    var hasChromaticAberration: Bool {
        caKnots.count >= 2 &&
        caRedShift.count == caKnots.count &&
        caBlueShift.count == caKnots.count &&
        (caRedShift.contains { abs($0) > 1e-6 } || caBlueShift.contains { abs($0) > 1e-6 })
    }

    func distortionPercent(at r: Double) -> Double {
        Self.interpolate(r, xs: distortionKnots, ys: distortionPercent, defaultValue: 0.0)
    }

    /// Linear light gain multiplier to compensate camera lens falloff (`100% / pct`).
    func vignettingGain(at r: Double) -> Double {
        let pct = Self.interpolate(r, xs: vignettingKnots, ys: vignettingPercent, defaultValue: 100.0)
        return 100.0 / max(pct, 25.0)
    }

    func caOffsets(at r: Double) -> (red: Double, blue: Double) {
        let dr = Self.interpolate(r, xs: caKnots, ys: caRedShift, defaultValue: 0.0)
        let db = Self.interpolate(r, xs: caKnots, ys: caBlueShift, defaultValue: 0.0)
        return (dr, db)
    }

    private static func interpolate(_ r: Double, xs: [Double], ys: [Double], defaultValue: Double) -> Double {
        guard xs.count >= 2, xs.count == ys.count else { return defaultValue }
        if r <= xs[0] { return ys[0] }
        if r >= xs[xs.count - 1] { return ys[ys.count - 1] }
        for i in 0..<(xs.count - 1) {
            if r >= xs[i] && r <= xs[i + 1] {
                let span = xs[i + 1] - xs[i]
                let t = span > 1e-9 ? (r - xs[i]) / span : 0
                return ys[i] + t * (ys[i + 1] - ys[i])
            }
        }
        return ys[ys.count - 1]
    }
}

enum FujifilmLensProfileParser {
    private static let rafMagic = Data("FUJIFILMCCD-RAW ".utf8)

    static func parse(url: URL) -> FujifilmLensProfile? {
        guard url.pathExtension.lowercased() == "raf" else { return nil }
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }

        guard let header = try? fh.read(upToCount: 160), header.count >= 104 else { return nil }
        guard header.prefix(16) == rafMagic else { return nil }

        let rawTiffOffset = readBE32(header, at: 100)
        guard rawTiffOffset > 0 else { return nil }

        do {
            try fh.seek(toOffset: UInt64(rawTiffOffset))
        } catch {
            return nil
        }
        guard let buf = try? fh.read(upToCount: 65536), buf.count >= 8 else { return nil }
        return parseTIFFBlock(buf)
    }

    static func parseTIFFBlock(_ buf: Data) -> FujifilmLensProfile? {
        guard buf.count >= 8 else { return nil }
        let isLittleEndian: Bool
        if buf[0] == 0x49 && buf[1] == 0x49 {
            isLittleEndian = true
        } else if buf[0] == 0x4D && buf[1] == 0x4D {
            isLittleEndian = false
        } else {
            return nil
        }

        func r16(_ o: Int) -> UInt16 {
            guard o + 2 <= buf.count else { return 0 }
            return isLittleEndian
                ? (UInt16(buf[o]) | (UInt16(buf[o + 1]) << 8))
                : ((UInt16(buf[o]) << 8) | UInt16(buf[o + 1]))
        }

        func r32(_ o: Int) -> UInt32 {
            guard o + 4 <= buf.count else { return 0 }
            if isLittleEndian {
                return UInt32(buf[o])
                    | (UInt32(buf[o + 1]) << 8)
                    | (UInt32(buf[o + 2]) << 16)
                    | (UInt32(buf[o + 3]) << 24)
            }
            return readBE32(buf, at: o)
        }

        func ri32(_ o: Int) -> Int32 { Int32(bitPattern: r32(o)) }

        var distRaw: [Double]?
        var caRaw: [Double]?
        var vigRaw: [Double]?
        var visitedIFDs = Set<Int>()

        func scanIFD(_ ifdOffset: Int) {
            guard ifdOffset >= 0, ifdOffset + 2 <= buf.count else { return }
            guard visitedIFDs.insert(ifdOffset).inserted else { return }
            let count = Int(r16(ifdOffset))
            for i in 0..<count {
                let entry = ifdOffset + 2 + i * 12
                guard entry + 12 <= buf.count else { break }
                let tag = r16(entry)
                let type = r16(entry + 2)
                let valueCount = Int(r32(entry + 4))
                let valueOffset = Int(r32(entry + 8))

                if tag == 0xF000 {
                    scanIFD(valueOffset)
                } else if (tag == 0xF00B || tag == 0xF00F || tag == 0xF010), type == 10, valueCount > 0 {
                    var rationals: [Double] = []
                    rationals.reserveCapacity(valueCount)
                    var valid = true
                    for k in 0..<valueCount {
                        let p = valueOffset + k * 8
                        guard p >= 0, p + 8 <= buf.count else {
                            valid = false
                            break
                        }
                        let num = Double(ri32(p))
                        let den = Double(ri32(p + 4))
                        rationals.append(den != 0 ? num / den : 0)
                    }
                    if valid {
                        switch tag {
                        case 0xF00B: distRaw = rationals
                        case 0xF00F: caRaw = rationals
                        case 0xF010: vigRaw = rationals
                        default: break
                        }
                    }
                }
            }
        }

        scanIFD(Int(r32(4)))

        var distKnots: [Double] = []
        var distVals: [Double] = []
        if let d = distRaw, d.count >= 19 {
            distKnots = [0.0] + Array(d[1...9])
            distVals = [0.0] + Array(d[10...18])
        }

        var vigKnots: [Double] = []
        var vigVals: [Double] = []
        if let v = vigRaw, v.count >= 19 {
            vigKnots = [0.0] + Array(v[1...9])
            vigVals = [100.0] + Array(v[10...18])
        }

        var caKnots: [Double] = []
        var caRed: [Double] = []
        var caBlue: [Double] = []
        if let c = caRaw, c.count >= 28 {
            caKnots = [0.0] + Array(c[1...9])
            caRed = [0.0] + Array(c[10...18])
            caBlue = [0.0] + Array(c[19...27])
        }

        let profile = FujifilmLensProfile(
            distortionKnots: distKnots,
            distortionPercent: distVals,
            vignettingKnots: vigKnots,
            vignettingPercent: vigVals,
            caKnots: caKnots,
            caRedShift: caRed,
            caBlueShift: caBlue
        )
        guard profile.hasDistortion || profile.hasVignetting || profile.hasChromaticAberration else {
            return nil
        }
        return profile
    }

    private static func readBE32(_ data: Data, at offset: Int) -> UInt32 {
        let b = data.startIndex + offset
        return (UInt32(data[b]) << 24)
            | (UInt32(data[b + 1]) << 16)
            | (UInt32(data[b + 2]) << 8)
            | UInt32(data[b + 3])
    }
}
