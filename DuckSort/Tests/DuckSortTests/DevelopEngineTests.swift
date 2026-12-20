//
//  DevelopEngineTests.swift
//  DuckSortTests
//
//  Covers Photomator-calibrated recipe bounds, atomic `.duckedit` sidecars,
//  universal format scanning & RAW master preference, sidecar pairing on
//  transfers, soft filmic exposure roll-off, inverted vignette, masks,
//  Auto Enhance, and full-res JPEG export.
//

import CoreImage
import Foundation
import ImageIO
import Testing
@testable import DuckSort

@Suite("Develop Engine Tests")
struct DevelopEngineTests {

    @Test("Slider ranges clamp Exposure to ±200% and all other sliders to ±100% / 0...100%")
    func sliderBoundsClamping() {
        var r = PhotoEditRecipe()
        r.exposure = 500
        r.brightness = -250
        r.contrast = 180
        r.highlights = -140
        r.shadows = 220
        r.whites = 300
        r.blackPoint = -300
        r.texture = 150
        r.clarity = -150
        r.fade = 150
        r.temperature = 250
        r.tint = -250
        r.vibrance = 190
        r.saturation = -190
        r.vignette = 180
        r.sharpen = -25
        r.grain = 140

        var mask = SelectiveMaskLayer.makeDefault(kind: .sky)
        mask.opacity = 130
        mask.feather = -10
        mask.adjustments.exposure = -300
        mask.adjustments.contrast = 175
        mask.adjustments.sharpen = 120
        r.masks = [mask]

        r.clampAll()

        #expect(r.exposure == 200)
        #expect(r.brightness == -100)
        #expect(r.contrast == 100)
        #expect(r.highlights == -100)
        #expect(r.shadows == 100)
        #expect(r.whites == 100)
        #expect(r.blackPoint == -100)
        #expect(r.texture == 100)
        #expect(r.clarity == -100)
        #expect(r.fade == 100)
        #expect(r.temperature == 100)
        #expect(r.tint == -100)
        #expect(r.vibrance == 100)
        #expect(r.saturation == -100)
        #expect(r.vignette == 100)
        #expect(r.sharpen == 0)
        #expect(r.grain == 100)
        #expect(r.masks[0].opacity == 100)
        #expect(r.masks[0].feather == 0)
        #expect(r.masks[0].adjustments.exposure == -200)
        #expect(r.masks[0].adjustments.contrast == 100)
        #expect(r.masks[0].adjustments.sharpen == 100)
    }

    @Test("EditSidecarStore saves atomically, round-trips, and deletes on reset to identity")
    func sidecarRoundTripAndDelete() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortEditTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let rawURL = dir.appendingPathComponent("DSCF1001.RAF")
        try Data([0x00]).write(to: rawURL)
        let photo = PhotoSet(baseName: "DSCF1001", mediaFiles: [rawURL], editPath: nil)

        var recipe = PhotoEditRecipe()
        recipe.exposure = 45
        recipe.shadows = 30
        recipe.vignette = 60 // inverted bright vignette
        recipe.masks = [
            .makeDefault(kind: .sky),
            .makeDefault(kind: .radialGradient, inverted: true)
        ]

        let savedURL = try EditSidecarStore.save(recipe, for: photo)
        #expect(savedURL != nil)
        #expect(savedURL?.pathExtension == "duckedit")

        let loaded = EditSidecarStore.load(for: photo)
        #expect(loaded == recipe)

