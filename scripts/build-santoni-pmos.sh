#!/usr/bin/env bash
set -Eeuo pipefail

OUTPUT="${PMOS_OUTPUT_DIR:-$PWD/santoni-pmos-output}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$OUTPUT/logs"
ARTIFACTS="$OUTPUT/artifacts"
REPORT="$OUTPUT/build-report.md"
SOURCE_DIR="${RUNNER_TEMP:-$OUTPUT}/official-sources"
WORK_DIR="${RUNNER_TEMP:-$OUTPUT}/pmbootstrap-work"
EXPORT_DIR="${RUNNER_TEMP:-$OUTPUT}/santoni-pmos-export"
PMBOOTSTRAP_CONFIG="${RUNNER_TEMP:-$OUTPUT}/pmbootstrap_v3.cfg"
PMBOOTSTRAP_LOG="$LOG_DIR/pmbootstrap.log"
CHANNELS_CFG="${RUNNER_TEMP:-$OUTPUT}/channels-build.cfg"
mkdir -p "$LOG_DIR" "$ARTIFACTS"
exec > >(tee -a "$LOG_DIR/build.log") 2>&1

RESULT="FAILED"
ERROR="Build did not complete."
PMBOOTSTRAP_SHA=""
PMAPORTS_SHA=""
PMBOOTSTRAP_VERSION="not determined"
KERNEL_SHA=""
LK2ND_PACKAGE_VERSION="unknown"
FLASH_METHOD="unknown"
DEVICE_ARCH="unknown"
DTB_SELECTION="unknown"
DEVICE_CODENAME="unknown"
KERNEL_DIR="unknown"
KERNEL_TAG="unknown"
LK2ND_IMAGE="not produced"
BOOT_IMAGE="not produced"
ROOTFS_IMAGE="not produced"
BOOT_IMAGE_FORMAT="not inspected"
ROOTFS_FORMAT="not inspected"
ROOTFS_ARCH="not inspected"
DEVICE_PACKAGE_IMAGE_VERSION="not inspected"
KERNEL_PACKAGE_IMAGE_VERSION="not inspected"
ARTIFACT_CHECK_STATUS="not completed"
BOOTABILITY_STATUS="NOT VERIFIED (no device or emulator boot test performed)"
GENERIC_SUPPORT_STATUS="not verified"
SANTONI_KERNEL_STATUS="not verified"
SANTONI_HARDWARE_STATUS="not verified"
LK2ND_STATUS="not verified"
BOOT_CONFIGURATION_STATUS="not verified"
redact_sensitive_logs() {
  [[ -n "${PMOS_IMAGE_PASSWORD:-}" ]] || return 0
  python3 - "$PMOS_IMAGE_PASSWORD" "$LOG_DIR" <<'PY'
import pathlib, sys
secret = sys.argv[1].encode()
root = pathlib.Path(sys.argv[2])
for item in root.rglob("*"):
    if not item.is_file():
        continue
    data = item.read_bytes()
    if secret in data:
        item.write_bytes(data.replace(secret, b"[REDACTED]"))
PY
}
trap 'status=$?; if ! redact_sensitive_logs; then ERROR="Sensitive log redaction failed; suppressing artifact upload."; : > "$OUTPUT/DO_NOT_UPLOAD_ARTIFACTS"; status=1; fi; write_report "$status"; exit "$status"' EXIT

