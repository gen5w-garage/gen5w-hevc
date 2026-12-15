# lpatch

From [HMG Leafia Plus](https://github.com/VysseCodes/HMG-Leafia-Plus) (`tools/lpatch/`, `tools/mkdelta.py`, commit `08f4436`), GPL-3.0 (`LICENSE`). Copied unmodified.

- `lpatch`: the static ARM binary that runs on the head unit (md5 `be4a186a1c92d0d82e50040a496b753f`, the same file Leafia v1.0.5 ships). `build.sh` rebuilds it from `lpatch.c`.
- `mkdelta.py`: makes the `.lpd` deltas on the dev machine (needs `bsdiff4`).

The media.hevc package uses `lpatch delta` to rebuild its three libraries on the head unit from the unit's own stock files, so the package carries no vendor binaries. Copied here from the gen5w Evergreen fork's `ev/third_party/lpatch`.
