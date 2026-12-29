import Foundation

enum PlanningPathBuilder {
    static func buildDestinationPath(
        for sourcePath: String,
        destinationRoot: String,
        dateBucket: String,
        sequence: Int,
        duplicateDirectoryName: String?,
        namingRules: PlannerNamingRules,
        folderStructure: FolderStructure = .yyyyMMDD,
        sourceRoot: String? = nil,
        chosenFolders: Set<String> = [],
        eventNameOverride: String? = nil,
        minimumSequenceWidth: Int? = nil
    ) -> String {
        let fileExtension = URL(fileURLWithPath: sourcePath).pathExtension
        let suffix = fileExtension.isEmpty ? "" : ".\(fileExtension)"
        let sequenceString = formatSequence(
            sequence,
            minimumWidth: minimumSequenceWidth ?? namingRules.sequenceWidth
        )

        var path = URL(fileURLWithPath: destinationRoot, isDirectory: true)
        if let duplicateDirectoryName {
            path.appendPathComponent(duplicateDirectoryName, isDirectory: true)
        }

        if dateBucket == namingRules.unknownDateDirectoryName {
            path.appendPathComponent(namingRules.unknownDateDirectoryName, isDirectory: true)
            if folderStructure == .yyyyMonEvent {
                let event = eventSubpath(
                    sourcePath: sourcePath,
                    sourceRoot: sourceRoot,
                    chosenFolders: chosenFolders,
                    eventNameOverride: eventNameOverride
                )
                if !event.isEmpty {
                    path.appendPathComponent(event, isDirectory: true)
                }
            }
            let filename = "\(namingRules.unknownFilenamePrefix)\(sequenceString)\(suffix)"
            return path.appendingPathComponent(filename).path
        }

        let filename = "\(dateBucket)_\(sequenceString)\(suffix)"
        let components = dateBucket.split(separator: "-")

        switch folderStructure {
        case .yyyyMMDD:
            if components.count == 3 {
                path.appendPathComponent(String(components[0]), isDirectory: true)
                path.appendPathComponent(String(components[1]), isDirectory: true)
                path.appendPathComponent(String(components[2]), isDirectory: true)
            }
        case .yyyyMM:
            if components.count == 3 {
                path.appendPathComponent(String(components[0]), isDirectory: true)
                path.appendPathComponent(String(components[1]), isDirectory: true)
            }
        case .yyyy:
            if components.count == 3 {
                path.appendPathComponent(String(components[0]), isDirectory: true)
            }
        case .yyyyMonEvent:
            if components.count == 3,
               let monthInt = Int(components[1]),
               (1...12).contains(monthInt) {
                path.appendPathComponent(String(components[0]), isDirectory: true)
                path.appendPathComponent(monthAbbreviation(monthInt), isDirectory: true)
                let event = eventSubpath(
                    sourcePath: sourcePath,
                    sourceRoot: sourceRoot,
                    chosenFolders: chosenFolders,
                    eventNameOverride: eventNameOverride
                )
                if !event.isEmpty {
                    path.appendPathComponent(event, isDirectory: true)
                }
            }
        case .flat:
            break
        }

        return path.appendingPathComponent(filename).path
    }

    static func formatSequence(_ sequence: Int, minimumWidth: Int) -> String {
        let raw = String(sequence)
        guard minimumWidth > raw.count else { return raw }
        if raw.hasPrefix("-") {
            return "-" + String(repeating: "0", count: minimumWidth - raw.count) + raw.dropFirst()
        }
        return String(repeating: "0", count: minimumWidth - raw.count) + raw
    }

    static func maxSequence(for width: Int) -> Int {
        Int(pow(10.0, Double(width))) - 1
    }

    /// Returns the immediate event-like segment below the selected source root:
    /// parent folder name of `sourcePath` relative to `sourceRoot`, or "" when the
    /// file sits directly inside `sourceRoot`.
    static func eventSubpath(sourcePath: String, sourceRoot: String) -> String {
        eventSubpath(sourcePath: sourcePath, sourceRoot: sourceRoot, chosenFolders: [], eventNameOverride: nil)
    }

    /// The items behind a staged source in the form `chosenFolders` compares.
    static func chosenFolderSet(_ paths: [String]) -> Set<String> {
        Set(paths.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path })
    }

    private static func eventSubpath(
        sourcePath: String,
        sourceRoot: String?,
        chosenFolders: Set<String>,
        eventNameOverride: String?
    ) -> String {
        if let eventName = sanitizedEventName(eventNameOverride), !eventName.isEmpty {
            return eventName
        }

        guard let sourceRoot else {
            return ""
        }

        let parentURL = URL(fileURLWithPath: sourcePath)
            .deletingLastPathComponent()
            .standardizedFileURL
        let rootURL = URL(fileURLWithPath: sourceRoot, isDirectory: true)
            .standardizedFileURL

        if parentURL.path == rootURL.path {
            return ""
        }
        // A folder (or loose file) the person chose is a source root of its own,
        // so its name is no event (chronoframe-planning#139).
        if !chosenFolders.isEmpty,
           chosenFolders.contains(parentURL.path)
            || chosenFolders.contains(URL(fileURLWithPath: sourcePath).standardizedFileURL.path) {
            return ""
        }
        let parentName = parentURL.lastPathComponent
        guard parentName != ".", parentName != "..", parentName != "/" else {
            return ""
        }
        // "Photos from 2019" is Google Takeout's sorting, not an event.
        guard !EventSuggestionEngine.isTakeoutYearFolder(named: parentName) else { return "" }
        return parentName
    }

    static func sanitizedEventName(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let invalid = CharacterSet(charactersIn: "/:")
            .union(.newlines)
            .union(.controlCharacters)
        let parts = trimmed.components(separatedBy: invalid)
        let sanitized = parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        guard !sanitized.isEmpty, sanitized != ".", sanitized != ".." else {
            return nil
        }
        return sanitized
    }

    private static let monthAbbreviations = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    private static func monthAbbreviation(_ month: Int) -> String {
        monthAbbreviations[month - 1]
    }
}
