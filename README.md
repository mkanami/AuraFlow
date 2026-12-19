<p align="center">
  <img src="Resources/AppIcon.png" width="120" alt="AuraFlow icon" />
</p>

<h1 align="center">AuraFlow</h1>

<p align="center">
  Native live wallpapers for macOS.
</p>

<p align="center">
  <a href="https://github.com/mkanami/AuraFlow/actions/workflows/tests.yml"><img src="https://github.com/mkanami/AuraFlow/actions/workflows/tests.yml/badge.svg" alt="Tests" /></a>
  <a href="https://github.com/mkanami/AuraFlow/releases"><img src="https://raw.githubusercontent.com/mkanami/AuraFlow/mkkitsune/download-badge/downloads.svg" alt="Downloads" /></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black" alt="macOS 13 or newer" />
  <img src="https://img.shields.io/badge/Swift-5.9-F05138" alt="Swift 5.9" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License" /></a>
</p>

<p align="center">
  Use your own video, animation, image, or terminal program — or download a
  wallpaper from the built-in catalog.
</p>

<p align="center">
  <img src="docs/media/macos/auraflow-four-wallpapers-native-glass.png" width="900" alt="AuraFlow preview with anime, CMatrix, golden bonsai, and alpine wallpapers beneath one native interface" />
</p>

## Highlights

<table>
  <tbody>
    <tr><td><strong>Desktop playback</strong></td><td>Loop animated wallpapers behind desktop icons across connected displays.</td></tr>
    <tr><td><strong>Lock Screen</strong></td><td>Play a wallpaper on the Lock Screen too, or a different one than on the Desktop.</td></tr>
    <tr><td><strong>Wallpaper Catalog</strong></td><td>Browse, preview, download with progress and cancellation, and reopen wallpapers without leaving the app.</td></tr>
    <tr><td><strong>Local media</strong></td><td>Open videos, GIFs, WebM files, and still images from your Mac.</td></tr>
    <tr><td><strong>Terminal wallpapers</strong></td><td>Run CLI animations, static compositions, and terminal dashboards as wallpapers.</td></tr>
    <tr><td><strong>Playback controls</strong></td><td>Change speed and volume, mute, pause, resume, and automatically pause for fullscreen apps.</td></tr>
    <tr><td><strong>Scaling</strong></td><td>Use one Fill / Fit / Stretch control for the installed media or terminal wallpaper.</td></tr>
    <tr><td><strong>Wallpaper effects</strong></td><td>Frost, Embers and Moss borders, a blinking garland, water and soap bubbles, plus parallax, glow, bloom, blur and rain, all with live controls.</td></tr>
    <tr><td><strong>Launch at login</strong></td><td>Restore your selected wallpaper automatically when you sign in.</td></tr>
    <tr><td><strong>Video conversion</strong></td><td>Built-in ffmpeg converts AV1, VP9, HEVC and other videos and blends them to 60 fps with the Mac's hardware encoder. Nothing to install.</td></tr>
    <tr><td><strong>Safe removal</strong></td><td>Stop AuraFlow and restore your exact macOS wallpaper with one action.</td></tr>
  </tbody>
</table>

## Latest release — 1.3.6 Hotfix

