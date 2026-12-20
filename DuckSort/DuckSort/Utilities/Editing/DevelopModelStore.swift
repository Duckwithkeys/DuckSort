//
//  DevelopModelStore.swift
//  DuckSort
//
//  Optional on-demand CoreML model store mirroring PeopleModelStore for the
//  `develop-models-v1` pack (BiRefNet, SkySeg, SAM 2, NAFNet, LaMa, Real-ESRGAN).
//  All Develop tools work out-of-the-box with built-in Vision + GPU shaders and
//  automatically upgrade whenever a compiled `.mlmodelc` package is installed.
//

import CryptoKit
import Foundation

enum DevelopModelKind: String, CaseIterable, Identifiable, Sendable {
    case birefnetSubject    = "birefnet-subject"
    case skySeg             = "sky-seg"
    case sam2Object         = "sam2-object"
    case nafnetDenoise      = "nafnet-denoise"
    case lamaRepair         = "lama-repair"
    case realESRGANSuperRes = "realesrgan-2x"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .birefnetSubject:    return "BiRefNet Subject"
        case .skySeg:             return "SkySeg Sky"
        case .sam2Object:         return "SAM 2 Object"
        case .nafnetDenoise:      return "NAFNet Denoise"
        case .lamaRepair:         return "LaMa Repair"
        case .realESRGANSuperRes: return "Real-ESRGAN 2×"
        }
    }

    var packageFileName: String { "\(rawValue).mlmodelc" }
}

enum DevelopModelStatus: Equatable, Sendable {
    case builtInFallback
    case installed(URL)

    var label: String {
        switch self {
        case .builtInFallback: return "Built-in Vision/GPU"
        case .installed:       return "CoreML Installed"
        }
    }
}

final class DevelopModelStore: @unchecked Sendable {
    static let shared = DevelopModelStore()

    let rootDirectory: URL

    init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = support
                .appendingPathComponent("DuckSort", isDirectory: true)
                .appendingPathComponent("DevelopModels", isDirectory: true)
        }
    }

    func modelURL(for kind: DevelopModelKind) -> URL? {
        let candidate = rootDirectory.appendingPathComponent(kind.packageFileName, isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return candidate
    }

    func status(for kind: DevelopModelKind) -> DevelopModelStatus {
        if let url = modelURL(for: kind) {
            return .installed(url)
        }
        return .builtInFallback
    }

    var installedModels: [DevelopModelKind] {
        DevelopModelKind.allCases.filter { modelURL(for: $0) != nil }
    }

    func ensureRootDirectoryExists() {
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
    }

    static func sha256Hex(of fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
