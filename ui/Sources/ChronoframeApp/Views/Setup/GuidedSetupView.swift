#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import SwiftUI

/// The two questions a person with nothing set up answers before the normal
/// screens: where the photos are, and where the organized copy should go. It
/// only chooses folders through the existing coordinator paths and measures the
/// chosen folder read-only; nothing is copied here.
struct GuidedSetupView: View {
    let appState: AppState
    @Binding var didOnboard: Bool
    @ObservedObject private var setupStore: SetupStore
    @State private var model: GuidedSetupModel
    @State private var isChoosingSource = false
    /// The source the store held when the screen last moved to the second question, so a later
    /// change to it can only have come from outside the screen.
    @State private var acknowledgedSourcePath = ""
    @State private var isStarting = false
    /// A fixed starting state for renders. While it is set nothing is measured, so the screen shows
    /// exactly the estimate and free space it was given.
    private let fixedModel: GuidedSetupModel?

    init(appState: AppState, didOnboard: Binding<Bool>, fixedModel: GuidedSetupModel? = nil) {
        self.appState = appState
        self._didOnboard = didOnboard
        self._setupStore = ObservedObject(wrappedValue: appState.setupStore)
        self._model = State(initialValue: fixedModel ?? GuidedSetupModel())
        self.fixedModel = fixedModel
    }

