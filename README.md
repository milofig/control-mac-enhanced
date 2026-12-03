# Control Ultimate Edition: Mac Enhanced

Mac Enhanced is a graphics, frame pacing, and cheats-enabling mod for the native Steam and Mac App Store versions of Control Ultimate Edition. MetalFX V4 upscaling on supported Macs steadies grainy ray-traced reflections, and four smoothing settings let you choose how much reflected detail to keep. MetalFX frame generation makes camera movement smoother while keeping subtitles and the reticle separate from generated frames. On a variable-refresh display, including MacBook Pro’s built-in ProMotion screen, you can set a VSync cap anywhere from 30 FPS up to the active display’s maximum refresh rate in single-frame steps. That makes 40 FPS an option when 60 is out of reach.

## Frame pacing preview

At 40 FPS each new game frame has 25 ms on screen. On compatible adaptive displays this build schedules the game image and a repeat in order when there is enough refresh headroom. It also releases display surfaces between generated and rendered frames, and coordinates the App Store frame-rate setting with the VSync slider. Pause and focus changes return timing control to the game. Film Grain now has a strength slider and Fine, Medium and Coarse sizes. Depth of Field has its own checkbox and defaults to on.

The 165 Hz ultrawide combat test used nine grouped enemies, RT reflections, 1536×648 rendering and 3840×1620 output. With frame generation off, 77% of intervals were within 1 ms of 25 ms, up from 11%. The slowest 1% still reached about 27 ms. The two measurements per mode were six seconds each.

## Install

Open **Install.command** in the release DMG. Choose **Check for updates** to download a newer installer to Downloads and verify its SHA-256 checksum. No Xcode, Command Line Tools, or separate Python installation required. The installer requires Apple silicon and macOS 27.2 or later. Supported game builds are Steam 1.34 and Mac App Store 1.371 (build 28).

1. Quit Control and open the downloaded DMG.
2. Double-click **Install.command**, select your store, then choose **Enable or update mod** (Steam) or **Enable mod** (Mac App Store).
3. On Steam, click **Play**. For the Mac App Store version, open **Control Mac Enhanced Edition** in Applications.

Graphics settings are under **Options → Display**. The **Cheats** tab includes early powers, six Service Weapon forms, and separate levitation height and duration sliders up to 300%.

<details>
<summary>What each Quality Preset changes</summary>

Selecting a preset in **Options → Display** also applies these Mac Enhanced settings. Individual settings can still be adjusted afterward.

| Preset | Render scale | Reflections | Depth of field | Film grain |
|---|---:|---|---|---|
| Ultra Low | 33⅓% | Off | Off | Off |
| Low | 40% | Off | Off | Off |
| Medium | 50% | Medium | On | Off |
| High | 66⅔% | High | On | Fine, 20% |
| Ultra | 75% | High | On | Fine, 20% |
| RT | 66⅔% | Ray traced, 1 sample | On | Fine, 20% |
| RT Ultra | 75% | Ray traced, 2 samples | On | Fine, 20% |

Render scale applies to each dimension of the selected display resolution. Every preset turns on MetalFX upscaling and VSync, turns off MSAA and motion blur, and selects No Smoothing for RT reflections. Frame generation, FPS cap, HDR, and output resolution follow the player’s settings. Medium, High, and Ultra enable Enhanced Global Reflections on the supported Steam renderer. The Mac App Store build uses its native global reflections.

</details>


## Known issues

Screen-space reflections (SSR) currently render incorrectly when ray-traced reflections are turned off.

<details>
<summary>Full feature comparison with the stock Mac release</summary>

