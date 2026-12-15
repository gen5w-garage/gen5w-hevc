# Safe-mode stick

A USB stick that turns NEMESIS LivePatch safe mode on and restarts the head unit. The next start
is stock: every LivePatch package's patches are off, and the packages stay installed. For a head
unit whose Android doesn't come up after a LivePatch package (such as `media.hevc`) was installed.

LivePatch also turns safe mode on by itself: at the 4th framework start within one boot, or at a
boot that follows two boots in a row where Android never came up. The stick is for not waiting
that long.

## Making it

Copy the three files to the root of a FAT32 or exFAT stick:

- `NEMESIS.data`: tells NEMESIS's USB Handler to run `NEMESIS.sh`.
- `NEMESIS.sh`: the script.
- `NEMESIS.emergency`: an empty file. With it, the Handler runs the script without asking when
  Android is down; without it, the stick waits for Android.

## Using it

1. Insert the stick with the head unit on. When Android is up, the Handler asks first.
   When Android is down, NEMESIS mounts the stick itself once Android has been down for about
   20 s and Android's system process (system_server) isn't running, as when zygote never starts
   or keeps crashing; then it runs the script without asking. If Android hangs with that process
   still running, NEMESIS doesn't mount the stick: the stick works then only if Android's own
   storage service mounts it. Otherwise LivePatch's own safe mode is the way back (above).
2. The script turns safe mode on and restarts the head unit. If safe mode is already on, it does
   nothing.
3. Remove the stick once the unit has restarted.
4. Fix or uninstall the package at fault (the NEMESIS Manager's Uninstall button), then turn safe
   mode off: `nemesis livepatch safe off` (as root), and restart.

The script logs to `safe-mode-stick.log` on the stick and in `/data/nemesis/logs/`.
