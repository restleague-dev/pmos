# postmarketOS build for Xiaomi Redmi 4/4X (`santoni`)

This repository builds a postmarketOS image for Santoni on a standard
GitHub-hosted `ubuntu-24.04` runner. The workflow only builds and exports
images. It never uses fastboot, accesses a connected phone, unlocks a
bootloader, or flashes a device.

## Device support assessment

These are separate claims and should not be conflated:

1. **Generic Qualcomm support:** the workflow requires the pinned pmaports
   snapshot to contain the `device-qcom-msm89x7` and
   `linux-postmarketos-qcom-msm89x7` aarch64 packages, their expected
   dependency, and a Qualcomm-enabled kernel config.
2. **Santoni kernel support:** kernel source tag `v7.1.3-r1` was inspected at
   commit `50f9719b10cef792432485b0139fbcb913316e07`. It contains
   `msm8940-xiaomi-santoni.dts`, a matching DTB target, an EDT FT5x06
   touchscreen node, and Santoni-specific HX8394F/ILI9881C panel drivers.
   The workflow checks the exact kernel source tag selected by the pinned
   pmaports APKBUILD and the associated aarch64 config/module list before
   building.
3. **Plausible boot configuration:** LK2ND source commit
   `b1a546b4eb3d2ad21c7f0121cb88fce62e11e078` lists Redmi 4X/Santoni under
   `lk2nd-msm8952` and includes a Santoni-specific device tree with panel
   detection. The expected boot layout is an ext2 partition containing
   `lk2nd.img`, `/extlinux/extlinux.conf`, and the Santoni DTB, with an ext4
   aarch64 root filesystem. The build validates these files and the pinned
   device package dependencies. **This is not evidence that the combined
   image boots on hardware.**

The display has multiple panel variants. LK2ND's device tree describes
HX8394F BOE and two ILI9881C variants so it can select the panel-compatible
string passed to Linux. Kernel-config and initramfs-module checks require all
three Santoni display drivers; the kernel config separately requires the EDT
FT5x06 touchscreen driver. Other
hardware such as Wi-Fi, camera, cellular, suspend, and battery behavior is not
certified by these checks.

The pinned pmaports definitions and current pmbootstrap source were not
downloadable from this implementation environment because
`gitlab.nura.eco` did not resolve there. Therefore no claim is made here about
the current pmaports package contents or the exact pmbootstrap commit. The
workflow requires explicit commit SHAs, records them in its report, inspects
the checked-out definitions, and fails before building if they do not match
the required Santoni configuration.

## Before running

The installed image's normal account is `user`. Add a unique, random
20–128-character password as the GitHub Actions repository secret
`PMOS_IMAGE_PASSWORD`; use only letters, digits, underscores, and hyphens.
Do not use a personal or reused password. The workflow masks it and redacts it
from uploaded text logs. It is not accepted as a workflow input or included in
artifacts.

Adding or changing a repository Actions secret requires a repository
administrator or maintainer with secret-management permission. If you do not
have that permission, a maintainer must add it before the workflow can build.

## Run a reproducible build

Get full commit SHAs from the official Nura repositories:

```sh
git ls-remote https://gitlab.nura.eco/ersa/pmbootstrap.git refs/heads/main
git ls-remote https://gitlab.nura.eco/nura/pmaports.git refs/heads/main
```

In **Actions → Build postmarketOS for santoni → Run workflow**, enter those
full SHAs in `pmbootstrap_commit` and `pmaports_commit`. Branches and tags are
rejected. The selected pmaports commit is pinned locally during initialization
so pmbootstrap cannot silently switch it to a moving channel branch.

The job records CPU, available memory, swap, and disk, and stops if the
standard runner has fewer than 4 CPUs, 8 GiB available memory, or 6 GiB free
disk. It then validates the source commits and device/kernel package
definitions, checks the kernel DTS/DTB and device-specific config, prepares
pmbootstrap, builds separate boot and root images with ext4 root and no
full-disk encryption, exports the artifacts, and verifies the image contents.

`scripts/pmbootstrap_init.py` preconfigures supported settings and answers only
known pmbootstrap prompts. It does not rely on prompt order or `--assume-yes`
for `init`; confirmations and free-form questions have explicit answers.
Prompts are read incrementally from a PTY, with a timeout and exit-code
propagation. An unknown or rejected prompt fails the build with a diagnostic.
Run its mocked tests locally with:

```sh
bash -n scripts/build-santoni-pmos.sh
python3 -m py_compile scripts/*.py tests/*.py
python3 -m unittest discover -s tests -v
```

## Results and limitations

Successful and failed runs upload the generated `build-report.md`, upstream
inspection, pmbootstrap/build logs, image evidence, exported artifacts, and
SHA256 checksums when artifact upload is available. It also records the
installed device/kernel package versions and the package inventory extracted
from the root filesystem. The report distinguishes
generic platform support, Santoni-specific kernel/hardware evidence, and boot
configuration checks. Image checks confirm formats, rootfs architecture, and
required boot files only. **No image should be described as bootable without a
successful test on Santoni hardware.**

This workflow has not been run end-to-end in this environment. It requires the
Actions secret above and network access to the pinned Nura GitLab commits and
Alpine package repositories. It also cannot establish the behavior of hardware
that is not covered by the device tree/config checks or perform a physical
boot test. The Nura edge binary repositories and GitHub runner image are
rolling inputs, so pinning pmbootstrap and pmaports commits does not guarantee
a bit-for-bit reproducible image. The report records package versions and
checksums; a hermetic rebuild would additionally require immutable binary
repository snapshots or rebuilding every dependency from pinned source.
