# postmarketOS build for Xiaomi Redmi 4/4X (`santoni`)

## Build target

The current upstream port no longer uses standalone `device-xiaomi-santoni`
and `linux-xiaomi-santoni` packages. Santoni is covered by the generic
Qualcomm MSM89x7 device package (`device-qcom-msm89x7`) and its shared
mainline kernel (`linux-postmarketos-qcom-msm89x7`). The workflow checks
that the device package selects the LK2ND MSM8952 subpackage, that the
initramfs includes Santoni panel modules, and that the selected kernel source
contains and builds `msm8940-xiaomi-santoni.dtb`.

## Before running

A repository maintainer must add a dedicated GitHub Actions repository secret
named `PMOS_IMAGE_PASSWORD` under **Settings → Secrets and variables →
Actions**. It must be a unique, randomly generated 20–128 character URL-safe password
using letters, numbers, underscores or hyphens. Do not use a personal, reused, or important password. The password
is required by current pmbootstrap for a non-interactive installation; it is
never accepted as a workflow input. The build masks it in Actions output and
redacts it from uploaded text logs. Save the password securely: the installed
image's normal account is `user`, and this is its initial login password.

If you cannot manage repository Actions secrets, a repository administrator
or maintainer with that permission must add it before the build can proceed.

## Run a build

Open **Actions → Build postmarketOS for santoni → Run workflow**. The inputs
select refs from the official Nura pmbootstrap and pmaports GitLab repositories.
Both default to `main`; resolved commit SHAs are recorded. The workflow
pins the selected pmaports snapshot locally for pmbootstrap channel setup, so
initialization does not silently switch the build to a different source
revision.

The job uses a standard GitHub-hosted `ubuntu-24.04` runner. It records
actual CPU, RAM, swap, and disk availability and stops if fewer than 4 CPUs,
8 GiB available RAM, or 6 GiB free disk are present. It checks GitLab and Alpine
HTTPS access, validates the current generic device/kernel packages, checks the
exact Santoni DTB against the kernel source tag, and verifies the actual
pmbootstrap CLI before invoking it.

The workflow initializes the CLI-only UI, builds separate boot and root
images without full-disk encryption, and exports the boot partition and root
filesystem. It checks that the boot filesystem contains the packaged
`/lk2nd.img`, `/extlinux/extlinux.conf`, and
`/dtbs/qcom/msm8940-xiaomi-santoni.dtb`. It produces SHA256 checksums, build
logs, runner and upstream inspection details, and a report. Failed runs also upload
diagnostics when artifact upload is available.

## Safety and limitations

The workflow only builds and exports files. It does not invoke fastboot,
access a connected phone, flash, or modify Android partitions. Do not flash an
artifact just because the build completed: this workflow can verify package
presence, expected image files, file identification, and checksums, but it
does not boot-test the image on Santoni. No prebuilt image is included in this
repository.
