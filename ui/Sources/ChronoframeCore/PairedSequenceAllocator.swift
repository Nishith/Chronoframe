import Foundation

/// Hands out a day's sequence numbers so a RAW file and its JPEG/HEIC partner keep one
/// shared base name in the organized library (INV-37).
///
/// Partners are the same as Deduplicate's RAW+JPEG pairs (INV-14): the same source folder
/// and the same base name, one with a RAW extension and the other a companionable photo
/// (`DeduplicatePairDetector`). Organize used to number every file on its own, which gave
/// partners different names and hid the pair from Deduplicate after Organize.
///
/// Only primary (non-duplicate) copies are paired, and only when the RAW is filed on the
/// same day as the partner. A file whose RAW lands on another day is numbered on its own. A second file with an extension already used under a
/// shared number gets a number of its own, so two destinations never differ only by case.
struct PairedSequenceAllocator {
    /// Base-name keys (`<folder>/<base name>`) of the RAW files being planned, per day bucket.
    private var rawPairKeysByDate: [String: Set<String>] = [:]
    private var currentRawPairKeys: Set<String> = []

    private var nextSequence = 1
    private var sharedByKey: [String: (sequence: Int, extensions: Set<String>)] = [:]
    private(set) var lastAssignedSequence: Int?

    /// Records a file that will be planned, before any number is handed out.
    mutating func noteCandidate(sourcePath: String, dateBucket: String) {
        if DeduplicatePairDetector.rawExtensions.contains(MediaLibraryRules.normalizedExtension(for: sourcePath)) {
            rawPairKeysByDate[dateBucket, default: []].insert(Self.pairKey(for: sourcePath))
        }
    }

    /// Starts numbering `dateBucket` at `firstSequence`.
    mutating func startDay(dateBucket: String, firstSequence: Int) {
        currentRawPairKeys = rawPairKeysByDate[dateBucket] ?? []
        nextSequence = firstSequence
        sharedByKey = [:]
        lastAssignedSequence = nil
    }

    /// How many distinct numbers `dateBucket` will use: its file count less the partners that
    /// share a RAW's number. It replays the allocation itself, so sizing (width, overflow
    /// warning, info text) and numbering cannot disagree. `enumeratePaths` visits every primary
    /// file of the day in planning order; it is not called when the day has no RAW to pair with.
    func distinctNumberCount(
        dateBucket: String,
        fileCount: Int,
        enumeratePaths: (_ visit: (String) -> Void) throws -> Void
    ) rethrows -> Int {
        guard rawPairKeysByDate[dateBucket]?.isEmpty == false else { return fileCount }
        var replay = self
        replay.startDay(dateBucket: dateBucket, firstSequence: 1)
        try enumeratePaths { _ = replay.sequence(for: $0) }
        return replay.lastAssignedSequence ?? 0
    }

    mutating func sequence(for sourcePath: String) -> Int {
        let fileExtension = MediaLibraryRules.normalizedExtension(for: sourcePath)
        guard Self.isPairable(fileExtension) else { return takeNext() }
        let key = Self.pairKey(for: sourcePath)
        guard currentRawPairKeys.contains(key) else { return takeNext() }

        if var shared = sharedByKey[key] {
            guard !shared.extensions.contains(fileExtension) else {
                // Same extension as a file already sharing: own number, and the shared entry stays.
                return takeNext()
            }
            shared.extensions.insert(fileExtension)
            sharedByKey[key] = shared
            return shared.sequence
        }
        let sequence = takeNext()
        sharedByKey[key] = (sequence, [fileExtension])
        return sequence
    }

    private mutating func takeNext() -> Int {
        let sequence = nextSequence
        let (next, overflow) = nextSequence.addingReportingOverflow(1)
        nextSequence = overflow ? Int.max : next
        lastAssignedSequence = sequence
        return sequence
    }

    private static func isPairable(_ fileExtension: String) -> Bool {
        DeduplicatePairDetector.rawExtensions.contains(fileExtension)
            || DeduplicatePairDetector.companionablePhotoExtensions.contains(fileExtension)
    }

    /// The same key `DeduplicatePairDetector.groupByBasename` pairs on.
    private static func pairKey(for sourcePath: String) -> String {
        URL(fileURLWithPath: sourcePath).deletingPathExtension().path
    }
}