| Feature | Stock Mac release | Mac Enhanced |
| --- | --- | --- |
| Reflection noise | Screen-space reflections can look grainy, and switching to ray-traced reflections can still leave visible noise. | The existing MetalFX upscaling checkbox selects V4 where available and defaults to zero stock RT reflection smoothing passes. Temporal reconstruction acts on the whole image. |
| RT reflection quality | The tested Mac build applies four smoothing passes to ray-traced reflections. The stock menu offers an on/off checkbox. | Choose **No Smoothing / 1× / 2× / 4×** beneath the RT reflections checkbox. All four options keep the same ray count. The game remembers separate choices with MetalFX on and off. |
| Frame generation | Each gameplay frame on screen comes from the renderer. | **MetalFX Frame Generation** inserts an intermediate frame between rendered frames on supported GPUs. Camera movement can look smoother at the same underlying game frame rate. The mod handles the HUD separately so text and the reticle can stay sharp. |
| VSync target | The game can fall back to fixed refresh-rate steps. | Pick any whole number from **30 FPS up to the active display’s maximum refresh rate** with VSync on. A 165 Hz display offers caps up to 165 FPS. Select **Remember refresh rate when reconnecting to this display** to restore its cap separately. 40 FPS is useful when 60 is out of reach. In Low Power Mode the arbitrary cap worked in windowed gameplay on both editions. Native fullscreen stayed at 30 FPS on the tested 14-inch MacBook Pro. |
| In-game HUD | The stock Display menu has no counter that includes MetalFX-generated frames. | **Enable In-Game HUD** shows displayed FPS, average presentation interval, output resolution, and frame generation status. Active means the display received both generated and rendered frames in order. |
| Output resolution | You select from the game’s resolution list. | Aspect ratios and output pixel dimensions are calculated from the display containing the game window. Each ratio offers the largest size that fits. Revealing the macOS menu bar does not subtract pixels from that calculation. Options include 4:3, 16:10, 16:9, 21:9, 32:9 and the display’s native ratio. In fullscreen, Native follows the game window to its new display. A specific output size stays selected when it fits. If the screen is smaller, the game fits that size to the panel and restores it on a larger screen. Scaled Retina desktop modes can use a backing surface larger than the panel. The game uses the selected output for its own frames. The Render Resolution slider runs from 25% to 100% of the selected output in quarter-percentage-point steps. Small detents mark 25%, one-third, 50%, two-thirds, 75%, and 100%. At 5120×2160, 50% is 2560×1080. |
| MacBook fullscreen | The usual fullscreen area ends below the camera. | **Native (Full Height)** also uses the pixels beside the camera. Standard fullscreen remains available. |
| MetalFX status | The game chooses its temporal scaler internally. | A startup message identifies the active MetalFX path and GPU after the first successful upscale. You can see which path actually ran on your Mac. |
| Powers and weapon forms | Jesse earns them through progression. | The optional **Cheats** tab lets you try them early, adjust levitation, or use powers in restricted areas. Borrowed inventory is excluded from the save. |

</details>

<details>
<summary>Requirements, updating, and uninstalling</summary>

The Steam installer needs Control Ultimate Edition 1.34 on an APFS volume. The DMG includes the compiled mod and a private Python runtime for the installer and App Store launcher. The test machine was a 14-inch MacBook Pro with an M5 Pro. The game checks your GPU for MetalFX support.

Double-click **Install.command** in the mounted disk image. Pick Steam or Mac App Store with the arrow keys and press Return. If your copy is elsewhere, choose **Browse for Control**. Highlight any option to see what it does. Esc goes back. The installer shows activity, elapsed time, and the current build or install step while it works.

On Steam, choose **Enable mod**, then use Steam’s **Play** button. On the Mac App Store build (1.371, build 28), choose **Enable mod**. It adds **Control Mac Enhanced Edition** to Applications, or to your personal Applications folder if the system folder is read-only. Open that app in Finder to play. **Play with mod** in the installer works too. **Play original game** opens the signed game normally. **Disable mod** removes the add-on and its Finder launcher. The App Store build uses a temporary resource overlay. Apple's game bundle and checkpoint storage stay in place.

To go back to stock, quit Control, reopen the menu and choose **Steam → Disable mod and restore original**. Do this before a Steam update or file verification.

The release includes mod source, scripts, and compiled mod libraries. All game assets come from your own installation.

On Steam, **Enable or update mod** checks the installed mod against the incoming files, including updates within the same version. Older installations without a recorded mod fingerprint are updated once. On the App Store build, **Enable mod** reinstalls the add-on. The HUD uses your previous FPS-counter preference.

</details>

<details>
<summary>App Store compatibility and known limitations</summary>

The feature table describes the Steam edition. The M5 MetalFX scaler and frame generation both ran during App Store gameplay tests. The HUD shows when generated frames reach the screen. Frame generation pauses while the game is paused and resumes in gameplay. The App Store preview also includes borrowed powers and weapon forms. On the 14-inch Mac, native autosave worked with borrowed powers and weapon forms active. Removing Spin while it was equipped returned Jesse to Grip. The levitation sliders apply during gameplay. To use powers and weapons in restricted gameplay areas, turn on **Enable powers and weapons in restricted areas** in the Cheats tab. Forced holstering still applies. Cross-Mac checkpoint loading is pending. Weapon borrowing was unavailable in the offline App Store trial.

