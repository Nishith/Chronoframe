import ChronoframeAppCore
import ChronoframeCore
import Foundation

public enum CLIError: LocalizedError, Equatable {
    case usage(String)
    case help(String)
    case cancelled
    case remoteDestinationUnsupported(path: String)

    public var errorDescription: String? {
        switch self {
        case let .usage(message):
            return message
        case let .help(message):
            return message
        case .cancelled:
            return "Cancelled."
        case let .remoteDestinationUnsupported(path):
            return "Chronoframe's command-line tool can't write to a network folder in this version: \(path). "
                + "Use the Chronoframe app for NAS destinations. Nothing was changed."
        }
    }
}

public struct CLIOptions: Equatable, Sendable {
    public static let defaultWorkerCount = 8

    public var sourcePath: String?
    public var destinationPath: String?
    public var profileName: String?
    public var dryRun: Bool
    public var rebuildCache: Bool
    public var verifyCopies: Bool
    public var workerCount: Int
    public var assumeYes: Bool
    public var jsonOutput: Bool
    public var folderStructure: FolderStructure
    public var revertReceiptPath: String?
    public var startFresh: Bool

    public init(
        sourcePath: String? = nil,
        destinationPath: String? = nil,
        profileName: String? = nil,
        dryRun: Bool = false,
        rebuildCache: Bool = false,
        verifyCopies: Bool = true,
        workerCount: Int = CLIOptions.defaultWorkerCount,
        assumeYes: Bool = false,
        jsonOutput: Bool = false,
        folderStructure: FolderStructure = .default,
        revertReceiptPath: String? = nil,
        startFresh: Bool = false
    ) {
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.profileName = profileName
        self.dryRun = dryRun
        self.rebuildCache = rebuildCache
        self.verifyCopies = verifyCopies
        self.workerCount = workerCount
        self.assumeYes = assumeYes
        self.jsonOutput = jsonOutput
        self.folderStructure = folderStructure
        self.revertReceiptPath = revertReceiptPath
        self.startFresh = startFresh
    }

    public var mode: RunMode {
        revertReceiptPath == nil ? (dryRun ? .preview : .transfer) : .revert
    }

    public func runConfiguration() -> RunConfiguration {
        RunConfiguration(
            mode: mode,
            sourcePath: sourcePath ?? "",
            destinationPath: destinationPath ?? "",
            profileName: profileName,
            verifyCopies: verifyCopies,
            parallelTransferEnabled: true,
            workerCount: workerCount,
            folderStructure: folderStructure
        )
    }
}

public enum CLIParser {
    public static let usage = """
    Usage:
      chronoframe --source PATH --dest PATH [--dry-run] [options]
      chronoframe --profile NAME [--dry-run] [options]
      chronoframe --revert RECEIPT_JSON [--dest DEST_ROOT] [--json]

    Options:
      --source PATH
      --dest PATH
      --profile NAME
      --dry-run
      --rebuild-cache
      --skip-verify
      --workers N
      -y, --yes
      --json
      --folder-structure YYYY/MM/DD|YYYY/MM|YYYY|YYYY/Mon/Event|Flat
      --revert RECEIPT_JSON
      --start-fresh
      -h, --help
    """

    /// Recognised flag names. `requireValue` consults this to tell
    /// "user supplied a value that starts with `-`" (legitimate — paths
    /// like `/Volumes/-Backup` exist) apart from "user forgot the value
    /// and the parser would otherwise consume the next flag as a path".
    private static let knownFlags: Set<String> = [
        "-h", "--help",
        "--source", "--dest", "--profile",
        "--dry-run", "--rebuild-cache", "--skip-verify",
        "--workers", "-y", "--yes",
        "--json",
        "--folder-structure",
        "--revert",
        "--start-fresh",
    ]

