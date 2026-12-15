# postmarketOS build for Xiaomi Redmi 4 (`santoni`)

## Run a build

Open **Actions → Build postmarketOS for santoni → Run workflow**. The inputs
select refs from the official `postmarketOS/pmbootstrap` and
`postmarketOS/pmaports` GitLab repositories. Both default to `main`; resolved
commit SHAs are recorded in the report. Use commit SHA inputs to reproduce a
specific source snapshot.

The job uses the standard GitHub-hosted `ubuntu-24.04` runner available to this
personal-account repository. It records actual CPU, RAM, swap, and disk
availability and stops if fewer than 4 CPUs, 8 GiB available RAM, or 6 GiB
free disk are present, based on the public standard runner's published 4 CPU,
16 GiB RAM, and 14 GiB SSD specification. It verifies GitLab and Alpine HTTPS
access, the official santoni device/kernel packages, their declared
architecture and boot method, and relevant current pmbootstrap CLI help before
building. Export syntax is checked against the exact checked-out pmbootstrap
revision, and the top-level `export` command receives an explicit destination.

The workflow is manual-only, serializes runs, and has a six-hour timeout.
Successful runs upload images, a SHA256 checksum file, build logs, runner and
upstream inspection details, and a build report. The report separates basic
file-format/artifact checks from device bootability; bootability is not verified
by this workflow. Failed runs also upload logs and a report when artifact
upload is available.

## Safety

The workflow only builds and exports files. It does not invoke fastboot,
access a connected phone, flash, or modify Android partitions. No prebuilt
image is included in this repository; use an artifact only after a successful
Actions run.
