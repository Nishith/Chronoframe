#if canImport(ChronoframeCore)
import ChronoframeCore
#endif

/// Counts the files protected folders keep (INV-35, for display only): those the reviewed plan
/// would remove with no folder protected, and keeps with these folders protected.
///
/// Only a group that touches a protected file can differ, and groups that share no file, pair or
/// sidecar plan independently of each other. So the groups are split once per scan and
/// protected-folder list, and a decision replans only the ones it touched, not the whole review.
struct DeduplicateProtectionKeptCounter {
    /// Groups that share a file, pair partner or sidecar, with at least one protected file.
    private struct Component {
        var clusters: [DuplicateCluster] = []
        var choices: Choices?
        var removedWithoutProtection: Set<String> = []
    }

    /// Everything of the person's that the component's plan reads.
    private struct Choices: Equatable {
        var approved: [Bool] = []
        var keptWhole: [Bool] = []
        var decisions: [DedupeDecision?] = []
        var pairKeeps: [Bool] = []
    }

    private let unprotected: DeduplicateConfiguration
    private let snapshot: DeduplicateScanSnapshot
    private let suggested: [String: DedupeDecision]
    private let suggestedUnprotected: [String: DedupeDecision]
    private var components: [Component] = []
    private var componentByPath: [String: Int] = [:]
    /// Groups handed to the planner so far.
    private(set) var plannedClusterCount = 0

    init(
        clusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration,
        snapshot: DeduplicateScanSnapshot,
        protection: DeduplicationProtection
    ) {
        var unprotected = configuration
        unprotected.protectedFolders = []
        self.unprotected = unprotected
        self.snapshot = snapshot

        // Union-find over every path the planner can tie together.
        var parents: [String: String] = [:]
        func root(of path: String) -> String {
            var current = path
            while let parent = parents[current], parent != current {
                parents[current] = parents[parent]
                current = parents[current] ?? parent
            }
            if parents[current] == nil { parents[current] = current }
            return current
        }
        func join(_ lhs: String, _ rhs: String) {
            let left = root(of: lhs)
            let right = root(of: rhs)
            if left != right { parents[right] = left }
        }
        var sidecars = Set(snapshot.sidecarOwners.keys)
        for cluster in clusters {
            guard let first = cluster.members.first?.path else { continue }
            for member in cluster.members {
                join(first, member.path)
                if let partner = member.pairedPath { join(first, partner) }
                for sidecar in member.sidecarPaths {
                    join(first, sidecar)
                    sidecars.insert(sidecar)
                }
            }
        }
        for (sidecar, owners) in snapshot.sidecarOwners {
            for owner in owners { join(sidecar, owner) }
        }
        // Spellings that differ only in case are one sidecar to the planner.
        var spellings: [String: String] = [:]
        for sidecar in sidecars {
            let key = DeduplicatePairDetector.canonicalSidecarKey(for: sidecar)
            if let other = spellings[key] { join(other, sidecar) } else { spellings[key] = sidecar }
        }
        for (partner, owners) in snapshot.livePhotoPartnerOwners {
            for owner in owners { join(partner, owner) }
        }

        let paths = Array(parents.keys)
        let protectedRoots = Set(paths.filter { protection.contains($0) }.map { root(of: $0) })
        var indexByRoot: [String: Int] = [:]
        var affected: [DuplicateCluster] = []
        for cluster in clusters {
            guard let first = cluster.members.first?.path else { continue }
            let componentRoot = root(of: first)
            guard protectedRoots.contains(componentRoot) else { continue }
            let index = indexByRoot[componentRoot] ?? components.count
            if index == components.count {
                indexByRoot[componentRoot] = index
                components.append(Component())
            }
            components[index].clusters.append(cluster)
            affected.append(cluster)
        }
        for path in paths {
            if let index = indexByRoot[root(of: path)] { componentByPath[path] = index }
        }
        suggested = DeduplicationPlanner.suggestedDecisions(for: affected, configuration: configuration).byPath
        suggestedUnprotected = DeduplicationPlanner.suggestedDecisions(for: affected, configuration: unprotected).byPath
    }

    mutating func count(
        reviewedPlan: DeduplicationPlan,
        decisions: DedupeDecisions,
        approvedClusterIDs: Set<DuplicateCluster.ID>,
        keptWholeClusterIDs: Set<DuplicateCluster.ID>
    ) -> Int {
        var changed: [Int] = []
        for index in components.indices {
            var choices = Choices()
            for cluster in components[index].clusters {
                choices.approved.append(approvedClusterIDs.contains(cluster.id))
                choices.keptWhole.append(keptWholeClusterIDs.contains(cluster.id))
                for member in cluster.members {
                    choices.decisions.append(decisions.byPath[member.path])
                    choices.pairKeeps.append(member.pairedPath.map(decisions.pairKeepOverrides.contains) ?? false)
                }
            }
            guard choices != components[index].choices else { continue }
            components[index].choices = choices
            components[index].removedWithoutProtection = []
            changed.append(index)
        }
        replan(changed, decisions: decisions, approvedClusterIDs: approvedClusterIDs, keptWholeClusterIDs: keptWholeClusterIDs)

        let planned = Set(reviewedPlan.items.map(\.path))
        return components.reduce(0) { total, component in
            total + component.removedWithoutProtection.filter { !planned.contains($0) }.count
        }
    }

    private mutating func replan(
        _ changed: [Int],
        decisions: DedupeDecisions,
        approvedClusterIDs: Set<DuplicateCluster.ID>,
        keptWholeClusterIDs: Set<DuplicateCluster.ID>
    ) {
        let clusters = changed.flatMap { components[$0].clusters }
        let reviewed = clusters.filter { approvedClusterIDs.contains($0.id) }
        guard !reviewed.isEmpty else { return }
        let keptWholePaths = Set(reviewed
            .filter { cluster in
                keptWholeClusterIDs.contains(cluster.id)
                    && cluster.members.allSatisfy { decisions.byPath[$0.path] == .keep }
            }
            .flatMap { $0.members.map(\.path) })
        var byPath: [String: DedupeDecision] = [:]
        for cluster in reviewed {
            for member in cluster.members {
                guard let decision = decisions.byPath[member.path] else { continue }
                let isStillTheSuggestion = decision == suggested[member.path] && !keptWholePaths.contains(member.path)
                byPath[member.path] = isStillTheSuggestion ? suggestedUnprotected[member.path] : decision
            }
        }
        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: byPath, pairKeepOverrides: decisions.pairKeepOverrides),
            clusters: reviewed,
            configuration: unprotected,
            snapshot: snapshot,
            fanoutProtectedPaths: Set(clusters
                .filter { !approvedClusterIDs.contains($0.id) }
                .flatMap { $0.members.map(\.path) })
        )
        plannedClusterCount += reviewed.count
        for item in plan.items {
            if let index = componentByPath[item.path] {
                components[index].removedWithoutProtection.insert(item.path)
            }
        }
    }
}
