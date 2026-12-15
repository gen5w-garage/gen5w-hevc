# H.265 for gen5w head units (`media.hevc`)

A NEMESIS package that lets apps on the head unit decode H.265 (HEVC) with the unit's own hardware
decoder. The decoder is in the firmware, but three things keep apps from using it, and the
package patches each one:

| Library | Stock md5 | What changes |
|---|---|---|
| `libOMX.TCC.VideoDec.so` | `2678ecf9…` | It saves an H.265 codec-config buffer (it only did for H.264, MPEG-4 and MPEG-2) and decodes the first frame with it. It also reports a profile for H.265: Main, Main tier level 4.1 |
| `libTCC_OMXCore.so` | `c1823a4b…` | Lists `OMX.TCC.hevcdec` (and `.secure`) with role `video_decoder.hevc`, in the two unused Sorenson H.263 (`flv1dec`) rows |
| `libstagefright.so` | `70633f96…` | MediaCodec (ACodec) gets `video/hevc` in its H.263 rows: its role table (`video_decoder.hevc`) and its coding table (0x7F000006) |

`/system/etc/media_codecs.xml` already lists `OMX.TCC.hevcdec` for `video/hevc`; the package
refuses to install if it doesn't.

## What it costs

- **H.263 through MediaCodec** (decode and encode). MediaPlayer keeps its own H.263, and the
  Sorenson decoder was switched off already.
- **The `flv1dec` entry in `media_codecs.xml`** now names a decoder that isn't there.
- **8-bit only, up to 1080p:**
  - 10-bit streams decode but are cut to 8-bit plane sizes.
  - 4K needs more reserved video memory than the unit has.
- **Streaming through `MediaPlayer` inside the media service** (NuPlayer) keeps the stock
  `libstagefright.so`: the media service loads it at its start, before LivePatch mounts the
  patched copy. Apps' MediaCodec gets the patched copy.
- **Needs NEMESIS LivePatch** (NEMESIS 1.17 or later, its start-up hook installed and safe mode
  off). Preinstall refuses otherwise.

## How it installs

It is a LivePatch package: nothing in `/system` is written.

- **No vendor binaries:** the package carries only `lpatch` deltas. For each library a
  `[patch.N]` section in `NEMESIS.data` has LivePatch run `bin/lp-delta`, which rebuilds the
  patched copy from the unit's own stock file. `lpatch` refuses any other source, and the result
  must have the md5 in `files/TARGETS`.
- **At every boot** LivePatch mounts the patched copies (kept on `/data`) over the stock files
  before zygote starts. It checks each one first and leaves a library stock if the firmware
  changed it.
- **Install and uninstall** go through NEMESIS, which restarts the head unit once to apply them.
  Uninstalling takes the copies off at that restart.
- **Safe mode:** LivePatch starts stock (every LivePatch package) at the 4th framework start in
  one boot, or at a boot that follows two in a row where Android never came up.
  `nemesis livepatch safe on` forces it; so does the safe-mode stick in
  `recovery/safe-mode-stick/` (see its README), which also restarts the unit.
- **Boot check (`svc/check.sh`, once per boot):** a process that loads a library before
  LivePatch mounts it keeps the stock copy until it restarts. Once Android is up, the check
  reads which copy the media service has of the OMX core, and zygote of libstagefright (every
  app gets zygote's), and LivePatch's state for every library. It warns if a library isn't
  mounted, or if a process has the stock copy while the patched one is mounted. When it starts
  with Android already up (as after an install or update), it looks once without waiting, and
  says instead that LivePatch mounts them at the restart after one, unless safe mode is on. After
  an update, a process still has the copy LivePatch has since rebuilt ("older copy") until that
  restart. It logs at once when it starts with Android up, and when it begins to wait for a
  library to be loaded.
- **Status:** `bin/status.sh` prints LivePatch's state for each library, the last boot check,
  what each process has loaded now, and whether the decoder list names the decoder.
- **Log:** `/data/nemesis/logs/media.hevc.log`, beside LivePatch's own
  `livepatch-media.hevc.log`. Both stay after uninstalling.

## Build and test

- `tools/make-payloads.sh STOCK_DIR OUT_DIR` makes the three patched libraries from stock copies
  (`tools/patch/`, each script checking every byte it changes).
- `PY=<python3 with bsdiff4> sh packages/media-hevc/build.sh [--stage 1|2] STOCK_DIR` writes
  `dist/media.hevc.zip`, the same bytes each time.
  - Stage 1 holds the decoder and the core only (they load in mediaserver only).
  - Stage 2 adds `libstagefright.so`.
- `STOCK=<dir> PY=<python> bash tools/test-media-hevc.sh [shell ...]` tests the package against
  a stand-in head unit, under `sh` and `mksh` by default.
  - It runs `bin/lp-delta` as LivePatch does: from LivePatch's own copy of the package, without
    `scripts/`, with the mode bits lost.
  - It runs the preinstall checks, the boot check and the status page against stand-in process
    maps, with umask 000 as NEMESIS runs them.
  - It runs the safe-mode stick's script against a stand-in `nemesis`.
  - The scripts may use toolbox commands only.
  - The real ARM `lpatch` runs through qemu binfmt.

- `tools/mctest/` decodes through MediaCodec on the head unit as an app does: `mctest.jar` (a
  dex for `app_process`; `ANDROID_HOME=<sdk> sh tools/mctest/build.sh`) lists the decoders and
  their profiles, and decodes clips to byte buffers or a SurfaceTexture.
  - On the head unit, as the ADB shell user, from a folder `DIR` holding `mctest.jar` and an
    empty `dalvik-cache`: `ANDROID_DATA=DIR CLASSPATH=DIR/mctest.jar app_process /system/bin
    mctest.Main caps` lists the decoders; `... mctest.Main decode CODEC CLIP W H buffer|surface
    format|buffer|aa DUMP_INDEX DUMP_FILE SECONDS` decodes a clip and saves one frame.
  - With `LD_LIBRARY_PATH=DIR` and a patched `libstagefright.so` in `DIR`, the MediaCodec change
    can be tried in that process before the package holds it.
  - `python3 -I tools/mctest/check.py` compares the saved frame with the same frame decoded on
    the host.

The stock libraries come from the head unit and are not in this repository.

`third_party/lpatch` is from HMG Leafia Plus (GPL-3.0); see its README.

## License

GPL-3.0 (`LICENSE`), as `third_party/lpatch`, which the package runs.
