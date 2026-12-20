//
//  DevelopEngineTests.swift
//  DuckSortTests
//
//  Comprehensive tests for Photomator-calibrated recipe bounds, atomic `.duckedit`
//  sidecars, universal format scanning & RAW master preference, sidecar pairing on
//  transfers, pixel-level rendering (soft filmic exposure roll-off, vignette/inverted
//  vignette, WB, B&W mixer, fade, invert, geometry, selective masks, Auto Enhance),
//  unified Master Move + Edited JPEG export, and PhotoLibraryViewModel Develop actions.
//

import CoreImage
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import DuckSort

@Suite("Develop Engine Tests")
struct DevelopEngineTests {

    // MARK: - Helpers

    private func makeTempDir(_ prefix: String = "DuckSortDevelop") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func renderPixels(_ cg: CGImage) -> [UInt8] {
        let ctx = CIContext()
        var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        ctx.render(
            CIImage(cgImage: cg),
            toBitmap: &px,
            rowBytes: cg.width * 4,
            bounds: CGRect(x: 0, y: 0, width: cg.width, height: cg.height),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return px
    }

    private func pixelRGBA(_ px: [UInt8], width: Int, x: Int, y: Int) -> (Double, Double, Double, Double) {
        let i = (y * width + x) * 4
        return (Double(px[i]), Double(px[i + 1]), Double(px[i + 2]), Double(px[i + 3]))
    }

    private func avgChannel(_ px: [UInt8], offset: Int) -> Double {
        let count = px.count / 4
        guard count > 0 else { return 0 }
        let sum = stride(from: offset, to: px.count, by: 4).reduce(0) { $0 + Int(px[$1]) }
        return Double(sum) / Double(count)
    }

    private func avgLuma(_ px: [UInt8]) -> Double {
        let count = px.count / 4
        guard count > 0 else { return 0 }
        var sum = 0.0
        for i in 0..<count {
            let r = Double(px[i * 4])
            let g = Double(px[i * 4 + 1])
            let b = Double(px[i * 4 + 2])
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return sum / Double(count)
    }

    private func solidCI(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, width: CGFloat = 64, height: CGFloat = 32) -> CIImage {
        CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private func splitLRCI(
        left: CIColor,
        right: CIColor,
        width: CGFloat = 64,
        height: CGFloat = 32
    ) -> CIImage {
        let l = CIImage(color: left).cropped(to: CGRect(x: 0, y: 0, width: width / 2, height: height))
        let r = CIImage(color: right).cropped(to: CGRect(x: width / 2, y: 0, width: width / 2, height: height))
        return r.composited(over: l).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private func splitTBCI(
        top: CIColor,
        bottom: CIColor,
        width: CGFloat = 64,
        height: CGFloat = 64
    ) -> CIImage {
        // In CoreImage, y=0 is bottom and y=height is top
        let b = CIImage(color: bottom).cropped(to: CGRect(x: 0, y: 0, width: width, height: height / 2))
        let t = CIImage(color: top).cropped(to: CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        return t.composited(over: b).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    // MARK: - 1. Recipe & Sidecar Edge Cases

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
        r.straightenAngle = 90
        r.perspectiveVertical = -150
        r.perspectiveHorizontal = 150
        r.lutIntensity = 200

        var mask = SelectiveMaskLayer.makeDefault(kind: .sky)
        mask.opacity = 130
        mask.feather = -10
        mask.adjustments.exposure = -300
        mask.adjustments.contrast = 175
        mask.adjustments.sharpenIntensity = 120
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
        #expect(r.straightenAngle == 45)
        #expect(r.perspectiveVertical == -100)
        #expect(r.perspectiveHorizontal == 100)
        #expect(r.lutIntensity == 100)
        #expect(r.masks[0].opacity == 100)
        #expect(r.masks[0].feather == 0)
        #expect(r.masks[0].adjustments.exposure == -200)
        #expect(r.masks[0].adjustments.contrast == 100)
        #expect(r.masks[0].adjustments.sharpenIntensity == 100)
    }

    @Test("PhotoEditRecipe.isIdentity detects edits across every category and built-in presets are valid")
    func identityAndBuiltInPresets() {
        #expect(PhotoEditRecipe.identity.isIdentity)

        var rot4 = PhotoEditRecipe()
        rot4.rotationQuarterTurns = 4
        #expect(rot4.isIdentity)

        var rExp = PhotoEditRecipe(); rExp.exposure = 1
        #expect(!rExp.isIdentity)

        var rMask = PhotoEditRecipe(); rMask.masks = [.makeDefault(kind: .sky)]
        #expect(!rMask.isIdentity)

        var rBW = PhotoEditRecipe(); rBW.blackAndWhite.isEnabled = true
        #expect(!rBW.isIdentity)

        var rCrop = PhotoEditRecipe(); rCrop.cropRect = NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        #expect(!rCrop.isIdentity)

        var rLUT = PhotoEditRecipe(); rLUT.lutPath = "/tmp/look.cube"
        #expect(!rLUT.isIdentity)

        var rHDR = PhotoEditRecipe(); rHDR.hdrEnabled = true
        #expect(!rHDR.isIdentity)

        var rFlip = PhotoEditRecipe(); rFlip.flipHorizontal = true
        #expect(!rFlip.isIdentity)

        #expect(DevelopPreset.builtIns.count >= 5)
        for preset in DevelopPreset.builtIns {
            #expect(!preset.recipe.isIdentity)
            #expect(preset.recipe == preset.recipe.clamped())
        }
    }

    @Test("EditSidecarStore saves atomically, overwrites without temp leftovers, handles corrupt JSON, and deletes on reset")
    func sidecarRoundTripCorruptAndOverwrite() throws {
        let dir = try makeTempDir("DuckSortEditTest")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rawURL = dir.appendingPathComponent("DSCF1001.RAF")
        try Data([0x00]).write(to: rawURL)
        let photo = PhotoSet(baseName: "DSCF1001", mediaFiles: [rawURL], editPath: nil)

        var recipe = PhotoEditRecipe()
        recipe.exposure = 45
        recipe.shadows = 30
        recipe.vignette = 60
        recipe.masks = [
            .makeDefault(kind: .sky),
            .makeDefault(kind: .radialGradient, inverted: true)
        ]

        let savedURL = try #require(try EditSidecarStore.save(recipe, for: photo))
        #expect(savedURL.pathExtension == "duckedit")
        #expect(EditSidecarStore.load(for: photo) == recipe)

        // Atomic overwrite leaves no lingering `.tmp-*` files
        recipe.exposure = -35
        recipe.temperature = 22
        _ = try EditSidecarStore.save(recipe, for: photo)
        #expect(EditSidecarStore.load(for: photo) == recipe)
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries.filter { $0.contains(".tmp-") }.isEmpty)

        // Corrupt JSON gracefully returns nil / .identity without crashing
        try Data("{not-valid-json".utf8).write(to: savedURL)
        #expect(EditSidecarStore.load(from: savedURL) == nil)
        #expect(EditSidecarStore.load(for: photo) == .identity)

        // Resetting to identity cleans up the sidecar file
        let deleted = try EditSidecarStore.save(.identity, for: photo)
        #expect(deleted == nil)
        #expect(!FileManager.default.fileExists(atPath: savedURL.path))
    }

    // MARK: - 2. Universal Formats & Sidecar Pairing

    @Test("FileScanner recognizes universal formats, .duckedit sidecars, and prefers RAW as edit master")
    func scannerUniversalFormatsAndMasterPreference() async throws {
        let dir = try makeTempDir("DuckSortScanEdit")
        defer { try? FileManager.default.removeItem(at: dir) }

        let files = [
            "PAIR001.JPG", "PAIR001.ARW", "PAIR001.duckedit",
            "SHOT002.PNG", "SHOT003.TIFF", "SHOT004.NRW", "SHOT005.DNG", "SHOT006.WEBP", "SHOT007.SRW"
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
        #expect(byBase["SHOT006"]?.formatLabel == "WEBP")
        #expect(byBase["SHOT007"] != nil)
    }

    @Test("FileScanner.scanFiles pairs loose RAW + JPEG + .photo-edit + .duckedit and preserves PhotoSet metadata")
    func looseFileScanAndWithDuckEditPath() async throws {
        let dir = try makeTempDir("DuckSortLooseEdit")
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpg = dir.appendingPathComponent("LOOSE1.JPG")
        let dng = dir.appendingPathComponent("LOOSE1.DNG")
        let photoEdit = dir.appendingPathComponent("LOOSE1.photo-edit")
        let duckEdit = dir.appendingPathComponent("LOOSE1.duckedit")
        for url in [jpg, dng, photoEdit, duckEdit] {
            try Data([0x01]).write(to: url)
        }

        let result = await FileScanner().scanFiles([jpg, dng, photoEdit, duckEdit])
        #expect(result.photoSets.count == 1)
        let set = result.photoSets[0]
        #expect(set.hasDuckEdit)
        #expect(set.hasEdit)
        #expect(set.preferredEditMasterURL?.pathExtension.uppercased() == "DNG")
        #expect(set.allFiles.count == 4)
        #expect(set.fileBreakdown.contains(where: { $0.role == .duckEdit && $0.roleLabel == "DUCKEDIT" }))

        // withDuckEditPath preserves identity and user state
        var enriched = set
        enriched.rating = 5
        enriched.pick = 1
        enriched.isSelected = true
        let cleared = enriched.withDuckEditPath(nil)
        #expect(cleared.id == set.id)
        #expect(cleared.rating == 5)
        #expect(cleared.pick == 1)
        #expect(cleared.isSelected == true)
        #expect(!cleared.hasDuckEdit)
        #expect(cleared.hasEdit) // still has `.photo-edit`
    }

    @Test("PhotoSet.preferredEditMasterURL follows priority RAW > TIFF > PNG > HEIF > JPEG")
    func editMasterPriorityOrder() {
        let dir = URL(fileURLWithPath: "/tmp/priority")
        let jpg = dir.appendingPathComponent("A.JPG")
        let heic = dir.appendingPathComponent("A.HEIC")
        let png = dir.appendingPathComponent("A.PNG")
        let tiff = dir.appendingPathComponent("A.TIFF")
        let raf = dir.appendingPathComponent("A.RAF")

        #expect(PhotoSet(baseName: "A", mediaFiles: [jpg, heic], editPath: nil).preferredEditMasterURL == heic)
        #expect(PhotoSet(baseName: "A", mediaFiles: [jpg, heic, png], editPath: nil).preferredEditMasterURL == png)
        #expect(PhotoSet(baseName: "A", mediaFiles: [jpg, heic, png, tiff], editPath: nil).preferredEditMasterURL == tiff)
        #expect(PhotoSet(baseName: "A", mediaFiles: [jpg, heic, png, tiff, raf], editPath: nil).preferredEditMasterURL == raf)
    }

    @Test("CollisionResolver pairs in-session .duckedit sidecar even if scan predated it")
    func collisionResolverIncludesNewDuckEdit() throws {
        let src = try makeTempDir("DuckSortPairSrc")
        let dst = try makeTempDir("DuckSortPairDst")
        defer {
            try? FileManager.default.removeItem(at: src)
            try? FileManager.default.removeItem(at: dst)
        }

        let jpg = src.appendingPathComponent("IMG01.JPG")
        let raf = src.appendingPathComponent("IMG01.RAF")
        try Data("jpg".utf8).write(to: jpg)
        try Data("raf".utf8).write(to: raf)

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

    // MARK: - 3. Renderer Pixel-Level Correctness

    @Test("Exposure +200% lifts midtones with soft highlight roll-off (preserves separation) and -200% darkens cleanly")
    func exposureRollOffAndNegative() async throws {
        let renderer = PhotoEditRenderer.shared

        let mid = solidCI(0.25, 0.25, 0.25)
        let hi1 = solidCI(0.70, 0.70, 0.70)
        let hi2 = solidCI(0.95, 0.95, 0.95)

        let midBase = avgChannel(renderPixels(try #require(await renderer.renderCGImage(from: mid, recipe: .identity))), offset: 0)
        var plus200 = PhotoEditRecipe(); plus200.exposure = 200
        let midBright = avgChannel(renderPixels(try #require(await renderer.renderCGImage(from: mid, recipe: plus200))), offset: 0)
        #expect(midBright > midBase + 20)

        // Bright highlights must retain separation under +200% roll-off (not both hard-clipped to flat 255)
        let hi1Bright = avgChannel(renderPixels(try #require(await renderer.renderCGImage(from: hi1, recipe: plus200))), offset: 0)
        let hi2Bright = avgChannel(renderPixels(try #require(await renderer.renderCGImage(from: hi2, recipe: plus200))), offset: 0)
        #expect(hi2Bright > hi1Bright)

        var minus200 = PhotoEditRecipe(); minus200.exposure = -200
        let midDark = avgChannel(renderPixels(try #require(await renderer.renderCGImage(from: mid, recipe: minus200))), offset: 0)
        #expect(midDark < midBase - 20)
    }

    @Test("Dark vignette darkens corners and inverted vignette (+80%) brightens corners")
    func vignetteAndInvertedVignette() async throws {
        let renderer = PhotoEditRenderer.shared
        let gray = solidCI(0.45, 0.45, 0.45, width: 64, height: 64)

        var darkVig = PhotoEditRecipe(); darkVig.vignette = -80; darkVig.vignetteSoftness = 50
        let darkCG = try #require(await renderer.renderCGImage(from: gray, recipe: darkVig))
        let darkPx = renderPixels(darkCG)
        let darkCorner = pixelRGBA(darkPx, width: darkCG.width, x: 0, y: 0).0
        let darkCenter = pixelRGBA(darkPx, width: darkCG.width, x: darkCG.width / 2, y: darkCG.height / 2).0
        #expect(darkCorner < darkCenter - 10)

        var invVig = PhotoEditRecipe(); invVig.vignette = 80; invVig.vignetteSoftness = 50
        let invCG = try #require(await renderer.renderCGImage(from: gray, recipe: invVig))
        let invPx = renderPixels(invCG)
        let invCorner = pixelRGBA(invPx, width: invCG.width, x: 0, y: 0).0
        let invCenter = pixelRGBA(invPx, width: invCG.width, x: invCG.width / 2, y: invCG.height / 2).0
        #expect(invCorner > invCenter + 10)
    }

    @Test("White balance temperature warms (+80) and cools (-80) properly")
    func whiteBalanceTemperature() async throws {
        let renderer = PhotoEditRenderer.shared
        let gray = solidCI(0.5, 0.5, 0.5)

        var warm = PhotoEditRecipe(); warm.temperature = 80
        let warmPx = renderPixels(try #require(await renderer.renderCGImage(from: gray, recipe: warm)))
        let warmR = avgChannel(warmPx, offset: 0)
        let warmB = avgChannel(warmPx, offset: 2)
        #expect(warmR > warmB + 10)

        var cool = PhotoEditRecipe(); cool.temperature = -80
        let coolPx = renderPixels(try #require(await renderer.renderCGImage(from: gray, recipe: cool)))
        let coolR = avgChannel(coolPx, offset: 0)
        let coolB = avgChannel(coolPx, offset: 2)
        #expect(coolB > coolR + 10)
    }

    @Test("Black & White mixer outputs grayscale and respects Red/Blue channel weights")
    func blackAndWhiteMixer() async throws {
        let renderer = PhotoEditRenderer.shared
        let split = splitLRCI(
            left: CIColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1),
            right: CIColor(red: 0.1, green: 0.1, blue: 0.9, alpha: 1)
        )
        var recipe = PhotoEditRecipe()
        recipe.blackAndWhite = BlackAndWhiteSettings(isEnabled: true, red: 100, green: 0, blue: -100, tone: 0, intensity: 100, contrast: 0)

        let cg = try #require(await renderer.renderCGImage(from: split, recipe: recipe))
        let px = renderPixels(cg)
        let leftP = pixelRGBA(px, width: cg.width, x: 8, y: cg.height / 2)
        let rightP = pixelRGBA(px, width: cg.width, x: cg.width - 8, y: cg.height / 2)

        #expect(abs(leftP.0 - leftP.1) <= 1.5 && abs(leftP.1 - leftP.2) <= 1.5)
        #expect(abs(rightP.0 - rightP.1) <= 1.5 && abs(rightP.1 - rightP.2) <= 1.5)
        #expect(leftP.0 > rightP.0 + 30)
    }

    @Test("Fade lifts pure black and Invert Colors flips dark to bright")
    func fadeAndInvertColors() async throws {
        let renderer = PhotoEditRenderer.shared
        let black = solidCI(0, 0, 0)

        var fade = PhotoEditRecipe(); fade.fade = 80
        let fadeLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: black, recipe: fade))))
        #expect(fadeLuma > 10)

        var inv = PhotoEditRecipe(); inv.invertColors = true
        let invLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: black, recipe: inv))))
        #expect(invLuma > 240)
    }

    @Test("Geometry handles 90-degree rotate, straighten, cropRect, and horizontal flip")
    func geometryTransforms() async throws {
        let renderer = PhotoEditRenderer.shared
        let split = splitLRCI(
            left: CIColor(red: 0.95, green: 0.05, blue: 0.05, alpha: 1),
            right: CIColor(red: 0.05, green: 0.05, blue: 0.95, alpha: 1),
            width: 64, height: 32
        )

        var rot = PhotoEditRecipe(); rot.rotationQuarterTurns = 1
        let rotCG = try #require(await renderer.renderCGImage(from: split, recipe: rot))
        #expect(rotCG.width == 32 && rotCG.height == 64)

        var straighten = PhotoEditRecipe(); straighten.straightenAngle = 15
        let stCG = try #require(await renderer.renderCGImage(from: split, recipe: straighten))
        #expect(stCG.width == 64 && stCG.height == 32)
        let stPx = renderPixels(stCG)
        let corner = pixelRGBA(stPx, width: stCG.width, x: 0, y: 0)
        #expect(corner.0 + corner.1 + corner.2 > 15) // no black corner gap

        var crop = PhotoEditRecipe(); crop.cropRect = NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let cropCG = try #require(await renderer.renderCGImage(from: split, recipe: crop))
        #expect(cropCG.width == 32 && cropCG.height == 16)

        var flip = PhotoEditRecipe(); flip.flipHorizontal = true
        let flipCG = try #require(await renderer.renderCGImage(from: split, recipe: flip))
        let flipPx = renderPixels(flipCG)
        let newLeft = pixelRGBA(flipPx, width: flipCG.width, x: 4, y: flipCG.height / 2)
        let newRight = pixelRGBA(flipPx, width: flipCG.width, x: flipCG.width - 4, y: flipCG.height / 2)
        #expect(newLeft.2 > newLeft.0)   // now blue on left
        #expect(newRight.0 > newRight.2) // now red on right
    }

    @Test("Selective masks (Linear, Radial, Inverted Vignette, Color Range, Luminance Range, Sky, Disabled)")
    func selectiveMasksBehavior() async throws {
        let renderer = PhotoEditRenderer.shared

        // Linear gradient (normal vs inverted)
        let gray64 = solidCI(0.35, 0.35, 0.35, width: 64, height: 64)
        var linNorm = PhotoEditRecipe()
        var lMask = SelectiveMaskLayer.makeDefault(kind: .linearGradient, inverted: false)
        lMask.startPoint = NormalizedPoint(x: 0.5, y: 0.95) // bottom
        lMask.endPoint = NormalizedPoint(x: 0.5, y: 0.05)   // top
        lMask.adjustments.basicEnabled = true
        lMask.adjustments.exposure = 120
        linNorm.masks = [lMask]
        let linCG = try #require(await renderer.renderCGImage(from: gray64, recipe: linNorm))
        let linPx = renderPixels(linCG)
        // Row y=0 in RGBA bitmap rendered from CIImage is top; y=height-1 is bottom
        let topL = pixelRGBA(linPx, width: 64, x: 32, y: 2).0
        let botL = pixelRGBA(linPx, width: 64, x: 32, y: 61).0
        #expect(botL > topL + 15)

        var linInv = linNorm
        linInv.masks[0].inverted = true
        let linInvCG = try #require(await renderer.renderCGImage(from: gray64, recipe: linInv))
        let linInvPx = renderPixels(linInvCG)
        let topLI = pixelRGBA(linInvPx, width: 64, x: 32, y: 2).0
        let botLI = pixelRGBA(linInvPx, width: 64, x: 32, y: 61).0
        #expect(topLI > botLI + 15)

        // Radial gradient (normal brightens center; inverted vignette brightens corners)
        var radNorm = PhotoEditRecipe()
        var rMask = SelectiveMaskLayer.makeDefault(kind: .radialGradient, inverted: false)
        rMask.radiusX = 0.38; rMask.radiusY = 0.38; rMask.feather = 50
        rMask.adjustments.exposure = 120
        radNorm.masks = [rMask]
        let radCG = try #require(await renderer.renderCGImage(from: gray64, recipe: radNorm))
        let radPx = renderPixels(radCG)
        #expect(pixelRGBA(radPx, width: 64, x: 32, y: 32).0 > pixelRGBA(radPx, width: 64, x: 0, y: 0).0 + 15)

        var radInv = radNorm
        radInv.masks[0].inverted = true
        let radInvCG = try #require(await renderer.renderCGImage(from: gray64, recipe: radInv))
        let radInvPx = renderPixels(radInvCG)
        #expect(pixelRGBA(radInvPx, width: 64, x: 0, y: 0).0 > pixelRGBA(radInvPx, width: 64, x: 32, y: 32).0 + 15)

        // Color Range mask targeting blue (~0.66) affects blue half much more than red half
        let redBlue = splitLRCI(
            left: CIColor(red: 0.8, green: 0.15, blue: 0.15, alpha: 1),
            right: CIColor(red: 0.15, green: 0.2, blue: 0.85, alpha: 1),
            width: 64, height: 32
        )
        let baseRB = renderPixels(try #require(await renderer.renderCGImage(from: redBlue, recipe: .identity)))
        var colorMaskR = PhotoEditRecipe()
        var cMask = SelectiveMaskLayer.makeDefault(kind: .colorRange)
        cMask.targetHue = 0.66
        cMask.colorRangeSoftness = 40
        cMask.adjustments.brightness = 80
        colorMaskR.masks = [cMask]
        let afterRB = renderPixels(try #require(await renderer.renderCGImage(from: redBlue, recipe: colorMaskR)))
        let redDelta = abs(pixelRGBA(afterRB, width: 64, x: 8, y: 16).1 - pixelRGBA(baseRB, width: 64, x: 8, y: 16).1)
        let blueDelta = abs(pixelRGBA(afterRB, width: 64, x: 56, y: 16).1 - pixelRGBA(baseRB, width: 64, x: 56, y: 16).1)
        #expect(blueDelta > redDelta + 15)

        // Luminance Range mask targeting highlights (0.65...1.0) affects bright half more than dark half
        let darkBright = splitLRCI(
            left: CIColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1),
            right: CIColor(red: 0.82, green: 0.82, blue: 0.82, alpha: 1),
            width: 64, height: 32
        )
        let baseDB = renderPixels(try #require(await renderer.renderCGImage(from: darkBright, recipe: .identity)))
        var lumR = PhotoEditRecipe()
        var lumMask = SelectiveMaskLayer.makeDefault(kind: .luminanceRange)
        lumMask.luminanceMin = 0.65; lumMask.luminanceMax = 1.0
        lumMask.adjustments.exposure = -150
        lumR.masks = [lumMask]
        let afterDB = renderPixels(try #require(await renderer.renderCGImage(from: darkBright, recipe: lumR)))
        let darkDelta = abs(pixelRGBA(afterDB, width: 64, x: 8, y: 16).0 - pixelRGBA(baseDB, width: 64, x: 8, y: 16).0)
        let brightDelta = abs(pixelRGBA(afterDB, width: 64, x: 56, y: 16).0 - pixelRGBA(baseDB, width: 64, x: 56, y: 16).0)
        #expect(brightDelta > darkDelta + 20)

        // Sky mask affects upper blue sky pixels much more than lower dark ground pixels
        let skyScene = splitTBCI(
            top: CIColor(red: 0.28, green: 0.52, blue: 0.88, alpha: 1),
            bottom: CIColor(red: 0.16, green: 0.22, blue: 0.12, alpha: 1),
            width: 64, height: 64
        )
        let baseSky = renderPixels(try #require(await renderer.renderCGImage(from: skyScene, recipe: .identity)))
        var skyR = PhotoEditRecipe()
        var skyMask = SelectiveMaskLayer.makeDefault(kind: .sky)
        skyMask.adjustments.exposure = -120
        skyR.masks = [skyMask]
        let afterSky = renderPixels(try #require(await renderer.renderCGImage(from: skyScene, recipe: skyR)))
        let skyDelta = abs(pixelRGBA(afterSky, width: 64, x: 32, y: 8).2 - pixelRGBA(baseSky, width: 64, x: 32, y: 8).2)
        let groundDelta = abs(pixelRGBA(afterSky, width: 64, x: 32, y: 56).2 - pixelRGBA(baseSky, width: 64, x: 32, y: 56).2)
        #expect(skyDelta > groundDelta + 15)

        // Disabled mask and opacity=0 produce identical output to identity
        var disabledR = PhotoEditRecipe()
        var dMask = SelectiveMaskLayer.makeDefault(kind: .radialGradient)
        dMask.isEnabled = false
        dMask.adjustments.exposure = 200
        disabledR.masks = [dMask]
        let disPx = renderPixels(try #require(await renderer.renderCGImage(from: gray64, recipe: disabledR)))
        let idPx = renderPixels(try #require(await renderer.renderCGImage(from: gray64, recipe: .identity)))
        #expect(disPx == idPx)

        var zeroOpR = disabledR
        zeroOpR.masks[0].isEnabled = true
        zeroOpR.masks[0].opacity = 0
        let zeroPx = renderPixels(try #require(await renderer.renderCGImage(from: gray64, recipe: zeroOpR)))
        #expect(zeroPx == idPx)
    }

    @Test("Auto Enhance lifts dark images, lowers bright images, and preserves geometry and masks")
    func autoEnhanceBehavior() async throws {
        let renderer = PhotoEditRenderer.shared

        var existing = PhotoEditRecipe()
        existing.cropRect = NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        existing.straightenAngle = 3.5
        existing.rotationQuarterTurns = 2
        existing.masks = [.makeDefault(kind: .sky)]

        let dark = solidCI(0.18, 0.18, 0.18)
        let darkEnhanced = await renderer.autoEnhance(image: dark, baseRecipe: existing)
        #expect(darkEnhanced.exposure > 0)
        #expect(EditSliderRange.exposure.contains(darkEnhanced.exposure))
        #expect(darkEnhanced.appliedPresetName == "Auto Enhance")
        #expect(darkEnhanced.cropRect == existing.cropRect)
        #expect(darkEnhanced.straightenAngle == 3.5)
        #expect(darkEnhanced.rotationQuarterTurns == 2)
        #expect(darkEnhanced.masks == existing.masks)

        let bright = solidCI(0.90, 0.90, 0.90)
        let brightEnhanced = await renderer.autoEnhance(image: bright)
        #expect(brightEnhanced.exposure < 0)
        #expect(EditSliderRange.exposure.contains(brightEnhanced.exposure))
    }

    // MARK: - 4. Full-Resolution Export & Unified Routed Export

    @Test("renderToJPEG exports a valid JPEG with embedded IPTC keywords")
    func renderToJPEGWithKeywords() async throws {
        let dir = try makeTempDir("DuckSortExportJPEG")
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcURL = dir.appendingPathComponent("SRC.png")
        let dstURL = dir.appendingPathComponent("OUT.jpg")

        let srcCI = solidCI(0.3, 0.45, 0.65, width: 64, height: 64)
        try CIContext().writePNGRepresentation(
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

    @Test("RoutedTransferService Copy + Edited JPEGs subfolder preserves master, .duckedit, .xmp, and rendered JPEG")
    func routedCopyWithEditedJPEGSubfolder() async throws {
        let src = try makeTempDir("DuckSortUnifiedCopySrc")
        let dst = try makeTempDir("DuckSortUnifiedCopyDst")
        defer {
            try? FileManager.default.removeItem(at: src)
            try? FileManager.default.removeItem(at: dst)
        }

        let png = src.appendingPathComponent("SHOT100.png")
        try CIContext().writePNGRepresentation(
            of: solidCI(0.85, 0.15, 0.15, width: 64, height: 64),
            to: png,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        var recipe = PhotoEditRecipe()
        recipe.blackAndWhite.isEnabled = true
        let duckEditURL = EditSidecarStore.sidecarURL(forMediaURL: png)
        try EditSidecarStore.save(recipe, to: duckEditURL)

        let photo = PhotoSet(baseName: "SHOT100", mediaFiles: [png], editPath: nil, duckEditPath: duckEditURL)
        let routed = RoutedPhoto(
            photoSet: photo,
            metadata: MetadataSnapshot(),
            tags: [CustomTag(name: "Rowan", categoryID: UUID())]
        )

        let plan = RoutedPlan(
            operation: .copyOriginals,
            baseDestination: dst,
            rule: [],
            photos: [routed],
            exportEditedJPEGs: true,
            jpegQuality: 0.92,
            jpegSubfolderName: "Edited JPEGs"
        )
        let summary = try await RoutedTransferService().execute(plan, categoryNameProvider: { _ in nil })

        #expect(summary.sidecarFailures == 0)
        #expect(summary.exportedJPEGCount == 1)
        #expect(FileManager.default.fileExists(atPath: dst.appendingPathComponent("SHOT100.png").path))
        #expect(FileManager.default.fileExists(atPath: dst.appendingPathComponent("SHOT100.duckedit").path))
        #expect(FileManager.default.fileExists(atPath: dst.appendingPathComponent("SHOT100.xmp").path))

        let exportedJPEG = dst.appendingPathComponent("Edited JPEGs/SHOT100.jpg")
        #expect(FileManager.default.fileExists(atPath: exportedJPEG.path))
        let imgSrc = try #require(CGImageSourceCreateWithURL(exportedJPEG as CFURL, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(imgSrc, 0, nil))
        let px = renderPixels(cg)
        let p = pixelRGBA(px, width: cg.width, x: 32, y: 32)
        #expect(abs(p.0 - p.1) <= 3 && abs(p.1 - p.2) <= 3) // B&W edit visibly baked into JPEG!

        let props = try #require(CGImageSourceCopyPropertiesAtIndex(imgSrc, 0, nil) as? [CFString: Any])
        let iptc = try #require(props[kCGImagePropertyIPTCDictionary] as? [CFString: Any])
        let kws = try #require(iptc[kCGImagePropertyIPTCKeywords] as? [String])
        #expect(kws.contains("Rowan"))
    }

    @Test("RoutedTransferService Move + multi-person fan-out exports JPEG to every tagged person and removes source")
    func routedMoveMultiPersonFanOutWithEditedJPEG() async throws {
        let src = try makeTempDir("DuckSortUnifiedMoveSrc")
        let dst = try makeTempDir("DuckSortUnifiedMoveDst")
        defer {
            try? FileManager.default.removeItem(at: src)
            try? FileManager.default.removeItem(at: dst)
        }

        let peopleCategoryID = UUID()
        let png = src.appendingPathComponent("GROUP01.png")
        try CIContext().writePNGRepresentation(
            of: solidCI(0.3, 0.4, 0.5, width: 48, height: 48),
            to: png,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        var recipe = PhotoEditRecipe(); recipe.exposure = 30
        let duckEditURL = EditSidecarStore.sidecarURL(forMediaURL: png)
        try EditSidecarStore.save(recipe, to: duckEditURL)

        let photo = PhotoSet(baseName: "GROUP01", mediaFiles: [png], editPath: nil, duckEditPath: duckEditURL)
        let routed = RoutedPhoto(
            photoSet: photo,
            metadata: MetadataSnapshot(),
            tags: [
                CustomTag(name: "Bryce", categoryID: peopleCategoryID),
                CustomTag(name: "Liam", categoryID: peopleCategoryID)
            ]
        )

        let plan = RoutedPlan(
            operation: .moveOriginals,
            baseDestination: dst,
            rule: [.tagCategory(peopleCategoryID)],
            photos: [routed],
            exportEditedJPEGs: true,
            jpegQuality: 0.90,
            jpegSubfolderName: nil
        )
        let summary = try await RoutedTransferService().execute(
            plan,
            categoryNameProvider: { $0 == peopleCategoryID ? "People" : nil }
        )

        #expect(summary.sidecarFailures == 0)
        #expect(summary.exportedJPEGCount == 2)
        for person in ["Bryce", "Liam"] {
            let folder = dst.appendingPathComponent(person)
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("GROUP01.png").path))
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("GROUP01.duckedit").path))
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("GROUP01.jpg").path))
        }
        // Source files cleaned up after move
        #expect(!FileManager.default.fileExists(atPath: png.path))
        #expect(!FileManager.default.fileExists(atPath: duckEditURL.path))
    }

    // MARK: - 5. ViewModel Develop Actions

    @MainActor
    @Test("PhotoLibraryViewModel updates, flushes, resets, copies, and pastes edits preserving geometry")
    func viewModelDevelopLifecycle() async throws {
        let dir = try makeTempDir("DuckSortVMDevelop")
        defer { try? FileManager.default.removeItem(at: dir) }

        let u1 = dir.appendingPathComponent("VM01.jpg")
        let u2 = dir.appendingPathComponent("VM02.jpg")
        try Data([0x01]).write(to: u1)
        try Data([0x02]).write(to: u2)

        let p1 = PhotoSet(baseName: "VM01", mediaFiles: [u1], editPath: nil)
        let p2 = PhotoSet(baseName: "VM02", mediaFiles: [u2], editPath: nil)

        // Seed p2 with a unique crop and rotation
        var p2Existing = PhotoEditRecipe()
        p2Existing.cropRect = NormalizedRect(x: 0.1, y: 0.2, width: 0.6, height: 0.5)
        p2Existing.rotationQuarterTurns = 1
        let p2Saved = try EditSidecarStore.save(p2Existing, for: p2)

        let vm = PhotoLibraryViewModel()
        vm.photoSets = [p1, p2.withDuckEditPath(p2Saved)]
        await Task.yield()
        let p1Index = try #require(vm.filteredPhotoSets.firstIndex(where: { $0.id == p1.id }))
        vm.focusedPhotoIndex = p1Index

        vm.loadActiveEditRecipe(for: p1.id)
        #expect(vm.activeEditRecipe.isIdentity)

        var edit = PhotoEditRecipe()
        edit.exposure = 55
        edit.contrast = 18
        edit.temperature = 14
        edit.rotationQuarterTurns = 3
        vm.updateActiveEditRecipe(edit, for: p1.id)
        #expect(vm.activeEditRecipe.exposure == 55)
        #expect((vm.editVersionByPhotoID[p1.id] ?? 0) >= 1)
        #expect(vm.photoSets[0].hasDuckEdit)

        vm.flushActiveEditSave()
        let p1Disk = EditSidecarStore.sidecarURL(forMediaURL: u1)
        #expect(FileManager.default.fileExists(atPath: p1Disk.path))

        // Copy from p1 and paste onto p2 — color/light transfers, p2's crop & rotation stay intact
        vm.copyFocusedPhotoEdits()
        var selSets = vm.photoSets
        selSets[0].isSelected = false
        selSets[1].isSelected = true
        vm.photoSets = selSets
        await Task.yield()
        vm.pasteEditsToSelection()
        let p2After = EditSidecarStore.load(for: vm.photoSets[1])
        #expect(p2After.exposure == 55)
        #expect(p2After.contrast == 18)
        #expect(p2After.temperature == 14)
        #expect(p2After.cropRect == p2Existing.cropRect)
        #expect(p2After.rotationQuarterTurns == 1)

        // Reset p1 removes its `.duckedit` sidecar after flush
        vm.focusedPhotoIndex = try #require(vm.filteredPhotoSets.firstIndex(where: { $0.id == p1.id }))
        vm.resetFocusedPhotoEdits()
        vm.flushActiveEditSave()
        #expect(vm.activeEditRecipe.isIdentity)
        #expect(!FileManager.default.fileExists(atPath: p1Disk.path))
    }

    // MARK: - 6. Full Photomator Tool Parity Tests

    @Test("Selective Color 8-band HSL shifts targeted blue hue without altering red")
    func selectiveColor8BandHSL() async throws {
        let renderer = PhotoEditRenderer.shared
        let rb = splitLRCI(
            left: CIColor(red: 0.85, green: 0.12, blue: 0.12, alpha: 1),
            right: CIColor(red: 0.12, green: 0.18, blue: 0.88, alpha: 1)
        )
        let base = renderPixels(try #require(await renderer.renderCGImage(from: rb, recipe: .identity)))

        var r = PhotoEditRecipe()
        r.base.selectiveColorEnabled = true
        r.base.selectiveColor.blue.luminance = -80
        let out = renderPixels(try #require(await renderer.renderCGImage(from: rb, recipe: r)))

        let redDelta = abs(pixelRGBA(out, width: 64, x: 8, y: 16).0 - pixelRGBA(base, width: 64, x: 8, y: 16).0)
        let blueDelta = abs(pixelRGBA(out, width: 64, x: 56, y: 16).2 - pixelRGBA(base, width: 64, x: 56, y: 16).2)
        #expect(blueDelta > redDelta + 20)
    }

    @Test("3-Way Color Balance wheels tint highlights/shadows and master")
    func colorBalanceWheels() async throws {
        let renderer = PhotoEditRenderer.shared
        let gray = solidCI(0.5, 0.5, 0.5)
        var r = PhotoEditRecipe()
        r.base.colorBalanceEnabled = true
        r.base.colorBalance.master = ColorWheelValue(hue: 0, saturation: 80, luminance: 0) // red shift
        let px = renderPixels(try #require(await renderer.renderCGImage(from: gray, recipe: r)))
        #expect(avgChannel(px, offset: 0) > avgChannel(px, offset: 2) + 10)
    }

    @Test("Levels, Curves, Replace Color, Channel Mixer, Perspective & Layer Intensity")
    func proPhotomatorTools() async throws {
        let renderer = PhotoEditRenderer.shared
        let gray = solidCI(0.45, 0.45, 0.45, width: 64, height: 64)
        let baseLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: gray, recipe: .identity))))

        // Levels: lowering mid gamma (< 0.5) brightens midtones
        var lv = PhotoEditRecipe()
        lv.base.levelsEnabled = true
        lv.base.levels.rgb.mid = 0.28
        let lvLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: gray, recipe: lv))))
        #expect(lvLuma > baseLuma + 15)

        // Curves: lifting midpoint brightens image
        var cv = PhotoEditRecipe()
        cv.base.curvesEnabled = true
        cv.base.curves.master = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.78), CurvePoint(x: 1, y: 1)]
        let cvLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: gray, recipe: cv))))
        #expect(cvLuma > baseLuma + 20)

        // Replace Color: shifting red (0.0) toward green/cyan (~0.45) boosts green over red
        let redImg = solidCI(0.85, 0.15, 0.15)
        var rc = PhotoEditRecipe()
        rc.base.replaceColor = ReplaceColorSettings(isEnabled: true, fromHue: 0.0, toHue: 0.45, range: 60, intensity: 100)
        let rcPx = renderPixels(try #require(await renderer.renderCGImage(from: redImg, recipe: rc)))
        #expect(avgChannel(rcPx, offset: 1) > avgChannel(rcPx, offset: 0) + 15)

        // Channel Mixer: zeroing red channel drops red output near 0
        var cm = PhotoEditRecipe()
        cm.base.channelMixerEnabled = true
        cm.base.channelMixer.redOutR = 0
        let cmPx = renderPixels(try #require(await renderer.renderCGImage(from: redImg, recipe: cm)))
        #expect(avgChannel(cmPx, offset: 0) < 20)

        // Perspective transform produces valid non-empty image
        var persp = PhotoEditRecipe()
        persp.perspectiveVertical = 40
        persp.perspectiveHorizontal = -25
        let perspCG = try #require(await renderer.renderCGImage(from: gray, recipe: persp))
        #expect(perspCG.width == 64 && perspCG.height == 64)

        // Layer Intensity = 50% blends halfway between original and +100 brightness
        var fullBright = PhotoEditRecipe(); fullBright.brightness = 100
        var halfBright = fullBright; halfBright.base.intensity = 50
        let fullLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: gray, recipe: fullBright))))
        let halfLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: gray, recipe: halfBright))))
        #expect(halfLuma > baseLuma + 5 && halfLuma < fullLuma - 5)
    }

    @Test("Brush mask renders add/erase strokes and produces overlay & B&W thumbnail + live histogram")
    func brushMaskOverlayThumbnailAndHistogram() async throws {
        let dir = try makeTempDir("DuckSortBrush")
        defer { try? FileManager.default.removeItem(at: dir) }
        let srcURL = dir.appendingPathComponent("BRUSH.png")
        try CIContext().writePNGRepresentation(
            of: solidCI(0.35, 0.45, 0.70, width: 64, height: 64),
            to: srcURL,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        var brush = SelectiveMaskLayer.makeDefault(kind: .brush)
        brush.feather = 0
        brush.brushStrokes = [
            BrushStroke(points: [NormalizedPoint(x: 0.2, y: 0.5)], radius: 0.22, softness: 0.2, isErase: false),
            BrushStroke(points: [NormalizedPoint(x: 0.2, y: 0.5)], radius: 0.06, softness: 0.0, isErase: true)
        ]
        brush.adjustments.basicEnabled = true
        brush.adjustments.exposure = 120

        var r = PhotoEditRecipe()
        r.masks = [brush]

        let renderer = PhotoEditRenderer.shared
        let cg = try #require(await renderer.renderPreview(sourceURL: srcURL, recipe: r, maxDimension: 128))
        let px = renderPixels(cg)
        // Painted ring near (0.28, 0.5) should be brighter than untouched right side (0.85, 0.5)
        let ringL = pixelRGBA(px, width: cg.width, x: Int(Double(cg.width) * 0.28), y: cg.height / 2).0
        let bgL = pixelRGBA(px, width: cg.width, x: Int(Double(cg.width) * 0.85), y: cg.height / 2).0
        #expect(ringL > bgL + 15)

        let overlay = try #require(await renderer.renderMaskOverlay(sourceURL: srcURL, recipe: r, layer: brush, maxDimension: 128))
        #expect(overlay.width == 64 && overlay.height == 64)

        let thumb = try #require(await renderer.renderMaskThumbnail(sourceURL: srcURL, layer: brush))
        #expect(thumb.width == 64 && thumb.height == 64)

        let hist = PhotoEditRenderer.computeHistogram(from: cg)
        #expect(hist.red.count == 128 && hist.green.count == 128 && hist.blue.count == 128 && hist.luma.count == 128)
        #expect(hist.hueSpectrum.count == 64)
        #expect((hist.luma.max() ?? 0) == 1.0)
    }

    // MARK: - 5. Color-Managed Pipeline & Control Accuracy Regression Tests

    @Test("Screenshot settings keep skin tone natural (not neon red) and preserve dark shadow detail")
    func skinToneAndShadowsNoRedCastOrCrush() async throws {
        let renderer = PhotoEditRenderer.shared

        var recipe = PhotoEditRecipe()
        recipe.temperature = 2
        recipe.tint = -1
        recipe.exposure = 14
        recipe.highlights = -8
        recipe.shadows = -27
        recipe.contrast = 61

        let skin = solidCI(0.76, 0.54, 0.44)
        let skinBase = renderPixels(try #require(await renderer.renderCGImage(from: skin, recipe: .identity)))
        let skinAfter = renderPixels(try #require(await renderer.renderCGImage(from: skin, recipe: recipe)))

        let baseR = avgChannel(skinBase, offset: 0)
        let baseG = avgChannel(skinBase, offset: 1)
        let baseB = avgChannel(skinBase, offset: 2)
        let afterR = avgChannel(skinAfter, offset: 0)
        let afterG = avgChannel(skinAfter, offset: 1)
        let afterB = avgChannel(skinAfter, offset: 2)

        // Green and blue must remain close in proportion to red (no glowing tomato-red shift)
        let baseGR = baseG / max(baseR, 1)
        let afterGR = afterG / max(afterR, 1)
        let baseBR = baseB / max(baseR, 1)
        let afterBR = afterB / max(afterR, 1)
        #expect(abs(afterGR - baseGR) < 0.12)
        #expect(abs(afterBR - baseBR) < 0.12)

        // Dark shadow swatch must remain clearly visible (> 12/255), not crushed to pure black
        let dark = solidCI(0.16, 0.16, 0.16)
        let darkAfter = renderPixels(try #require(await renderer.renderCGImage(from: dark, recipe: recipe)))
        #expect(avgLuma(darkAfter) > 12.0)
    }

    @Test("Exposure +1% is continuous on white (no sudden roll-off drop)")
    func exposurePlusOneContinuity() async throws {
        let renderer = PhotoEditRenderer.shared
        let white = solidCI(1.0, 1.0, 1.0)
        var plusOne = PhotoEditRecipe()
        plusOne.exposure = 1
        let px = renderPixels(try #require(await renderer.renderCGImage(from: white, recipe: plusOne)))
        #expect(avgChannel(px, offset: 0) >= 245.0)
        #expect(avgChannel(px, offset: 1) >= 245.0)
        #expect(avgChannel(px, offset: 2) >= 245.0)
    }

    @Test("White Balance Tint and Grey Eyedropper neutralize green, magenta, and blue casts")
    func tintAndGreyEyedropperDirection() async throws {
        let renderer = PhotoEditRenderer.shared
        let gray = solidCI(0.5, 0.5, 0.5)

        var magenta = PhotoEditRecipe(); magenta.tint = 80
        let magPx = renderPixels(try #require(await renderer.renderCGImage(from: gray, recipe: magenta)))
        #expect(avgChannel(magPx, offset: 0) > avgChannel(magPx, offset: 1) + 5)
        #expect(avgChannel(magPx, offset: 2) > avgChannel(magPx, offset: 1) + 5)

        var green = PhotoEditRecipe(); green.tint = -80
        let grnPx = renderPixels(try #require(await renderer.renderCGImage(from: gray, recipe: green)))
        #expect(avgChannel(grnPx, offset: 1) > avgChannel(grnPx, offset: 0) + 5)
        #expect(avgChannel(grnPx, offset: 1) > avgChannel(grnPx, offset: 2) + 5)

        // Grey eyedropper sampling on temp files with known color casts
        let dir = try makeTempDir("DuckSortEyedropper")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = CIContext()

        func writeSwatch(_ name: String, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try ctx.writePNGRepresentation(
                of: solidCI(r, g, b, width: 32, height: 32),
                to: url,
                format: .RGBA8,
                colorSpace: CGColorSpaceCreateDeviceRGB()
            )
            return url
        }

        let greenURL = try writeSwatch("green.png", 0.4, 0.7, 0.4)
        let magentaURL = try writeSwatch("magenta.png", 0.7, 0.4, 0.7)
        let blueURL = try writeSwatch("blue.png", 0.35, 0.45, 0.75)

        let gWB = try #require(await renderer.sampleGreyBalance(sourceURL: greenURL, at: NormalizedPoint(x: 0.5, y: 0.5)))
        #expect(gWB.tint > 0)

        let mWB = try #require(await renderer.sampleGreyBalance(sourceURL: magentaURL, at: NormalizedPoint(x: 0.5, y: 0.5)))
        #expect(mWB.tint < 0)

        let bWB = try #require(await renderer.sampleGreyBalance(sourceURL: blueURL, at: NormalizedPoint(x: 0.5, y: 0.5)))
        #expect(bWB.temperature > 0)
    }

    @Test("Basic controls: Highlights (+/−), Black Point (+/−), and Brightness preserve exact polarity")
    func basicControlsPolarity() async throws {
        let renderer = PhotoEditRenderer.shared

        // Highlights
        let bright = solidCI(0.82, 0.82, 0.82)
        let baseHi = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: bright, recipe: .identity))))
        var hiUp = PhotoEditRecipe(); hiUp.highlights = 100
        var hiDown = PhotoEditRecipe(); hiDown.highlights = -100
        let upLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: bright, recipe: hiUp))))
        let downLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: bright, recipe: hiDown))))
        #expect(upLuma > baseHi + 3)
        #expect(downLuma < baseHi - 10)

        // Black Point (positive deepens, negative lifts)
        let dark = solidCI(0.14, 0.14, 0.14)
        let baseDark = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: dark, recipe: .identity))))
        var bpPos = PhotoEditRecipe(); bpPos.blackPoint = 80
        var bpNeg = PhotoEditRecipe(); bpNeg.blackPoint = -80
        let bpPosLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: dark, recipe: bpPos))))
        let bpNegLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: dark, recipe: bpNeg))))
        #expect(bpPosLuma < baseDark - 5)
        #expect(bpNegLuma > baseDark + 5)

        // Brightness keeps pure black at 0 (no milky lift)
        let black = solidCI(0.0, 0.0, 0.0)
        var brUp = PhotoEditRecipe(); brUp.brightness = 100
        let blackAfter = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: black, recipe: brUp))))
        #expect(blackAfter < 2.0)
    }

    @Test("Selective Clarity boosts/softens edge contrast in shadows without altering flat highlights")
    func selectiveClarityTonalZones() async throws {
        let renderer = PhotoEditRenderer.shared
        // Left half: dark shadow edge (0.08 vs 0.24); Right half: flat highlight (0.88)
        let darkL = CIImage(color: CIColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 32))
        let darkR = CIImage(color: CIColor(red: 0.24, green: 0.24, blue: 0.24, alpha: 1))
            .cropped(to: CGRect(x: 16, y: 0, width: 16, height: 32))
        let bright = CIImage(color: CIColor(red: 0.88, green: 0.88, blue: 0.88, alpha: 1))
            .cropped(to: CGRect(x: 32, y: 0, width: 32, height: 32))
        let scene = bright.composited(over: darkR.composited(over: darkL)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32))

        let basePx = renderPixels(try #require(await renderer.renderCGImage(from: scene, recipe: .identity)))
        let baseEdge = abs(pixelRGBA(basePx, width: 64, x: 18, y: 16).0 - pixelRGBA(basePx, width: 64, x: 14, y: 16).0)
        let baseFlat = pixelRGBA(basePx, width: 64, x: 52, y: 16).0

        var pos = PhotoEditRecipe()
        pos.base.selectiveClarityEnabled = true
        pos.base.clarityShadows = 100
        let posPx = renderPixels(try #require(await renderer.renderCGImage(from: scene, recipe: pos)))
        let posEdge = abs(pixelRGBA(posPx, width: 64, x: 18, y: 16).0 - pixelRGBA(posPx, width: 64, x: 14, y: 16).0)
        let posFlat = pixelRGBA(posPx, width: 64, x: 52, y: 16).0
        #expect(posEdge > baseEdge + 3)
        #expect(abs(posFlat - baseFlat) <= 2.0)

        var neg = PhotoEditRecipe()
        neg.base.selectiveClarityEnabled = true
        neg.base.clarityShadows = -100
        let negPx = renderPixels(try #require(await renderer.renderCGImage(from: scene, recipe: neg)))
        let negEdge = abs(pixelRGBA(negPx, width: 64, x: 18, y: 16).0 - pixelRGBA(negPx, width: 64, x: 14, y: 16).0)
        #expect(negEdge < baseEdge - 3)
    }

    @Test("Per-channel RGB Curves affect Red and Blue channels independently")
    func perChannelRGBCurves() async throws {
        let renderer = PhotoEditRenderer.shared
        let gray = solidCI(0.5, 0.5, 0.5)
        func nativePixels(_ cg: CGImage) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let cs = cg.colorSpace ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: &px,
                width: cg.width,
                height: cg.height,
                bitsPerComponent: 8,
                bytesPerRow: cg.width * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return px }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return px
        }

        let basePx = nativePixels(try #require(await renderer.renderCGImage(from: gray, recipe: .identity)))
        let baseR = avgChannel(basePx, offset: 0)
        let baseG = avgChannel(basePx, offset: 1)
        let baseB = avgChannel(basePx, offset: 2)

        var redLift = PhotoEditRecipe()
        redLift.base.curvesEnabled = true
        redLift.base.curves.red = [
            CurvePoint(x: 0, y: 0),
            CurvePoint(x: 0.5, y: 0.8),
            CurvePoint(x: 1, y: 1)
        ]
        let redPx = nativePixels(try #require(await renderer.renderCGImage(from: gray, recipe: redLift)))
        #expect(avgChannel(redPx, offset: 0) > baseR + 30)
        #expect(abs(avgChannel(redPx, offset: 1) - baseG) <= 2)
        #expect(abs(avgChannel(redPx, offset: 2) - baseB) <= 2)

        var blueDrop = PhotoEditRecipe()
        blueDrop.base.curvesEnabled = true
        blueDrop.base.curves.blue = [
            CurvePoint(x: 0, y: 0),
            CurvePoint(x: 0.5, y: 0.2),
            CurvePoint(x: 1, y: 1)
        ]
        let bluePx = nativePixels(try #require(await renderer.renderCGImage(from: gray, recipe: blueDrop)))
        #expect(avgChannel(bluePx, offset: 2) < baseB - 30)
        #expect(abs(avgChannel(bluePx, offset: 0) - baseR) <= 2)
        #expect(abs(avgChannel(bluePx, offset: 1) - baseG) <= 2)
    }

    @Test("Vignette Black Point deepens dark vignette corners rather than lightening them")
    func vignetteBlackPointDeepensCorners() async throws {
        let renderer = PhotoEditRenderer.shared
        let gray = solidCI(0.5, 0.5, 0.5, width: 64, height: 64)

        var vig0 = PhotoEditRecipe()
        vig0.vignette = -80; vig0.vignetteSoftness = 50; vig0.vignetteBlackPoint = 0
        var vig100 = vig0
        vig100.vignetteBlackPoint = 100

        let cg0 = try #require(await renderer.renderCGImage(from: gray, recipe: vig0))
        let cg100 = try #require(await renderer.renderCGImage(from: gray, recipe: vig100))
        let corner0 = pixelRGBA(renderPixels(cg0), width: cg0.width, x: 0, y: 0).0
        let corner100 = pixelRGBA(renderPixels(cg100), width: cg100.width, x: 0, y: 0).0
        #expect(corner100 < corner0 - 8)
    }

    @Test("Histogram ignores extreme clipped black/white spikes when scaling interior bins")
    func histogramResilientToClippedSpikes() {
        let w = 100, h = 10
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            // 60% pure black (0), 40% mid-grey (128)
            let v: UInt8 = (i % 10 < 6) ? 0 : 128
            px[i * 4] = v; px[i * 4 + 1] = v; px[i * 4 + 2] = v; px[i * 4 + 3] = 255
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cg = ctx.makeImage()!
        let hist = PhotoEditRenderer.computeHistogram(from: cg)
        #expect(hist.luma[64] > 0.5)
    }

    @Test("Golden Spiral path is continuous, bounded, and uses cubic curves")
    func goldenSpiralPathGeometry() {
        let rect = CGRect(x: 0, y: 0, width: 300, height: 200)
        let path = DevelopCanvasOverlay.goldenSpiralPath(in: rect)
        #expect(!path.isEmpty)

        let bounds = path.boundingRect
        #expect(bounds.minX >= rect.minX - 1 && bounds.maxX <= rect.maxX + 1)
        #expect(bounds.minY >= rect.minY - 1 && bounds.maxY <= rect.maxY + 1)

        var curveCount = 0
        path.forEach { elem in
            if case .curve = elem { curveCount += 1 }
        }
        #expect(curveCount == 10)
    }

    // MARK: - 6. Smooth Brush, Zoom Controls, Parametric Vignette, Source Badge & Multi-Format Export

    @Test("Brush interpolation fills long gaps and paints fast diagonal strokes continuously")
    func brushInterpolationSmoothness() async throws {
        let sparse = [NormalizedPoint(x: 0.1, y: 0.5), NormalizedPoint(x: 0.9, y: 0.5)]
        let dense = PhotoEditRenderer.interpolatedBrushPoints(from: sparse, spacing: 0.04)
        #expect(dense.count >= 20)
        #expect(dense.first == sparse.first)
        #expect(dense.last == sparse.last)

        let dir = try makeTempDir("DuckSortSmoothBrush")
        defer { try? FileManager.default.removeItem(at: dir) }
        let srcURL = dir.appendingPathComponent("DIAG.png")
        try CIContext().writePNGRepresentation(
            of: solidCI(0.35, 0.35, 0.35, width: 64, height: 64),
            to: srcURL,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        var brush = SelectiveMaskLayer.makeDefault(kind: .brush)
        brush.feather = 0
        // Only two endpoints across the entire diagonal — interpolation must paint the midpoint!
        brush.brushStrokes = [
            BrushStroke(
                points: [NormalizedPoint(x: 0.1, y: 0.1), NormalizedPoint(x: 0.9, y: 0.9)],
                radius: 0.08,
                softness: 0.1,
                isErase: false
            )
        ]
        brush.adjustments.basicEnabled = true
        brush.adjustments.exposure = 140
        var recipe = PhotoEditRecipe()
        recipe.masks = [brush]

        let cg = try #require(await PhotoEditRenderer.shared.renderPreview(sourceURL: srcURL, recipe: recipe, maxDimension: 128))
        let px = renderPixels(cg)
        let midLuma = pixelRGBA(px, width: cg.width, x: cg.width / 2, y: cg.height / 2).0
        let cornerLuma = pixelRGBA(px, width: cg.width, x: cg.width - 4, y: 4).0
        #expect(midLuma > cornerLuma + 20)
    }

    @Test("SynchronizedZoomState clamps zoom (0.5...32.0) and pan offsets cleanly")
    func zoomStateBoundsAndPanClamping() {
        #expect(SynchronizedZoomState.clampedZoom(0.1) == 0.5)
        #expect(SynchronizedZoomState.clampedZoom(64.0) == 32.0)
        #expect(SynchronizedZoomState.clampedZoom(2.5) == 2.5)

        let state = SynchronizedZoomState()
        state.setZoom(40.0)
        #expect(state.zoomScale == 32.0)
        state.zoomOut()
        #expect(state.zoomScale < 32.0)
        state.setZoom(0.2)
        #expect(state.zoomScale == 0.5)
        #expect(state.panOffset == .zero)
        state.toggleFitOrZoom()
        #expect(state.zoomScale == 2.0)
        state.toggleFitOrZoom()
        #expect(state.zoomScale == 1.0)
        #expect(state.panOffset == .zero)

        let fitPan = SynchronizedZoomState.clampedPanOffset(
            CGSize(width: 500, height: -500),
            fittedSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 600, height: 500),
            zoom: 1.0
        )
        #expect(fitPan == .zero)

        let zoomedPan = SynchronizedZoomState.clampedPanOffset(
            CGSize(width: 5000, height: -5000),
            fittedSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 600, height: 500),
            zoom: 4.0
        )
        #expect(zoomedPan.width == 548)
        #expect(zoomedPan.height == -398)
    }

    @Test("Multiplicative pinch zoom and logarithmic slider round-trip across 0.5x...32x")
    func multiplicativeAndLogZoomMapping() {
        for target in [CGFloat(0.5), 1.0, 4.0, 16.0, 32.0] {
            let slider = SynchronizedZoomState.zoomToSlider(target)
            let restored = SynchronizedZoomState.sliderToZoom(slider)
            #expect(abs(restored - target) < 0.001)
        }

        let state = SynchronizedZoomState()
        state.setZoom(1.0)
        state.pinchScale = 1.5
        #expect(abs(state.effectiveZoom - 1.5) < 0.001)

        state.setZoom(16.0)
        state.pinchScale = 1.5
        #expect(abs(state.effectiveZoom - 24.0) < 0.001)

        state.pinchScale = 3.0
        #expect(state.effectiveZoom == 32.0)

        state.setZoom(16.0)
        state.pinchScale = 0.5
        #expect(abs(state.effectiveZoom - 8.0) < 0.001)
    }

    @Test("Fine Vignette controls: Circle, Rotation, Center Offset, Size, and Highlights Protection")
    func fineVignetteShapeRotationCenterAndHighlights() async throws {
        let renderer = PhotoEditRenderer.shared

        // 1. Circle (roundness = +100) on 2:1 wide image darkens left/right edges evenly compared to equal radius
        let wide = solidCI(0.55, 0.55, 0.55, width: 128, height: 64)
        var circleVig = PhotoEditRecipe()
        circleVig.vignette = -90
        circleVig.vignetteSoftness = 15
        circleVig.base.vignetteSize = 100
        circleVig.base.vignetteRoundness = 100
        let cCG = try #require(await renderer.renderCGImage(from: wide, recipe: circleVig))
        let cPx = renderPixels(cCG)
        // Points at distance 30 from center (64, 32): horizontally (94, 32) and vertically (64, 2)
        let horizP = pixelRGBA(cPx, width: cCG.width, x: 94, y: 32).0
        let vertP = pixelRGBA(cPx, width: cCG.width, x: 64, y: 2).0
        #expect(abs(horizP - vertP) <= 6)

        // 2. Rotation (roundness = -100 elongated ellipse): 0° vs 90° swaps darkened axes
        let sq = solidCI(0.6, 0.6, 0.6, width: 96, height: 96)
        var rot0 = PhotoEditRecipe()
        rot0.vignette = -90; rot0.vignetteSoftness = 20
        rot0.base.vignetteRoundness = -100; rot0.base.vignetteSize = 65; rot0.base.vignetteRotation = 0
        var rot90 = rot0
        rot90.base.vignetteRotation = 90
        let r0Px = renderPixels(try #require(await renderer.renderCGImage(from: sq, recipe: rot0)))
        let r90Px = renderPixels(try #require(await renderer.renderCGImage(from: sq, recipe: rot90)))
        // At 0° (wide horizontal): top edge (48, 8) is darker than right edge (88, 48)
        #expect(pixelRGBA(r0Px, width: 96, x: 48, y: 8).0 < pixelRGBA(r0Px, width: 96, x: 88, y: 48).0 - 15)
        // At 90° (tall vertical): right edge (88, 48) is darker than top edge (48, 8)
        #expect(pixelRGBA(r90Px, width: 96, x: 88, y: 48).0 < pixelRGBA(r90Px, width: 96, x: 48, y: 8).0 - 15)

        // 3. Center Offset shifts bright area left vs right
        var offLeft = PhotoEditRecipe()
        offLeft.vignette = -90; offLeft.vignetteSoftness = 35; offLeft.base.vignetteSize = 55
        offLeft.base.vignetteCenterX = 20; offLeft.base.vignetteCenterY = 50
        let lPx = renderPixels(try #require(await renderer.renderCGImage(from: sq, recipe: offLeft)))
        #expect(pixelRGBA(lPx, width: 96, x: 19, y: 48).0 > pixelRGBA(lPx, width: 96, x: 80, y: 48).0 + 20)

        // 4. Size: smaller size darkens closer to center
        var tight = PhotoEditRecipe()
        tight.vignette = -90; tight.vignetteSoftness = 25; tight.base.vignetteSize = 35
        var loose = tight; loose.base.vignetteSize = 135
        let tPx = renderPixels(try #require(await renderer.renderCGImage(from: sq, recipe: tight)))
        let loPx = renderPixels(try #require(await renderer.renderCGImage(from: sq, recipe: loose)))
        #expect(pixelRGBA(tPx, width: 96, x: 48, y: 20).0 < pixelRGBA(loPx, width: 96, x: 48, y: 20).0 - 20)

        // 5. Highlights Protection keeps bright corners brighter
        let bright = solidCI(0.95, 0.95, 0.95, width: 64, height: 64)
        var noProt = PhotoEditRecipe()
        noProt.vignette = -90; noProt.vignetteSoftness = 50; noProt.base.vignetteHighlights = 0
        var hiProt = noProt; hiProt.base.vignetteHighlights = 100
        let npCorner = pixelRGBA(renderPixels(try #require(await renderer.renderCGImage(from: bright, recipe: noProt))), width: 64, x: 0, y: 0).0
        let hpCorner = pixelRGBA(renderPixels(try #require(await renderer.renderCGImage(from: bright, recipe: hiProt))), width: 64, x: 0, y: 0).0
        #expect(hpCorner > npCorner + 35)
    }

    @Test("Legacy .duckedit JSON missing new vignette fields decodes cleanly with defaults")
    func legacyDuckEditDecodesWithoutNewVignetteFields() throws {
        let legacyJSON = """
        {
          "whiteBalanceEnabled": true,
          "temperature": 12,
          "vignetteEnabled": true,
          "vignetteExposure": -40,
          "vignetteBlackPoint": 20,
          "vignetteSoftness": 55
        }
        """
        let decoded = try JSONDecoder().decode(AdjustmentSet.self, from: Data(legacyJSON.utf8))
        #expect(decoded.temperature == 12)
        #expect(decoded.vignetteEnabled == true)
        #expect(decoded.vignetteExposure == -40)
        #expect(decoded.vignetteBlackPoint == 20)
        #expect(decoded.vignetteSoftness == 55)
        #expect(decoded.vignetteSize == 100)
        #expect(decoded.vignetteRoundness == 0)
        #expect(decoded.vignetteRotation == 0)
        #expect(decoded.vignetteCenterX == 50)
        #expect(decoded.vignetteCenterY == 50)
        #expect(decoded.vignetteHighlights == 0)
    }

    @Test("PhotoSet.activeViewerSource classifies RAW/JPEG/HEIF/PNG/TIFF accurately")
    func activeViewerSourceClassification() {
        let dir = URL(fileURLWithPath: "/tmp/sources")
        let jpg = dir.appendingPathComponent("DSCF01.JPG")
        let raf = dir.appendingPathComponent("DSCF01.RAF")
        let heic = dir.appendingPathComponent("DSCF02.HEIC")
        let png = dir.appendingPathComponent("DSCF03.PNG")
        let tiff = dir.appendingPathComponent("DSCF04.TIFF")

        let pair = PhotoSet(baseName: "DSCF01", mediaFiles: [jpg, raf], editPath: nil)
        #expect(pair.hasRAWAndJPEG)
        #expect(pair.activeViewerSource(isRenderingDevelopEdit: false, preferRAWPreview: false).kind == .jpeg)
        #expect(pair.activeViewerSource(isRenderingDevelopEdit: false, preferRAWPreview: true).kind == .raw)
        #expect(pair.activeViewerSource(isRenderingDevelopEdit: true, preferRAWPreview: false).kind == .raw)

        let rawOnly = PhotoSet(baseName: "DSCF01", mediaFiles: [raf], editPath: nil)
        #expect(!rawOnly.hasRAWAndJPEG)
        #expect(rawOnly.activeViewerSource(isRenderingDevelopEdit: false).kind == .raw)

        #expect(PhotoSet(baseName: "DSCF02", mediaFiles: [heic], editPath: nil).activeViewerSource(isRenderingDevelopEdit: false).kind == .heif)
        #expect(PhotoSet(baseName: "DSCF03", mediaFiles: [png], editPath: nil).activeViewerSource(isRenderingDevelopEdit: false).kind == .png)
        #expect(PhotoSet(baseName: "DSCF04", mediaFiles: [tiff], editPath: nil).activeViewerSource(isRenderingDevelopEdit: false).kind == .tiff)
    }

    @Test("Multi-format export writes valid JPEG, HEIC, HEIF, PNG, and 16-bit TIFF and routed transfers copy them")
    func multiFormatExportAndRoutedHEICHEIF() async throws {
        let dir = try makeTempDir("DuckSortMultiFormat")
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcURL = dir.appendingPathComponent("MASTER.png")
        try CIContext().writePNGRepresentation(
            of: solidCI(0.35, 0.55, 0.78, width: 64, height: 48),
            to: srcURL,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        var recipe = PhotoEditRecipe()
        recipe.exposure = 18
        recipe.contrast = 10

        for fmt in ExportImageFormat.allCases {
            let outURL = dir.appendingPathComponent("out.\(fmt.fileExtension)")
            let pixels = try await PhotoEditRenderer.shared.renderToFile(
                sourceURL: srcURL,
                recipe: recipe,
                destinationURL: outURL,
                format: fmt,
                quality: 0.90,
                tagNames: ["TestTag"]
            )
            #expect(pixels == 64 * 48)
            #expect(FileManager.default.fileExists(atPath: outURL.path))

            let imgSrc = try #require(CGImageSourceCreateWithURL(outURL as CFURL, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(imgSrc, 0, nil) as? [CFString: Any])
            #expect(props[kCGImagePropertyPixelWidth] as? Int == 64)
            #expect(props[kCGImagePropertyPixelHeight] as? Int == 48)
            if fmt == .tiff {
                #expect(props[kCGImagePropertyDepth] as? Int == 16)
            }
        }

        // RoutedTransferService with .heic and .heif preserves originals + exports edited files
        for fmt in [ExportImageFormat.heic, ExportImageFormat.heif] {
            let dst = try makeTempDir("DuckSortRouted-\(fmt.rawValue)")
            defer { try? FileManager.default.removeItem(at: dst) }
            let photo = PhotoSet(baseName: "MASTER", mediaFiles: [srcURL], editPath: nil)
            let plan = RoutedPlan(
                operation: .copyOriginals,
                baseDestination: dst,
                rule: [],
                photos: [RoutedPhoto(photoSet: photo, metadata: MetadataSnapshot(), tags: [])],
                exportEditedJPEGs: true,
                exportFormat: fmt,
                jpegQuality: 0.90,
                jpegSubfolderName: fmt.defaultSubfolderName
            )
            let summary = try await RoutedTransferService().execute(plan, categoryNameProvider: { _ in nil })
            #expect(summary.exportedJPEGCount == 1)
            let exportedURL = dst
                .appendingPathComponent(fmt.defaultSubfolderName)
                .appendingPathComponent("MASTER.\(fmt.fileExtension)")
            #expect(FileManager.default.fileExists(atPath: exportedURL.path))
        }
    }

    // MARK: - 7. Black-Anchored Shadows/Highlights & Fujifilm RAF Lens Correction

    @Test("Shadows +100% keeps pure black anchored (no milky haze), lifts dark shadows, and leaves midtones/highlights untouched")
    func shadowsBlackAnchoredAndIsolated() async throws {
        let renderer = PhotoEditRenderer.shared
        var recipe = PhotoEditRecipe()
        recipe.shadows = 100

        let black = solidCI(0.0, 0.0, 0.0)
        let blackAfter = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: black, recipe: recipe))))
        #expect(blackAfter <= 2.0)

        let shadow = solidCI(0.10, 0.10, 0.10)
        let shadowBase = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: shadow, recipe: .identity))))
        let shadowAfter = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: shadow, recipe: recipe))))
        #expect(shadowAfter >= shadowBase + 15.0)

        let mid = solidCI(0.65, 0.65, 0.65)
        let midBase = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: mid, recipe: .identity))))
        let midAfter = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: mid, recipe: recipe))))
        #expect(abs(midAfter - midBase) <= 3.0)

        let hi = solidCI(0.90, 0.90, 0.90)
        let hiBase = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: hi, recipe: .identity))))
        let hiAfter = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: hi, recipe: recipe))))
        #expect(abs(hiAfter - hiBase) <= 3.0)
    }

    @Test("Highlights -100% and +100% target bright highlights cleanly while leaving dark shadows untouched")
    func highlightsTargetingAndIsolation() async throws {
        let renderer = PhotoEditRenderer.shared

        let hi = solidCI(0.85, 0.85, 0.85)
        let hiBase = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: hi, recipe: .identity))))
        var hiDown = PhotoEditRecipe(); hiDown.highlights = -100
        var hiUp = PhotoEditRecipe(); hiUp.highlights = 100
        let hiDownLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: hi, recipe: hiDown))))
        let hiUpLuma = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: hi, recipe: hiUp))))
        #expect(hiDownLuma < hiBase - 20.0)
        #expect(hiUpLuma > hiBase + 5.0)

        let shadow = solidCI(0.15, 0.15, 0.15)
        let shBase = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: shadow, recipe: .identity))))
        let shDown = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: shadow, recipe: hiDown))))
        let shUp = avgLuma(renderPixels(try #require(await renderer.renderCGImage(from: shadow, recipe: hiUp))))
        #expect(abs(shDown - shBase) <= 2.0)
        #expect(abs(shUp - shBase) <= 2.0)
    }

    @Test("FujifilmLensProfileParser extracts 0xF00B/0xF00F/0xF010 tables and renderer lifts corner vignetting")
    func fujifilmLensProfileParserAndRenderer() async throws {
        let dir = try makeTempDir("DuckSortFujiRAF")
        defer { try? FileManager.default.removeItem(at: dir) }

        func appendLE16(_ data: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 2))
        }
        func appendLE32(_ data: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        func appendBE32(_ data: inout Data, _ v: UInt32) {
            var be = v.bigEndian
            data.append(Data(bytes: &be, count: 4))
        }
        func appendRational(_ data: inout Data, _ num: Int32, _ den: Int32 = 1000) {
            appendLE32(&data, UInt32(bitPattern: num))
            appendLE32(&data, UInt32(bitPattern: den))
        }

        // Build minimal valid TIFF block with IFD0 -> SubIFD (0xF000) -> 0xF00B, 0xF00F, 0xF010
        var tiff = Data([0x49, 0x49]) // Little-endian "II"
        appendLE16(&tiff, 42)
        appendLE32(&tiff, 8) // IFD0 offset

        // IFD0 at offset 8: 1 entry (0xF000 -> SubIFD at 26)
        appendLE16(&tiff, 1)
        appendLE16(&tiff, 0xF000); appendLE16(&tiff, 4); appendLE32(&tiff, 1); appendLE32(&tiff, 26)
        appendLE32(&tiff, 0) // next IFD

        // SubIFD at offset 26: 3 entries (38 bytes + 4 next IFD = ends at 68)
        let dataStart = 68
        let distOff = dataStart
        let caOff = distOff + 19 * 8
        let vigOff = caOff + 29 * 8

        appendLE16(&tiff, 3)
        appendLE16(&tiff, 0xF00B); appendLE16(&tiff, 10); appendLE32(&tiff, 19); appendLE32(&tiff, UInt32(distOff))
        appendLE16(&tiff, 0xF00F); appendLE16(&tiff, 10); appendLE32(&tiff, 29); appendLE32(&tiff, UInt32(caOff))
        appendLE16(&tiff, 0xF010); appendLE16(&tiff, 10); appendLE32(&tiff, 19); appendLE32(&tiff, UInt32(vigOff))
        appendLE32(&tiff, 0)

        let knots: [Int32] = [350, 500, 610, 707, 790, 866, 935, 1000, 1060]
        // 0xF00B distortion (up to +2.5%)
        appendRational(&tiff, 515000)
        for k in knots { appendRational(&tiff, k) }
        for d in [200, 400, 600, 900, 1200, 1500, 1800, 2200, 2500] as [Int32] { appendRational(&tiff, d) }

        // 0xF00F lateral CA
        appendRational(&tiff, 515000)
        for k in knots { appendRational(&tiff, k) }
        for r in [0, 0, 1, 1, 2, 2, 2, 3, 3] as [Int32] { appendRational(&tiff, r, 10000) }
        for b in [0, 0, -1, -1, -2, -2, -2, -3, -3] as [Int32] { appendRational(&tiff, b, 10000) }
        appendRational(&tiff, 515000)

        // 0xF010 vignetting (drops to 50% in corners -> 2.0x gain!)
        appendRational(&tiff, 515000)
        for k in knots { appendRational(&tiff, k) }
        for v in [95000, 90000, 84000, 77000, 70000, 64000, 58000, 50000, 50000] as [Int32] { appendRational(&tiff, v) }

        // Wrap in synthetic RAF header with rawTiffOffset = 160
        var raf = Data("FUJIFILMCCD-RAW ".utf8)
        raf.append(Data(repeating: 0, count: 100 - raf.count))
        appendBE32(&raf, 160)
        raf.append(Data(repeating: 0, count: 160 - raf.count))
        raf.append(tiff)

        let rafURL = dir.appendingPathComponent("SYNTH.RAF")
        try raf.write(to: rafURL)

        let profile = try #require(FujifilmLensProfileParser.parse(url: rafURL))
        #expect(profile.hasDistortion)
        #expect(profile.hasVignetting)
        #expect(profile.hasChromaticAberration)
        #expect(abs(profile.distortionPercent(at: 1.0) - 2.2) < 0.01)
        #expect(abs(profile.vignettingGain(at: 1.0) - 2.0) < 0.01)
        #expect(abs(profile.vignettingGain(at: 0.0) - 1.0) < 0.01)

        // Verify applyFujifilmLensProfile lifts corners strongly while keeping center untouched
        let renderer = PhotoEditRenderer.shared
        let baseImg = solidCI(0.45, 0.45, 0.45, width: 64, height: 64)
        let basePx = renderPixels(try #require(await renderer.renderCGImage(from: baseImg, recipe: .identity)))
        let correctedCI = await renderer.applyFujifilmLensProfile(
            profile,
            to: baseImg,
            applyDistortion: false,
            vignetteStrength: 1.0,
            applyCA: false
        )
        let corrCG = try #require(await renderer.renderCGImage(from: correctedCI, recipe: .identity))
        let corrPx = renderPixels(corrCG)

        let baseCenter = pixelRGBA(basePx, width: 64, x: 32, y: 32).0
        let corrCenter = pixelRGBA(corrPx, width: 64, x: 32, y: 32).0
        let baseCorner = pixelRGBA(basePx, width: 64, x: 0, y: 0).0
        let corrCorner = pixelRGBA(corrPx, width: 64, x: 0, y: 0).0
        #expect(abs(corrCenter - baseCenter) <= 2.0)
        #expect(corrCorner > baseCorner + 25.0)
    }

    @Test("Manual Lens Distortion renders without black corners and legacy .duckedit JSON keeps identity")
    func manualLensDistortionAndLegacyRecipeDecode() async throws {
        let renderer = PhotoEditRenderer.shared
        let gray = solidCI(0.5, 0.5, 0.5, width: 64, height: 64)

        for amount in [60.0, -60.0] {
            var r = PhotoEditRecipe()
            r.lensDistortion = amount
            #expect(!r.isIdentity)
            let cg = try #require(await renderer.renderCGImage(from: gray, recipe: r))
            let px = renderPixels(cg)
            let corner = pixelRGBA(px, width: 64, x: 0, y: 0).0
            #expect(corner > 100.0)
        }

        let legacyRecipeJSON = """
        {
          "schemaVersion": 2,
          "straightenAngle": 0,
          "rotationQuarterTurns": 0
        }
        """
        let decoded = try JSONDecoder().decode(PhotoEditRecipe.self, from: Data(legacyRecipeJSON.utf8))
        #expect(decoded.lensCorrectionEnabled == true)
        #expect(decoded.lensVignetteCorrection == 100)
        #expect(decoded.chromaticAberrationEnabled == true)
        #expect(decoded.lensDistortion == 0)
        #expect(decoded.isIdentity)
    }

    // MARK: - 8. Revert to Original & Reset Empty Mask Cleanup

    @Test("revertFocusedPhotoToOriginal deletes .duckedit immediately and clears badges, mask overlay, and RAW source")
    @MainActor
    func revertFocusedPhotoToOriginalCleansEverything() async throws {
        let dir = try makeTempDir("DuckSortRevert")
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpgURL = dir.appendingPathComponent("IMG_01.JPG")
        let rafURL = dir.appendingPathComponent("IMG_01.RAF")
        try Data([0xFF, 0xD8]).write(to: jpgURL)
        try Data([0x00, 0x01]).write(to: rafURL)

        let photo = PhotoSet(baseName: "IMG_01", mediaFiles: [jpgURL, rafURL], editPath: nil)
        let vm = PhotoLibraryViewModel()
        vm.photoSets = [photo]
        await Task.yield()
        vm.focusedPhotoIndex = 0
        vm.loadActiveEditRecipe(for: photo.id)

        // Apply edits + a brush mask and flush immediately to disk
        vm.addMaskLayer(kind: .brush)
        var r = vm.activeEditRecipe
        r.exposure = 35
        vm.updateActiveEditRecipe(r, for: photo.id)
        vm.flushActiveEditSave()

        let sidecarURL = try #require(EditSidecarStore.sidecarURL(for: photo))
        #expect(FileManager.default.fileExists(atPath: sidecarURL.path))
        #expect(vm.photoSets[0].hasDuckEdit)
        #expect(vm.photoSets[0].hasEdit)
        #expect(vm.selectedMaskLayerID != nil)
        #expect(vm.showMaskOverlay)

        // Revert to Original must remove sidecar immediately with zero debounce delay
        vm.revertFocusedPhotoToOriginal()
        #expect(!FileManager.default.fileExists(atPath: sidecarURL.path))
        #expect(vm.activeEditRecipe.isIdentity)
        #expect(!vm.photoSets[0].hasDuckEdit)
        #expect(!vm.photoSets[0].hasEdit)
        #expect(vm.selectedMaskLayerID == nil)
        #expect(!vm.showMaskOverlay)
        #expect(vm.activeMaskOverlayImage == nil)
        #expect(vm.activeViewerSourceKind == .jpeg)
    }

    @Test("resetFocusedPhotoEdits on an unadjusted Brush mask removes the empty mask and .duckedit badge")
    @MainActor
    func resetOnUnadjustedBrushMaskRemovesMaskAndSidecar() async throws {
        let dir = try makeTempDir("DuckSortResetMask")
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpgURL = dir.appendingPathComponent("IMG_02.JPG")
        try Data([0xFF, 0xD8]).write(to: jpgURL)

        let photo = PhotoSet(baseName: "IMG_02", mediaFiles: [jpgURL], editPath: nil)
        let vm = PhotoLibraryViewModel()
        vm.photoSets = [photo]
        await Task.yield()
        vm.focusedPhotoIndex = 0
        vm.loadActiveEditRecipe(for: photo.id)

        vm.addMaskLayer(kind: .brush)
        let layerID = try #require(vm.selectedMaskLayerID)
        vm.appendBrushStroke(
            BrushStroke(points: [NormalizedPoint(x: 0.3, y: 0.3)], radius: 0.06, softness: 0.5, isErase: false),
            to: layerID
        )
        vm.flushActiveEditSave()

        let sidecarURL = try #require(EditSidecarStore.sidecarURL(for: photo))
        #expect(FileManager.default.fileExists(atPath: sidecarURL.path))
        #expect(vm.photoSets[0].hasDuckEdit)

        // Pressing Reset Layer on a mask with 0% slider changes removes the empty mask & sidecar cleanly
        vm.resetFocusedPhotoEdits()
        #expect(vm.activeEditRecipe.isIdentity)
        #expect(vm.activeEditRecipe.masks.isEmpty)
        #expect(vm.selectedMaskLayerID == nil)
        #expect(!vm.showMaskOverlay)
        #expect(!vm.photoSets[0].hasDuckEdit)
        #expect(!FileManager.default.fileExists(atPath: sidecarURL.path))
    }

    @Test("skipCropRect keeps full frame in Crop mode and crops when false")
    func skipCropRectBehavior() async throws {
        let dir = try makeTempDir("DuckSortSkipCrop")
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("test.png")
        let ci = splitLRCI(
            left: CIColor(red: 0.2, green: 0.4, blue: 0.6),
            right: CIColor(red: 0.8, green: 0.5, blue: 0.3),
            width: 120,
            height: 80
        )
        let ctx = CIContext()
        let cgSrc = try #require(ctx.createCGImage(ci, from: ci.extent))
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgSrc, nil)
        #expect(CGImageDestinationFinalize(dest))

        var recipe = PhotoEditRecipe()
        recipe.cropRect = NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)

        let uncropped = try #require(await PhotoEditRenderer.shared.renderPreview(
            sourceURL: url,
            recipe: recipe,
            maxDimension: 400,
            skipCropRect: true
        ))
        let cropped = try #require(await PhotoEditRenderer.shared.renderPreview(
            sourceURL: url,
            recipe: recipe,
            maxDimension: 400,
            skipCropRect: false
        ))

        #expect(uncropped.width == 120)
        #expect(uncropped.height == 80)
        #expect(cropped.width == 60)
        #expect(cropped.height == 40)
    }

    @Test("Every single AdjustmentSet slider and control produces measurable pixel change")
    func everySingleAdjustmentSliderProducesMeasurableChange() async throws {
        let renderer = PhotoEditRenderer.shared
        // Rich textured RGB gradient + dark/mid/light checkerboard so Clarity, Texture, Sharpen, Grain,
        // Shadows, Highlights, Selective Color, Curves, Levels, etc. all have strong signal.
        let width = 64
        let height = 64
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let fx = Double(x) / Double(width - 1)
                let fy = Double(y) / Double(height - 1)
                let checker = ((x / 4 + y / 4) % 2 == 0) ? 18.0 : -18.0
                let baseR: Double
                let baseG: Double
                let baseB: Double
                if y < height / 3 {
                    // Saturated red/orange/yellow/blue swatches
                    let band = x / 16
                    switch band {
                    case 0: (baseR, baseG, baseB) = (220, 45, 40)
                    case 1: (baseR, baseG, baseB) = (45, 200, 75)
                    case 2: (baseR, baseG, baseB) = (45, 110, 225)
                    default: (baseR, baseG, baseB) = (225, 185, 50)
                    }
                } else {
                    let l = 25.0 + fx * 200.0 + checker * (0.4 + 0.6 * fy)
                    baseR = l * (0.9 + 0.1 * fy)
                    baseG = l
                    baseB = l * (1.1 - 0.1 * fy)
                }
                bytes[idx] = UInt8(max(0, min(255, baseR)))
                bytes[idx + 1] = UInt8(max(0, min(255, baseG)))
                bytes[idx + 2] = UInt8(max(0, min(255, baseB)))
                bytes[idx + 3] = 255
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let cgFixture = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let source = CIImage(cgImage: cgFixture)

        let baseline = renderPixels(try #require(await renderer.renderCGImage(from: source, recipe: .identity)))

        func meanAbsDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
            guard a.count == b.count, !a.isEmpty else { return 0 }
            var sum = 0.0
            var count = 0
            for i in stride(from: 0, to: a.count, by: 4) {
                sum += abs(Double(a[i]) - Double(b[i]))
                sum += abs(Double(a[i + 1]) - Double(b[i + 1]))
                sum += abs(Double(a[i + 2]) - Double(b[i + 2]))
                count += 3
            }
            return sum / Double(max(count, 1))
        }

        let cases: [(String, (inout AdjustmentSet) -> Void)] = [
            ("WB Temperature", { $0.whiteBalanceEnabled = true; $0.temperature = 65 }),
            ("WB Tint", { $0.whiteBalanceEnabled = true; $0.tint = 65 }),
            ("Exposure", { $0.exposure = 80 }),
            ("Highlights", { $0.highlights = -80 }),
            ("Shadows", { $0.shadows = 80 }),
            ("Brightness", { $0.brightness = 50 }),
            ("Contrast", { $0.contrast = 60 }),
            ("Black Point", { $0.blackPoint = 50 }),
            ("Whites", { $0.whites = 60 }),
            ("Texture", { $0.texture = 90 }),
            ("Clarity", { $0.clarity = 90 }),
            ("Selective Clarity Shadows", { $0.selectiveClarityEnabled = true; $0.clarityShadows = 90 }),
            ("Selective Clarity Midtones", { $0.selectiveClarityEnabled = true; $0.clarityMidtones = 90 }),
            ("Selective Clarity Highlights", { $0.selectiveClarityEnabled = true; $0.clarityHighlights = 90 }),
            ("Hue", { $0.hue = 45 }),
            ("Saturation", { $0.saturation = 70 }),
            ("Vibrance", { $0.vibrance = 80 }),
            ("Selective Color Red", { $0.selectiveColorEnabled = true; $0.selectiveColor.red.hue = 70 }),
            ("Selective Color Blue", { $0.selectiveColorEnabled = true; $0.selectiveColor.blue.luminance = -70 }),
            ("Color Balance Master", { $0.colorBalanceEnabled = true; $0.colorBalance.master = ColorWheelValue(hue: 25, saturation: 70, luminance: 0) }),
            ("Color Balance Shadows", { $0.colorBalanceEnabled = true; $0.colorBalance.shadows = ColorWheelValue(hue: 210, saturation: 70, luminance: 0) }),
            ("Color Balance Midtones", { $0.colorBalanceEnabled = true; $0.colorBalance.midtones = ColorWheelValue(hue: 120, saturation: 70, luminance: 0) }),
            ("Color Balance Highlights", { $0.colorBalanceEnabled = true; $0.colorBalance.highlights = ColorWheelValue(hue: 45, saturation: 70, luminance: 0) }),
            ("Levels RGB", { $0.levelsEnabled = true; $0.levels.rgb.mid = 0.3 }),
            ("Levels Red", { $0.levelsEnabled = true; $0.levels.red.white = 0.7 }),
            ("Levels Green", { $0.levelsEnabled = true; $0.levels.green.black = 0.25 }),
            ("Levels Blue", { $0.levelsEnabled = true; $0.levels.blue.mid = 0.7 }),
            ("Curves Master", { $0.curvesEnabled = true; $0.curves.master = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.78), CurvePoint(x: 1, y: 1)] }),
            ("Curves Red", { $0.curvesEnabled = true; $0.curves.red = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.8), CurvePoint(x: 1, y: 1)] }),
            ("Curves Green", { $0.curvesEnabled = true; $0.curves.green = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.2), CurvePoint(x: 1, y: 1)] }),
            ("Curves Blue", { $0.curvesEnabled = true; $0.curves.blue = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.82), CurvePoint(x: 1, y: 1)] }),
            ("Replace Color", { $0.replaceColor = ReplaceColorSettings(isEnabled: true, fromHue: 0.0, toHue: 0.45, range: 60, intensity: 100) }),
            ("Fade Blacks", { $0.fadeEnabled = true; $0.fadeBlacks = 70 }),
            ("Fade Whites", { $0.fadeEnabled = true; $0.fadeWhites = 70 }),
            ("Black & White", { $0.blackAndWhite.isEnabled = true; $0.blackAndWhite.intensity = 100 }),
            ("Color Monochrome", { $0.monochromeEnabled = true; $0.monochromeIntensity = 80 }),
            ("Channel Mixer", { $0.channelMixerEnabled = true; $0.channelMixer.redOutR = 20; $0.channelMixer.redOutB = 80 }),
            ("Invert Colors", { $0.invertColors = true }),
            ("Vignette Dark", { $0.vignetteEnabled = true; $0.vignetteExposure = -80 }),
            ("Vignette Inverted", { $0.vignetteEnabled = true; $0.vignetteExposure = 80 }),
            ("Sharpen", { $0.sharpenEnabled = true; $0.sharpenIntensity = 90; $0.sharpenRadius = 2.0 }),
            ("Grain", { $0.grainEnabled = true; $0.grainIntensity = 80; $0.grainSize = 120 }),
        ]

        for (label, mutate) in cases {
            var r = PhotoEditRecipe()
            mutate(&r.base)
            let cg = try #require(await renderer.renderCGImage(from: source, recipe: r), "\(label) returned nil")
            let px = renderPixels(cg)
            let diff = meanAbsDiff(baseline, px)
            #expect(diff > 0.25, "\(label) had negligible pixel diff: \(diff)")
        }
    }

    @Test("Editing mask adjustments auto-hides the red mask overlay; painting re-enables it")
    @MainActor
    func maskOverlayAutoHidesWhenAdjustingAndShowsWhenBrushing() async throws {
        let dir = try makeTempDir("DuckSortMaskAutoHide")
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpgURL = dir.appendingPathComponent("IMG_03.JPG")
        try Data([0xFF, 0xD8]).write(to: jpgURL)

        let photo = PhotoSet(baseName: "IMG_03", mediaFiles: [jpgURL], editPath: nil)
        let vm = PhotoLibraryViewModel()
        vm.photoSets = [photo]
        await Task.yield()
        vm.focusedPhotoIndex = 0
        vm.loadActiveEditRecipe(for: photo.id)

        // Adding a new unadjusted brush mask shows the red overlay.
        vm.addMaskLayer(kind: .brush)
        let layerID = try #require(vm.selectedMaskLayerID)
        #expect(vm.showMaskOverlay)

        // As soon as adjustments are edited, the red overlay hides automatically.
        var adj = vm.selectedMaskLayer?.adjustments ?? AdjustmentSet()
        adj.exposure = 40
        vm.updateActiveAdjustments(adj, for: photo.id)
        #expect(!vm.showMaskOverlay)
        #expect(vm.activeMaskOverlayImage == nil)

        // Re-selecting an already-adjusted mask keeps the overlay hidden.
        vm.selectMaskLayer(nil)
        vm.selectMaskLayer(layerID)
        #expect(!vm.showMaskOverlay)

        // Resuming brush painting shows the red overlay again.
        vm.appendBrushStroke(
            BrushStroke(points: [NormalizedPoint(x: 0.4, y: 0.4)], radius: 0.05, softness: 0.5, isErase: false),
            to: layerID
        )
        #expect(vm.showMaskOverlay)
    }

    @Test("Return, Enter, and Esc finish Crop mode instead of closing viewer to Grid")
    @MainActor
    func returnEnterAndEscFinishCropMode() async throws {
        let dir = try makeTempDir("DuckSortCropEnter")
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpgURL = dir.appendingPathComponent("IMG_04.JPG")
        try Data([0xFF, 0xD8]).write(to: jpgURL)

        let photo = PhotoSet(baseName: "IMG_04", mediaFiles: [jpgURL], editPath: nil)
        let vm = PhotoLibraryViewModel()
        vm.photoSets = [photo]
        await Task.yield()
        vm.focusedPhotoIndex = 0
        vm.isLargeImageViewerOpen = true
        vm.isInspectorOpen = true
        vm.viewerInspectorTab = .adjust
        vm.developToolMode = .crop

        let shortcuts = PhotoKeyboardShortcuts(viewModel: vm, autoAdvance: false)

        func makeKeyEvent(_ keyCode: UInt16) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: keyCode
            ))
        }

        // Return (36) exits Crop mode to Adjust without closing viewer.
        #expect(shortcuts.handle(try makeKeyEvent(36), firstResponder: nil))
        #expect(vm.developToolMode == .adjust)
        #expect(vm.isLargeImageViewerOpen)

        // Numpad Enter (76) exits Crop mode to Adjust without closing viewer.
        vm.developToolMode = .crop
        #expect(shortcuts.handle(try makeKeyEvent(76), firstResponder: nil))
        #expect(vm.developToolMode == .adjust)
        #expect(vm.isLargeImageViewerOpen)

        // Esc (53) exits Crop mode to Adjust without closing viewer.
        vm.developToolMode = .crop
        #expect(shortcuts.handle(try makeKeyEvent(53), firstResponder: nil))
        #expect(vm.developToolMode == .adjust)
        #expect(vm.isLargeImageViewerOpen)

        // Pressing Return (36) again while in Adjust closes the viewer back to Grid.
        #expect(shortcuts.handle(try makeKeyEvent(36), firstResponder: nil))
        #expect(!vm.isLargeImageViewerOpen)
    }

    @Test("CubeLUTParser parses 3D .cube LUTs and PhotoEditRenderer blends by lutIntensity")
    func cubeLUTParserAndRenderer() async throws {
        let dir = try makeTempDir("DuckSortCubeLUT")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 2x2x2 cube that swaps Red and Blue channels (R fastest, then G, then B)
        let cubeText = """
        # Swap Red and Blue 3D LUT
        TITLE "SwapRB"
        DOMAIN_MIN 0.0 0.0 0.0
        DOMAIN_MAX 1.0 1.0 1.0
        LUT_3D_SIZE 2
        0.0 0.0 0.0
        0.0 0.0 1.0
        0.0 1.0 0.0
        0.0 1.0 1.0
        1.0 0.0 0.0
        1.0 0.0 1.0
        1.0 1.0 0.0
        1.0 1.0 1.0
        """
        let lutURL = dir.appendingPathComponent("swap_rb.cube")
        try cubeText.write(to: lutURL, atomically: true, encoding: .utf8)

        let parsed = try #require(CubeLUTParser.parse(url: lutURL))
        #expect(parsed.title == "SwapRB")
        #expect(parsed.dimension == 2)
        #expect(parsed.rgbaData.count == 2 * 2 * 2 * 4 * MemoryLayout<Float>.size)

        let redImg = solidCI(0.9, 0.1, 0.1, width: 32, height: 32)
        var r100 = PhotoEditRecipe()
        r100.base.lutEnabled = true
        r100.base.lutPath = lutURL.path
        r100.base.lutIntensity = 100
        let px100 = renderPixels(try #require(await PhotoEditRenderer.shared.renderCGImage(from: redImg, recipe: r100)))
        #expect(avgChannel(px100, offset: 2) > avgChannel(px100, offset: 0) + 120)

        var r50 = r100
        r50.base.lutIntensity = 50
        let px50 = renderPixels(try #require(await PhotoEditRenderer.shared.renderCGImage(from: redImg, recipe: r50)))
        #expect(avgChannel(px50, offset: 0) > avgChannel(px100, offset: 0) + 40)
        #expect(avgChannel(px50, offset: 2) < avgChannel(px100, offset: 2) - 40)
    }

    @Test("UserDevelopPresetStore persists, reloads, and deletes custom presets")
    @MainActor
    func userDevelopPresetStoreRoundTrip() throws {
        let dir = try makeTempDir("DuckSortUserPresets")
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("develop-presets.json")

        let store = UserDevelopPresetStore(storeURL: storeURL)
        var adj = AdjustmentSet()
        adj.exposure = 35
        adj.contrast = 20
        adj.vibrance = 15
        store.savePreset(name: "Warm Sports", adjustments: adj)
        #expect(store.presets.count == 1)

        let reloaded = UserDevelopPresetStore(storeURL: storeURL)
        #expect(reloaded.presets.count == 1)
        #expect(reloaded.presets[0].name == "Warm Sports")
        #expect(reloaded.presets[0].adjustments.exposure == 35)

        let id = reloaded.presets[0].id
        reloaded.deletePreset(id: id)
        let afterDelete = UserDevelopPresetStore(storeURL: storeURL)
        #expect(afterDelete.presets.isEmpty)
    }

    @Test("Develop Undo/Redo restores recipe changes in Adjust mode")
    @MainActor
    func developUndoRedoCoalescingAndRestore() async throws {
        let dir = try makeTempDir("DuckSortDevUndo")
        defer { try? FileManager.default.removeItem(at: dir) }
        let jpgURL = dir.appendingPathComponent("IMG_U1.JPG")
        try Data([0xFF, 0xD8]).write(to: jpgURL)

        let photo = PhotoSet(baseName: "IMG_U1", mediaFiles: [jpgURL], editPath: nil)
        let vm = PhotoLibraryViewModel()
        vm.photoSets = [photo]
        await Task.yield()
        vm.focusedPhotoIndex = 0
        vm.isLargeImageViewerOpen = true
        vm.isInspectorOpen = true
        vm.viewerInspectorTab = .adjust
        vm.loadActiveEditRecipe(for: photo.id)

        var r = vm.activeEditRecipe
        r.exposure = 50
        vm.updateActiveEditRecipe(r, for: photo.id)
        #expect(vm.activeEditRecipe.exposure == 50)
        #expect(vm.canUndo)

        vm.undo()
        #expect(vm.activeEditRecipe.exposure == 0)
        #expect(vm.canRedo)

        vm.redo()
        #expect(vm.activeEditRecipe.exposure == 50)
    }

    @Test("Smart Deband, Denoise, Super Resolution (2x), Clipping Warnings, Repair, and Clone work")
    func smartDebandDenoiseSuperResClippingAndRetouch() async throws {
        let renderer = PhotoEditRenderer.shared

        // High-frequency checkerboard for Denoise & Smart Deband
        let w = 64, h = 64
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let idx = (y * w + x) * 4
                let n = ((x + y) % 2 == 0) ? 14 : -14
                bytes[idx] = UInt8(128 + n)
                bytes[idx + 1] = UInt8(128 - n)
                bytes[idx + 2] = UInt8(128 + n)
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let cgNoise = try #require(CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let noisyCI = CIImage(cgImage: cgNoise)
        let basePx = renderPixels(try #require(await renderer.renderCGImage(from: noisyCI, recipe: .identity)))

        var db = PhotoEditRecipe()
        db.smartDeband = true
        let dbPx = renderPixels(try #require(await renderer.renderCGImage(from: noisyCI, recipe: db)))
        #expect(dbPx != basePx)

        var dn = PhotoEditRecipe()
        dn.base.denoiseEnabled = true
        dn.base.denoiseLuminance = 85
        dn.base.denoiseColor = 85
        let dnPx = renderPixels(try #require(await renderer.renderCGImage(from: noisyCI, recipe: dn)))
        #expect(dnPx != basePx)

        // Super Resolution 2x
        var sr = PhotoEditRecipe()
        sr.superResolutionEnabled = true
        let srCG = try #require(await renderer.renderCGImage(from: solidCI(0.5, 0.5, 0.5, width: 40, height: 30), recipe: sr))
        #expect(srCG.width == 80)
        #expect(srCG.height == 60)

        // Clipping warnings (pure white -> red, pure black -> blue)
        let bwSplit = splitLRCI(
            left: CIColor(red: 0, green: 0, blue: 0),
            right: CIColor(red: 1, green: 1, blue: 1),
            width: 64,
            height: 32
        )
        let clipCG = try #require(await renderer.renderCGImage(from: bwSplit, recipe: .identity, showClippingOverlay: true))
        let clipPx = renderPixels(clipCG)
        let leftPx = pixelRGBA(clipPx, width: clipCG.width, x: 10, y: 16)
        let rightPx = pixelRGBA(clipPx, width: clipCG.width, x: 54, y: 16)
        #expect(leftPx.2 > leftPx.0 + 100)  // blue shadow clipping
        #expect(rightPx.0 > rightPx.2 + 100) // red highlight clipping

        // Repair stroke smooths dark spot on bright canvas
        let spotCI = splitLRCI(
            left: CIColor(red: 0.9, green: 0.9, blue: 0.9),
            right: CIColor(red: 0.1, green: 0.1, blue: 0.1),
            width: 64,
            height: 32
        )
        var rep = PhotoEditRecipe()
        rep.repairStrokes = [RepairStroke(points: [NormalizedPoint(x: 0.5, y: 0.5)], radius: 0.18, softness: 0.5)]
        let repCG = try #require(await renderer.renderCGImage(from: spotCI, recipe: rep))
        let rawSpotCG = try #require(await renderer.renderCGImage(from: spotCI, recipe: .identity))
        #expect(renderPixels(repCG) != renderPixels(rawSpotCG))

        // Clone stroke copies red left side onto blue right side
        let rbSplit = splitLRCI(
            left: CIColor(red: 0.95, green: 0.1, blue: 0.1),
            right: CIColor(red: 0.1, green: 0.1, blue: 0.95),
            width: 64,
            height: 32
        )
        var cl = PhotoEditRecipe()
        cl.cloneStrokes = [CloneStroke(
            points: [NormalizedPoint(x: 0.78, y: 0.5)],
            sourceOffset: NormalizedPoint(x: -0.55, y: 0),
            radius: 0.18,
            softness: 0.3,
            opacity: 1.0
        )]
        let clCG = try #require(await renderer.renderCGImage(from: rbSplit, recipe: cl))
        let clPx = pixelRGBA(renderPixels(clCG), width: clCG.width, x: 50, y: 16)
        #expect(clPx.0 > clPx.2 + 100)
    }

    @Test("Composite sub-masks algebra and full v3 recipe JSON round-trip")
    func compositeSubMasksAndSpecificPersonAndObjectSerialization() async throws {
        let gray = solidCI(0.5, 0.5, 0.5, width: 80, height: 40)
        var layer = SelectiveMaskLayer.makeDefault(kind: .linearGradient)
        layer.startPoint = NormalizedPoint(x: 0.0, y: 0.5)
        layer.endPoint = NormalizedPoint(x: 1.0, y: 0.5)
        layer.adjustments.exposure = 100
        layer.subMasks = [
            CompositeSubMask(
                operation: .subtract,
                kind: .radialGradient,
                center: NormalizedPoint(x: 0.2, y: 0.5),
                radiusX: 0.22,
                radiusY: 0.45
            )
        ]

        var recipe = PhotoEditRecipe()
        recipe.masks = [layer]
        recipe.base.denoiseEnabled = true
        recipe.base.denoiseLuminance = 35
        recipe.base.denoiseColor = 40
        recipe.superResolutionEnabled = true
        recipe.repairStrokes = [RepairStroke(points: [NormalizedPoint(x: 0.3, y: 0.4)], radius: 0.05, softness: 0.6)]
        recipe.cloneStrokes = [CloneStroke(points: [NormalizedPoint(x: 0.6, y: 0.5)], sourceOffset: NormalizedPoint(x: -0.2, y: 0.1), radius: 0.05, softness: 0.5, opacity: 0.9)]

        let cg = try #require(await PhotoEditRenderer.shared.renderCGImage(from: gray, recipe: recipe))
        #expect(cg.width == 160) // 2x super resolution

        let data = try JSONEncoder().encode(recipe)
        let decoded = try JSONDecoder().decode(PhotoEditRecipe.self, from: data)
        #expect(decoded.masks.count == 1)
        #expect(decoded.masks[0].subMasks.count == 1)
        #expect(decoded.masks[0].subMasks[0].operation == .subtract)
        #expect(decoded.base.denoiseEnabled)
        #expect(decoded.base.denoiseLuminance == 35)
        #expect(decoded.repairStrokes.count == 1)
        #expect(decoded.cloneStrokes.count == 1)
        #expect(decoded.superResolutionEnabled)

        // Sub-mask subtract actually reduces brightness at the subtracted region
        var noSub = recipe
        noSub.superResolutionEnabled = false
        noSub.masks[0].subMasks = []
        var withSub = noSub
        withSub.masks[0].subMasks = layer.subMasks
        let noSubPx = renderPixels(try #require(await PhotoEditRenderer.shared.renderCGImage(from: gray, recipe: noSub)))
        let withSubPx = renderPixels(try #require(await PhotoEditRenderer.shared.renderCGImage(from: gray, recipe: withSub)))
        let lumaNoSub = pixelRGBA(noSubPx, width: 80, x: 16, y: 20).0
        let lumaWithSub = pixelRGBA(withSubPx, width: 80, x: 16, y: 20).0
        #expect(lumaNoSub > lumaWithSub + 20)
    }

    @Test("White Balance presets and Selective Color hue classification")
    func whiteBalancePresetsAndSelectiveColorEyedropper() {
        #expect(WhiteBalancePreset.asShot.temperatureAndTint == (0, 0))
        #expect(WhiteBalancePreset.tungsten.temperatureAndTint.temperature < -20)
        #expect(WhiteBalancePreset.shade.temperatureAndTint.temperature > 20)
        #expect(PhotoEditRenderer.classifySelectiveColorBand(r: 1, g: 0, b: 0) == .red)
        #expect(PhotoEditRenderer.classifySelectiveColorBand(r: 0, g: 1, b: 0) == .green)
        #expect(PhotoEditRenderer.classifySelectiveColorBand(r: 0, g: 0, b: 1) == .blue)
        #expect(PhotoEditRenderer.classifySelectiveColorBand(r: 1, g: 1, b: 0) == .yellow)
        #expect(PhotoEditRenderer.classifySelectiveColorBand(r: 0, g: 1, b: 1) == .cyan)
        #expect(PhotoEditRenderer.classifySelectiveColorBand(r: 1, g: 0, b: 1) == .magenta)
    }

    @Test("Batch Auto Enhance writes .duckedit sidecars for all selected photos")
    @MainActor
    func batchAutoEnhanceSelectedPhotos() async throws {
        let dir = try makeTempDir("DuckSortBatchML")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ctx = CIContext()
        func writePNG(_ name: String, color: CIColor) throws -> URL {
            let url = dir.appendingPathComponent(name)
            let ci = solidCI(color.red, color.green, color.blue, width: 48, height: 32)
            let cg = try #require(ctx.createCGImage(ci, from: ci.extent))
            let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, cg, nil)
            #expect(CGImageDestinationFinalize(dest))
            return url
        }

        let u1 = try writePNG("A.png", color: CIColor(red: 0.15, green: 0.15, blue: 0.15))
        let u2 = try writePNG("B.png", color: CIColor(red: 0.90, green: 0.90, blue: 0.90))
        let p1 = PhotoSet(baseName: "A", mediaFiles: [u1], editPath: nil)
        let p2 = PhotoSet(baseName: "B", mediaFiles: [u2], editPath: nil)

        let vm = PhotoLibraryViewModel()
        vm.photoSets = [p1, p2]
        await Task.yield()
        vm.replaceSelection(with: [p1.id, p2.id])
        vm.autoEnhanceSelectedPhotos()

        for _ in 0..<50 {
            if !vm.isAutoEnhancing { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(!vm.isAutoEnhancing)
        #expect(EditSidecarStore.exists(for: vm.photoSets[0]))
        #expect(EditSidecarStore.exists(for: vm.photoSets[1]))
    }

    @Test("DevelopModelStore reports built-in fallback and discovers installed .mlmodelc packages")
    func developModelStoreDiscoveryAndHash() throws {
        let dir = try makeTempDir("DuckSortModelStore")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DevelopModelStore(rootDirectory: dir)
        #expect(store.status(for: .birefnetSubject) == .builtInFallback)
        #expect(store.installedModels.isEmpty)

        let modelDir = dir.appendingPathComponent(DevelopModelKind.birefnetSubject.packageFileName, isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        #expect(store.installedModels == [.birefnetSubject])
        if case .installed(let foundURL) = store.status(for: .birefnetSubject) {
            #expect(foundURL.lastPathComponent == "birefnet-subject.mlmodelc")
        } else {
            Issue.record("Expected .installed status for birefnet-subject.mlmodelc")
        }

        let probe = dir.appendingPathComponent("probe.bin")
        try Data("ducksort".utf8).write(to: probe)
        let hex = try DevelopModelStore.sha256Hex(of: probe)
        #expect(hex.count == 64)
    }
}
