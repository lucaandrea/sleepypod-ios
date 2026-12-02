# Duo connection and layout update

The native app retains its existing Pod protocol and Keychain enrollment while adopting the system's fold geometry. The outer display shows one scrolling workspace. A fully open inner display separates the night plan from temperature controls, recording context from sleep charts, and the selected schedule overview from its phase controls. Portrait arrangements stack the panes; landscape arrangements place them side by side. Partial folds add a bedside clock to the night-plan pane and keep each pane independently scrollable.

`DuoWorkspaceLayout` uses `ArrangementView` and `reservedRegions(kind: .division)` on iOS 27.1+ when built with Xcode 27.2 or newer. A compiler guard keeps the full compact UI buildable with the older SDK used by CI. It does not guess posture from screen dimensions or choose layouts at arbitrary hinge angles. On compact layouts and older OS versions, the full interface remains in a single scroll view. Accessibility text sizes use that single column on the flat display; system division regions still separate partially folded panes. Selection, temperature, timeline preview, and camera state remain with their existing parent views.

## Connection and recordings

- Explicit enrollment offers `http://sleepypod.local:3000`. Discovery probes stable hostnames without replacing them with a DHCP address.
- A saved endpoint retains its scheme and port. Discovery never copies a credential to a new IP/origin.
- The Sleep screen initially selects the active recording side in solo mode and explains where combined readings are stored. Earlier records remain available under their original side. Apple Health keeps its explicitly linked side; a mismatch with the solo recording side offers a review link, and Watch comparisons remain scoped to that linked side.
- The overnight explanation refreshes its read-only evidence every minute while open, preserving filter and disclosure state. Failed reads and the five-minute freshness boundary still withdraw unavailable evidence.
- A network outage still requires the Pod and iPhone to return to the same reachable network. This change does not promise connectivity while either is powered off or isolated.

## Validation

- 26 focused native unit tests passed: connection enrollment/recovery, origin isolation, and current-sleeper context.
- Six focused simulator UI tests passed: linked Health-side selection and demo write isolation; sleep-record editing and raw files; dial and button behavior; selected side and target preservation across rotation; weekly-alarm editing; and curve creation, day assignment, point editing, run-once, and cancellation. The curve test initially failed to scroll to a preset and passed on a diagnostic rerun; this remains a test-stability limitation.
- Simulator build-for-testing passed on the dedicated iOS 27.3 iPhone Duo simulator.
- Signed Release archive succeeded for version 0.4.2, build 22, including the Watch app and widget extension.
- Demo screenshots below cover outer controls, inner landscape controls, inner portrait Sleep/Stage, and the simulator's partial-fold preset. The exact numeric angle of that preset was not exposed by Device Hub; separate physical 45° and 90° checks remain required.
- Development export and code-signature verification passed for build 22, including the Watch app and widget extension. Physical installation, launch, and stable-name enrollment passed on an iPhone Duo running iOS 27.3, preserving the existing installation. Build 23 subsequently installed and reopened without reenrollment; its recording-readiness screen was verified against the compatible controller. Widget interaction and VoiceOver acceptance remain pending.
- A follow-up regression run passed 1,768 unit and transport tests with nine skips on a fresh simulator. The earlier reused demo simulator was unsuitable for this run because its owner-identity state prevented synthetic Health operations. Build-support tests (28), strict SwiftLint, and diff checks passed.
- All five affected UI scenarios passed after correction: night history at normal and maximum text size, unavailable night evidence, and Tonight review at both text sizes. The maximum-text history scenario remained open through an automatic refresh. A previous run caught timer-tick skew resetting expanded content; the corrected screen uses the current clock. Tonight tests now also locate the Duo system-rail Back button. Build 23 contains this follow-up and has been installed and launched on the physical Duo.
- Hosted CI exposed a recovery fixture whose authorization dates had expired, a scroll gesture consumed by the temperature dial, and a long reading session exceeding the overnight report's freshness limit. The fixture now has an injected clock; UI scrolling uses the content margin; the report refreshes while visible. UI groups retain every scenario and have a bounded 60-minute execution budget, with screenshots/results preserved without slow system-wide diagnostics.
- Reading UI tests share content-aware scrolling and Duo system-rail navigation. Lazy forms use normal search gestures; visible targets use shorter, slow drags to avoid landscape overshoot. Rotation coverage now includes iPhone, background-privacy checks verify an actual app switch, and export cancellation requires the real Files browser without assuming its initial folder is writable. Existing content, provenance, privacy, and cancellation assertions remain in place.
- The simulator wrapper also recognizes the observed runner termination before connection. Recovery still requires both result views to prove that no application test began, preserves the original failure, and allows only one simulator restart. Application failures are not retried. Build-support coverage includes this classification and passes 29 tests.

## Demo evidence

![Outer display](qa/duo-2026-12-01/outer-controls.png)
![Inner landscape](qa/duo-2026-12-01/inner-landscape-controls.png)
![Partial fold](qa/duo-2026-12-01/partial-fold-controls.png)
![Inner portrait sleep](qa/duo-2026-12-01/inner-portrait-sleep.png)
![Inner portrait stage](qa/duo-2026-12-01/inner-portrait-stage.png)

## Apple references

- [iPhone Duo announcement](https://www.apple.com/newsroom/2026/09/apple-unveils-iphone-duo/)
- [Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo)
- [Preparing your app for iPhone Duo](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo)
- [Adaptive layouts](https://developer.apple.com/videos/play/tech-talks/111464/)
