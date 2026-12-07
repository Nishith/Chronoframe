# Apple HIG, App Store editorial requirements and competitor craft for a Mac photo-organizer/deduplicator (as of 2026-12-06)

Method note: HIG pages were read through the developer.apple.com JSON data endpoints (via a summarizing fetch tool, so quotes are as the tool returned them; spot-check before publishing verbatim). Base URL pattern: https://developer.apple.com/tutorials/data/design/human-interface-guidelines/<topic>.json (human URL: https://developer.apple.com/design/human-interface-guidelines/<topic>). Items marked "snippet only" come from search summaries. "[inference]" marks my own reasoning.

## HIG: Mac-specific design and core components

### Takeaway
Apple's Mac guidance asks for resizable/hideable windows, a complete menu bar, keyboard-first operation, user personalization (toolbar customization) and large-display density. Under Liquid Glass (macOS 26, refined June 2026 for macOS 27), sidebars/toolbars should use system chrome, not custom backgrounds. HIG revision dates: Sidebars updated June 8, 2026; Toolbars updated for Liquid Glass Dec 16, 2025; Designing for macOS change log Oct 28, 2026 (touch input).

### Cited Findings
**Designing for macOS** — [HIG](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos)
- "Leverage large displays to present more content in fewer nested levels and with less need for modality, while maintaining a comfortable information density that doesn't make people strain to view the content they want."
- "Let people resize, hide, show, and move your windows to fit their work style and device configuration, and support full-screen mode to offer a distraction-free context."
- "Use the menu bar to give people easy access to all the commands they need to do things in your app."
- "Handle keyboard shortcuts to help people accelerate actions and use keyboard-only work styles."
- "Allow for personalization, letting people customize toolbars, configure windows to display the views they use most, and choose the colors and fonts they want to see in the interface."
- "People frequently have multiple apps open at the same time, and they expect smooth transitions between active and inactive states."
- "Help people take advantage of high-precision input modes to perform pixel-perfect selections and edits." (relevant to image comparison/zoom)