    public static func parse(_ arguments: [String]) throws -> CLIOptions {
        var options = CLIOptions()
        var index = 0

        func requireValue(after flag: String) throws -> String {
            let valueIndex = index + 1
            guard valueIndex < arguments.count else {
                throw CLIError.usage("Missing value for \(flag).")
            }
            let value = arguments[valueIndex]
            // Reject only when the next arg is itself a known flag — paths
            // and identifiers that legitimately start with `-` (for example
            // `/Volumes/-Backup` or a receipt path the user named with a
            // leading dash) are accepted as values verbatim.
            if knownFlags.contains(value) {
                throw CLIError.usage("Missing value for \(flag); got \(value).")
            }
            index = valueIndex
            return value
        }

        while index < arguments.count {
            let argument = arguments[index]

            // Support `--flag=value` form so values containing arbitrary
            // characters (including a leading `-`) can be passed
            // unambiguously.
            if argument.hasPrefix("--"), let eq = argument.firstIndex(of: "=") {
                let flagName = String(argument[..<eq])
                let value = String(argument[argument.index(after: eq)...])
                try applyInlineValue(flagName: flagName, value: value, into: &options)
                index += 1
                continue
            }

            switch argument {
            case "-h", "--help":
                throw CLIError.help(usage)
            case "--source":
                options.sourcePath = try requireValue(after: argument)
            case "--dest":
                options.destinationPath = try requireValue(after: argument)
            case "--profile":
                options.profileName = try requireValue(after: argument)
            case "--dry-run":
                options.dryRun = true
            case "--rebuild-cache":
                options.rebuildCache = true
            case "--skip-verify":
                options.verifyCopies = false
            case "--workers":
                let rawValue = try requireValue(after: argument)
                guard let workerCount = Int(rawValue) else {
                    throw CLIError.usage("--workers must be an integer.")
                }
                options.workerCount = workerCount
            case "-y", "--yes":
                options.assumeYes = true
            case "--json":
                options.jsonOutput = true
            case "--folder-structure":
                let rawValue = try requireValue(after: argument)
                guard let folderStructure = FolderStructure(rawValue: rawValue) else {
                    throw CLIError.usage("Unsupported folder structure: \(rawValue).")
                }
                options.folderStructure = folderStructure
            case "--revert":
                options.revertReceiptPath = try requireValue(after: argument)
            case "--start-fresh":
                options.startFresh = true
            default:
                throw CLIError.usage("Unknown option: \(argument).")
            }

            index += 1
        }

        normalizePaths(&options)
        try validate(options)
        return options
    }

    /// Applies tilde expansion and Unicode NFC normalization to every
    /// path option after parsing. Scripts launched outside a shell
    /// (`launchd`, the Codex environment) pass `~/Photos` verbatim
    /// rather than the expanded path; APFS returns NFD-decomposed
    /// filenames while CLI consumers commonly pass NFC — both cases
    /// produce silently-wrong destinations without normalization.
    private static func normalizePaths(_ options: inout CLIOptions) {
        options.sourcePath = options.sourcePath.map(normalizedPath)
        options.destinationPath = options.destinationPath.map(normalizedPath)
        options.revertReceiptPath = options.revertReceiptPath.map(normalizedPath)
    }

    private static func normalizedPath(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return expanded.precomposedStringWithCanonicalMapping
    }

    /// Routes a `--flag=value` parse step through the same option-
    /// assignment path the bare `--flag value` form uses. Throws
    /// `CLIError.usage` for flags that don't take a value.
    private static func applyInlineValue(
        flagName: String,
        value: String,
        into options: inout CLIOptions
    ) throws {
        switch flagName {
        case "--source": options.sourcePath = value
        case "--dest": options.destinationPath = value
        case "--profile": options.profileName = value
        case "--workers":
            guard let workerCount = Int(value) else {
                throw CLIError.usage("--workers must be an integer.")
            }
            options.workerCount = workerCount
        case "--folder-structure":
            guard let folderStructure = FolderStructure(rawValue: value) else {
                throw CLIError.usage("Unsupported folder structure: \(value).")
            }
            options.folderStructure = folderStructure
        case "--revert": options.revertReceiptPath = value
        case "-h", "--help", "--dry-run", "--rebuild-cache", "--skip-verify",
             "-y", "--yes", "--json", "--start-fresh":
            throw CLIError.usage("\(flagName) does not take a value.")
        default:
            throw CLIError.usage("Unknown option: \(flagName).")
        }
    }

