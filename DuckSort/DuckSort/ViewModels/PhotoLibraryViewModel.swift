//
//  PhotoLibraryViewModel.swift
//  PhotomatorSort
//
//  Main-actor state container. Owns the photo library, tag store, export
//  rule store, and the routed copy/move/export workflow. File-system work
//  runs through actors so scans and transfers never block SwiftUI updates.
//

import Combine
import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class PhotoLibraryViewModel: ObservableObject {
    
    // MARK: - Stores
    
    let tagStore: TagStore
    lazy var peopleReview = PeopleReview(store: tagStore.peopleDirectory)
    let ruleStore: ExportRuleStore
    let packLibrary: TagPackLibrary
    let preferences: UserPreferences
    nonisolated(unsafe) private var distributedObservers: [NSObjectProtocol] = []
    
    private var isInitializing = true
    
    // MARK: - Published state
    
    @Published private(set) var sourceDirectories: [URL] = []
    /// Individually imported files (via drag-and-drop or Import…) that live
    /// outside of a scanned source directory.
    @Published private(set) var looseFiles: [URL] = []
    @Published private(set) var failedSources: Set<URL> = []
    @Published private(set) var destinationDirectory: URL?
    private var isMutatingSelectionOnly = false

    @Published var photoSets: [PhotoSet] = [] {
        didSet {
            guard !isMutatingSelectionOnly else { return }
            photoLibraryRevision &+= 1
            rebuildPhotoSetIndex()
            updateGlobalCounts()
            setNeedsDerivedUpdate()
        }
    }
    private(set) var photoLibraryRevision: UInt64 = 0
    /// Monotonic counter bumped only when the set of photo IDs in `photoSets`
    /// changes (scan, clear, watcher add/remove), never on metadata/rating/pick edits.
    private(set) var photoSetMembershipRevision: UInt64 = 0
    private var cachedPendingConfirmed: (photoRev: UInt64, peopleRev: UInt64, tagRev: UInt64, count: Int)?
    private var directPhotoIDsByFolderPath: [String: [UUID]] = [:]

    /// O(1) lookup of a photo set by ID using `photoSetIndex`.
    func photoSet(id: UUID?) -> PhotoSet? {
        guard let id, let index = photoSetIndex[id], index < photoSets.count else { return nil }
        return photoSets[index]
    }

    /// O(1) lookup of a photo set's index in `photoSets` by its ID. Rebuilt
    /// inside the `photoSets` didSet so it stays in sync with the published
    /// array. Every method that previously did `photoSets.firstIndex(where:)`
    /// should go through this index instead.
    private var photoSetIndex: [UUID: Int] = [:]
    /// O(1) lookup of a photo set's index in `filteredPhotoSets` by its ID.
    private var filteredPhotoSetIndex: [UUID: Int] = [:]
    private var isMutatingFilteredInPlace = false
    private var suppressDerivedUpdates = false
    private var derivedStateDirty = false

    private func setNeedsDerivedUpdate() {
        guard !suppressDerivedUpdates else { return }
        guard !derivedStateDirty else { return }
        derivedStateDirty = true
        Task { @MainActor [weak self] in
            guard let self, self.derivedStateDirty else { return }
            self.derivedStateDirty = false
            self.updateDerivedState()
        }
    }

    func batchUpdate(_ body: () -> Void) {
        suppressDerivedUpdates = true
        body()
        suppressDerivedUpdates = false
        updateDerivedState()
    }

    private func rebuildPhotoSetIndex() {
        photoSetIndex = Dictionary(uniqueKeysWithValues: photoSets.enumerated().map { ($1.id, $0) })
    }
    private var _photoMetadata: [UUID: MetadataSnapshot] = [:]
    var photoMetadata: [UUID: MetadataSnapshot] {
        get { _photoMetadata }
        set {
            objectWillChange.send()
            _photoMetadata = newValue
        }
    }
    @Published private(set) var availableCameraModels: [String] = []
    @Published private(set) var availableLensModels: [String] = []
    @Published private(set) var availableFocalLengths: [Int] = []
    @Published private(set) var exifLoadProgress: (completed: Int, total: Int)? = nil
    private var lastFolderIndexKey: (count: Int, sources: [URL], firstID: UUID?, lastID: UUID?) = (-1, [], nil, nil)

    enum FocalLengthFilter: Hashable, Sendable {
        case all
        case wide        // < 35mm
        case standard    // 35–70mm
        case telephoto   // > 70mm
        case exact(Int)

        var displayLabel: String {
            switch self {
            case .all: return "All Focal Lengths"
            case .wide: return "Wide (< 35mm)"
            case .standard: return "Standard (35–70mm)"
            case .telephoto: return "Telephoto (> 70mm)"
            case .exact(let mm): return "\(mm)mm"
            }
        }
    }

    nonisolated static func normalizedEXIFLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func effectiveFocalLengthMM(for snapshot: MetadataSnapshot) -> Int? {
        guard let raw = snapshot.focalLength ?? snapshot.focalLengthIn35mm, raw.isFinite, raw > 0 else {
            return nil
        }
        return Int(raw.rounded())
    }

    private var knownCameraModels = Set<String>()
    private var knownLensModels = Set<String>()
    private var knownFocalLengths = Set<Int>()

    func rebuildEXIFFilterFacets() {
        knownCameraModels.removeAll(keepingCapacity: true)
        knownLensModels.removeAll(keepingCapacity: true)
        knownFocalLengths.removeAll(keepingCapacity: true)
        for snapshot in photoMetadata.values {
            if let cam = Self.normalizedEXIFLabel(snapshot.cameraModel) {
                knownCameraModels.insert(cam)
            }
            if let lens = Self.normalizedEXIFLabel(snapshot.lensModel) {
                knownLensModels.insert(lens)
            }
            if let mm = Self.effectiveFocalLengthMM(for: snapshot) {
                knownFocalLengths.insert(mm)
            }
        }
        publishEXIFFilterFacets()
    }

    /// O(batchSize) incremental facet insertion used during background EXIF loading
    /// so we avoid rescanning all `photoMetadata.values` (`O(N²)`) on every batch.
    private func recordEXIFFacets<S: Sequence>(from snapshots: S) where S.Element == MetadataSnapshot {
        var changed = false
        for snapshot in snapshots {
            if let cam = Self.normalizedEXIFLabel(snapshot.cameraModel),
               knownCameraModels.insert(cam).inserted {
                changed = true
            }
            if let lens = Self.normalizedEXIFLabel(snapshot.lensModel),
               knownLensModels.insert(lens).inserted {
                changed = true
            }
            if let mm = Self.effectiveFocalLengthMM(for: snapshot),
               knownFocalLengths.insert(mm).inserted {
                changed = true
            }
        }
        if changed {
            publishEXIFFilterFacets()
        }
    }

    private func publishEXIFFilterFacets() {
        let sortedCameras = knownCameraModels.sorted { PhotoSet.compareNaturalStrings($0, $1) == .orderedAscending }
        let sortedLenses = knownLensModels.sorted { PhotoSet.compareNaturalStrings($0, $1) == .orderedAscending }
        let sortedFocals = knownFocalLengths.sorted()
        if availableCameraModels != sortedCameras { availableCameraModels = sortedCameras }
        if availableLensModels != sortedLenses { availableLensModels = sortedLenses }
        if availableFocalLengths != sortedFocals { availableFocalLengths = sortedFocals }
    }

    func setPhotoMetadata(for id: UUID, metadata: MetadataSnapshot) {
        let hadExisting = (photoMetadata[id] != nil)
        photoMetadata[id] = metadata
        photoDateCache.removeValue(forKey: id)
        if hadExisting {
            rebuildEXIFFilterFacets()
        } else {
            recordEXIFFacets(from: CollectionOfOne(metadata))
        }
        setNeedsDerivedUpdate()
    }
    @Published private(set) var photoCaptions: [UUID: String] = [:]
    @Published private(set) var visionSuggestionsCache: [UUID: [AutoTagSuggestion]] = [:]
    @Published var filterRule: PhotoFilterRule = .allPhotos {
        didSet {
            guard !isInitializing else { return }
            preferences.lastFilterRule = filterRule
            preferences.save()
            setNeedsDerivedUpdate()
        }
    }
    @Published var selectedTagFilters: Set<UUID> = [] {
        didSet {
            setNeedsDerivedUpdate()
        }
    }
    @Published var selectedFlags: Set<Int> = [] {
        didSet {
            setNeedsDerivedUpdate()
        }
    }
    @Published var selectedRatings: Set<Int> = [] {
        didSet {
            setNeedsDerivedUpdate()
        }
    }


    struct CullingToast: Equatable, Sendable {
        let id = UUID()
        let icon: String
        let text: String
        let isWarning: Bool
        let isPositive: Bool
    }

    @Published var cullingToast: CullingToast? = nil
    private var cullingToastTask: Task<Void, Never>?

    func showCullingToast(icon: String, text: String, isPositive: Bool = false, isWarning: Bool = false) {
        cullingToastTask?.cancel()
        cullingToast = CullingToast(icon: icon, text: text, isWarning: isWarning, isPositive: isPositive)
        cullingToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            self?.cullingToast = nil
        }
    }

    @Published var isInspectorOpen: Bool = true {
        didSet {
            guard !isInitializing else { return }
            preferences.isInspectorOpen = isInspectorOpen
            preferences.save()
        }
    }

    @Published var speedCullingEnabled: Bool = false {
        didSet {
            guard !isInitializing else { return }
            preferences.speedCullingEnabled = speedCullingEnabled
            preferences.save()
        }
    }

    // MARK: - Sorting and Filtering State

    enum SortOption: String, CaseIterable, Identifiable {
        case dateDescending = "Date Descending (Newest First)"
        case dateAscending = "Date Ascending (Oldest First)"
        case nameAscending = "Name (A–Z)"
        case nameDescending = "Name (Z–A)"
        case fileSizeDescending = "File Size (Largest / Smallest)"
        case fileSizeAscending = "File Size (Smallest / Largest)"

        var id: String { rawValue }
    }
    
    enum SortOrder: String, CaseIterable {
        case name = "Name"
        case date = "Date"
        case size = "File Size"
    }

    enum SortDirection: String, CaseIterable {
        case ascending = "Ascending"
        case descending = "Descending"
    }

    enum BinaryFilter: String, CaseIterable {
        case include = "Include"
        case exclude = "Exclude"
    }

    enum RatingCondition: String, CaseIterable {
        case equalTo = "Equal to"
        case greaterThanOrEqualTo = "Greater than or equal to"
        case lessThanOrEqualTo = "Less than or equal to"
    }

    enum FlagFilter: String, CaseIterable {
        case all = "All Flags"
        case flagged = "Flagged"
        case rejected = "Rejected"
        case unflagged = "Unflagged"
    }

    enum NameCondition: String, CaseIterable {
        case contains = "Contains"
        case matches = "Matches"
        case startsWith = "Starts with"
        case endsWith = "Ends with"
    }

    private var isSyncingSort = false

    @Published var sortOption: SortOption = .dateDescending {
        didSet {
            guard !isSyncingSort else { return }
            isSyncingSort = true
            defer { isSyncingSort = false }
            switch sortOption {
            case .dateDescending:
                sortOrder = .date
                sortDirection = .descending
            case .dateAscending:
                sortOrder = .date
                sortDirection = .ascending
            case .nameAscending:
                sortOrder = .name
                sortDirection = .ascending
            case .nameDescending:
                sortOrder = .name
                sortDirection = .descending
            case .fileSizeDescending:
                sortOrder = .size
                sortDirection = .descending
            case .fileSizeAscending:
                sortOrder = .size
                sortDirection = .ascending
            }
            setNeedsDerivedUpdate()
        }
    }

    @Published var sortOrder: SortOrder = .date {
        didSet {
            guard !isSyncingSort else { return }
            isSyncingSort = true
            defer { isSyncingSort = false }
            syncSortOption()
            setNeedsDerivedUpdate()
        }
    }
    @Published var sortDirection: SortDirection = .descending {
        didSet {
            guard !isSyncingSort else { return }
            isSyncingSort = true
            defer { isSyncingSort = false }
            syncSortOption()
            setNeedsDerivedUpdate()
        }
    }

    private func syncSortOption() {
        switch (sortOrder, sortDirection) {
        case (.date, .descending):
            if sortOption != .dateDescending { sortOption = .dateDescending }
        case (.date, .ascending):
            if sortOption != .dateAscending { sortOption = .dateAscending }
        case (.name, .ascending):
            if sortOption != .nameAscending { sortOption = .nameAscending }
        case (.name, .descending):
            if sortOption != .nameDescending { sortOption = .nameDescending }
        case (.size, .descending):
            if sortOption != .fileSizeDescending { sortOption = .fileSizeDescending }
        case (.size, .ascending):
            if sortOption != .fileSizeAscending { sortOption = .fileSizeAscending }
        }
    }
    @Published var isFilterPopoverEnabled: Bool = true {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterEditedActive: Bool = false {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterEdited: BinaryFilter = .include {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterRawActive: Bool = false {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterRaw: BinaryFilter = .include {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterRatingActive: Bool = false {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterRatingValue: Int = 0 {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterRatingCondition: RatingCondition = .equalTo {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterFlagActive: Bool = false {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterFlag: FlagFilter = .all {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterNameActive: Bool = false {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var nameFilterQuery: String = "" {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var nameFilterCondition: NameCondition = .contains {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterDateActive: Bool = false {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterStartDate: Date = Date() {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterEndDate: Date = Date() {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterCameraActive: Bool = false {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterCameraModel: String = "" {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterLensActive: Bool = false {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterLensModel: String = "" {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterFocalLengthActive: Bool = false {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published var filterFocalLength: FocalLengthFilter = .all {
        didSet { setNeedsDerivedUpdate() }
    }
    @Published private(set) var isScanning = false
    @Published private(set) var isTransferring = false
    @Published private(set) var operationProgress: FileOperationProgress?
    @Published private(set) var statusMessage = "Choose a photoshoot folder to begin."
    @Published var errorMessage: String?
    @Published var sidecarWarning: [URL] = []

    private func canEdit(_ id: UUID) -> Bool {
        !isApplyingPeople && hasEditableSidecars(id)
    }

    private func hasEditableSidecars(_ id: UUID) -> Bool {
        guard let index = photoSetIndex[id] else { return false }
        return photoSets[index].sidecarConflicts.isEmpty
    }
    
    /// Dismissed auto-tag suggestions: (photoSetID, tagName) pairs.
    /// Ephemeral — cleared when the photo changes.
    @Published private var dismissedSuggestions: Set<DismissedSuggestionKey> = []
    
    private var settlePreloadTask: Task<Void, Never>?
    private var activeVisionSuggestionTask: Task<Void, Never>?
    private var activeVisionSuggestionPhotoID: UUID?

    /// Large image viewer state
    @Published var focusedPhotoIndex: Int = 0 {
        didSet {
            // Clear dismissed suggestions when the photo changes
            // (ephemeral per-session, per-photo) — only publish if non-empty.
            if !dismissedSuggestions.isEmpty {
                dismissedSuggestions.removeAll()
            }
            LargeImageLoader.noteNavigation()
            if isLargeImageViewerOpen {
                ScrollStateObserver.shared.notifyKeyScrubActivity()
                preloadScrubPreviews(around: focusedPhotoIndex)
            }
            scheduleSettledPreload(around: focusedPhotoIndex)
        }
    }

    private func scheduleSettledPreload(around index: Int) {
        settlePreloadTask?.cancel()
        settlePreloadTask = Task { @MainActor [weak self] in
            // Wait until after the active photo's 0.75s full-res settle completes
            // so neighbor 4096 px preloads never compete with the focused photo.
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled, let self else { return }
            self.preloadNeighbors(around: self.focusedPhotoIndex)
        }
    }

    /// Rolling directional Stage-1 preview lookahead while scrubbing in the
    /// Large Image Viewer so upcoming photos paint in 0 ms from RAM even when
    /// holding arrow keys across thousands of photos.
    private func preloadScrubPreviews(around index: Int) {
        let sets = filteredPhotoSets
        guard !sets.isEmpty else { return }
        let dir = lastNavDirection
        var urls: [URL] = []
        urls.reserveCapacity(12)
        for step in 1...10 {
            let idx = index + dir * step
            guard idx >= 0 && idx < sets.count else { break }
            if let url = activeViewerURL(for: sets[idx]) ?? sets[idx].preferredPreviewURL {
                urls.append(url)
            }
        }
        // Also warm 2 frames behind so quick back-steps are 0 ms.
        for step in 1...2 {
            let idx = index - dir * step
            guard idx >= 0 && idx < sets.count else { break }
            if let url = activeViewerURL(for: sets[idx]) ?? sets[idx].preferredPreviewURL {
                urls.append(url)
            }
        }
        LargeImageLoader.prefetchPreviews(urls: urls)
    }
    @Published var isLargeImageViewerOpen: Bool = false
    @Published var currentTagCategoryID: UUID? = nil
    
    @Published var singleZoomState = SynchronizedZoomState()
    @Published var sharedZoomState = SynchronizedZoomState()

    /// Memoized counts & UI state
    @Published var searchText = ""
    @Published var nearFocusedIds: Set<UUID> = []
    
    @Published var selectedSubfolderFilter: URL? = nil {
        didSet {
            updateDerivedState()
        }
    }
    @Published var pendingRoutedPlan: RoutedPlan? = nil

    // MARK: - Culling Undo/Redo State
    @Published private var undoManager = CullingUndoManager()
    @Published private(set) var lastUndoableMove: TransferUndoRecord? = nil
    private var transferUndoJournal = TransferUndoJournal(maxDepth: 5)
    private let transferUndoService = TransferUndoService()
    private var pendingTagStoreRefresh = false
    private var deferredGlobalCountsTask: Task<Void, Never>?
    private var needsDeferredGlobalCounts = false

    @Published var cachedSubfolders: [URL: [URL]] = [:]
    @Published var cachedSubfolderCounts: [URL: Int] = [:]

    // Folder tree index for the recursive sidebar. Built once when
    // photoSets changes (not on every read), so the sidebar can render
    // any node in O(1). Both maps are keyed by the standardized URL
    // path string so lookups don't allocate.
    //
    //   childSubfoldersIndex[parentPath]  -> sorted immediate children paths
    //   recursivePhotoCountIndex[folderPath] -> photo set count anywhere at or below folder
    //
    // Invalidated by `rebuildFolderIndex()`, which is called from the
    // photoSets didSet (after updateGlobalCounts + updateDerivedState).
    @Published private(set) var childSubfoldersIndex: [String: [String]] = [:]
    @Published private(set) var recursivePhotoCountIndex: [String: Int] = [:]
    @Published private(set) var childFolderURLs: [String: [URL]] = [:]

    // Memoized sidebar counts
    var cachedAllPhotosCount: Int = 0
    var cachedEditedCount: Int = 0
    var cachedUneditedCount: Int = 0
    var cachedTagCounts: [UUID: Int] = [:]
    var cachedFlagCounts: [Int: Int] = [:]
    var cachedRatingCounts: [Int: Int] = [:]

    var countFlagged: Int { cachedFlagCounts[1] ?? 0 }
    var countRejected: Int { cachedFlagCounts[-1] ?? 0 }
    var countUnflagged: Int { cachedFlagCounts[0] ?? 0 }
    var countFiveStars: Int { cachedRatingCounts[5] ?? 0 }
    var countFourStars: Int { cachedRatingCounts[4] ?? 0 }
    var countThreeStars: Int { cachedRatingCounts[3] ?? 0 }
    var countTwoStars: Int { cachedRatingCounts[2] ?? 0 }
    var countOneStar: Int { cachedRatingCounts[1] ?? 0 }
    var countFourPlusStars: Int { (cachedRatingCounts[4] ?? 0) + (cachedRatingCounts[5] ?? 0) }
    var countThreePlusStars: Int { (cachedRatingCounts[3] ?? 0) + (cachedRatingCounts[4] ?? 0) + (cachedRatingCounts[5] ?? 0) }
    var countRated: Int { (1...5).reduce(0) { $0 + (cachedRatingCounts[$1] ?? 0) } }
    var countUnrated: Int { cachedRatingCounts[0] ?? 0 }

    /// Number of columns the photo grid is currently rendering. Kept in sync by
    /// PhotoGridView so arrow-key navigation matches the visible layout.
    var gridColumnCount: Int = 1
    
    // MARK: - Services

    private let scanner = FileScanner()
    private let xmpTagging = XMPTaggingService()         // new custom tag keywords
    private let transferService = FileTransferService()
    private let routedTransfer = RoutedTransferService()
    private let duckDevelopExporter = DuckDevelopExportService()
    private let metadataReader = MetadataReader()
    private let sqliteCache: SQLiteMetadataCache
    private var scanTask: Task<Void, Never>?
    private var transferTask: Task<Void, Never>?
    private var tagTask: Task<Void, Never>?
    private var metadataTask: Task<Void, Never>?

    private var cancellables = Set<AnyCancellable>()

    // MARK: - Performance constants

    /// Number of photos loaded per metadata batch. First batch is always shown
    /// immediately; subsequent batches of this size are loaded and applied
    /// progressively so very large libraries populate the UI incrementally.
    /// Tunable range: 100–250 items.
    static let metadataBatchSize: Int = 150

    static func metadataBatchRanges(count: Int) -> [Range<Int>] {
        stride(from: 0, to: count, by: metadataBatchSize).map { start in
            start..<min(start + metadataBatchSize, count)
        }
    }

    // MARK: - Memory pressure

    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var folderWatcher: FolderWatcher?
    private var incrementalSyncTask: Task<Void, Never>?
    
    nonisolated static var isRunningUnitTests: Bool {
        let info = ProcessInfo.processInfo
        return NSClassFromString("XCTestCase") != nil
            || info.environment["XCTestConfigurationFilePath"] != nil
            || info.processName.contains("swiftpm-testing-helper")
            || info.arguments.contains("--testing-library")
            || Bundle.allBundles.contains(where: { $0.bundleURL.pathExtension == "xctest" })
    }

    // MARK: - Init
    
    init(
        tagStore: TagStore? = nil,
        ruleStore: ExportRuleStore? = nil,
        packLibrary: TagPackLibrary? = nil,
        sqliteCache: SQLiteMetadataCache = .shared,
        preferences: UserPreferences = .shared
    ) {
        self.tagStore = tagStore ?? TagStore()
        self.ruleStore = ruleStore ?? ExportRuleStore()
        self.packLibrary = packLibrary ?? TagPackLibrary()
        self.sqliteCache = sqliteCache
        self.preferences = preferences

        let editObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.ducksort.duckdevelop.edited"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let sidecarPath = info["sidecarPath"] as? String else { return }
            let removed = (info["removed"] as? Bool) ?? false
            Task { @MainActor [weak self] in
                self?.applyDuckDevelopSidecarUpdate(sidecarURL: URL(fileURLWithPath: sidecarPath), removed: removed)
            }
        }

        let xmpObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.ducksort.duckdevelop.xmpUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let xmpPath = info["xmpPath"] as? String else { return }
            let rating = info["rating"] as? Int
            let pick = info["pick"] as? Int
            Task { @MainActor [weak self] in
                self?.applyDuckDevelopXMPUpdate(xmpURL: URL(fileURLWithPath: xmpPath), rating: rating, pick: pick)
            }
        }

        let revealObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.ducksort.duckdevelop.reveal"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let photoPath = info["photoPath"] as? String else { return }
            Task { @MainActor [weak self] in
                self?.revealPhotoFromDuckDevelop(photoURL: URL(fileURLWithPath: photoPath))
            }
        }
        self.distributedObservers = [editObserver, xmpObserver, revealObserver]
        
        preferences.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.speedCullingEnabled != preferences.speedCullingEnabled {
                        self.speedCullingEnabled = preferences.speedCullingEnabled
                    }
                    self.syncFolderWatcherState()
                }
            }
            .store(in: &cancellables)
        
        self.ruleStore.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.objectWillChange.send()
                }
            }
            .store(in: &cancellables)

        self.tagStore.objectWillChange
            // Coalesce multiple `objectWillChange` fires from a batch tag
            // operation into a single MainActor pass per runloop cycle.
            .sink { [weak self] _ in
                guard let self, !self.pendingTagStoreRefresh else { return }
                self.pendingTagStoreRefresh = true
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.pendingTagStoreRefresh = false
                    if self.isLargeImageViewerOpen && self.selectedTagFilters.isEmpty {
                        // Sidebar tag counts are hidden while the Large Viewer is open;
                        // defer the O(N) global count scan until tagging pauses or the viewer closes.
                        self.scheduleDeferredGlobalCounts()
                    } else {
                        self.updateGlobalCounts()
                        if !self.selectedTagFilters.isEmpty {
                            self.updateDerivedState()
                        }
                    }
                    self.tagRevision &+= 1
                    self.objectWillChange.send()
                }
            }
            .store(in: &cancellables)

        // Every change to the live tag/category lists should snapshot back
        // into the active pack's saved state so the user's edits survive
        // switching packs and relaunching the app.
        self.tagStore.$tags
            .dropFirst()
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncActivePackFromStore()
            }
            .store(in: &cancellables)
        self.tagStore.$categories
            .dropFirst()
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncActivePackFromStore()
            }
            .store(in: &cancellables)
        
        $searchText
            .dropFirst()
            .removeDuplicates()
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateDerivedState()
            }
            .store(in: &cancellables)
        
        let isRunningTests = Self.isRunningUnitTests

        if !isRunningTests {
            self.filterRule = preferences.lastFilterRule
            self.isInspectorOpen = preferences.isInspectorOpen
            self.speedCullingEnabled = preferences.speedCullingEnabled

            let urls = preferences.lastSourceDirectoryIDs.map { URL(fileURLWithPath: $0) }
            self.sourceDirectories = urls
            self.looseFiles = preferences.lastLooseFilePaths.map { URL(fileURLWithPath: $0) }

            if let destID = preferences.lastDestinationDirectoryID {
                self.destinationDirectory = URL(fileURLWithPath: destID)
            }
        }

        self.tagManagerHotkey = preferences.tagManagerHotkey
        self.ruleEditorHotkey = preferences.ruleEditorHotkey
        self.openSourceHotkey = preferences.openSourceHotkey
        self.photomatorHotkey = preferences.photomatorHotkey
        self.duckDevelopHotkey = preferences.duckDevelopHotkey

        self.isInitializing = false

        updateGlobalCounts()
        updateDerivedState()

        if !isRunningTests && (!sourceDirectories.isEmpty || !looseFiles.isEmpty) {
            let urls = self.sourceDirectories
            Task { [weak self] in
                self?.scanSourceDirectories(urls)
            }
        }

        // Register for OS memory pressure events and evict the thumbnail
        // cache on warning/critical to prevent the app from being jettisoned.
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard self != nil else { return }
            let event = source.data
            if event.contains(.warning) || event.contains(.critical) {
                ThumbnailCache.global.evictAll()
                LargeImageLoader.evictAll()
                Task { await DiskThumbnailCache.shared.evictAll() }
                Task { await FaceCropLoader.shared.evictAll() }
                AppLogger.ui.warning("Memory pressure event received — image caches evicted")
            }
        }
        source.resume()
        self.memoryPressureSource = source
    }
    
    deinit {
        scanTask?.cancel()
        transferTask?.cancel()
        tagTask?.cancel()
        metadataTask?.cancel()
        memoryPressureSource?.cancel()
        
        for observer in distributedObservers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        // Clean up keyboard monitor if registered
        if let keyboardMonitor = keyboardMonitor {
            NSEvent.removeMonitor(keyboardMonitor)
        }
        // Clean up scroll monitor if registered
        if let scrollMonitor = scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
        }
    }
    
    // MARK: - Derived state
    
    /// Monotonic counter bumped whenever tag definitions or assignments change,
    /// allowing `Equatable` grid wrappers to skip body evaluation on unrelated publishes.
    private(set) var tagRevision: UInt64 = 0

    /// Monotonic counter bumped whenever `filteredPhotoSets` is replaced or
    /// mutated in place, enabling O(1) `Equatable` checks in `PhotoGridView`
    /// and `FilmstripView` instead of O(N) deep array comparisons.
    private(set) var filteredSetsRevision: UInt64 = 0

    @Published private(set) var filteredPhotoSets: [PhotoSet] = [] {
        didSet {
            filteredSetsRevision &+= 1
            guard !isMutatingFilteredInPlace else { return }
            filteredPhotoSetIndex = Dictionary(
                uniqueKeysWithValues: filteredPhotoSets.enumerated().map { ($1.id, $0) }
            )
        }
    }
    
    /// O(1) read of the cached selected photo IDs.
    var selectedPhotoIDs: [UUID] { cachedSelectedPhotoIDs }

    /// O(K) lookup of selected photo sets using `cachedSelectedPhotoIDs` +
    /// `photoSetIndex` (O(1) empty return during normal arrow-key culling).
    var selectedPhotoSets: [PhotoSet] {
        guard !cachedSelectedPhotoIDs.isEmpty else { return [] }
        return cachedSelectedPhotoIDs.compactMap { id in
            guard let idx = photoSetIndex[id], idx < photoSets.count else { return nil }
            return photoSets[idx]
        }
    }

    /// O(1) read of the cached selection count. Updated inside
    /// `updateGlobalCounts()` so the per-frame toolbar and footer don't
    /// trigger an O(n) filter every body re-evaluation.
    var selectedCount: Int { cachedSelectedCount }

    /// O(1) read of the cached selected file count. Same caching strategy as
    /// `selectedCount`.
    var selectedFileCount: Int { cachedSelectedFileCount }

    private var cachedSelectedCount: Int = 0
    private var cachedSelectedFileCount: Int = 0
    private var cachedSelectedPhotoIDs: [UUID] = []

    var editedCount: Int { cachedEditedCount }
    var uneditedCount: Int { cachedUneditedCount }
    
    var canTransfer: Bool {
        destinationDirectory != nil && cachedSelectedCount > 0 && !isTransferring
    }
    
    var currentFocusedPhotoSet: PhotoSet? {
        let list = filteredPhotoSets
        guard !list.isEmpty else { return nil }
        let safe = max(0, min(focusedPhotoIndex, list.count - 1))
        return list[safe]
    }
    
    func metadata(for photoSet: PhotoSet) -> MetadataSnapshot {
        var snapshot = photoMetadata[photoSet.id] ?? MetadataSnapshot()
        snapshot.rating = photoSet.rating
        snapshot.pick = photoSet.pick
        snapshot.caption = photoCaptions[photoSet.id]
        return snapshot
    }

    func caption(for photoSet: PhotoSet) -> String? {
        photoCaptions[photoSet.id]
    }

    /// Write a caption (description) to the photo set's XMP sidecars and update
    /// the in-memory cache. Pass an empty/whitespace-only string to clear it.
    func setCaption(_ caption: String?, for photoSetID: UUID) {
        guard canEdit(photoSetID) else { return }
        guard let idx = photoSetIndex[photoSetID] else { return }
        let photo = photoSets[idx]
        let trimmed = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized: String? = (trimmed?.isEmpty ?? true) ? nil : trimmed
        let previous = photoCaptions[photoSetID]
        if previous == normalized { return }

        if normalized == nil {
            photoCaptions.removeValue(forKey: photoSetID)
        } else {
            photoCaptions[photoSetID] = normalized
        }

        let tagNames = Set(tagStore.assignedTags(for: photo.id).map(\.name))
        let existingSnapshot = photoMetadata[photo.id]
        let reader = metadataReader
        let cache = sqliteCache
        let previousTask = tagTask
        tagTask = Task { @MainActor [weak self, xmpTagging] in
            _ = await previousTask?.result
            let result: Result<Void, Error> = await Task.detached(priority: .utility) {
                let snapshot = existingSnapshot ?? (photo.preferredPreviewURL.map { reader.metadata(for: $0) } ?? MetadataSnapshot())
                return Result {
                    try xmpTagging.updateCaption(normalized, for: photo, tagNames: tagNames, metadata: snapshot)
                    if let meta = existingSnapshot {
                        Self.refreshSQLiteCacheAfterXMPWrite(
                            items: [(
                                photo: photo,
                                entry: CachedPhotoMetadataEntry(
                                    metadata: meta,
                                    sidecarTags: Array(tagNames),
                                    sidecarRating: photo.rating,
                                    sidecarPick: photo.pick,
                                    sidecarDescription: normalized
                                )
                            )],
                            cache: cache
                        )
                    }
                }
            }.value
            if case .failure(let error) = result {
                self?.errorMessage = error.localizedDescription
            }
        }

        updateDerivedState()
    }
    
    func assignedTags(for photoSet: PhotoSet) -> [CustomTag] {
        tagStore.assignedTags(for: photoSet.id)
    }
    
    func tags(in categoryID: UUID) -> [CustomTag] {
        tagStore.tags(in: categoryID)
    }
    
    // MARK: - Directory selection
    
    func addSourceDirectory() {
        guard let url = FolderPanel.chooseDirectory(title: "Add Source Folder") else { return }
        let standardized = url.standardizedFileURL
        if !sourceDirectories.contains(standardized) {
            var updated = sourceDirectories
            updated.append(standardized)
            sourceDirectories = updated
            persistSources()
            scanSourceDirectories(updated)
        }
    }

    /// Open a panel that accepts both files and folders, then import the result.
    func importItems() {
        let urls = FolderPanel.chooseItems(title: "Import Photos")
        guard !urls.isEmpty else { return }
        importURLs(urls)
    }

    /// Import a mix of dropped/selected files and folders. Folders become source
    /// directories (scanned recursively); files are grouped directly into sets.
    func importURLs(_ urls: [URL]) {
        let fm = FileManager.default
        var newDirs: [URL] = []
        var newFiles: [URL] = []

        for url in urls {
            let standardized = url.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: standardized.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                newDirs.append(standardized)
            } else {
                newFiles.append(standardized)
            }
        }

        var dirs = sourceDirectories
        var files = looseFiles
        var changed = false

        for dir in newDirs where !dirs.contains(dir) {
            dirs.append(dir)
            changed = true
        }
        for file in newFiles where !files.contains(file) {
            files.append(file)
            changed = true
        }

        guard changed else { return }

        sourceDirectories = dirs
        looseFiles = files
        persistSources()
        scanSourceDirectories(dirs)
    }

    private func persistSources() {
        preferences.lastSourceDirectoryIDs = sourceDirectories.map(\.path)
        preferences.lastLooseFilePaths = looseFiles.map(\.path)
        preferences.save()
    }
    
    func removeSourceDirectory(_ url: URL) {
        let standardized = url.standardizedFileURL
        var updated = sourceDirectories
        updated.removeAll { $0.standardizedFileURL == standardized }
        sourceDirectories = updated
        persistSources()
        scanSourceDirectories(updated)
    }

    func removeLooseFile(_ url: URL) {
        let standardized = url.standardizedFileURL
        var updated = looseFiles
        updated.removeAll { $0.standardizedFileURL == standardized }
        looseFiles = updated
        persistSources()
        scanSourceDirectories(sourceDirectories)
    }

    func clearSourceDirectories() {
        sidecarWarning = []
        scanTask?.cancel()
        metadataTask?.cancel()
        tagTask?.cancel()
        sourceDirectories = []
        looseFiles = []
        photoSets = []
        photoSetMembershipRevision &+= 1
        tagStore.clearAssignments()
        photoMetadata = [:]
        rebuildEXIFFilterFacets()
        photoCaptions = [:]
        visionSuggestionsCache = [:]
        photoDateCache = [:]
        photoFileSizeCache = [:]
        selectedSubfolderFilter = nil
        exifLoadProgress = nil
        undoManager.clear()
        isScanning = false
        persistSources()
        statusMessage = "Choose a photoshoot folder to begin."
    }
    
    func chooseDestinationDirectory() {
        guard let url = FolderPanel.chooseDirectory(title: "Choose Destination Folder") else { return }
        preferences.lastDestinationDirectoryID = url.standardizedFileURL.path
        preferences.save()
        destinationDirectory = url
        statusMessage = "Destination set to \(url.lastPathComponent)."
    }
    
    // MARK: - Scan
    
    func scanSourceDirectories(_ urls: [URL]) {
        sidecarWarning = []
        scanTask?.cancel()
        metadataTask?.cancel()
        undoManager.clear()
        sourceDirectories = urls
        photoSets = []
        photoSetMembershipRevision &+= 1
        tagStore.clearAssignments()
        photoMetadata = [:]
        rebuildEXIFFilterFacets()
        photoCaptions = [:]
        failedSources = []
        errorMessage = nil
        isScanning = true
        syncFolderWatcherState()
        
        let looseFiles = self.looseFiles

        if urls.isEmpty && looseFiles.isEmpty {
            self.statusMessage = "No sources selected."
            self.isScanning = false
            return
        }

        let foldersText = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) folders"
        statusMessage = urls.isEmpty
            ? "Scanning \(looseFiles.count) imported files..."
            : "Scanning \(foldersText) and subfolders..."

        scanTask = Task { @MainActor [weak self, scanner] in
            var photoSets: [PhotoSet] = []
            var scannedFileCount = 0
            var failed: Set<URL> = []
            var knownXmpPaths: Set<String>? = nil

            if !urls.isEmpty {
                let dirResult = await scanner.scanDirectories(urls)
                guard !Task.isCancelled else { return }
                photoSets.append(contentsOf: dirResult.photoSets)
                scannedFileCount += dirResult.scannedFileCount
                failed.formUnion(dirResult.failedDirectories)
                knownXmpPaths = dirResult.xmpPaths
            }

            if !looseFiles.isEmpty {
                let fileResult = await scanner.scanFiles(looseFiles)
                guard !Task.isCancelled else { return }
                photoSets.append(contentsOf: fileResult.photoSets)
                scannedFileCount += fileResult.scannedFileCount
                failed.formUnion(fileResult.failedDirectories)
                // Loose files weren't discovered via directory enumeration, so
                // their sidecars aren't guaranteed to be in `knownXmpPaths`.
                knownXmpPaths = nil
            }

            guard !Task.isCancelled, let self else { return }

            let sortedPhotoSets = await Task.detached(priority: .userInitiated) { [photoSets] in
                var sorted = photoSets
                sorted.sort { PhotoSet.compareBaseNames($0, $1) == .orderedAscending }
                return sorted
            }.value
            guard !Task.isCancelled else { return }

            self.photoSets = sortedPhotoSets
            self.photoSetMembershipRevision &+= 1
            self.sidecarWarning = sortedPhotoSets.flatMap(\.sidecarConflicts)
            self.failedSources = failed
            let sourceLabel = urls.map(\.lastPathComponent).joined(separator: ", ")
            let scope = looseFiles.isEmpty ? sourceLabel
                : (urls.isEmpty ? "imported files" : "\(sourceLabel) + imported files")
            
            if failed.isEmpty {
                self.statusMessage = "Found \(sortedPhotoSets.count) photo sets across [\(scope)], \(scannedFileCount) matching files."
            } else {
                self.statusMessage = "Found \(sortedPhotoSets.count) photo sets, \(scannedFileCount) matching files. Warning: \(failed.count) source(s) failed to load."
                self.errorMessage = "Failed to scan \(failed.count) source folder(s): \(failed.map(\.lastPathComponent).joined(separator: ", "))"
            }
            
            self.loadMetadataAndTags(for: sortedPhotoSets, knownXmpPaths: knownXmpPaths)
            self.isScanning = false
        }
    }

    // MARK: - Live Folder Watcher

    func syncFolderWatcherState() {
        let isRunningTests = Self.isRunningUnitTests
        guard !isRunningTests else { return }

        guard preferences.liveFolderWatchingEnabled, !sourceDirectories.isEmpty else {
            folderWatcher?.stop()
            return
        }

        if folderWatcher == nil {
            folderWatcher = FolderWatcher { [weak self] batch in
                Task { @MainActor [weak self] in
                    self?.applyFolderWatchBatch(batch)
                }
            }
        }
        folderWatcher?.updateWatchedDirectories(sourceDirectories)
    }

    /// Incrementally merges filesystem additions, removals, and sidecar updates
    /// reported by `FolderWatcher` without rescanning untouched folders.
    func applyFolderWatchBatch(_ batch: FolderWatchBatch) {
        guard !isScanning, !isTransferring, !sourceDirectories.isEmpty else { return }

        let fm = FileManager.default
        let validRoots = sourceDirectories.filter { fm.isDirectory(atPath: $0.path) }
        if validRoots.count != sourceDirectories.count {
            let removedCount = sourceDirectories.count - validRoots.count
            sourceDirectories = validRoots
            persistSources()
            scanSourceDirectories(validRoots)
            statusMessage = removedCount == 1
                ? "A watched source folder was removed or unmounted."
                : "\(removedCount) watched source folders were removed or unmounted."
            return
        }

        if batch.requiresFullRescan {
            scanSourceDirectories(validRoots)
            return
        }

        // Keep only changed directories that fall under one of our watched roots.
        let relevantDirs: [URL] = batch.changedDirectories.filter { dir in
            let dirPath = dir.standardizedFileURL.path
            return validRoots.contains { root in
                let rootPath = root.standardizedFileURL.path
                return dirPath == rootPath || dirPath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
            }
        }
        guard !relevantDirs.isEmpty else { return }

        // Prune redundant child directories if an ancestor is also in the batch
        // (since FileScanner.scanDirectory walks subdirectories recursively).
        let sortedDirs = relevantDirs.sorted { $0.path.count < $1.path.count }
        var minimalDirs: [URL] = []
        for dir in sortedDirs {
            let path = dir.standardizedFileURL.path
            let coveredByAncestor = minimalDirs.contains { ancestor in
                let aPath = ancestor.standardizedFileURL.path
                let prefix = aPath.hasSuffix("/") ? aPath : aPath + "/"
                return path == aPath || path.hasPrefix(prefix)
            }
            if !coveredByAncestor {
                minimalDirs.append(dir.standardizedFileURL)
            }
        }

        incrementalSyncTask?.cancel()
        incrementalSyncTask = Task { @MainActor [weak self, scanner] in
            guard let self else { return }

            var scannedByKey: [String: PhotoSet] = [:]
            var deletedDirPrefixes: [String] = []
            var scannedDirPrefixes: [String] = []

            for dir in minimalDirs {
                if Task.isCancelled { return }
                let dirPath = dir.standardizedFileURL.path
                let prefix = dirPath.hasSuffix("/") ? dirPath : dirPath + "/"
                if fm.isDirectory(atPath: dirPath) {
                    scannedDirPrefixes.append(prefix)
                    if let result = try? await scanner.scanDirectory(dir) {
                        for set in result.photoSets {
                            if let parent = set.preferredPreviewURL?.deletingLastPathComponent().standardizedFileURL.path {
                                scannedByKey["\(parent)/\(set.baseName.lowercased())"] = set
                            }
                        }
                    }
                } else {
                    deletedDirPrefixes.append(prefix)
                }
            }

            guard !Task.isCancelled else { return }

            let allAffectedPrefixes = scannedDirPrefixes + deletedDirPrefixes
            func isAffected(_ photoSet: PhotoSet) -> Bool {
                guard let parent = photoSet.preferredPreviewURL?.deletingLastPathComponent().standardizedFileURL.path else {
                    return false
                }
                let parentWithSlash = parent.hasSuffix("/") ? parent : parent + "/"
                return allAffectedPrefixes.contains { prefix in
                    parentWithSlash == prefix || parentWithSlash.hasPrefix(prefix)
                }
            }

            var updatedSets: [PhotoSet] = []
            updatedSets.reserveCapacity(self.photoSets.count + scannedByKey.count)
            var matchedKeys = Set<String>()
            var addedCount = 0
            var removedCount = 0
            var modifiedCount = 0
            var newlyAddedSets: [PhotoSet] = []

            for existing in self.photoSets {
                guard isAffected(existing) else {
                    updatedSets.append(existing)
                    continue
                }
                guard let parent = existing.preferredPreviewURL?.deletingLastPathComponent().standardizedFileURL.path else {
                    removedCount += 1
                    continue
                }
                let key = "\(parent)/\(existing.baseName.lowercased())"
                if let scanned = scannedByKey[key] {
                    matchedKeys.insert(key)
                    if existing.mediaFiles == scanned.mediaFiles
                        && existing.editPath == scanned.editPath
                        && existing.fxEditPath == scanned.fxEditPath
                        && existing.sidecarConflicts == scanned.sidecarConflicts {
                        updatedSets.append(existing)
                    } else {
                        var merged = PhotoSet(
                            id: existing.id,
                            baseName: scanned.baseName,
                            mediaFiles: scanned.mediaFiles,
                            editPath: scanned.editPath,
                            fxEditPath: scanned.fxEditPath,
                            totalFileSize: scanned.totalFileSize,
                            modificationDate: scanned.modificationDate
                        )
                        merged.isSelected = existing.isSelected
                        merged.rating = existing.rating
                        merged.pick = existing.pick
                        merged.sidecarConflicts = scanned.sidecarConflicts
                        for url in existing.mediaFiles {
                            ThumbnailSource.invalidate(url: url)
                        }
                        for url in scanned.mediaFiles {
                            ThumbnailSource.invalidate(url: url)
                        }
                        updatedSets.append(merged)
                        modifiedCount += 1
                    }
                } else {
                    removedCount += 1
                    for url in existing.mediaFiles {
                        ThumbnailSource.invalidate(url: url)
                    }
                    self.photoMetadata.removeValue(forKey: existing.id)
                    self.photoCaptions.removeValue(forKey: existing.id)
                    self.photoDateCache.removeValue(forKey: existing.id)
                }
            }

            for (key, scanned) in scannedByKey where !matchedKeys.contains(key) {
                updatedSets.append(scanned)
                newlyAddedSets.append(scanned)
                addedCount += 1
            }

            guard addedCount > 0 || removedCount > 0 || modifiedCount > 0 else { return }

            let sortedUpdated = await Task.detached(priority: .userInitiated) { [updatedSets] in
                var sorted = updatedSets
                sorted.sort { PhotoSet.compareBaseNames($0, $1) == .orderedAscending }
                return sorted
            }.value
            guard !Task.isCancelled else { return }
            self.photoSets = sortedUpdated
            if addedCount > 0 || removedCount > 0 {
                self.photoSetMembershipRevision &+= 1
            }
            self.sidecarWarning = sortedUpdated.flatMap(\.sidecarConflicts)
            self.rebuildEXIFFilterFacets()

            if !newlyAddedSets.isEmpty {
                self.loadIncrementalMetadata(for: newlyAddedSets)
            }

            var parts: [String] = []
            if addedCount > 0 { parts.append("+\(addedCount) added") }
            if removedCount > 0 { parts.append("-\(removedCount) removed") }
            if modifiedCount > 0 { parts.append("\(modifiedCount) updated") }
            self.statusMessage = "Folder updated (\(parts.joined(separator: ", ")))."
        }
    }

    /// Lightweight metadata/tag load for newly added sets discovered by the live
    /// folder watcher without cancelling or redoing the whole library.
    private func loadIncrementalMetadata(for sets: [PhotoSet]) {
        let allTags = tagStore.tags
        let nameToID: [String: UUID] = Dictionary(
            allTags.map { ($0.name.lowercased(), $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        Task { @MainActor [weak self, metadataReader, xmpTagging] in
            let infos = await Task.detached(priority: .utility) {
                await Self.loadBatchMetadataAndTags(
                    sets,
                    metadataReader: metadataReader,
                    xmpTagging: xmpTagging
                )
            }.value
            guard let self else { return }
            self.applyMetadataAndTagResults(infos.photos, nameToID: nameToID, refreshDerived: true)
        }
    }
    
    private func loadMetadata(for photoSets: [PhotoSet]) {
        // Replaced by loadMetadataAndTags. Kept as an internal entry point so
        // other call sites still compile while we transition.
        metadataTask?.cancel()
        tagTask?.cancel()
        loadMetadataAndTags(for: photoSets)
    }

    /// Two-pass metadata loader optimized for thousands of photos:
    /// - **Pass 1 (Instant XMP Sidecars):** Reads only lightweight `.xmp` sidecar
    ///   files across the entire library in parallel so all pick/reject flags,
    ///   star ratings, saved tags, and captions appear immediately.
    /// - **Pass 2 (Background EXIF Trickle):** Quietly streams full ImageIO EXIF
    ///   (camera, lens, ISO, aperture, shutter, capture date) in batches at
    ///   `.utility` priority while reporting progress via `exifLoadProgress`.
    nonisolated static func hasPossibleXmpSidecar(for photo: PhotoSet, in knownXmpPaths: Set<String>?) -> Bool {
        guard let knownXmpPaths else { return true }
        guard !knownXmpPaths.isEmpty else { return false }
        for file in photo.mediaFiles {
            if knownXmpPaths.contains(file.appendingPathExtension("xmp").path.lowercased()) {
                return true
            }
            if knownXmpPaths.contains(XMPTaggingService.exportSidecarURL(for: file).path.lowercased()) {
                return true
            }
        }
        if let editPath = photo.editPath {
            let editSidecar = editPath.deletingLastPathComponent()
                .appendingPathComponent(photo.baseName)
                .appendingPathExtension("xmp")
                .path.lowercased()
            if knownXmpPaths.contains(editSidecar) {
                return true
            }
        }
        return false
    }

    nonisolated static func knownXmpURL(for photo: PhotoSet, knownXmpPaths: Set<String>?) -> URL? {
        guard hasPossibleXmpSidecar(for: photo, in: knownXmpPaths) else { return nil }
        return XMPTaggingService.xmpSidecarURLs(for: photo).first
    }

    private func loadMetadataAndTags(for photoSets: [PhotoSet], knownXmpPaths: Set<String>? = nil) {
        metadataTask?.cancel()
        tagTask?.cancel()

        let sets = photoSets
        guard !sets.isEmpty else {
            exifLoadProgress = nil
            return
        }

        _photoMetadata.reserveCapacity(max(_photoMetadata.count, sets.count))

        let batchSize = Self.metadataBatchSize
        let allTags = tagStore.tags
        let nameToID: [String: UUID] = Dictionary(
            allTags.map { ($0.name.lowercased(), $0.id) },
            uniquingKeysWith: { first, _ in first }
        )

        AppLogger.metadata.info("Starting cached multi-pass metadata load: \(sets.count) sets, batch size \(batchSize)")

        let cache = sqliteCache
        metadataTask = Task { @MainActor [weak self, metadataReader, xmpTagging] in
            // Pass 0 (Instant SQLite Cache — ~15–30 ms for 5,000+ photos):
            // Batch lookup every photo whose (mtime, fileSize, xmpMtime) matches disk.
            let cachedHits = await Task.detached(priority: .userInitiated) {
                let lookupItems: [(id: UUID, mediaURL: URL, xmpURL: URL?)] = sets.compactMap { photo in
                    guard let mediaURL = photo.preferredPreviewURL else { return nil }
                    return (photo.id, mediaURL, Self.knownXmpURL(for: photo, knownXmpPaths: knownXmpPaths))
                }
                return cache.batchLookup(items: lookupItems)
            }.value
            guard !Task.isCancelled, let self else { return }

            if !cachedHits.isEmpty {
                let hitInfos = cachedHits.map { id, entry in
                    LoadedPhotoInfo(
                        id: id,
                        metadata: entry.metadata,
                        sidecarTags: Set(entry.sidecarTags),
                        sidecarRating: entry.sidecarRating,
                        sidecarPick: entry.sidecarPick,
                        sidecarDescription: entry.sidecarDescription
                    )
                }
                self.applyMetadataAndTagResults(hitInfos, nameToID: nameToID, refreshDerived: true)
                AppLogger.metadata.info("SQLite cache hit: \(cachedHits.count)/\(sets.count) sets loaded instantly")
            }

            let uncachedSets = sets.filter { cachedHits[$0.id] == nil }
            guard !uncachedSets.isEmpty else {
                self.exifLoadProgress = nil
                return
            }

            // Pass 1: Instant XMP sidecars (flags, stars, tags, captions) for uncached sets.
            let sidecarResults = await Task.detached(priority: .userInitiated) {
                await Self.loadSidecarsOnly(uncachedSets, xmpTagging: xmpTagging, knownXmpPaths: knownXmpPaths)
            }.value
            guard !Task.isCancelled else { return }
            self.applySidecarOnlyResults(sidecarResults)
            let preloadedSidecars = Dictionary(uniqueKeysWithValues: sidecarResults.map { ($0.id, $0) })

            // Pass 2: Adaptive full-core EXIF trickle for uncached sets + persist to SQLite.
            // Give the first viewport of visible thumbnails 350 ms of uncontested CPU/SSD
            // bandwidth so the grid pops in instantaneously before background EXIF starts.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }

            self.exifLoadProgress = (completed: cachedHits.count, total: sets.count)
            for range in Self.metadataBatchRanges(count: uncachedSets.count) {
                if Task.isCancelled {
                    self.exifLoadProgress = nil
                    return
                }
                // Yield completely to scrolling and visible thumbnail decoding so the
                // grid never fights background EXIF for SSD IOPS or MainActor diffs.
                while ScrollStateObserver.shared.isScrolling || ThumbnailService.shared.activeDecodeCount > 0 {
                    if Task.isCancelled {
                        self.exifLoadProgress = nil
                        return
                    }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                let batch = Array(uncachedSets[range])
                let loaded = await Task.detached(priority: .utility) {
                    await Self.loadBatchMetadataAndTags(
                        batch,
                        metadataReader: metadataReader,
                        xmpTagging: xmpTagging,
                        preloadedSidecars: preloadedSidecars
                    )
                }.value
                guard !Task.isCancelled else {
                    self.exifLoadProgress = nil
                    return
                }
                let results = loaded.photos
                self.applyMetadataAndTagResults(results, nameToID: nameToID, refreshDerived: false)

                // Persist batch to SQLite asynchronously so next launch is 100x faster.
                let batchByID = Dictionary(uniqueKeysWithValues: batch.map { ($0.id, $0) })
                let toStore: [(photo: PhotoSet, entry: CachedPhotoMetadataEntry)] = results.compactMap { info in
                    guard let photo = batchByID[info.id] else { return nil }
                    let entry = CachedPhotoMetadataEntry(
                        metadata: info.metadata,
                        sidecarTags: Array(info.sidecarTags),
                        sidecarRating: info.sidecarRating,
                        sidecarPick: info.sidecarPick,
                        sidecarDescription: info.sidecarDescription
                    )
                    return (photo, entry)
                }
                Task.detached(priority: .background) {
                    cache.batchStore(toStore.compactMap { photo, entry in
                        guard let mediaURL = photo.preferredPreviewURL else { return nil }
                        return (mediaURL, Self.knownXmpURL(for: photo, knownXmpPaths: knownXmpPaths), entry)
                    })
                }

                let completed = cachedHits.count + range.upperBound
                self.exifLoadProgress = (completed: completed, total: sets.count)
                AppLogger.metadata.debug("Applied EXIF batch: \(completed)/\(sets.count) sets, peak outstanding reads: \(loaded.peakInFlight)")
            }
            self.exifLoadProgress = nil
            // Run a single derived refresh (re-sort/re-filter) once all EXIF is loaded
            // so visible thumbnails aren't cancelled & restarted 30+ times mid-load.
            self.updateGlobalCounts()
            self.updateDerivedState()
            AppLogger.metadata.info("Cached multi-pass metadata load complete: \(sets.count) sets processed")
        }
    }

    struct SidecarOnlyInfo: Sendable {
        let id: UUID
        let tags: Set<String>
        let rating: Int?
        let pick: Int?
        let description: String?
    }

    /// Pass 1: Fast parallel `.xmp` sidecar reader (no ImageIO/RAW opens).
    private static func loadSidecarsOnly(
        _ sets: [PhotoSet],
        xmpTagging: XMPTaggingService,
        knownXmpPaths: Set<String>? = nil
    ) async -> [SidecarOnlyInfo] {
        let candidates = knownXmpPaths == nil
            ? sets
            : sets.filter { hasPossibleXmpSidecar(for: $0, in: knownXmpPaths) }
        guard !candidates.isEmpty else { return [] }
        let maxConcurrency = 32
        return await withTaskGroup(of: SidecarOnlyInfo?.self) { group in
            var inFlight = 0
            var out: [SidecarOnlyInfo] = []
            for photo in candidates {
                if inFlight >= maxConcurrency {
                    if let item = await group.next(), let unwrapped = item {
                        out.append(unwrapped)
                    }
                    inFlight -= 1
                }
                inFlight += 1
                group.addTask {
                    let sidecar = xmpTagging.readSidecarData(from: photo)
                    if sidecar.tags.isEmpty && sidecar.rating == nil && sidecar.pick == nil && sidecar.description == nil {
                        return nil
                    }
                    return SidecarOnlyInfo(
                        id: photo.id,
                        tags: sidecar.tags,
                        rating: sidecar.rating,
                        pick: sidecar.pick,
                        description: sidecar.description
                    )
                }
            }
            for await item in group {
                if let unwrapped = item { out.append(unwrapped) }
            }
            return out
        }
    }

    private func applySidecarOnlyResults(_ results: [SidecarOnlyInfo]) {
        guard !results.isEmpty else { return }

        var allDiscoveredNames = Set<String>()
        for info in results {
            allDiscoveredNames.formUnion(info.tags)
        }
        if !allDiscoveredNames.isEmpty {
            tagStore.ensureTags(named: allDiscoveredNames)
        }
        let activeNameToID = Dictionary(
            tagStore.tags.map { ($0.name.lowercased(), $0.id) },
            uniquingKeysWith: { first, _ in first }
        )

        suppressDerivedUpdates = true
        var batchTags: [UUID: Set<UUID>] = [:]
        var updatedCaptions = self.photoCaptions
        var captionsChanged = false
        var updatedSets = self.photoSets
        var setsChanged = false

        for info in results {
            if !info.tags.isEmpty {
                let tagIDs = Set(info.tags.compactMap { activeNameToID[$0.lowercased()] })
                if !tagIDs.isEmpty {
                    batchTags[info.id] = tagIDs
                }
            }
            if let description = info.description, !description.isEmpty {
                updatedCaptions[info.id] = description
                captionsChanged = true
            }
            if let idx = photoSetIndex[info.id] {
                if updatedSets[idx].rating == nil, let rating = info.rating {
                    updatedSets[idx].rating = rating
                    setsChanged = true
                }
                if updatedSets[idx].pick == nil, let pick = info.pick {
                    updatedSets[idx].pick = pick
                    setsChanged = true
                }
            }
        }

        if !batchTags.isEmpty {
            tagStore.setTagsBatch(batchTags)
        }
        if captionsChanged {
            self.photoCaptions = updatedCaptions
        }
        if setsChanged {
            self.photoSets = updatedSets
        }
        suppressDerivedUpdates = false
        updateGlobalCounts()
        updateDerivedState()
    }

    /// Limit outstanding photo reads to leave capacity for visible thumbnails.
    static func loadBatchMetadataAndTags(
        _ batch: [PhotoSet],
        metadataReader: MetadataReader,
        xmpTagging: XMPTaggingService,
        decodingThumbnails: Bool = ThumbnailService.shared.activeDecodeCount > 0,
        preloadedSidecars: [UUID: SidecarOnlyInfo]? = nil
    ) async -> (photos: [LoadedPhotoInfo], peakInFlight: Int) {
        let maxConcurrency = decodingThumbnails ? 3 : min(10, max(4, ProcessInfo.processInfo.activeProcessorCount))
        AppLogger.metadata.debug("Loading metadata batch: \(batch.count) sets, concurrency cap: \(maxConcurrency)")
        return await withTaskGroup(of: LoadedPhotoInfo.self) { group in
            var peakInFlight = 0
            var out: [LoadedPhotoInfo] = []
            out.reserveCapacity(batch.count)
            for (index, photo) in batch.enumerated() {
                if index - out.count >= maxConcurrency, let result = await group.next() {
                    out.append(result)
                }
                peakInFlight = max(peakInFlight, index + 1 - out.count)
                group.addTask {
                    let metadata: MetadataSnapshot
                    if let url = photo.preferredPreviewURL {
                        metadata = metadataReader.metadata(for: url)
                    } else {
                        metadata = MetadataSnapshot()
                    }
                    let sidecar: (tags: Set<String>, rating: Int?, pick: Int?, description: String?)
                    if let preloadedSidecars {
                        if let cached = preloadedSidecars[photo.id] {
                            sidecar = (cached.tags, cached.rating, cached.pick, cached.description)
                        } else {
                            sidecar = ([], nil, nil, nil)
                        }
                    } else {
                        sidecar = xmpTagging.readSidecarData(from: photo)
                    }

                    var combinedTags = sidecar.tags
                    combinedTags.formUnion(metadata.keywords)

                    if metadata.keywords.isEmpty {
                        for file in photo.mediaFiles where file != photo.preferredPreviewURL {
                            let ext = file.pathExtension.lowercased()
                            if ext == "jpg" || ext == "jpeg" || FileExtension.heifLikeExtensions.contains(ext) {
                                let extra = metadataReader.metadata(for: file)
                                if !extra.keywords.isEmpty {
                                    combinedTags.formUnion(extra.keywords)
                                    break
                                }
                            }
                        }
                    }

                    let combinedDescription = sidecar.description ?? metadata.caption

                    return LoadedPhotoInfo(
                        id: photo.id,
                        metadata: metadata,
                        sidecarTags: combinedTags,
                        sidecarRating: sidecar.rating,
                        sidecarPick: sidecar.pick,
                        sidecarDescription: combinedDescription
                    )
                }
            }
            for await result in group { out.append(result) }
            return (out, peakInFlight)
        }
    }

    private func applyMetadataAndTagResults(
        _ results: [LoadedPhotoInfo],
        nameToID: [String: UUID],
        refreshDerived: Bool = true
    ) {
        guard !results.isEmpty else { return }
        
        // Ensure all discovered tag names from metadata and sidecars are registered in TagStore
        var allDiscoveredNames = Set<String>()
        for info in results {
            allDiscoveredNames.formUnion(info.sidecarTags)
        }
        
        tagStore.ensureTags(named: allDiscoveredNames)
        let activeNameToID = Dictionary(
            tagStore.tags.map { ($0.name.lowercased(), $0.id) },
            uniquingKeysWith: { first, _ in first }
        )

        suppressDerivedUpdates = true
        // Mutate `_photoMetadata` in place with a single `objectWillChange.send()`
        // per batch to avoid O(N^2/B) dictionary Copy-on-Write clones.
        _photoMetadata.reserveCapacity(_photoMetadata.count + results.count)
        var batchTags: [UUID: Set<UUID>] = [:]
        var batchCaptions: [UUID: String] = [:]
        var setMutations: [(index: Int, rating: Int?, pick: Int?)] = []

        for info in results {
            _photoMetadata[info.id] = info.metadata
            photoDateCache.removeValue(forKey: info.id)

            if !info.sidecarTags.isEmpty {
                let tagIDs = Set(info.sidecarTags.compactMap { activeNameToID[$0.lowercased()] })
                if !tagIDs.isEmpty {
                    batchTags[info.id] = tagIDs
                }
            }

            if let description = info.sidecarDescription, !description.isEmpty {
                batchCaptions[info.id] = description
            }

            if let idx = photoSetIndex[info.id] {
                let existing = photoSets[idx]
                let nextRating = (existing.rating == nil) ? (info.sidecarRating ?? info.metadata.rating) : nil
                let nextPick = (existing.pick == nil) ? (info.sidecarPick ?? info.metadata.pick) : nil
                if nextRating != nil || nextPick != nil {
                    setMutations.append((index: idx, rating: nextRating, pick: nextPick))
                }
            }
        }

        objectWillChange.send()
        self.recordEXIFFacets(from: results.lazy.map(\.metadata))
        if !batchTags.isEmpty {
            tagStore.setTagsBatch(batchTags)
        }
        if !batchCaptions.isEmpty {
            var mergedCaptions = self.photoCaptions
            for (id, caption) in batchCaptions {
                mergedCaptions[id] = caption
            }
            self.photoCaptions = mergedCaptions
        }
        if !setMutations.isEmpty {
            var updatedSets = self.photoSets
            for mutation in setMutations {
                if let rating = mutation.rating { updatedSets[mutation.index].rating = rating }
                if let pick = mutation.pick { updatedSets[mutation.index].pick = pick }
            }
            self.photoSets = updatedSets
        }
        suppressDerivedUpdates = false
        if refreshDerived {
            updateGlobalCounts()
            updateDerivedState()
        }
    }

    /// Compact value type used by `loadMetadataAndTags` to ferry per-photo
    /// results out of the task group without depending on the sidecar tuple
    /// type alias.
    struct LoadedPhotoInfo: Sendable {
        let id: UUID
        let metadata: MetadataSnapshot
        let sidecarTags: Set<String>
        let sidecarRating: Int?
        let sidecarPick: Int?
        let sidecarDescription: String?
    }
    
    func toggleFlagFilter(_ flag: Int) {
        if selectedFlags.contains(flag) {
            selectedFlags.remove(flag)
        } else {
            selectedFlags.insert(flag)
        }
    }

    func toggleRatingFilter(_ rating: Int) {
        if selectedRatings.contains(rating) {
            selectedRatings.remove(rating)
        } else {
            selectedRatings.insert(rating)
        }
    }

    // MARK: - Selection
    
    /// The photo set that the user last single-clicked (without shift). This
    /// is the anchor used for shift-click range selection and for showing the
    /// "active focus" highlight ring distinct from the broader selection.
    @Published var selectionAnchorID: PhotoSet.ID? = nil

    private func fileCount(for photoSet: PhotoSet) -> Int {
        photoSet.allFiles.count
    }

    private func setSingleSelectionState(_ newValue: Bool, at index: Int, id: PhotoSet.ID) {
        let oldValue = photoSets[index].isSelected
        guard oldValue != newValue else { return }
        isMutatingSelectionOnly = true
        photoSets[index].isSelected = newValue
        isMutatingSelectionOnly = false

        let deltaFiles = fileCount(for: photoSets[index])
        if newValue {
            cachedSelectedCount += 1
            cachedSelectedFileCount += deltaFiles
            if !cachedSelectedPhotoIDs.contains(id) {
                cachedSelectedPhotoIDs.append(id)
            }
        } else {
            cachedSelectedCount = max(0, cachedSelectedCount - 1)
            cachedSelectedFileCount = max(0, cachedSelectedFileCount - deltaFiles)
            cachedSelectedPhotoIDs.removeAll { $0 == id }
        }

        if let filteredIndex = filteredPhotoSetIndex[id],
           filteredIndex < filteredPhotoSets.count,
           filteredPhotoSets[filteredIndex].id == id {
            isMutatingFilteredInPlace = true
            filteredPhotoSets[filteredIndex].isSelected = newValue
            isMutatingFilteredInPlace = false
        } else if let filteredIndex = filteredPhotoSets.firstIndex(where: { $0.id == id }) {
            isMutatingFilteredInPlace = true
            filteredPhotoSets[filteredIndex].isSelected = newValue
            isMutatingFilteredInPlace = false
        }
    }

    private func applyBatchSelection(_ shouldSelect: (PhotoSet) -> Bool) {
        var updated = photoSets
        var selectedCount = 0
        var selectedFiles = 0
        var selectedIDs = Set<UUID>()
        var orderedSelectedIDs: [UUID] = []
        for i in updated.indices {
            let sel = shouldSelect(updated[i])
            updated[i].isSelected = sel
            if sel {
                selectedCount += 1
                selectedFiles += fileCount(for: updated[i])
                selectedIDs.insert(updated[i].id)
                orderedSelectedIDs.append(updated[i].id)
            }
        }
        isMutatingSelectionOnly = true
        photoSets = updated
        isMutatingSelectionOnly = false
        cachedSelectedCount = selectedCount
        cachedSelectedFileCount = selectedFiles
        cachedSelectedPhotoIDs = orderedSelectedIDs

        var updatedFiltered = filteredPhotoSets
        for i in updatedFiltered.indices {
            updatedFiltered[i].isSelected = selectedIDs.contains(updatedFiltered[i].id)
        }
        isMutatingFilteredInPlace = true
        filteredPhotoSets = updatedFiltered
        isMutatingFilteredInPlace = false
    }

    func focusPhoto(id: PhotoSet.ID) {
        if let idx = filteredPhotoSetIndex[id],
           idx < filteredPhotoSets.count,
           filteredPhotoSets[idx].id == id {
            focusedPhotoIndex = idx
        } else if let idx = filteredPhotoSets.firstIndex(where: { $0.id == id }) {
            focusedPhotoIndex = idx
        }
    }

    func focusAndSelectFromGrid(photoID: PhotoSet.ID, click: PhotoSetCell.MouseClick) {
        if let idx = filteredPhotoSetIndex[photoID],
           idx < filteredPhotoSets.count,
           filteredPhotoSets[idx].id == photoID {
            focusedPhotoIndex = idx
        } else if let idx = filteredPhotoSets.firstIndex(where: { $0.id == photoID }) {
            focusedPhotoIndex = idx
        }
        switch click {
        case .plain:
            replaceSelection(with: [photoID])
            selectionAnchorID = photoID
        case .shiftClick:
            selectRange(to: photoID, additive: false)
        case .commandClick:
            toggleSelection(for: photoID)
        }
    }

    func focusAndOpenInViewer(photoID: PhotoSet.ID) {
        if let idx = filteredPhotoSetIndex[photoID],
           idx < filteredPhotoSets.count,
           filteredPhotoSets[idx].id == photoID {
            focusedPhotoIndex = idx
        } else if let idx = filteredPhotoSets.firstIndex(where: { $0.id == photoID }) {
            focusedPhotoIndex = idx
        }
        openLargeImageViewer()
    }

    func toggleSelection(for id: PhotoSet.ID) {
        guard let index = photoSetIndex[id] else { return }
        setSingleSelectionState(!photoSets[index].isSelected, at: index, id: id)
        // Every toggle updates the anchor to this cell so a subsequent
        // shift-click extends from it.
        selectionAnchorID = id
    }

    func setSelection(_ isSelected: Bool, for id: PhotoSet.ID) {
        guard let index = photoSetIndex[id] else { return }
        setSingleSelectionState(isSelected, at: index, id: id)
    }

    /// Select every visible photo set between the anchor (or ``id`` if no
    /// anchor exists) and ``id``, inclusive. If the anchor is missing, the
    /// anchor is set to ``id`` and only that cell is selected.
    func selectRange(to id: PhotoSet.ID, additive: Bool = false) {
        let visibleIDs = filteredPhotoSets.map(\.id)
        guard let endIndex = visibleIDs.firstIndex(of: id) else {
            statusMessage = "Shift-click target not found in current view."
            return
        }

        let anchorID = selectionAnchorID ?? id
        guard let startIndex = visibleIDs.firstIndex(of: anchorID) else {
            // Anchor was lost (e.g., the anchor photo is filtered out).
            // Treat the current click as the new anchor.
            setSelection(true, for: id)
            selectionAnchorID = id
            statusMessage = "Set new selection anchor at \(filteredPhotoSets[endIndex].baseName)."
            return
        }

        let lower = min(startIndex, endIndex)
        let upper = max(startIndex, endIndex)
        let rangeIDs = Set(visibleIDs[lower...upper])

        if additive {
            applyBatchSelection { photoSet in
                photoSet.isSelected || rangeIDs.contains(photoSet.id)
            }
        } else {
            applyBatchSelection { photoSet in
                rangeIDs.contains(photoSet.id)
            }
        }

        let direction = startIndex < endIndex ? "forward" : "backward"
        statusMessage = "Selected \(rangeIDs.count) photo set\(rangeIDs.count == 1 ? "" : "s") in range (\(direction))."
    }

    /// O(K) incremental selection update for small deltas (e.g., plain grid
    /// clicks and clearSelection), falling back to `applyBatchSelection` above 256 items.
    private func applyIncrementalSelection(to newIDs: Set<UUID>) {
        let oldIDs = Set(cachedSelectedPhotoIDs)
        guard oldIDs.count + newIDs.count <= 256 else {
            applyBatchSelection { newIDs.contains($0.id) }
            return
        }
        let toDeselect = oldIDs.subtracting(newIDs)
        let toSelect = newIDs.subtracting(oldIDs)
        guard !toDeselect.isEmpty || !toSelect.isEmpty else { return }

        isMutatingSelectionOnly = true
        isMutatingFilteredInPlace = true

        var selectedCount = cachedSelectedCount
        var selectedFiles = cachedSelectedFileCount

        for id in toDeselect {
            guard let index = photoSetIndex[id], index < photoSets.count, photoSets[index].id == id else { continue }
            if photoSets[index].isSelected {
                photoSets[index].isSelected = false
                selectedCount = max(0, selectedCount - 1)
                selectedFiles = max(0, selectedFiles - fileCount(for: photoSets[index]))
            }
            if let fIdx = filteredPhotoSetIndex[id],
               fIdx < filteredPhotoSets.count,
               filteredPhotoSets[fIdx].id == id {
                filteredPhotoSets[fIdx].isSelected = false
            }
        }

        var nextSelectedSet = oldIDs
        nextSelectedSet.subtract(toDeselect)

        for id in toSelect {
            guard let index = photoSetIndex[id], index < photoSets.count, photoSets[index].id == id else { continue }
            if !photoSets[index].isSelected {
                photoSets[index].isSelected = true
                selectedCount += 1
                selectedFiles += fileCount(for: photoSets[index])
                nextSelectedSet.insert(id)
            }
            if let fIdx = filteredPhotoSetIndex[id],
               fIdx < filteredPhotoSets.count,
               filteredPhotoSets[fIdx].id == id {
                filteredPhotoSets[fIdx].isSelected = true
            }
        }

        isMutatingFilteredInPlace = false
        isMutatingSelectionOnly = false

        cachedSelectedCount = selectedCount
        cachedSelectedFileCount = selectedFiles
        if nextSelectedSet.isEmpty {
            cachedSelectedPhotoIDs.removeAll(keepingCapacity: true)
        } else {
            cachedSelectedPhotoIDs = cachedSelectedPhotoIDs.filter { nextSelectedSet.contains($0) }
            for id in toSelect where nextSelectedSet.contains(id) && !oldIDs.contains(id) {
                cachedSelectedPhotoIDs.append(id)
            }
        }
    }

    /// Replace the entire selection with the given IDs in one batch update.
    func replaceSelection(with ids: [PhotoSet.ID]) {
        applyIncrementalSelection(to: Set(ids))
    }

    /// Target photo sets for batch metadata operations: the current selection
    /// if non-empty, otherwise just the focused photo. Used so that pressing
    /// "1-5 / X / tag hotkey" applies to the user's selection automatically.
    var batchTargetPhotoSets: [PhotoSet] {
        let selected = selectedPhotoSets
        return selected.isEmpty ? (currentFocusedPhotoSet.map { [$0] } ?? []) : selected
    }
    
    // MARK: - Permanent Tags (Rating & Pick)

    func setRating(_ rating: Int?, for id: PhotoSet.ID) {
        setRating(rating, forIDs: [id])
    }

    /// Apply the same rating to every photo in ``ids``. Pass an empty array
    /// to no-op (used when no photo is in scope).
    func setRating(_ rating: Int?, forIDs ids: [PhotoSet.ID]) {
        let ids = ids.filter { canEdit($0) }
        guard !ids.isEmpty else { return }
        let before = captureState(for: ids)

        let ratingFilterActive = (isFilterPopoverEnabled && filterRatingActive) || !selectedRatings.isEmpty
        var targetItems: [(photo: PhotoSet, tags: Set<String>, metadata: MetadataSnapshot?)] = []
        targetItems.reserveCapacity(ids.count)

        if !ratingFilterActive {
            // Fast O(|ids|) in-place path: neither membership nor sort order of
            // `filteredPhotoSets` can change when no rating filter is active.
            isMutatingSelectionOnly = true
            isMutatingFilteredInPlace = true
            for id in ids {
                if let index = photoSetIndex[id] {
                    let oldBucket = photoSets[index].rating ?? 0
                    let newBucket = rating ?? 0
                    if oldBucket != newBucket {
                        if oldBucket >= 0 && oldBucket <= 5 {
                            cachedRatingCounts[oldBucket] = max(0, (cachedRatingCounts[oldBucket] ?? 0) - 1)
                        }
                        if newBucket >= 0 && newBucket <= 5 {
                            cachedRatingCounts[newBucket, default: 0] += 1
                        }
                    }
                    photoSets[index].rating = rating
                    if let fIdx = filteredPhotoSetIndex[id],
                       fIdx < filteredPhotoSets.count,
                       filteredPhotoSets[fIdx].id == id {
                        filteredPhotoSets[fIdx].rating = rating
                    }
                    let photo = photoSets[index]
                    let tags = Set(tagStore.assignedTags(for: id).map(\.name))
                    targetItems.append((photo, tags, photoMetadata[id]))
                }
            }
            isMutatingFilteredInPlace = false
            isMutatingSelectionOnly = false
        } else {
            var updated = photoSets
            for id in ids {
                if let index = photoSetIndex[id] {
                    updated[index].rating = rating
                    let photo = updated[index]
                    let tags = Set(tagStore.assignedTags(for: id).map(\.name))
                    targetItems.append((photo, tags, photoMetadata[id]))
                }
            }
            photoSets = updated
        }

        if let rating {
            statusMessage = "Rated \(ids.count) photo set\(ids.count == 1 ? "" : "s") ★\(rating)."
        } else {
            statusMessage = "Cleared rating on \(ids.count) photo set\(ids.count == 1 ? "" : "s")."
        }

        registerUndo(beforeStates: before, actionName: "Rating")

        let itemsToWrite = targetItems
        let captionsSnapshot: [UUID: String] = Dictionary(
            uniqueKeysWithValues: ids.compactMap { id in photoCaptions[id].map { (id, $0) } }
        )
        let reader = metadataReader
        let cache = sqliteCache
        let previousTask = tagTask
        tagTask = Task { @MainActor [weak self, xmpTagging] in
            _ = await previousTask?.result
            let errorText: String? = await Task.detached(priority: .utility) {
                let err = await Self.runParallelXMPWrites(items: itemsToWrite) { item in
                    let snapshot = item.metadata ?? (item.photo.preferredPreviewURL.map { reader.metadata(for: $0) } ?? MetadataSnapshot())
                    do {
                        try xmpTagging.updatePermanentTags(
                            rating: rating,
                            pick: item.photo.pick,
                            for: item.photo,
                            tagNames: item.tags,
                            metadata: snapshot
                        )
                        return nil
                    } catch {
                        return "Failed to write rating: \(error.localizedDescription)"
                    }
                }
                if err == nil {
                    Self.refreshSQLiteCacheAfterXMPWrite(items: itemsToWrite.compactMap { item in
                        guard let meta = item.metadata else { return nil }
                        return (
                            photo: item.photo,
                            entry: CachedPhotoMetadataEntry(
                                metadata: meta,
                                sidecarTags: Array(item.tags),
                                sidecarRating: rating,
                                sidecarPick: item.photo.pick,
                                sidecarDescription: captionsSnapshot[item.photo.id]
                            )
                        )
                    }, cache: cache)
                }
                return err
            }.value
            if let errorText {
                self?.errorMessage = errorText
            }
        }
    }

    func setPick(_ pick: Int?, for id: PhotoSet.ID) {
        setPick(pick, forIDs: [id])
    }

    /// Apply the same pick flag to every photo in ``ids``.
    func setPick(_ pick: Int?, forIDs ids: [PhotoSet.ID]) {
        let ids = ids.filter { canEdit($0) }
        guard !ids.isEmpty else { return }
        let before = captureState(for: ids)

        let flagFilterActive = (isFilterPopoverEnabled && filterFlagActive) || !selectedFlags.isEmpty
        let crossesRejectVisibility = (pick == -1) || ids.contains { id in
            guard let index = photoSetIndex[id] else { return false }
            return photoSets[index].pick == -1
        }

        var targetItems: [(photo: PhotoSet, tags: Set<String>, metadata: MetadataSnapshot?)] = []
        targetItems.reserveCapacity(ids.count)

        if !flagFilterActive && !crossesRejectVisibility {
            // Fast O(|ids|) in-place path for flagging / unflagging non-rejected photos.
            isMutatingSelectionOnly = true
            isMutatingFilteredInPlace = true
            for id in ids {
                if let index = photoSetIndex[id] {
                    let oldPick = photoSets[index].pick ?? 0
                    let newPick = pick ?? 0
                    if oldPick != newPick {
                        cachedFlagCounts[oldPick] = max(0, (cachedFlagCounts[oldPick] ?? 0) - 1)
                        cachedFlagCounts[newPick, default: 0] += 1
                    }
                    photoSets[index].pick = pick
                    if let fIdx = filteredPhotoSetIndex[id],
                       fIdx < filteredPhotoSets.count,
                       filteredPhotoSets[fIdx].id == id {
                        filteredPhotoSets[fIdx].pick = pick
                    }
                    let photo = photoSets[index]
                    let tags = Set(tagStore.assignedTags(for: id).map(\.name))
                    targetItems.append((photo, tags, photoMetadata[id]))
                }
            }
            isMutatingFilteredInPlace = false
            isMutatingSelectionOnly = false
        } else if !flagFilterActive && pick == -1 {
            // Fast path for rejecting photos in the default view: update picks and
            // flag counts in place, then remove rejected IDs from `filteredPhotoSets`
            // without triggering an O(N log N) full filter+sort pass.
            let rejectIDSet = Set(ids)
            isMutatingSelectionOnly = true
            for id in ids {
                if let index = photoSetIndex[id] {
                    let oldPick = photoSets[index].pick ?? 0
                    if oldPick != -1 {
                        cachedFlagCounts[oldPick] = max(0, (cachedFlagCounts[oldPick] ?? 0) - 1)
                        cachedFlagCounts[-1, default: 0] += 1
                    }
                    photoSets[index].pick = -1
                    let photo = photoSets[index]
                    let tags = Set(tagStore.assignedTags(for: id).map(\.name))
                    targetItems.append((photo, tags, photoMetadata[id]))
                }
            }
            isMutatingSelectionOnly = false
            photoLibraryRevision &+= 1
            var remaining = filteredPhotoSets
            let beforeCount = remaining.count
            remaining.removeAll { rejectIDSet.contains($0.id) }
            if remaining.count != beforeCount {
                filteredPhotoSets = remaining
                let clamped = remaining.isEmpty ? 0 : max(0, min(focusedPhotoIndex, remaining.count - 1))
                if focusedPhotoIndex != clamped {
                    focusedPhotoIndex = clamped
                }
                refreshNearFocusedIds(for: remaining, focusedIndex: clamped)
            }
            derivedStateDirty = false
        } else {
            var updated = photoSets
            for id in ids {
                if let index = photoSetIndex[id] {
                    updated[index].pick = pick
                    let photo = updated[index]
                    let tags = Set(tagStore.assignedTags(for: id).map(\.name))
                    targetItems.append((photo, tags, photoMetadata[id]))
                }
            }
            photoSets = updated
        }

        if let pick {
            statusMessage = "Set pick flag (\(pick)) on \(ids.count) photo set\(ids.count == 1 ? "" : "s")."
        } else {
            statusMessage = "Cleared pick flag on \(ids.count) photo set\(ids.count == 1 ? "" : "s")."
        }

        registerUndo(beforeStates: before, actionName: "Pick Flag")

        let itemsToWrite = targetItems
        let captionsSnapshot: [UUID: String] = Dictionary(
            uniqueKeysWithValues: ids.compactMap { id in photoCaptions[id].map { (id, $0) } }
        )
        let reader = metadataReader
        let cache = sqliteCache
        let previousTask = tagTask
        tagTask = Task { @MainActor [weak self, xmpTagging] in
            _ = await previousTask?.result
            let errorText: String? = await Task.detached(priority: .utility) {
                let err = await Self.runParallelXMPWrites(items: itemsToWrite) { item in
                    let snapshot = item.metadata ?? (item.photo.preferredPreviewURL.map { reader.metadata(for: $0) } ?? MetadataSnapshot())
                    do {
                        try xmpTagging.updatePermanentTags(
                            rating: item.photo.rating,
                            pick: pick,
                            for: item.photo,
                            tagNames: item.tags,
                            metadata: snapshot
                        )
                        return nil
                    } catch {
                        return "Failed to write pick flag: \(error.localizedDescription)"
                    }
                }
                if err == nil {
                    Self.refreshSQLiteCacheAfterXMPWrite(items: itemsToWrite.compactMap { item in
                        guard let meta = item.metadata else { return nil }
                        return (
                            photo: item.photo,
                            entry: CachedPhotoMetadataEntry(
                                metadata: meta,
                                sidecarTags: Array(item.tags),
                                sidecarRating: item.photo.rating,
                                sidecarPick: pick,
                                sidecarDescription: captionsSnapshot[item.photo.id]
                            )
                        )
                    }, cache: cache)
                }
                return err
            }.value
            if let errorText {
                self?.errorMessage = errorText
            }
        }
    }

    nonisolated private static func refreshSQLiteCacheAfterXMPWrite(
        items: [(photo: PhotoSet, entry: CachedPhotoMetadataEntry)],
        cache: SQLiteMetadataCache = .shared
    ) {
        guard !items.isEmpty else { return }
        let rows: [(mediaURL: URL, xmpURL: URL?, entry: CachedPhotoMetadataEntry)] = items.compactMap { photo, entry in
            guard let mediaURL = photo.preferredPreviewURL else { return nil }
            return (mediaURL, XMPTaggingService.xmpSidecarURLs(for: photo).first, entry)
        }
        guard !rows.isEmpty else { return }
        cache.batchStore(rows)
    }

    nonisolated private static func runParallelXMPWrites<T: Sendable>(
        items: [T],
        maxConcurrency: Int = 12,
        body: @Sendable @escaping (T) -> String?
    ) async -> String? {
        guard !items.isEmpty else { return nil }
        if items.count == 1 {
            return body(items[0])
        }
        return await withTaskGroup(of: String?.self) { group in
            var inFlight = 0
            var firstError: String? = nil
            for item in items {
                if inFlight >= maxConcurrency {
                    if let maybeErr = await group.next(), let err = maybeErr, firstError == nil {
                        firstError = err
                    }
                    inFlight -= 1
                }
                inFlight += 1
                group.addTask {
                    body(item)
                }
            }
            for await maybeErr in group {
                if let err = maybeErr, firstError == nil {
                    firstError = err
                }
            }
            return firstError
        }
    }

    // MARK: - Undo/Redo Helper Functions

    private func captureState(for ids: [PhotoSet.ID]) -> [CullingState] {
        return ids.compactMap { id -> CullingState? in
            guard let index = photoSetIndex[id] else { return nil }
            let photo = photoSets[index]
            let tagIDs = tagStore.assignedTagIDs(for: id)
            return CullingState(photoSetID: id, rating: photo.rating, pick: photo.pick, tagIDs: tagIDs)
        }
    }

    private func registerUndo(beforeStates: [CullingState], actionName: String) {
        undoManager.registerUndo(beforeStates: beforeStates)
    }

    func clearCullingEdits(forIDs ids: [PhotoSet.ID]) {
        let ids = ids.filter { canEdit($0) }
        guard !ids.isEmpty else { return }
        let before = captureState(for: ids)
        registerUndo(beforeStates: before, actionName: "Clear Rating, Pick and Tags")
        restoreState(before.map {
            CullingState(photoSetID: $0.photoSetID, rating: nil, pick: 0, tagIDs: [])
        })
    }

    private func restoreState(_ states: [CullingState]) {
        var updated = photoSets
        var batchTags: [UUID: Set<UUID>] = [:]
        batchTags.reserveCapacity(states.count)
        for state in states {
            if let index = photoSetIndex[state.photoSetID] {
                updated[index].rating = state.rating
                updated[index].pick = state.pick
                batchTags[state.photoSetID] = state.tagIDs
            }
        }
        if !batchTags.isEmpty {
            tagStore.setTagsBatch(batchTags)
        }
        photoSets = updated
        updateDerivedState()

        struct RestoreWriteItem: Sendable {
            let photo: PhotoSet
            let tagNames: Set<String>
            let hasTags: Bool
            let metadata: MetadataSnapshot?
            let caption: String?
        }
        let targets = states.compactMap { state -> RestoreWriteItem? in
            guard let index = photoSetIndex[state.photoSetID] else { return nil }
            let photo = photoSets[index]
            let names = Set(state.tagIDs.compactMap { tagStore.tag(id: $0)?.name })
            return RestoreWriteItem(
                photo: photo,
                tagNames: names,
                hasTags: !state.tagIDs.isEmpty,
                metadata: photoMetadata[photo.id],
                caption: photoCaptions[photo.id]
            )
        }

        let reader = metadataReader
        let cache = sqliteCache
        let previousTask = tagTask
        tagTask = Task { @MainActor [weak self, xmpTagging] in
            _ = await previousTask?.result
            let errorText: String? = await Task.detached(priority: .utility) {
                let err = await Self.runParallelXMPWrites(items: targets) { target in
                    let snapshot = target.metadata ?? (target.photo.preferredPreviewURL.map { reader.metadata(for: $0) } ?? MetadataSnapshot())
                    do {
                        try xmpTagging.updatePermanentTags(
                            rating: target.photo.rating,
                            pick: target.photo.pick,
                            for: target.photo,
                            tagNames: target.tagNames,
                            metadata: snapshot
                        )
                        if !target.hasTags {
                            try xmpTagging.clear(for: target.photo)
                        } else {
                            try xmpTagging.applyTagNames(target.tagNames, to: target.photo, metadata: snapshot)
                        }
                        return nil
                    } catch {
                        return "Failed to sync XMP on undo/redo: \(error.localizedDescription)"
                    }
                }
                if err == nil {
                    Self.refreshSQLiteCacheAfterXMPWrite(items: targets.compactMap { target in
                        guard let meta = target.metadata else { return nil }
                        return (
                            photo: target.photo,
                            entry: CachedPhotoMetadataEntry(
                                metadata: meta,
                                sidecarTags: target.hasTags ? Array(target.tagNames) : [],
                                sidecarRating: target.photo.rating,
                                sidecarPick: target.photo.pick,
                                sidecarDescription: target.caption
                            )
                        )
                    }, cache: cache)
                }
                return err
            }.value
            if let errorText {
                self?.errorMessage = errorText
            }
        }
    }

    var canUndo: Bool { !isApplyingPeople && undoManager.canUndo }
    var canRedo: Bool { !isApplyingPeople && undoManager.canRedo }

    func undo() {
        guard !isApplyingPeople else { return }
        guard let before = undoManager.popUndo(pushingRedo: { ids in captureState(for: ids) }) else {
            statusMessage = "Nothing to undo."
            return
        }
        restoreState(before)
        statusMessage = "Undid last culling change."
        triggerHapticFeedback(for: .flag)
    }

    func redo() {
        guard !isApplyingPeople else { return }
        guard let after = undoManager.popRedo(pushingUndo: { ids in captureState(for: ids) }) else {
            statusMessage = "Nothing to redo."
            return
        }
        restoreState(after)
        statusMessage = "Redid last culling change."
        triggerHapticFeedback(for: .flag)
    }

    enum CullingAction {
        case flag, reject, rating
    }

    func triggerHapticFeedback(for action: CullingAction = .flag) {
        let prefs = preferences
        #if os(macOS)
        let profile: HapticProfile
        switch action {
        case .flag: profile = prefs.hapticProfileFlag
        case .reject: profile = prefs.hapticProfileReject
        case .rating: profile = prefs.hapticProfileRating
        }
        HapticFeedbackManager.shared.performHaptic(profile)

        if prefs.autoAdvanceSoundEnabled {
            NSSound.beep()
        }
        #endif
    }

    func setStatusMessage(_ message: String) {
        self.statusMessage = message
    }

    func advanceToNext() {
        guard focusedPhotoIndex < filteredPhotoSets.count - 1 else { return }
        focusedPhotoIndex += 1
    }

    /// Clear pick flag on every photo in the current selection (or focused
    /// photo if nothing is selected). Bound to the "U" hotkey.
    func clearPickFlagOnSelection() {
        let ids = batchTargetPhotoSets.map(\.id)
        guard !ids.isEmpty else { return }
        setPick(0, forIDs: ids)
    }

    /// Reject the given photo and, if it is the currently focused one,
    /// advance ``focusedPhotoIndex`` to the next visible photo so culling
    /// flows continue smoothly. Rejected photos are filtered out of the
    /// default view (see ``updateDerivedState``) and only reappear when
    /// the user selects the "Rejected" filter in the sidebar.
    func rejectAndAdvance(for id: PhotoSet.ID) {
        guard canEdit(id) else { return }
        // Snapshot the visible position *before* mutating pick, because
        // setPick removes rejected photos from filteredPhotoSets.
        let priorIndex: Int?
        if let idx = filteredPhotoSetIndex[id],
           idx < filteredPhotoSets.count,
           filteredPhotoSets[idx].id == id {
            priorIndex = idx
        } else {
            priorIndex = filteredPhotoSets.firstIndex(where: { $0.id == id })
        }

        setPick(-1, for: id)
        // If setPick took the slow path (e.g. a flag filter is active), flush the
        // queued derived update synchronously now before advancing focus.
        if derivedStateDirty {
            updateDerivedState()
        }
        triggerHapticFeedback()

        guard speedCullingEnabled else { return }

        guard !filteredPhotoSets.isEmpty else { return }
        guard let currentIndex = priorIndex else { return }
        // The rejected photo is now hidden, so the photo at the same
        // index in the refreshed list is the next visible one.
        if currentIndex < filteredPhotoSets.count {
            focusedPhotoIndex = currentIndex
        } else {
            focusedPhotoIndex = filteredPhotoSets.count - 1
        }
    }
    
    func selectVisiblePhotoSets() {
        let visibleIDs = Set(filteredPhotoSets.map(\.id))
        applyBatchSelection { photoSet in
            photoSet.isSelected || visibleIDs.contains(photoSet.id)
        }
    }
    
    func clearSelection() {
        applyIncrementalSelection(to: [])
        self.selectionAnchorID = nil
    }

    // MARK: - Tag pack management

    /// Snapshot the currently-active tags into the outgoing pack's saved
    /// state, then load the incoming pack's state into the live tag
    /// store. Each pack has its own persistent state, so the user can
    /// edit Wedding, switch to Cars, then come back to Wedding and find
    /// their edits.
    func switchTagPack(id: String) {
        let incomingID = id
        let outgoingID = packLibrary.activePackID

        if incomingID == outgoingID { return }

        if let outgoing = packLibrary.state(for: outgoingID) {
            packLibrary.snapshotActivePack(from: tagStore, packID: outgoing.id)
            _ = outgoing
        }

        packLibrary.activePackID = incomingID
        packLibrary.applyPack(incomingID, to: tagStore)

        if let pack = packLibrary.state(for: incomingID) {
            statusMessage = "Switched to \(pack.name) tag pack."
        }
    }

    func switchTagPack(_ template: TagPackTemplate) {
        switchTagPack(id: template.id)
    }

    /// The currently active tag pack state. Falls back to the default
    /// template's factory state if the persisted id is unknown.
    var activeTagPack: TagPackState {
        packLibrary.activePack
    }

    // MARK: - Custom pack management (UI-facing wrappers)

    /// Create a new user pack. If `basedOnTemplateID` is provided, the
    /// new pack starts with that template's categories and tags. Otherwise
    /// it starts empty.
    @discardableResult
    func createPack(named name: String,
                    basedOnTemplateID: String? = nil,
                    copyFromPackID: String? = nil,
                    systemImage: String? = nil,
                    accentColor: String? = nil) -> TagPackState? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let newID = makeUniquePackID(basedOn: trimmed)

        var state: TagPackState
        if let fromID = copyFromPackID, let original = packLibrary.state(for: fromID) {
            state = TagPackState(
                id: newID,
                name: trimmed,
                tagline: original.tagline,
                systemImage: systemImage ?? original.systemImage,
                accentColor: accentColor ?? original.accentColor,
                isBuiltIn: false,
                categories: original.categories,
                tags: original.tags
            )
        } else if let templateID = basedOnTemplateID,
                  let template = TagPackTemplate.template(id: templateID) {
            state = TagPackState(
                id: newID,
                name: trimmed,
                tagline: template.tagline,
                systemImage: systemImage ?? template.systemImage,
                accentColor: accentColor ?? template.accentColor,
                isBuiltIn: false,
                categories: template.categories.map { TagPackState.CategoryEntry(name: $0) },
                tags: template.tags.map {
                    TagPackState.TagEntry(category: $0.category, name: $0.name,
                                          hotkey: $0.hotkey, colorHex: $0.colorHex)
                }
            )
        } else {
            state = TagPackState.empty(id: newID, name: trimmed)
            if systemImage != nil || accentColor != nil {
                state.systemImage = systemImage ?? state.systemImage
                state.accentColor = accentColor ?? state.accentColor
            }
        }
        packLibrary.upsert(state)
        return state
    }

    func renamePack(id: String, to newName: String) {
        packLibrary.renamePack(id: id, to: newName)
    }

    func restylePack(id: String, systemImage: String, accentColor: String) {
        packLibrary.restylePack(id: id, systemImage: systemImage, accentColor: accentColor)
    }

    func resetPack(id: String) {
        // Snapshot the current edits first so the user doesn't lose work
        // for the *other* packs they might want to revisit.
        if id == packLibrary.activePackID {
            packLibrary.snapshotActivePack(from: tagStore, packID: id)
        }
        packLibrary.resetPack(id: id)
        if id == packLibrary.activePackID {
            packLibrary.applyPack(id, to: tagStore)
        }
        statusMessage = "Reset \(packLibrary.state(for: id)?.name ?? id)."
    }

    func duplicatePack(id: String, newName: String) -> TagPackState? {
        packLibrary.duplicatePack(id: id, newName: newName)
    }

    func deletePack(id: String) {
        guard !packLibrary.isBuiltIn(id) else { return }
        // If the user deletes the active pack, switch to the default first
        // so we always have something loaded.
        if id == packLibrary.activePackID {
            let fallback = TagPackTemplate.defaultTemplateID
            packLibrary.snapshotActivePack(from: tagStore, packID: id)
            packLibrary.activePackID = fallback
            packLibrary.applyPack(fallback, to: tagStore)
        }
        packLibrary.deletePack(id: id)
    }

    /// Persist the user's current edits to the tags into the active pack's
    /// saved state. Called automatically after tag/category mutations when
    /// the live tags differ from the last snapshot.
    func syncActivePackFromStore() {
        let id = packLibrary.activePackID
        packLibrary.snapshotActivePack(from: tagStore, packID: id)
    }

    // MARK: - Import / Export

    /// Prompt the user for a destination file and write the pack as a
    /// JSON document the user can share or back up.
    func exportPack(id: String) {
        guard let state = packLibrary.state(for: id) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.tagPack]
        panel.nameFieldStringValue = "\(state.name).tagpack.json"
        panel.canCreateDirectories = true
        panel.title = "Export Tag Pack"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try state.encodedForExport().write(to: url, options: .atomic)
            statusMessage = "Exported \(state.name) to \(url.lastPathComponent)."
        } catch {
            self.errorMessage = "Couldn't export pack: \(error.localizedDescription)"
        }
    }

    /// Prompt the user for a `.tagpack.json` file and add it as a new
    /// user pack.
    func importPack() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.tagPack]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.title = "Import Tag Pack"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let incoming = try TagPackState.decodedFromImport(data)
            let stored = packLibrary.importPack(incoming)
            statusMessage = "Imported \(stored.name)."
        } catch {
            self.errorMessage = "Couldn't import pack: \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func makeUniquePackID(basedOn name: String) -> String {
        let slug = name
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = slug.isEmpty ? "pack" : slug
        var candidate = "user-" + base
        var counter = 2
        while packLibrary.packs.contains(where: { $0.id == candidate }) {
            candidate = "user-\(base)-\(counter)"
            counter += 1
        }
        return candidate
    }

    // MARK: - Sidebar filter state

    @Published var isSidebarHidden: Bool = false

    var activeFilterCount: Int {
        var count = selectedTagFilters.count
            + (selectedSubfolderFilter == nil ? 0 : 1)
        
        if isFilterPopoverEnabled {
            if filterEditedActive { count += 1 }
            if filterRawActive { count += 1 }
            if filterRatingActive { count += 1 }
            if filterFlagActive { count += 1 }
            if filterNameActive && !nameFilterQuery.isEmpty { count += 1 }
            if filterDateActive { count += 1 }
            if filterCameraActive && !filterCameraModel.isEmpty { count += 1 }
            if filterLensActive && !filterLensModel.isEmpty { count += 1 }
            if filterFocalLengthActive && filterFocalLength != .all { count += 1 }
        }
        return count
    }

    func resetFilterPopover() {
        filterEditedActive = false
        filterEdited = .include
        filterRawActive = false
        filterRaw = .include
        filterRatingActive = false
        filterRatingValue = 0
        filterRatingCondition = .equalTo
        filterFlagActive = false
        filterFlag = .all
        filterNameActive = false
        nameFilterQuery = ""
        nameFilterCondition = .contains
        filterDateActive = false
        filterStartDate = Date()
        filterEndDate = Date()
        filterCameraActive = false
        filterCameraModel = ""
        filterLensActive = false
        filterLensModel = ""
        filterFocalLengthActive = false
        filterFocalLength = .all
    }

    func clearAllFilters() {
        selectedTagFilters.removeAll()
        selectedSubfolderFilter = nil
        searchText = ""
        resetFilterPopover()
    }


    // MARK: - Large image viewer navigation
    
    func openLargeImageViewer() {
        guard !filteredPhotoSets.isEmpty else {
            errorMessage = "Load a photoshoot before opening the viewer."
            return
        }
        let count = filteredPhotoSets.count
        if focusedPhotoIndex < 0 || focusedPhotoIndex >= count {
            focusedPhotoIndex = 0
        }
        isLargeImageViewerOpen = true
        currentTagCategoryID = tagStore.categories.first?.id
        statusMessage = "Viewer mode — use ←/→ to navigate, hotkeys to tag, Esc to close."
        // Defer neighbor preloading slightly so the focused photo gets 100% of disk/CPU
        // bandwidth first and opens instantaneously.
        let targetIndex = focusedPhotoIndex
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard let self, self.isLargeImageViewerOpen, self.focusedPhotoIndex == targetIndex else { return }
            self.preloadNeighbors(around: targetIndex)
        }
    }
    
    func closeLargeImageViewer() {
        isLargeImageViewerOpen = false
        flushDeferredGlobalCountsIfNeeded()
        statusMessage = "Exited viewer mode."
    }

    private func scheduleDeferredGlobalCounts() {
        needsDeferredGlobalCounts = true
        deferredGlobalCountsTask?.cancel()
        deferredGlobalCountsTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.flushDeferredGlobalCountsIfNeeded()
        }
    }

    private func flushDeferredGlobalCountsIfNeeded() {
        deferredGlobalCountsTask?.cancel()
        deferredGlobalCountsTask = nil
        guard needsDeferredGlobalCounts else { return }
        needsDeferredGlobalCounts = false
        updateGlobalCounts()
    }
    
    private var lastNavDirection: Int = 1

    func navigateFocusedPhoto(delta: Int) {
        let count = filteredPhotoSets.count
        guard count > 0 else { return }
        if delta != 0 { lastNavDirection = delta > 0 ? 1 : -1 }
        focusedPhotoIndex = max(0, min(count - 1, focusedPhotoIndex + delta))
    }
    
    func preloadNeighbors(around index: Int) {
        // Skip preloading during active grid scroll so decode tasks don't
        // compete with the currently-visible cells for I/O bandwidth.
        guard !ScrollStateObserver.shared.isScrolling else { return }
        let sets = filteredPhotoSets
        guard !sets.isEmpty else { return }

        // Directional lookahead ring buffer: bias 3 frames ahead in the active
        // culling direction + 1 frame behind so holding → / ← flips at 0 ms.
        let dir = lastNavDirection
        let neighbors = isLargeImageViewerOpen
            ? [index + dir, index + dir * 2, index - dir, index + dir * 3]
            : [index + dir, index - dir]
        for neighborIndex in neighbors {
            if neighborIndex >= 0 && neighborIndex < sets.count {
                let neighborSet = sets[neighborIndex]
                let preloadURL = isLargeImageViewerOpen
                    ? (activeViewerURL(for: neighborSet) ?? neighborSet.preferredPreviewURL)
                    : neighborSet.preferredPreviewURL
                if let url = preloadURL {
                    LargeImageLoader.preload(url: url)
                    if isLargeImageViewerOpen && visionSuggestionsCache[neighborSet.id] == nil && preferences.autoTaggingEnabled {
                        Task { @MainActor [weak self] in
                            guard let self, self.visionSuggestionsCache[neighborSet.id] == nil else { return }
                            let mlSuggestions = await AutoTagEngine.shared.visionSuggestions(for: url)
                            self.visionSuggestionsCache[neighborSet.id] = mlSuggestions
                        }
                    }
                }
            }
        }
    }
    
    func cycleCurrentCategory(direction: Int) {
        guard !tagStore.categories.isEmpty else { return }
        
        let cats = tagStore.categories
        guard let index = cats.firstIndex(where: { $0.id == (currentTagCategoryID ?? UUID()) }) else {
            currentTagCategoryID = cats.first?.id
            return
        }
        let next = (index + direction + cats.count) % cats.count
        currentTagCategoryID = cats[next].id
    }
    
    // MARK: - Tag application (focused photo, no auto-advance)
    
    func applyTagToFocusedPhoto(_ tag: CustomTag) {
        guard let photo = currentFocusedPhotoSet else { return }
        applyTag(tag, toPhotoSets: [photo])
    }

    /// Apply a tag to one or more photo sets with selection-aware toggle
    /// semantics: if any photo in ``photos`` lacks the tag, it is added to
    /// every photo that lacks it; if all photos already have the tag, it is
    /// removed from every photo.
    func applyTag(_ tag: CustomTag, toPhotoSets photos: [PhotoSet]) {
        let photos = photos.filter { canEdit($0.id) }
        guard !photos.isEmpty else { return }
        let ids = photos.map(\.id)
        let before = captureState(for: ids)
        let tagID = tag.id

        // Snapshot whether each target already has the tag, then mutate the
        // store synchronously in one pass so we don't repeatedly hit
        // tagStore.assignedTagIDs(for:) inside a hot loop.
        var targets: [(photo: PhotoSet, hasTag: Bool)] = []
        targets.reserveCapacity(photos.count)
        var anyMissing = false
        for photo in photos {
            let hasTag = tagStore.assignedTagIDs(for: photo.id).contains(tagID)
            if !hasTag { anyMissing = true }
            targets.append((photo, hasTag))
        }

        if anyMissing {
            var batch: [(photo: PhotoSet, tagIDs: Set<UUID>, remove: Bool)] = []
            batch.reserveCapacity(targets.count)
            for entry in targets where !entry.hasTag {
                let current = tagStore.assignedTagIDs(for: entry.photo.id)
                batch.append((entry.photo, current.union([tagID]), false))
            }
            commitTagChanges(batch)
            statusMessage = "Applied \(tag.name) to \(photos.count) photo set\(photos.count == 1 ? "" : "s")."
        } else {
            var batch: [(photo: PhotoSet, tagIDs: Set<UUID>, remove: Bool)] = []
            batch.reserveCapacity(targets.count)
            for entry in targets {
                let current = tagStore.assignedTagIDs(for: entry.photo.id).subtracting([tagID])
                batch.append((entry.photo, current, current.isEmpty))
            }
            commitTagChanges(batch)
            if photos.count == 1 {
                statusMessage = "Removed \(tag.name) from \(photos[0].baseName)."
            } else {
                statusMessage = "Removed \(tag.name) from \(photos.count) photo sets."
            }
        }

        registerUndo(beforeStates: before, actionName: "Apply Tag")
    }

    @Published private(set) var copiedTagIDs: [UUID] = []

    /// Copy the assigned tags from a specific photo (or the currently focused /
    /// first selected photo if `photo` is nil).
    @discardableResult
    func copyTags(from photo: PhotoSet? = nil) -> Int {
        guard let source = photo ?? currentFocusedPhotoSet ?? selectedPhotoSets.first else {
            statusMessage = "Select a photo to copy tags from."
            return 0
        }
        let assigned = tagStore.assignedTags(for: source.id)
        copiedTagIDs = assigned.map(\.id)
        if copiedTagIDs.isEmpty {
            statusMessage = "\(source.baseName) has no tags to copy."
        } else {
            let text = "Copied \(copiedTagIDs.count) \(copiedTagIDs.count == 1 ? "tag" : "tags") from \(source.baseName)"
            statusMessage = text
            if isLargeImageViewerOpen {
                showCullingToast(icon: "tag.fill", text: text, isPositive: true)
            }
        }
        return copiedTagIDs.count
    }

    /// Paste `copiedTagIDs` onto `targets` (or the current selection / focused
    /// photo if `targets` is nil). Only writes XMP sidecars for photos whose
    /// tag set actually changes, and records a single grouped undo step.
    @discardableResult
    func pasteTags(to targets: [PhotoSet]? = nil) -> Int {
        let validTagIDs = Set(copiedTagIDs.filter { id in
            tagStore.tags.contains(where: { $0.id == id })
        })
        guard !validTagIDs.isEmpty else {
            statusMessage = "No copied tags to paste."
            return 0
        }

        let photos = (targets ?? batchTargetPhotoSets).filter { canEdit($0.id) }
        guard !photos.isEmpty else {
            statusMessage = "Select at least one photo to paste tags."
            return 0
        }

        var beforeStates: [CullingState] = []
        var batch: [(photo: PhotoSet, tagIDs: Set<UUID>, remove: Bool)] = []

        for photo in photos {
            let current = tagStore.assignedTagIDs(for: photo.id)
            let merged = current.union(validTagIDs)
            guard merged != current else { continue }
            beforeStates.append(CullingState(
                photoSetID: photo.id,
                rating: photo.rating,
                pick: photo.pick,
                tagIDs: current
            ))
            batch.append((photo, merged, false))
        }
        let changedCount = batch.count
        if !batch.isEmpty {
            commitTagChanges(batch)
        }

        if !beforeStates.isEmpty {
            registerUndo(beforeStates: beforeStates, actionName: "Paste Tags")
            let text = "Pasted \(validTagIDs.count) \(validTagIDs.count == 1 ? "tag" : "tags") to \(changedCount) \(changedCount == 1 ? "photo" : "photos")"
            statusMessage = text
            if isLargeImageViewerOpen {
                showCullingToast(icon: "tag.fill", text: text, isPositive: true)
            }
        } else {
            statusMessage = "Selected photos already have all copied tags."
        }
        return changedCount
    }

    /// Apply a tag to every photo in the current selection (or focused photo
    /// if nothing is selected). Used by tag hotkeys.
    func applyTagToSelection(_ tag: CustomTag) {
        let targets = batchTargetPhotoSets
        applyTag(tag, toPhotoSets: targets)
    }

    struct PeopleApplyResult {
        var changed: Set<UUID> = []
        var failures: [UUID: String] = [:]
    }

    private(set) var peopleApplyTask: Task<Void, Never>?
    @Published private(set) var isApplyingPeople = false

    func proposedPeople(for id: UUID) -> Set<String> {
        let assigned = Set(tagStore.assignedTags(for: id).map { $0.name.lowercased() })
        return peopleReview.names(for: id).filter { !assigned.contains($0.lowercased()) }
    }

    func applyPeople(to id: UUID, advance: Bool = false) {
        guard peopleApplyTask == nil, !isApplyingPeople else { return }
        let names = proposedPeople(for: id)
        guard !names.isEmpty else {
            setStatusMessage("No new People tags. Review faces in People.")
            if advance && currentFocusedPhotoSet?.id == id {
                triggerHapticFeedback()
                advanceToNext()
            }
            return
        }
        let operation = enqueuePeopleKeywords([id: names], selected: [id], requireConfirmation: false)
        peopleApplyTask = Task { [self] in
            defer { peopleApplyTask = nil }
            let result = await operation.value
            if let failure = result.failures[id] {
                errorMessage = failure
            } else if result.changed.contains(id) {
                let addedList = names.sorted().joined(separator: ", ")
                setStatusMessage("Added " + addedList)
                if isLargeImageViewerOpen {
                    showCullingToast(icon: "person.crop.circle.badge.checkmark", text: addedList, isPositive: true)
                }
                if advance && currentFocusedPhotoSet?.id == id {
                    triggerHapticFeedback()
                    advanceToNext()
                }
            }
        }
    }

    func confirmedTagPlan() -> [UUID: Set<String>] {
        var plan: [UUID: Set<String>] = [:]
        for photo in photoSets {
            let names = confirmedNames(for: photo.id)
            guard !names.isEmpty else { continue }
            let assigned = Set(tagStore.assignedTags(for: photo.id).map { $0.name.lowercased() })
            let additions = names.filter { !assigned.contains($0.lowercased()) }
            if !additions.isEmpty { plan[photo.id] = additions }
        }
        return plan
    }

    func pendingConfirmedTagCount() -> Int {
        guard !peopleReview.confirmed.isEmpty else { return 0 }
        let pRev = photoLibraryRevision
        let cRev = peopleReview.confirmationRevision
        let tRev = tagStore.assignmentsRevision
        if let cached = cachedPendingConfirmed,
           cached.photoRev == pRev,
           cached.peopleRev == cRev,
           cached.tagRev == tRev {
            return cached.count
        }
        var count = 0
        for photo in photoSets {
            guard let faces = peopleReview.faces[photo.id] else { continue }
            var assignedLowercased: Set<String>?
            for face in faces {
                guard let name = peopleReview.confirmed[face.id] else { continue }
                let assigned: Set<String>
                if let existing = assignedLowercased {
                    assigned = existing
                } else {
                    let built = Set(tagStore.assignedTags(for: photo.id).map { $0.name.lowercased() })
                    assignedLowercased = built
                    assigned = built
                }
                if !assigned.contains(name.lowercased()) {
                    count += 1
                    break
                }
            }
        }
        cachedPendingConfirmed = (pRev, cRev, tRev, count)
        return count
    }

    private func confirmedNames(for id: UUID) -> Set<String> {
        Set((peopleReview.faces[id] ?? []).compactMap { peopleReview.confirmed[$0.id] })
    }

    func applyConfirmedTags(_ plan: [UUID: Set<String>], selected: Set<UUID>,
                            onProgress: (@MainActor (Int, Int) -> Void)? = nil) async -> PeopleApplyResult {
        await applyPeopleKeywords(plan, selected: selected, requireConfirmation: true, onProgress: onProgress)
    }

    /// Never expand the caller's explicit targets to the current grid selection.
    func applyPeopleKeywords(_ names: [UUID: Set<String>], selected: Set<UUID>,
                             requireConfirmation: Bool = false,
                             onProgress: (@MainActor (Int, Int) -> Void)? = nil) async -> PeopleApplyResult {
        guard !isApplyingPeople else {
            return PeopleApplyResult(failures: Dictionary(uniqueKeysWithValues: selected.map {
                ($0, "People tags are already being saved. Try again when the save finishes.")
            }))
        }
        return await enqueuePeopleKeywords(names, selected: selected, requireConfirmation: requireConfirmation, onProgress: onProgress).value
    }

    private func enqueuePeopleKeywords(_ names: [UUID: Set<String>], selected: Set<UUID>,
                                       requireConfirmation: Bool,
                                       onProgress: (@MainActor (Int, Int) -> Void)? = nil) -> Task<PeopleApplyResult, Never> {
        // Ordinary edits snapshot keywords immediately. Keep them out until the
        // sidecars, in-memory tags and undo entry all describe the same change.
        isApplyingPeople = true
        let previous = tagTask
        let operation = Task { @MainActor [self] in
            defer { isApplyingPeople = false }
            await previous?.value
            var result = PeopleApplyResult()
            let total = selected.count
            var processed = 0
            onProgress?(0, total)

            struct KeywordWriteJob: Sendable {
                let id: UUID
                let photo: PhotoSet
                let metadata: MetadataSnapshot
                let existing: Set<String>
                let additions: Set<String>
            }

            // Build canonical tag-name map once (O(T)) instead of linear search per photo.
            var canonicalTagName: [String: String] = [:]
            canonicalTagName.reserveCapacity(tagStore.tags.count)
            for tag in tagStore.tags {
                let key = tag.name.lowercased()
                if canonicalTagName[key] == nil { canonicalTagName[key] = tag.name }
            }

            var jobs: [KeywordWriteJob] = []
            jobs.reserveCapacity(selected.count)
            for id in selected {
                guard let requested = names[id], !requested.isEmpty else {
                    processed += 1
                    onProgress?(processed, total)
                    continue
                }
                if requireConfirmation && !requested.isSubset(of: confirmedNames(for: id)) {
                    result.failures[id] = "Face confirmations changed. Review this photo again."
                    processed += 1
                    onProgress?(processed, total)
                    continue
                }
                guard !isScanning, !isTransferring, hasEditableSidecars(id), let index = photoSetIndex[id],
                      let metadata = photoMetadata[id] else {
                    result.failures[id] = "Photo unavailable, still loading or has conflicting sidecars."
                    processed += 1
                    onProgress?(processed, total)
                    continue
                }
                let photo = photoSets[index]
                let existing = Set(tagStore.assignedTags(for: id).map(\.name))
                var seen = Set(existing.map { $0.lowercased() })
                var additions = Set<String>()
                for name in requested.sorted() {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let lower = trimmed.lowercased()
                    guard !trimmed.isEmpty, seen.insert(lower).inserted else { continue }
                    additions.insert(canonicalTagName[lower] ?? trimmed)
                }
                guard !additions.isEmpty else {
                    processed += 1
                    onProgress?(processed, total)
                    continue
                }
                jobs.append(KeywordWriteJob(
                    id: id,
                    photo: photo,
                    metadata: metadata,
                    existing: existing,
                    additions: additions
                ))
            }

            // Execute XMP keyword writes concurrently (bounded to 12 workers) off @MainActor.
            let xmpService = self.xmpTagging
            var succeeded: [(id: UUID, additions: Set<String>)] = []
            succeeded.reserveCapacity(jobs.count)

            if !jobs.isEmpty {
                let concurrency = min(12, jobs.count)
                await withTaskGroup(of: (UUID, Set<String>, String?).self) { group in
                    var nextIdx = 0
                    func enqueue(_ job: KeywordWriteJob) {
                        group.addTask(priority: .utility) {
                            do {
                                try xmpService.addPeopleKeywords(
                                    job.additions,
                                    existing: job.existing,
                                    to: job.photo,
                                    metadata: job.metadata
                                )
                                return (job.id, job.additions, nil)
                            } catch {
                                return (job.id, job.additions, error.localizedDescription)
                            }
                        }
                    }
                    while nextIdx < concurrency {
                        enqueue(jobs[nextIdx])
                        nextIdx += 1
                    }
                    for await (id, additions, failure) in group {
                        processed += 1
                        onProgress?(processed, total)
                        if let failure {
                            result.failures[id] = failure
                        } else {
                            succeeded.append((id, additions))
                        }
                        if nextIdx < jobs.count {
                            enqueue(jobs[nextIdx])
                            nextIdx += 1
                        }
                    }
                }
            }

            // Commit all succeeded tag assignments in a single batched TagStore update
            // (1 @Published emit + 1 updateGlobalCounts pass instead of N).
            var editableSucceeded: [(id: UUID, additions: Set<String>)] = []
            editableSucceeded.reserveCapacity(succeeded.count)
            for item in succeeded {
                guard hasEditableSidecars(item.id) else {
                    result.failures[item.id] = "The library changed while saving. Rescan to refresh keywords."
                    continue
                }
                editableSucceeded.append(item)
            }

            if !editableSucceeded.isEmpty {
                let before = captureState(for: editableSucceeded.map(\.id))
                let people = tagStore.categories.first { $0.name.lowercased() == "people" }
                    ?? tagStore.addCategory(name: "People")
                var peopleTagsByLower: [String: UUID] = [:]
                for tag in tagStore.tags where tag.categoryID == people.id {
                    let lower = tag.name.lowercased()
                    if peopleTagsByLower[lower] == nil { peopleTagsByLower[lower] = tag.id }
                }

                var tagBatch: [UUID: Set<UUID>] = [:]
                tagBatch.reserveCapacity(editableSucceeded.count)
                for item in editableSucceeded {
                    var tags = tagStore.assignedTagIDs(for: item.id)
                    for name in item.additions {
                        let lower = name.lowercased()
                        if let existingID = peopleTagsByLower[lower] {
                            tags.insert(existingID)
                        } else {
                            let created = tagStore.addTag(name: name, categoryID: people.id)
                            peopleTagsByLower[lower] = created.id
                            tags.insert(created.id)
                        }
                    }
                    tagBatch[item.id] = tags
                    result.changed.insert(item.id)
                }
                tagStore.setTagsBatch(tagBatch)
                registerUndo(beforeStates: before, actionName: "Apply People Keywords")
            }
            return result
        }
        tagTask = Task { _ = await operation.value }
        return operation
    }
    
    @discardableResult
    func createAndApplyTag(named name: String, categoryID: UUID? = nil, to photoSetID: UUID) -> CustomTag? {
        guard canEdit(photoSetID) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let tag: CustomTag
        if let existing = tagStore.tags.first(where: { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
            tag = existing
        } else {
            let catID = categoryID ?? tagStore.categories.first?.id ?? tagStore.addCategory(name: "Custom").id
            tag = tagStore.addTag(name: trimmed, categoryID: catID)
        }
        applyTag(tag, to: photoSetID)
        return tag
    }

    func moveTag(_ tag: CustomTag, to categoryID: UUID) {
        var updated = tag
        updated.categoryID = categoryID
        tagStore.updateTag(updated)
        updateDerivedState()
    }

    func applyTag(_ tag: CustomTag, to photoSetID: UUID) {
        guard canEdit(photoSetID) else { return }
        guard let idx = photoSetIndex[photoSetID] else { return }
        let before = captureState(for: [photoSetID])
        let photo = photoSets[idx]
        var current = tagStore.assignedTagIDs(for: photoSetID)
        let alreadyApplied = current.contains(tag.id)
        if !alreadyApplied { current.insert(tag.id) }
        commitTagChange(current, for: photo, remove: false)
        registerUndo(beforeStates: before, actionName: "Apply Tag")
    }
    
    func removeTag(_ tag: CustomTag, from photoSetID: UUID) {
        guard canEdit(photoSetID) else { return }
        guard let idx = photoSetIndex[photoSetID] else { return }
        let before = captureState(for: [photoSetID])
        let photo = photoSets[idx]
        var current = tagStore.assignedTagIDs(for: photoSetID)
        current.remove(tag.id)
        commitTagChange(current, for: photo, remove: current.isEmpty)
        registerUndo(beforeStates: before, actionName: "Remove Tag")
    }
    
    // MARK: - Auto-tagging
    
    /// Returns auto-tag suggestions for the given photo set, based on
    /// the user's enabled rules, EXIF metadata, and Vision ML classifications.
    func suggestedTags(for photoSet: PhotoSet) -> [AutoTagSuggestion] {
        guard preferences.autoTaggingEnabled else { return [] }
        
        // Trigger background Vision ML classification once arrow-key scrubbing settles,
        // cancelling skipped frames so the photo you stop on classifies immediately.
        if visionSuggestionsCache[photoSet.id] == nil,
           activeVisionSuggestionPhotoID != photoSet.id,
           let previewURL = photoSet.preferredPreviewURL {
            let targetID = photoSet.id
            activeVisionSuggestionTask?.cancel()
            activeVisionSuggestionPhotoID = targetID
            activeVisionSuggestionTask = Task { @MainActor [weak self] in
                defer {
                    if self?.activeVisionSuggestionPhotoID == targetID {
                        self?.activeVisionSuggestionPhotoID = nil
                    }
                }
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled, let self, self.visionSuggestionsCache[targetID] == nil else { return }
                let mlSuggestions = await AutoTagEngine.shared.visionSuggestions(for: previewURL)
                guard !Task.isCancelled else { return }
                self.visionSuggestionsCache[targetID] = mlSuggestions
            }
        }

        var combined: [AutoTagSuggestion] = []

        if let visionML = visionSuggestionsCache[photoSet.id] {
            combined.append(contentsOf: visionML)
        }

        // Get currently assigned tags to exclude them from suggestions
        let assignedNames = Set(assignedTags(for: photoSet).map { $0.name.lowercased() })

        // Filter out dismissed suggestions and already assigned tags, with deduplication
        var deduplicated: [AutoTagSuggestion] = []
        var seenTagNames = Set<String>()

        for suggestion in combined {
            let lowerName = suggestion.tagName.lowercased()
            guard !assignedNames.contains(lowerName) else { continue }
            guard !seenTagNames.contains(lowerName) else { continue }
            guard !dismissedSuggestions.contains(DismissedSuggestionKey(photoSetID: photoSet.id, tagName: suggestion.tagName)) else { continue }

            seenTagNames.insert(lowerName)
            deduplicated.append(suggestion)
        }

        return deduplicated
    }
    
    /// Accepts a suggestion: applies the tag to the photo (or creates it
    /// if it doesn't exist) and writes to the XMP sidecar.
    func acceptSuggestion(_ suggestion: AutoTagSuggestion) {
        guard let photo = currentFocusedPhotoSet, canEdit(photo.id) else { return }
        let tagName = suggestion.tagName
        
        // 1. Check if a tag with that name already exists (case-insensitive).
        if let existingTag = tagStore.tags.first(where: {
            $0.name.lowercased() == tagName.lowercased()
        }) {
            applyTag(existingTag, toPhotoSets: [photo])
            statusMessage = "Applied \(tagName) to \(photo.baseName)."
        } else {
            // 2. Tag doesn't exist — create it.
            let newTag: CustomTag
            if let categoryID = suggestion.categoryID {
                // Create in existing category.
                newTag = tagStore.addTag(name: tagName, categoryID: categoryID)
            } else {
                // Create a new "Auto-Tagged" category.
                let autoCategory: TagCategory
                if let existingCategory = tagStore.categories.first(where: {
                    $0.name.lowercased() == "auto-tagged"
                }) {
                    autoCategory = existingCategory
                } else {
                    autoCategory = tagStore.addCategory(name: "Auto-Tagged")
                }
                newTag = tagStore.addTag(name: tagName, categoryID: autoCategory.id)
            }
            applyTag(newTag, toPhotoSets: [photo])
            statusMessage = "Created and applied \(tagName) to \(photo.baseName)."
        }
        
        // Clear from dismissed set so it won't reappear.
        dismissedSuggestions.remove(DismissedSuggestionKey(photoSetID: photo.id, tagName: tagName))
    }
    
    /// Dismisses a suggestion. Ephemeral — not persisted.
    func dismissSuggestion(_ suggestion: AutoTagSuggestion) {
        guard let photo = currentFocusedPhotoSet else { return }
        dismissedSuggestions.insert(DismissedSuggestionKey(photoSetID: photo.id, tagName: suggestion.tagName))
    }
    
    func clearTags(for photoSetID: UUID) {
        clearTags(forIDs: [photoSetID])
    }

    /// Clear custom tags for every photo in ``ids``. Used by the "0" hotkey
    /// so users can reset all tags on the selection in a single action.
    func clearTags(forIDs ids: [PhotoSet.ID]) {
        let ids = ids.filter { canEdit($0) }
        guard !ids.isEmpty else { return }
        let before = captureState(for: ids)
        let targets: [PhotoSet] = ids.compactMap { photoSetIndex[$0].map { photoSets[$0] } }
        let batch = targets.map { (photo: $0, tagIDs: Set<UUID>(), remove: true) }
        if !batch.isEmpty {
            commitTagChanges(batch)
        }
        statusMessage = "Cleared tags on \(ids.count) photo set\(ids.count == 1 ? "" : "s")."
        registerUndo(beforeStates: before, actionName: "Clear Tags")
    }
    
    private func commitTagChange(_ tagIDs: Set<UUID>, for photo: PhotoSet, remove: Bool) {
        commitTagChanges([(photo: photo, tagIDs: tagIDs, remove: remove)])
    }

    private func commitTagChanges(_ changes: [(photo: PhotoSet, tagIDs: Set<UUID>, remove: Bool)]) {
        guard !changes.isEmpty else { return }
        if changes.count == 1 {
            tagStore.setTags(changes[0].tagIDs, for: changes[0].photo.id)
        } else {
            var batchMap: [UUID: Set<UUID>] = [:]
            batchMap.reserveCapacity(changes.count)
            for item in changes {
                batchMap[item.photo.id] = item.tagIDs
            }
            tagStore.setTagsBatch(batchMap)
        }

        struct TagWriteJob: Sendable {
            let photo: PhotoSet
            let nameSet: Set<String>
            let remove: Bool
            let existingSnapshot: MetadataSnapshot?
            let caption: String?
        }
        let jobs = changes.map { item -> TagWriteJob in
            let names = Set(item.tagIDs.compactMap { tagStore.tag(id: $0)?.name })
            return TagWriteJob(
                photo: item.photo,
                nameSet: names,
                remove: item.remove,
                existingSnapshot: photoMetadata[item.photo.id],
                caption: photoCaptions[item.photo.id]
            )
        }
        let reader = metadataReader
        let cache = sqliteCache
        let previousTask = tagTask
        tagTask = Task { @MainActor [weak self, xmpTagging] in
            _ = await previousTask?.result
            let errorText: String? = await Task.detached(priority: .utility) {
                let err = await Self.runParallelXMPWrites(items: jobs) { job in
                    do {
                        if job.remove {
                            try xmpTagging.clear(for: job.photo)
                        } else {
                            let snapshot = job.existingSnapshot ?? (job.photo.preferredPreviewURL.map { reader.metadata(for: $0) } ?? MetadataSnapshot())
                            try xmpTagging.applyTagNames(job.nameSet, to: job.photo, metadata: snapshot)
                        }
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }
                if err == nil {
                    Self.refreshSQLiteCacheAfterXMPWrite(items: jobs.compactMap { job in
                        guard let meta = job.existingSnapshot else { return nil }
                        return (
                            photo: job.photo,
                            entry: CachedPhotoMetadataEntry(
                                metadata: meta,
                                sidecarTags: job.remove ? [] : Array(job.nameSet),
                                sidecarRating: job.photo.rating,
                                sidecarPick: job.photo.pick,
                                sidecarDescription: job.caption
                            )
                        )
                    }, cache: cache)
                }
                return err
            }.value
            if let errorText {
                self?.errorMessage = errorText
            }
        }
    }

    func clearTagsForSelection() {
        let selected = selectedPhotoSets.filter { canEdit($0.id) }
        guard !selected.isEmpty else {
            errorMessage = "Select at least one photo set before clearing tags."
            return
        }
        let ids = selected.map(\.id)
        let before = captureState(for: ids)
        let previousTask = tagTask
        // Update in-memory tagStore + undo in a single batch so rapid edits remain ordered.
        var emptyBatch: [UUID: Set<UUID>] = [:]
        emptyBatch.reserveCapacity(selected.count)
        for photo in selected {
            emptyBatch[photo.id] = []
        }
        tagStore.setTagsBatch(emptyBatch)
        registerUndo(beforeStates: before, actionName: "Clear Tags")
        statusMessage = "Clearing tags for \(selected.count) selected photo sets..."
        let clearCacheItems: [(photo: PhotoSet, meta: MetadataSnapshot, caption: String?)] = selected.compactMap { photo in
            guard let meta = photoMetadata[photo.id] else { return nil }
            return (photo, meta, photoCaptions[photo.id])
        }
        let cache = sqliteCache
        tagTask = Task { @MainActor [weak self, xmpTagging] in
            _ = await previousTask?.result
            let result: Result<Void, Error> = await Task.detached(priority: .utility) {
                try Task.checkCancellation()
                if let err = await Self.runParallelXMPWrites(items: selected, body: { photo in
                    do {
                        try xmpTagging.clear(for: photo)
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }) {
                    throw NSError(domain: "DuckSort.XMP", code: 1, userInfo: [NSLocalizedDescriptionKey: err])
                }
                Self.refreshSQLiteCacheAfterXMPWrite(
                    items: clearCacheItems.map { item in
                        (
                            photo: item.photo,
                            entry: CachedPhotoMetadataEntry(
                                metadata: item.meta,
                                sidecarTags: [],
                                sidecarRating: item.photo.rating,
                                sidecarPick: item.photo.pick,
                                sidecarDescription: item.caption
                            )
                        )
                    },
                    cache: cache
                )
            }.result
            guard let self else { return }
            switch result {
            case .success:
                self.statusMessage = "Cleared tags for \(selected.count) photo sets."
            case .failure(is CancellationError):
                self.statusMessage = "Tag clearing cancelled."
            case .failure(let error):
                self.errorMessage = error.localizedDescription
                self.statusMessage = "Could not clear tags."
            }
        }
    }
    
    // MARK: - Plain transfer (no routing)

    func waitForPendingEdits() async {
        await tagTask?.value
    }

    func waitForTransfer() async {
        await transferTask?.value
    }
    
    func transferSelectedPhotoSets(operation: TransferOperation) {
        guard let destinationDirectory else { return }
        transferSelectedPhotoSets(operation: operation, to: destinationDirectory)
    }

    func transferSelectedPhotoSets(operation: TransferOperation, to destinationDirectory: URL) {
        let selected = selectedPhotoSets.filter { $0.sidecarConflicts.isEmpty }
        if selected.isEmpty, let file = selectedPhotoSets.flatMap(\.sidecarConflicts).first {
            statusMessage = SidecarError.conflict(file).localizedDescription
            return
        }
        guard !selected.isEmpty else {
            errorMessage = TransferError.noSelection.localizedDescription
            return
        }
        transferTask?.cancel()
        isTransferring = true
        operationProgress = nil
        errorMessage = nil
        statusMessage = "\(operation.progressTitle) \(selected.count) selected photo sets (\(selectedFileCount) files)..."
        let tagNameMap: [UUID: Set<String>] = Dictionary(
            uniqueKeysWithValues: selected.map { set in
                (set.id, Set(tagStore.assignedTags(for: set.id).map(\.name)))
            }
        )
        let plan = TransferPlan(
            operation: operation,
            destinationDirectory: destinationDirectory,
            photoSets: selected,
            tagNames: tagNameMap,
            metadata: Dictionary(uniqueKeysWithValues: selected.map { ($0.id, metadata(for: $0)) })
        )
        let currentSources = sourceDirectories
        folderWatcher?.beginSuppression()
        transferTask = Task { @MainActor [transferService, currentSources] in
            defer { self.folderWatcher?.endSuppression() }
            do {
                await self.waitForPendingEdits()
                try Task.checkCancellation()
                let summary = try await transferService.execute(plan) { progress in
                    Task { @MainActor in
                        self.operationProgress = progress
                        self.statusMessage = "\(operation.progressTitle) \(progress.displayText)"
                    }
                }
                self.statusMessage = "\(summary.operation.rawValue) complete: \(summary.fileCount) files to \(summary.destinationDirectory.lastPathComponent)."
                self.clearSelection()
                if operation == .move {
                    if let record = summary.undoRecord {
                        self.transferUndoJournal.push(record)
                        self.lastUndoableMove = self.transferUndoJournal.latest
                    }
                    self.scanSourceDirectories(currentSources)
                }
                self.reportTransferFailures(
                    sidecars: summary.sidecarFailures,
                    reason: summary.firstSidecarFailureReason,
                    cleanup: summary.cleanupFailures
                )
            } catch is CancellationError {
                self.statusMessage = "Transfer cancelled."
            } catch {
                self.errorMessage = error.localizedDescription
                self.statusMessage = "Transfer failed."
            }
            self.operationProgress = nil
            self.isTransferring = false
        }
    }
    
    private func reportTransferFailures(sidecars: Int, reason: String?, cleanup: [URL]) {
        var warnings: [String] = []
        if sidecars > 0 {
            if let reason, !reason.isEmpty {
                warnings.append("Could not write \(sidecars) XMP sidecar(s): \(reason)")
            } else {
                warnings.append("Could not write \(sidecars) XMP sidecar(s). Check the original metadata before removing source files.")
            }
        }
        if let first = cleanup.first {
            warnings.append("DuckSort could not remove \(cleanup.count) source item(s), including \(first.path).")
        }
        guard !warnings.isEmpty else { return }
        AppLogger.transfer.warning(warnings.joined(separator: " | "))
        statusMessage = "Transfer partially completed."
        errorMessage = warnings.joined(separator: "\n")
    }

    // MARK: - Routed transfer

    /// Reverses the most recent Move or Routed Move transfer, restoring moved
    /// files and sidecars to their original locations and pruning empty folders
    /// created by the move. Copy operations are never undone.
    func undoLastMove() {
        guard !isTransferring, let record = transferUndoJournal.popLatest() else { return }
        lastUndoableMove = transferUndoJournal.latest

        isTransferring = true
        errorMessage = nil
        statusMessage = "Undoing \(record.operationDescription) (\(record.fileCount) files)..."

        let currentSources = sourceDirectories
        folderWatcher?.beginSuppression()
        transferTask = Task { @MainActor [transferUndoService, currentSources] in
            defer {
                self.folderWatcher?.endSuppression()
                self.isTransferring = false
            }
            let summary = await transferUndoService.undo(record)
            var msg = "Restored \(summary.restoredCount) file\(summary.restoredCount == 1 ? "" : "s") to original folder."
            if summary.removedDirectories > 0 {
                msg += " Removed \(summary.removedDirectories) empty folder\(summary.removedDirectories == 1 ? "" : "s")."
            }
            self.statusMessage = msg

            if summary.hadIssues {
                var notes: [String] = []
                if !summary.skippedConflicts.isEmpty {
                    notes.append("Skipped \(summary.skippedConflicts.count) file(s) that already exist at the original path.")
                }
                if !summary.missingDestinations.isEmpty {
                    notes.append("\(summary.missingDestinations.count) moved file(s) were no longer at the destination.")
                }
                if !summary.failedRestores.isEmpty {
                    notes.append("Failed to restore \(summary.failedRestores.count) file(s).")
                }
                self.errorMessage = notes.joined(separator: "\n")
            }

            if summary.restoredCount > 0 {
                self.scanSourceDirectories(currentSources)
            }
        }
    }
    
    func performRoutedOperation(_ operation: RoutedOperation) {
        guard let destinationDirectory else {
            errorMessage = "Choose a destination folder first."
            return
        }
        let selected = selectedPhotoSets
        guard !selected.isEmpty else {
            errorMessage = TransferError.noSelection.localizedDescription
            return
        }
        guard let rule = ruleStore.selectedRule else {
            errorMessage = "Create an export routing rule first."
            return
        }
        prepareRoutedPlan(operation, photos: selected, to: destinationDirectory, rule: rule)
    }

    func prepareRoutedPlan(
        _ operation: RoutedOperation,
        photos selected: [PhotoSet],
        to destinationDirectory: URL,
        rule: ExportPathRule
    ) {
        let routedPhotos: [RoutedPhoto] = selected.filter { $0.sidecarConflicts.isEmpty }.map { photo in
            RoutedPhoto(
                photoSet: photo,
                metadata: metadata(for: photo),
                tags: tagStore.assignedTags(for: photo.id)
            )
        }
        
        if routedPhotos.isEmpty, let file = selected.flatMap(\.sidecarConflicts).first {
            pendingRoutedPlan = nil
            statusMessage = SidecarError.conflict(file).localizedDescription
            return
        }
        let plan = RoutedPlan(
            operation: operation,
            baseDestination: destinationDirectory,
            rule: rule.components,
            photos: routedPhotos,
            sortOriginals: rule.sortOriginals,
            originalsFlatFolderSuffix: rule.originalsFlatFolderSuffix,
            exportDevelopedCompanion: rule.exportDevelopedCompanion,
            exportDevelopedSorted: rule.exportDevelopedSorted,
            exportDevelopedFlat: rule.exportDevelopedFlat,
            developedFolderSuffix: rule.developedFolderSuffix,
            developedFlatFolderSuffix: rule.developedFlatFolderSuffix,
            developedBaseSubfolder: rule.developedBaseSubfolder,
            developedFileSuffix: rule.developedFileSuffix,
            developedPlaceNextToOriginals: rule.developedPlaceNextToOriginals,
            developedFormat: rule.developedFormat,
            developedQuality: rule.developedQuality,
            embedXMPInDeveloped: rule.embedXMPInDeveloped
        )
        
        self.pendingRoutedPlan = plan
    }

    func executeRoutedPlan(_ plan: RoutedPlan) {
        let categoryNames = Dictionary(
            uniqueKeysWithValues: tagStore.categories.map { ($0.id, $0.name) }
        )
        let categoryNameProvider: @Sendable (UUID) -> String? = { id in
            categoryNames[id]
        }
        
        let operation = plan.operation
        let selectedCount = plan.photos.count
        
        transferTask?.cancel()
        isTransferring = true
        operationProgress = nil
        errorMessage = nil
        statusMessage = "\(operation.progressTitle) \(selectedCount) photo sets into routed folders..."
        
        let currentSources = sourceDirectories
        folderWatcher?.beginSuppression()
        transferTask = Task { @MainActor [routedTransfer, currentSources] in
            defer { self.folderWatcher?.endSuppression() }
            do {
                await self.waitForPendingEdits()
                try Task.checkCancellation()
                let summary = try await routedTransfer.execute(
                    plan,
                    categoryNameProvider: categoryNameProvider
                ) { progress in
                    Task { @MainActor in
                        self.operationProgress = progress
                        self.statusMessage = "\(operation.progressTitle) \(progress.displayText)"
                    }
                }
                let foldersText = summary.foldersCreated == 1 ? "1 folder" : "\(summary.foldersCreated) folders"
                var finalStatus = "\(operation.displayName) complete: \(summary.fileCount) files across \(foldersText) under \(summary.baseDestination.lastPathComponent)."
                if summary.filesLeftInPlace > 0 {
                    finalStatus += " (\(summary.filesLeftInPlace) file(s) left in place)"
                }
                if operation == .moveOriginals, let record = summary.undoRecord {
                    self.transferUndoJournal.push(record)
                    self.lastUndoableMove = self.transferUndoJournal.latest
                }

                var combinedErrors: [String] = []
                var devWarningSummary: String? = nil

                if plan.hasDevelopedExports {
                    self.statusMessage = "Developing edited copies via DuckDevelop..."
                    if let execURL = self.duckDevelopExecutableURL() {
                        let iptc = XMPTaggingService.iptcFromPreferences()
                        let devResult = await self.duckDevelopExporter.export(
                            plan: plan,
                            executableURL: execURL,
                            iptc: iptc,
                            categoryNameProvider: categoryNameProvider
                        )
                        if devResult.wasCancelled {
                            // Phase 1 already completed: rescan moved sources and surface
                            // any Phase 1 failures before reporting cancellation so the
                            // grid never shows stale moved photos.
                            self.clearSelection()
                            if operation == .moveOriginals {
                                self.scanSourceDirectories(currentSources)
                            }
                            self.reportTransferFailures(
                                sidecars: summary.sidecarFailures,
                                reason: summary.firstSidecarFailureReason,
                                cleanup: summary.cleanupFailures
                            )
                            throw CancellationError()
                        }
                        var devParts: [String] = []
                        if devResult.sortedCount > 0 {
                            let whereText = plan.developedPlaceNextToOriginals
                                ? "next to originals"
                                : "sorted"
                            devParts.append("\(devResult.sortedCount) \(whereText)")
                        }
                        if devResult.flatCount > 0 {
                            devParts.append("\(devResult.flatCount) flat")
                        }
                        if !devParts.isEmpty {
                            finalStatus += " + \(devParts.joined(separator: " & ")) developed \(plan.developedFormat.uppercased())(s)."
                        }

                        if let launchError = devResult.launchError {
                            combinedErrors.append("Could not run DuckDevelop export: \(launchError)")
                        }
                        if devResult.exitCode != 0 {
                            let detail = devResult.stderr.isEmpty ? "exit code \(devResult.exitCode)" : devResult.stderr
                            combinedErrors.append("DuckDevelop export reported errors: \(detail)")
                        }
                        if !devResult.failedFiles.isEmpty {
                            let preview = devResult.failedFiles.prefix(5).joined(separator: "\n")
                            combinedErrors.append("Failed to export \(devResult.failedFiles.count) developed file(s):\n\(preview)")
                        }
                        if let warning = devResult.warnings.first {
                            devWarningSummary = "Developed export completed with \(devResult.warnings.count) warning(s).\n\(warning)"
                        }
                    } else {
                        combinedErrors.append("DuckDevelop executable not found — skipped developed export.")
                    }
                }

                self.statusMessage = finalStatus
                self.clearSelection()
                if operation == .moveOriginals {
                    self.scanSourceDirectories(currentSources)
                }
                self.reportTransferFailures(
                    sidecars: summary.sidecarFailures,
                    reason: summary.firstSidecarFailureReason,
                    cleanup: summary.cleanupFailures
                )
                if let phase1Error = self.errorMessage {
                    combinedErrors.insert(phase1Error, at: 0)
                }
                if let warning = summary.stampWarnings.first {
                    combinedErrors.append("Copies exported with \(summary.stampWarnings.count) metadata warning(s).\n\(warning)")
                }
                if let devWarningSummary {
                    combinedErrors.append(devWarningSummary)
                }
                if !combinedErrors.isEmpty {
                    self.errorMessage = combinedErrors.joined(separator: "\n\n")
                }
            } catch is CancellationError {
                self.statusMessage = "Operation cancelled."
            } catch {
                self.errorMessage = error.localizedDescription
                self.statusMessage = "Routed operation failed."
            }
            self.operationProgress = nil
            self.isTransferring = false
        }
    }
    
    // MARK: - Tag loading (now merged into loadMetadataAndTags)

    // MARK: - Keyboard Monitor Retention
    nonisolated(unsafe) private var keyboardMonitor: Any? = nil

    func registerKeyboardMonitor(_ handler: @escaping (NSEvent) -> Bool) {
        if let existing = keyboardMonitor {
            NSEvent.removeMonitor(existing)
        }
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if handler(event) {
                return nil
            }
            return event
        }
    }

    nonisolated(unsafe) private var scrollMonitor: Any? = nil

    func registerScrollMonitor(_ handler: @escaping (NSEvent) -> Bool) {
        if let existing = scrollMonitor {
            NSEvent.removeMonitor(existing)
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            if handler(event) {
                return nil
            }
            return event
        }
    }

    @Published var tagManagerHotkey: String? = "cmd+t" {
        didSet {
            guard !isInitializing else { return }
            preferences.tagManagerHotkey = tagManagerHotkey ?? ""
            preferences.save()
        }
    }

    @Published var ruleEditorHotkey: String? = "cmd+r" {
        didSet {
            guard !isInitializing else { return }
            preferences.ruleEditorHotkey = ruleEditorHotkey ?? ""
            preferences.save()
        }
    }

    @Published var openSourceHotkey: String? = "cmd+o" {
        didSet {
            guard !isInitializing else { return }
            preferences.openSourceHotkey = openSourceHotkey ?? ""
            preferences.save()
        }
    }

    @Published var photomatorHotkey: String? = "e" {
        didSet {
            guard !isInitializing else { return }
            preferences.photomatorHotkey = photomatorHotkey ?? ""
            preferences.save()
        }
    }

    @Published var duckDevelopHotkey: String? = "d" {
        didSet {
            guard !isInitializing else { return }
            preferences.duckDevelopHotkey = duckDevelopHotkey ?? ""
            preferences.save()
        }
    }

    /// Preferred format bucket shown in the Large Image Viewer when a photo set
    /// contains both a RAW and a rendered companion (JPEG / HIF / HEIC / etc.).
    @Published var viewerPreferredFormat: String = "COMPANION"

    func viewerMediaOptions(for photo: PhotoSet) -> [(label: String, url: URL, isRaw: Bool)] {
        var rawURL: URL?
        var renderedURL: URL?
        for url in photo.mediaFiles {
            let ext = url.pathExtension.lowercased()
            // Always check JPEG and HEIF-family extensions before `rawLikeExtensions`
            // because `.heic`/`.heif`/`.hif` appear in `rawLikeExtensions` for decode routing.
            if ["jpg", "jpeg"].contains(ext) || FileExtension.heifLikeExtensions.contains(ext) {
                if renderedURL == nil { renderedURL = url }
            } else if ext == "raw" || FileExtension.rawLikeExtensions.contains(ext) {
                if rawURL == nil { rawURL = url }
            } else {
                if renderedURL == nil { renderedURL = url }
            }
        }
        var options: [(label: String, url: URL, isRaw: Bool)] = []
        if let r = rawURL {
            options.append((label: "RAW", url: r, isRaw: true))
        }
        if let c = renderedURL {
            let ext = c.pathExtension.lowercased()
            let label: String
            switch ext {
            case "jpg", "jpeg": label = "JPEG"
            case "hif": label = "HIF"
            case "heif": label = "HEIF"
            case "heic": label = "HEIC"
            case "png": label = "PNG"
            case "tif", "tiff": label = "TIFF"
            default: label = ext.uppercased()
            }
            options.append((label: label, url: c, isRaw: false))
        }
        return options
    }

    func activeViewerURL(for photo: PhotoSet) -> URL? {
        let options = viewerMediaOptions(for: photo)
        if viewerPreferredFormat == "RAW", let raw = options.first(where: { $0.isRaw }) {
            return raw.url
        }
        if viewerPreferredFormat == "COMPANION", let comp = options.first(where: { !$0.isRaw }) {
            return comp.url
        }
        return photo.preferredPreviewURL
    }



    var tagManagerShortcutInfo: KeyboardShortcutInfo? {
        guard let hotkey = tagManagerHotkey, !hotkey.isEmpty else { return nil }
        return KeyboardShortcutInfo.parse(hotkey)
    }

    var ruleEditorShortcutInfo: KeyboardShortcutInfo? {
        guard let hotkey = ruleEditorHotkey, !hotkey.isEmpty else { return nil }
        return KeyboardShortcutInfo.parse(hotkey)
    }

    var openSourceShortcutInfo: KeyboardShortcutInfo? {
        guard let hotkey = openSourceHotkey, !hotkey.isEmpty else { return nil }
        return KeyboardShortcutInfo.parse(hotkey)
    }



    // MARK: - Count Memoization & Index Clamping
    
    private var photoDateCache: [UUID: Date] = [:]
    private var photoFileSizeCache: [UUID: Int64] = [:]

    func photoDate(for photoSet: PhotoSet) -> Date {
        if let cached = photoDateCache[photoSet.id] {
            return cached
        }
        if let captureDate = photoMetadata[photoSet.id]?.captureDate {
            photoDateCache[photoSet.id] = captureDate
            return captureDate
        }
        if let modDate = photoSet.modificationDate {
            photoDateCache[photoSet.id] = modDate
            return modDate
        }
        if let fileURL = photoSet.mediaFiles.first,
           let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]),
           let modDate = values.contentModificationDate {
            photoDateCache[photoSet.id] = modDate
            return modDate
        }
        let fallback = Date.distantPast
        photoDateCache[photoSet.id] = fallback
        return fallback
    }

    func photoFileSize(for photoSet: PhotoSet) -> Int64 {
        if let precomputed = photoSet.totalFileSize {
            return precomputed
        }
        if let cached = photoFileSizeCache[photoSet.id] {
            return cached
        }
        var total: Int64 = 0
        for file in photoSet.allFiles {
            if let values = try? file.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize {
                total += Int64(size)
            }
        }
        photoFileSizeCache[photoSet.id] = total
        return total
    }

    func updateDerivedState() {
        guard !suppressDerivedUpdates else { return }
        derivedStateDirty = false

        let hasTagFilter = !selectedTagFilters.isEmpty
        let subfolderPath = selectedSubfolderFilter?.standardizedFileURL.path
        let textQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasSearchQuery = !textQuery.isEmpty

        // Header Name filter
        let nameQuery = nameFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasNameFilter = !nameQuery.isEmpty

        // Date range boundaries
        let startOfDay: Date
        let endOfDay: Date
        if isFilterPopoverEnabled && filterDateActive {
            startOfDay = Calendar.current.startOfDay(for: filterStartDate)
            endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: filterEndDate)
                .map { Calendar.current.startOfDay(for: $0) } ?? filterEndDate
        } else {
            startOfDay = .distantPast
            endOfDay = .distantFuture
        }

        var list: [PhotoSet] = []
        list.reserveCapacity(photoSets.count)

        for photoSet in photoSets {
            // Hide rejected photos by default, unless the user specifically filters by Rejected flag
            let isFilteringRejected = isFilterPopoverEnabled && filterFlagActive && filterFlag == .rejected
            if !isFilteringRejected && photoSet.pick == -1 {
                continue
            }

            // Library sidebar filter rule (All / Edited / Unedited)
            if !filterRule.matches(photoSet) {
                continue
            }

            // 1. Sidebar subfolder filter (if selected)
            if let subfolderPath {
                let subfolderPrefix = subfolderPath.hasSuffix("/") ? subfolderPath : subfolderPath + "/"
                var matches = false
                if let parentPath = photoSet.parentDirectoryPath,
                   (parentPath == subfolderPath || parentPath.hasPrefix(subfolderPrefix)) {
                    matches = true
                } else if photoSet.mediaFiles.count > 1 {
                    for fileURL in photoSet.mediaFiles.dropFirst() {
                        let filePath = fileURL.standardizedFileURL.path
                        if filePath == subfolderPath || filePath.hasPrefix(subfolderPrefix) {
                            matches = true
                            break
                        }
                    }
                }
                if !matches { continue }
            }

            // 2. Sidebar Tag Filter (stacks with everything)
            if hasTagFilter {
                let assigned = tagStore.assignedTagIDs(for: photoSet.id)
                if selectedTagFilters.isDisjoint(with: assigned) { continue }
            }

            // 3. Header: Edited Filter (Include/Exclude)
            if isFilterPopoverEnabled && filterEditedActive {
                if filterEdited == .exclude && photoSet.hasEdit {
                    continue
                }
                if filterEdited == .include && !photoSet.hasEdit {
                    continue
                }
            }

            // 4. Header: RAW Filter (Include/Exclude)
            if isFilterPopoverEnabled && filterRawActive {
                if filterRaw == .exclude && photoSet.mediaFormats.isRaw {
                    continue
                }
                if filterRaw == .include && !photoSet.mediaFormats.isRaw {
                    continue
                }
            }

            // 5. Header: Rating Filter with condition modifier
            if isFilterPopoverEnabled && filterRatingActive {
                let ratingVal = photoSet.rating ?? 0
                let filterVal = filterRatingValue // 0 is Unrated, 1-5 is stars
                switch filterRatingCondition {
                case .equalTo:
                    if ratingVal != filterVal { continue }
                case .greaterThanOrEqualTo:
                    if ratingVal < filterVal { continue }
                case .lessThanOrEqualTo:
                    if ratingVal > filterVal { continue }
                }
            }

            // 6. Header: Flag Filter
            if isFilterPopoverEnabled && filterFlagActive {
                switch filterFlag {
                case .flagged:
                    if photoSet.pick != 1 { continue }
                case .rejected:
                    if photoSet.pick != -1 { continue }
                case .unflagged:
                    if (photoSet.pick ?? 0) != 0 { continue }
                case .all:
                    break
                }
            }

            // 7. Header: File Name search with conditions
            if isFilterPopoverEnabled && filterNameActive && hasNameFilter {
                let baseName = photoSet.lowercasedBaseName
                switch nameFilterCondition {
                case .contains:
                    if !baseName.contains(nameQuery) { continue }
                case .matches:
                    if baseName != nameQuery { continue }
                case .startsWith:
                    if !baseName.hasPrefix(nameQuery) { continue }
                case .endsWith:
                    if !baseName.hasSuffix(nameQuery) { continue }
                }
            }

            // 8. Header: Date Range Filter
            if isFilterPopoverEnabled && filterDateActive {
                let captureDate = photoDate(for: photoSet)
                if captureDate < startOfDay || captureDate >= endOfDay {
                    continue
                }
            }

            // 8b. Header: Camera Body Filter
            if isFilterPopoverEnabled && filterCameraActive && !filterCameraModel.isEmpty {
                let camera = photoMetadata[photoSet.id].flatMap { Self.normalizedEXIFLabel($0.cameraModel) }
                if camera != filterCameraModel {
                    continue
                }
            }

            // 8c. Header: Lens Filter
            if isFilterPopoverEnabled && filterLensActive && !filterLensModel.isEmpty {
                let lens = photoMetadata[photoSet.id].flatMap { Self.normalizedEXIFLabel($0.lensModel) }
                if lens != filterLensModel {
                    continue
                }
            }

            // 8d. Header: Focal Length Filter
            if isFilterPopoverEnabled && filterFocalLengthActive && filterFocalLength != .all {
                guard let snapshot = photoMetadata[photoSet.id],
                      let mm = Self.effectiveFocalLengthMM(for: snapshot) else {
                    continue
                }
                switch filterFocalLength {
                case .all:
                    break
                case .wide:
                    if mm >= 35 { continue }
                case .standard:
                    if mm < 35 || mm > 70 { continue }
                case .telephoto:
                    if mm <= 70 { continue }
                case .exact(let target):
                    if mm != target { continue }
                }
            }

            // 9. Standard search bar filter (caption / baseName)
            if hasSearchQuery {
                if !photoSet.lowercasedBaseName.contains(textQuery),
                   !(photoCaptions[photoSet.id]?.lowercased().contains(textQuery) ?? false) {
                    continue
                }
            }

            list.append(photoSet)
        }

        // Apply Sorting dynamically based on Top Header rules
        let ascending = (sortDirection == .ascending)
        switch sortOrder {
        case .name:
            list.sort { lhs, rhs in
                let result = PhotoSet.compareBaseNames(lhs, rhs)
                return ascending ? (result == .orderedAscending) : (result == .orderedDescending)
            }
        case .date:
            var dates = [UUID: Date](minimumCapacity: list.count)
            for item in list { dates[item.id] = photoDate(for: item) }
            list.sort { lhs, rhs in
                let d1 = dates[lhs.id] ?? .distantPast
                let d2 = dates[rhs.id] ?? .distantPast
                if d1 == d2 {
                    return PhotoSet.compareBaseNames(lhs, rhs) == .orderedAscending
                }
                return ascending ? (d1 < d2) : (d1 > d2)
            }
        case .size:
            var sizes = [UUID: Int64](minimumCapacity: list.count)
            for item in list { sizes[item.id] = photoFileSize(for: item) }
            list.sort { lhs, rhs in
                let s1 = sizes[lhs.id] ?? 0
                let s2 = sizes[rhs.id] ?? 0
                if s1 == s2 {
                    return PhotoSet.compareBaseNames(lhs, rhs) == .orderedAscending
                }
                return ascending ? (s1 < s2) : (s1 > s2)
            }
        }

        // Skip-if-equal: avoid the SwiftUI diffing pass when the filtered
        // result is identical to what's already displayed. This commonly
        // occurs when a non-filter property (e.g. inspector state) changes.
        if list != self.filteredPhotoSets {
            if !isLargeImageViewerOpen && list.count <= 200 {
                withAnimation(.spring(response: 0.4, dampingFraction: 1.0)) {
                    self.filteredPhotoSets = list
                }
            } else {
                self.filteredPhotoSets = list
            }
        }

        // Clamp focusedPhotoIndex first to valid range of filteredPhotoSets
        let clamped: Int
        if !list.isEmpty {
            clamped = max(0, min(focusedPhotoIndex, list.count - 1))
        } else {
            clamped = 0
        }

        if focusedPhotoIndex != clamped {
            focusedPhotoIndex = clamped
        }

        refreshNearFocusedIds(for: list, focusedIndex: clamped)
    }

    private func refreshNearFocusedIds(for list: [PhotoSet], focusedIndex: Int) {
        let start = max(0, focusedIndex - 10)
        let end = min(list.count - 1, focusedIndex + 10)
        var newSet = Set<UUID>()
        newSet.reserveCapacity(max(0, end - start + 1))
        if !list.isEmpty && start <= end {
            for i in start...end {
                newSet.insert(list[i].id)
            }
        }
        if newSet != self.nearFocusedIds {
            self.nearFocusedIds = newSet
        }
    }

    func updateGlobalCounts() {
        let totalPhotos = photoSets.count
        self.cachedAllPhotosCount = totalPhotos

        var editedCount = 0
        var pick1Count = 0
        var pickMinus1Count = 0
        var pick0Count = 0
        var ratingCounts = [Int: Int]()
        for r in 0...5 { ratingCounts[r] = 0 }

        var tagHistogram = [UUID: Int]()
        for tag in tagStore.tags { tagHistogram[tag.id] = 0 }

        let currentFolderKey = (photoSets.count, sourceDirectories, photoSets.first?.id, photoSets.last?.id)
        let needsFolderRebuild = currentFolderKey.0 != lastFolderIndexKey.count
            || currentFolderKey.1 != lastFolderIndexKey.sources
            || currentFolderKey.2 != lastFolderIndexKey.firstID
            || currentFolderKey.3 != lastFolderIndexKey.lastID

        var photoSetsBySubfolder = [URL: Set<UUID>]()

        // Reset selection counters before the loop so they stay consistent
        // with `photoSets` even when individual sets flip isSelected mid-loop
        // (which they don't, but the invariant is easier to reason about).
        cachedSelectedCount = 0
        cachedSelectedFileCount = 0
        cachedSelectedPhotoIDs.removeAll(keepingCapacity: true)

        for photoSet in photoSets {
            if photoSet.hasEdit {
                editedCount += 1
            }

            if photoSet.isSelected {
                cachedSelectedCount += 1
                cachedSelectedFileCount += photoSet.allFiles.count
                cachedSelectedPhotoIDs.append(photoSet.id)
            }
            
            let pick = photoSet.pick ?? 0
            if pick == 1 {
                pick1Count += 1
            } else if pick == -1 {
                pickMinus1Count += 1
            } else {
                pick0Count += 1
            }
            
            let rating = photoSet.rating ?? 0
            if rating >= 0 && rating <= 5 {
                ratingCounts[rating, default: 0] += 1
            }
            
            let assignedIDs = tagStore.assignedTagIDs(for: photoSet.id)
            for tagID in assignedIDs {
                tagHistogram[tagID, default: 0] += 1
            }
            
            if needsFolderRebuild {
                for file in photoSet.mediaFiles {
                    let parentDir = file.deletingLastPathComponent().standardizedFileURL
                    photoSetsBySubfolder[parentDir, default: []].insert(photoSet.id)
                }
            }
        }
        
        self.cachedEditedCount = editedCount
        self.cachedUneditedCount = totalPhotos - editedCount
        
        self.cachedTagCounts = tagHistogram
        self.cachedFlagCounts = [1: pick1Count, -1: pickMinus1Count, 0: pick0Count]
        self.cachedRatingCounts = ratingCounts

        if needsFolderRebuild {
            lastFolderIndexKey = currentFolderKey
            var directByPath: [String: [UUID]] = [:]
            directByPath.reserveCapacity(photoSetsBySubfolder.count)
            for set in photoSets {
                let path = set.parentDirectoryPath
                if let path, !path.isEmpty {
                    directByPath[path, default: []].append(set.id)
                }
                if set.mediaFiles.count > 1 {
                    var seenExtraPaths: Set<String> = []
                    for file in set.mediaFiles {
                        let p = file.deletingLastPathComponent().standardizedFileURL.path
                        if p != path && seenExtraPaths.insert(p).inserted {
                            directByPath[p, default: []].append(set.id)
                        }
                    }
                }
            }
            self.directPhotoIDsByFolderPath = directByPath
            let folderIndex = FolderTreeIndex.build(
                from: photoSetsBySubfolder,
                sourceDirectories: sourceDirectories
            )
            self.cachedSubfolders = folderIndex.cachedSubfolders
            self.cachedSubfolderCounts = folderIndex.cachedSubfolderCounts
            self.childSubfoldersIndex = folderIndex.childSubfoldersIndex
            self.recursivePhotoCountIndex = folderIndex.recursivePhotoCountIndex
            self.childFolderURLs = folderIndex.childFolderURLs
        }
    }

    func relativePath(of subfolderURL: URL, relativeTo sourceURL: URL) -> String {
        FolderTreeIndex.relativePath(of: subfolderURL, relativeTo: sourceURL)
    }

    // MARK: - Recursive folder tree (O(1) lookups against the index)

    /// Returns the immediate child subfolders of `folder` that contain
    /// at least one photo set in the loaded library. Returns `[]` for
    /// folders with no photo-bearing children or for the library root.
    ///
    /// Backed by `childFolderURLs`, populated inside `updateGlobalCounts`
    /// every time `photoSets` changes. O(1) per call.
    func childSubfolders(of folder: URL) -> [URL] {
        let path = folder.standardizedFileURL.path
        guard path != "/" else { return [] }
        return childFolderURLs[path] ?? []
    }

    /// Total photo sets that live anywhere at or below `folder`. Includes
    /// the folder itself, its direct children, and all deeper
    /// descendants. O(1) per call.
    func recursivePhotoCount(in folder: URL) -> Int {
        let path = folder.standardizedFileURL.path
        guard path != "/" else { return photoSets.count }
        return recursivePhotoCountIndex[path] ?? 0
    }

    /// True if `folder` is known to contain any photo sets anywhere in
    /// its subtree. Used by the tree row to decide whether to show the
    /// expand chevron. O(1) per call.
    func hasAnyPhotos(in folder: URL) -> Bool {
        let path = folder.standardizedFileURL.path
        return (recursivePhotoCountIndex[path] ?? 0) > 0
    }

    /// True if `folder` contains any photo set directly (the photo set's
    /// parent directory equals `folder`). Backed by `directPhotoIDsByFolderPath`
    /// for O(1) lookup without re-scanning all photo sets or canonicalizing URLs.
    func hasPhotosDirectly(in folder: URL) -> Bool {
        let folderPath = folder.standardizedFileURL.path
        return !(directPhotoIDsByFolderPath[folderPath]?.isEmpty ?? true)
    }

    /// Returns photo sets whose media files are directly inside `folder`
    /// (not inside a subfolder of `folder`). O(K) in the number of photos
    /// directly in `folder` instead of O(N) over the entire library.
    func photoSetsDirectlyIn(folder: URL) -> [PhotoSet] {
        let folderPath = folder.standardizedFileURL.path
        guard let ids = directPhotoIDsByFolderPath[folderPath] else { return [] }
        return ids.compactMap { photoSetIndex[$0].map { photoSets[$0] } }
    }

    // MARK: - Insights

    func computeInsights() -> InsightReport {
        InsightsCalculator.compute(
            photoMetadata: photoMetadata,
            photoSets: photoSets,
            photoSetIndex: photoSetIndex
        )
    }

    // MARK: - External Editor Handoff

    func openFocusedPhotoInPhotomator() {
        guard focusedPhotoIndex >= 0 && focusedPhotoIndex < filteredPhotoSets.count else { return }
        let photo = filteredPhotoSets[focusedPhotoIndex]
        
        // Choose the raw file if present (Photomator prefers editing RAWs), otherwise fallback to JPEG/HEIF
        let rawExtensions: Set<String> = ["raf", "arw", "cr2", "cr3", "nef", "dng", "orf", "rw2", "pef"]
        guard let targetURL = photo.mediaFiles.first(where: { rawExtensions.contains($0.pathExtension.lowercased()) })
               ?? photo.preferredPreviewURL else { return }

        let workspace = NSWorkspace.shared
        
        // Attempt to launch Photomator explicitly
        if let photomatorURL = workspace.urlForApplication(withBundleIdentifier: "com.pixelmatorteam.pixelmator.touch.x.photo") {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            workspace.open([targetURL], withApplicationAt: photomatorURL, configuration: configuration) { _, error in
                if let error {
                    print("Failed to launch Photomator: \(error.localizedDescription)")
                }
            }
        } else {
            // Fallback: Open with default application
            workspace.open(targetURL)
        }
    }

    // MARK: - DuckDevelop Companion Handoff & Batch Export

    private func preferredDevelopURL(for photo: PhotoSet) -> URL? {
        DuckDevelopLauncher.preferredDevelopURL(for: photo)
    }

    private func duckDevelopExecutableURL() -> URL? {
        DuckDevelopLauncher.executableURL()
    }

    private func sendToDuckDevelop(action: String, urls: [URL], format: String = "JPEG", quality: Int = 92, outDir: URL? = nil) {
        switch DuckDevelopLauncher.send(action: action, urls: urls, format: format, quality: quality, outDir: outDir) {
        case .success(let message):
            setStatusMessage(message)
        case .failure(let error):
            setStatusMessage(error.localizedDescription)
        }
    }

    func openSelectedInDuckDevelop() {
        let targets: [PhotoSet]
        if !selectedPhotoSets.isEmpty {
            targets = selectedPhotoSets
        } else if focusedPhotoIndex >= 0 && focusedPhotoIndex < filteredPhotoSets.count {
            targets = [filteredPhotoSets[focusedPhotoIndex]]
        } else {
            targets = []
        }
        let urls = targets.compactMap { preferredDevelopURL(for: $0) }
        sendToDuckDevelop(action: "open", urls: urls)
    }

    func openFlaggedInDuckDevelop() {
        let flagged = photoSets.filter { $0.pick == 1 }
        let urls = flagged.compactMap { preferredDevelopURL(for: $0) }
        sendToDuckDevelop(action: "open", urls: urls)
    }

    func applyDuckDevelopSidecarUpdate(sidecarURL: URL, removed: Bool) {
        let dir = sidecarURL.deletingLastPathComponent().standardizedFileURL.path
        let stem = sidecarURL.deletingPathExtension().lastPathComponent
        guard let idx = photoSets.firstIndex(where: { set in
            set.baseName.caseInsensitiveCompare(stem) == .orderedSame &&
            (set.mediaFiles.first?.deletingLastPathComponent().standardizedFileURL.path == dir)
        }) else { return }
        let isFXSidecar = sidecarURL.pathExtension.lowercased() == FileExtension.duckDevelopFX.rawValue
        if removed {
            if isFXSidecar {
                if photoSets[idx].fxEditPath?.standardizedFileURL.path == sidecarURL.standardizedFileURL.path {
                    photoSets[idx].fxEditPath = nil
                }
            } else if photoSets[idx].editPath?.standardizedFileURL.path == sidecarURL.standardizedFileURL.path {
                photoSets[idx].editPath = nil
            }
        } else {
            if isFXSidecar {
                photoSets[idx].fxEditPath = sidecarURL
            } else {
                photoSets[idx].editPath = sidecarURL
            }
        }
        updateDerivedState()
    }

    func applyDuckDevelopXMPUpdate(xmpURL: URL, rating: Int?, pick: Int?) {
        let dir = xmpURL.deletingLastPathComponent().standardizedFileURL.path
        let stem = xmpURL.deletingPathExtension().lastPathComponent
        guard let idx = photoSets.firstIndex(where: { set in
            set.baseName.caseInsensitiveCompare(stem) == .orderedSame &&
            (set.mediaFiles.first?.deletingLastPathComponent().standardizedFileURL.path == dir)
        }) else { return }
        if let rating {
            photoSets[idx].rating = (rating == 0) ? nil : rating
        }
        if let pick {
            photoSets[idx].pick = pick
        }
        updateDerivedState()
    }

    func revealPhotoFromDuckDevelop(photoURL: URL) {
        let dir = photoURL.deletingLastPathComponent().standardizedFileURL.path
        let stem = photoURL.deletingPathExtension().lastPathComponent
        if let filteredIdx = filteredPhotoSets.firstIndex(where: { set in
            set.baseName.caseInsensitiveCompare(stem) == .orderedSame &&
            (set.mediaFiles.first?.deletingLastPathComponent().standardizedFileURL.path == dir)
        }) {
            let target = filteredPhotoSets[filteredIdx]
            focusedPhotoIndex = filteredIdx
            selectionAnchorID = target.id
            applyBatchSelection { $0.id == target.id }
            setStatusMessage("Revealed \(target.baseName) from DuckDevelop")
        }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first?.makeKeyAndOrderFront(nil)
    }

    func exportFlaggedViaDuckDevelop(format: String) {
        let flagged = photoSets.filter { $0.pick == 1 }
        let urls = flagged.compactMap { preferredDevelopURL(for: $0) }
        guard !urls.isEmpty else {
            setStatusMessage("No flagged photos to export via DuckDevelop")
            return
        }
        let outDir: URL?
        if let dest = destinationDirectory {
            outDir = dest
        } else {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.message = "Choose destination folder for DuckDevelop \(format) export"
            outDir = (panel.runModal() == .OK) ? panel.url : nil
        }
        guard let destURL = outDir else { return }
        sendToDuckDevelop(action: "export", urls: urls, format: format, quality: 92, outDir: destURL)
    }
}

/// Key for tracking dismissed auto-tag suggestions.
private struct DismissedSuggestionKey: Hashable {
    let photoSetID: UUID
    let tagName: String
}
