# CinemaHUD — iPhone camera, recipes, and a new front door

Date: 2026-12-03

## Intent

CinemaHUD today is only useful to someone holding a Sony α camera. The owner wants it to be
a camera app in its own right, so that anyone with an iPhone or iPad can open it and shoot,
and so that it has a distinctive look worth featuring on the App Store. The two things that
make it distinctive are the owner's own photographic looks ("recipes") and a serious,
cinema-tool feel from the first second.

The monitor and camera screens are considered finished. This project adds a new way in and a
new camera source behind them; it does not restyle them.

## Goals

1. A new loading screen and start screen on iPhone and iPad.
2. "This iPhone" (or "This iPad") as a camera source alongside Sony, using the existing
   photo and monitor screens.
3. Six photo recipes derived from the owner's work, visible live in the viewfinder and
   applied to the saved photo.
4. Capture quality that holds up next to dedicated camera apps on the phones that allow it.
5. Video on the phone's camera with an Open Gate format and a "70 mm" look.
6. Correct layout on every iPhone size, iPad mini, iPad, and the iPhone Duo postures the app
   already supports.

## Non-goals

- Any change to the look of the monitor, photo, or review screens beyond adding controls
  the phone camera needs.
- The Mac app. Its connect screen and behaviour stay as they are.
- Canon, Nikon, or newer Sony bodies (a separate project).
- Our own multi-frame raw merge in the style of Adobe's Project Indigo. Apple's public
  camera interfaces do not hand third-party apps a raw burst of that size.
- An in-app recipe editor, recipe sharing, or importing Lightroom preset files.
- Payments. The app stays free.

## Anti-goals

- The word "IMAX" anywhere in the app, its metadata, or its screenshots. It is a registered
  trademark. The feature is named "Open Gate" and the look is named "70 mm".
- A start screen that reads like a setup manual. Instructions live one level down.
- A showy loading animation. No light sweeps, bouncing dots, or oversized logo.
- Using any image taken from Pinterest. The start-screen colour field is drawn by the app.
- Film grain or noise on the start screen.
- Asking for camera permission before the person has chosen to use the phone's camera.

## What exists today (verified in the code on 2026-12-03)

- `iOS/CinemaHUDMobile/LaunchIntroView.swift`: 1.5 s intro (red corner brackets, "CHM"
  wordmark with a light sweep, a red dot), tap to skip, Reduce Motion variant.
- `Sources/CinemaUI/ConnectView.swift`: the start screen. A title and two instruction
  panels (Mac Bridge, Wi-Fi) on iOS; USB, Wi-Fi and Sync Takes on the Mac.
- `iOS/CinemaHUDMobile/CinemaHUDMobileApp.swift`: `MobileRootView` shows `ConnectView`
  until `session.phase.isConnected`, then `MobileCameraView`.
- `Sources/SonyCameraKit/CameraBackend.swift`: one protocol that Wi-Fi, USB and Bridge
  implement. `CameraSession` talks only to this protocol. Live view arrives as a stream of
  JPEG `Data`. Unsupported operations throw `UnsupportedOperation`.
- `Sources/CinemaUI/LUT.swift` and `FrameProcessor.swift`: a 33-point colour cube applied
  to the live picture with Core Image, plus zebra, peaking, false colour and scopes.
- `Sources/CinemaUI/Guides.swift`: frame guides 1.85, 2.00, 2.35, 2.39, 4:3, 1:1, 9:16.
- `Sources/CinemaUI/Mobile/PhotoSaver.swift`: add-only saving to Photos.
- `Theme.swift`: black field, white text, red for recording, green confirmed, amber
  warning, orange for the active control. Square-cornered panels.
- The app has no code that uses the device's own camera.
- Deployment target iOS 17, iPhone and iPad (`TARGETED_DEVICE_FAMILY 1,2`).

## Approaches considered

**How the phone camera joins the app**

- *A fourth camera source behind the existing protocol (chosen).* The finished photo and
  monitor screens drive the phone camera unchanged; controls the phone lacks are disabled.
- A separate phone-camera screen. More freedom for phone-only controls, but a second screen
  to design and keep in step with one the owner calls perfect.

**How recipes are made**

- *Each recipe is a small set of slider values, in the spirit of a Fujifilm recipe
  (chosen).* Values start from the owner's Lightroom edits; the colour part is baked into a
  cube for the live view and the texture part (grain, clarity) is applied to the saved file.
  Recipes stay adjustable and more can be added.