**Sidebars** — [HIG](https://developer.apple.com/design/human-interface-guidelines/sidebars) (updated June 8, 2026)
- "In iOS, iPadOS, and macOS, as with other controls such as toolbars and tab bars, sidebars can float above content in the Liquid Glass layer. To reinforce the separation, you can extend content beneath the sidebar either by letting it horizontally scroll or by applying a background extension effect." (SwiftUI: `backgroundExtensionEffect()`)
- "By default, sidebar icons use your app's accent color. In macOS, people can change the system accent color... they expect all sidebar icons to appear in that color... fixed colors can help clarify the meaning of an icon... if you use them sparingly."
- "A sidebar's row height, text, and glyph size depend on its overall size, which can be small, medium, or large... people can also change it by selecting a different sidebar icon size in General settings."
- "Consider automatically hiding and revealing a sidebar when its container window resizes."
- "Avoid putting critical information or actions at the bottom of a sidebar. People often relocate a window in a way that hides its bottom edge."
- "In macOS, you can include a show/hide button or add Show Sidebar and Hide Sidebar commands to your app's View menu."

**Toolbars** — [HIG](https://developer.apple.com/design/human-interface-guidelines/toolbars) (Liquid Glass update Dec 16, 2025)
- "Reduce the use of toolbar backgrounds and tinted controls. Any custom backgrounds and appearances you use might overlay or interfere with background effects that the system provides. Instead, use the content layer to inform the color and appearance of the toolbar, and use a ScrollEdgeEffectStyle when necessary."
- "Prefer using standard components in a toolbar. By default, standard buttons, text fields, headers, and footers have corner radii that are concentric with bar corners."
- "Group toolbar items logically by function and frequency of use." / "Minimize the number of groups... aim for a maximum of three."
- "In iPadOS and macOS apps, consider letting people customize the toolbar to include their most common items."
- "Make every toolbar item available as a command in the menu bar. Because people can customize the toolbar or hide it, it can't be the only place that presents a command."
- Center-area items "automatically collapse into the system-managed overflow menu when the window shrinks."

**Inspectors** — the HIG JSON path inspectors.json returned 404. Only the Adopting Liquid Glass page was read: "Check content safe areas for sidebars and inspectors" and "Extend content beneath sidebars and inspectors. A background extension effect creates a sense of extending a background under a sidebar or inspector." — [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)

**Menu bar** — [HIG](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar)
- Order "when present": YourAppName, File, Edit, Format, View, app-specific menus, Window, Help.
- "Always show the same set of menu items... If a menu bar item isn't actionable, disable the action instead of hiding it."
- "Support the keyboard shortcuts defined for the standard menu items... Define custom keyboard shortcuts only when necessary."
- "Provide app-specific menus for custom commands... Excluding commands from the menu bar — even infrequently used or advanced commands — risks making them difficult for everyone to find."
- "Provide a View menu even if your app supports only a subset of the standard view functions" and "Ensure that each show/hide item title reflects the current state" (Show/Hide Sidebar).
- "Provide a Window menu even if your app has only one window. Include the Minimize and Zoom menu items so people using Full Keyboard Access can use the keyboard to invoke these functions."
- Help menu: "provides access to an app's help documentation"; Help Book format gets an automatic search field.

**Keyboards / Full Keyboard Access** — [HIG](https://developer.apple.com/design/human-interface-guidelines/keyboards)
- "Support Full Keyboard Access when possible... lets people navigate and activate windows, menus, controls, and system features using only the keyboard."
- "Respect standard keyboard shortcuts... In general, don't repurpose standard keyboard shortcuts for custom actions."
- Table: Command-Z undo; Shift-Command-Z redo.

**Windows** — [HIG](https://developer.apple.com/design/human-interface-guidelines/windows)
- "Make sure custom windows use the system-defined appearances."
- "Avoid putting critical information or actions in a bottom bar, because people often relocate a window in a way that hides its bottom edge."
- The page text I received did not include macOS state-restoration or minimum-size guidance (see Gaps).

**Settings** — [HIG](https://developer.apple.com/design/human-interface-guidelines/settings)
- "Include a settings item in the App menu. Avoid adding settings buttons to a window's toolbar."
- Command-Comma opens it; "Dim a settings window's minimize and maximize buttons"; "use a noncustomizable toolbar that remains visible and always indicates the active toolbar button"; "Restore the most recently viewed pane"; update the window title to the current pane, else "App Name Settings".

**Onboarding** — [HIG](https://developer.apple.com/design/human-interface-guidelines/onboarding)
- "design a flow that's fast, fun, and optional. When available, onboarding occurs after launching is complete."
- "Postpone nonessential setup flows or customization steps. Provide reasonable default settings so most people can immediately start interacting."
- "Otherwise, present a permission request when people first access the specific function that relies on private data or resources." / if a tutorial is skipped, "don't present it again... make sure it's easy for people to find" later (help/settings).
- "Teach through interactivity."

**Progress indicators** — [HIG](https://developer.apple.com/design/human-interface-guidelines/progress-indicators)
- "When possible, use a determinate progress indicator... can help people decide whether to do something else while waiting... restart the task at a different time, or abandon the task."
- "Be as accurate as possible... Showing 90 percent completion in five seconds and the last 10 percent in 5 minutes can make people wonder if your app is still working and can even feel deceptive."
- "Keep progress indicators moving"; "When possible, switch a progress bar from indeterminate to determinate."
- "When it's feasible, let people halt processing... include a Cancel button"; "provide a Pause button in addition to a Cancel button" if interruption has side effects; "provide an alert that includes an option to confirm the cancellation or resume."
- macOS: "Prefer an activity indicator (spinner) to communicate the status of a background operation or when space is constrained." "Avoid labeling a spinning progress indicator."

**Alerts / destructive actions** — [HIG](https://developer.apple.com/design/human-interface-guidelines/alerts)
- "Avoid displaying alerts for common, undoable actions, even when they're destructive... In comparison, when people take an uncommon destructive action that they can't undo, it's important to display an alert."
- "Always use the title 'Cancel' for a button that cancels an alert's action... you don't want to make a Cancel button the default button."
- "A specific button title like 'Erase,' 'Convert,' 'Clear,' or 'Delete' helps people understand the action." Avoid OK unless purely informational.
- "Use the destructive style to identify a button that performs a destructive action people didn't deliberately choose."
- "Pressing Escape (Esc) or Command-Period (.)" should cancel. macOS: suppression option for repeating alerts; accessory view; Help button.
- "Use a caution symbol sparingly."

**Undo/redo** — [HIG](https://developer.apple.com/design/human-interface-guidelines/undo-and-redo)
- "Help people predict the results of undo and redo... modify the menu item labels to identify the result" (e.g. Undo Typing).
- "Show the results of an undo or redo... highlight the result of each undo and redo" (scroll to the restored item).
- "Let people undo multiple times. Avoid placing unnecessary limits."
- "Consider giving people the option to revert multiple changes at once."
- macOS: "Place undo and redo commands in the Edit menu and support the standard keyboard shortcuts."

**Drag and drop** — [HIG](https://developer.apple.com/design/human-interface-guidelines/drag-and-drop)
- "Offer alternative ways to accomplish drag-and-drop actions" (menu commands); "Prefer letting people undo a drag-and-drop operation"; "Support multi-item drag and drop".
- macOS: "Consider letting people drag content from your app into the Finder"; "Consider displaying a badge during multi-item drag operations"; drag from inactive windows without activating them.

**Searching** — [HIG](https://developer.apple.com/design/human-interface-guidelines/searching)
- "If search is important, give it a primary position in your app or view."; "Clearly display the current scope of a search."; "Provide suggestions"; "Make your app's content searchable in Spotlight."; "Take privacy into consideration before displaying search history... provide a way for people to clear it."

**Dark Mode / color** — [HIG](https://developer.apple.com/design/human-interface-guidelines/dark-mode)
- "Avoid offering an app-specific appearance setting... they may think your app is broken because it doesn't respond to their systemwide appearance choice."
- "Ensure that your app looks good in both appearance modes."
- "Embrace colors that adapt to the current appearance. Semantic colors... automatically adapt... Avoid using hard-coded color values or colors that don't adapt." Use Color Set assets with bright and dim variants.
- "At a minimum, make sure the contrast ratio between colors is no lower than 4.5:1. For custom foreground and background colors, strive for a contrast ratio of 7:1, especially in small text."
- "Test... in Dark Mode with Increase Contrast and Reduce Transparency turned on (both separately and together)."
- macOS desktop tinting (graphite accent): "Include some transparency in custom component backgrounds when appropriate."

**Materials / Liquid Glass** — [HIG](https://developer.apple.com/design/human-interface-guidelines/materials)
- "Liquid Glass forms a distinct functional layer for controls and navigation elements — like tab bars and sidebars — that floats above the content layer."
- "Don't use Liquid Glass in the content layer... use standard materials for elements in the content layer, such as app backgrounds."
- "Use Liquid Glass effects sparingly... Limit these effects to the most important functional elements."
- Regular variant for "components [with] a significant amount of text, such as alerts, sidebars, or popovers"; clear variant "only... over visually rich backgrounds" such as photos/video; if content is bright consider a "dark dimming layer of 35% opacity."
- macOS: "Choose when to allow vibrancy in custom views and controls... Test your interface in a variety of contexts."

**App icons** — [HIG](https://developer.apple.com/design/human-interface-guidelines/app-icons) (change log: Oct 28, 2026 added icon-format options; June 8, 2026 refined Liquid Glass; June 9, 2025 layered icons)
- "In iOS, iPadOS, macOS, and watchOS, you can provide icons in one of two formats: nonlayered bitmap images (such as PNG) or layered Icon Composer files."
- "Provide your icon in the Icon Composer format for more flexibility and control. If you provide a bitmap image instead, the system attempts to segment your icon, isolating the foreground elements from the background to create an icon with two layers... compatible with dark and tinted appearance variants."
- "When the system segments your icon, it applies Liquid Glass effects to foreground layers that feature large, simple shapes. It doesn't automatically apply Liquid Glass effects to smaller, more complex elements... like text and thin lines."
- "In iOS, iPadOS, and macOS, people can choose whether their... app icons are default, dark, clear, or tinted... the system automatically generates variants you don't provide."
- "Keep your icon's features consistent across appearances."; "Use your light app icon as the basis for your dark icon."
- Layers: "Prefer clearly defined edges in foreground layers"; "Prefer vector graphics when bringing layers into Icon Composer"; "If you do import a background layer, make sure it's full-bleed and opaque."
- Icon Composer: "annotate for default, dark, and mono appearance variants, test and preview your icon across system versions, and export your icon for use in Xcode."
- Adopting Liquid Glass: "Reimagine your app icon for Liquid Glass... Consider a simplified design comprised of solid, filled, overlapping semi-transparent shapes. Let the system handle applying masking, blurring, and other visual effects." — [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)

**Accessibility** — [HIG](https://developer.apple.com/design/human-interface-guidelines/accessibility)
- VoiceOver: "Describe your app's interface and content for VoiceOver."
- "Support larger text sizes... Ideally, give people the option to enlarge text by at least 200 percent." macOS default 13 pt, minimum 10 pt (table).
- Contrast: WCAG AA ratios 4.5:1 (text up to 17 pt), 3:1 (18 pt and above, and bold); "ensure it at least provides a higher contrast color scheme when the system setting Increase Contrast is turned on"; check both appearances.
- "Convey information with more than color alone... Offer visual indicators, like distinct shapes or icons, in addition to color."
- Reduce Motion: "ensure your app or game responds by reducing automatic and repetitive animations, including zooming, scaling, and peripheral motion."
- Keyboard: "Let people use the keyboard alone to navigate and interact with your app... Avoid overriding system-defined keyboard shortcuts and evaluate your app to ensure it works well with Full Keyboard Access."
- Hit targets: macOS default control size 28x28 pt, minimum 20x20 pt; "about 12 points of padding around elements that include a bezel."
- Reduce Transparency is not named on the accessibility page (it appears in the Dark Mode testing advice above).

### Inferences
- [inference] A custom sidebar, custom tab strip and few toolbar items will be measured against: Toolbars ("make every toolbar item available as a command in the menu bar"), Sidebars (system accent-color icons, size setting, Show/Hide Sidebar in View menu), and Adopting Liquid Glass ("Reduce your use of custom backgrounds in controls and navigation elements").
- [inference] A hard-coded dark-first palette conflicts with "Avoid offering an app-specific appearance setting" and "Avoid using hard-coded color values"; the safe reading is to ship adaptive Color Sets and test Increase Contrast + Reduce Transparency.
- [inference] A flat PNG icon is explicitly allowed, but Apple says the system will segment it and that Icon Composer layered files give more control; the Oct 28, 2026 HIG revision added this format guidance, so editors likely know it.
- [inference] A destructive "clean up" flow should reserve alerts for irreversible actions, and use specific verb titles, Cancel, Esc/Cmd-period, and a Help button; a Trash-based reversible flow plus multi-level undo reduces the need for alerts.

### Gaps
- I did not retrieve HIG pages for typography, motion, writing, privacy, file management, empty states, Quick Look (quick-look.json 404'd), launching, or inspectors (404). No quotes are given for those. The macOS windows page text I received had no state-restoration or minimum-size guidance; Apple's state-restoration guidance may live in AppKit/SwiftUI docs (SceneStorage, NSWindowRestoration) that I did not fetch.
- The HIG tool output says Reduce Transparency isn't named on the accessibility page.

## Liquid Glass adoption guidance (existing apps with custom chrome)

### Takeaway
Apple's guidance: rebuild with the latest SDK, strip custom backgrounds from bars, split views, sidebars, sheets and popovers so the system supplies glass, and use custom glass sparingly. An Info.plist key exists to temporarily keep the old look.

### Cited Findings
From [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass) (first 100,000 of 151,768 characters read):
- "Start by building your app in the latest version of Xcode to see the changes." / "adopting Liquid Glass doesn't mean reinventing your app from the ground up."
- "Reduce your use of custom backgrounds in controls and navigation elements... Make sure to check any custom backgrounds in elements like split views, tab bars, and toolbars. Prefer to remove custom effects and let the system determine the background appearance."
- "Audit the backgrounds of sheets and popovers... remove those custom background views."
- "Avoid overusing Liquid Glass effects. If you apply Liquid Glass effects to a custom control, do so sparingly."
- "Check for crowding or overlapping of controls. Prefer to use standard spacing metrics instead of overriding them."
- "Audit toolbar customizations. Review anything custom you do to display items in your toolbars, like your use of fixed spacers or custom items, as these can appear inconsistent with system behavior."
- "Extend content beneath sidebars and inspectors" via the background extension effect.
- Opt-out: add `UIDesignRequiresCompatibility` to Info.plist "to ship your app with the latest SDKs while keeping your app as it looks when built against previous versions."
- WWDC26 refinements (snippet only, press coverage, not Apple): a user-facing Liquid Glass intensity slider, macOS sidebars extending to the window edge with sidebar icons retaining color, a uniform toolbar returning, consistent corner radius, glass better diffusing content, and Apple saying most improvements "automatically apply to apps that already use the Liquid Glass framework." Sources: [Neowin](https://www.neowin.net/amp/apple-finally-brings-the-slider-for-liquid-glass-and-many-other-changes/), [SiliconANGLE](https://siliconangle.com/2026/06/08/apple-refines-liquid-glass-design-expands-child-safety-tools-wwdc/), [Gizmodo](https://gizmodo.com/apple-fixes-the-illegible-liquid-glass-elements-on-macos-2000768705), [MacStories](https://www.macstories.net/linked/wwdc-2026-macos-27-icon-refinements/). Contradiction risk: one outlet reports a returning "uniform toolbar"; I could not verify against Apple documentation.
- The HIG Designing for macOS page links to a WWDC25 AppKit session ("Update your AppKit app to take full advantage of the new design system... tab views, split views, bars, presentations, search, and controls") — [Designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos). The session title/ID was not given in the fetched text. Known from my memory, not verified here: WWDC25 "Meet Liquid Glass" and "Build a SwiftUI app with the new design".

### Inferences
- [inference] With deployment target macOS 14, Liquid Glass APIs (`glassEffect`, `backgroundExtensionEffect`) need `#available(macOS 26, *)` guards; a custom sidebar/tab strip would not pick up system glass automatically. The system-component route (NavigationSplitView, native toolbar) is the one Apple's guides imply.

### Gaps
- I did not read the last ~51k characters of the Adopting Liquid Glass page, and did not fetch any WWDC25/WWDC26 session pages directly (only found a WWDC26 session 205 on product pages). No Apple-primary source for the WWDC26 refinements was reached.

## Accessibility Nutrition Labels (App Store)

### Takeaway
Nine declarable features; voluntary at start, with Apple stating that over time declarations will be required to submit new apps and updates (no date found). Labels show per device type on product pages for OS 26 and later. Larger Text is not supported on Mac.

### Cited Findings
Source: [Overview of Accessibility Nutrition Labels](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/overview-of-accessibility-nutrition-labels)
- Declarable features, each with its own evaluation-criteria page under /help/app-store-connect/manage-app-accessibility/: VoiceOver, Voice Control, Larger Text, Dark Interface, Differentiate Without Color Alone, Sufficient Contrast, Reduced Motion, Captions, Audio Descriptions.
- "providing these labels will be voluntary to start... over time, you'll be required to share accessibility support details to submit new apps and app updates to the App Store." No mandatory date appeared.
- "The Accessibility Nutrition Labels will appear on your app's product page in all countries or regions... The App Store displays the labels specific to the device type (iPhone, Mac, etc.)." Shown on iOS 26/iPadOS 26/macOS 26/tvOS 26/visionOS 26/watchOS 26 or later.
- If no info is provided "the section still appears and shows that you haven't indicated support yet."
- Optional accessibility URL on product pages (all devices except Apple TV). Users can include label features in search; declaring apps "may rank higher".
- To declare support, "users must be able to complete all of the common tasks of your app using that feature." Evaluate each device separately. Follow App Review Guideline 2.3; misleading labels may need updating.
- Mac: "Larger Text: This label isn't supported on Mac." Voice Control not supported on Apple TV/Watch only (so Mac eligible).

### Inferences
- [inference] Likely-declarable for this app on Mac: VoiceOver, Voice Control, Dark Interface, Differentiate Without Color Alone, Sufficient Contrast, Reduced Motion. Captions/Audio Descriptions likely n/a unless it plays video with audio. "Common tasks" means the review/delete/revert flow must be completable by each feature.

### Gaps
- The individual evaluation-criteria pages were not fetched, so the per-feature criteria are not captured. The final ~9.6k characters of the overview (Tips) were not read.

## Getting featured and featuring nominations

### Takeaway
Apple lists seven consideration areas and says there is no checklist. Nominations go through App Store Connect with a type, detailed description, date and supplemental info.

### Cited Findings
[Getting featured](https://developer.apple.com/app-store/getting-featured/) — every stated factor:
- User experience: "Cohesive, efficient, and valuable functionality that's helpful and easy to use."
- UI design: "Great usability, appeal, and overall quality, such as beautiful visuals or intuitive gestures and controls."
- Innovation: "New technologies that solve a unique problem and provide an enhanced user experience."
- Uniqueness: "A fresh approach to a familiar category that stands out from the crowd or defines a new genre."
- Accessibility: "A great experience for a broad range of users with well integrated features."
- Localization: "High-quality support for multiple languages with culturally relevant and appropriate content."
- App Store product page: "Compelling screenshots, app previews, and descriptions, as well as positive ratings and reviews."
- Games-only extras: gameplay design, art and animation, controls, story, replayability, sound, technical performance, overall value.
- Timing: "Give the team at least two weeks' notice"; for broader consideration "submit a nomination up to three months in advance." Admin/App Manager/Marketing members may get an email requesting promotional assets.

[Nominate your app for featuring](https://developer.apple.com/help/app-store-connect/manage-featuring-nominations/nominate-your-app-for-featuring/):
- Roles: Account Holder, Admin, App Manager, or Marketing.
- Types: New Content; App Enhancements ("new features, functionality, or other significant updates"); App Launch.
- Fields: memorable name; type; "detailed description so that the Editorial team can understand what changes are coming" including "purpose and priority level"; publish date or custom range; related apps (up to 10); platforms; countries/regions; localizations; In-App Events (note: "only available on iPhone and iPad apps"); supplemental materials ("up to 5 URLs" incl. TestFlight public links); helpful details (accessibility, inclusivity, priority, "unique aspects of your app or team").
- "we recommend submitting plans as early as possible, with a minimum lead time of 3 weeks." Note the two numbers differ across pages (two weeks vs three weeks).
- Once submitted, type and related apps cannot be changed.

### Inferences
- [inference] The nomination form's "Helpful details" invites accessibility/inclusivity, German localization and a solo-developer story.

### Gaps
- Apple's promotional artwork guidelines were not fetched. Mac-specific editorial preferences are not stated on these pages.

## Product page capabilities for Mac (late 2026)

### Takeaway
Mac App Store pages support up to 10 screenshots and 3 previews; custom product pages and PPO exist; the new WWDC26 product page header is documented only for iOS 27/iPadOS 27.

### Cited Findings
- "You can feature up to 10 screenshots on your App Store and Mac App Store product pages. You can feature up to three app previews... and localize them." — [Product page](https://developer.apple.com/app-store/product-page/), [updates](https://developer.apple.com/app-store/product-page-updates/)
- Custom product pages: up to 70 per app per App Store Connect Help (older Tech Talk says 35); platform scope for Mac not stated in my results (snippet only) — [Custom product pages](https://developer.apple.com/app-store/custom-product-pages/)
- Product page optimization tests icon, previews and screenshots (2021 session, snippet only).
- WWDC26 session 205: new Product Page Header and an Asset Library; "You can update your product page header and search result visuals, on both iOS 27 and iPad OS 27." The page does not mention Mac. — [WWDC26 205](https://developer.apple.com/videos/play/wwdc2026/205/)
- In-App Events: nomination page says only on iPhone and iPad apps — [nomination help](https://developer.apple.com/help/app-store-connect/manage-featuring-nominations/nominate-your-app-for-featuring/)

### Inferences
- [inference] For a Mac-only app, the new header and in-app events likely do not apply; screenshots, previews, description, subtitle, promo text, ratings and the accessibility label are the levers.

### Gaps
- Mac availability of custom product pages and PPO was not confirmed from Apple Mac-specific text.

## Competitor review-and-clean-up craft

### Takeaway
Leading tools converge on: groups of duplicates, automatic "keep one" selection with user-tunable rules, Trash-by-default (not permanent) removal, a review/confirm step, and for Photos libraries either a special album or Recently Deleted as the safety net. Differentiators: Gemini's learning Smart Select, Nektony's logged restore, PhotoSweeper's side-by-side groups and Lightroom/Photos integration, PowerPhotos' library-level operations.

### Cited Findings
- **Gemini 2 (MacPaw)**: lets you "Dig through scan results and hand-pick the files to erase" or use Smart Select that "learns to select duplicates the way you do"; "moves duplicates to the Trash and lets you bring them back in a click"; "Nothing's deleted for good — until you say so"; finds duplicate pictures in Photos; Duplicates Monitor. No progress UI described on the page. — [macpaw.com/gemini](https://macpaw.com/gemini)
- **Duplicate File Finder (Nektony)**: "Review to Remove" step ("Preview them and confirm by clicking on Remove"); Smart Select keeps one copy per group; folders can be Always/Never Select; Quick Look and two-file compare; Trash by default; "At least one duplicate will be kept"; "prevents the removal of unique files"; Photos libraries scannable with a Similar photos tab; undo via "Restore Removed Duplicates (Command+Y)" which requires Log Removed Duplicates and Full Disk Access; scan shows an animated chart, no time estimate. — [nektony.com/duplicate-file-finder](https://nektony.com/duplicate-file-finder)
- **Cisdem Duplicate Finder**: page fetch returned 404 at /duplicate-finder-mac/; no vendor facts retrieved. Gap.
- **PhotoSweeper** (snippet only): similar photos grouped side by side; Auto Mark picks the best in each group, rules in Preferences, "Quality Score" rule; removed photos go to system Trash, "Rejected" in Lightroom, or a special Photos album; works with Photos, Lightroom Classic, Capture One. One reviewer says Auto Mark marked the good file in a near-identical pair, so review before deleting. — [App Store listing](https://apps.apple.com/us/app/photosweeper/id463362050)
- **PowerPhotos** (snippet only): many controls for what counts as a duplicate; flagged items go to a duplicates album for review in Photos rather than being deleted; merges libraries while weeding out duplicates; a reviewer found over 1,000 duplicates in a 43,169-photo library; caution: Apple Support does not recommend third-party tools with Photos, back up first. — [Macworld](https://www.macworld.com/article/1364416/powerphotos-2-review.html), [TidBITS](https://tidbits.com/watchlist/powerphotos-3-4-3/), [Apple Community](https://discussions.apple.com/thread/255957603)
- **Apple Photos Duplicates album** (snippet only): appears only when duplicates exist; sets with a Merge button; bulk merge by Command-click or Select All; discards go to Recently Deleted; users report intentional duplicates being flagged, and disappointing default choice of which to keep; advice to review each set rather than select-all. — [MacRumors](https://www.macrumors.com/how-to/find-duplicate-photos-mac), [Apple Community](https://discussions.apple.com/thread/256021424)

### Inferences
- [inference] Editors and users likely benchmark this app on: visible reason a file is "the keeper", a one-click restore path, a preview before irreversible steps, and honest determinate progress. Apple Photos' known pain (wrong default keeper, intentional duplicates flagged, bulk merge risk) is the opening for a safer review UI.

### Gaps
- Cisdem and Photomator: no usable data (Cisdem 404; Photomator search returned nothing relevant; it is a photo editor and I did not confirm any duplicate-review feature). Reviews of praise/criticism are thin: only PhotoSweeper (one reviewer), PowerPhotos (Macworld, anecdotes) and Apple Photos (forum threads). Vendor pages are marketing claims, not evaluations. Nothing was found on side-by-side comparison UI for Gemini 2 or Nektony beyond the quoted lines. Overmacs was not tried.
