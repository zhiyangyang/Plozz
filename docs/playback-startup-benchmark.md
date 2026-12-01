# Playback startup benchmark

Measures the time from a play request to the first presented frame, and the
stages in between, without changing the playback path. Three modes isolate the
transport so a slower result can be attributed instead of guessed at.

Numbers from the iOS simulator are relative evidence only. The simulator has no
hardware video decoder, so HEVC and 10-bit sources take the software path there;
the iPad's VideoToolbox path must be measured on the iPad.

## What the simulator cannot measure

Aether routes a source to `SoftwarePlaybackHost` when `VTCapabilityProbe` proves
VideoToolbox refuses a hardware session for its exact avcC/hvcC record. The iOS
simulator has no hardware video decoders, so H.264 and HEVC take that refusal and
the **loopback HLS route is not exercised at all**: `routeSoftware` is `1` and
`hls.*` events are absent. This is a property of the simulator, not of the source.

Consequences:

- Modes B and A on the simulator measure FFmpeg open/probe, network reads and the
  software first frame. These are the stages a simulator-only change can move.
- The fMP4 HLS stage (segment plan, init segment, first segment, loopback server,
  AVPlayer HLS) is not exercised. A change there can only be checked for no
  regression in this lane; its gain waits for an iPad run.
- An AVPlayer-compatible MP4 can also be mounted by the engine without an ingest
  (`routeNativeHLS`), which is a third route to tell apart from the report.

## Modes

| Scenario | Path under test | Isolates |
| --- | --- | --- |
| `playback-startup-fixed-hls` | `AVPlayer` ← fixed fMP4 HLS on `127.0.0.1` | The AVPlayer floor. No FFmpeg, no probe, no remux. |
| `playback-startup-local-range` | `PlozzigenVideoEngine` ← byte-range HTTP origin | FFmpeg open/probe and source reads; on hardware it also exercises the fMP4 ingest, on the simulator it routes to the software host. |
| `playback-startup-emby` | Real Emby `PlaybackInfo` + authenticated direct play | The production path end to end, including the server round trip. |
| `playback-startup-direct-local` | `NativeVideoEngine` ← local H.264 MP4 over HTTP | AVPlayer's own direct-URL startup with no engine ingest. |
| `playback-startup-direct-emby` | Real Emby direct URL handed to `NativeVideoEngine` | The native-first candidate against the same item the engine path plays. |

All three use the same measurement code (`PlaybackStartupMeasurement`) and the
same trace vocabulary, so stage medians are comparable across modes.

## Setup

```sh
# Synthetic, redistributable fixtures under .build/ (never committed).
python3 tools/generate-playback-fixtures.py

# Emby: a private file outside the repository, mode 600. It references a
# Keychain entry; it never contains the credential or the token.
cp tools/provider-playback.example.json ~/PlozzPerf/playback-tests.json
chmod 600 ~/PlozzPerf/playback-tests.json
security add-generic-password -U -s PlozzPlaybackTests -a emby-perf -w '<token>'
```

The token is obtained once from the test account. The benchmark only reads it
from Keychain through `tools/performance.py --playback-config`.

## Run

```sh
export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"
export NO_PROXY="192.168.0.0/16,127.0.0.1,localhost"

python3 tools/performance.py run --platform iOS --sim-id <owned iPad UUID> \
  --scenario playback-startup-fixed-hls playback-startup-local-range
python3 tools/performance.py run --platform iOS --sim-id <owned iPad UUID> \
  --scenario playback-startup-emby \
  --playback-config ~/PlozzPerf/playback-tests.json
```

`--fixtures` overrides `.build/playback-fixtures`. A slow or chunked origin is
configured with `PLOZZ_PLAYBACK_STARTUP_DELAY_MS` and
`PLOZZ_PLAYBACK_STARTUP_CHUNK_BYTES` in the lane environment.

The lane runs optimized Debug (`SWIFT_OPTIMIZATION_LEVEL=-O`) with the debugger,
coverage and sanitizers off. Release is a separate configuration and must never
be mixed into the same comparison.

## Trace

One monotonic clock per sample: `ProcessInfo.systemUptime`. Every event is
stored as an offset from the play request. `Date` is not used for deltas.

| Event | Source |
| --- | --- |
| `play` | Sample start, immediately before the request is issued |
| `emby.playback_info.start/end` | Host, around `JellyfinProvider.playbackInfo` |
| `aether.load.start/end` | Host, around `PlozzigenVideoEngine.load` |
| `ffmpeg.source.opened`, `ffmpeg.open.end` | Aether `#361 startup` checkpoints `sourceOpened`, `containerOpened` |
| `ffmpeg.probe.start/end` | Checkpoints `containerOpened` → `streamsProbed` |
| `hls.playlist.ready` | First loopback `200` for `master.m3u8` / `media.m3u8` |
| `hls.init_segment.ready` | First loopback `200` for `init.mp4` |
| `hls.first_segment.ready` | First loopback `200` for a video `.m4s` |
| `avplayer.item.ready` | Checkpoint `ready` (`AVPlayerItem.readyToPlay`) |
| `avplayer.first_frame` | Checkpoint `presenting` (`AVPlayerLayer.isReadyForDisplay`) |