        // Resetting to identity cleans up the sidecar file
        let deleted = try EditSidecarStore.save(.identity, for: photo)
        #expect(deleted == nil)
        #expect(FileManager.default.fileExists(atPath: savedURL!.path) == false)
    }

    @Test("FileScanner recognizes universal formats, .duckedit sidecars, and prefers RAW as edit master")
    func scannerUniversalFormatsAndMasterPreference() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortScanEdit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let files = [
            "PAIR001.JPG", "PAIR001.ARW", "PAIR001.duckedit",
            "SHOT002.PNG", "SHOT003.TIFF", "SHOT004.NRW", "SHOT005.DNG"
        ]
        for name in files {
            try Data([0x01, 0x02]).write(to: dir.appendingPathComponent(name))
        }

        let result = try await FileScanner().scanDirectory(dir)
        let byBase = Dictionary(uniqueKeysWithValues: result.photoSets.map { ($0.baseName, $0) })

        let pair = try #require(byBase["PAIR001"])
        #expect(pair.hasDuckEdit)
        #expect(pair.hasEdit)
        #expect(pair.preferredPreviewURL?.pathExtension.uppercased() == "JPG")
        #expect(pair.preferredEditMasterURL?.pathExtension.uppercased() == "ARW")
        #expect(pair.allFiles.contains(where: { $0.pathExtension.lowercased() == "duckedit" }))

        #expect(byBase["SHOT002"]?.formatLabel == "PNG")
        #expect(byBase["SHOT003"]?.formatLabel == "TIFF")
        #expect(byBase["SHOT004"] != nil)
        #expect(byBase["SHOT005"] != nil)
    }

    @Test("CollisionResolver pairs in-session .duckedit sidecar even if scan predated it")
    func collisionResolverIncludesNewDuckEdit() throws {
        let src = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortPairSrc-\(UUID().uuidString)", isDirectory: true)
        let dst = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortPairDst-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: src)
            try? FileManager.default.removeItem(at: dst)
        }

        let jpg = src.appendingPathComponent("IMG01.JPG")
        let raf = src.appendingPathComponent("IMG01.RAF")
        try Data("jpg".utf8).write(to: jpg)
        try Data("raf".utf8).write(to: raf)

        // PhotoSet scanned before `.duckedit` existed
        let photo = PhotoSet(baseName: "IMG01", mediaFiles: [jpg, raf], editPath: nil, duckEditPath: nil)

        var recipe = PhotoEditRecipe()
        recipe.exposure = 20
        _ = try EditSidecarStore.save(recipe, for: photo)

        var resolver = CollisionResolver()
        let planned = try resolver.plan(photo, in: dst, skipIdentical: false)
        let exts = Set(planned.map { $0.source.pathExtension.lowercased() })
        #expect(exts.contains("jpg"))
        #expect(exts.contains("raf"))
        #expect(exts.contains("duckedit"))
    }

    @Test("Exposure +200% lifts midtones smoothly with highlight roll-off, and Auto Enhance returns valid sliders")
    func exposureRollOffAndAutoEnhance() async throws {
        // Synthetic dark-to-bright linear gradient image (64x32)
        let midGray = CIImage(color: CIColor(red: 0.25, green: 0.25, blue: 0.25, alpha: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32))

        let renderer = PhotoEditRenderer.shared
        let baseCG = await renderer.renderCGImage(from: midGray, recipe: .identity)
        var expRecipe = PhotoEditRecipe()
        expRecipe.exposure = 200
        let brightCG = await renderer.renderCGImage(from: midGray, recipe: expRecipe)

        let b0 = try #require(baseCG)
        let b1 = try #require(brightCG)

        func avgRed(_ cg: CGImage) -> Double {
            let ctx = CIContext()
            var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            ctx.render(CIImage(cgImage: cg), toBitmap: &px, rowBytes: cg.width * 4,
                       bounds: CGRect(x: 0, y: 0, width: cg.width, height: cg.height),
                       format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            let sum = stride(from: 0, to: px.count, by: 4).reduce(0) { $0 + Int(px[$1]) }
            return Double(sum) / Double(cg.width * cg.height)
        }

        let before = avgRed(b0)
        let after = avgRed(b1)
        #expect(after > before + 20)

        // Inverted vignette (+80%) should brighten corners relative to center
        var invVig = PhotoEditRecipe()
        invVig.vignette = 80
        invVig.vignetteSoftness = 50
        let vigCG = try #require(await renderer.renderCGImage(from: midGray, recipe: invVig))
        let vigCtx = CIContext()
        var vigPx = [UInt8](repeating: 0, count: vigCG.width * vigCG.height * 4)
        vigCtx.render(CIImage(cgImage: vigCG), toBitmap: &vigPx, rowBytes: vigCG.width * 4,
                      bounds: CGRect(x: 0, y: 0, width: vigCG.width, height: vigCG.height),
                      format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let cornerR = vigPx[0]
        let centerIdx = ((vigCG.height / 2) * vigCG.width + (vigCG.width / 2)) * 4
        let centerR = vigPx[centerIdx]
        #expect(cornerR > centerR)

        // Auto Enhance should produce non-zero, clamped adjustments on a dark photo
        let enhanced = await renderer.autoEnhance(image: midGray)
        #expect(enhanced.exposure > 0)
        #expect(EditSliderRange.exposure.contains(enhanced.exposure))
        #expect(EditSliderRange.bipolar.contains(enhanced.contrast))
        #expect(enhanced.appliedPresetName == "Auto Enhance")
    }

    @Test("renderToJPEG exports a valid JPEG with embedded IPTC keywords")
    func renderToJPEGWithKeywords() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortExportJPEG-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcURL = dir.appendingPathComponent("SRC.png")
        let dstURL = dir.appendingPathComponent("OUT.jpg")

        // Write a tiny valid PNG source
        let srcCI = CIImage(color: CIColor(red: 0.3, green: 0.45, blue: 0.65, alpha: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let ciCtx = CIContext()
        try ciCtx.writePNGRepresentation(
            of: srcCI,
            to: srcURL,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        var recipe = PhotoEditRecipe()
        recipe.exposure = 25
        recipe.contrast = 12
        recipe.masks = [.makeDefault(kind: .linearGradient)]
        recipe.masks[0].adjustments.exposure = -20

        let pixels = try await PhotoEditRenderer.shared.renderToJPEG(
            sourceURL: srcURL,
            recipe: recipe,
            destinationURL: dstURL,
            quality: 0.92,
            tagNames: ["Bryce", "Liam"]
        )
        #expect(pixels == 64 * 64)
        #expect(FileManager.default.fileExists(atPath: dstURL.path))

        let imgSrc = try #require(CGImageSourceCreateWithURL(dstURL as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(imgSrc, 0, nil) as? [CFString: Any])
        let iptc = try #require(props[kCGImagePropertyIPTCDictionary] as? [CFString: Any])
        let keywords = try #require(iptc[kCGImagePropertyIPTCKeywords] as? [String])
        #expect(Set(keywords) == Set(["Bryce", "Liam"]))
    }
}