</details>

<details>
<summary>Cheats and save behavior</summary>

For a first playthrough, consider leaving cheats off. If you want to mess around with Jesse’s powers or try a weapon early, load your save and turn on **Options → Cheats → Enable Cheats Use**. You can also change how high Jesse levitates, how long she stays up, and whether she can use her powers in restricted areas.

Your choices stick between sessions. Turn cheats off and the borrowed stuff goes away. Turn them back on and it remembers what you picked. On Steam, powers and weapon forms can be selected before loading a checkpoint. Once gameplay starts, the mod grants only items that are still locked. Once you earn something in the story, its cheat grays out. The game keeps borrowed gear out of your save and saves story progress normally. Back up your save before trying progression-related cheats.

</details>

<details>
<summary>MacBook fullscreen and the camera area</summary>

Start with **Native** for the usual fullscreen area below the camera. **Native (Full Height)** also uses the pixels beside the camera and needs a restart. Move the pointer to the top edge to reveal the menu bar.

</details>

<details>
<summary>Steam installation changes, signing, and rollback</summary>

From the extracted folder, run `shasum -a 256 -c SHA256SUMS` to check the files and `/usr/bin/python3 recipe.py preview` to see what the installer will touch. Keep the hidden rollback folder beside Game.app so Disable can put the original files back.

If you use another Steam library, pass the path explicitly, for example `/usr/bin/python3 recipe.py install --app "/Volumes/Games/steamapps/common/Control/Game.app"`. Use the same path with `restore`.

The installer changes four files and adds two. Paths are relative to Game.app.

| File | Change |
| --- | --- |
| Contents/MacOS/Game | Adds the mod load command and version-checked inventory and levitation hooks, then signs locally |
| Contents/MacOS/ControlMetalFX.dylib | Adds the native graphics library |
| Contents/Resources/data_packfiles/ep100-000-generic-000.rmdp | Appends the revised graphics and Cheats menus to the archive |
| Contents/Resources/data_packfiles/ep100-000-generic-000.bin | Redirects the original menu entry to the appended bytes |
| Contents/Resources/ControlMetalFXMenu.plist | Stores the local port and random settings token |
| Contents/_CodeSignature/CodeResources | Replaces the bundle's resource seal for the modified installation |

The build uses the installed game on an APFS volume. During signing it creates a temporary directory tree with hard links to unchanged files and independent APFS clones of the files that will change. The rollback directory retains the original executable, menu index, menu archive and resource seal. The large archive shares disk blocks with its original. The logical lengths shown by file browsers can greatly exceed the additional allocated storage.

The dylib runs inside the game process with its permissions. Renderer hooks can cause crashes or visual glitches. The graphics menu sends requests to a listener bound to 127.0.0.1 with a random per-installation token. The installer uses local files and the system codesign tool. The normal game continues to use Steam services and the player's regular saves. Restoring the bundle does not rewind saves or graphics preferences.

The installed bundle carries an ad hoc signature and enables the hardened runtime with the original game's listed entitlements. Restoring reinstates Remedy's original signed bytes. SHA-256 checks protect the rollback from overwriting unexpected changes to its target files. If Steam updates the installation first, the restore operation can stop and retain the backup for inspection.

</details>

<details>
<summary>Build from source and test rollback</summary>

For a source build, install Xcode Command Line Tools with the macOS 27.2 SDK. The build links to the installed Steam game’s ui.dylib, d3d.dylib and libsteam_api.dylib. For a nondefault Steam library, set CONTROL_GAME_LIBS to Game.app/Contents/MacOS within that installation.

With the macOS SDK and clang installed, run `(cd source && bash build.sh)` for a standalone compile check. Review recipe.py, the native sources, and graphics_menu.js before running them. A local source build can have a different Mach-O UUID or signature from a distributed build.

Run `/usr/bin/python3 verify_roundtrip.py` against a clean supported Steam installation. It installs into a temporary test bundle on the same volume, verifies the native library reference and hardened runtime flag, restores the files, checks the original code signature, compares SHA-256 hashes, and deletes the temporary test directory. This tests the installer and uninstaller. Gameplay compatibility requires a separate test on each supported macOS and GPU.

</details>
