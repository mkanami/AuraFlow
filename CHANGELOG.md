# Changelog

## Unreleased

- AuraFlow could quit while it looked up a Terminal animation's program if that program's file was replaced at the same moment, for example during a Homebrew upgrade. It now checks each candidate once and moves on.
- A video left on the Lock Screen alone came back to the Desktop after the first unlock. With wallpaper effects on, the Lock Screen shows the video through AuraFlow's screen saver, which also stands in for the Desktop while the Mac is locked. On unlock AuraFlow put your own Desktop back only in the wallpaper settings file; macOS's wallpaper service kept showing the video and soon wrote it back over your choice. Unlock now restores your exact Desktop while the service is stopped and starts it again, so the Desktop shows your wallpaper. A Desktop that an earlier unlock lost this way is repaired at the next unlock or launch.
- × beside the Desktop did nothing useful while a video played there and a Terminal animation on the Lock Screen: after 45 seconds AuraFlow said it "stopped waiting for the playing wallpaper to stop", the video kept playing and the animation was gone. The Terminal animation had selected AuraFlow's screen saver and kept your own one to restore, so the video's removal found no saved choice of its own and failed. The video now leaves the screen saver to the animation that selected it, which puts your own saver back when it stops; Remove Wallpaper… under ⋯ had the same failure and works too. When a removal does fail, the main window says why at once.
- Text and controls over the preview follow each wallpaper's own brightness from the first frame. Switching to a light wallpaper showed light glass first and the right contrast a moment later; AuraFlow now shows a new wallpaper only together with its measured contrast and keeps one look for a whole video, so changing brightness does not flicker.
- The close, minimize and zoom buttons now sit on the same row as the Speed/Volume bar and move with it as the window is resized or zoomed, like the buttons of toolbar windows in macOS apps. They stay the system's own buttons, and the bar under the taller title bar keeps its clicks.
- The first Start after installing a downloaded AuraFlow failed with "The wallpaper agent stopped before Lock Screen was ready". macOS checks a newly installed agent before its first launch, so the agent recorded its PID later than AuraFlow looked for it. Start now waits for the agent to finish launching (up to 30 seconds) and reports at once, with the agent's reason, if it exits instead.
- After a download, macOS asked about AuraWallpaperAgent and refused to open AuraWallpaperNativeBridge at every launch, although AuraFlow itself had been opened. AuraFlow copies these helpers into Application Support, and the copies kept the download mark from the app. They are now installed without it, and copies left by build 18 are cleared at the next launch; the app bundle keeps its own mark. The 1.3.6 downloads are refreshed as build 19 with this fix.
- The 1.3.6 downloads were refreshed again as build 18 with the Intel graphics fix below.
- Terminal wallpapers show on the Desktop, the Lock Screen and in the preview on Intel Macs whose graphics have their own memory. AuraFlow rendered those frames into shared textures, which such a GPU leaves empty; it now uses managed textures there and publishes each frame after drawing it. Apple silicon is unchanged. A probe workflow (`gpu-probe.yml`) shows what Metal does on GitHub's runners.
- AuraFlow no longer quits two seconds after opening on Intel Macs whose graphics report no GPU architecture, such as macOS in a virtual machine. The dashes of the Speed and Volume sliders were drawn with a SwiftUI Canvas, which loads a precompiled Metal archive that macOS refuses on such a GPU by stopping the app. They are now one shape with the same look. A test keeps the interface free of the SwiftUI drawing APIs that need that archive, and the published release is launched on GitHub's Intel Mac before it counts as verified.
- A Terminal animation started on the Lock Screen right after login or wake, beside a Desktop video, gets up to 20 seconds for its first frame instead of failing after 3.5 seconds; the wait still ends at once when the helper quits or its program fails, and the message says what happened and what to try.
- Stopping the Terminal Wallpaper helper, including after a failed start, lets it hand the Desktop and Lock Screen back to your own wallpaper instead of leaving a black screen.
- Opening a new AuraFlow version while a wallpaper plays no longer stops it. Installing the new wallpaper helper over the running one made macOS stop reporting the running helper's file; the helper then quit as if another AuraFlow had taken over, and the app, seeing no helper, did not start the new one. The running helper is now still recognized by its process ID, start time and name, so the app replaces it with the new version.
- After Set, the Lock Screen helper gets up to 20 seconds to start and prepare instead of 5. macOS restarts its wallpaper service at that moment, and on a busy Mac the helper could not answer in time, which left the Lock Screen unprepared until the next Set. The notice now says the Lock Screen is still being prepared, that it goes away once ready, and names the current buttons instead of the old Set Wallpaper.
- Video conversion, catalog previews and frame blending encode H.264 with the Mac's own VideoToolbox encoder instead of x264: several times faster, at the same measured quality with somewhat larger files. The bundled ffmpeg keeps only the formats and filters AuraFlow uses, which halves it (51 MB to 25 MB) and makes it LGPL instead of GPL.

