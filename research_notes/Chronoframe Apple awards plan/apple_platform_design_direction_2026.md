# Apple platform design direction and developer technologies for macOS, late 2026 (macOS 27) and toward WWDC 2027

Research date: 2026-12-06. Method note: in this session only developer.apple.com could be fetched. apple.com, 9to5mac, MacRumors, TechRadar, MacStories, Ars Technica, DF and vendor sites all failed DNS (not on the session network allowlist). Facts below come from fetched developer.apple.com pages (WWDC26 session transcripts and developer news) plus a few WebSearch snippets, which are marked "snippet only". Fetch results were summarised by a small model, so exact API spellings should be verified in Apple documentation before shipping. Naming caveat: Apple's own pages say "2027 releases" / "27 releases" (macOS 27, iOS 27, Xcode 27) for the WWDC26 OS generation.

## 1. Current macOS release and what WWDC 2026 introduced for Mac developers

### Takeaway
The WWDC26 (June 8-12, 2026) OS generation is macOS 27 (marketed name "Golden Gate" per search snippets, not confirmed on an Apple page I could open). It is Apple silicon only, refines the 2025 Liquid Glass design rather than replacing it, and pushes Siri/App Intents/Spotlight-semantic-index adoption, the Foundation Models framework (now with image input), and a new SwiftUI document and reordering stack. Apple's Oct-Dec 2026 developer news confirms 27.x point releases and a Siri AI developer preview in 27.3 betas.

