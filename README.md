# ubuntu-headless-imager

Flash a ready-to-boot Ubuntu server onto an external SSD/USB disk **from a Mac**,
for a machine that has no display — no GPU, no monitor, no KVM. Power it on and
SSH in.

It also refuses to flash a drive that lies about accepting writes, which is the
failure that motivated most of this repo.

```sh
cp config.example.sh config.sh && $EDITOR config.sh

bin/fetch-image.sh                  # download + checksum + QCOW2 -> raw
bin/build-seed.sh                   # render cloud-init seed from config.sh
sudo bin/verify-disk.sh disk4       # ALWAYS run this before flashing
sudo bin/flash.sh disk4
diskutil eject disk4
```

```mermaid
flowchart TD
  A["bin/fetch-image.sh<br/><i>download · SHA256 · QCOW2→raw</i>"] --> B["bin/build-seed.sh<br/><i>render CIDATA from config.sh</i>"]
  B --> C{"bin/verify-disk.sh<br/><b>does the drive actually keep writes?</b>"}
  C -->|PASS| D["bin/flash.sh<br/><i>image · relocate GPT · add CIDATA</i>"]
  C -->|FAIL| E["bin/capacity-test.sh<br/><i>counterfeit? bridge LBA limit?<br/>or a dying drive</i>"]
  E --> F(["swap enclosure or bin the drive<br/><b>do not flash it</b>"])
  D --> G(["eject → boot → ssh user@dhcp-address"])

  style C stroke-width:3px
  style F stroke-dasharray: 4 4
```

`verify-disk.sh` is a gate rather than a suggestion. A drive that fails it will
still flash without any error and simply never boot.

## Why a cloud image, not the installer ISO

On a Raspberry Pi you `dd` an image and you're done, because one image targets
one known board. x86 ships a live **installer** ISO instead — flash that to a
disk and you get the installer, not an installed system, and driving it needs a
display.

