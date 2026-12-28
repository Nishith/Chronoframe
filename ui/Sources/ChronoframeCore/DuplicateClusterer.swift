import Foundation

/// Time-windowed similarity clusterer. Sorts candidates by capture date and
/// considers each pair within `±timeWindowSeconds`. A pair is "similar" if
/// the dHash Hamming distance is within the threshold AND the Vision
/// feature-print distance is within the threshold. Connected components
/// (union-find) become clusters. Singletons are dropped.
public enum DuplicateClusterer {
    /// Pluggable distance comparator so tests can supply a deterministic
    /// stand-in for Vision (which would otherwise need real image data).
    public typealias FeaturePrintDistance = @Sendable (Data, Data) -> Double?
    public typealias FeaturePrintDataProvider = @Sendable (String) -> Data?

    public static func cluster(
        candidates: [PhotoCandidate],
        configuration: DeduplicateConfiguration,
        burstWindowSeconds: Int = 10,
        folderPriority: [String: Int] = [:],
        featurePrintDistance: FeaturePrintDistance? = nil,
        featurePrintDataProvider: FeaturePrintDataProvider? = nil
    ) -> [DuplicateCluster] {
        // Pair members are committed alongside their primary, so when BOTH
        // halves are present in `candidates` (e.g. RAW+JPEG), we cluster only
        // on the lexicographically first half and attach its partner back when
        // emitting. When a partner is NOT in `candidates` (e.g. Live Photo
        // `.MOV` files, which are excluded from photo clustering), the sole
        // present half MUST still participate regardless of path ordering
        // (CF-19: `IMG_1.heic > IMG_1.MOV` in ASCII).
        let candidatesByPath = Dictionary(uniqueKeysWithValues: candidates.map { ($0.path, $0) })
        let primaries = candidates.filter { candidate in
            guard let partner = candidate.pairedPath, candidatesByPath[partner] != nil else {
                return true
            }
            return candidate.path < partner
        }

        let sorted = primaries.sorted(by: isListedBefore)
        guard sorted.count > 1 else { return [] }

        var unionFind = UnionFind(count: sorted.count)
        let burstMode = configuration.burstModeEnabled
        let timeWindow = TimeInterval(configuration.timeWindowSeconds)
        let defaultDistanceCache = VisionFeaturePrintDistanceCache()
        let featurePrintCache = FeaturePrintDataCache(provider: featurePrintDataProvider)

        // Build dHash prefix buckets to avoid O(N^2) full comparison.
        let prefixBits = 8
        var dhashBuckets: [UInt8: [Int]] = [:]
        for i in 0..<sorted.count {
            guard let dhash = sorted[i].dhash else { continue }
            if burstMode, sorted[i].captureDate == nil { continue }
            let prefix = UInt8(truncatingIfNeeded: dhash >> (64 - prefixBits))
            dhashBuckets[prefix, default: []].append(i)
        }

        // Capture pairwise distances keyed by index for post-hoc grouping.
        var rawMatches: [(i: Int, j: Int, match: PairwiseMatch)] = []

        let bucketKeys = Array(dhashBuckets.keys)
        for bi in 0..<bucketKeys.count {
            let keyA = bucketKeys[bi]
            let groupA = dhashBuckets[keyA]!
            for bj in bi..<bucketKeys.count {
                let keyB = bucketKeys[bj]
                let prefixDist = (keyA ^ keyB).nonzeroBitCount
                if prefixDist > configuration.dhashHammingThreshold { continue }
                let groupB = dhashBuckets[keyB]!
                for idxA in groupA {
                    let lhs = sorted[idxA]
                    guard let lhsHash = lhs.dhash else { continue }
                    for idxB in groupB {
                        guard bi != bj || idxB > idxA else { continue }
                        let rhs = sorted[idxB]

                        var timeDelta: TimeInterval?
                        if let lhsDate = lhs.captureDate, let rhsDate = rhs.captureDate {
                            timeDelta = abs(rhsDate.timeIntervalSince(lhsDate))
                        }

                        if burstMode, let td = timeDelta, td > timeWindow {
                            continue
                        }
                        guard let rhsHash = rhs.dhash else { continue }

                        let hammingDist = PerceptualHash.hammingDistance(lhsHash, rhsHash)
                        if hammingDist > configuration.dhashHammingThreshold {
                            continue
                        }

                        guard
                            let lhsPrint = featurePrintData(for: lhs, cache: featurePrintCache),
                            let rhsPrint = featurePrintData(for: rhs, cache: featurePrintCache)
                        else {
                            continue
                        }
                        let distance = featurePrintDistance?(lhsPrint, rhsPrint)
                            ?? defaultDistanceCache.distance(
                                lhsPath: lhs.path,
                                lhsData: lhsPrint,
                                rhsPath: rhs.path,
                                rhsData: rhsPrint
                            )
                        guard let distance else { continue }
                        if distance <= configuration.similarityThreshold {
                            unionFind.union(idxA, idxB)
                            rawMatches.append((
                                i: idxA, j: idxB,
                                match: PairwiseMatch(
                                    lhsPath: lhs.path, rhsPath: rhs.path,
                                    visionDistance: distance, dhashDistance: hammingDist,
                                    timeDeltaSeconds: timeDelta
                                )
                            ))
                        }
                    }
                }
            }
        }

        // Group pairwise matches by final union-find component root.
        var pairwiseMatchesByRoot: [Int: [PairwiseMatch]] = [:]
        for (i, _, match) in rawMatches {
            let root = unionFind.find(i)
            pairwiseMatchesByRoot[root, default: []].append(match)
        }

        // Group by component root.
        var componentMembers: [Int: [Int]] = [:]
        for index in 0..<sorted.count {
            let root = unionFind.find(index)
            componentMembers[root, default: []].append(index)
        }

        var clusters: [DuplicateCluster] = []
        for (root, indices) in componentMembers where indices.count > 1 {
            var members: [PhotoCandidate] = []
            for index in indices {
                let primary = sorted[index]
                members.append(primary)
                if let partnerPath = primary.pairedPath, let partner = candidatesByPath[partnerPath] {
                    members.append(partner)
                }
            }
            let kind = clusterKind(for: members, burstWindowSeconds: burstWindowSeconds)
            let suggested = suggestKeeperIDs(for: members, folderPriority: folderPriority)
            let bytes = bytesIfPruned(members: members, keeperIDs: Set(suggested))
            var cluster = DuplicateCluster(
                kind: kind,
                members: members.sorted(by: isListedBefore),
                suggestedKeeperIDs: suggested,
                bytesIfPruned: bytes
            )
            cluster.annotation = ClusterAnnotator.annotate(
                cluster: cluster,
                pairwiseMatches: pairwiseMatchesByRoot[root] ?? [],
                configuration: configuration
            )
            clusters.append(cluster)
        }

        return clusters.sorted(by: isListedBefore)
    }

