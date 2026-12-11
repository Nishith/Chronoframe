# 2026 Apple Design Awards: winners and finalists teardown

Research date: 2026-12-06. Network limits: apple.com and images.apple.com did not resolve from this session, so the press release itself was NOT read. The full winner/finalist list and verbatim citations come from developer.apple.com/design/awards (primary, Apple-owned). Search snippets for the newsroom page (dated 2 June 2026) corroborate "12 winners from 36 finalists". No 9to5Mac/MacStories/MacRumors/Verge/DF coverage surfaced in any search, so no third-party reviewer opinions are included.

## Categories, winners and finalists (app and game tracks)

### Takeaway
Six categories (Delight and Fun, Inclusivity, Innovation, Interaction, Social Impact, Visuals and Graphics), each with 1 app winner and 1 game winner (12 winners) out of 36 finalists (6 per category). Only 6 winners are apps (plus NBA is an app in Innovation); see table. Developer-site data is primary; the win/finalist labels there have one quirk (Tide Guide, below).

### Cited Findings
Source for every row below unless noted: [Apple Design Awards page](https://developer.apple.com/design/awards/). Winner count and "36 finalists" corroborated by search summary of [Apple newsroom 2026](https://www.apple.com/uk/newsroom/2026/06/apple-reveals-winners-of-the-2026-apple-design-awards/) (not directly fetched).

DELIGHT AND FUN
- WINNER (app) grug, Ocho, Netherlands, iPhone, team of 2 — [ADA page](https://developer.apple.com/design/awards/); team size/platform [Q&A](https://developer.apple.com/news/?id=ux44ymcr)
- WINNER (game) Is This Seat Taken?, Poti Poti Studio, Spain. Logic puzzler with playful seating-preference narrative and hidden interface Easter eggs.
- Finalist: Blippo+ (Panic, US; retro TV, synchronized ad-free channels); Metaballs (Apposite, US; visionOS spatial blobs, USDZ export); BALL x PIT (Kenny Sun Studios/Devolver, US; roguelite, HDR visuals); PowerWash Simulator (FuturLab, UK; nozzle-specific haptics).

INCLUSIVITY
- WINNER (app) Guitar Wiz, Bijoy Thangaraj, India, solo, iOS/iPadOS/macOS/watchOS
- WINNER (game) Pine Hearts, Hyper Luminal Games (Secret Mode), UK. Grief game with settings for text legibility, controls, motion, sensory feedback.
- Finalist: Hearing Buddy (Lilly Seay, US, solo); Structured (unorderly GmbH, Germany); Sago Mini Jinja's Garden (Sago Mini, Canada; also winner in Interaction); Civilization VII (Firaxis/2K, US).

INNOVATION
- WINNER (app) NBA: Live Games & Scores, NBA Media Ventures, US. Multi-game viewing and 3D stats on Vision Pro, Apple Immersive Video for select Lakers games.
- WINNER (game) Blue Prince, Dogubomb (Raw Fury), US. Build the mansion room by room.
- Finalist: D-Day: The Camera Soldier (TARGO, France, visionOS); Detail: AI Video Editor (Detail Technologies B.V., Netherlands); Pickle Pro (Resolution Games, Sweden, RealityKit/SharePlay); TR-49 (inkle, UK, ink language).

INTERACTION
- WINNER (app) Moonlitt: Moon Phase Tracker, Flipping Hues Srls, Italy, team of 3
- WINNER (game) Sago Mini Jinja's Garden, Sago Mini, Canada. Swipe-to-move, no required reading.
- Finalist: The Outsiders: Athlete Tracker (Gentler Stories, Slovenia); Grand Mountain Adventure 2 (Toppluva, Sweden); TR-49 (inkle, UK; audio-driven narrator). The ADA page also lists Tide Guide in Interaction.

SOCIAL IMPACT
- WINNER (app) Primary: News in Depth, Wood Metal Rocks LLC, US, visionOS, team of 2
- WINNER (game) Consume Me, Jenny Jiao Hsia and AP Thomson (Hexecutable), US. Autobiographical game on eating disorders and body image; mechanics mirror narrative.
- Finalist: Katha Room (Parjanya Creative Solutions, India); Harvee (Peak Labs, UK); Despelote (Julián Cordero, Sebastian Valbuena/Panic, Ecuador); Spilled! (Lente Cuenen/Sound Games, Netherlands, solo).

VISUALS AND GRAPHICS
- WINNER (app) Tide Guide: Charts & Tables, Condor Digital, US
- WINNER (game) Cyberpunk 2077 Ultimate Edition, CD PROJEKT RED, Poland. Mac version using Apple silicon, Metal, MetalFX, path tracing.
- Finalist: Caradise (PSQV AB, Sweden, visionOS, solo Peder Sandqvist); (Not Boring) Camera (Not Boring Software, US); Arknights: Endfield (Hypergryph, China/Singapore); SILT (Spiral Circus/Snapbreak, UK).

Data conflict: the ADA page marks Tide Guide as winner in BOTH Interaction and Visuals and Graphics (the Interaction row for Moonlitt is also "winner"); a search summary of the newsroom lists Moonlitt as the Interaction app winner and Tide Guide as Visuals winner only. Treat Visuals as Tide Guide's category of record; Interaction listing likely a page quirk — unresolved. Sago Mini Jinja's Garden likewise appears in both Inclusivity (finalist) and Interaction (winner), and TR-49 in both Innovation and Interaction as finalist.

### Inferences
- App winners total 6: grug, Guitar Wiz, NBA, Moonlitt, Primary, Tide Guide. Apps among finalists skew small-team/indie.

### Gaps
- Press release text not read (apple.com blocked); no exact "number of finalists per category" statement beyond the 6x6 table.

## Per-app teardown: winning apps

### Takeaway
Winners reward restraint, native frameworks (SwiftUI, Liquid Glass, Foundation Models), thoughtful accessibility, and small teams. Two (Moonlitt, Guitar Wiz) run on macOS; none is a photo-organizing tool, but Moonlitt (utility, photography planning) and Guitar Wiz (Mac utility toolkit) are closest.

### Cited Findings

**Moonlitt: Moon Phase Tracker (Interaction; Flipping Hues, Italy; team of 3)**
- Platforms: iPhone, iPad, Mac, Apple Vision Pro, Apple Watch — [Q&A](https://developer.apple.com/news/?id=v1nphz91); Mac listing requires macOS 15+ — [App Store (JP)](https://apps.apple.com/jp/app/moonlitt-%E6%9C%88%E7%9B%B8-%E6%BA%80%E6%9C%88-%E6%98%9F%E5%BA%A7%E3%81%A8%E6%97%A7%E6%9A%A6%E3%82%AB%E3%83%AC%E3%83%B3%E3%83%80%E3%83%BC/id6444718902)
- Apple citation: "this SwiftUI-built utility brings a simple elegance to minding everything from photography to celestial events. With broad platform support ... best-in-class Liquid Glass integration, and easy onboarding, it's an intuitive and beautiful way to keep your eyes on the skies." Sister app of 2024 finalist Sunlitt — [ADA page](https://developer.apple.com/design/awards/)
- Design intent (Pizzano): "simplify that complexity through a thoughtful interface and spot-on interactions"; Liquid Glass "clicked the first time ... like the interface was breathing" — [Q&A](https://developer.apple.com/news/?id=v1nphz91)
- Hidden complexity: astronomical calculations, lunar cycles, sun/moon positions, location data, 3D representations; "the goal was never to make people feel the complexity" — same Q&A
- Review-driven product change: Sept 2025 review about a missed lunar eclipse led to eclipse tracking with simulations, visibility maps, guidance — same Q&A
- Uses: photography, stargazing, eclipses, ritual practices, animal behavior — same Q&A
- Pricing: Free with in-app purchases; tiers not found — [App Store](https://apps.apple.com/app/id6444718902); paywall data page exists at [Adapty](https://adapty.io/paywall-library/moonlitt/) (not read)

**Tide Guide: Charts & Tables (Visuals and Graphics; Condor Digital, US)**
- Apple citation: "integrates the new design and Liquid Glass, adding extra polish to data presentation and custom animations ... rich full-screen charts present a boatload of weather data — hour-by-hour forecasts, water temperature, swell height — in a crisp, clear manner ... powerful widgets help swimmers and boat captains save a step right from the Home Screen. The app's palette is even designed to match the color of the sky throughout the day" — [ADA page](https://developer.apple.com/design/awards/)
- 2024 (NOT 2026) Behind the Design story: built by solo developer Tucker MacDonald, self-taught former filmmaker; iPhone, iPad, Watch complications, Dynamic Island Live Activities, widgets, Siri Shortcuts, SwiftUI; layered depth ("The more time you spend with it, the more you can dig into different layers"); 2023 ADA finalist; no macOS/visionOS mentioned — [Apple, May 2024](https://developer.apple.com/news/?id=4r9b23wx). Whether the 2026 team is still solo is unverified.
- Pricing: not found.

**Guitar Wiz (Inclusivity; Bijoy Thangaraj, India; solo; iOS, iPadOS, macOS, watchOS)**
- Apple citation: "Robust VoiceOver integration provides spoken information and instructions on everything from pitch to chord guidance to where players should place their fingers on the frets ... supports Dynamic Type, Increased Contrast, and Differentiate Without Color to enable people of all abilities to play with autonomy." — [ADA page](https://developer.apple.com/design/awards/)
- Details from Q&A ([Apple, 2 Jun 2026](https://developer.apple.com/news/?id=5zi5a25j)): accessibility "a core part ... from the beginning"; chord diagrams get detailed spoken finger-placement; tuner usable without looking (VoiceOver says flat/sharp/in tune); with Increase Contrast, chord diagrams re-render black-and-white rather than rely on system contrast only; goal "inclusive without making accessibility feel separate from the main design"; progressive disclosure for information density; Swift/SwiftUI; AVFoundation, AudioToolbox, Core Audio; Vision/VisionKit song sheet scanner; Siri Shortcuts, widgets, Live Activities, App Intents, Watch Smart Stack; Foundation Models personalize chord insights and Apple Intelligence rewrites them in 30+ languages; "carefully optimized for iPad and Mac rather than simply scaled up"; origin in GtrLib Chords (~8 years ago), redesign with rounded corners, gradients, interactive animation; feedback shifted product from chord library to "how do I help someone use this chord musically?"
- Pricing: free core tools, in-app "All Access" (monthly/yearly plans, lifetime shown at $99.99 on AU listing) — [App Store](https://apps.apple.com/au/app/id6740015002); Mac requires macOS 15+ — [App Store](https://apps.apple.com/pk/app/id6740015002)

**grug (Delight and Fun; Ocho, Netherlands; team of 2; iPhone)**
- Apple citation: "daily wisdom in Neolithic grunts ... the scribbled design that really pops ... (Check out the app's hand-drawn status bar, and its release notes.) ... no login, no cloud syncing, nothing extraneous — just a simple idea that smart developer do good." — [ADA page](https://developer.apple.com/design/awards/)
- Q&A ([Apple, 2 Jun 2026](https://developer.apple.com/news/?id=ux44ymcr)): in-app font-drawing canvas, custom rendering engine for hand-drawn stroke data; applied across layout, animation, sizing, icons, interaction states; lessons appear "like ink appearing on paper"; Ocho launched April 2025, partners since 2012. Business model not discussed in the Q&A; no pricing found.

**Primary: News in Depth (Social Impact; Wood Metal Rocks LLC, US; team of 2; visionOS)**
- Apple citation: "founded by a former Associated Press journalist ... with a properly minimal UI, Primary wisely gets out of the way of the news" — [ADA page](https://developer.apple.com/design/awards/)
- Q&A ([Apple, 2 Jun 2026](https://developer.apple.com/news/?id=n7uhd8gz)): founders Maura Axelrod and Sam Baumel; pipeline of iPhone spatial video, Spatial Audio, AirPods, AirDrop, desktop editing, Vision Pro; "Play to the strengths of the ecosystem you're building for." No pricing given.

**NBA: Live Games & Scores (Innovation; NBA Media Ventures, US)**
- Multi-game viewing and 3D stats on Vision Pro, Apple Immersive Video for select Lakers games — [ADA page](https://developer.apple.com/design/awards/). Large-organization app, not small team. No deeper detail gathered.

### Inferences
- Of six winners, 3 are 1-3 person teams (Guitar Wiz solo; grug 2; Primary 2; Moonlitt 3) = four small-team winners; Tide Guide history is solo (2024).
- Liquid Glass adoption is explicitly cited in Moonlitt and Tide Guide.
- Accessibility is treated as design, not add-on (Guitar Wiz re-render under Increase Contrast).

### Gaps
- No pricing for Tide Guide, grug, Primary; no US price for Moonlitt/Guitar Wiz.
- Typography/sound/haptics/onboarding/empty-state details absent from sources except grug's custom hand-drawn type and Guitar Wiz tuner VoiceOver.
- No third-party reviews found (MacStories etc.).
- NBA app not examined; its platforms beyond Vision Pro unknown.

## App finalists (brief) and macOS / utility / photo-media flags

### Takeaway
Most relevant to a macOS photo-organizing utility: (Not Boring) Camera (photo tool, tactile haptic UI, SuperRAW), Detail (video editing with Foundation Models), Structured (planner using Foundation Models), Moonlitt/Guitar Wiz (Mac utilities). Finalist macOS support is not stated in sources except where noted.

### Cited Findings (all from [ADA page](https://developer.apple.com/design/awards/))
- (Not Boring) Camera, Not Boring Software, US — photo/media: "a tactile throwback to the cameras of the '70s and '80s, all giant buttons and haptic scroll wheels ... also integrates pro functionality like SuperRAW format and professional-grade filters"; "Ensure the products excel in all other areas too."
- Detail: AI Video Editor, Detail Technologies B.V., Netherlands — media: identifies "magic moments," removes silence, multi-angle auto-editing; Foundation Models turn outline into teleprompter script.
- Structured, unorderly GmbH, Germany — productivity: SwiftUI daily planner; Foundation Models suggest and pre-fill tasks; praised by neurodivergent users; prioritizes breaks.
- Hearing Buddy, Lilly Seay, US, solo — on-device speech-to-text plus Foundation Models for real-time captions and summaries.
- Harvee, Peak Labs, UK — Apple Watch data into recovery guidance; on-device foundation models; friendly avatar at center.
- The Outsiders: Athlete Tracker, Gentler Stories, Slovenia — Training Readiness Score visualization (from the makers of Gentler Streak).
- Katha Room, Parjanya Creative Solutions, India — bedtime audio folklore; UI drawn from Gond art; sound design.
- Blippo+ (Panic), Metaballs (Apposite, visionOS, USDZ export), Caradise (solo, visionOS), D-Day: The Camera Soldier (visionOS), Pickle Pro (visionOS/RealityKit).

### Inferences
- Foundation Models appears in 4 finalists (Structured, Hearing Buddy, Harvee, Detail) plus winner Guitar Wiz: on-device AI assist is a recurrent 2026 theme.

### Gaps
- Platforms (macOS) for finalists not verified; no pricing/team sizes except where stated.

## 2026 versus 2025 changes

### Takeaway
No new categories or process changes were found; format appears identical to prior years (6 categories, 12 winners, 36 finalists).

### Cited Findings
- 2026: 12 winners across 6 categories from 36 finalists — search summary of [Apple newsroom](https://www.apple.com/uk/newsroom/2026/06/apple-reveals-winners-of-the-2026-apple-design-awards/) (page not fetched). ADA page itself says it found no description of changes — [ADA page](https://developer.apple.com/design/awards/)
- Winner Q&As dated 2 June 2026 — [example](https://developer.apple.com/news/?id=5zi5a25j)

### Inferences
- 2025 comparison (from model memory, NOT verified this session): 2025 also used six categories and 12 winners; treat as unverified.

### Gaps
- Did not verify 2025 numbers; no source on judging process or whether announcement timing changed (announced 2 June 2026, around WWDC26).

## Overall gaps
- Apple newsroom page unreachable (apple.com host blocked); recommend allowing apple.com to confirm.
- Behind the Design story for Tide Guide on the 2026 page links to a 2024 article.
