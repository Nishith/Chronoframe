import Foundation

// Reviewer sample library (B13). Local only: not bundled in the app, not run
// in CI, no network. Walkthrough: docs/REVIEWER_SAMPLE_LIBRARY.md.
//
//   swift run --package-path ui ChronoframeSampleLibraryTool generate <new-folder>
//   swift run --package-path ui ChronoframeSampleLibraryTool damage <organized-folder>
//   swift run --package-path ui ChronoframeSampleLibraryTool restore <organized-folder>

@main
struct SampleLibraryTool {
    static let usage = """
    Usage:
      ChronoframeSampleLibraryTool generate <new-or-empty-folder>
          Writes the reviewer sample library: synthetic pictures, no download.
      ChronoframeSampleLibraryTool damage <organized-folder>
          Changes one byte in one organized sample photo, so Verify has
          something to find, and records what it changed. Refuses if a
          change is already recorded.
      ChronoframeSampleLibraryTool restore <organized-folder>
          Puts that byte back (only if it is still the byte damage wrote)
          and deletes the record.
    """

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            print(try run(arguments))
        } catch let error as SampleLibraryError {
            FileHandle.standardError.write(Data("\(error.description)\n".utf8))
            exit(1)
        } catch ToolUsage.invalid {
            FileHandle.standardError.write(Data("\(usage)\n".utf8))
            exit(2)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }

    enum ToolUsage: Error {
        case invalid
    }

    static func run(_ arguments: [String]) throws -> String {
        guard arguments.count == 2 else { throw ToolUsage.invalid }
        let folder = URL(fileURLWithPath: (arguments[1] as NSString).expandingTildeInPath).standardizedFileURL
        switch arguments[0] {
        case "generate":
            try SampleLibraryGenerator.generate(into: folder)
            return summary(root: folder)
        case "damage":
            let result = try SampleLibraryDamager.damage(in: folder)
            let relative = relativePath(of: result.file, in: folder)
            return """
            Changed one byte in \(relative)
              offset \(result.offset): 0x\(String(format: "%02X", result.oldByte)) -> 0x\(String(format: "%02X", result.newByte)); file dates kept.
            Run Check Now in Verify. Run restore on this folder to put the byte back.
            """
        case "restore":
            let result = try SampleLibraryDamager.restore(in: folder)
            let relative = relativePath(of: result.file, in: folder)
            return """
            Put the byte back in \(relative)
              offset \(result.offset): 0x\(String(format: "%02X", result.oldByte)) -> 0x\(String(format: "%02X", result.newByte)); file dates kept.
            """
        default:
            throw ToolUsage.invalid
        }
    }

    /// `file` relative to `folder`, comparing resolved paths so `/tmp` and
    /// `/private/tmp` agree. Falls back to the full path.
    static func relativePath(of file: URL, in folder: URL) -> String {
        let prefix = folder.resolvingSymlinksInPath().path + "/"
        let path = file.resolvingSymlinksInPath().path
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : file.path
    }

    static func summary(root: URL) -> String {
        var lines = ["Sample library written to \(root.path)", ""]
        for feature in SampleFeature.allCases {
            let entries = SampleLibrarySpec.entries.filter { $0.features.contains(feature) }
            guard !entries.isEmpty else { continue }
            lines.append("\(feature.rawValue):")
            lines += entries.map { entry in
                if case let .copy(of: original) = entry.content {
                    return "  \(entry.path)  (copy of \(original))"
                }
                return "  \(entry.path)"
            }
        }
        lines.append("")
        lines.append("\(SampleLibrarySpec.entries.count) files. Walkthrough: docs/REVIEWER_SAMPLE_LIBRARY.md")
        return lines.joined(separator: "\n")
    }
}