`AVPlayerItem.readyToPlay` is not the first frame. The report keeps both.

Network requests are captured from Aether's `SourceNetworkDiagnostics` handler:
role, phase, elapsed time and byte count. The handler is process-wide, so one
relay points it at the sample currently being measured.

## Sampling and statistics

- One process-cold attempt (first play after launch), reported separately.
- One discarded warmup.
- Ten measured samples.
- Report nearest-rank P50 and P90, plus min and max, per counter.

"Cold" here means the first playback in the process for that item, before any
warmup. It does not include app launch, login or artwork. Seek, resume, audio
switching and teardown are correctness gates for later stages, not part of the
startup sample.

## Measured baselines

Recorded 2026-12-01 from one lane run: 1 process-cold attempt, 1 discarded
warmup, 10 measured samples per scenario. Simulator: iPad Pro 11-inch (M5),
iOS 27.0, Debug `-O`. **This is the decision lane.**

| Scenario | First frame P50 | P90 | min | max | Cold |
| --- | ---: | ---: | ---: | ---: | ---: |
| fixed HLS (AVPlayer only) | 47 ms | 48 ms | 41 ms | 51 ms | 62 ms |
| local range, MKV | 57 ms | 67 ms | 51 ms | 78 ms | 59 ms |
| Emby 2868 (PlaybackInfo + direct play) | 1651 ms | 2065 ms | 1189 ms | 2630 ms | 2305 ms |

Emby 2868 stages, P50 / P90 in ms: PlaybackInfo 18 / 33, FFmpeg open 336 / 455,
probe 185 / 221, Aether load 1640 / 2046. Six source requests and about 32 MB
read per playback. Route is `software`.

Fixed HLS: `itemReadyObserved` is 0 on every sample. On this path the layer's
first frame arrives before `AVPlayerItem.readyToPlay`, so readiness is not a
prerequisite for the picture and a 0 there is not a zero-millisecond ready. Each
playback fetches five requests and about 3.2 MB from the fixture server.

Local range: one open-ended source request per playback, about 19.5 MB read from
the 30 MB MKV, probe 10 ms. The engine routes software, so no `hls.*` event
appears.

### Archived reference: Mac hardware (not a decision lane)

Measured with the pinned engine's `aetherctl` (Release, hardware VideoToolbox)
before the simulator-only decision. Kept to explain the engine's own stages, not
to judge a Plozz change.

| Source | First frame P50 | P90 | min | max |
| --- | ---: | ---: | ---: | ---: |
| local MKV (loopback HLS) | 0.20 s | 0.21 s | 0.19 s | 0.24 s |
| Emby 2868, start 0 | 2.34 s | 2.47 s | 2.18 s | 3.46 s |
| Emby 2868, resume at 430 s | 5.07 s | 9.05 s | 4.36 s | 16.98 s |

On this 4K source macOS spends about 0.9 s between `streamsProbed` and
`displayPrepared` on the display-criteria handshake, which the iPad's fixed panel
does not pay; the absolute numbers therefore do not describe the iPad. The
resume anchor added about 3.1 s from mount seek to the first displayable frame.

### Direct URL experiment (2026-12-01)

Mode D hands the provider's direct URL to `NativeVideoEngine` (AVPlayer), with no
FFmpeg open/probe, no fMP4 mux and no loopback server.

| Scenario | First frame P50 | P90 | Cold |
| --- | ---: | ---: | ---: |
| direct local H.264 MP4 | 57 ms | 59 ms | 1114 ms |
| direct Emby 2868 (4K HEVC, `transcoded=0`, `manifest=0`) | **409 ms** | 481 ms | 846 ms |
| Plozzigen, same Emby item | 1315–1651 ms | 1897–2065 ms | 2305–2537 ms |
| direct Emby 2868, resume at 430 s | **678 ms** | 781 ms | 1628 ms |
| Aether resume at 430 s (Mac hardware reference) | 5.07 s | 9.05 s | — |

The direct resume landed at 429.162 s on all ten samples: 0.84 s before the
anchor, stable, and the first frame was up in 678 ms. Against the engine's 5.07 s
resume on the Mac reference, this is the largest measured difference in the
suite.

Seek after the picture is up (same direct route):

| Seek | P50 | P90 | min | max | Landing error |
| --- | ---: | ---: | ---: | ---: | ---: |
| forward to 60 s | 2121 ms | 3066 ms | 1036 ms | 4285 ms | 0 ms |
| backward to 30 s | 1112 ms | 2163 ms | 365 ms | 2779 ms | 0 ms |

Landing is exact, but the seek itself is dominated by AVPlayer's seek call
(1.8–1.9 s in the first sample). The seek scenario's own first-frame P50 was
1683 ms in that run against 409 ms in the startup run, so the lane is noisy and
these seek numbers need a paired Aether seek before they can be compared.

