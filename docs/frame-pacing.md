# Frame pacing test notes

These notes cover the presentation code and the Steam and Mac App Store tests. Some tests used experimental builds. The release notes describe what shipped.

## What the shipped renderer does

Both Mac editions have a timed branch in `d3d::DeviceUtil::present` that passes Metal a **minimum time for the previous image to stay visible**. The Steam branch computes that time as the reciprocal of the stored frame rate. The App Store branch multiplies the stored rate by an integer argument to `present` and clamps the denominator to at least one. Both also have a branch that requests presentation as soon as possible. In the App Store renderer, the direct call from `rend::RendererX86::present()` at 0x1ed5f8 passes a literal 1. For that call, the timed branch therefore requests 1/storedRate seconds. Which branch executes in a given stock scene still requires runtime observation. Apple documents minimum-duration presentation as a supported way to pace frames. [Apple’s API reference](https://developer.apple.com/documentation/metal/mtlcommandbuffer/present%28_%3Aafterminimumduration%3A%29)

| Native binary inspected | Timed call / immediate call, image-relative addresses | SHA-256 of d3d.dylib |
| --- | --- | --- |
| Steam 1.34 (3) | 0x344dc / 0x344ec | 2685756dc6d38d3188192bd0374123b572a826fd310e684e981f3a98b791890b |
| Mac App Store 1.371 (28) | 0x326d0 / 0x326e0 | a74d615f435b813c258503510f15a3578bbfcb9b6ca7cdf79cc9ad14b1de4e3d |

Both libraries passed strict code-signature verification. The Steam hash matches the recipe’s pinned input. These call sites establish the native timing request. The measurements below come from an isolated mod trial and a separate Metal program. A stock-versus-mod performance claim needs matched, unmodified gameplay measurements.

## Where the irregularity appeared

On the M5 Pro 14-inch with an Alienware AW3926QW in 165 Hz adaptive mode, macOS reported a 48–165 Hz refresh range. The game trial used 2560 × 1080 render and 3840 × 1620 output. Intervals below are the 5th–95th percentiles of the gaps between distinct images, using Metal drawable presentation callbacks. Callback timestamps measure system-reported presentation. They cannot isolate monitor firmware or measure pixel response.

| Test | Distinct image rate | Interval range |
| --- | ---: | ---: |
| Standalone Metal clear, one presentation per image | 40 FPS | 22.33–30.86 ms |
| Same clear and image sequence, two presentations per image | 40 FPS | 24.31–25.64 ms |
| App Store gameplay with frame generation, earlier handoff only | 49 FPS | 13.03–27.57 ms |
| Same gameplay with measured repeat presentation | 49 FPS | 19.48–21.41 ms |

The standalone result reproduced on a second single-presentation run. It shows that this display configuration can produce uneven spacing even with a trivial rendering workload. The exact division of responsibility between Metal, the compositor and the monitor remains unresolved.

The earlier **mod** presenter handed 227 of 260 sampled slots to Metal after their planned time at 49 FPS. GPU copies finished a median 17.62 ms before the deadline. An earlier handoff eliminated late submissions in a second sample of 261 slots, yet the visible intervals remained uneven. Attributing the uneven spacing solely to late GPU work or late submission would misstate that result.

## What the mod changes

The presenter can give the display another copy of a completed image between successive distinct images. At 49 FPS with frame generation, the four-second sample delivered all 196 distinct images, including 98 generated images, with 195 intermediate repeats between the measured endpoints. Motion still updated at 49 FPS. This costs an additional presentation and GPU copy for each repeat.

When doubling puts a cap at or below the adaptive floor inside the supported range, the trial uses repeats. Above the floor, it compares measured timing before and during a short repeat trial and retains repeats when the measured spacing improves. Rates above half the display maximum are ineligible for doubling. Longer runs, other displays, and stock gameplay comparisons determine how broadly these observations apply.

### App Store 31 FPS outlier

During the variable-cap sweep with frame generation enabled, one distinct-image gap reached 52.08 ms at 31 FPS. The successive targets were 32.26 ms apart. The second image finished its GPU copy 22.53 ms before target and was submitted 8.98 ms before target. Its reported presentation was 19.83 ms late. The intermediate repeat was reported at 15.51 ms after the first target. The subsequent distinct image returned to the planned timeline (64.33 ms versus 64.52 ms). This event establishes a delay between submission and reported presentation. These timestamps alone cannot distinguish a compositor delay from display scheduling behavior.

### App Store cap sweep

In the stationary opening lobby, every integer cap from 30 through 165 was exercised once per frame-generation mode at 2560 × 1080 into 3840 × 1620. The 1.4-second measurement windows contained 10,789 distinct presentations with frame generation off and 15,271 with it on, including 7,632 generated frames. None of the captured distinct-frame callbacks reported a zero presentation time. These short windows characterize steady cadence and can miss intermittent hitches.

With a 1.5% tolerance on delivered FPS, the App Store build tracked 30–60 FPS without frame generation and 30–97 FPS with it in this scene. Higher slider values remained selectable. At the 120 setting with frame generation, target gaps averaged 12.18 ms going into the generated image and 8.69 ms going into the rendered image. At 80, both averaged 12.50 ms. Those are presenter **targets** calculated before system presentation. The alternating targets in the former case are attributable to the mod. The source of the approximately 60 FPS ceiling without frame generation requires a separate comparison.

### Spacing between generated and rendered gameplay frames

On the App Store trial, the pair scheduler estimated lateness at the instant a frame was ready, then added a display handoff lead when scheduling presentation. Counting that lead in the estimate as well removed a systematic difference between alternate frame intervals. In the same stationary scene on an adaptive 165 Hz display, the 120 FPS setting delivered about 96 distinct FPS both ways. The two requested gaps averaged 12.15 and 8.68 ms before the change, then 10.48 and 10.36 ms after. The mean of the two runs’ 99th-percentile presentation intervals fell from 13.99 to 11.69 ms. At the 165 setting, it fell from 14.05 to 11.88 ms. Each setting used four seven-second windows with the correction off, on, on and off. This isolates a mod scheduling issue under a missed frame budget. It does not establish a stock engine defect or an increase in rendering throughput.

When the presenter repeats a generated frame, it now keeps the private generated snapshot for both presentations. This removes an intermediate texture and full-size GPU copy. A Metal texture comparison of both presentations was byte-identical with grain off and at all three grain sizes. One 18-second capture per version at 40 FPS delivered 721 distinct frames each. GPU time needs repeated independent measurement before assigning a speedup to the removed copy.

### Steam encounter under load

In an isolated encounter, Jesse repeatedly fired while the same two active spawners reported table counts of four and three. Frame generation was off, the cap was 80 FPS and output was 3840 × 1620. Each firing window lasted five seconds.

| Render resolution | Distinct FPS | p95 | p99 | Worst | Mean process CPU in cores |
| --- | ---: | ---: | ---: | ---: | ---: |
| 2560 × 1080 | 44.57 | 28.29 ms | 28.29 ms | 29.59 ms | 1.34 |
| 1920 × 810 | 59.49 | 17.62 ms | 18.09 ms | 18.32 ms | 1.64 |

Reducing the pixel count improved both throughput and tail latency here. At the higher resolution, Metal reported 26.11 ms on the GPU per physical presentation during firing and zero shader compilations in the sampled windows. Process CPU is averaged across all threads. It cannot rule out a serialized CPU task during an individual frame. These captures cover active enemies and firing; the time between the spawn command and the first visible enemy requires separate instrumentation.

### Unmodified App Store lobby comparison

The signed App Store executable ran without the mod library in its loaded images. Each run loaded the opening lobby from an isolated copy of the same profile. VSync stayed on at 2560 × 1080 into 3840 × 1620. The movement prompt confirmed gameplay before Metal's frame-on-glass measurement started.

| Stock renderer setting | Observed present mode | Frames | FPS | Mean interval | Interval SD | Worst interval |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 60 | Direct | 539 | 59.88 | 16.70 ms | 1.98 ms | 32.96 ms |
| 120 | Composited | 649 | 72.08 | 13.87 ms | 0.46 ms | 18.19 ms |

Metal reported zero shader compilations and zero skipped frames in both windows. The runs establish that the stock game can exceed 60 FPS in this lobby. The change in presentation mode prevents attributing the interval variance solely to the selected rate. Each row represents one capture.

In the same App Store lobby with the engine setting at 120, Enhanced produced 73.26 FPS at a 117 FPS slider cap without frame generation. Metal recorded 659 intervals, a 13.65 ms mean, 0.40 ms standard deviation and an 18.19 ms maximum in composited mode. In a separate run launched with the engine setting at 60, the slider alone reached 60.00 FPS at 117. A diagnostic call to the engine's frame-rate setter changed its getter from 60 to 120 immediately. Eight seconds later the getter returned 60 again during gameplay. A one-time write is insufficient. That trial stopped at the failed readback check.

### Steam pacing when the GPU misses budget

In the Steam encounter scene at a 40 cap, four-second windows delivered 160 distinct images in both modes. With frame generation off, the median interval was 25.00 ms and the 99th percentile 25.35 ms. With it on, the 80 generated and 80 rendered images had a 25.01 ms median and 25.84 ms 99th percentile. The intermediate repeated presentations were excluded.

At an 80 cap with generation off, this scene delivered 48.66 FPS and a 26.90 ms 99th-percentile interval. The present command buffer's GPU completion time came after the requested presentation target for all 312 matched submissions in the associated trace segment, by a median of about 47 ms. This measures a missed deadline, including queued work. It does not measure time spent executing a single shader or GPU pass.

The Steam run exercised every whole-number cap from 30 through 165 with frame generation off in the Executive scene. The 136 accepted 1.4-second windows contained 9,169 distinct presentations, all with nonzero presentation times. An interrupted window at 63 was discarded and repeated. Delivered FPS tracked 30–49 within 1.5%. For higher caps the scene delivered 48.46–49.74 FPS. At 47 the average matched the cap but the p99 interval reached 26.90 ms against a 21.28 ms budget.

Matching submission, GPU and presentation timestamps by command buffer reveals where latency accumulated. At a 40 cap the median interval from the present interception to that command buffer starting on the GPU was 2.90 ms. At 55 it was 39.29 ms. Median GPU execution for the same buffer was 13.97 and 16.87 ms respectively. Median time from GPU completion to display was 6.36 and 2.40 ms. The long delay preceded execution of the measured command buffer. This includes earlier rendering queued on the GPU and does not measure idle GPU time.

With frame generation on, all 136 Steam cap settings produced ordered gameplay samples. The accepted windows contained 12,749 distinct presentations, including 6,378 generated frames. No sampled distinct drawable reported zero presentation time. Average FPS was within 1.5% of the cap at 30–75. This does not imply uniform motion at every cap. At 58, both requested gaps averaged 17.24 ms. The measured gap into the generated image averaged 16.18 ms, and the gap into the rendered image averaged 18.30 ms, despite near-identical submission lead times (5.91 and 5.89 ms). That asymmetry arose after the presenter assigned the target times.

At a 40 cap, explicit pause and focus-loss tests stopped the mod's timed gameplay presentations, repeats and generated pairs in both modes. Returning focus and resuming gameplay restored those presentations. These checks were made on the Steam build and the 165 Hz adaptive display.

### Alternating generated and rendered frames

A Steam experiment in the Executive scene compared equal requested half-intervals with a small feedback adjustment to the rendered frame's deadline. Each cap used four six-second windows in off/on/on/off order. At 58 FPS, the first baseline averaged 16.36 ms into generated frames and 18.11 ms into rendered frames. The two corrected windows averaged 17.26/17.22 and 17.24/17.24 ms. The p99 fell from 20.48–20.80 to 18.60–19.11 ms. One corrected window included a 31.62 ms outlier. At 49 FPS, corrected p99 was 21.28–21.40 ms against 21.89–22.01 ms without correction. At 40 FPS, the correction had no consistent tail benefit. The candidate limits this adjustment to adaptive displays within their refresh range, with headroom below the maximum refresh rate, while the renderer can sustain the cap. Each pair retains its original combined time budget.

At an 80 cap without frame generation in the same Steam scene, limiting outstanding acquisitions to two reduced median submission-to-presentation time from about 59 to 38 ms. The 99th percentile of the intervals between distinct pictures stayed at 26.90 ms. Waiting for GPU completion to set a new presentation deadline also left p99 at 26.90 ms. These are diagnostic trials. Neither change is included in the candidate.

### Steam combat route at the selected output resolution

The isolated Executive encounter ran at 2560 × 1080 into 3840 × 1620. Each run sampled eight seconds before spawning, four seconds starting with the spawn commands, ten seconds with enemies active, and five seconds of firing. The engine reported two active encounter tables with four and three entries. Jesse remained at full health. Distinct Metal presentation times exclude repeated copies. Each cell represents one window.

| Cap | FG | Stage | FPS | p95 ms | p99 ms | Worst ms | CPU cores |
| ---: | --- | --- | ---: | ---: | ---: | ---: | ---: |
| 40 | off | quiet | 39.97 | 30.32 | 36.38 | 44.54 | 1.20 |
| 40 | off | spawn window | 40.00 | 25.47 | 25.64 | 25.78 | 1.33 |
| 40 | off | enemies | 40.00 | 25.37 | 25.50 | 25.71 | 1.30 |
| 40 | off | firing | 40.00 | 25.37 | 25.52 | 26.34 | 1.34 |
| 40 | on | quiet | 40.00 | 25.66 | 25.83 | 26.00 | 0.92 |
| 40 | on | spawn window | 39.99 | 25.71 | 25.80 | 27.45 | 0.95 |
| 40 | on | enemies | 40.00 | 25.82 | 26.03 | 26.32 | 0.99 |
| 40 | on | firing | 39.99 | 25.70 | 25.83 | 27.06 | 1.02 |
| 80 | off | quiet | 47.24 | 26.90 | 27.12 | 27.12 | 1.23 |
| 80 | off | spawn window | 45.44 | 27.81 | 28.04 | 29.05 | 1.30 |
| 80 | off | enemies | 45.72 | 27.57 | 29.32 | 30.16 | 1.31 |
| 80 | off | firing | 45.60 | 27.57 | 27.81 | 29.32 | 1.32 |
| 80 | on | quiet | 70.29 | 15.26 | 15.82 | 24.69 | 1.10 |
| 80 | on | spawn window | 68.05 | 16.20 | 16.93 | 19.20 | 1.20 |
| 80 | on | enemies | 68.43 | 16.07 | 17.12 | 20.92 | 1.20 |
| 80 | on | firing | 68.51 | 15.75 | 16.48 | 26.90 | 1.24 |

The test-only Steam process exited with SIGSEGV on quit after all four runs. All seven original Steam save hashes matched the pre-test snapshot. The crash cause is unresolved. The combat binary contained the preceding pacing revision and isolated encounter instrumentation.

### 60 FPS with ray-traced reflections and frame generation off

The Steam combat route used a 60 FPS cap, 3840 × 1620 output, and two runs at each render resolution. Both opaque and transparent RT reflections remained enabled. RT indirect diffuse, contact shadows and debris were off. Each run included four seconds starting with the spawn commands, ten seconds of active enemies and five seconds of firing.

| Internal resolution | Spawn FPS | Active-enemy FPS | Firing FPS | Combat p99 range | Worst combat interval |
| --- | --- | --- | --- | --- | --- |
| 1920 × 810 | 57.63–57.70 | 59.74–59.82 | 54.80–59.53 | 17.60–26.90 ms | 26.90 ms |
| 1536 × 648 | 60.00 in both | 59.97–60.02 | 60.00 in both | 16.67–17.80 ms | 29.27 ms |

At the lower resolution a separate Metal frame-on-glass capture counted 1,081 physical presentation intervals at 120.01 Hz. The mod's distinct-image trace recorded approximately 60 rendered images per second and zero generated frames. An intermediate repeat keeps the display refreshing between game frames. A physical-presentation counter alone would double the apparent game FPS in this case. The two combat runs cover these encounter windows only.

### App Store producer rate and the custom cap

The shipped App Store graphics model identified the stock frame-rate enum as property 5, with raw values including 0 (Unlimited), 30, 60 and 120. From the same 60 FPS startup configuration, an isolated UI experiment dispatched the stock menu event to select 120. Both the live model and the game-written settings reported 120. With the custom cap at 117 and frame generation off, Metal measured 73.40 FPS, 13.62 ms mean interval, 0.41 ms standard deviation and an 18.19 ms maximum over 660 intervals in the opening lobby. The prior 60-property run topped out at 60 FPS. The launcher restored the test settings and original profile afterward.

A separate Steam GPU-completion experiment tried copying a second presentation between frames that missed the requested budget. At an 80 cap it delivered no intermediate copies in either eight-second measurement. At a 55 cap it delivered only five across two windows. The p99 of distinct intervals remained 26.90 ms. This experiment does not establish that widely spaced repeats would improve saturated rendering.

### Verification of the generated-frame phase adjustment

The candidate exercised all 136 Steam cap settings from 30 through 165 with generation enabled. There were 12,497 distinct presentation timestamps, including 6,245 generated frames, and no zero timestamps in the accepted windows. For a paired comparison of timing error, both the earlier and updated build had to average within 1.5% of the selected cap and the cap had to be within the display's 48–165 Hz adaptive range. All 26 caps from 48 through 73 met those criteria. For each cap, the metric was the average absolute difference between a distinct presentation interval and its ideal duration. The median of those 26 averages decreased from 0.797 to 0.327 ms. The corresponding median difference between the average interval into a generated frame and the average into a rendered frame fell from 1.276 to 0.101 ms. Both runs alternated the two frame types throughout these windows.

These short windows do not imply a uniform gain. At 52 FPS the candidate's average interval error increased by 0.393 ms, and at 73 by 0.315 ms. The candidate reached roughly 72 FPS when set to 165 in this scene. The Steam candidate also crashed during quit after completing the sweep without the combat instrumentation.

### Quit-path control

After verified Executive Board Room gameplay, a debugger captured the Steam candidate's macOS quit event. The main thread faulted in `r::ChunkFreeStore::acquireChunk` at address 0x58 during `EntityArchetypeAllocator::deallocate`, called by the persistent game-object pool and entity spawner destructors during C++ process exit. The stack led back to `NSApplication terminate:`. A second isolated run used the original Steam binaries and resource seal from the installation rollback manifest. The executable matched its pinned SHA-256, strict code-signature verification passed, and the module list contained no mod library. From the same Executive objective, the same macOS quit event also exited with SIGSEGV (status 139). These results establish that this exit failure can occur without the mod. They do not establish that the stock process faulted on the same instruction or that quitting via the in-game menu takes the same path.

### App Store timing outliers with a scaled desktop

The App Store lobby trial used the 3840 × 1620 game surface on the 6016 × 2538 desktop backing. The observed Metal HUD reported Composited. With generation off and the stock producer set to Unlimited, the sweep accepted 12,685 rendered presentations over 136 cap selections. Each selected cap had a short measurement window of roughly 1.4 seconds.

From 30 through 73 FPS, six rendered intervals exceeded their budget by more than 3 ms. Three occurred at 50 FPS. In those three cases the app requested successive deadlines 20.00 ms apart, the final presentation command buffer finished 14.76–14.91 ms before its deadline, and the actual interval was 26.90 ms. One of those delayed frames was followed by a 13.80 ms interval. The three other outliers occurred at 30 and 43 FPS, also with the final command buffer complete before its deadline. This locates these misses downstream of the measured GPU work and requested deadline. The trace does not distinguish compositor scheduling from display timing.

At 40 FPS with generation off, 57 rendered and 56 repeated drawables alternated. Distinct intervals averaged 25.002 ms, with p99 25.758 ms. Including repeats, physical presentation intervals averaged 12.501 ms, with p99 13.428 ms. With generation on, 28 generated and 28 rendered frames delivered 39.99 distinct FPS, with p99 26.37 ms. Mean intervals into generated and rendered frames were 24.390 and 25.598 ms, respectively.

The completed App Store sweep covered every integer cap from 30 through 165 with frame generation off and on. The off windows contained 12,685 rendered presentations. The on windows contained 15,242 distinct presentations, of which 7,614 were generated. No observed callback had a zero presentation timestamp. Short windows do not bound long-session outliers or establish throughput in combat. At a 40 cap, the pause and focus-loss checks each recorded zero timed, repeated, or generated presentations during the observed inactive window. Presentation resumed in both modes. After exit, the original profile directory identity and file hashes matched the baseline, the renderer configuration matched byte-for-byte, and the native engine rate had been restored to its original value of 60 before restoring the test configuration.

### Coordination between frame generation and adaptive refresh

In an Executive scene at 52 FPS, consecutive generated-frame deadlines remained 38.4615–38.4616 ms apart while the phase controller moved rendered-frame deadlines within those pairs. This produced alternating scheduled half-intervals of 20.4801 and 17.9814 ms. Both differ by more than 5% from 19.2308 ms, the threshold the repeat controller uses to detect a producer falling behind. After eight such intervals that controller disabled repeats. Replaying ten captured timestamps through the repeat controller with repeats initially accepted reproduced the disable. Supplying the pair clock before the phase adjustment kept repeats active in that replay. The replay establishes the interaction between the controllers. A matched live test is needed to establish the resulting presentation quality.

The isolated Steam candidate subsequently exited with status 0 after selecting **Quit to Menu**, confirming, and choosing **Exit** from the title screen. The route log recorded all three selections without invoking the macOS termination fallback. This verifies an in-game exit path in this trial. It does not resolve the stock macOS quit-event crash.

A Steam non-FG experiment at 46, 47 and 48 FPS added half or three quarters of a frame period to the presentation deadline. Each of the three settings ran twice per cap for six seconds. At 46 FPS, mean p99 across the two windows worsened from 22.38 ms at baseline to 26.90 and 27.57 ms with extra lead. Mean of the two median submission-to-presentation times rose from 20.48 to 31.04 and 36.26 ms. At 47 and 48 FPS all three configurations had p99 of at least 26.90 ms. The candidate keeps its existing bounded lead.

### App Store Direct presentation and VSync handoff

In the isolated App Store trial, the in-game VSync checkbox changed the game-written VSync/native-rate pair from 1/Unlimited to 0/60 and back to 1/Unlimited. The gameplay HUD reported Direct at 3840 × 1620, rendering at 2560 × 1080. The display mode changed from 6016 × 2538 desktop backing to 3840 × 1620 at 165 Hz. AppKit still reported a 48–165 Hz adaptive range. At the next trial handoff the desktop mode ID and dimensions matched the original. The original save-directory identity, file hashes, and renderer hash matched as well.

| Cap | Frame generation | Rendered / generated | Distinct mean / p99 / worst (ms) |
| --- | --- | --- | --- |
| 40 | Off | 402 / 0 | 24.99 / 27.15 / 29.21 |
| 40 | On | 201 / 201 | 24.97 / 30.32 / 34.07 |
| 50 | Off | 503 / 0 | 19.99 / 25.36 / 30.32 |

Direct presentation alone did not eliminate the late intervals. With a 117 cap and generation off the same lobby produced 74.05 physical FPS across 667 intervals.

### Crowded Steam combat at 60 FPS

Six Dead Letters encounter triggers were activated from the same isolated save. Live actors were grouped near Jesse and the same 16-second firing and Launch sequence was replayed. AI movement and effects vary across runs. RT reflections were enabled at 1536×648 into 3840×1620 on the 165 Hz adaptive display.

| Presentation mode | Distinct FPS | p99 interval | Worst distinct interval | Worst interval from Metal's on-glass trace |
| --- | ---: | ---: | ---: | ---: |
| Adaptive repeats, generation off | 55.15 | 21.76 ms | 527.23 ms | 519.66 ms |
| Repeats disabled for this test, generation off | 59.71 | 24.25 ms | 24.25 ms | 24.25 ms |
| Generation on | 59.99 | 26.90 ms | 32.96 ms | 32.96 ms |

The first run contained 440 visible repeated images (529 callbacks) alongside the 883 distinct frames. Its three gaps above 70 ms already had submission gaps of 245, 520 and 404 ms. Disabling repeats also removed the half-second stall on a second route, where the worst distinct interval changed from 507.21 to 26.90 ms. The generated run displayed 480 rendered and 480 generated frames. Its mean interval was 17.11 ms into a generated image and 16.23 ms into a rendered image. These are short benchmarks, and all modes still exceeded 16.67 ms in the tail.

Timing the renderer and repeat worker inside Metal's nextDrawable reproduced the hitch. In a 519.49 ms interval the renderer spent 509.26 ms acquiring its display buffer. Each of the six gaps over 70 ms in that run included a long renderer acquisition. Scoping temporary Objective-C objects to the presentation call still produced a 337.73 ms interval.

The candidate admits one outstanding non-generated repeat through its presentation callback. At 60 FPS the 16-second crowd run displayed 243 repeats (291 callbacks), the renderer's longest acquisition was 17.51 ms, and the worst distinct interval was 30.32 ms. A longer 30-second replay displayed 544 repeats (659 callbacks) and delivered 59.52 FPS with a 20.63 ms p99 and 26.90 ms worst. The repeat worker itself waited as long as 612.84 ms, while the renderer's longest wait was 15.14 ms. This bounds optional work without relying on the panel always returning a surface promptly.

At 40 FPS the same one-repeat limit regressed spacing below the monitor's 48 Hz VRR floor. In a 30-second crowded Steam replay, 1,201 rendered frames reached the display, but only 278 of 498 repeat callbacks had nonzero timestamps. The distinct-frame p99 was 31.49 ms and the worst was 37.65 ms. The corresponding App Store lobby comparison at 40 showed 119 visible repeats for 402 rendered frames with the new limit, versus 393 for 402 with two repeat slots. Distinct-frame p99 changed from 27.15 to 30.65 ms. A single repeat slot across the whole range is unsuitable.

### App Store lobby with bounded optional repeats

The game used the 165 Hz adaptive display in Direct mode at 2560×1080 into 3840×1620. Intervals are between distinct images, excluding repeat presentations.

| Cap | Generation | Rendered / generated | Mean / p99 / worst interval (ms) |
| --- | --- | --- | --- |
| 40 | off | 402 / 0 | 25.01 / 30.65 / 35.49 |
| 40 | on | 201 / 201 | 24.99 / 30.32 / 39.65 |
| 52 | off | 522 / 0 | 19.23 / 20.26 / 26.90 |
| 60 | off | 603 / 0 | 16.66 / 18.19 / 25.49 |
| 73 | off | 734 / 0 | 13.69 / 18.19 / 18.19 |
| 73 | on | 367 / 367 | 13.69 / 19.07 / 26.27 |

The original App Store profile, renderer settings and desktop mode were restored. A Steam-only crowded-scene test of limiting the real-frame queue to two returned 59.70 FPS with p99 20.03 ms, against 59.52 FPS and p99 20.63 ms. Both had a 26.90 ms worst interval. Median submission-to-display delay was 14.80 versus 14.74 ms. This result does not establish a meaningful advantage from reducing the real-frame queue.

### Reserving a repeat drawable below the VRR floor

The 30-second crowded-scene 40 FPS runs used ray-traced reflections with frame generation off. All used 1536×648 into 3840×1620. The table lists actual visible repeated images from nonzero drawable timestamps. Metal HUD screenshots taken after grouping the enemies confirmed Direct presentation for these four runs.

| Repeat scheduling | Distinct FPS | Visible repeats | Distinct p99 / worst (ms) |
| --- | ---: | ---: | ---: |
| Two slots, acquire after game GPU completion | 39.33 | 806 | 30.32 / 401.18 |
| One slot, acquire after completion | 40.01 | 278 | 31.49 / 37.65 |
| One slot, reserve after scheduling and wait for completion before copying | 40.01 | 600 | 27.38 / 36.23 |
| Two slots, reserve after scheduling and wait for completion before copying | 40.00 | 786 | 29.26 / 37.32 |

In the 401.18 ms interval, the renderer spent 390.91 ms acquiring a drawable. The single-slot early reservation delivered all 600 repeats it submitted. The two-slot early reservation submitted 1,041 and displayed 786. More repeats did not consistently improve the tail. The earlier repeat-disabled 59.71 FPS run and the first serial-copy experiment both had a composited HUD during the fight. Their results should not be used for Direct-to-Direct comparisons. The 59.52 FPS single-slot Steam combat result and the 54.30 FPS instrumented two-slot run both showed Direct.

Two further Direct runs used six-second off/on/on/off windows in the same 40 FPS encounter. Asking the window display link for an 80 Hz preferred rate within the advertised adaptive range produced callbacks about 12.12 ms apart. With the request on, p99 was 27.23 and 27.20 ms. With it off, p99 was 27.29 and 27.05 ms. There is no evidence to add a second display link.

A serial presenter also delivered real images and repeats from a single Metal queue. Delaying its physical acquisitions until roughly 11 ms before the target gave p99 of 28.18 and 27.58 ms; the unpaced controls gave 36.38 and 27.43 ms. Both paced windows had 240 visible repeats and maintained 40 FPS. The later control was comparable and the change requires a separate GPU copy path. This experiment is not part of the candidate.

The isolated Steam test exit now recognizes the last-checkpoint confirmation and sends Return before choosing Exit. The last three game exits through that route completed without a crash, and all seven original save hashes matched.

The bounded candidate reserves one repeat drawable early at or below the adaptive refresh floor. Above the floor it retains the one-slot, post-completion path verified in the crowded 60 FPS run. The App Store lobby at 40 with generation off delivered 402 real images and 199 visible repeats over the measurement; mean distinct interval was 25.001 ms, p99 27.054 ms and worst 27.928 ms. The preceding one-slot implementation delivered 119 repeats, p99 30.654 ms and worst 35.488 ms. Both runs showed Direct presentation. The generated path remains separate and at 40 measured p99 30.316 ms in both runs.

### Steam worker selection on the 18-core M5 Pro

The native game's startup calls experimental JobSystem::createInstance with flags 3 and an automatic worker-count argument of zero. In the pinned Steam rl.dylib, the automatic path counts the two reserved flag bits and subtracts them from PlatformSpecific::getProcessorCount(). That function queries hw.perflevel0.logicalcpu on this Mac; the system reported six cores at that performance level. The resulting four job workers all appeared in the 30-second combat sample. Each had 1,635–1,650 of 2,027 wall-clock samples in its condition-variable wait. This measures sampled waiting time, not CPU residency or a restriction to four physical cores. Among the workers' active job stacks, shadow-map updates, gathering ray-tracing instances and flow graph updates were prominent.

A test-only worker override compared the stock four jobs threads with six in Steam combat. Both trials verified the pool size in the live process, grouped nine actors, and ran the same firing route for 30 seconds at 1280×540 internal, 2560×1080 output, 120 cap, RT reflections off and FG off. Both were composited with a crash notification visible. Each delivered 3,601 frames at 120.0 FPS. Stock versus six workers measured p95 12.13 versus 18.19 ms, p99 18.19 versus 18.19 ms and worst 24.25 versus 24.25 ms. Whole-process CPU averaged 2.07 versus 2.18 core equivalents. The worker threads together averaged 0.72 versus 0.85 cores, peaking at 0.82 versus 1.02 over quarter-second windows. The override stayed out of the candidate. These two capped measurements do not establish the bottleneck for uncapped rendering or RT-heavy combat.

At each whole cap from 30 to 47 with generation off, the sweep recorded presentation callbacks for distinct frames and for repeated images. Of 956 distinct-frame intervals per storefront, 477 contained a visible repeat on App Store and 478 on Steam. Relative to the intended interval between successive targets, the median interval with a repeat was 1.09 ms short on App Store and 1.53 ms short on Steam. Without an intervening repeat it was 1.33 ms long and 1.60 ms long respectively. This association motivated testing one queued request that does not acquire a second physical drawable. No benefit from that change has been established.

The GPU-limited App Store lobby sweep also illustrates the difference between missing a requested cap and presenting unevenly. Across the 87 non-generated cap windows delivering under 95% of their request, the median achieved rate was 74.32 FPS. The median interval was 13.43 ms, p99 14.30 ms, and worst 14.92 ms. Absolute interval deviation from the median *within each window* was 0.88 ms at p99. These short lobby windows do not measure combat or transitions.

The bounded Steam candidate then completed all 136 integer caps with FG off and on in the Executive Board Room at 1536×648 render / 3840×1620 output. A Metal HUD capture confirmed Direct. Across the accepted roughly 1.4-second windows, 13,177 rendered presentations with FG off and 15,917 distinct presentations with FG on (7,958 generated) had nonzero timestamps. No distinct zero-timestamp callbacks were recorded in these windows. Every cap through 78 without FG and through 104 with FG averaged within 1.5% of the selection. Representative actual FPS / p99 interval were 39.90 / 26.90 ms and 40.00 / 26.88 ms at 40, 60.01 / 17.00 ms and 60.03 / 17.91 ms at 60, and 77.04 / 13.60 ms and 102.33 / 12.07 ms at 165, listed FG off then on. At 165 the FG window's worst interval was 21.75 ms. These quiet-scene results do not establish sustained combat tails.

Below the 48 Hz adaptive floor, Steam FG showed a median target-to-present-call lead of 7.98 ms for both generated and rendered drawables. Both copies typically finished earlier still. Generated presentations landed a median 1.65 ms before their requested target; rendered presentations landed 0.83 ms early. The median interval into a generated frame was 0.91 ms short and the interval into a rendered frame was 0.89 ms long. Quantiles describe separate samples; their differences need not match. This supports testing a correction confined to the position of the rendered frame within a pair, with the displayed pair cadence left intact.

The matching App Store candidate completed the 30–165 sweep with both generation modes across two lobby launches. The resumed launch showed Direct at 2560×1080 render / 3840×1620 output. Across 136 accepted windows per mode, 12,818 distinct presentations with generation off and 15,626 with it on had valid timestamps. A replay checked each window against the raw log on both storefronts: no duplicate presentation times, wrong-mode frames or adjacent frames of the same kind in a generated sequence. At 60, App Store measured 60.00 FPS / 17.02 ms p99 without FG and 59.99 FPS / 17.74 ms with FG. At 165 it delivered 74.53 and 99.52 FPS respectively. Pause and focus-loss samples contained zero timed frames, pairs and repeats in both modes, with presentation resuming after return. The original profile and renderer settings matched their restoration checks and the desktop mode matched on exit.

The App Store OS quit request still exited with status 245. The report following the earlier App Store run shows the renderer thread faulted in ChunkFreeStore::acquireChunk during CommandBuffer::execute at shutdown. This is a separate observation from the earlier Steam exit trace and does not establish a shared root cause. The subsequent high-headroom App Store trial is configured to test the in-game quit route.

### Below-floor phase and repeat tests

In the Executive Board Room with FG enabled and Direct presentation, each tested cap used four 10-second windows in off/on/on/off order with 6 seconds of warmup per window. Extending the pair phase controller to rates whose repeats land within the adaptive range reduced the mean absolute error in distinct frame intervals. At 32 FPS error decreased from 1.66 to 0.57 ms, at 40 from 1.01 to 0.41 ms and at 47 from 0.85 to 0.30 ms (mean across each condition's two windows). At 40 the mean generated/rendered intervals changed from 24.11/25.89 to 24.98/25.02 ms against a 25 ms target. Mean window p99 improved from 26.88 to 26.15 ms. At 32 the corrected windows included a 39.58 ms worst interval despite lower p99. This change uses existing bounded feedback and only extends eligibility when doubling the selected rate falls inside the supported range. It is retained here for the cross-storefront headroom tests.

With generation disabled, an extra pending request waited for the prior repeat to leave the display before acquiring its own drawable. The 30-second nine-actor firing route delivered 842 repeats vs 600 for the single-slot baseline. The FPS was 40.01 in both cases, but p99 rose from 27.38 to 28.74 ms and worst from 36.23 to 36.38 ms. In a same-launch off/on/on/off comparison at 47, typical spacing improved substantially, but all windows still had p99 26.90 ms. The pending-request experiment stays out of this candidate.

### Did the slowest combat frames finish GPU work late?

The RT-on Steam firing traces match each real drawable's submission key with its final Metal command buffer's completion time and its actual presentation time. For the 30-second, 60 FPS single-repeat run with nine grouped actors, 12 of the slowest 18 intervals ended with the final GPU buffer finishing past its requested presentation deadline. The other six finished GPU work in time. Three visible intervals rounded to 26.90 ms: one finished GPU work 4.88 ms early and the other two finished 1.22 and 3.39 ms late. The wall interval alone cannot distinguish the two situations.

At 40 FPS with one early repeat reservation, eight of the slowest twelve intervals finished GPU work by the deadline. The worst took 36.23 ms despite successive requests 25.00 ms apart. Its final GPU buffer executed for 10.84 ms, finished 11.27 ms before the deadline and the drawable appeared 9.91 ms after the deadline. This places that miss after GPU completion. At 60 FPS with the superseded two-repeat policy, 502.73 ms of the 519.49 ms worst interval overlapped a renderer drawable-acquisition wait. Its final GPU buffer still finished 2.42 ms ahead of its requested target. A late final GPU completion in other frames can also reflect late upstream work; it does not by itself measure GPU utilization or prove shader throughput is the limit.

### Pixel load in crowded RT combat

Steam used Direct presentation at 3840×1620 output, the original RT reflection settings, four stock job workers, FG off and a 165 cap to expose throughput. Both 30-second firing runs started the same six encounters. At 1536×648 input, ten actors were grouped and 1,989 real frames reached the display (66.32 FPS; 18.36 ms p99 and 20.68 ms worst). At 2560×1080, nine actors were grouped and 1,300 frames reached the display (43.34 FPS; 31.07 ms p99 and 32.62 ms worst). The Metal HUD confirmed both input dimensions. The median final command buffer grew from 11.72 to 19.05 ms. The median one-second mean on-GPU wall time reported by Metal across the action capture grew from 18.08 to 26.51 ms; this metric spans GPU work and should not be summed with final-buffer time. All of the slowest 1% of frames finished their final GPU buffer after their requested display target in both runs. Process CPU dropped from 1.99 to 1.42 core equivalents; the job workers averaged 0.79 and 0.56 combined. These numbers support GPU-side work as the throughput limit for this fight. Enemy counts varied by one and the resolution comparison does not assign individual hitches to shaders. The AGX device-utilization property read roughly 100% in the smaller-input run but reported predominantly zero in the larger-input run despite Metal's active GPU timestamps. Omit that counter from utilization claims for the latter run.

At reduced graphics load, the Steam FG sweep also showed transitions worth investigating. All 136 non-generated windows had ordered, nonzero timestamps. Three generated windows (38, 39, 46 FPS) contained native presentations and a zero generated-pair callback. Two included intervals around 500 ms. These failures remain part of the record even if a subsequent targeted run is clean.

### What occupied the GPU in the Executive fight?

A five-second Metal System Trace of Steam covered sustained firing with nine grouped actors, 2560×1080 render, 3840×1620 Direct output and frame generation off. The private diagnostic named Metal encoders from their pipeline or attachment. Excluding the first and last Metal frame left 225 frame IDs. Opaque deferred RT reflections averaged 5.32 ms of compute activity per frame and transparent RT reflections 0.74 ms. Together they accounted for 40.7% of encoder-matched compute activity. The acceleration structure pass used another 2.06 ms. The volume-lighting encoder used 1.60 ms across multiple pipeline states. Three labeled MetalFX temporal stages used 1.67 ms together. The shadow-map target accounted for 1.26 ms on the vertex channel and 1.10 ms on the fragment channel. The match covered 90% of game compute, 64% of fragment and 92% of vertex activity. Channels can overlap. These figures describe GPU work and cannot be summed into a display frame time.

Two separate 30-second runs without Instruments used the same six encounters, nine grouped actors and identical resolution and output. Disabling just opaque and transparent RT reflections improved displayed FPS from 43.34 to 64.01, p99 from 31.07 to 17.97 ms and worst interval from 32.62 to 20.11 ms. The median one-second mean Metal on-GPU wall time fell from 26.63 to 19.18 ms, using only the 29 reporting windows fully inside each firing interval. Disabling both reflection features saved 7.45 ms (28%) on this route. This comparison includes changes to substitute reflection work. It does not attribute every hitch to reflections.

On the App Store opening route at 1920×810 into 3840×1620 Direct, the below-floor phase trial at 40 FPS brought mean generated/rendered intervals from 23.79/26.20 to 24.99/25.01 ms. Mean absolute interval error fell from 1.27 to 0.68 ms, p99 from 27.69 to 27.43 ms. At 47 FPS p99 fell from 24.52 to 22.80 ms. The 32 FPS trial saw little change. The original profile and renderer hashes matched after the normal menu exit.

### Below-range timing in matching Steam and App Store trials

With frame generation off, 1280×540 input, 2560×1080 Direct output and a 165 Hz adaptive panel, both editions requested evenly spaced real frames at 47 FPS. In the short Steam cap window, 33 real-frame intervals containing one visible repeat averaged 16.23 ms. The other 32, containing none, averaged 26.31 ms. The corresponding App Store means were 16.38 and 26.19 ms (32 and 33 intervals). At 40 FPS the same groups averaged 23.07 and 26.90 ms on Steam and 23.11 and 26.90 ms on App Store. These are actual distinct-image presentation intervals. A steady average of 47 or 40 FPS masks the alternating motion cadence.

An isolated comparison of two submission APIs used ordered real/repeated copies in both arms, at 1536×648 into 3840×1620, Executive Board Room, FG off. Two seven-second windows per arm at 40 FPS favored minimum-duration submission over absolute deadlines (mean of window p99 values 25.97 versus 26.59 ms). At 31 FPS it made the tail worse (38.87 versus 34.18 ms), and at 47 there was little difference (22.39 versus 22.33 ms). These results give no basis for switching all caps to minimum-duration presentation.

In the same 47 FPS samples, even the slowest three intervals had their final command buffer finished a median 17.33 ms before the requested presentation time on Steam and 17.28 ms before on the App Store build. The output interval oscillation in these samples occurred after GPU completion.

Auditing rate changes requires the trace between accepted sampling windows. From the start of Steam's first FG-on window to the end of its last, including settling intervals, 19 gaps exceeded 100 ms. Four were wholly inside the accepted windows. The longest measured 510 ms. Steam FG off produced zero such gaps across the same cap range, including settling. The App Store build also produced approximately 500 ms gaps with FG on during cap transitions. The last callback before the first long gap at several settings was within one frame of the logged cap change. Test slider changes separately from steady gameplay.

The matched App Store sweep completed all 136 caps per mode. All 18,640 FG-off presentations in the accepted windows had distinct nonzero timestamps. Of 18,584 distinct FG-on presentations, the 38 FPS window included one fallback native presentation and there was one zero pair callback. Across the full FG-on sweep there were 31 gaps above 100 ms, all between the accepted windows. The largest was 522 ms. The FG-off sweep, including settling periods, had none. Original App Store profile contents and inode, renderer settings and desktop display mode matched after exiting through the game menus.

The same Steam nine-actor fight was also tested with opaque RT quality retained at 2 and transparent RT quality at 0. Both combat screenshots showed Direct at 2560×1080 into 3840×1620. The run delivered 44.50 FPS with 29.87 ms p99, versus 43.34 FPS and 31.07 ms with both effects on. Median one-second mean GPU time was 26.91 ms versus 26.63 ms; the corresponding means were 26.65 and 26.92 ms. This single comparison did not establish a meaningful GPU-time saving from disabling transparent reflections alone.

### Physical drawable lifetime during frame-rate changes

A one-second stack sample triggered by a frame-generation queue timeout caught the serial pair presenter in CAMetalLayer nextDrawable. Timing around that exact call recorded a 781.87 ms wait for the rendered member of a pair. In the same sample the engine render thread took the fallback real-image path and waited in nextDrawable, and the optional fallback repeat queue also sampled inside nextDrawable. These observations place a substantial part of the stall in physical drawable acquisition. They do not establish a shader or CPU scheduling bottleneck.

The candidate drains an autorelease pool after each generated or rendered image and its optional repeat. In separate launches with otherwise matching diagnostic builds, twelve 7-second rate selections gave the baseline two intervals above 100 ms, a 494.12 ms worst interval, and two fallback real frames. The shorter lifetime gave zero intervals above 100 ms, a 36.38 ms worst interval, no fallback real frames, and one zero presentation callback. Its longest measured drawable acquisition was 11.89 ms. A subsequent continuous 30-to-60 FPS slider test on that build produced no fallback or zero callbacks and a 37.77 ms worst interval. This was an isolated Steam test. The full cap range and the App Store edition still needed testing at this point.

The diagnostic roughness trial kept both RT reflection settings on, changed the renderer's maximum ray roughness from 0.50 to 0.35 and read back 0.35 through combat. Across separate instrumented nine-actor runs the opaque reflection encoder averaged 5.32 ms at the stock threshold and 5.09 ms at the lower threshold. Transparent shading measured 0.74 and 0.65 ms respectively. Upper-floor geometry was visible in both captures but enemy placement, camera framing, and scene lighting differed. The 0.23 ms opaque-pass difference is too small to isolate from scene variation with these runs. Additional Metal labels identified a spotlight instance-buffer upload at 0.17 ms and a mixed upload encoder beginning with material data at 0.38 ms. This does not establish that those uploads are redundant.

### Ordered presentation below the display's VRR floor

On the App Store build at 1280×540 into 2560×1080, each cap had two seven-second windows per mode in a same-launch ABBA test. With FG off, submitting each scene image and its repeat in order reduced median absolute interval error from 1.08 to 0.23 ms at 31 FPS, from 1.90 to 0.13 ms at 40, and from 5.62 to 0.12 ms at 47 (average of window medians). HUD captures during both 40 FPS modes showed Direct. At 47 the baseline returned 659 nonzero scene callbacks. Ordered presentation returned 655 nonzero and three zero callbacks. Both ordered windows' longest gaps (37.26 and 37.21 ms) contain an intervening zero callback whose scene GPU work finished over 17 ms before its intended deadline. At 40 the 31.25 ms worst gap instead spans consecutive targets 25 ms apart with two nonzero callbacks. These two cases need separate diagnoses.

In the same App Store launch with FG enabled and the ordered FG-off test disabled, twelve alternating cap selections (38, 45, 39, 46) produced 3,576 distinct rendered/generated events over 85 seconds, with zero native fallbacks, zero empty callbacks, and a 33.93 ms worst interval. This covers one transition sequence with the per-image autorelease pool.

The Steam 40 FPS combat ABBA comparison grouped nine actors from six encounter triggers with RT on and frame generation off. At 1536×648 into 3840×1620 both combat captures showed Direct. Baseline had 53/478 distinct-frame intervals within 1 ms of 25 ms. Ordered submission had 370/479, with zero empty callbacks in all four windows. At this render resolution the final scene GPU work met its deadline on the slowest 5% of frames in each window. The measured benefits are in timing consistency; average delivery stayed at 40 FPS. This test does not imply a 60 FPS guarantee when RT or pixel load increases. On quitting via the external AppKit termination fallback after the test, the isolated Steam process exited 139. The original seven Steam save hashes and desktop mode matched after exit.

The preview limits ordered submission to below-floor game rates where each of the two physical presentations has at least two maximum-refresh intervals available. At 165 Hz it includes 31 and 40 FPS and retains the pre-existing path at 47 FPS. The boundary is a conservative policy based on the observed 47 FPS dropped-scene regression. The full arbitrary VSync slider remains available. Ordered copies use two outstanding real-frame permits. Only the first physical copy counts toward the mod's gameplay FPS counter.

On the App Store per-image-lifetime candidate, the continuous FG-enabled 30–60 FPS slider sequence delivered 2,622 rendered and generated frames in 57.7 seconds with zero empty callbacks, zero native fallbacks, and a 35.64 ms maximum interval. The original profile, renderer settings, and desktop display mode matched after exit.