    /// The state the copy is built from: the view's own step and measurements, with the folders the
    /// store actually holds.
    private var current: GuidedSetupModel {
        var value = model
        value.sourcePath = setupStore.sourcePath
        value.destinationPath = setupStore.destinationPath
        return value
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Layout.sectionSpacing) {
                switch model.step {
                case .source:
                    sourceStep
                case .destination:
                    destinationStep
                }

                Button("Use the full setup screen") {
                    didOnboard = true
                }
                .buttonStyle(.link)
                .accessibilityIdentifier(AccessibilityIdentifiers.Guided.useFullSetup)
            }
            .padding(DesignTokens.Layout.contentPadding)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .task(id: measurementRoot) { await measureFolder() }
        .task(id: freeSpaceKey) { await refreshFreeSpace() }
        .onChange(of: setupStore.sourcePath) { _, path in
            // A source added from the menu ends guided setup on either question, the same as a drop (SetupView's onDrop).
            if GuidedSetupModel.sourceAddedElsewhereEndsGuidedSetup(
                step: model.step,
                isChoosingSource: isChoosingSource,
                sourcePath: path,
                acknowledgedSourcePath: acknowledgedSourcePath
            ) {
                didOnboard = true
            }
        }
    }

    // MARK: Source step

    private var sourceStep: some View {
        let copy = current
        return VStack(alignment: .leading, spacing: DesignTokens.Layout.sectionSpacing) {
            heading(copy)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(GuidedSourcePlace.allCases, id: \.self) { place in
                    Button {
                        chooseSource(place)
                    } label: {
                        // A card, a symbol and a chevron: on the macOS 26 SDK a
                        // plain full-width bordered button is a flat grey capsule
                        // that reads as disabled (chronoframe-planning#71).
                        HStack(spacing: 10) {
                            Image(systemName: GuidedSourcePlace.symbolName(for: place))
                                .foregroundStyle(DesignTokens.ColorSystem.accentAction)
                                .frame(width: 20)
                                .accessibilityHidden(true)
                            placeLabel(place)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(ChoiceCardButtonStyle())
                    .disabled(isChoosingSource)
                    .accessibilityIdentifier(AccessibilityIdentifiers.Guided.source(place))
                }
            }

            Button("My photos are in the Apple Photos app") {
                chooseApplePhotos()
            }
            .buttonStyle(.link)
            .accessibilityIdentifier(AccessibilityIdentifiers.Guided.sourceApplePhotos)
        }
    }

    @ViewBuilder
    private func placeLabel(_ place: GuidedSourcePlace) -> some View {
        switch place {
        case .pictures: Text("Pictures Folder")
        case .desktop: Text("Desktop")
        case .downloads: Text("Downloads")
        case .externalDrive: Text("An External Drive")
        case .other: Text("Somewhere Else…")
        }
    }

    // MARK: Destination step

    private var destinationStep: some View {
        let copy = current
        return VStack(alignment: .leading, spacing: DesignTokens.Layout.sectionSpacing) {
            heading(copy)

            if let measureLine = copy.measureLine {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if copy.isMeasuring {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: measureLine)
                        .scaledFont(.body)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Button("Choose a Folder…") {
                    Task { await appState.chooseDestinationFolder() }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier(AccessibilityIdentifiers.Guided.destinationChoose)

                if !copy.destinationPath.isEmpty {
                    Text(verbatim: copy.destinationPath)
                        .scaledFont(.mono)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                if let spaceLine = copy.spaceLine {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if copy.spaceIsWarning {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                                .accessibilityHidden(true)
                        }
                        Text(verbatim: spaceLine)
                            .scaledFont(.body)
                            .foregroundStyle(
                                copy.spaceIsWarning
                                    ? DesignTokens.ColorSystem.inkPrimary
                                    : DesignTokens.ColorSystem.inkSecondary
                            )
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    start()
                } label: {
                    Text(verbatim: copy.primaryTitle)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!copy.canContinue || isStarting)
                .accessibilityIdentifier(AccessibilityIdentifiers.Guided.start)

                if copy.sourceKind == .folder {
                    Text("Nothing is copied in this step. A very large collection can take 5 to 15 minutes to read.")
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button("Back") {
                goBack()
            }
            .buttonStyle(.link)
        }
    }

    private func heading(_ copy: GuidedSetupModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: copy.title)
                .scaledFont(.title)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: copy.body)
                .scaledFont(.subtitle)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Actions

    private func chooseSource(_ place: GuidedSourcePlace) {
        guard !isChoosingSource else { return }
        isChoosingSource = true
        Task {
            let directory = GuidedSetupModel.startingDirectory(
                for: place,
                home: FolderAccessService.realHomeDirectoryURL()
            )
            let chosen = await appState.chooseSourceFolder(openingAt: directory)
            isChoosingSource = false
            if chosen {
                enterDestinationStep(sourceKind: .folder)
            }
        }
    }

    private func chooseApplePhotos() {
        enterDestinationStep(sourceKind: .applePhotos)
    }

    private func enterDestinationStep(sourceKind: GuidedSourceKind) {
        model.sourceKind = sourceKind
        acknowledgedSourcePath = setupStore.sourcePath
        model.estimate = nil
        model.clearDestinationFreeBytes()
        model.isMeasuring = sourceKind == .folder
        model.step = .destination
    }

    /// Leaving the step ends the measurement: its task id becomes nil, which cancels it.
    private func goBack() {
        model.step = .source
        model.isMeasuring = false
        model.estimate = nil
        model.clearDestinationFreeBytes()
    }

    private func start() {
        guard !isStarting else { return }
        isStarting = true
        let sourceKind = model.sourceKind
        didOnboard = true
        switch sourceKind {
        case .folder:
            Task {
                await appState.startPreview(fromSetup: true)
                isStarting = false
            }
        case .applePhotos:
            appState.navigate(to: .photos)
            isStarting = false
        }
    }

    // MARK: Measuring

    /// The folder to measure: only the one the person chose, and only on the destination step.
    private var measurementRoot: String? {
        guard fixedModel == nil,
              model.step == .destination,
              model.sourceKind == .folder,
              !setupStore.sourcePath.isEmpty
        else { return nil }
        return setupStore.sourcePath
    }

    /// Never measure a drive's root or the list of every mounted volume.
    private static func isMeasurable(_ path: String) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return standardized != "/" && standardized != "/Volumes"
    }

    /// Runs the read-only estimate off the main actor. Cancelling this task (the step is left, or the
    /// view goes away) cancels the walk, which stops within a few hundred entries.
    private func measureFolder() async {
        guard let path = measurementRoot else { return }
        model.estimate = nil
        guard Self.isMeasurable(path) else {
            model.isMeasuring = false
            return
        }
        model.isMeasuring = true
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let work = Task.detached(priority: .utility) {
            FolderSizeEstimator.estimate(root: root, isCancelled: { Task.isCancelled })
        }
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard !Task.isCancelled else { return }
        model.estimate = result
        model.isMeasuring = false
    }

    private var freeSpaceKey: String {
        guard fixedModel == nil, model.step == .destination else { return "" }
        return setupStore.destinationPath
    }

    private func refreshFreeSpace() async {
        let path = freeSpaceKey
        guard !path.isEmpty else { return }
        let free = await Task.detached(priority: .utility) {
            PhotosExportExecutor.liveFreeSpace(at: URL(fileURLWithPath: path, isDirectory: true))
        }.value
        guard !Task.isCancelled else { return }
        model.recordDestinationFreeBytes(free, for: path)
    }
}

extension GuidedSourcePlace {
    /// The SF Symbol shown before each place in guided setup.
    static func symbolName(for place: GuidedSourcePlace) -> String {
        switch place {
        case .pictures: return "photo.on.rectangle"
        case .desktop: return "menubar.dock.rectangle"
        case .downloads: return "arrow.down.circle"
        case .externalDrive: return "externaldrive"
        case .other: return "folder"
        }
    }
}