## 1.3.6 — 2026-11-19

- Refresh the existing 1.3.6 downloads on 2026-12-14 as **1.3.6 UX upgrade**, retaining version 1.3.6 and build 17:
  - Main window: one line shows what plays on the Desktop and on the Lock Screen, and Set on Both, Set on Desktop and Set on Lock Screen put the wallpaper in the preview on either place while the other keeps its own. × gives one place back to your own wallpaper; Paused is shown in words.
  - Different wallpapers on the Desktop and the Lock Screen, in any mix of videos, Terminal animations and Wallpaper Engine projects, including two Terminal animations at once.
  - Locking and unlocking with a Terminal wallpaper no longer flashes your own wallpaper or makes the animation jump.
  - Your exact Desktop wallpaper comes back after Terminal and Wallpaper Engine wallpapers stop, are removed or move to the Lock Screen; switching places no longer leaves the stock macOS picture.
  - A slow or failing Lock Screen no longer stops the Desktop wallpaper, and Start works on a Mac without a downloaded Aerial wallpaper; errors name the cause and the next step.
  - Settings and Terminal Wallpaper settings are split into tabs; the menu bar menu follows the main window.
  - ffmpeg is built into the app for Apple Silicon and Intel, so video conversion, frame blending and AV1, VP9 and HEVC sources work without installing ffmpeg.
  - Details:
    - The main window now shows both places on one line, Desktop and Lock Screen, each with what plays there, and offers three buttons for the wallpaper in the preview: Set on Both, Set on Desktop and Set on Lock Screen. Each button always means the same place, and the other place keeps what it shows, so any wallpaper can go to either place in one click. The × beside a place gives it back to your own wallpaper without touching the other one, and clicking a wallpaper's name shows it in the preview. The menu bar menu offers the same three places. Apply, Lock Screen Only, Back on the Desktop and Keep Current are gone from the main window.
    - Two Terminal animations can now play at once: one on the Desktop, another on the Lock Screen. With a Terminal animation on the Desktop and another one in the preview, Lock Screen Only plays the preview on the Lock Screen and the Desktop animation keeps playing without a restart. Before, Lock Screen Only removed the Desktop animation, because AuraFlow ran one Terminal animation at a time. Desktop + Lock Screen with the Desktop animation in the preview puts it back on the Lock Screen; Apply still replaces both. Locking, the idle screen saver, sleep, wake and unlock show only the Lock Screen animation there, and Launch at Login changes neither.
    - Locking and unlocking with a Terminal wallpaper on the Desktop and the Lock Screen no longer flashes your own wallpaper or makes the animation jump. macOS animates these transitions from the system Desktop wallpaper, which stayed your own picture behind the Terminal window. While the animation plays on both, AuraFlow now selects its live saver for the Desktop as well; Lock Only and Remove put your exact Desktop wallpaper back.
    - Lock Only and Back on the Desktop move a playing Terminal wallpaper without restarting it. A restarted animation paused behind a full-screen app drew no fresh Lock Screen frame, so the move failed and left the wallpaper half moved; a failed move now leaves it where it played.
    - After unlocking, macOS could leave AuraFlow's Lock Screen saver in place of your Desktop wallpaper while a Terminal or Lock Screen-only wallpaper played. Covered by the Terminal window, it showed once the wallpaper moved to the Lock Screen only or was removed. Starting, moving or removing such a wallpaper now puts your exact Desktop wallpaper back; during a lock it is left alone.
    - A Terminal wallpaper playing on the Desktop and the Lock Screen can now move to the Lock Screen only with Lock Only, which gives the Desktop back to your own wallpaper. While a wallpaper plays only on the Lock Screen, a small Back on the Desktop button (also in the menu bar) puts that same wallpaper on the Desktop again, even while another one is in the preview.
    - The main window again confirms Terminal and Wallpaper Engine wallpapers when they start, move to the Lock Screen or are removed, and shows why when they fail. These messages had stayed inside Terminal settings and the Wallpaper Engine library after Apply moved to the main window.
    - Terminal and Wallpaper Engine wallpapers now keep your Desktop wallpaper the same way: after starting, stopping or removing them, or moving them to or from the Lock Screen, AuraFlow puts back your exact Desktop wallpaper if macOS left its stock placeholder while restarting the wallpaper service.
    - Apply always sets the new wallpaper on the Desktop and the Lock Screen. Before, while a wallpaper played on the Lock Screen only, Apply put every new choice there too and the Desktop never changed. Lock Screen Only next to Apply still replaces only the Lock Screen wallpaper.
    - Switching from Lock Screen only to Desktop + Lock Screen no longer replaces your Desktop wallpaper with the stock macOS picture. macOS can swap in that placeholder while AuraFlow restarts its wallpaper service; AuraFlow now puts back the exact wallpaper you had (appearance and options included) before it continues, and after a failed Start, Lock Screen Only or Remove. Before, Start then failed with "no complete backup of your previous wallpaper" and left the stock picture on the Desktop.
    - The main window now says what is playing and where, offers one main button (Set Wallpaper, Apply, Pause or Resume) and a button to move the wallpaper between the Desktop and the Lock Screen only. Choosing another wallpaper while one plays replaces it with Apply, without Remove first. Performance and Remove (now with a confirmation) are under “⋯”.
    - Apply also replaces a playing wallpaper with one of another kind (a video, a terminal animation or a Wallpaper Engine project) or with another terminal program or project: AuraFlow removes the playing one and starts the new one in one step.
    - The Desktop and the Lock Screen can play different wallpapers. Lock Screen Only with another wallpaper in the preview puts it on the Lock Screen while the Desktop keeps playing its own; the status line shows both, Pause pauses both, and Desktop + Lock Screen puts one wallpaper back on both. Locking the Mac then needs no wallpaper switch, so the Lock Screen appears at once.
    - The two places also mix kinds: a terminal animation or a Wallpaper Engine project can keep the Desktop while a video or a terminal animation plays on the Lock Screen, and a video can keep the Desktop beside a terminal animation on the Lock Screen. Only one runtime presents on the Lock Screen at a time; Pause covers both places, Remove removes both, and Launch at Login stays with the Desktop wallpaper. Wallpaper Engine projects still cannot play on the Lock Screen themselves.
    - The Lock Screen bridge no longer asks macOS to present the wallpaper again every two seconds while the Mac is unlocked, which kept the system wallpaper service busy and slowed the next lock.
    - In Lock Screen-only mode, the wallpaper that plays on the Lock Screen is no longer reported as "another wallpaper" with an Apply button.
    - While another wallpaper is in the preview, the playing one stays in reach: pause or resume it next to Apply, or press Keep Current to put it back in the preview without applying anything. The menu bar menu offers the same.
    - The menu bar menu follows the main window: what is playing and where, Set Wallpaper, Apply, Pause or Resume, the Lock Screen Only or Desktop + Lock Screen choice, the wallpaper sources, Settings, Performance, and Remove Wallpaper…, which asks first.
    - Settings are split into General, Playback, Effects and Videos & Storage tabs, and clearing downloads asks first.
    - Terminal Wallpaper settings are split into Programs, Appearance, Behavior and Status tabs in the same style as Settings. Apply Changes appears only when there is something to apply, with Discard next to it.
    - Start no longer fails on a Mac without a free downloaded Aerial wallpaper. The Desktop wallpaper plays, the AuraFlow screen saver carries the Lock Screen, and a notice explains how to enable the native Lock Screen; the next Start retries it.
    - A Lock Screen that is slow or fails to prepare no longer stops the Desktop wallpaper. Start reports the concrete cause (macOS rejected the update, the helper did not respond, or a timeout) with a next step, and reacts to a reported failure at once instead of waiting.