    private static func validate(_ options: CLIOptions) throws {
        let maxWorkers = max(CLIOptions.defaultWorkerCount, ProcessInfo.processInfo.processorCount * 2)
        guard (1...maxWorkers).contains(options.workerCount) else {
            throw CLIError.usage("--workers must be between 1 and \(maxWorkers) (got \(options.workerCount)).")
        }

        if let receiptPath = options.revertReceiptPath {
            guard !receiptPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError.usage("--revert requires a non-empty receipt path.")
            }
            if let destination = options.destinationPath,
               destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                throw CLIError.usage("--dest must not be empty.")
            }
            // Positive whitelist: `--revert` is compatible only with the
            // explicitly-listed flags. The previous deny-list missed
            // `--skip-verify` and `--folder-structure`, which the revert
            // path silently ignored.
            var rejected: [String] = []
            if options.sourcePath != nil { rejected.append("--source") }
            if options.profileName != nil { rejected.append("--profile") }
            if options.dryRun { rejected.append("--dry-run") }
            if options.rebuildCache { rejected.append("--rebuild-cache") }
            if options.startFresh { rejected.append("--start-fresh") }
            if !options.verifyCopies { rejected.append("--skip-verify") }
            if options.folderStructure != .default { rejected.append("--folder-structure") }
            if !rejected.isEmpty {
                throw CLIError.usage(
                    "--revert can be combined only with --dest, --json, --workers, and --yes. "
                        + "Incompatible flag(s): \(rejected.joined(separator: ", "))."
                )
            }
            return
        }

        if let profileName = options.profileName, !profileName.isEmpty {
            return
        }

        guard let source = options.sourcePath, !source.isEmpty else {
            throw CLIError.usage("Provide --source and --dest, or use --profile.")
        }
        guard let destination = options.destinationPath, !destination.isEmpty else {
            throw CLIError.usage("Provide --dest, or use --profile.")
        }
    }
}

public struct ChronoframeCLI {
    public typealias Output = @Sendable (String) -> Void
    public typealias Input = () -> String?

    /// The CLI is unmetered, deliberately and permanently.
    ///
    /// It is not shipped to customers: `ChronoframeCLI` is not embedded in the
    /// app bundle and not included in the Mac App Store archive, so it is an
    /// internal and testing tool. It also has no way to be metered honestly —
    /// there is no App Store transaction in this process, so there is no
    /// account key, and `EntitlementTrialAuthorizer` would refuse every
    /// non-empty run as `purchaseUnconfirmed` rather than charging anyone.
    ///
    /// Named and declared once rather than constructed at each call site, so
    /// this decision is stated in one place instead of being re-made by
    /// whoever adds the next command.
    private static let authorizer: any TrialAuthorizing = UnrestrictedTrialAuthorizer()

    #if DEBUG
    nonisolated(unsafe) static var volumeClassifier: NASVolumeClassifier = .live
    @MainActor
    static var engineFactory: (any TrialAuthorizing, ProfilesRepository) -> SwiftOrganizerEngine = {
        SwiftOrganizerEngine(authorizer: $0, profilesRepository: $1)
    }
    nonisolated(unsafe) static var jsonEventLine: (RunEvent) throws -> String = JSONLineEmitter.line(for:)
    #else
    static let volumeClassifier: NASVolumeClassifier = .live
    #endif