- Fixed colour tables exported by hand from Lightroom or Photoshop. Adobe's exact colour,
  but each needs a manual export and none can be tuned in the app.

**How pictures are captured**

- *Apple ProRAW with our own gentle rendering, then the recipe, where the device offers
  ProRAW; Apple's processed photo plus the recipe elsewhere (chosen).*
- Our own multi-frame merge. Not available at useful burst sizes; months of work.
- Apple's processed photo plus the recipe everywhere. Simplest, but Apple's sharpening and
  contrast sit underneath the owner's look on the phones that could do better.

The owner left these three choices to the designer; they are the designer's calls.

## Design

### 1. Loading screen ("Instrument")

Chosen by the owner from three mockups.

- Black field. "CINEMA HUD" small, tracked, top-left.
- Three status rows come up one after another near the bottom, each a dim label and a
  white value in tabular figures, separated by hairlines:
  `CAMERA`, `LOOKS`, `SONY LINK`.
- A one-pixel line beneath them fills left to right in red.
- The whole screen then cross-fades to the start screen.
- The rows report real state, not decoration:
  - `CAMERA`: `READY` when camera access is already granted, `ASK ON FIRST USE` when not
    yet requested, `OFF IN SETTINGS` when denied.
  - `LOOKS`: the number of recipes loaded, for example `6 LOADED`. This row arrives with
    the recipes in stage 2. In stage 1 the second row is `PHOTOS`, reporting whether the
    app may add to the Photos library (`READY`, `ASK ON FIRST SAVE`, `OFF IN SETTINGS`),
    so that every row shown is true.
  - `SONY LINK`: `STANDBY`, or `LAST · <name>` when a Mac Bridge or camera address is
    remembered from an earlier session. The app does not search the network at launch:
    searching raises the system's Local Network prompt, and that prompt must not appear
    until the person taps SONY CAMERA. Discovery starts when that second screen opens, as
    it does today when `ConnectView` appears.
- About one second in total. Tap anywhere to skip. With Reduce Motion on, show the final
  state for a moment and fade.
- It replaces `LaunchIntroView`. The `CINEMAHUD_NO_INTRO` debug switch keeps working.

### 2. Start screen (split, live "Spectrum")

Layout chosen by the owner from three mockups. Background chosen by the owner: the
Spectrum study, redrawn clean (no film grain; the owner called grain "old style"), flowing
on its own, and rippling like water where it is touched. A working browser prototype of the
feel is at `.superpowers/brainstorm/54675-1796329597/content/spectrum-live.html` (local,
not committed); it is the reference for colour, speed and ripple.

- The screen is two large tappable regions:
  - **THIS IPHONE** / **THIS IPAD**, subtitle "Shoot with the built-in camera".
  - **SONY CAMERA**, subtitle "Mac Bridge or Wi-Fi".
- Behind both regions is one rounded field of colour on black, drawn by the app, with a
  soft glow at its edge: warm orange and cream on one side running through near-white to
  cyan, blue and violet on the other, with mint, cyan, orange and violet pooling in the
  four corners. Smooth and sharp-edged: no grain, no noise.
- The colour flows slowly on its own, folding and drifting without ever settling into a
  visible loop.
- Touching the field sends a damped ring out from the finger, like a drop in water: the
  colour bends as the ring passes and catches a little light. Dragging leaves a trail of
  rings. Several can overlap. Each fades within a few seconds.
- A touch that ends inside a region still counts as choosing it; the ripple is feedback
  for the tap, not a separate gesture. The transition into the camera or the Sony screen
  starts after a short beat so the first ripple is seen.
- A black seam divides the two regions, with "CINEMA HUD" on a black plate at its centre.
  The existing red line is not drawn on this screen.
- Labels are near-black and sit on the colour. They must stay readable wherever the flow
  takes the colours; if a dark colour could drift under a label, the flow is constrained
  there or the label gets a light backing.
- Orientation rule: when the window is taller than wide the regions stack and the seam
  is horizontal; otherwise they sit side by side and the seam is vertical. This one rule
  covers iPhone portrait and landscape, iPad mini, iPad in both orientations, Split View
  and Slide Over widths, and Duo postures.
- With Reduce Motion on, the field is still and touches do not ripple.
- The drawing stops when the screen is not visible and must not noticeably warm the
  device or drain the battery while the start screen sits idle.