- Refresh the existing 1.3.6 downloads on 2026-12-12 as **1.3.6 hotfix**, retaining version 1.3.6 and build 17:
  - Wallpaper effects: Frost, Embers and Moss borders that melt under the cursor; interactive bottom water with refraction, soft rolling waves and splashes; a garland and bubbles that work together with water; one-click effect tiles. Effects start together with the wallpaper and keep their frames across video loops.
  - No grey desktop while a wallpaper starts, or on removal before macOS has drawn its own wallpaper.
  - Parallax no longer jumps when switching Spaces.
  - Smoother scrolling: panels and sliders are no longer re-blurred every frame, animated effects and the menu bar item no longer stall scrolling, and Frost controls stay responsive.
  - Catalog previews keep playing while a wallpaper downloads; downloads use one resumable stream.
  - Lock Screen: WallpaperAgent and the Aerial runtime are found anywhere in the process list.
  - Window: double-clicking anywhere in the strip above the playback panels zooms the window; panels and preview effects move with the window while it zooms.
  - Settings are grouped into clear Liquid Glass sections with explanations and right-aligned controls.

- Refresh the existing 1.3.6 downloads on 2026-11-28 as **1.3.6-UI fix**, retaining version 1.3.6 and build 17.
- Keep macOS window buttons at their native size and position; make the Speed and Volume panels smaller so they remain clear of the window controls when resizing.
- Improve virtualization in catalogs, downloaded wallpapers, and Wallpaper Engine lists. Preserve scroll positions during pagination and status updates, keep visible card realization bounded, cancel stale preview loads, prioritize visible posters, and bound decoded image caching and lookahead work.
- Refresh the existing 1.3.6 download archives on 2026-11-20 (build 17) with video wallpaper recovery after lost sleep/wake notifications, detached layers, hidden Desktop windows, or missed display changes. Preserve decoded frames through lid/display transitions and fullscreen or manual pauses, request the current frame after wake, and verify video-surface readiness as well as playback progress.
- Fix the startup crash reported in [#17](https://github.com/mkanami/AuraFlow/issues/17) on Intel Macs running macOS Sequoia. Resolve catalog resources from `Contents/Resources`, without depending on paths from the build machine.
- Verify relocated ZIP and DMG app startup on Intel, Apple Silicon, and Rosetta 2; report missing or damaged resources with reinstall instructions.

## 1.3.5 — 2026-11-18

- Add configurable cursor-reactive parallax, soft glow, reflections, lens flare, bloom, blur, and particles across wallpaper previews and installed surfaces.
- Add independent Falling Rain and Rain on Glass effects: three rain depth layers, gusts, selectable colors, wallpaper lighting, refraction, irregular beads, sliding drop deformation, coalescence, and connected water trails.
- Add wallpaper audio detection, volume and mute controls, Audio badges, and a Music catalog with 305 reviewed anime and nature wallpapers. Support both original audio and separate instrumental soundtracks. Exclude identified text, watermark, warning-poster, off-topic, and low-quality entries; reviews sample clips rather than certifying every frame.
- Play main-preview music only while AuraFlow is active and the preview is visible. Keep Desktop and preview audio ownership separate, pause Desktop music behind application windows, and retain playback position through pauses.
- Expand catalog sources with learned api-anything operations; repair Music pagination and retries, prioritize foreground downloads, cache catalog presentation data, and deduplicate/downsample posters.
- Reduce preview and glass rendering work during app updates, and keep catalog footer spacing stable when loading begins on older macOS. Keep preview video, effects, and music moving during scrolling; retain the temporary frame hold while dragging or resizing the window.
- Improve glass control and audio badge styling, settings text and slider legibility, and the catalog icon.
- Support terminal wallpapers in Lock Screen-only mode. Use the live effects renderer for effects-enabled media instead of waiting for an effects movie, and improve provider recovery across repeated secure sessions while preserving native Desktop descriptors and appearance settings.
- Report storage, permissions, missing-file, and network failures with a concrete cause and useful next step. Fix native wallpaper backup promotion and restoration.
- Pass Swift 6 strict concurrency checks for the effects renderer and catalog caches, and keep effect resource teardown on the main actor.
- Include the separate Linux source port and its own setup and CI; macOS release archives remain universal Apple Silicon + Intel builds.

The macOS archives use ad-hoc signatures and are not Apple-notarized. Optional video preprocessing uses locally installed FFmpeg; normal playback does not require it.

## 1.3.4

- Keep wallpapers auto-paused while a visible fullscreen or maximized window covers the desktop behind the focused app. Check all visible regular applications instead of only the frontmost one, and release the pause when the covering window is hidden, minimized, moved off the current desktop or resized.
- Auto-pause video and Terminal wallpapers behind maximized foreground windows as well as native fullscreen apps. Share one detector using each display's working area, including Dock/menu-bar insets, resize borders, and mixed display arrangements; resume the existing Terminal process for the Lock Screen and when the covering window shrinks.
- Receive Terminal lock-shield signals through Darwin notifications and briefly confirm early signals against WindowServer before the fallback poll. Reuse the warm live display across the secure edge, cancel pending confirmation on unlock/Stop, and avoid a duplicate synchronous saver-status query before showing the prepared source. Manual and automatic locks share this path.
- Keep the current Terminal secure presentation when WallpaperAgent flushes a saved native route during lock. Repair the store without recreating the live display layer each second; retain pending acquisition and retry failed or wake-triggered replacements for both manual and automatic locks.
- Retain the live Terminal provider for the entire confirmed Lock Screen session. A system saver-start notification must not restore the user's Desktop provider underneath loginwindow before unlock; manual and automatic locks share this rule. Add bounded saver lifecycle diagnostics for verifying actual raster/Metal presentation.
- Keep Terminal Lock Screen playback alive after atomic helper updates and long sessions by validating the owning PID and process start identity in both the saver and background recovery. Restore already-locked login sessions through the same manual/automatic reconciler, and finish deferred helper updates after unlock without duplicate provider rearming or losing late-frame retries.
- Route the shared Auto-Pause on Fullscreen switch to the applied Terminal wallpaper as well as video. Apply the policy without rebuilding Terminal surfaces or restarting its command; preserve manual Stop, login settings and Lock Screen frames.
- Make repeated Lock Screen OFF/ON reuse the current live Terminal surface immediately, without PNG recapture or Remove/Start. Clear the former locked-capture state on OFF, reject stale surface owners, and use a command understood by helpers that are already running during an app update.
- Keep Launch at Login completely separate from current Lock Screen playback: registration sends no renderer command, and only the Lock Screen toggle requests a fresh saver publication. Cover both login states across manual and automatic locks.
- Share one presentation reconciler between manual locks and the OS idle screen saver, including password grace, missing notifications, and wake. Publish Terminal frames as soon as the OS saver is active, and never repeatedly start an already-running saver during route repair.
- Remove stock native-provider thumbnails and the generic DefaultDesktop image from saver fallbacks. Preserve the user's appearance choice and leave the native background visible when no recorded user image is available.
- Present Terminal's live saver through the Desktop route requested by loginwindow only during a confirmed lock. Host every native display layer and restore complete user wallpaper descriptors after unlock, Stop, or an interrupted session, without restarting Dock or WallpaperAgent.
- Restore only recorded user wallpaper and Screen Saver choices, preserving native automatic appearance settings. Never guess a system image or saver when a backup is unavailable; start Terminal's Lock Screen saver only after its confirmed Locked presentation is ready.
- Recognize a running Terminal helper after its executable is atomically replaced, so opening an updated app loads the installed fixes instead of retaining the old process.
- Restore the last applied video or Terminal wallpaper at login using one application preference and one future login job. Keep Terminal's signed helper outside the original app path, ignore pre-reboot commands, and display video only after its first decoded frame without installing a cached still as system wallpaper.
- Recover interrupted isolated Lock Screen installations from their intended mode and saved user routes, preventing failed health checks from repeatedly restarting the native wallpaper provider.
- Handle confirmed Lock Screen shields immediately, including routes that need no promotion, and select Aura before binding its first secure frame instead of waiting for the two-second health poll.
- Keep Dock running during wallpaper recovery, prevent isolated runtime stores from changing the user's Desktop, and require a dedicated session for the full interactive test suite.
- Make Launch at Login affect only future logins: retain current playback when toggled, keep manual Start available while disabled, and prevent same-session recovery/GUI reopening from applying the new future preference immediately.
- Wait for the native Locked presentation to commit before starting its screen saver; cover all four session regressions with decoded-video tests and an isolated regression-proof runner.
- Prevent stale shield notifications and delayed native presentation recovery from starting the screen saver on an unlocked Mac and repeatedly locking the session.
- Preserve the Desktop player while the Mac is locked and send native presentation requests only after the lock is confirmed.
- Preserve the Launch at Login checkbox while its helper starts, wake waiting login jobs immediately, and clear transient startup warnings after recovery. Reuse the prepared first frame and skip commands saved by a previous helper session.
- Protect newly started login and recovery helpers during startup cleanup and application updates.
- Restore the user's native wallpaper routes after login or a playback-helper failure, independently of launch-at-login; keep saved media and resume delayed video, terminal, and web helpers without replacing newer user choices.
- Validate terminal helper process identity after reboot so a reused PID cannot falsely mark wallpaper playback as running.
- Show the user's wallpaper when a saved Lock Screen saver has no running Aura source after reboot, and resolve media settings and pause markers from the user's actual home directory.
- Repair system fallback Lock Screen routes after lid/display changes without restarting WallpaperAgent, and preserve terminal publications while the display list is empty.
- Replace outdated terminal helpers when the new app is opened, while deferring replacement during a locked or paused session.

- Preserve video, terminal, and web Lock Screen surfaces through lid sleep and wake; serialize system presentation changes and retain fallback frames until replacements are ready.

- Recover terminal wallpaper surfaces after sleep, display wake, session changes, and Spaces transitions without restarting the command or clearing manual pause.
- Retry transient Lock Screen preparation failures and reconcile missed lock/unlock notifications.

## 1.3.3

- Fixed terminal wallpapers stalling on the desktop by correctly retiring Metal drawables between frames.
- Improved scrolling in the catalog, terminal settings, and downloaded wallpapers without changing the glass appearance.
- Prefetched catalog posters and upcoming pages for faster scrolling immediately after opening the catalog.
- Restored the download-count badge with a scheduled GitHub-hosted update.

## 1.3.2

- Terminal wallpapers with live previews, local and Homebrew CLI search, guided installation, and custom commands.
- Pause and resume for terminal wallpapers, with shared playback, scaling, monitoring, and launch-at-login controls.
- Consistent Fit, Fill, and Stretch presentation across previews, the desktop, and the Lock Screen.
- Local Wallpaper Engine video and offline web project imports, including Steam library discovery.
- Functional video frame blending and clearer video optimization settings.
- Download progress and cancellation, improved catalog navigation, and adaptive glass cards.
- More reliable Lock Screen switching, wallpaper removal, restoration, and source changes.
- Reduced hidden-preview work, bounded font caches, reusable rendering resources, and cached file metadata.
- Fixed a shutdown crash when the wallpaper-store monitor stopped inside its own callback.

Source releases follow successful CI. Current distribution archives use ad-hoc signatures and are uploaded manually; they are not Apple-notarized. The optional Developer ID workflow retains signing, notarization and artifact smoke checks for future automated distribution.
