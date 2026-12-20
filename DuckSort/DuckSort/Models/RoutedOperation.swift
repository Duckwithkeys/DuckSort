//
//  RoutedOperation.swift
//  PhotomatorSort
//
//  Defines the two routed operations (copy, move) and the
//  common plan / result types they share. Both use the same
//  ExportPathRule to build per-photo destination folders.
//

import Foundation

enum RoutedOperation: String, CaseIterable, Identifiable, Sendable {
    case copyOriginals
    case moveOriginals

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .copyOriginals:  return "Copy Originals"
        case .moveOriginals:  return "Move Originals"
        }
    }

    var systemImage: String {
        switch self {
        case .copyOriginals:  return "doc.on.doc"
        case .moveOriginals:  return "folder"
        }
    }

    var progressTitle: String {
        switch self {
        case .copyOriginals:  return "Copying"
        case .moveOriginals:  return "Moving"
        }
    }

    var menuShortcut: String {
        switch self {
        case .copyOriginals:  return "c"
        case .moveOriginals:  return "m"
        }
    }
}

/// One photo set ready to be routed. Carries the photo set, its metadata,
/// and the user-assigned tags so the router doesn't have to look them up.
struct RoutedPhoto: Sendable {
    let photoSet: PhotoSet
    let metadata: MetadataSnapshot
    let tags: [CustomTag]
}

struct RoutedPlan: Identifiable, Sendable {
    let id = UUID()
    let operation: RoutedOperation
    let baseDestination: URL
    let rule: [ExportPathComponent]
    let photos: [RoutedPhoto]
    let embedMetadata: Bool
    let exportEditedJPEGs: Bool
    let jpegQuality: Double
    let jpegSubfolderName: String?

    init(
        operation: RoutedOperation,
        baseDestination: URL,
        rule: [ExportPathComponent],
        photos: [RoutedPhoto],
        embedMetadata: Bool = false,
        exportEditedJPEGs: Bool = false,
        jpegQuality: Double = 0.92,
        jpegSubfolderName: String? = "Edited JPEGs"
    ) {
        self.operation = operation
        // macOS can shorten /private/tmp to /tmp for an existing directory
        // while leaving its uncreated children unchanged. Start both preview
        // and execution from the same spelling before appending rule folders.
        self.baseDestination = baseDestination.standardizedFileURL
        self.rule = rule
        self.photos = photos
        self.embedMetadata = operation == .copyOriginals && embedMetadata
        self.exportEditedJPEGs = exportEditedJPEGs
        self.jpegQuality = jpegQuality
        self.jpegSubfolderName = jpegSubfolderName
    }
}

struct RoutedSummary: Sendable {
    let operation: RoutedOperation
    let fileCount: Int
    let baseDestination: URL
    let foldersCreated: Int
    let sidecarFailures: Int
    let filesLeftInPlace: Int
    let cleanupFailures: [URL]
    var stampWarnings: [String] = []
    var firstSidecarFailureReason: String? = nil
    var exportedJPEGCount: Int = 0
}