- Tapping **THIS IPHONE** asks for camera access if needed, then opens the camera. If
  access is denied, the region shows a one-line explanation and a button to Settings.
- Tapping **SONY CAMERA** opens the existing Mac Bridge and Wi-Fi panels as a second
  screen with a way back. Their content and behaviour do not change.
- The connection status line and error messages move to that second screen.
- The Mac keeps its current connect screen.

### 3. The phone as a camera source

- A new camera source implements the existing `CameraBackend` protocol using the device's
  own camera, and `CameraTransportKind` gains a case for it.
- Everything the existing screens show must come from real camera state: shutter, ISO,
  white balance, exposure compensation, focus mode, lens, battery where the screens show it.
- Mapping of existing controls:
  - Shutter, ISO, white balance (auto or Kelvin), exposure compensation, focus mode,
    touch-to-focus, take picture: supported from stage 1.
  - Start and stop movie: supported from stage 4. Until then the VIDEO / PHOTO switch is
    not shown for the phone source. This is the one exception to "disabled, not hidden":
    it is an unfinished feature, not a hardware limit, and a dead switch would read as a
    bug.
  - Manual control is a requirement from the owner, not an extra: shutter speed, ISO,
    white balance and focus must each be settable by hand from the existing controls, as
    well as left on auto. Exposure mode offers Manual and Auto in stage 1; choosing a
    shutter speed or ISO while in Auto switches to Manual, starting from the values Auto
    had reached. iOS has no built-in shutter priority (fixed shutter, automatic ISO); the
    app would have to run its own metering loop, so that mode is deferred to stage 3.
    Manual focus drives the lens position directly.
  - Aperture: shown as the lens's fixed value and not adjustable. iPhone and iPad lenses
    have no adjustable aperture, so this is the one exposure control that cannot be
    manual; the control shows the real f-number and is disabled.
  - Zoom: switches lenses and zooms between them.
  - Anything else the phone cannot do stays visible but disabled, using the existing
    `UnsupportedOperation` path, so the screens need no special cases.
- Front camera is available through a switch in the same place the app already offers
  camera-level choices.
- The live view must run at the camera's native preview rate without a JPEG encode and
  decode per frame. The current protocol streams JPEG data; how frames reach the existing
  Metal view without that cost is left to the builder.
- Photos and clips from the phone camera live in the Photos library only, saved add-only.
  The app folder is a working cache for the current session and is cleared once a capture
  is safely in Photos; phone captures are not kept permanently in Documents/CinemaHUD the
  way Sony shots are, because that would store every large file twice.
- Phone photos appear in the existing review screen with the 100 % crop and zoom. The
  whole photo check (blur, exposure and grain grading in `ShotQuality`) is hidden for
  phone shots: its thresholds were calibrated on α6400 files and would mark a Night Amber
  photo as underexposed and any grained recipe as noisy. Recalibrating it for phone
  cameras is a later project.
- The screen stays awake while the phone camera is live, as it does when connected.
- Leaving the camera returns to the start screen and releases the camera.

### 4. Recipes

Six recipes, all approved by the owner from mockups, named by the designer (working names):

| Recipe | Character | Reference photos in the owner's archive |
|---|---|---|
| Night Amber | Deep teal-green shadows, glowing orange lights, heavy blacks | No. 01, 03, 29–32 |
| Blue Hour | Cool indigo overall, warm lamps left as accents | No. 02, 10 |
| Golden | Strong amber, silhouettes, dark foreground | No. 12, 21, 24, 40 |
| Overcast | Muted teal sky, reds and yellows kept strong | No. 04, 05, 38 |
| Daylight | Clean cyan sky, warm brick and stone | No. 22, 23 |
| Mono | High-contrast black-and-white | the archive's own monochrome presentation |

A seventh look, **70 mm**, is defined in section 6 and uses the same system.

- A recipe is data, not code: a named set of values for exposure bias, contrast,
  highlights, shadows, whites, blacks, white-balance shift, per-colour hue, saturation and
  luminance, colour grading for shadows, midtones and highlights, vibrance, saturation,
  clarity, texture, grain amount and size, and an optional glow around highlights.
- The colour and tone values are baked into a colour cube and shown live through the
  existing cube path. Clarity, texture, grain and glow are spatial and are applied to the
  saved photo; the viewfinder may approximate them or leave them out.