    /// Build clusters for byte-identical files using the existing file
    /// identity (size + BLAKE2b digest). Each group of more than one path
    /// that shares a `FileIdentity` becomes one `exactDuplicate` cluster.
    public static func exactDuplicateClusters(
        candidatesByIdentity: [FileIdentity: [PhotoCandidate]],
        folderPriority: [String: Int] = [:]
    ) -> [DuplicateCluster] {
        let clusters = candidatesByIdentity.values.compactMap { members -> DuplicateCluster? in
            guard members.count > 1 else { return nil }
            let suggested = suggestKeeperIDs(for: members, folderPriority: folderPriority)
            var cluster = DuplicateCluster(
                kind: .exactDuplicate,
                members: members.sorted { $0.path < $1.path },
                suggestedKeeperIDs: suggested,
                bytesIfPruned: bytesIfPruned(members: members, keeperIDs: Set(suggested))
            )
            cluster.annotation = ClusterAnnotation(
                confidence: .high,
                matchReason: MatchReason(kind: .exactDuplicate),
                keeperReason: ClusterAnnotator.buildKeeperReason(cluster: cluster)
            )
            return cluster
        }
        // A dictionary's order changes between launches (chronoframe-planning#102).
        return clusters.sorted(by: isListedBefore)
    }

    /// Capture date, then path, so that the order is the same after every scan.
    private static func isListedBefore(_ lhs: PhotoCandidate, _ rhs: PhotoCandidate) -> Bool {
        let lhsDate = lhs.captureDate ?? .distantPast
        let rhsDate = rhs.captureDate ?? .distantPast
        if lhsDate != rhsDate { return lhsDate < rhsDate }
        return lhs.path < rhs.path
    }