    @MainActor
    public static func run(
        arguments: [String],
        output: Output = { print($0) },
        input: Input = { readLine() }
    ) async -> Int32 {
        // Detect `--json` before parsing so error output can be formatted
        // as a JSON line in every failure mode (including parse errors
        // for malformed argv). Pipeline consumers in --json mode used to
        // receive free-form English on stdout, corrupting the parse.
        let jsonRequested = arguments.contains("--json")
        do {
            let options = try CLIParser.parse(arguments)
            let terminalStatus = try await run(options: options, output: output, input: input)
            // Finding #4: the exit code must reflect the run's terminal status.
            // A run that completed without throwing can still be incomplete —
            // failed/skipped copies or unreadable sources are surfaced as
            // `.failed` — and automation must be able to detect that. Any other
            // terminal status (or a command that streamed no run) is a success.
            return terminalStatus == .failed ? 1 : 0
        } catch let error as CLIError {
            if case .help = error {
                // --help intentionally bypasses JSON formatting: the help
                // text is meant for humans and is rendered through the
                // same channel either way.
                output(error.localizedDescription)
                return 0
            }
            // PHASE2_FINDINGS.md NEW22 — `.cancelled` deserves its own
            // exit code so callers can tell "user said no at the prompt"
            // apart from "argument parse failed". Both used to return 2.
            if case .cancelled = error {
                if jsonRequested {
                    output(JSONLineEmitter.errorLine(kind: "cancelled", message: error.localizedDescription))
                } else {
                    output(error.localizedDescription)
                }
                return 3
            }
            if jsonRequested {
                output(JSONLineEmitter.errorLine(kind: "usage", message: error.localizedDescription))
            } else {
                output(error.localizedDescription)
            }
            return 2
        } catch {
            let message = UserFacingErrorMessage.message(for: error)
            if jsonRequested {
                output(JSONLineEmitter.errorLine(kind: "operational", message: message))
            } else {
                output(message)
            }
            return 1
        }
    }

    @MainActor
    /// Runs the requested command and returns the run's terminal `RunStatus`
    /// (or `nil` for commands that don't stream a run, e.g. cache rebuild).
    /// Finding #4: the public `run(arguments:)` entry point turns this into the
    /// process exit code.
    @discardableResult
    public static func run(
        options: CLIOptions,
        output: Output = { print($0) },
        input: Input = { readLine() }
    ) async throws -> RunStatus? {
        let profilesRepository = ProfilesRepository()
        if let refusal = try remoteDestinationRefusal(options: options, profilesRepository: profilesRepository) {
            throw refusal
        }

        if let receiptPath = options.revertReceiptPath {
            return try await runRevert(options: options, receiptPath: receiptPath, output: output)
        }

        #if DEBUG
        let engine = engineFactory(authorizer, profilesRepository)
        #else
        let engine = SwiftOrganizerEngine(
            authorizer: authorizer,
            profilesRepository: profilesRepository
        )
        #endif
        let configuration = options.runConfiguration()
        // INV-19 / INV-21: Always resolve profile, verify source/destination
        // disjointness, and acquire DestinationOperationLock before mutating
        // `.organize_cache.db` (e.g. `--rebuild-cache`) or starting a run.
        let preparedRun = try await engine.prepare(configuration)
        var leaseHandedToStream = false
        defer {
            if !leaseHandedToStream {
                preparedRun.lease.release()
            }
        }
        let preflight = preparedRun.preflight

        if options.rebuildCache {
            try clearHashCache(destinationRoot: preflight.resolvedDestinationPath)
            if !options.jsonOutput {
                output("Rebuilt hash cache for \(preflight.resolvedDestinationPath).")
            }
        }

        let stream: AsyncThrowingStream<RunEvent, Error>

        if configuration.mode == .transfer {
            let resumePendingJobs = try transferDecision(
                options: options,
                preflight: preflight,
                output: output,
                input: input
            )
            if options.startFresh || (!resumePendingJobs && preflight.pendingJobCount > 0) {
                try clearCopyJobs(destinationRoot: preflight.resolvedDestinationPath)
            }
            stream = try resumePendingJobs
                ? engine.resume(preflight.configuration)
                : engine.start(preflight.configuration)
        } else {
            stream = try engine.start(preflight.configuration)
        }

        leaseHandedToStream = true
        return try await consumeHoldingLease(
            stream: stream,
            engine: engine,
            lease: preparedRun.lease,
            jsonOutput: options.jsonOutput,
            output: output
        )
    }

    static func resumePrompt(pendingJobCount: Int) -> String {
        pendingJobCount == 1
            ? "Found 1 pending copy job. Resume it? [Y/n/fresh]"
            : "Found \(pendingJobCount) pending copy jobs. Resume them? [Y/n/fresh]"
    }