### Cited Findings
**Release identity and timing**
- macOS 27 was announced at WWDC 2026 under the name "Golden Gate"; keynote June 8, 2026; conference June 8-12. Snippet only, not fetched. — [WebSearch result for TechRadar](https://techradar.com/computing/mac-os/macos-27-golden-gate-announced-at-wwdc-2026-heres-everything-you-need-to-know); [9to5Mac](https://9to5mac.com/2026/06/08/apple-announces-macos-golden-gate-27/)
- A MacRumors listing referenced "Apple Releases macOS Golden Gate 27.2.1" in November 2026, implying the OS shipped publicly before that. Snippet only; the exact public release date was NOT verified. — [MacRumors WWDC roundup](https://www.macrumors.com/roundup/wwdc/)
- Apple developer news Nov 3, 2026 says Siri AI is in beta in macOS 27.3 (developer preview begins with the 27.3 betas). — [Apple Developer News: Siri AI is now open to all developers](https://developer.apple.com/news/?id=gdk2umrf)
- Intel is gone: macOS Tahoe (macOS 26) was the last release supporting Intel Macs; Apple now focuses on one architecture. — [WWDC26 Platforms State of the Union (102)](https://developer.apple.com/videos/play/wwdc2026/102)
- Mac App Store can now accept Apple silicon-only binaries (smaller downloads, one architecture to test). — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)
- Press framing (snippet only): TechRadar called the release less exciting than usual, mainly performance and AI; search was rebuilt across Spotlight, Photos and Mail. — [TechRadar via search](https://techradar.com/computing/mac-os/macos-27-golden-gate-announced-at-wwdc-2026-heres-everything-you-need-to-know)

**Design language changes in macOS 27 (refinement of 2025 Liquid Glass)**
- Liquid Glass diffuses complex backgrounds better, adds a darkened edge and brighter specular highlights; apps already using Liquid Glass get this without recompiling. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)
- New user-facing Settings slider from "ultra clear" to "fully tinted"; Liquid Glass adapts to Reduce Transparency and Increase Contrast. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102); [WWDC26 269](https://developer.apple.com/videos/play/wwdc2026/269)
- Sidebars extend to window edges, refract content/wallpaper, regain accent-color tinted icons; List/Label provide this automatically with per-item tint. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102); [WWDC26 289](https://developer.apple.com/videos/play/wwdc2026/289/)
- Every macOS window gets a tighter, uniform corner radius. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)
- Scroll edge effect: a uniform toolbar-area treatment appears when content scrolls under floating bars; automatic `NSScrollEdgeEffectStyle` resolves to hard edge when free-floating title text is in the title bar. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102); [WWDC26 289](https://developer.apple.com/videos/play/wwdc2026/289/)
- macOS 27 supports the "show borders" environment value for custom controls. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)
- Menus: icons hidden by default (minimal set for key actions); SwiftUI opt-in via `.labelStyle(.titleAndIcon)`. — [WWDC26 269](https://developer.apple.com/videos/play/wwdc2026/269); [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)
- Interactive Liquid Glass: custom glass elements can be marked interactive (subtle bounce on click, tuned for the pointer on Mac); apply to controls, not all glass. — [WWDC26 269](https://developer.apple.com/videos/play/wwdc2026/269); [WWDC26 289](https://developer.apple.com/videos/play/wwdc2026/289/)
- Inactive windows dim icons/text like iPad; `appearsActive` environment value for custom dimming. — [WWDC26 269](https://developer.apple.com/videos/play/wwdc2026/269)
- Concentricity in AppKit: `NSViewCornerConfiguration`, `NSViewCornerRadius.containerConcentric(_:)`, `.uniformCorners(radius:)`. — [WWDC26 289](https://developer.apple.com/videos/play/wwdc2026/289/)
- Support for the old (pre-Liquid Glass) design is being removed; apps recompiled with Xcode 27 automatically use Liquid Glass. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)
- App icons: sharper updated Liquid Glass rendering; Icon Composer supports multi-layer Liquid Glass icons with refraction/content-effect annotations and an interactive preview for earlier releases. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)

**SwiftUI (WWDC26 "What's new in SwiftUI", session 269)**
- Toolbars adapt to window resizing: `.visibilityPriority(.high)`, `ToolbarOverflowMenu`, pinned placement (`topBarPinnedTrailing` shown in iOS context; Mac availability must be checked), `.toolbarMinimizeBehavior`. — [WWDC26 269](https://developer.apple.com/videos/play/wwdc2026/269)
- Resizability: SwiftUI apps gain Mac/iPad resizability largely automatically; Xcode 27 Previews add resize handles. — [WWDC26 269](https://developer.apple.com/videos/play/wwdc2026/269)
- New document stack building on `FileDocument`/`ReferenceFileDocument`: `WritableDocument` (`snapshot(contentType:)`, `writer(configuration:)`), `ReadableDocument`, `DocumentReader/Writer`; writes are `async`, nonisolated, receive previous+current snapshot for incremental writes and a `Subprogress`; `DocumentCreationSource`, `NewDocumentButton`, `DocumentGroupLaunchScene`; first-class direct file-URL access. — [WWDC26 269](https://developer.apple.com/videos/play/wwdc2026/269)
- Reordering: `.reorderable()` + `.reorderContainer(for:)` with `ReorderDifference`, works in List and LazyVGrid. — [WWDC26 269](https://developer.apple.com/videos/play/wwdc2026/269)
- Drag and drop (session 271): `dragContainer(for:)`, `dragPreviewsFormation`, `dropPreviewsFormation`, `dragConfiguration`, `dropConfiguration`; transcript says three of these are available on macOS 26+ while dragConfiguration/dropConfiguration macOS availability is not stated. — [WWDC26 271](https://developer.apple.com/videos/play/wwdc2026/271/)
- Performance/data: lazy `@State` (State is now a macro; back-ported to macOS 14), unified `ContentBuilder` (faster type-checking), `AsyncImage` caching by default, item-bound `alert`/`confirmationDialog`. — [WWDC26 269](https://developer.apple.com/videos/play/wwdc2026/269)
- Xcode 27 ships agent skills (SwiftUI Specialist, What's New in SwiftUI) and an accessibility specialist. — [WWDC26 269](https://developer.apple.com/videos/play/wwdc2026/269); [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)
- Related sessions exist: 321 "Dive into lazy stacks and scrolling with SwiftUI", 322 "Compose advanced graphics effects with SwiftUI", 370 TextKit, 268 "Profile, fix, and verify: Improve app responsiveness with Instruments". Content not read. — [WWDC26 video index](https://developer.apple.com/videos/wwdc2026/)

**AppKit (session 289 "Modernize your AppKit app")**
- Replace `mouseDown:` overrides with modern selection/menu/drag APIs; new `NSTextSelectionManager` in macOS 27; `NSControl.Event`, `NSGestureRecognizer`; full keyboard navigation (`window.autorecalculatesKeyViewLoop = true`); status-item expanded interface session API. — [WWDC26 289](https://developer.apple.com/videos/play/wwdc2026/289/)
- State restoration via `NSWindowRestoration` (opt in, `encodeRestorableState(with:)`, `restoreWindow(withIdentifier:state:completionHandler:)`, always call the completion handler); `preventsApplicationTerminationWhenModal = false` for non-essential modals so quit is not blocked. — [WWDC26 289](https://developer.apple.com/videos/play/wwdc2026/289/)

**App Intents, Shortcuts, Spotlight, Siri**
- Spotlight semantic index: Apple Intelligence uses it to organise personal context; entities conforming to `IndexedEntity` plus entity schemas (`@AppEntity`) become discoverable with attribution to your app; intent schemas (`@AppIntent`) let Siri understand requests without custom phrases; View Annotations API links on-screen content ("this photo") to entities. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)
- Session 345: `RelevantEntities`, `ValueRepresentation` for Transferable entities, `EntityCollection<T>` (passes only IDs; a 1,000-photo tag demo went "almost instant"), `@UnionValue`, `SyncableEntity`, `LongRunningIntent` (beyond 30 s, progress as a Live Activity, builds on `ProgressReportingIntent`), `CancellableIntent`, `ExecutionTargets`. — [WWDC26 345](https://developer.apple.com/videos/play/wwdc2026/345/)
- Related sessions: 343 advanced App Intents for Siri; 240 App Schemas; 295 `AppIntentsTesting`; 344 code-along; 310 "What's new in Shortcuts"; 246 "LLM search using Core Spotlight". Content not read. — [WWDC26 video index](https://developer.apple.com/videos/wwdc2026/)
- Siri AI Developer Preview (Nov 3, 2026): any developer can connect an app via App Intents; works with any entity in the Spotlight semantic index; beta in macOS 27.3; requires Apple Intelligence-enabled device; supported languages English, French, Japanese, Korean, Portuguese, Spanish; customer ship "in a few months"; App Store submission opens spring (2027). — [Apple Developer News](https://developer.apple.com/news/?id=gdk2umrf)
- Widgets are mentioned only as an App Intents surface; Live Activities session 223 and WidgetKit 277 exist; Mac-specific content not read. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102); [WWDC26 video index](https://developer.apple.com/videos/wwdc2026/)

**Apple Intelligence / on-device models**
- Foundation Models framework: on-device model accepts images (`Attachment(NSImage/CGImage/URL...)`), Vision-backed `OCRTool`/`BarcodeReaderTool`, local Spotlight RAG tool, `PrivateCloudComputeLanguageModel` (32,000-token context; requires entitlement; no cloud cost for developers under 2 million first-time downloads), third-party models (Anthropic, Google) via `LanguageModel` protocol Swift packages, Dynamic Profiles, `usage`/`tokenCount(for:)`, new `fm` CLI in macOS 27, Python SDK. macOS availability of each API is not stated in the transcript. — [WWDC26 241](https://developer.apple.com/videos/play/wwdc2026/241/)
- Core AI (new framework for running custom models on device, Python conversion tools); MLX adds Metal 4 / Neural Accelerator support and multi-Mac scaling. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)
- Vision (session 237): `GenerateIterativeSegmentationRequest`, `GenerateObjectnessBasedSaliencyImageRequest` (salient-object boxes, usable for smart crops/thumbnails). The session does NOT cover duplicate detection, similarity or aesthetic scoring. — [WWDC26 237](https://developer.apple.com/videos/play/wwdc2026/237/)
- Core Image RAW 9 decoder (tiled Core ML demosaic+denoise on the Neural Engine) ships in macOS 27, opt-in via `CIRAWFilter.decoderVersion = .version9`; export guidance `cacheIntermediates: false`, higher `memoryLimit`. — [WWDC26 305](https://developer.apple.com/videos/play/wwdc2026/305/)

**PhotoKit / Photos (WWDC26 Camera and Photo Technologies group lab, 8018)**
- No dedicated Photos/PhotoKit session in the catalog. Lab Q&A: AI-edit (Clean Up, Reframe) info recorded in IPTC alongside EXIF; no PhotoKit API to query/fetch by keyword yet; `PHAssetResourceChoice` (transcript garbled it as "OriginalResourceChoice") selects which resource of a RAW+JPEG asset is "original"; new asset `rating` property (unset, 1-5) set via `PHAssetChangeRequest`; no API to decode Photos adjustment plists. Recommends add-only authorization first, then readWrite when needed. Exact symbol names unverified (auto-transcript). — [WWDC26 8018](https://developer.apple.com/videos/play/wwdc2026/8018/)

**Privacy/security, file access**
- Oct 2, 2026 and Nov 16, 2026 developer news: Apple will add additional controls so Full Disk Access requires very explicit user action, citing AI-agent risk; no effective date or API given in the Oct 2 post (Nov 16 post titled "Updates to Device Control and Data Access, and Full Disk Access in macOS" not opened). — [Apple Developer News Oct 2](https://developer.apple.com/news/?id=p6zjojqw); [news index](https://developer.apple.com/news/)
- Group lab 8009 (Privacy and Security), 347 "Secure your app: mitigate risks to agentic features" exist; content not read. — [WWDC26 video index](https://developer.apple.com/videos/wwdc2026/)

**Hardware note**
- Oct 28, 2026 Apple Developer news "Say hello to Touch on Mac" announces a MacBook Pro with touch; developers told to "start getting ready"; no APIs, dates or requirements on the page. Linked hub: developer.apple.com/touch-on-mac/ (not fetched). — [Apple Developer News](https://developer.apple.com/news/?id=i9boeiqc)

**App Store product page**
- Oct 5, 2026: new product page headers and search-result creative assets, App Store Connect Preview tool and Asset Library; header shown as available on iOS/iPadOS 27 (Mac availability not stated); Custom Product Pages, Product Page Optimization. — [Apple Developer News](https://developer.apple.com/news/?id=ljpl7kyn); [WWDC26 205](https://developer.apple.com/videos/play/wwdc2026/205/)

### Inferences
- Because Apple says apps recompile into Liquid Glass automatically and old-design support is being removed, "standard controls plus system toolbars/sidebars" is now baseline, not differentiation; differentiation moves to concentricity, scroll-edge handling, restoration, keyboard navigation and App Intents depth.
- The new SwiftUI document stack (incremental writes, `Subprogress`) is oriented to document apps; a folder-based utility like Chronoframe is not a natural fit but the reorder/drag APIs and toolbar overflow APIs apply.
- Photos rating/RAW+JPEG resource APIs and the Full Disk Access tightening both bear directly on a photo organiser's Photos import and external-drive/NAS access story.

### Gaps
- Official macOS 27 marketing name, public release date and exact current version (27.2.1 is only a search snippet). apple.com/newsroom and macOS release notes could not be fetched.
- Mac-specific availability for many new APIs (toolbar pinned placement, Foundation Models image input, `dragConfiguration`) was not stated in the transcripts.
- File-provider, security-scoped bookmark, background-task (BGTaskScheduler/XPC) changes: no WWDC26 session or news item found on these; not covered. SMB/NAS-related changes: nothing found.
- Widgets/Control Center controls/Live Activities on Mac specifics: not read.
- Accessibility Nutrition Labels on the App Store: not mentioned on any page fetched (see section 5).

## 2. HIG hallmarks of a great Mac app

### Takeaway
The only HIG-adjacent primary source I could read was the WWDC26 "Principles of great design" session (250) and AppKit session 289; the HIG pages themselves were not fetched. Apple's nine stated principles (Purpose, Agency, Responsibility, Familiarity, Flexibility, Simplicity, Craft, Delight, Longevity) map cleanly onto safety-first utility behaviour.

### Cited Findings
- Session 250 lists nine principles: Purpose, Agency ("easy undo and confirmation for destructive actions"), Responsibility (privacy, ask only for what's necessary, anticipate harm), Familiarity, Flexibility, Simplicity (removing friction, not minimalism), Craft, Delight, Longevity. The Mac-specific examples in my fetch were the summarising model's applications, not Apple statements (the page says the video gives no Mac-specific guidance). — [WWDC26 250](https://developer.apple.com/videos/play/wwdc2026/250/)
- Apple expects keyboard navigation, restorable windows and non-blocking quit on Mac (see session 289 items above). — [WWDC26 289](https://developer.apple.com/videos/play/wwdc2026/289/)
- Search placement guidance for a split-view library app: trailing toolbar search, scopes for lightweight filtering, tokens for people/places/dates (paired with visible filters), recent searches in a menu on Mac, content-unavailable search view echoing the query. Session says no specific APIs; the API mapping was the summariser's sketch. — [WWDC26 292](https://developer.apple.com/videos/play/wwdc2026/292/)
- Naming guidance session exists: "Craft clear names for features and labels in your app" (290). Not read. — [WWDC26 video index](https://developer.apple.com/videos/wwdc2026/)

### Inferences
- HIG topics requested (Quick Look, inspectors, onboarding, empty states, progress, typography) are not sourced here; treat as unverified.

### Gaps
- developer.apple.com/design/human-interface-guidelines pages were not fetched; toolbars, sidebars, inspectors, Quick Look, undo, Settings, onboarding, progress, destructive confirmation, empty states, typography, color, materials, motion, Icon Composer guidance remain unsourced here.

## 3. What Apple praised in 2025-2026 (awards)

### Takeaway
The 2026 App Store Award for Mac App of the Year went to Things 3; Mac finalists were Paste and Ulysses; no photo or file-utility app appears among Mac winners/finalists. Apple's written citations were not available on the pages I could open.

### Cited Findings
- App Store Awards announced Dec 3, 2026. Mac App of the Year: Things 3 (Cultured Code); finalists Paste - Limitless Clipboard (Paste Team) and Ulysses (Ulysses GmbH & Co. KG). Mac Game of the Year: Big Walk (House House); finalists Blue Prince, Crimson Desert Enhanced. Other: Mockup - UI/UX Design (iPad App of the Year, also on Mac), Consume Me (Cultural Impact Games, iPhone/Mac), PowerWash Simulator (Apple Arcade). — [App Store Awards 2026 page](https://developer.apple.com/app-store/app-store-awards-2026/); [announcement](https://developer.apple.com/news/?id=asa-winners-2026)
- That page does not include Apple's citations (reasons). — [App Store Awards 2026 page](https://developer.apple.com/app-store/app-store-awards-2026/)
- 2026 Apple Design Awards (announced June 2026; one app and one game per category, 36 finalists): winners per snippets: Delight and Fun grug (Ocho); Inclusivity Guitar Wiz (praised for Dynamic Type, Increased Contrast, Differentiate Without Color); Innovation NBA app (Vision Pro); Interaction Moonlitt; Social Impact Primary: News in Depth; Visuals and Graphics Tide Guide: Charts & Tables. Snippet only; no Mac-specific winner identified; finalist lists inconsistent across regional pages. — [Apple Newsroom (search snippets)](https://www.apple.com/newsroom/2026/06/apple-reveals-winners-of-the-2026-apple-design-awards/)
- "Enhance your presence on the App Store" (205) and other sessions are the stated route to product-page polish. — [WWDC26 205](https://developer.apple.com/videos/play/wwdc2026/205/)

### Inferences
- Mac winners are craft-heavy productivity tools with long track records (Things 3, Ulysses, Paste); the ADA Inclusivity example explicitly cites system accessibility settings, so those are citable signals.

### Gaps
- Apple's citation text for Things 3, Paste, Ulysses; "Behind the Design" pieces; 2025 award citations; App Store Today features. Not retrievable (apple.com blocked; developer page lacked citations).

## 4. Craft of best photo/media management apps

### Takeaway
I could not retrieve any primary or reputable source on Photomator, Pixelmator Pro, Darkroom, Lightroom, Capture One, RAW Power, Photo Mechanic, PowerPhotos, PhotoSweeper, Hazel, Mylio, Peakto or Excire. Only Gemini 2 yielded snippets.

### Cited Findings
- Gemini 2 (v2.10.0, $19.99/year per an April 2026 comparison, free tier only scans/reviews) was slower than a rival free tool on a 200 GB scan (about 20.6 s vs 11.1 s) and heavier on memory; vendor-linked source, treat cautiously. — [Nektony comparison via search](https://nektony.com/reviews/gemini-2-vs-duplicate-file-finder)
- Gemini 2's App Store listing claims detection of duplicate and similar files including Photos, Music and external drives. — [App Store listing](https://apps.apple.com/app/id1090488118)
- Apple's Core Image RAW 9 and Vision saliency APIs (above) are the platform tools photo apps would use for quality previews/smart thumbnails. — [WWDC26 305](https://developer.apple.com/videos/play/wwdc2026/305/); [WWDC26 237](https://developer.apple.com/videos/play/wwdc2026/237/)

### Inferences
- None beyond noting the metric (scan time, memory) that competitors are compared on.

### Gaps
- Everything else in the question: thumbnails, comparison UI, metadata display, keyboard review, undo/safety messaging, progress, trust presentation for each named app. Needs product pages and reviews (blocked in this session).

## 5. Accessibility, localization, privacy, performance table stakes

### Takeaway
Apple's 2026 materials stress Liquid Glass adapting to Reduce Transparency/Increase Contrast, custom-control accessibility (label/value/actions/feedback), and keyboard navigation. Whether Accessibility Nutrition Labels, privacy labels or localization are formal featuring criteria could not be verified.

### Cited Findings
- Custom control accessibility: expose purpose (label), value, actions (traits/custom actions), feedback (announcements); provide alternatives to direct-touch gestures; test with VoiceOver; Voice Control/Full Keyboard Access/macOS specifics not covered. — [WWDC26 220](https://developer.apple.com/videos/play/wwdc2026/220/)
- Xcode 27 Previews can check layouts at accessibility text sizes; accessibility specialist agent skill. — [WWDC26 102](https://developer.apple.com/videos/play/wwdc2026/102)
- 2026 ADA Inclusivity winner cited Dynamic Type, Increased Contrast, Differentiate Without Color. Snippet only. — [Apple Newsroom](https://www.apple.com/newsroom/2026/06/apple-reveals-winners-of-the-2026-apple-design-awards/)
- Session 213 "Translate your app using agents in Xcode" exists (localization tooling), not read. — [WWDC26 video index](https://developer.apple.com/videos/wwdc2026/)
- Privacy: PCC stores no prompts and is independently verifiable; Photos lab recommends add-only access before readWrite; FDA to be gated by explicit user action. — [WWDC26 241](https://developer.apple.com/videos/play/wwdc2026/241/); [WWDC26 8018](https://developer.apple.com/videos/play/wwdc2026/8018/); [Developer News](https://developer.apple.com/news/?id=p6zjojqw)
- Performance: Instruments session 268, lazy stacks 321, MetricKit session 222 "Meet the new MetricKit"; contents not read. — [WWDC26 video index](https://developer.apple.com/videos/wwdc2026/)

### Gaps
- Accessibility Nutrition Labels (introduced 2025 per my background knowledge; no 2026 source fetched and no mention on the developer news list); privacy nutrition label requirements; localization criteria for featuring. No source found.

## 6. WWDC 2027 expectations (rumor)

### Takeaway
No credible WWDC 2027 reporting was found. The only fetched forward-looking primary facts are Apple's own: Siri AI customer launch and App Store submission "in spring," and Touch on Mac hardware prep.

### Cited Findings
- Not rumor, Apple-stated: Siri AI ships to customers "in a few months" after Nov 3, 2026; App Store submission for Siri AI integrations opens in spring. — [Apple Developer News](https://developer.apple.com/news/?id=gdk2umrf)
- Not rumor, Apple-stated: touch-capable MacBook Pro announced to developers Oct 28, 2026 with prep resources coming. — [Apple Developer News](https://developer.apple.com/news/?id=i9boeiqc)
- Rumor (pre-WWDC26, not WWDC27): a MacRumors "macOS 27 rumors" article existed May 1, 2026; not opened. — [MacRumors](https://www.macrumors.com/2026/05/01/macos-27-rumors)

### Inferences (speculation, label as such)
- Touch on Mac plus tighter FDA controls and resizable-everything suggest apps should already audit hit-target sizes, non-pointer interaction and narrowly scoped file access (security-scoped bookmarks) before WWDC 2027.

### Gaps
- Any WWDC 2027 / macOS 28 rumor. Not found.