- Recipes are chosen from a row of chips on the phone-camera view, using the existing chip
  and accent styling. "None" is always first. The choice is remembered.
- Recipes also work on the Sony live view as a preview only. The Sony file is never altered.

**Where the values come from.** The owner's Lightroom library holds 99 edited photos with
full slider values at
`~/Pictures/Lightroom Library.lrlibrary/…/settings/` (one XMP file per edit, `crs:`
attributes). There are no saved presets or profiles. 95 of the 99 use no masks. Typical
adjustments where a slider was touched: contrast +18, highlights −15, shadows +11, blacks
−16, whites +11, clarity +17, texture +18, dehaze +19, vibrance +15, tint +15, yellow hue
−24, orange hue −15, grain about 12 on seven photos. The ranges are wide, so the edits must
be grouped by look, not averaged. The published archive at
`awannabephotographer.shivvyas.com/gallery` (47 photos, colour shown on hover) is the
visual target for each group.

**How a recipe is accepted.** For each recipe, the builder renders it onto an unedited
photo and places it next to the owner's own edit of a similar scene. The owner approves or
asks for changes. The result will be close to the Lightroom look, not identical: Adobe's
slider maths is not public.

### 5. Capture quality

- Where the device offers Apple ProRAW: capture ProRAW, develop it with a gentle rendering
  (protected highlights, light noise reduction, modest sharpening, little local contrast),
  apply the recipe, and save a HEIF.
- Elsewhere, including most iPads: capture Apple's processed photo at the highest quality
  setting and apply the recipe.
- Photos taken with a recipe are saved in standard range. The recipes come from
  standard-range Lightroom edits and are signed off against them, and an HDR highlight
  layer on top would change the approved look on HDR screens.
- Photos taken with recipe "None" through Apple's processed path keep Apple's own HDR
  gain map. ProRAW developed by the app with recipe "None" is saved in standard range.
- Full sensor resolution where the device offers it, with a 12-megapixel option.
- A setting, off by default, also keeps the untouched original (the ProRAW file or the
  unprocessed HEIF) in Photos alongside the finished photo. Whether that is one Photos
  item with two resources or two items is left to the builder.
- Capture stays responsive: the shutter can be pressed again while the previous photo is
  still being developed, and the review screen shows a quick preview first, as it does for
  Sony shots.
- Known limit, to be stated plainly in the app's description: this uses Apple's own
  multi-frame merge. It does not do its own.

### 6. Video on the phone camera: Open Gate and the 70 mm look

These live inside the phone-camera view, using the app's existing video mode and controls.

- **Format** choice in video mode: `16:9` and `OPEN GATE`.
  - Open Gate records the full sensor area instead of a 16:9 crop.
  - The bar for calling a format Open Gate: it covers the full field of view of the
    sensor and is at least 3840 pixels wide. A smaller full-field 4:3 video format, which
    many iPhones and iPads have, is offered honestly as `4:3` and is never labelled Open
    Gate. App Store copy may claim Open Gate only "on supported iPhones".
  - Whether a given device offers a full-sensor video format to third-party apps is
    discovered when the camera starts. Apple has shipped open gate in its own Final Cut
    Camera on iPhone 17 Pro, and at least one third-party app advertises it, but the
    public interface for it has not been confirmed for this design. If the device has no
    such format, the option reads `OPEN GATE · NOT ON THIS DEVICE` and is disabled. The
    app never fakes it by cropping or scaling.
- **Frame guides** gain `1.43` and `2.20` alongside the existing ratios. They are guides
  over the picture, as today; they do not crop the recording.
- **70 mm** look: gentle highlight roll-off, slightly lifted and soft blacks, rich but not
  loud colour, fine grain, and a soft glow around bright lights. It is one more recipe and
  is available for photos as well.
- Looks are recorded into the video by default, because the point is that the footage
  comes out with the look. A setting records clean and shows the look as a preview only.
- A recorded look is the whole look: colour, tone, grain and glow. It is not acceptable
  for 70 mm footage to come out without its grain and glow.
- Look-recorded clips are standard-range HEVC. Clean clips use the best the device
  offers at the chosen format, including HDR.
- If a device cannot hold the chosen resolution and frame rate with a look recorded, the
  app offers the highest combination it can hold and says so. It does not drop frames
  silently. The floor that must work with a look on every supported device is 1080p at
  24, 25 and 30 frames a second.