    private static func transferDecision(
        options: CLIOptions,
        preflight: RunPreflight,
        output: Output,
        input: Input
    ) throws -> Bool {
        if options.startFresh {
            return false
        }

        // JSON-output mode must not block on interactive prompts. The
        // remaining branches in this function would write a human-language
        // prompt string to `output` (the same stdout channel JSON events
        // use) and then block on `input()` waiting for a `readLine()`.
        // A pipeline consumer like Codex or `jq -c .` would receive a
        // non-JSON line mid-stream (corrupting the parse) and the CLI
        // would hang indefinitely on stdin. Fail fast with a usage error
        // when `--json` is set without `--yes`.
        if options.jsonOutput && !options.assumeYes {
            throw CLIError.usage(
                "--json requires --yes; interactive prompts would otherwise corrupt the JSON output stream."
            )
        }

        if preflight.pendingJobCount > 0 {
            if options.assumeYes {
                return true
            }
            output(Self.resumePrompt(pendingJobCount: preflight.pendingJobCount))
            let answer = input()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            switch answer {
            case "", "y", "yes":
                return true
            case "fresh", "f", "start-fresh":
                return false
            default:
                throw CLIError.cancelled
            }
        }

        if !options.assumeYes {
            output("Chronoframe will leave the source untouched and transfer into \(preflight.resolvedDestinationPath). Continue? [y/N]")
            let answer = input()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            guard answer == "y" || answer == "yes" else {
                throw CLIError.cancelled
            }
        }
        return false
    }

    @MainActor
    private static func runRevert(options: CLIOptions, receiptPath: String, output: Output) async throws -> RunStatus? {
        let receiptURL = URL(fileURLWithPath: receiptPath)
        let destinationRoot = try revertDestinationRoot(options: options, receiptPath: receiptPath)
        let rootURL = URL(fileURLWithPath: destinationRoot, isDirectory: true)
        let lease = try DestinationOperationLock.acquire(
            destinationRoot: rootURL,
            surface: "CLI",
            operation: "revert"
        )
        var leaseHandedToStream = false
        defer {
            if !leaseHandedToStream {
                lease.release()
            }
        }
        _ = DestinationRecovery.recoverAndReconcile(destinationRoot: rootURL)
        #if DEBUG
        let engine = engineFactory(authorizer, ProfilesRepository())
        #else
        let engine = SwiftOrganizerEngine(authorizer: authorizer)
        #endif
        let stream = try engine.revert(receiptURL: receiptURL, destinationRoot: destinationRoot)
        leaseHandedToStream = true
        return try await consumeHoldingLease(
            stream: stream,
            engine: engine,
            lease: lease,
            jsonOutput: options.jsonOutput,
            output: output
        )
    }

    @MainActor
    private static func consumeHoldingLease(
        stream: AsyncThrowingStream<RunEvent, Error>,
        engine: SwiftOrganizerEngine,
        lease: DestinationOperationLease,
        jsonOutput: Bool,
        output: Output
    ) async throws -> RunStatus? {
        let cancelTrigger = engine.makeCancellationTrigger()
        var terminalStatus: RunStatus?
        var streamError: Error?
        await withTaskCancellationHandler {
            do {
                terminalStatus = try await consume(stream: stream, jsonOutput: jsonOutput, output: output)
            } catch {
                streamError = error
                // The consumer has stopped (for example an event that could not
                // be encoded), so nothing will drain the stream: stop the run
                // rather than let it copy everything unobserved.
                cancelTrigger()
            }
        } onCancel: {
            cancelTrigger()
        }
        // INV-19: Never release the destination lock while engine workers are
        // still finishing an in-flight file mutation or finalizing a receipt.
        await engine.waitForActiveRunToFinish()
        lease.release()
        if let streamError {
            throw streamError
        }
        return terminalStatus
    }

