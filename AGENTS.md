# AGENTS.md — Llamora

Guidance for contributors and AI agents working in this repository. It describes
what this project is, how images are built, and how to customize them. The
authoritative source of truth is the code in this repo — if you spot drift
between this file and the actual files here, trust the **code** and update this
file.

## What this project is

This repository builds a **mutable (traditional `dnf`-based) Fedora-based
distro** with an agentic layer on top. The stack, from bottom to top, is:

1. A KIWI NG-built Fedora base image (KDE Plasma desktop, slimmed live ISO).
2. [llama.cpp](https://github.com/ggml-org/llama.cpp) running as a **systemd
   service** (`llama-server`) exposing an HTTP inference API on `127.0.0.1:9931`.
3. [pi-agent](https://github.com/earendil-works/pi-coding-agent) as the interface
   to `llama.cpp`.
4. A **custom KDE Plasma widget** (ksystemstats plugin) as the GUI for the
   local inference stack.

The base is a normal, fully-updatable Fedora image: it ships standard
`/etc/yum.repos.d/` files pointing at Fedora's official mirrors, so after
installation users run `sudo dnf upgrade` and receive updates straight from
Fedora's infrastructure — no custom update server is hosted.

**Important split:** the runtime half of the agentic stack (llama-server unit +
sysconfig, launcher, model-populate, pi-config-sync, API-key generator,
ksystemstats plugin, kwin-bridge, desktop shortcuts, snapper/zswap setup) does
**not** live in this repo. It is packaged by the companion
[`llamora-base`](https://github.com/BeefAndPoultry/llamora-base) RPM repo
(as of llamora-base 0.1.1; see its `AGENTS.md`). This repo only builds the
ISO and installs the **real llamora-base RPM from Copr** during the image
build, so the runtime pieces arrive via the normal `dnf` upgrade path.

## How ISOs are built

This repo follows the upstream
[fedora-kiwi-descriptions](https://forge.fedoraproject.org/releng/kiwi-descriptions)
layout and uses **KIWI NG** to build images. KIWI NG runs reliably inside
containers — it does **not** require hardware KVM or SELinux workarounds, which
is why Fedora's own Spin/Edition builds migrated to it (the older
`livemedia-creator` breaks frequently inside containers).

### Build environment

- ISOs are built and expected to run on the latest stable release of Fedora Linux.
- Install build dependencies:

  ```bash
  sudo dnf --assumeyes install kiwi kiwi-systemdeps distribution-gpg-keys git
  ```

- Build an image with the wrapper script (substitute `<image_type>` and
  `<image_profile>` from [`VARIANTS.md`](VARIANTS.md)):

  ```bash
  sudo ./kiwi-build \
      --kiwi-file=Llamora.kiwi \
      --image-type=<image_type> \
      --image-profile=<image_profile> \
      --image-release=0 \
      --output-dir=./outdir
  ```

- The agentic live ISO profile is **`Llamora-Live`**, defined in
  [`teams/agentic-kde.xml`](teams/agentic-kde.xml):

  ```bash
  sudo ./kiwi-build --kiwi-file=Llamora.kiwi --image-type=iso \
      --image-profile=Llamora-Live --image-release=0 --output-dir=./outdir
  ```

### CI / GitHub Actions

GitHub runners run Ubuntu, so the build launches a **privileged**
`fedora:latest` container (KIWI needs loop devices and must build the squashfs
filesystem). The workflow lives in `.github/workflows/build.yml`.

It also runs a lightweight **config integrity** job (`validate-config`, no
privileged container needed) before the ISO build:

```bash
sudo apt-get update && sudo apt-get install -y python3-yaml
python3 scripts/check_file_integrity.py
```

[`scripts/check_file_integrity.py`](scripts/check_file_integrity.py) walks the
repo and confirms every configuration file is well-formed — XML/KIWI
(`.xml`, `.kiwi`) with the standard library, YAML (`.yaml`, `.yml`, `.fmf`)
with PyYAML, and TOML (`.toml`) with `tomllib`. Folders whose contents are a
single, extension-agnostic format are validated against that format no matter
the file name: today only the `tmt/` folder, where every FMF definition is
YAML even when a file is named e.g. `tiny-disk.xml`. It exits non-zero on any
parse error, so a corrupted or half-edited config fails CI before a broken
ISO is ever built. The `build-iso` job declares `needs: validate-config`, so it
waits for that job and GitHub Actions skips it automatically if
`validate-config` fails.

The `build-iso` job then:

1. Builds the **dummy** `llamora-base` RPM from [`dummy.spec`](dummy.spec)
   (version `0.0.1`, no files, no scripts) with `rpmbuild -bb` and drops it at
   `root/llamora-base-dummy.rpm` so KIWI copies it into the image.
2. Runs `./kiwi-build` (see profile above).
3. Verifies the ISO is < 2 GB and fails the job if not.
4. Verifies required packages (e.g. `iwlwifi-mld-firmware`) are in the
   generated `*.packages` manifest.
5. Boots the ISO in QEMU (UEFI, serial console) and fails on `[FAILED]`
   systemd units or a boot that never reaches the graphical target.
6. Splits the ISO into ≤1.95 GB zip parts **only if** it exceeds 2 GB, and
   uploads everything to a GitHub Release via `softprops/action-gh-release@v3`.

Note on the release gate: the `if: github.event_name == 'push'` condition on the
"Upload to GitHub Releases" step is **commented out** in `build.yml`, so a
release is currently created for pull requests and pushes alike. Non-`main`
pushes and PR builds are marked `prerelease: true`. Re-enabling the gate means
uncommenting that line.

## Repository structure

```text
├── Llamora.kiwi            # Root image description; pulls in components + teams
├── config.sh              # Runs inside the image chroot after overlaying root/
├── kiwi-build             # Wrapper that calls `kiwi-ng` correctly
├── dummy.spec             # Dummy llamora-base RPM (0.0.1 placeholder) — see below
├── components/
│   ├── common.xml         # Upstream base/hardware profiles (BaseCommon, HardwareCommon)
│   └── agentic.xml        # Agentic live profiles (HardwareMinimal, LiveInstallMinimal,
│                          #   NetworkExtras, AgenticCommon, DesktopCommonMinimal) + ISO type
├── teams/
│   └── agentic-kde.xml    # Llamora-Live profile: KDE spin packages, trims, sensor stack
├── repositories/          # RPM repositories (mirrors, RPM Fusion, COPRs)
├── root/                  # Overlay directory; files copied verbatim into the image
│   ├── etc/fstab.script
│   ├── etc/hostname
│   ├── etc/anaconda/conf.d/99-agentic.conf    # Anaconda btrfs scheme + partitioning
│   ├── etc/dracut.conf.d/99-erofs.conf
│   ├── etc/skel/.config/kwinrulesrc           # Removed by the anaconda post-script
│   ├── etc/xdg/PlasmaDiscoverUpdates          # Automatic/immediate updates system-wide
│   ├── usr/bin/preinstall.sh         # Internet-gated live-installer wrapper (see below)
│   ├── usr/lib/fedora-release       # Release branding: "Llamora Linux release 45"
│   ├── usr/lib/os-release           # Release branding: full Llamora os-release
│   ├── usr/lib/system-release-cpe   # Release branding: cpe:/o:llamora:llamora:45
│   └── usr/share/anaconda/post-scripts/agentic.ks
├── scripts/               # Config integrity checker + KIWI format generators
├── tmt/                   # Upstream tmt plans (mostly inherited, not agentic-specific)
├── Makefile               # e.g. `make generate-zuul-config`
└── VARIANTS.md            # Supported image types/profiles
```

## The dummy → real llamora-base handoff

The image ships a **dummy** `llamora-base` RPM built from
[`dummy.spec`](dummy.spec) — version `0.0.1`, empty `%files`, no scripts. Its
only job is to occupy the package name so that the first `dnf upgrade` (which
runs during the anaconda post-install) replaces it with the **real**
`llamora-base` from the Copr repo
`beefandpoultry/llamora-base`.

The wiring lives in [`config.sh`](config.sh) (tail of the script, which runs
inside the chroot):

```bash
dnf install -y dnf-plugins-core dnf5-plugins
# install dummy rpm for llamora-base
dnf install --nogpgcheck -y /llamora-base-dummy.rpm
rm -rf /llamora-base-dummy.rpm
dnf copr enable -y beefandpoultry/llamora-base
dnf clean all
```

It also installs the RPM Fusion release RPMs, appends
`%include /usr/share/anaconda/post-scripts/agentic.ks` to anaconda's
`interactive-defaults.ks` (so installed systems run the same post-install
upgrade), and logs the 100 largest packages to `/var/log/largest-packages.txt`.

Consequences for contributors:

- Anything the agentic layer needs at runtime (llama-server, pi config sync,
  plugins, scripts) belongs in the **llamora-base** repo, not here. Changes to
  the ISO alone should not touch those.
- If you need a different dummy version or extra placeholder packages, edit
  `dummy.spec` — but keep it empty and scriptless.
- The dummy RPM is version-pinned at `0.0.1`; the real RPM from Copr is always
  newer, which is what makes the upgrade replace it.

## Customizing an image

There are two main areas to customize, both committed via the PR workflow:

### 1. Package lists

Edit the package XML — [`teams/agentic-kde.xml`](teams/agentic-kde.xml) (the
`Llamora-Live` profile: KDE spin packages and the agentic trims) and, where
relevant, [`components/agentic.xml`](components/agentic.xml) (shared live-image
profiles) or `Llamora.kiwi`'s `<packages type="image">` block — to add or remove
RPM packages, group packages, and third-party repositories (RPM Fusion or
COPRs). To pull llama.cpp into the image:

```xml
<package name="llama-cpp"/>
```

For GPU-accelerated Vulkan builds, add a COPR repository instead of the default
CPU-focused package:

```xml
<repository type="rpm-md">https://copr.fedorainfracloud.org/coprs/sneed/llama-cpp-vulkan/repo/</repository>
```

Note: the heavy `Requires` of the real `llamora-base` RPM (GPU firmware,
wireless firmware, printing, media apps, `plasma-systemmonitor`, …) are pulled
in **at first upgrade**, not baked into the ISO. The ISO itself stays slim.

### 2. System configs and scripts

- Place custom files (dotfiles, `/etc` tweaks) under `root/`; KIWI copies them
  into the image verbatim before running `config.sh`.
- Add post-install shell commands to `config.sh`, which runs inside the image
  chroot after `root/` is overlaid.
- System-wide KDE defaults land in `/etc/xdg/` under `root/` because KDE reads
  that path as the base layer of its KConfig cascade before any user's
  `~/.config/`. [`root/etc/xdg/PlasmaDiscoverUpdates`](root/etc/xdg/PlasmaDiscoverUpdates)
  ships with automatic, immediate updates system-wide (issue #45):
  `UseUnattendedUpdates=true` and `UseOfflineUpdates=false`, so the Software
  Update KCM defaults to *Automatically* / *Immediately* instead of the
  manual/offline defaults. A user can still override it in
  `~/.config/PlasmaDiscoverUpdates`.
- [`root/etc/anaconda/conf.d/99-agentic.conf`](root/etc/anaconda/conf.d/99-agentic.conf)
  preselects the btrfs partitioning scheme (including a `/swap` subvolume used
  by llamora-base's zswap setup); `root/etc/fstab.script` and
  `root/etc/dracut.conf.d/99-erofs.conf` tune the live filesystem.
- Release branding: `root/usr/lib/os-release`, `root/usr/lib/fedora-release`,
  and `root/usr/lib/system-release-cpe` carry the Llamora identity into the ISO
  (the overlay runs after package installation, so they win over
  `fedora-release-common`).
- [`root/usr/bin/preinstall.sh`](root/usr/bin/preinstall.sh) is the live
  installer's internet-connection gate; `config.sh` installs it as
  `/usr/bin/liveinst` on Live profiles. See *The live installer's
  connectivity gate* under [The agentic stack in detail](#the-agentic-stack-in-detail)
  for how it works before editing it.

## The agentic stack in detail

The full runtime stack is documented in the **llamora-base** repo's
`AGENTS.md`. What lives in *this* repo is the ISO-side glue: the live
installer's connectivity gate, the anaconda post-install, and the
PlasmaDiscover defaults.

### The live installer's connectivity gate — `preinstall.sh`

The live ISO's installer is gated on an internet connection, because the
first thing an installed system does is replace the dummy `llamora-base`
RPM with the real one from Copr (see above) — which is impossible offline.

At image build time, [`config.sh`](config.sh) swaps the entry point for Live
profiles only: the real installer is renamed `/usr/bin/liveinst` →
`/usr/bin/liveinst.real`, and [`root/usr/bin/preinstall.sh`](root/usr/bin/preinstall.sh)
moves into its place as `/usr/bin/liveinst` (mode 0755). So every path that
launches the installer — the KDE kickoff favorite, the autostart entry,
whatever — transparently goes through the gate.

At runtime, `preinstall.sh`:

1. **Single-instance lock**: takes a non-blocking `flock` on
   `/tmp/llamora-preinstall.lock` (held on an open fd, so it is released
   automatically even if the script is killed). A second instance — e.g. the
   installer icon clicked twice — exits silently instead of stacking dialogs.
2. **Connectivity dialog**: shows the dialog *immediately* (waiting silently
   first is awkward), then loops `dnf -q check-upgrade --refresh` every 2 s
   until it succeeds. Exit codes 0 (nothing to do) and 100 (updates
   available) both count as "connected"; anything else means no network.
   The dialog is a buttonless zenity progress window driven through a FIFO
   (`--no-cancel --auto-close`), so it closes itself the moment connectivity
   is confirmed; if the user Alt+F4s it, the loop notices via `kill -0` and
   re-shows it.
3. **Splash progress for the real installer**: once online, it closes the
   connectivity dialog and launches `/usr/bin/liveinst.real`, piping its
   output through a log parser that maps known lines to progress percentages:
   "Starting installer, one moment..." → 30%, anaconda's startup banner
   ("anaconda <version> ... started.") → 45%, its log-files note
   ("installation log files are stored in /tmp ...") → 65%, and the webui
   installer's browser/threads lines ("Default browser set in ...",
   "Using default browser ...", "Waiting for all threads to finish...") →
   80%, after which the dialog is killed 3 s later since the installer goes
   quiet while loading. Line matching is case-insensitive, so the webui
   helper's "No default browser set in anaconda.conf ..." fallback matches
   too. All installer arguments are passed through unchanged.

Note the dialog plumbing detail: the FIFO's write end is held open on fd 3 so
zenity never sees EOF, and percentages are written to that fd to update the
bar. `/tmp` (not `/run`) is used for the lock and FIFO because the script
runs unprivileged on the live image.

The `agentic.ks` anaconda post-script (installed via the `%include` appended in
`config.sh`) runs the `dnf upgrade` during the installer's post-install phase —
this is where the dummy `llamora-base` is replaced by the **real** RPM from
Copr, whose `%post` then performs the first-time setup (snapper, zswap, API
key, llama-server enablement, pi config sync, desktop shortcuts — see
llamora-base's `AGENTS.md`).

### Where the llama-server pieces live (llamora-base)

For reference, the pieces contributors used to find in this repo now live in
the **llamora-base** repo and are installed by its RPM:

- `llama-server.service` + `/etc/sysconfig/llama-server` (host `127.0.0.1`,
  port **9931**, `LLAMA_PRESET=/var/lib/llamora/models.ini`,
  `LLAMA_ARGS="--metrics --slots --models-max 1"`; `DynamicUser=yes`,
  `CacheDirectory=llama-server`, `Nice=19`).
- `llama-cpp-launcher.sh` — refuses to start without a populated
  `models.ini`, adds `--api-key-file /etc/llama-cpp/apikey` when the key
  exists, and `exec`s `llama-server` on loopback.
- `llama-cpp-populate-models.py` — picks a model tier from detected RAM/VRAM
  (with `/etc/llamora/models-override.conf` overrides) and writes
  `/var/lib/llamora/models.ini`; run as the service's `ExecStartPre` (as root,
  via `+`).
- `pi-config-sync.py` — writes `~/.pi/agent/{auth,models,settings}.json` from
  the apikey + sysconfig + models.ini; run as root via `ExecStartPre=+` and
  re-run per KDE login via the `/etc/profile.d/llamora-on-login.sh` hook.
- `generate_key.py` — the API key generator, installed to
  `/usr/libexec/llamora/generate_key.py`; the key lands in
  `/etc/llama-cpp/apikey` (world-readable; the server binds loopback only).
- The `ksystemstats` native sensor plugin
  (`plugins/ksystemstats-llamacpp/`, built by llamora-base's spec via CMake
  into `/usr/lib64/qt6/plugins/ksystemstats/`) plus its
  `llama-monitor.page` skeleton.
- `kwin-bridge` (KWin/Script, llamora-base#4) — installed to
  `/usr/share/kwin-scripts/kwin-bridge/` but **opt-in** via
  `install-kwin-bridge.sh`; never auto-enabled.

## Keeping the ISO under 2 GB

GitHub Releases caps uploads at 2 GB per file. A default Fedora KDE live ISO
exceeds this (≈2.5+ GB), so:

- The `Llamora-Live` profile trims heavy default apps from the KDE spin
  (see the `<ignore>`/package list in [`teams/agentic-kde.xml`](teams/agentic-kde.xml))
  and uses `generic-logos`.
- `config.sh` removes a large share of `/usr/share`, `/usr/bin` and friends in
  the chroot (see the long `find … -exec rm -rf` block), and `dnf clean all`
  strips metadata so it doesn't add 100+ MB to the squashfs.
- The CI **fails the build** if the ISO reaches 2 GB (`Verify ISO file size`
  step), and otherwise splits it into ≤1.95 GB zip parts only when needed
  (`Zip ISO into <2GB parts` step).
- Note: several apps stripped from the ISO (`dragon`, `elisa-player`,
  `hplip`, `gwenview`, `plasma-discover-offline-updates`, …) are pulled back in
  by the real `llamora-base` RPM's `Requires` at first upgrade — that is by
  design (ISO small, installed system complete), but be aware of the tension
  when changing either list.

## Contribution workflow

- All changes are made via the **PR workflow** — never by committing directly to
  `main` or a release branch.
- Keep each PR focused on a single concern.
- When adding or removing a Zuul CI plan, regenerate the config:

  ```bash
  make generate-zuul-config
  ```

- Before pushing, run the same integrity check CI uses:

  ```bash
  python3 scripts/check_file_integrity.py
  ```

## References

- KIWI NG documentation: https://osinside.github.io/kiwi/
- Upstream image descriptions: t2linux/fedora-kiwi-descriptions
- Fedora package for llama.cpp: packages.fedoraproject.org/pkgs/llama-cpp/
- Remix branding rules: Fedora Remix documentation
- llamora-base RPM repo (runtime stack): https://github.com/BeefAndPoultry/llamora-base