- Resolution and frame rate are real capture controls on the phone source, replacing the
  "Set on camera" notes shown for Sony: 1080p and 4K, at 24, 25, 30 and 60, limited to
  what the device offers for the chosen format.
- Sound is recorded from the device microphone; the microphone prompt appears the first
  time video mode is entered.
- Clips are saved to Photos, like phone photos.
- The existing monitoring tools (zebra, peaking, false colour, scopes, guides) work as
  they do for a Sony camera.
- The frame path built in stage 1 must be able to feed a recorder later without being
  rebuilt.

### 7. Layout across devices

- Every new screen must be checked on: a small iPhone, a large iPhone, both in portrait
  and landscape; iPad mini and a 13-inch iPad in both orientations; iPad Split View at one
  third and one half; and the Duo postures the app already handles (closed, open, book,
  tent).
- The start screen follows the orientation rule in section 2.
- The loading screen keeps its content within a readable width on iPad: the status rows do
  not stretch across a 13-inch screen.
- The recipe chips scroll horizontally when they do not fit and never push existing
  controls off screen.
- The phone-camera view reuses the existing portrait, landscape and Duo layouts of
  `MobileCameraView`. Where the device's camera picture has a different shape from a
  Sony's 3:2, the picture is fitted, never stretched.
- VoiceOver labels on both start-screen regions, the status rows, and every recipe chip.
  Text respects Dynamic Type where the existing screens do.

## Constraints

- iOS 17 remains the minimum. Features that need a later system or particular hardware
  appear disabled with a reason; they do not hide.
- The Simulator has no camera. A debug-only stand-in source, switched on by an environment
  variable in the style of the existing `CINEMAHUD_ADDRESS`, must make every new screen
  reachable for layout checks and App Store screenshots.
- New permission text is needed for the camera and, for video, the microphone. The in-app
  legal pages and the website privacy page must describe on-device camera use before
  submission.
- Existing visual language only: `Theme` colours and type, square-cornered panels. The
  start-screen field is the one place colour beyond the palette appears.
- The repository is public. Nothing from the owner's Lightroom library is committed; only
  the derived recipe values are.

## Build order

Each stage can ship on its own.

1. Loading screen, start screen, and the phone as a basic photo camera (no recipes,
   Apple's processed photo, no video). Stage 1 saves JPEG, because the existing review,
   save and bridge paths are built around JPEG files; HEIF arrives with stage 3.
2. The six recipes: live preview, applied to saved photos, owner sign-off on each.
3. Capture quality: ProRAW development, HDR output, full resolution, keep-original setting.
4. Video on the phone camera: plain 16:9 recording, Open Gate, the 1.43 and 2.20 guides,
   the 70 mm look, record-with-look.

After stage 1 the App Store name ("Cinema Monitor HUD"), subtitle, description and
screenshots no longer describe the app. Updating them is part of shipping stage 1; the
wording is the owner's to approve.

## Designer's calls for the owner to check

- The split turns side by side on wide screens, with a vertical seam.
- The red divider line is dropped on the start screen; a black seam replaces it.
- A tap both ripples and chooses; the screen changes after a short beat.
- Recipe names are working names.
- The photo check (blur, exposure, grain) is hidden for phone shots until recalibrated.
- Looks are recorded into video by default, with a setting to record clean; recorded
  looks are standard range.
- Photos with a recipe are standard range; HDR is kept only with recipe "None".
- A format is called Open Gate only if it is full-sensor and at least 3840 pixels wide.
- All phone video, including plain 16:9, arrives in stage 4; the video switch is not
  shown for the phone camera before then.
- Phone photos are kept in the app's Files folder like every other camera's, and added to Photos when that is allowed. (Changed in stage 1: keeping them in Photos only lost every shot when Photos access was off.)
- The network search for a Mac starts when SONY CAMERA is tapped, not at launch.
- Keeping the untouched original is off by default.
- Recipes preview on the Sony live view but never change Sony files.
- The Mac app is untouched.

## Left to the builder

- Where the phone camera source lives in the package and how frames reach the Metal view.
- The exact Core Image chain for each recipe value and for the gentle ProRAW rendering.
- How the edits are grouped into the six recipes, subject to the owner's sign-off.
- How the start-screen field is drawn (most likely a Metal or SwiftUI shader), as long
  as it matches the prototype's feel, is cheap enough to idle on, and stills under Reduce
  Motion.
- File format details for recipes.
- Test structure, following the existing `Tests` layout.