    private static func isListedBefore(_ lhs: DuplicateCluster, _ rhs: DuplicateCluster) -> Bool {
        switch (lhs.members.first, rhs.members.first) {
        case let (lhsFirst?, rhsFirst?):
            return isListedBefore(lhsFirst, rhsFirst)
        case (nil, _?):
            return true
        default:
            return false
        }
    }

    static func clusterKind(for members: [PhotoCandidate], burstWindowSeconds: Int) -> ClusterKind {
        let dates = members.compactMap { $0.captureDate }
        guard let first = dates.min(), let last = dates.max() else { return .nearDuplicate }
        return last.timeIntervalSince(first) <= TimeInterval(burstWindowSeconds) ? .burst : .nearDuplicate
    }

    static func suggestKeeperIDs(
        for members: [PhotoCandidate],
        folderPriority: [String: Int] = [:]
    ) -> [String] {
        guard let best = members.sorted(by: { isPreferredKeeper($0, $1, folderPriority: folderPriority) }).first else { return [] }
        return [best.id]
    }

    static func isPreferredKeeper(
        _ lhs: PhotoCandidate,
        _ rhs: PhotoCandidate,
        folderPriority: [String: Int] = [:]
    ) -> Bool {
        // Video keepers must never use photo-quality signals (sharpness,
        // faces, expressions, RAW, or file size), which are absent or
        // meaningless for video. Exact-video clusters are byte-identical,
        // so the surviving copy is chosen by configured source-folder
        // priority, then deterministically by path. The richer
        // transformed-resolution / data-rate ranking lands with perceptual
        // video matching (Milestone 2).
        if lhs.mediaKind == .video || rhs.mediaKind == .video {
            return isPreferredVideoKeeper(lhs, rhs, folderPriority: folderPriority)
        }

        let lhsArea = pixelArea(for: lhs)
        let rhsArea = pixelArea(for: rhs)
        let lhsFace = lhs.faceScore ?? 0
        let rhsFace = rhs.faceScore ?? 0

        if lhs.qualityScore != rhs.qualityScore { return lhs.qualityScore > rhs.qualityScore }
        if lhs.sharpness != rhs.sharpness { return lhs.sharpness > rhs.sharpness }
        if lhs.size != rhs.size { return lhs.size > rhs.size }
        if lhsArea != rhsArea { return lhsArea > rhsArea }
        if lhsFace != rhsFace { return lhsFace > rhsFace }
        // Expression tiebreakers (Feature 2)
        let lhsEyes = lhs.eyesOpenScore ?? 0
        let rhsEyes = rhs.eyesOpenScore ?? 0
        if lhsEyes != rhsEyes { return lhsEyes > rhsEyes }
        let lhsSmile = lhs.smileScore ?? 0
        let rhsSmile = rhs.smileScore ?? 0
        if lhsSmile != rhsSmile { return lhsSmile > rhsSmile }
        if lhs.isRaw != rhs.isRaw { return lhs.isRaw }
        // INV-14: among otherwise tied copies, the one with a RAW/MOV partner
        // is kept, so the lone copy is the one removed and a partner is
        // never trashed for lack of a keeper that owns one.
        if (lhs.pairedPath != nil) != (rhs.pairedPath != nil) { return lhs.pairedPath != nil }
        // Configured source-folder priority (lower number wins) breaks ties
        // before alphabetical path order, matching video keeper selection (CF-42).
        let lhsPriority = lhs.folderRoot.flatMap { folderPriority[$0] } ?? Int.max
        let rhsPriority = rhs.folderRoot.flatMap { folderPriority[$0] } ?? Int.max
        if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
        return lhs.path < rhs.path
    }