    /// Streams events to `output` and returns the run's terminal status (from
    /// the final `.complete` event), or `nil` if the stream produced none.
    /// Finding #4: the caller maps this to the process exit code so automation
    /// can tell a genuine success from a partial/failed run.
    @discardableResult
    private static func consume(
        stream: AsyncThrowingStream<RunEvent, Error>,
        jsonOutput: Bool,
        output: Output
    ) async throws -> RunStatus? {
        var terminalStatus: RunStatus?
        for try await event in stream {
            if case let .complete(summary) = event {
                terminalStatus = summary.status
            }
            if jsonOutput {
                #if DEBUG
                output(try jsonEventLine(event))
                #else
                output(try JSONLineEmitter.line(for: event))
                #endif
            } else if let line = HumanLineEmitter.line(for: event) {
                output(line)
            }
        }
        return terminalStatus
    }

    /// The CLI never writes to a network or unclassifiable destination in this
    /// version; the app owns the remote copy policy and the share lease.
    static func remoteDestinationRefusal(destinationPath: String, classifier: NASVolumeClassifier) -> CLIError? {
        let observation = classifier.classify(URL(fileURLWithPath: destinationPath))
        return observation.kind != .local ? .remoteDestinationUnsupported(path: destinationPath) : nil
    }

    /// Resolves every destination the run could write to, without creating
    /// anything. With a named profile the engine uses the profile's own
    /// destination and ignores `--dest`, while `--rebuild-cache` clears the
    /// `--dest` cache, so both are classified. `nil` means nothing to refuse,
    /// so the normal validation errors still apply.
    private static func remoteDestinationRefusal(
        options: CLIOptions,
        profilesRepository: ProfilesRepository
    ) throws -> CLIError? {
        if let receiptPath = options.revertReceiptPath {
            let destination = try revertDestinationRoot(options: options, receiptPath: receiptPath)
            return remoteDestinationRefusal(destinationPath: destination, classifier: volumeClassifier)
        }

        var destinations: [String] = []
        if let profileName = options.profileName, !profileName.isEmpty,
           let profile = try profilesRepository.loadProfiles().first(where: { $0.name == profileName }) {
            destinations.append(profile.destinationPath)
        }
        if let explicit = options.destinationPath, !explicit.isEmpty {
            destinations.append(explicit)
        }
        for destination in destinations {
            if let refusal = remoteDestinationRefusal(destinationPath: destination, classifier: volumeClassifier) {
                return refusal
            }
        }
        return nil
    }

    private static func clearHashCache(destinationRoot: String) throws {
        let databaseURL = URL(fileURLWithPath: destinationRoot, isDirectory: true)
            .appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
        let database = try OrganizerDatabase(url: databaseURL)
        defer { database.close() }
        try database.clearCache()
    }

    /// Routed through the shared helper so the app and the CLI cannot drift on
    /// what "Start Fresh" does to a metered run's evidence. The CLI installs no
    /// reconciler, so for it this is exactly the truncation it always was.
    private static func clearCopyJobs(destinationRoot: String) throws {
        try DestinationRecovery.settleAndDiscardQueue(
            destinationRoot: URL(fileURLWithPath: destinationRoot, isDirectory: true)
        )
    }

    /// The destination a revert is confined to: `--dest` when given, otherwise
    /// the folder that holds the receipt's `.organize_logs`. An organize
    /// receipt does not record its destination root, so a receipt that is not
    /// inside a `.organize_logs` folder gives no trustworthy boundary; using
    /// the receipt's own folder would let a receipt kept in, say, the home
    /// folder authorise deletions anywhere under it.
    private static func revertDestinationRoot(options: CLIOptions, receiptPath: String) throws -> String {
        if let destination = options.destinationPath {
            guard !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError.usage("--dest must not be empty.")
            }
            return destination
        }
        let directory = URL(fileURLWithPath: receiptPath).deletingLastPathComponent()
        guard directory.lastPathComponent == EngineArtifactLayout.chronoframeDefault.logsDirectoryName else {
            throw CLIError.usage(
                "This receipt is not inside a \(EngineArtifactLayout.chronoframeDefault.logsDirectoryName) folder, "
                    + "so Chronoframe can't tell which library it belongs to. "
                    + "Pass --dest with the destination folder to revert it. Nothing was changed."
            )
        }
        return directory.deletingLastPathComponent().path
    }
}