on_error() {
  local status="$1" line="$2" command="$3"
  trap - ERR
  if [[ "$ERROR" == "Build did not complete." ]]; then
    if [[ "$command" == *"--password"* ]]; then
      ERROR="pmbootstrap install failed (exit $status); command details withheld because it contains the image password."
    else
      ERROR="Command failed at line $line: $command (exit $status)."
    fi
  fi
  exit "$status"
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

write_report() {
  local status="$1"
  local safe_error="$ERROR"
  echo "Stage: report generation."
  if [[ -n "${PMOS_IMAGE_PASSWORD:-}" ]]; then
    safe_error="$(python3 - "$PMOS_IMAGE_PASSWORD" "$ERROR" <<'PY'
import sys
print(sys.argv[2].replace(sys.argv[1], "[REDACTED]"))
PY
)"
  fi
  if (( status == 0 )); then RESULT="SUCCESS"; fi
  cat > "$REPORT" <<EOF
# postmarketOS santoni build report

- Result: **$RESULT**
- Error: $safe_error
- Physical target: \`Xiaomi Redmi 4/4X (santoni)\`
- Selected device package: \`device-qcom-msm89x7\`
- Device package codename: \`$DEVICE_CODENAME\`
- Kernel package: \`linux-postmarketos-qcom-msm89x7\`
- Kernel source tag: \`$KERNEL_TAG\`
- Channel: \`edge\`
- Requested architecture: \`aarch64\`
- Device flash method: \`$FLASH_METHOD\`
- Official device package architecture: \`$DEVICE_ARCH\`
- Official deviceinfo DTB selection: \`$DTB_SELECTION\`
- Kernel package directory: \`$KERNEL_DIR\`
- LK2ND package version: \`$LK2ND_PACKAGE_VERSION\`
- pmbootstrap commit: \`${PMBOOTSTRAP_SHA:-unresolved}\`
- pmbootstrap version: \`$PMBOOTSTRAP_VERSION\`
- pmaports commit: \`${PMAPORTS_SHA:-unresolved}\`
- kernel source commit: \`${KERNEL_SHA:-unresolved}\`
- LK2ND bootloader image: \`$LK2ND_IMAGE\`
- Boot partition image: \`$BOOT_IMAGE\`
- Boot partition file identification: $BOOT_IMAGE_FORMAT
- Root filesystem image: \`$ROOTFS_IMAGE\`
- Root filesystem file identification: $ROOTFS_FORMAT
- Root filesystem architecture: \`$ROOTFS_ARCH\`
- Installed device package version: \`$DEVICE_PACKAGE_IMAGE_VERSION\`
- Installed kernel package version: \`$KERNEL_PACKAGE_IMAGE_VERSION\`
- Basic file/artifact checks: $ARTIFACT_CHECK_STATUS
- Device bootability: $BOOTABILITY_STATUS

## Compatibility evidence

- Generic Qualcomm platform: $GENERIC_SUPPORT_STATUS
- Santoni-specific kernel/DTB: $SANTONI_KERNEL_STATUS
- Santoni display and touchscreen: $SANTONI_HARDWARE_STATUS
- LK2ND device support/dependency: $LK2ND_STATUS
- Boot partition configuration: $BOOT_CONFIGURATION_STATUS

Runner details: [runner-specs.txt](logs/runner-specs.txt)
Official package and command inspection: [upstream-inspection.txt](logs/upstream-inspection.txt)
pmbootstrap init prompt/source audit: [pmbootstrap-init-source.txt](logs/pmbootstrap-init-source.txt)
pmbootstrap version: [pmbootstrap-version.txt](logs/pmbootstrap-version.txt)
pmbootstrap command log: [pmbootstrap.log](logs/pmbootstrap.log)
Complete build log: [build.log](logs/build.log)
SHA256 sums, when generated: [SHA256SUMS](artifacts/SHA256SUMS)
Image format, kernel, and DTB evidence: [image-evidence.txt](logs/image-evidence.txt)
Installed rootfs package versions: [rootfs-installed-packages.txt](logs/rootfs-installed-packages.txt)

The generic Qualcomm device package and Santoni DTB are checked against the selected
upstream source snapshot. Image format and package presence do not prove that the
image boots on santoni. The workflow never invokes fastboot and never accesses a
connected device.
EOF
}

fail() {
  ERROR="$*"
  echo "ERROR: $ERROR" >&2
  return 1
}

if [[ -z "${PMOS_IMAGE_PASSWORD:-}" ]]; then
  fail "Missing repository Actions secret PMOS_IMAGE_PASSWORD. A maintainer must set a unique temporary install password as a secret before building." || exit 1
fi
if [[ ! "$PMOS_IMAGE_PASSWORD" =~ ^[A-Za-z0-9_-]{20,128}$ ]]; then
  fail "PMOS_IMAGE_PASSWORD must be a unique 20-128 character URL-safe random password (letters, numbers, underscore, hyphen only); never reuse a personal password." || exit 1
fi
printf '::add-mask::%s\n' "$PMOS_IMAGE_PASSWORD"

echo "Stage: environment validation."
{
  date -u '+utc=%Y-%m-%dT%H:%M:%SZ'
  printf 'runner_os=%s\nrunner_arch=%s\n' "${RUNNER_OS:-unknown}" "${RUNNER_ARCH:-unknown}"
  uname -a
  printf '\nCPU count: '; nproc
  printf '\nMemory:\n'; free -h
  grep -E 'MemTotal|MemAvailable|SwapTotal|SwapFree' /proc/meminfo
  printf '\nDisk:\n'; df -h "$RUNNER_TEMP" "$GITHUB_WORKSPACE"
} | tee "$LOG_DIR/runner-specs.txt"

CPU_COUNT="$(nproc)"
MEM_AVAILABLE_KIB="$(awk '/MemAvailable:/ {print $2}' /proc/meminfo)"
FREE_DISK_BYTES="$(df -PB1 "$RUNNER_TEMP" | awk 'NR==2 {print $4}')"
if (( CPU_COUNT < 4 )); then
  fail "Public standard runner exposes fewer than 4 CPUs; not starting a kernel build." || exit 1
fi
if (( MEM_AVAILABLE_KIB < 8 * 1024 * 1024 )); then
  fail "Runner has less than 8 GiB available RAM; not starting a kernel build." || exit 1
fi
if (( FREE_DISK_BYTES < 6 * 1024 * 1024 * 1024 )); then
  fail "Runner has less than 6 GiB free disk; not starting a kernel build." || exit 1
fi

echo "Checking the official postmarketOS GitLab host and Alpine DNS/HTTPS before fetching sources."
for host in gitlab.nura.eco raw.githubusercontent.com dl-cdn.alpinelinux.org; do
  if ! getent ahosts "$host" > "$LOG_DIR/dns-${host//./-}.txt"; then
    fail "DNS lookup failed for $host." || exit 1
  fi
done
if ! curl --fail --silent --show-error --location --max-time 30 \
    --output "$LOG_DIR/gitlab-response.txt" \
    --write-out 'HTTP %{http_code}\n' https://gitlab.nura.eco/ > "$LOG_DIR/gitlab-https.txt"; then
  fail "HTTPS request to https://gitlab.nura.eco failed." || exit 1
fi
if ! curl --fail --silent --show-error --location --head --max-time 30 \
    --output /dev/null --write-out 'HTTP %{http_code}\n' \
    https://dl-cdn.alpinelinux.org/alpine/edge/main/aarch64/APKINDEX.tar.gz \
    > "$LOG_DIR/alpine-https.txt"; then
  fail "Alpine edge/aarch64 package index is not reachable over HTTPS." || exit 1
fi

clone_commit() {
  local url="$1" commit="$2" dest="$3"
  if [[ ! "$commit" =~ ^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$ ]]; then
    fail "Upstream revisions must be full 40- or 64-character commit SHAs." || return 1
  fi
  mkdir -p "$dest"
  git -C "$dest" init -q
  git -C "$dest" remote add origin "$url"
  git -C "$dest" fetch --no-tags --depth=1 origin "$commit"
  git -C "$dest" checkout --quiet --detach FETCH_HEAD
  git -C "$dest" rev-parse HEAD
}

mkdir -p "$SOURCE_DIR"
echo "Stage: acquire pinned upstream sources."
PMBOOTSTRAP_SHA="$(clone_commit https://gitlab.nura.eco/ersa/pmbootstrap.git \
  "${PMBOOTSTRAP_COMMIT:-}" "$SOURCE_DIR/pmbootstrap")"
PMAPORTS_SHA="$(clone_commit https://gitlab.nura.eco/nura/pmaports.git \
  "${PMAPORTS_COMMIT:-}" "$SOURCE_DIR/pmaports")"
PMBOOTSTRAP_SRC="$SOURCE_DIR/pmbootstrap"
PMAPORTS_SRC="$SOURCE_DIR/pmaports"

PMBOOTSTRAP_INIT_SOURCE="$PMBOOTSTRAP_SRC/pmb/config/init.py"
PMBOOTSTRAP_CLI_SOURCE="$PMBOOTSTRAP_SRC/pmb/helpers/cli.py"
if [[ ! -s "$PMBOOTSTRAP_SRC/pmbootstrap.py" ||
      ! -s "$PMBOOTSTRAP_INIT_SOURCE" || ! -s "$PMBOOTSTRAP_CLI_SOURCE" ]]; then
  fail "The checked-out pmbootstrap CLI or init source files are missing." || exit 1
fi
python3 "$REPO_ROOT/scripts/audit_pmbootstrap_init.py" \
  "$PMBOOTSTRAP_INIT_SOURCE" "$PMBOOTSTRAP_CLI_SOURCE" \
  "$LOG_DIR/pmbootstrap-init-source.txt"

echo "Stage: inspect the pinned device and kernel definitions."
mapfile -t DEVICE_PACKAGES < <(find "$PMAPORTS_SRC" -type f \
  -path '*/device-qcom-msm89x7/APKBUILD' -print)
mapfile -t KERNEL_PACKAGES < <(find "$PMAPORTS_SRC" -type f \
  -path '*/linux-postmarketos-qcom-msm89x7/APKBUILD' -print)
mapfile -t LK2ND_PACKAGES < <(find "$PMAPORTS_SRC" -type f \
  -path '*/lk2nd/APKBUILD' -print)
if (( ${#DEVICE_PACKAGES[@]} != 1 )); then
  fail "Expected exactly one official device-qcom-msm89x7 APKBUILD; found ${#DEVICE_PACKAGES[@]}." || exit 1
fi
if (( ${#KERNEL_PACKAGES[@]} != 1 )); then
  fail "Expected exactly one official linux-postmarketos-qcom-msm89x7 APKBUILD; found ${#KERNEL_PACKAGES[@]}." || exit 1
fi
if (( ${#LK2ND_PACKAGES[@]} != 1 )); then
  fail "Expected exactly one official lk2nd APKBUILD; found ${#LK2ND_PACKAGES[@]}." || exit 1
fi

DEVICE_DIR="$(dirname "${DEVICE_PACKAGES[0]}")"
DEVICEINFO="$DEVICE_DIR/deviceinfo"
MODULES_INITFS="$DEVICE_DIR/modules-initfs"
KERNEL_DIR="$(dirname "${KERNEL_PACKAGES[0]}")"
KERNEL_CONFIG="$KERNEL_DIR/config-postmarketos-qcom-msm89x7.aarch64"
if [[ ! -s "$DEVICEINFO" || ! -s "$MODULES_INITFS" || ! -s "$KERNEL_CONFIG" ]]; then
  fail "The generic Qualcomm deviceinfo, initramfs modules list, or aarch64 kernel config is missing or empty." || exit 1
fi
if ! grep -Eq '^[[:space:]]*arch=.*aarch64' "${DEVICE_PACKAGES[0]}" ||
   ! grep -Eq '^[[:space:]]*arch=.*aarch64' "${KERNEL_PACKAGES[0]}"; then
  fail "Official Qualcomm device or kernel APKBUILD does not declare aarch64 support." || exit 1
fi
if ! grep -Eq '^[[:space:]]*pkgname=device-qcom-msm89x7$' "${DEVICE_PACKAGES[0]}" ||
   ! grep -Eq '^[[:space:]]*pkgname=linux-postmarketos-qcom-msm89x7$' "${KERNEL_PACKAGES[0]}"; then
  fail "The located Qualcomm APKBUILD files do not declare the expected package names." || exit 1
fi
if ! grep -Eq '^[[:space:]]*pkgname=lk2nd$' "${LK2ND_PACKAGES[0]}" ||
   ! grep -Eq 'msm8952' "${LK2ND_PACKAGES[0]}"; then
  fail "The pinned pmaports snapshot does not define the expected LK2ND MSM8952 subpackage." || exit 1
fi
LK2ND_PKGVER="$(sed -n 's/^pkgver=//p' "${LK2ND_PACKAGES[0]}" | head -n 1)"
LK2ND_PKGREL="$(sed -n 's/^pkgrel=//p' "${LK2ND_PACKAGES[0]}" | head -n 1)"
LK2ND_PACKAGE_VERSION="${LK2ND_PKGVER:-unknown}-r${LK2ND_PKGREL:-0}"
if ! grep -Eq '(^|[^[:alnum:]_-])lk2nd-msm8952([^[:alnum:]_-]|$)' "${DEVICE_PACKAGES[0]}"; then
  fail "The Qualcomm device package does not depend on the expected LK2ND MSM8952 subpackage." || exit 1
fi
if ! grep -Fq 'linux-postmarketos-qcom-msm89x7' "${DEVICE_PACKAGES[0]}"; then
  fail "The Qualcomm device package does not depend on the expected MSM89x7 kernel." || exit 1
fi
if ! grep -Fq 'CONFIG_ARCH_QCOM=y' "$KERNEL_CONFIG"; then
  fail "The Qualcomm aarch64 kernel config does not enable CONFIG_ARCH_QCOM." || exit 1
fi
for config in \
  CONFIG_TOUCHSCREEN_EDT_FT5X06 \
  CONFIG_DRM_PANEL_XIAOMI_SANTONI_HX8394F_BOE \
  CONFIG_DRM_PANEL_XIAOMI_SANTONI_ILI9881C_EBBG \
  CONFIG_DRM_PANEL_XIAOMI_SANTONI_ILI9881C_EBBGDJN; do
  if ! grep -Eq "^${config}=[my]$" "$KERNEL_CONFIG"; then
    fail "The Qualcomm aarch64 kernel config does not enable the Santoni-required $config driver." || exit 1
  fi
done
for module in \
  panel_xiaomi_santoni_hx8394f_boe \
  panel_xiaomi_santoni_ili9881c_ebbg \
  panel_xiaomi_santoni_ili9881c_ebbgdjn; do
  if ! grep -Eq "^${module}([[:space:]]|$)" "$MODULES_INITFS"; then
    fail "The Qualcomm initramfs module list does not include $module." || exit 1
  fi
done
GENERIC_SUPPORT_STATUS="verified in pinned APKBUILD/config: aarch64 device, Qualcomm kernel, and MSM89x7 device package."
SANTONI_HARDWARE_STATUS="verified in pinned kernel config: EDT FT5x06 touchscreen and all three Santoni panel drivers; the panel modules are included in the initramfs list."

python3 - "$DEVICEINFO" > "$LOG_DIR/deviceinfo.txt" <<'PY'
import pathlib, re, shlex, sys
path = pathlib.Path(sys.argv[1])
for line in path.read_text(errors="replace").splitlines():
    match = re.match(r"^\s*(deviceinfo_[A-Za-z0-9_]+)\s*=\s*(.*?)\s*$", line)
    if not match:
        continue
    try:
        value = " ".join(shlex.split(match.group(2), comments=True))
    except ValueError:
        value = match.group(2).strip("'\"")
    print(f"{match.group(1)}={value}")
PY
DEVICE_CODENAME="$(sed -n 's/^deviceinfo_codename=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
FLASH_METHOD="$(sed -n 's/^deviceinfo_flash_method=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
DEVICE_ARCH="$(sed -n 's/^deviceinfo_arch=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
DTB_SELECTION="$(sed -n 's/^deviceinfo_dtb=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
BOOT_FILESYSTEM="$(sed -n 's/^deviceinfo_boot_filesystem=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
GENERATE_EXTLINUX="$(sed -n 's/^deviceinfo_generate_extlinux_config=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
if [[ "$DEVICE_CODENAME" != qcom-msm89x7 || "$DEVICE_ARCH" != aarch64 ||
      "$FLASH_METHOD" != fastboot || "$BOOT_FILESYSTEM" != ext2 ||
      "$GENERATE_EXTLINUX" != true ||
      "$DTB_SELECTION" != qcom/msm8940-xiaomi-santoni ]]; then
  fail "The generic deviceinfo does not match the expected aarch64/fastboot/ext2/extlinux MSM8940 configuration." || exit 1
fi
BOOT_CONFIGURATION_STATUS="verified in pinned deviceinfo: fastboot, ext2 boot filesystem, extlinux configuration, Santoni DTB selection."

KERNEL_PKGVER="$(sed -n 's/^pkgver=//p' "${KERNEL_PACKAGES[0]}" | head -n 1)"
KERNEL_TAG_EXPR="$(sed -n 's/^_tag="\([^"]*\)".*/\1/p' "${KERNEL_PACKAGES[0]}" | head -n 1)"
KERNEL_URL="$(sed -n 's/^url="\([^"]*\)".*/\1/p' "${KERNEL_PACKAGES[0]}" | head -n 1)"
if [[ -z "$KERNEL_PKGVER" || -z "$KERNEL_TAG_EXPR" || "$KERNEL_URL" != https://github.com/* ]]; then
  fail "Could not safely resolve the Qualcomm kernel source tag and GitHub URL from its APKBUILD." || exit 1
fi
KERNEL_TAG="${KERNEL_TAG_EXPR//\$pkgver/$KERNEL_PKGVER}"
KERNEL_TAG="v$KERNEL_TAG"
KERNEL_REPO="${KERNEL_URL#https://github.com/}"
KERNEL_REPO="${KERNEL_REPO%/}"
KERNEL_TAG_REFS="$(git ls-remote --tags "https://github.com/$KERNEL_REPO.git" \
  "refs/tags/$KERNEL_TAG" "refs/tags/$KERNEL_TAG^{}")"
KERNEL_TAG_SHA="$(awk -v ref="refs/tags/$KERNEL_TAG" '$2 == ref {print $1}' <<< "$KERNEL_TAG_REFS")"
KERNEL_PEELED_SHA="$(awk -v ref="refs/tags/$KERNEL_TAG^{}" '$2 == ref {print $1}' <<< "$KERNEL_TAG_REFS")"
KERNEL_SHA="${KERNEL_PEELED_SHA:-$KERNEL_TAG_SHA}"
if [[ ! "$KERNEL_SHA" =~ ^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$ ]]; then
  fail "Could not resolve the kernel source tag $KERNEL_TAG to a commit SHA." || exit 1
fi
KERNEL_BASE="https://raw.githubusercontent.com/$KERNEL_REPO/$KERNEL_SHA"
DTS_BASE="$KERNEL_BASE/arch/arm64/boot/dts/qcom"
curl --fail --silent --show-error --location --max-time 45 \
  "$DTS_BASE/Makefile" -o "$LOG_DIR/santoni-kernel-dts-makefile.txt"
curl --fail --silent --show-error --location --max-time 45 \
  "$DTS_BASE/msm8940-xiaomi-santoni.dts" -o "$LOG_DIR/santoni-kernel-dts.txt"
PANEL_SOURCES=(
  panel-xiaomi-santoni-hx8394f-boe
  panel-xiaomi-santoni-ili9881c-ebbg
  panel-xiaomi-santoni-ili9881c-ebbgdjn
)
PANEL_COMPATIBLES=(
  xiaomi,santoni-hx8394f-boe
  xiaomi,santoni-ili9881c-ebbg
  xiaomi,santoni-ili9881c-ebbgdjn
)
for index in "${!PANEL_SOURCES[@]}"; do
  panel="${PANEL_SOURCES[$index]}"
  compatible="${PANEL_COMPATIBLES[$index]}"
  curl --fail --silent --show-error --location --max-time 45 \
    "$KERNEL_BASE/drivers/gpu/drm/panel/msm89x7-generated/$panel.c" \
    -o "$LOG_DIR/$panel.c"
  if ! grep -Fq ".compatible = \"$compatible\"" "$LOG_DIR/$panel.c"; then
    fail "Pinned Santoni panel driver $panel does not match $compatible." || exit 1
  fi
done
if ! grep -Fq 'msm8940-xiaomi-santoni.dtb' "$LOG_DIR/santoni-kernel-dts-makefile.txt"; then
  fail "The pinned Qualcomm kernel Makefile does not build msm8940-xiaomi-santoni.dtb." || exit 1
fi
if ! grep -Fq 'model = "Xiaomi Redmi 4X (santoni)"' "$LOG_DIR/santoni-kernel-dts.txt" ||
   ! grep -Fq 'compatible = "xiaomi,santoni", "qcom,msm8940"' "$LOG_DIR/santoni-kernel-dts.txt" ||
   ! grep -Fq 'compatible = "edt,edt-ft5406"' "$LOG_DIR/santoni-kernel-dts.txt" ||
   ! grep -Fq 'compatible = "xiaomi,santoni-panel"' "$LOG_DIR/santoni-kernel-dts.txt"; then
  fail "The pinned kernel DTS does not identify the Xiaomi Redmi 4X (santoni) and Qualcomm MSM8940." || exit 1
fi
SANTONI_KERNEL_STATUS="verified in pinned kernel source/package: Santoni DTS identifies MSM8940, declares its EDT touchscreen and display node, builds the DTB, and matches all three LK2ND-selected panel drivers."

CHANNELS_SOURCE="$PMAPORTS_SRC/channels.cfg"
PMAPORTS_CONFIG="$PMAPORTS_SRC/pmaports.cfg"
if [[ ! -s "$CHANNELS_SOURCE" || ! -s "$PMAPORTS_CONFIG" ]] ||
   ! grep -Eq '^recommended=edge$' "$CHANNELS_SOURCE" ||
   ! grep -Eq '^channel=edge$' "$PMAPORTS_CONFIG" ||
   ! grep -Eq '^supported_base_nofde=True$' "$PMAPORTS_CONFIG"; then
  fail "The selected pmaports snapshot does not advertise the expected edge channel and non-FDE image support." || exit 1
fi

{
  printf 'pmbootstrap_commit=%s\npmaports_commit=%s\n' "$PMBOOTSTRAP_SHA" "$PMAPORTS_SHA"
  printf 'lk2nd_package_version=%s\nkernel_source_commit=%s\n' "$LK2ND_PACKAGE_VERSION" "$KERNEL_SHA"
  printf 'device_package=%s\nkernel_package=%s\n' "${DEVICE_PACKAGES[0]}" "${KERNEL_PACKAGES[0]}"
  printf 'device_codename=%s\ndevice_arch=%s\nflash_method=%s\n' "$DEVICE_CODENAME" "$DEVICE_ARCH" "$FLASH_METHOD"
  printf 'dtb_selection=%s\nboot_filesystem=%s\n' "$DTB_SELECTION" "$BOOT_FILESYSTEM"
  printf 'kernel_source_url=%s\nkernel_source_tag=%s\nkernel_source_commit=%s\n' "$KERNEL_URL" "$KERNEL_TAG" "$KERNEL_SHA"
  printf 'lk2nd_package_version=%s\n' "$LK2ND_PACKAGE_VERSION"
  printf 'santoni_dtb_target=present in kernel Makefile\nsantoni_dts_source=downloaded and non-empty\n'
  printf 'device_package_kernel_dependency=linux-postmarketos-qcom-msm89x7\n'
  printf 'lk2nd_dependency=lk2nd-msm8952\nsantoni_panel_modules:\n'
  grep -E '^panel_xiaomi_santoni_' "$MODULES_INITFS"
  printf '\n--- pmbootstrap init prompts and source hashes ---\n'
  cat "$LOG_DIR/pmbootstrap-init-source.txt"
  printf '\n--- deviceinfo ---\n'
  cat "$LOG_DIR/deviceinfo.txt"
  printf '\n--- kernel package files ---\n'
  find "$KERNEL_DIR" -maxdepth 2 -type f -printf '%P\n' | sort
} | tee "$LOG_DIR/upstream-inspection.txt"

PMB="$RUNNER_TEMP/pmbootstrap"
ln -sf "$PMBOOTSTRAP_SRC/pmbootstrap.py" "$PMB"
if [[ ! -x "$PMB" ]]; then
  chmod +x "$PMBOOTSTRAP_SRC/pmbootstrap.py"
fi
PMBOOTSTRAP_VERSION="$("$PMB" --version | tee "$LOG_DIR/pmbootstrap-version.txt")"
"$PMB" --help > "$LOG_DIR/pmbootstrap-help.txt" 2>&1
"$PMB" init --help > "$LOG_DIR/init-help.txt" 2>&1
"$PMB" install --help > "$LOG_DIR/install-help.txt" 2>&1
"$PMB" export --help > "$LOG_DIR/export-help.txt" 2>&1
"$PMB" config --help > "$LOG_DIR/config-help.txt" 2>&1

for option in --config --aports --work --jobs --log --assume-yes; do
  if ! grep -Fq -- "$option" "$LOG_DIR/pmbootstrap-help.txt"; then
    fail "Checked-out pmbootstrap global help does not support required option $option." || exit 1
  fi
done
if ! grep -Fq -- '--shallow-initial-clone' "$LOG_DIR/init-help.txt"; then
  fail "Checked-out pmbootstrap init does not support --shallow-initial-clone." || exit 1
fi
for option in --password --split --fde --filesystem; do
  if ! grep -Fq -- "$option" "$LOG_DIR/install-help.txt"; then
    fail "Checked-out pmbootstrap install help does not support required option $option." || exit 1
  fi
done
if ! grep -Eq 'export_folder' "$LOG_DIR/export-help.txt"; then
  fail "Checked-out pmbootstrap export help does not document the destination-folder argument." || exit 1
fi
if ! grep -Fq 'device' "$LOG_DIR/config-help.txt" ||
   ! grep -Fq 'ui' "$LOG_DIR/config-help.txt" ||
   ! grep -Fq 'is_default_channel' "$LOG_DIR/config-help.txt"; then
  fail "Checked-out pmbootstrap config does not support the required device, UI, and channel settings." || exit 1
fi

# Keep the requested pmaports revision pinned even when pmbootstrap switches
# to the selected edge channel during init.
LOCAL_PMAPORTS_BRANCH="pmos-build-pinned-source"
git -C "$PMAPORTS_SRC" switch --create "$LOCAL_PMAPORTS_BRANCH"
awk '
  /^\[edge\][[:space:]]*$/ { in_edge=1; print; next }
  /^\[/ { in_edge=0 }
  in_edge && /^branch_pmaports=/ { print "branch_pmaports=pmos-build-pinned-source"; next }
  { print }
' "$CHANNELS_SOURCE" > "$CHANNELS_CFG"
if ! awk '
  /^\[edge\][[:space:]]*$/ { in_edge=1; next }
  /^\[/ { in_edge=0 }
  in_edge && /^branch_pmaports=pmos-build-pinned-source$/ { found=1 }
  END { exit !found }
' "$CHANNELS_CFG"; then
  fail "Could not create a local edge-channel mapping to the exact selected pmaports commit." || exit 1
fi
export PMB_CHANNELS_CFG="$CHANNELS_CFG"

# pmbootstrap init creates and initializes its work directory. Pre-create
# only the v3 INI config; an empty work directory can trigger migration errors.
cat > "$PMBOOTSTRAP_CONFIG" <<EOF
[pmbootstrap]
aports = $PMAPORTS_SRC
device = qcom-msm89x7
hostname = santoni
is_default_channel = True
ui = console
user = user
work = $WORK_DIR
kernel = stable
keymap =
locale = en_US.UTF-8
service_manager = default
timezone = GMT
extra_packages = none
extra_space = 0
boot_size = 512
jobs = $CPU_COUNT
ccache_size = 1G
EOF
chmod 600 "$PMBOOTSTRAP_CONFIG"

PMB_ARGS=(--config "$PMBOOTSTRAP_CONFIG" --aports "$PMAPORTS_SRC" --work "$WORK_DIR" \
  --jobs "$CPU_COUNT" --log "$PMBOOTSTRAP_LOG" --assume-yes)
INIT_ARGS=(--config "$PMBOOTSTRAP_CONFIG" --aports "$PMAPORTS_SRC" --work "$WORK_DIR" \
  --jobs "$CPU_COUNT" --log "$PMBOOTSTRAP_LOG")
echo "Stage: pmbootstrap setup using preconfigured values and known prompt answers."
PMBOOTSTRAP_WORK="$WORK_DIR" PMBOOTSTRAP_APORTS="$PMAPORTS_SRC" \
  PMBOOTSTRAP_JOBS="$CPU_COUNT" \
  python3 "$REPO_ROOT/scripts/pmbootstrap_init.py" -- \
  "$PMB" "${INIT_ARGS[@]}" init --shallow-initial-clone
"$PMB" "${PMB_ARGS[@]}" status | tee "$LOG_DIR/pmbootstrap-status.txt"
SELECTED_DEVICE="$("$PMB" "${PMB_ARGS[@]}" config device)"
if [[ "$SELECTED_DEVICE" != *qcom-msm89x7* ]]; then
  fail "pmbootstrap initialized a different device than qcom-msm89x7: $SELECTED_DEVICE" || exit 1
fi
PMAPORTS_SHA_AFTER_INIT="$(git -C "$PMAPORTS_SRC" rev-parse HEAD)"
if [[ "$PMAPORTS_SHA_AFTER_INIT" != "$PMAPORTS_SHA" ]]; then
  fail "pmbootstrap changed the selected pmaports revision during init ($PMAPORTS_SHA_AFTER_INIT != $PMAPORTS_SHA)." || exit 1
fi
echo "Stage: build the aarch64 CLI system with separate boot/root images and no full-disk encryption."
# FDE is disabled by default; intentionally do not pass --fde.
"$PMB" "${PMB_ARGS[@]}" install --password "$PMOS_IMAGE_PASSWORD" --split --filesystem=ext4
echo "Stage: export build artifacts only; no device operation is performed."
"$PMB" "${PMB_ARGS[@]}" export "$EXPORT_DIR"

while IFS= read -r -d '' path; do
  [[ -f "$path" ]] || continue
  relative="${path#"$EXPORT_DIR"/}"
  mkdir -p "$ARTIFACTS/$(dirname "$relative")"
  cp -L -- "$path" "$ARTIFACTS/$relative"
done < <(find "$EXPORT_DIR" \( -type f -o -type l \) -print0)

python3 "$REPO_ROOT/scripts/validate_santoni_images.py" \
  --artifacts "$ARTIFACTS" \
  --dtb "${DTB_SELECTION}.dtb" \
  --evidence "$LOG_DIR/image-evidence.txt" \
  --logs "$LOG_DIR" > "$LOG_DIR/image-validation.json"
mapfile -t IMAGE_INFO < <(python3 - "$LOG_DIR/image-validation.json" <<'PY'
import json, sys
with open(sys.argv[1]) as handle:
    data = json.load(handle)
for key in (
    "boot_image",
    "boot_format",
    "rootfs_image",
    "rootfs_format",
    "rootfs_architecture",
    "device_package_version",
    "kernel_package_version",
    "lk2nd_image",
):
    print(data[key])
PY
)
if (( ${#IMAGE_INFO[@]} != 8 )); then
  fail "Image validation did not return the required metadata fields." || exit 1
fi
BOOT_IMAGE="${IMAGE_INFO[0]}"
BOOT_IMAGE_FORMAT="${IMAGE_INFO[1]}"
ROOTFS_IMAGE="${IMAGE_INFO[2]}"
ROOTFS_FORMAT="${IMAGE_INFO[3]}"
ROOTFS_ARCH="${IMAGE_INFO[4]}"
DEVICE_PACKAGE_IMAGE_VERSION="${IMAGE_INFO[5]}"
KERNEL_PACKAGE_IMAGE_VERSION="${IMAGE_INFO[6]}"
LK2ND_IMAGE="${IMAGE_INFO[7]}"
LK2ND_STATUS="validated pinned device-package dependency and exported /lk2nd.img; LK2ND source support is not a device boot test."
echo "Stage: image validation and evidence collection."
{
  printf 'deviceinfo_dtb_selection=%s\nkernel_source_tag=%s\n' "$DTB_SELECTION" "$KERNEL_TAG"
  printf 'export_destination=%s\n' "$EXPORT_DIR"
} | tee -a "$LOG_DIR/image-evidence.txt"
BOOTABILITY_STATUS="NOT VERIFIED (no device or emulator boot test performed)"

(
  cd "$ARTIFACTS"
  find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 -r sha256sum > SHA256SUMS
)
if [[ ! -s "$ARTIFACTS/SHA256SUMS" ]]; then
  fail "Could not generate SHA256 checksums for exported files." || exit 1
fi
ARTIFACT_CHECK_STATUS="passed: one non-empty ext2 boot partition contains lk2nd.img, extlinux.conf, and the Santoni DTB; one non-empty ext4 aarch64 root filesystem exported; SHA256 sums generated. These checks do not prove device bootability."

ERROR="none"
RESULT="SUCCESS"
echo "Image artifacts and checksums are ready for upload."