    /// Keeper preference for video candidates. Milestone 1 only forms exact
    /// (byte-identical) video clusters, where every copy is interchangeable in
    /// content — so the surviving copy is the one in the highest-priority
    /// configured source folder (lower `priority` number wins), falling back to
    /// deterministic path order. Photo-quality signals are never consulted.
    static func isPreferredVideoKeeper(
        _ lhs: PhotoCandidate,
        _ rhs: PhotoCandidate,
        folderPriority: [String: Int] = [:]
    ) -> Bool {
        // 1. Configured source-folder priority (lower number wins).
        let lhsPriority = lhs.folderRoot.flatMap { folderPriority[$0] } ?? Int.max
        let rhsPriority = rhs.folderRoot.flatMap { folderPriority[$0] } ?? Int.max
        if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
        // 2. Higher transformed resolution (keeps the 4K over a 1080p
        //    re-export). Inert for exact clusters, whose copies are
        //    byte-identical and carry no pixel dimensions.
        let lhsArea = pixelArea(for: lhs)
        let rhsArea = pixelArea(for: rhs)
        if lhsArea != rhsArea { return lhsArea > rhsArea }
        // 3. Prefer the less aggressively compressed representation when the
        //    display resolution is equal. File size is deliberately not used.
        let lhsRate = lhs.videoEstimatedDataRate ?? 0
        let rhsRate = rhs.videoEstimatedDataRate ?? 0
        if lhsRate != rhsRate { return lhsRate > rhsRate }
        // 4. Prefer the file whose track exposed more useful metadata.
        let lhsCompleteness = lhs.videoMetadataCompleteness ?? 0
        let rhsCompleteness = rhs.videoMetadataCompleteness ?? 0
        if lhsCompleteness != rhsCompleteness { return lhsCompleteness > rhsCompleteness }
        // 5. Deterministic final tiebreak.
        return lhs.path < rhs.path
    }

    static func bytesIfPruned(members: [PhotoCandidate], keeperIDs: Set<String>) -> Int64 {
        members.filter { !keeperIDs.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    private static func pixelArea(for candidate: PhotoCandidate) -> Int64 {
        Int64(max(0, candidate.pixelWidth ?? 0)) * Int64(max(0, candidate.pixelHeight ?? 0))
    }

    public static let defaultFeaturePrintDistance: FeaturePrintDistance = { @Sendable lhs, rhs in
        try? VisionFeaturePrinter.distance(lhs, rhs)
    }

    private static func featurePrintData(
        for candidate: PhotoCandidate,
        cache: FeaturePrintDataCache
    ) -> Data? {
        candidate.featurePrintData ?? cache.data(for: candidate.path)
    }
}

private final class FeaturePrintDataCache: @unchecked Sendable {
    private let provider: DuplicateClusterer.FeaturePrintDataProvider?
    private var cache: [String: Data] = [:]
    private var missing: Set<String> = []

    init(provider: DuplicateClusterer.FeaturePrintDataProvider?) {
        self.provider = provider
    }

    func data(for path: String) -> Data? {
        if let cached = cache[path] {
            return cached
        }
        if missing.contains(path) {
            return nil
        }
        guard let data = provider?(path) else {
            missing.insert(path)
            return nil
        }
        cache[path] = data
        return data
    }
}

/// Compact union-find with path compression + union-by-rank.
private struct UnionFind {
    private var parent: [Int]
    private var rank: [Int]

    init(count: Int) {
        parent = Array(0..<count)
        rank = Array(repeating: 0, count: count)
    }

    mutating func find(_ x: Int) -> Int {
        var root = x
        while parent[root] != root { root = parent[root] }
        var current = x
        while parent[current] != root {
            let next = parent[current]
            parent[current] = root
            current = next
        }
        return root
    }

    mutating func union(_ a: Int, _ b: Int) {
        let rootA = find(a)
        let rootB = find(b)
        guard rootA != rootB else { return }
        if rank[rootA] < rank[rootB] {
            parent[rootA] = rootB
        } else if rank[rootA] > rank[rootB] {
            parent[rootB] = rootA
        } else {
            parent[rootB] = rootA
            rank[rootA] += 1
        }
    }
}