Build **37** follows the [UX upgrade](https://github.com/mkanami/AuraFlow/releases/tag/v1.3.6).
It fixes a 30-second startup failure after updating with Launch at Login enabled.
Choose **Desktop** or **Lock Screen** to change one wallpaper, or click **×**
beside its name to remove it. The other screen keeps its selection, even when
you click during startup.

- The main window shows what plays on the **Desktop** and on the **Lock Screen**.
  **Set on Both**, **Set on Desktop** and **Set on Lock Screen** place the
  wallpaper in the preview; the other place keeps its own.
- Any mix works: videos, Terminal animations and Wallpaper Engine projects,
  including two Terminal animations at once.
- Locking and unlocking with a Terminal wallpaper no longer flashes your own
  wallpaper, and your exact Desktop wallpaper comes back when AuraFlow stops.
- ffmpeg is built in for Apple Silicon and Intel and encodes with the Mac's
  hardware H.264 encoder.
- Settings and Terminal Wallpaper settings are split into tabs.
- Opens on Intel Macs whose graphics report no GPU architecture, such as macOS
  in a virtual machine, and keeps the wallpaper playing while a newer AuraFlow
  replaces its helper.
- Terminal wallpapers show on the Desktop, the Lock Screen and in the preview
  on Intel Macs whose graphics have their own memory.
- After AuraFlow is opened once, macOS no longer asks about its wallpaper
  helpers at every launch.

See the [release notes](https://github.com/mkanami/AuraFlow/releases/tag/v1.3.6-hotfix)
and [changelog](CHANGELOG.md) for details. The app is universal: Apple Silicon
and Intel.

## Installation

1. Download the latest [`AuraFlow.dmg`](https://github.com/mkanami/AuraFlow/releases/latest/download/AuraFlow.dmg).
2. Open the disk image and drag **AuraFlow** into **Applications**.
3. Launch AuraFlow from Applications. AuraFlow is not notarized by Apple, so
   the first launch says macOS cannot verify it. Click **Done**, open **System
   Settings → Privacy & Security**, and click **Open Anyway** beside AuraFlow.
   This is needed once; AuraFlow's own helpers then start without asking.

No account is required. The online catalog, CLI package metadata, and package
installation need an internet connection. Local media and installed terminal
programs can run offline.

## Getting Started

1. Select **Change Wallpaper** to open a local file, or choose a wallpaper in
   **Wallpaper Catalog**. For CLI animations and dashboards, open **Terminal Wallpaper**.
2. Check the wallpaper in the main preview.
3. Select **Set on Both**, **Set on Desktop** or **Set on Lock Screen**. The
   other place keeps what it shows, so the Desktop and the Lock Screen can play
   different wallpapers.
4. Select **×** beside a place to give it back to your own wallpaper, or
   **Remove Wallpaper…** under **More** to stop AuraFlow on both.

### Main controls

| Control | Action |
| --- | --- |
| **Desktop · Lock Screen** line | Shows what plays in each place. Click a name to show it in the preview; **×** gives that place back to your own wallpaper. |
| **Set on Both** | Play the preview on the Desktop and the Lock Screen. |
| **Set on Desktop** | Play the preview on the Desktop; the Lock Screen keeps its wallpaper. |
| **Set on Lock Screen** | Play the preview on the Lock Screen; the Desktop keeps its wallpaper. |
| **Pause / Resume** | Pause or resume the wallpaper in both places. |
| **More** | **Performance** (playback state and resource usage) and **Remove Wallpaper…**, which asks first. |
| **Change Wallpaper** | Select media stored on this Mac or import a Wallpaper Engine project. |
| **Terminal Wallpaper** | Find, install, and preview terminal programs or enter a custom command. |
| **Wallpaper Catalog** | Browse online wallpapers. |
| **Downloaded Wallpapers** | Reopen previously downloaded wallpapers. |

The menu bar menu offers the same places, Pause, Settings and Remove. Still
images do not show Pause. Wallpaper Engine projects play on the Desktop and show
their still frame on the Lock Screen, so they go on both places or on the Desktop.

**Settings** has four tabs:

| Tab | Contents |
| --- | --- |
| **General** | Launch at login, Pause for full-screen apps, Play on Lock Screen. |
| **Playback** | Blend Interpolation (60 fps) and Scale Algorithm. |
| **Effects** | Wallpaper effects. |
| **Videos & Storage** | Video Optimization for imported videos and Clear Cache & Downloads. |

Scale immediately updates the installed media or terminal wallpaper, even when a
different source is selected in the preview. Without an installed wallpaper, it
updates the selected preview. The default is **Fill**; Lock Screen playback is
enabled by default. Scale is unavailable for web projects.

Open the **Effects** tab in Settings to enable effects for the
Desktop, Lock Screen and main preview. Effects work with images, videos, terminal wallpapers,
and web projects. Choose **Frost**, **Garland**, **Water** or **Bubbles**. Each tile turns its
effect on or off and keeps its settings. Frost has Embers and Moss variants. Garland can be on together with Frost, Water or
Bubbles; those three replace each other. Everything else is under
**More Effects**, where each effect is adjusted separately. Controls include depth, smoothing, light color, glow size,
blur, bloom, particle density, rain color, speed, and wind. **Falling Rain** is blue by
default, with red, cyan, purple, green, gold, pink, and white alternatives. Its
color is independent of the lighting palette. Rain has three depth layers
(70% distant, 25% middle, 5% foreground), varied fading streaks, and soft motion
blur on the rare foreground drops. Streaks have a tapered exposure profile,
soft edges and a subtly desaturated lit core, without round particle heads.
Slow gusts determine its direction; the cursor adds only a small depth offset.
The chosen rain color stays primary, with restrained brightness and accent
colors sampled from the wallpaper. Small samples update at most every two
seconds while rain is visible; sprites and blur are cached. **React to cursor** follows
the pointer for lighting and parallax; turn it off for ambient motion. Flat media uses
simulated depth: the wallpaper, light, and foreground particles move at different
rates, without separating objects in the source image.

**Garland** hangs a string of lights along the top, bottom, left or right edge,
in any combination. **Color** is multicolor, warm white, icy blue, candy cane or
a custom color. **Mode** is Steady, Twinkle, Chase, Blink or Fade, with separate
brightness, speed and bulb size. The fastest mode stays at 1.5 cycles per second,
under the three-flash limit for photosensitive viewers. On the Desktop the string
stays clear of the menu bar, notch and Dock. Bulbs swing when the cursor brushes
past them. With Frost on, the lights glow wider through the ice. Blinking changes
only layer opacity; bulb artwork is drawn once per color.

**Bubbles** are iridescent soap bubbles that rise through the screen. A slow
cursor nudges them aside; a quick flick pops them. At most 30 are on screen.

**Frost** combines cloudy
ice with fine feathered crystals. **Freeze reach** runs from a very thin rim at
0% to ice across the full screen at 100%, including the center. The actual
cursor melts a local patch, fast sweeps leave a connected trail, and the rim
freezes over after the pointer leaves.
Intensity, reach, **Melt radius** and **Refreeze speed** are independent controls.
Melt radius ranges from a small spot to a broad circle around the cursor,
including when the whole screen is frozen.
Turn off **React to cursor** to keep an undisturbed rim. Material textures are
cached independently of coverage. Coverage and cursor motion update only a
small alpha mask; untouched cells do no simulation work. Artwork generation
runs off the UI thread, with one active job and only the latest resize retained.
Live Desktop and preview
surfaces support melting; prepared native Lock Screen movies contain the rim
without cursor input.

**Rain on Glass** is a separate mode and can run together with Falling Rain.
Small beads have individual, fixed asymmetrical contours, proportions and
orientations. **Sliding drops** independently enables large drops that release
from the glass, accelerate and bend along the pane. Their bodies gradually
stretch, lean and settle. A damped contact-line model deforms the rear neck,
leading bulge and shoulders as each drop crosses uneven glass adhesion, so its
contour visibly changes even during slow, steady sliding. The rear contact patch
stretches into a narrow tail, while the leading body widens and rounds back out.
Acceleration, braking, turns and absorbed
water drive the deformation; pinned drops relax instead of looping a wobble.
Collected beads attach through a water neck, stretch
toward the live receiver and transfer their volume progressively. Both menisci
deform into the contact; the curved neck widens gradually while the rear lobe
stays pinned, then drains. Joined water shares a softened optical surface and
the receiving bulge relaxes after absorption. Depositing
water in the trail reduces a flowing drop's size; off-center collection can
bend its course. Colliding drops converge smoothly as they merge, leaving
connected fading water trails. Turn it off to
keep the glass beads still while Falling Rain continues. Intensity, sliding
speed, wind, blur and refraction have independent controls. Clear water takes its color from
the wallpaper itself. A Metal water normal map refracts the actual wallpaper
frame, including live video and terminal surfaces. Falling Rain is composed
behind the glass and sampled through the same refraction, including inside
drops and trails; dry areas retain the original rain. Photos are cached; video and
terminal frames stay on the GPU. Web projects use bounded snapshots of their
own view (at most 8 per second). Glass rendering is capped at 30 fps and a
1920-pixel longest edge, with one GPU frame in flight. Unavailable media or
Metal leaves the original wallpaper visible. No screen capture is used.

Effects are off by default and preferences survive restarting AuraFlow. Live
renderers pause when playback is paused, the display sleeps, or Reduce Motion is enabled.
The Desktop renderer also pauses while hidden or locked. Prewarmed, hidden
saver hosts do not run effects. Low Power Mode keeps cursor effects at 30 fps instead of 60 fps.
The live saver uses a visible-only dispatch clock, independent of the protected
host's throttled timers and screen-bound display links. Glass keeps a stable
30 fps cadence despite timer jitter. Drawable acquisition runs off the main
thread, with one bounded request, so a busy protected compositor cannot freeze
cursor motion. When Metal
composes falling rain with glass, unused particle layers and sprite textures
are skipped; sprite fallback preserves the same particle positions and optics.
Effects do not change media files,
Launch at Login, or the saved macOS wallpaper.

When launch at login is disabled or playback fails to start, AuraFlow restores
the user's macOS wallpaper for the Desktop and Lock Screen. A separate recovery
helper checks at login and periodically while signed in; it does not start
wallpaper playback. Saved wallpaper choices remain available for the next Start.

## Wallpaper Catalog

Video wallpapers can play their embedded audio. **Speed** and **Volume** share
the preview's top row; the speaker button mutes/restores sound. Volume starts
muted and is saved. Desktop music plays only when the Desktop has
no visible application windows, including AuraFlow. Closing, hiding or minimizing
the windows resumes music from its paused position. Video and music have separate
timelines; video quality, speed and fullscreen behavior do not rewind the music.
The main wallpaper preview also plays embedded or companion music at the selected
volume while AuraFlow is the active application. Switching to another app,
hiding, minimizing or closing the preview pauses its music; returning to the
visible preview resumes the same position. The preview waits for Desktop music to pause, and stays
silent during the screen saver, Lock Screen and sleep.
Scrolling keeps the preview video and effects moving. Only window dragging and
resizing hold the last composed frame temporarily; the separate music clock is
unaffected. This gate applies only to the app preview, not Desktop or Lock Screen
playback.
Catalog cards and downloaded wallpapers show an **Audio**
music-note badge when sound is detected in the original video. Empty/silent
audio tracks do not earn a badge; the Volume control shows **No audio** for
confirmed silent wallpapers. Catalog checks use bounded audio-only samples.

Wallpaper effects also render on the Lock Screen with the same settings and
strength as the Desktop, including falling rain and rain on glass together.
On macOS 26, placing a wallpaper on the Lock Screen preselects AuraFlow's signed live Screen Saver provider
for both Desktop and Idle before a manual or automatic lock. The provider uses
the original media and the same effects view, cursor smoothing and Metal water
renderer as the Desktop; playback is not limited to a prepared 30-second loop.
The unlocked Desktop keeps its own renderer. Hidden system instances pause
video decoding and effects. Native wallpaper descriptors and appearance settings
are restored when the installation is removed.

**Set on Lock Screen** preserves the user's native Desktop or the wallpaper playing there. With visible
effects enabled and the bundled effects renderer available, local media uses the
live saver rather than waiting for a pre-rendered movie. Without live effects,
macOS 26 can use the native Aerial path; earlier macOS versions use the saver.
Terminal wallpapers also play on the Lock Screen alone, and two Terminal
animations can play at once, one in each place.
The Lock Screen never plays music.

The **Music** tab collects videos with confirmed sound from DesktopHut and
LiveWallpapers4Free. Music and lofi listings are loaded through bundled
api-anything operations, then checked against the original audio. Reviewed
pairings can use a separate instrumental soundtrack. The current selection has
305 entries after the text and watermark audit. Approval includes the first
video frame, samples across the clip, enlarged corners, and the artwork poster;
warning placeholders are excluded rather than replaced with unreviewed frames.

On macOS, **Anime** combines MoeWalls, DesktopHut and LiveWallpapers4Free;
**Anime Nature** uses MotionBGS and **Scenic** uses Dareful. New-site API
operations and local verification commands are documented in
[Catalog APIs](docs/catalog-apis.md).

The catalog uses lightweight media for previews and downloads the original file
only after you select **Download**. Saved files appear under **Downloaded
Wallpapers** and are reused on the next launch. Downloads show progress and can
be cancelled without changing the current wallpaper. The file arrives as one
stream that starts with the first byte, and a dropped connection continues
from where it stopped instead of starting over.

The preview keeps playing while a wallpaper downloads, and a preview opened
during a download still starts. Previews are small files or a 2 MB sample, so
the download keeps nearly its full speed; lookups for other cards wait until it
finishes. Card posters load six at a time and are kept on disk as small
thumbnails, so the catalog shows them at once the next time. **Clear Cache & Downloads**
removes them.

## Compatibility

### Terminal wallpapers

Open **Terminal Wallpaper** to search installed commands and Homebrew packages,
or add a custom command. Presets include Asciiquarium, lavat, CMatrix, pipes,
cbonsai, and Nyan Cat, with both animated and static bonsai modes. Programs are
installed on demand; Homebrew is needed to install packages, not to run commands
already available on your Mac.

Previewing a command does not replace the installed wallpaper. Use **Set on
Both**, **Set on Desktop** or **Set on Lock Screen** to apply it and **Pause /
Resume** to pause or resume an animation. Static commands keep
their completed frame. Changing Scale does not restart the CLI. Font, background,
and frame rate are in the **Appearance** tab of Terminal Wallpaper settings
(tabs: Programs, Appearance, Behavior, Status); **Apply Changes** appears when
there is something to apply.

Search is not limited to the presets, so compatibility depends on the selected
program. Commands requiring files, stdin, authentication, or interactive setup
may not work as wallpapers. If a command fails, AuraFlow keeps the previous
preview and asks you to choose another program. Terminal wallpapers are visual
only and do not play audio.

### Local Wallpaper Engine projects

Open **Downloaded Wallpapers**, switch the library above its heading to
**Wallpaper Engine**, and choose **Import Wallpaper Engine…**. Import accepts
the wallpaper video or HTML entry file, an unpacked project folder, `project.json`, or a Workshop `431960` folder with
projects in its immediate subfolders. You can also drop a project onto AuraFlow
or use the import action in Wallpaper Catalog or the menu-bar Change Wallpaper
menu. No Steam account or Workshop downloads are involved.
When selecting a video or HTML file, AuraFlow automatically reads the nearest
enclosing `project.json` and checks that the selected file is its declared entry.
Scene projects with MP4 assets are still unsupported. Standalone videos without
Wallpaper Engine metadata use **Choose video or image…**.
The import picker opens in Steam's local Wallpaper Engine Workshop folder when
available, including additional libraries from `libraryfolders.vdf`. Otherwise it
checks authored projects, the last import folder, then the local Steam library;
you can always navigate to a different folder manually.

Video projects use AuraFlow's existing media pipeline. Web projects use WebKit
for HTML/CSS/JavaScript, Canvas and WebGL, with project property controls. Import
and Preview do not apply wallpapers: use **Set on Both** or **Set on Desktop**.
Placing another wallpaper replaces the playing one in one step. Imported copies and property
values are stored separately from the original project. Identical imports are
deduplicated; edited projects become separate versions.

Web compatibility is intentionally limited: local assets only, no external
network, downloads, system permissions, audio reaction, music metadata, RGB or
file/directory property selectors. Workers are disabled because worker contexts
cannot receive the offline sandbox's WebKit user scripts. Hidden preview and
fullscreen-paused web content is unloaded and restored with its property values.
The desktop helper survives closing AuraFlow. Web Lock Screen integration uses
a **static snapshot**, not a second animated browser; missing or black snapshots
are reported as errors. Scene, application and ZIP imports are unsupported.

## Platform compatibility

| Environment | Desktop | Lock Screen |
| --- | --- | --- |
| macOS 26 or newer | Animated playback | Native animated playback |
| macOS 13–15 | Animated playback | Included screen saver integration |
| Apple Silicon | Supported | Supported |
| Intel Mac | Supported | Supported |

Native Lock Screen integration depends on APIs available in macOS 26. AuraFlow
keeps the older screen saver path for earlier supported releases.

## Architecture

AuraFlow is a Swift Package split into small runtime components:

| Component | Responsibility |
| --- | --- |
| `WallpaperControlApp` | SwiftUI interface, previews, catalog, downloads, and user actions. |
| `AuraWallpaperAgent` | Long-running wallpaper playback and lifecycle coordination. |
| `AuraWallpaperCore` | Shared models, persistence, recovery, and platform operations. |
| `AuraWallpaperNativeBridge` | Isolated macOS 26 native wallpaper integration. |
| `AuraTerminalWallpaperCore` | Terminal configurations, CLI discovery, installation, and runtime state. |
| `AuraTerminalRendering` | Terminal parsing, composition, and CoreText / Metal rendering. |
| `AuraTerminalWallpaperAgent` | Independent CLI playback and shared Desktop / Lock Screen frames. |
| `AuraWallpaperEngineCore` | Validated local imports, project properties and isolated WebKit rendering. |
| `AuraWebWallpaperAgent` | Independent desktop web playback and static Lock Screen snapshots. |
| `AuraFlowLockScreenSaver` | Lock Screen fallback for earlier macOS versions. |

Media playback uses AVFoundation; terminal programs run through a PTY and render
with CoreText and Metal. AppKit bridges are limited to macOS window and wallpaper
behavior that SwiftUI does not expose directly. Normal playback does not require
FFmpeg. Video conversion, catalog previews and Blend Interpolation use the bundled
ffmpeg in `Contents/Resources/BundledTools`: a universal LGPL 2.1+ build with
dav1d that encodes H.264 with VideoToolbox, built by `scripts/build_ffmpeg.sh`.
Video Optimization settings apply to newly imported local videos, not terminal
programs or an already installed wallpaper.

## Build and Test

Requirements:

- Xcode with the macOS SDK
- Swift 5.9 or newer
- macOS 13 or newer
- FFmpeg (`ffmpeg` and `ffprobe`, e.g. from Homebrew) for video preprocessing tests

Run the test suite:

```sh
AURAFLOW_DEDICATED_TEST_SESSION=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  ./scripts/test_macos_app.sh
```

Run the full AppKit suite in CI or a dedicated macOS login session: it opens
real windows. On an active desktop, use focused noninteractive tests instead.

The [wallpaper session regression tests](docs/wallpaper-session-regressions.md)
cover unwanted locks, animation after login and unlock, and native Lock Screen
readiness. In a dedicated test session, run
`AURAFLOW_DEDICATED_TEST_SESSION=1 python3 scripts/verify_session_regressions.py`
to verify that each test rejects its corresponding bug in a temporary package.
`python3 scripts/verify_session_regressions.py --core-only` checks Dock safety
without opening windows or running real system actions.

Real WebKit integration tests require an unlocked interactive macOS session.
They validate Canvas/WebGL snapshots and property/network behavior without
changing the system wallpaper or Screen Saver:

```sh
AURAFLOW_WEBKIT_TESTS=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  swift test --package-path macOSApp --filter WebWallpaperIntegrationTests
```

Build the bundled universal ffmpeg once (about 15 minutes; output in
`.build/bundled-ffmpeg/`), then create a universal `arm64 + x86_64` release:

```sh
scripts/build_ffmpeg.sh
REQUIRE_UNIVERSAL=1 REQUIRE_FFMPEG_RUNTIME=1 scripts/build_release.sh
```

Artifacts are written to `dist/` by default. Set
`AURAFLOW_OUTPUT_DIR` to choose a different destination. See
[Releasing](docs/releasing.md) for signing, archive validation, and optional
bundling of portable FFmpeg tools.

## Repository Layout

```text
macOSApp/                   Swift package, app, agents, bridges, and tests
scripts/build_release.sh   Universal release, signing, ZIP, and DMG pipeline
scripts/test_macos_app.sh  Core and UI test suites in separate test hosts
script/build_and_run.sh    Local optimized build and launch helper (--debug for lldb)
docs/                      README media and release documentation
```

## Troubleshooting

- If a **Set on** button is unavailable, hover over it: the tooltip says why.
- If a catalog download was interrupted, reopen the card and download it again.
- Open **More → Performance** when playback is not running as expected.
- Keep enough free storage for the original wallpaper and temporary media
  processing.

When filing an issue, include the macOS version, Mac model, wallpaper format,
and the action that triggered the problem.

## Contributing

Bug reports and focused pull requests are welcome. Keep platform changes scoped,
add regression coverage where practical, and run the test suite before opening
a pull request.

## License

AuraFlow is available under the [MIT License](LICENSE).