Ubuntu **cloud images** are the x86 equivalent of the Pi flow: an
already-installed system you flash directly. They're hybrid-boot (they carry
both a BIOS-boot and an EFI System partition), so they boot on legacy BIOS and
UEFI with nobody there to choose. First-boot configuration comes from
[cloud-init's NoCloud datasource](https://cloudinit.readthedocs.io/en/latest/reference/datasources/nocloud.html):
a small FAT32 partition labelled `CIDATA` holding `user-data`, `meta-data` and
`network-config`.

`CIDATA` is written at the **end** of the disk so the root filesystem can expand
into the free space on first boot instead of being fenced in behind the seed.

## What ends up on the disk

```mermaid
flowchart LR
  subgraph disk["Target disk — low addresses to high"]
    direction LR
    P1["<b>Cloud image partitions</b><br/>BIOS-boot · EFI System · root"]
    P2["<b>Free space</b><br/>root expands into this<br/>on first boot (growpart)"]
    P3["<b>CIDATA</b><br/>64 MiB FAT32<br/>cloud-init seed"]
    P1 --- P2 --- P3
  end
```

`CIDATA` sits at the far end deliberately. Put it immediately after the image
and it fences the root filesystem in, so the disk can never grow past the size
of the original image.

The seed creates your user with passwordless sudo and your SSH key, disables
password authentication, installs `openssh-server`, sets the timezone, and
brings up **DHCP on every interface** by glob (`en*`, `eth*`). The NIC name on
an unknown board isn't predictable, and a static IP baked into an image is a
good way to end up with a machine you can't reach. Pin the address with a
DHCP reservation on your router instead.

---

# The parts that will bite you

Each of these cost real debugging time. They're the reason this repo exists.

## 1. `/dev/rdiskN` fails with "Resource busy" — write to `/dev/diskN` instead

macOS refuses raw whole-disk writes whenever partition children are published —
**even as root, with Full Disk Access granted, with nothing mounted**, and with
`lsof` clean and IOKit reporting `Writable=Yes, Open=No`. Force-unmounting does
not clear it, and `diskutil eraseDisk` / `partitionDisk` fail the same way
(error `-69825`).

Write to the **buffered** node `/dev/diskN`. It's slower and it works. Every
script here does this.

## 2. Full Disk Access must be granted to the *terminal app*, not to the tool

Grant it to the actual parent process — iTerm, Terminal, VS Code — which you can
find by walking `ps -o ppid=`. It only takes effect after that app is **fully
quit and reopened**; re-running the command is not enough.

`osascript ... with administrator privileges` does **not** inherit the grant.
Run `sudo` directly in the terminal.

## 3. A readback through the buffered device can be a lie

Write to `/dev/diskN`, read back from `/dev/diskN`, compare — and it can pass
while the data never reached the platter, because macOS's unified buffer cache
served the read from RAM. That turns a *dying drive* into a green tick.

Read back through the **raw** node `/dev/rdiskN`, which bypasses the cache, and
call `purge` between write and read. So: **buffered write, raw readback.**

```mermaid
flowchart TD
  DD["dd write"] -->|"the only path that works"| BUF["/dev/diskN<br/><i>buffered node</i>"]
  DD -.->|"<b>Resource busy</b><br/>even as root, nothing mounted"| RAWW["/dev/rdiskN<br/><i>raw node</i>"]

  BUF --> CACHE["macOS unified buffer cache<br/><i>(RAM)</i>"]
  CACHE --> MEDIA[("physical media")]

  CACHE -.->|"② read via /dev/diskN<br/><b>served from RAM — FALSE PASS</b><br/>passes even on a dead drive"| BADR(["verdict: PASS ✗ meaningless"])
  MEDIA -->|"③ purge, then read via /dev/rdiskN<br/><b>actually touches the platter</b>"| GOODR(["verdict: trustworthy"])

  style BADR stroke-dasharray: 4 4
```

The dashed paths are the two traps: writes cannot use the raw node, and reads
must not use the buffered one.

## 4. Failing drives don't report errors — they ACK and discard

`dd` reports success at full speed, the flash "works", the machine won't boot.
Always write a pattern and read it back. Signatures:

| What you see | What it means |
|---|---|
| Readback at offset A contains offset B's pattern | **Counterfeit capacity** — addresses wrap. Bin it. |
| Passes below 131072 MiB, fails above | **28-bit LBA limit in the USB-SATA bridge.** Enclosure fault — the drive is probably fine. Swap the enclosure. |
| Fails at every offset, original data intact | Drive is **discarding writes** — usually firmware read-only mode from NAND wear. Unrecoverable. |
| Writes crawl (bytes/sec) and truncate | Controller stuck in timeout/retry. Drive is dying. |
| One isolated offset fails, neighbours clean, not reproducible | Transient glitch. Retest before condemning it. |

**A drive in firmware read-only mode cannot be "wiped clean" to fix it.** A wipe
is itself a write. No tool on any OS gets around this.

## 5. On Ubuntu 26.04+, `dd` is uutils — and `iflag=direct` is broken

Ubuntu 26.04 ships **uutils (Rust) coreutils** as `dd`, not GNU. Its
`iflag=direct` fails with `dd: IO error: Invalid input` on *any* direct read, at
any block size, **on a perfectly healthy disk** — which looks exactly like a
dead drive.

Also, drives reporting `doesn't support DPO or FUA` don't guarantee persistence
from `oflag=direct` alone. Without `conv=fdatasync` we measured **2.8 GB/s on a
5400 rpm SATA HDD** — above the SATA link ceiling, so obviously not real I/O.

If you're verifying disks *on* such a host: write with `conv=fdatasync`, then
`sync; echo 3 > /proc/sys/vm/drop_caches`, then read back **buffered**.

> An impossible number is a tooling bug, not a discovery. Check the measurement
> before concluding anything about the hardware.

## 6. The backup GPT lands mid-disk

The image is smaller than the target, so its backup GPT header sits wherever the
image ended — not at the end of the disk. Until it's relocated (`sgdisk -e`),
partition operations get refused. `flash.sh` handles this before adding `CIDATA`.

---

## Requirements

macOS, plus:

```sh
brew install gptfdisk qemu     # sgdisk, qemu-img
brew install bats-core shellcheck   # tests only
```

## Safety

Every destructive script refuses to run unless it is under `sudo`, the target
is a bare `diskN` identifier (not `/dev/...`, not `rdiskN`, not a `diskNsM`
partition), the target is **not `disk0`**, and `diskutil` reports it as
**External** — failing closed if it can't tell. `wipe.sh` additionally makes you
retype the identifier.

These guards are covered by tests that assert no destructive tool is invoked
when a guard fails.

## Tests

```sh
bats test/
```

41 tests, no hardware required — `diskutil`/`sgdisk`/`dd` are mocked. Covers the
seed rendering (including that it refuses an empty, malformed, or accidentally
**private** key), the disk-identifier and external-only guards, the sector
arithmetic, and a `shellcheck` pass over every script.

## Scripts

| Script | Purpose |
|---|---|
| `bin/fetch-image.sh` | Download cloud image, verify SHA256, convert to raw |
| `bin/build-seed.sh` | Render `CIDATA` seed from `config.sh` |
| `bin/verify-disk.sh` | Write/readback health check — **run before flashing** |
| `bin/capacity-test.sh` | Multi-offset: counterfeit capacity, bridge LBA limits |
| `bin/flash.sh` | Write image + seed, relocate GPT, add `CIDATA` |
| `bin/wipe.sh` | Destroy GPT + protective MBR, zero both ends |

## Licence

MIT — see [LICENSE](LICENSE).