- On a **local** source the two paths tie (57 ms each). The direct gain comes from
  removing open/probe/remux on a remote source, not from AVPlayer being faster at
  decode.
- AVPlayer reads 10.9–22.6 MB of the 30 MB local fixture before the first frame.
  Direct play is read-hungry; the engine path read about 19.5 MB.
- Resume, seek and startup are measured. Multi-audio, embedded and external
  subtitles, progress reporting, PiP and the fallback path are not yet validated
  on the direct route.

### Native-first routing (2026-12-01)

`EngineSelection.route` takes `nativeFirst`, and `PlayerViewModel` passes true:
native-first is the default policy. A direct HTTP MP4/MOV with H.264 8-bit or
HEVC `hvc1`, AAC/AC-3/E-AC-3/ALAC/MP3 audio, no subtitles and no Dolby Vision
goes to `NativeVideoEngine`; every other source keeps its existing route. The
provider attaches a local-remux descriptor to every resolved request, direct play
included; it is metadata, not a routing decision, and the classifier reads its
metadata rather than rejecting the request for its presence. A native load
failure follows the existing hand-off policy: swap to Plozzigen at the current
position, then a server transcode if the engine also fails.

The real resolved Emby request is asserted in the benchmark itself: the same
`PlaybackRequest` must route `.native` with `nativeFirst: true` and `.plozzigen`
with it false. That check caught the descriptor mistake the unit tests could not,
because only the provider builds one.

Unit coverage: `EngineSelectionTests.testNativeFirstSelectsDirectPlayOnlyForCompatibleSources`
asserts the compatible cases and every rejection (hev1, MKV/TS, subtitles, DTS,
TrueHD, Dolby Vision, interlaced, 10-bit H.264, transcode, manifest, local file,
missing metadata, native-first off).

Validated so far:

- classifier unit tests, including every rejection;
- the real resolved Emby request routes `.native` under the policy and
  `.plozzigen` with native-first off;
- direct startup, resume and seek measured against the engine path;
- a two-audio MP4 keeps both tracks in AVPlayer and switches in 17 ms P50;
- playback start and stop reports still reach the provider on the native route;
- the windowed next-episode prefetch resolves the next request to `.native`
  (`engine=native`), covered by
  `testNativeFirstRoutesTheNextEpisodePrefetchToNative`;
- `PlayerViewModelEOFTests.testNativeFirstFallsBackToTheEngineWhenTheNativeLoadFails`
  drives a native load failure and asserts the Plozzigen engine loads at the
  observed position (42 s in the test).

Still open: PiP under the native route (it is the same `NativeVideoEngine` used by
existing native routes, not separately exercised here) and iPad hardware
validation. The HDR display-mode hand-off
(`prepareEpisodeHandoff`) still requires Plozzigen; native-first SDR/HDR10
episodes resolve the next item through the normal prefetch instead.

### Comparing candidates

Do not compare one baseline lane run with one candidate lane run. The
simulator's `displayPrepared` moved between 0.25 s and 1.03 s across runs with no
source change, and `open_input` moved with the server/network. Run baseline and
candidate alternately within the same hour, judge a stage-scoped change on that
stage's metric, and require the total not to regress across the alternation.

### Rejected: HEVC bounded probe (2026-12-01)

Tried: HEVC with declared facts and no embedded subtitles takes 4 MiB / 2 s
instead of 50 MiB / 60 s, with the completeness retry unchanged; H.264 stayed at
2 MiB / 2 s.

Measured over three candidate runs and three baseline runs:

| Metric | Baseline | Candidate |
| --- | ---: | ---: |
| probe bytes | 2.36 MB | 1.25 MB |
| probe P50 / P90 | 181–185 / 200–221 ms | 139–179 / 166–267 ms |
| first frame P50 | 1315–1651 ms | 1548–2372 ms |

The read volume fell by 1.1 MB, but the probe time did not improve outside the
noise and the total did not improve. The budget is a read-volume control, not a
time control on a LAN. Reverted before the next stage; revisit only against a
throttled origin and alternating runs.

## Acceptance gate for later stages

The simulator Debug `-O` lane is the only decision lane.

- An open/probe/network/software-decode change is kept only when first-frame P50
  improves by at least 30 ms and P90 is not worse than the baseline by more than
  20 ms on the same simulator, fixtures and toolchain.
- A change to fMP4 HLS, the loopback server or hardware decode cannot show its
  benefit here: the simulator forces the software host. It must show no
  regression in this lane; its gain is deferred to an iPad run.
- Request count and bytes read must not grow without a measured reason.
- The functional regression list (Direct Play, Direct Stream, transcode,
  resume-first, progress, multi-audio, embedded and external subtitles, seek,
  pause/resume, next episode, exit, continuous playback, landscape, teardown)
  must pass.

Otherwise the stage is reverted before the next one starts.

## Inventory

`tools/performance.py list` drops entries whose test source, package target or
platform the iPad-only fork removed (Live TV, music, Cloud Sync, profiles,
tvOS). A scenario that cannot run is not offered.
