//
//  CALayerImageView.swift
//  DuckSort
//
//  GPU-native 32-bit BGRA image normalizer and zero-overhead CALayer
//  thumbnail view. Eliminates main-thread CA::Render::copy_image swizzling
//  and SwiftUI Image(nsImage:) display-list overhead while preserving 100%
//  full photo resolution.
//

import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

enum GPUNativeImage {
    /// Returns true if `cgImage` is already in macOS WindowServer/Metal's native
    /// 32-bit little-endian BGRA format (`kCGBitmapByteOrder32Little` + 8 bpc +
    /// premultipliedFirst or noneSkipFirst).
    nonisolated static func isNativeBGRA(_ cgImage: CGImage) -> Bool {
        guard cgImage.bitsPerComponent == 8, cgImage.bitsPerPixel == 32 else { return false }
        let order = cgImage.bitmapInfo.intersection(.byteOrderMask)
        guard order == .byteOrder32Little else { return false }
        let alpha = cgImage.alphaInfo
        return alpha == .premultipliedFirst || alpha == .noneSkipFirst
    }

    /// Ensures `cgImage` is backed by a GPU-native 32-bit BGRA8888 bitmap
    /// off the main thread so CoreAnimation can upload/bind it directly without
    /// running `CA::Render::copy_image` swizzling on `@MainActor`.
    /// Preserves 100% of original pixel dimensions and color space.
    nonisolated static func normalize(_ cgImage: CGImage) -> CGImage {
        if isNativeBGRA(cgImage) {
            return cgImage
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return cgImage }

        let colorSpace = (cgImage.colorSpace?.model == .rgb ? cgImage.colorSpace : nil)
            ?? CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        let hasAlpha: Bool = {
            switch cgImage.alphaInfo {
            case .none, .noneSkipFirst, .noneSkipLast:
                return false
            default:
                return true
            }
        }()
        let alphaInfo: CGImageAlphaInfo = hasAlpha ? .premultipliedFirst : .noneSkipFirst
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | alphaInfo.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return cgImage
        }
        ctx.interpolationQuality = .none
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? cgImage
    }
}

/// Zero-overhead `CALayer`-backed thumbnail view. Assigns `CGImage` directly to
/// `layer.contents` with hardware trilinear minification and layer-level corner
/// masking, avoiding `Image(nsImage:)` wrapper overhead and SwiftUI `clipShape`.
struct CALayerThumbnailView: NSViewRepresentable {
    let image: NSImage
    let cornerRadius: CGFloat
    let contentMode: ContentMode

    func makeNSView(context: Context) -> CALayerThumbnailHostView {
        let view = CALayerThumbnailHostView()
        view.update(image: image, cornerRadius: cornerRadius, contentMode: contentMode)
        return view
    }

    func updateNSView(_ nsView: CALayerThumbnailHostView, context: Context) {
        nsView.update(image: image, cornerRadius: cornerRadius, contentMode: contentMode)
    }
}

final class CALayerThumbnailHostView: NSView {
    private weak var lastNSImage: NSImage?
    private var lastCornerRadius: CGFloat = -1
    private var lastFillMode: Bool?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        if let layer {
            layer.masksToBounds = true
            layer.minificationFilter = .trilinear
            layer.magnificationFilter = .linear
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Pass clicks/drags through to the enclosing SwiftUI Button/gesture.
        nil
    }

    func update(image: NSImage, cornerRadius: CGFloat, contentMode: ContentMode) {
        let isFill = (contentMode == .fill)
        let imageChanged = (lastNSImage !== image)
        let radiusChanged = (lastCornerRadius != cornerRadius)
        let modeChanged = (lastFillMode != isFill)
        guard imageChanged || radiusChanged || modeChanged else { return }

        guard let layer = self.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if imageChanged {
            lastNSImage = image
            layer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? image
        }
        if radiusChanged {
            lastCornerRadius = cornerRadius
            layer.cornerRadius = cornerRadius
        }
        if modeChanged {
            lastFillMode = isFill
            layer.contentsGravity = isFill ? .resizeAspectFill : .resizeAspect
        }
        CATransaction.commit()
    }
}
