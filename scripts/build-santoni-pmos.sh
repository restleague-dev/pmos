#!/usr/bin/env bash
set -Eeuo pipefail

OUTPUT="${PMOS_OUTPUT_DIR:-$PWD/santoni-pmos-output}"
LOG_DIR="$OUTPUT/logs"
ARTIFACTS="$OUTPUT/artifacts"
REPORT="$OUTPUT/build-report.md"
SOURCE_DIR="${RUNNER_TEMP:-$OUTPUT}/official-sources"
WORK_DIR="${RUNNER_TEMP:-$OUTPUT}/pmbootstrap-work"
EXPORT_DIR="${RUNNER_TEMP:-$OUTPUT}/santoni-pmos-export"
mkdir -p "$LOG_DIR" "$ARTIFACTS"
exec > >(tee -a "$LOG_DIR/build.log") 2>&1

RESULT="FAILED"
ERROR="Build did not complete."
PMBOOTSTRAP_SHA=""
PMAPORTS_SHA=""
FLASH_METHOD="unknown"
DEVICE_ARCH="unknown"
DTB_SELECTION="unknown"
KERNEL_DIR="unknown"
BOOT_IMAGE="not produced"
ROOTFS_IMAGE="not produced"
BOOT_IMAGE_FORMAT="not inspected"
ROOTFS_FORMAT="not inspected"
ARTIFACT_CHECK_STATUS="not completed"
BOOTABILITY_STATUS="NOT VERIFIED (no device or emulator boot test performed)"
trap 'status=$?; write_report "$status"; exit "$status"' EXIT

on_error() {
  local status="$1" line="$2" command="$3"
  trap - ERR
  if [[ "$ERROR" == "Build did not complete." ]]; then
    ERROR="Command failed at line $line: $command (exit $status)."
  fi
  exit "$status"
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

write_report() {
  local status="$1"
  if (( status == 0 )); then RESULT="SUCCESS"; fi
  cat > "$REPORT" <<EOF
# postmarketOS santoni build report

- Result: **$RESULT**
- Error: $ERROR
- Device: \`xiaomi-santoni\`
- Channel: \`edge\`
- Requested architecture: \`aarch64\`
- Official device package method: \`$FLASH_METHOD\`
- Official device package architecture: \`$DEVICE_ARCH\`
- Official deviceinfo DTB selection: \`$DTB_SELECTION\`
- Kernel package directory: \`$KERNEL_DIR\`
- pmbootstrap commit: \`${PMBOOTSTRAP_SHA:-unresolved}\`
- pmaports commit: \`${PMAPORTS_SHA:-unresolved}\`
- Boot image: \`$BOOT_IMAGE\`
- Boot image file identification: $BOOT_IMAGE_FORMAT
- Root filesystem/install artifact: \`$ROOTFS_IMAGE\`
- Root filesystem file identification: $ROOTFS_FORMAT
- Basic file/artifact checks: $ARTIFACT_CHECK_STATUS
- Device bootability: $BOOTABILITY_STATUS

Runner details: [runner-specs.txt](logs/runner-specs.txt)
Official package and command inspection: [upstream-inspection.txt](logs/upstream-inspection.txt)
Complete build log: [build.log](logs/build.log)
SHA256 sums, when generated: [SHA256SUMS](artifacts/SHA256SUMS)
Image format, kernel, and DTB evidence: [image-evidence.txt](logs/image-evidence.txt)

Image format identification and archive presence do not prove that the image
boots on santoni. The workflow never invokes fastboot and never accesses a
connected device.
EOF
}

fail() {
  ERROR="$*"
  echo "ERROR: $ERROR" >&2
  return 1
}

echo "Inspecting the GitHub-hosted runner."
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
for host in gitlab.postmarketos.org dl-cdn.alpinelinux.org; do
  if ! getent ahosts "$host" > "$LOG_DIR/dns-${host//./-}.txt"; then
    fail "DNS lookup failed for $host." || exit 1
  fi
done
if ! curl --fail --silent --show-error --location --max-time 30 \
    --output "$LOG_DIR/gitlab-response.txt" \
    --write-out 'HTTP %{http_code}\n' https://gitlab.postmarketos.org/ > "$LOG_DIR/gitlab-https.txt"; then
  fail "HTTPS request to https://gitlab.postmarketos.org failed." || exit 1
fi
if ! curl --fail --silent --show-error --location --head --max-time 30 \
    --output /dev/null --write-out 'HTTP %{http_code}\n' \
    https://dl-cdn.alpinelinux.org/alpine/edge/main/aarch64/APKINDEX.tar.gz \
    > "$LOG_DIR/alpine-https.txt"; then
  fail "Alpine edge/aarch64 package index is not reachable over HTTPS." || exit 1
fi

clone_ref() {
  local url="$1" ref="$2" dest="$3"
  if [[ ! "$ref" =~ ^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$ ]] &&
     ! git check-ref-format --branch "$ref" >/dev/null 2>&1; then
    fail "Invalid Git ref: $ref" || return 1
  fi
  mkdir -p "$dest"
  git -C "$dest" init -q
  git -C "$dest" remote add origin "$url"
  git -C "$dest" fetch --no-tags --depth=1 origin "$ref"
  git -C "$dest" checkout --quiet --detach FETCH_HEAD
  git -C "$dest" rev-parse HEAD
}

mkdir -p "$SOURCE_DIR"
echo "Fetching official pmbootstrap and pmaports revisions."
PMBOOTSTRAP_SHA="$(clone_ref https://gitlab.postmarketos.org/postmarketOS/pmbootstrap.git \
  "${PMBOOTSTRAP_REF:-main}" "$SOURCE_DIR/pmbootstrap")"
PMAPORTS_SHA="$(clone_ref https://gitlab.postmarketos.org/postmarketOS/pmaports.git \
  "${PMAPORTS_REF:-main}" "$SOURCE_DIR/pmaports")"
PMBOOTSTRAP_SRC="$SOURCE_DIR/pmbootstrap"
PMAPORTS_SRC="$SOURCE_DIR/pmaports"

echo "Checking official santoni package definitions."
mapfile -t DEVICE_PACKAGES < <(find "$PMAPORTS_SRC" -type f \
  -path '*/device-xiaomi-santoni/APKBUILD' -print)
mapfile -t KERNEL_PACKAGES < <(find "$PMAPORTS_SRC" -type f \
  -path '*/linux-xiaomi-santoni/APKBUILD' -print)
if (( ${#DEVICE_PACKAGES[@]} != 1 )); then
  fail "Expected one official device-xiaomi-santoni APKBUILD; found ${#DEVICE_PACKAGES[@]}." || exit 1
fi
if (( ${#KERNEL_PACKAGES[@]} != 1 )); then
  fail "Expected one official linux-xiaomi-santoni APKBUILD; found ${#KERNEL_PACKAGES[@]}." || exit 1
fi

DEVICE_DIR="$(dirname "${DEVICE_PACKAGES[0]}")"
DEVICEINFO="$DEVICE_DIR/deviceinfo"
KERNEL_DIR="$(dirname "${KERNEL_PACKAGES[0]}")"
if [[ ! -s "$DEVICEINFO" ]]; then
  fail "Official santoni deviceinfo is missing or empty." || exit 1
fi
if ! grep -Eq '^[[:space:]]*arch=.*aarch64' "${DEVICE_PACKAGES[0]}" ||
   ! grep -Eq '^[[:space:]]*arch=.*aarch64' "${KERNEL_PACKAGES[0]}"; then
  fail "Official device or kernel APKBUILD does not declare aarch64 support." || exit 1
fi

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
FLASH_METHOD="$(sed -n 's/^deviceinfo_flash_method=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
DEVICE_ARCH="$(sed -n 's/^deviceinfo_arch=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
DTB_SELECTION="$(sed -n 's/^deviceinfo_dtb=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
DEVICE_ARCH="${DEVICE_ARCH:-aarch64 (APKBUILD)}"
DTB_SELECTION="${DTB_SELECTION:-not declared in deviceinfo}"
if [[ "$FLASH_METHOD" != fastboot ]]; then
  fail "Official device package declares flash method '${FLASH_METHOD:-missing}', not fastboot." || exit 1
fi
if ! find "$KERNEL_DIR" -maxdepth 2 -type f \( -iname '*config*' -o -name '*.config' \) \
    -print -quit | grep -q .; then
  fail "No kernel configuration file found in the official santoni kernel package." || exit 1
fi

{
  printf 'pmbootstrap_commit=%s\npmaports_commit=%s\n' "$PMBOOTSTRAP_SHA" "$PMAPORTS_SHA"
  printf 'device_package=%s\nkernel_package=%s\n' "${DEVICE_PACKAGES[0]}" "${KERNEL_PACKAGES[0]}"
  printf 'device_arch=%s\nflash_method=%s\ndtb_selection=%s\n' "$DEVICE_ARCH" "$FLASH_METHOD" "$DTB_SELECTION"
  printf '\n--- deviceinfo ---\n'
  cat "$LOG_DIR/deviceinfo.txt"
  printf '\n--- kernel package files ---\n'
  find "$KERNEL_DIR" -maxdepth 2 -type f -printf '%P\n' | sort
} | tee "$LOG_DIR/upstream-inspection.txt"

if [[ ! -f "$PMBOOTSTRAP_SRC/setup.py" && ! -f "$PMBOOTSTRAP_SRC/pyproject.toml" ]]; then
  fail "Official pmbootstrap checkout has no Python packaging metadata; install method is unverified." || exit 1
fi
python3 -m venv "$RUNNER_TEMP/pmbootstrap-venv"
"$RUNNER_TEMP/pmbootstrap-venv/bin/python" -m pip install \
  --disable-pip-version-check --no-input "$PMBOOTSTRAP_SRC"
PMB="$RUNNER_TEMP/pmbootstrap-venv/bin/pmbootstrap"
if [[ ! -x "$PMB" ]]; then
  fail "Installing official pmbootstrap did not provide the pmbootstrap executable." || exit 1
fi
"$PMB" --version | tee "$LOG_DIR/pmbootstrap-version.txt"
"$PMB" --help > "$LOG_DIR/pmbootstrap-help.txt" 2>&1
"$PMB" init --help > "$LOG_DIR/init-help.txt" 2>&1 || true
"$PMB" install --help > "$LOG_DIR/install-help.txt" 2>&1 || true

for option in --device --channel --ui; do
  if ! grep -Fq -- "$option" "$LOG_DIR/init-help.txt"; then
    fail "Checked-out pmbootstrap init help does not support $option; refusing an unverified command." || exit 1
  fi
done
if ! grep -Fq -- '--no-fde' "$LOG_DIR/install-help.txt"; then
  fail "Checked-out pmbootstrap install help does not support --no-fde." || exit 1
fi
GLOBAL_ARGS=()
INIT_ARGS=(init --device=xiaomi-santoni --channel=edge --ui=none)
for option in --work --aports; do
  value="$WORK_DIR"
  if [[ "$option" == --aports ]]; then value="$PMAPORTS_SRC"; fi
  if grep -Fq -- "$option" "$LOG_DIR/pmbootstrap-help.txt"; then
    GLOBAL_ARGS+=("$option=$value")
  elif grep -Fq -- "$option" "$LOG_DIR/init-help.txt"; then
    INIT_ARGS+=("$option=$value")
  else
    fail "Checked-out pmbootstrap help does not support required $option." || exit 1
  fi
done
if grep -Fq -- '--non-interactive' "$LOG_DIR/init-help.txt"; then
  INIT_ARGS+=(--non-interactive)
fi

echo "Checking the top-level export command and explicit destination syntax."
"$PMB" "${GLOBAL_ARGS[@]}" export --help > "$LOG_DIR/export-help.txt" 2>&1
if ! grep -Eiq 'export[_ -]folder' "$LOG_DIR/export-help.txt"; then
  fail "Checked-out pmbootstrap export help does not document its export-folder positional argument; refusing to guess syntax." || exit 1
fi

echo "Initializing from the inspected official package definitions."
"$PMB" "${GLOBAL_ARGS[@]}" "${INIT_ARGS[@]}" </dev/null
echo "Building the minimal CLI-only system without encryption."
"$PMB" "${GLOBAL_ARGS[@]}" install --no-fde
echo "Exporting artifacts only; no device operation is performed."
"$PMB" "${GLOBAL_ARGS[@]}" export "$EXPORT_DIR"

while IFS= read -r -d '' path; do
  [[ -f "$path" ]] || continue
  relative="${path#"$EXPORT_DIR"/}"
  mkdir -p "$ARTIFACTS/$(dirname "$relative")"
  cp -L -- "$path" "$ARTIFACTS/$relative"
done < <(find "$EXPORT_DIR" \( -type f -o -type l \) -print0)

mapfile -t EXPORTED_FILES < <(find "$ARTIFACTS" -type f \
  \( -iname '*.img' -o -iname '*.zip' -o -iname '*.tar' -o -iname '*.tar.gz' \
     -o -iname '*.tar.xz' -o -iname '*.tar.zst' -o -iname '*.dtb' \) -print | sort)
if (( ${#EXPORTED_FILES[@]} == 0 )); then
  fail "pmbootstrap export completed but produced no image, archive, or DTB files." || exit 1
fi

ANDROID_BOOT=""
ROOTFS=""
for path in "${EXPORTED_FILES[@]}"; do
  if [[ "$path" == *.img ]] && [[ "$(head -c 8 "$path" 2>/dev/null || true)" == ANDROID! ]]; then
    ANDROID_BOOT="$path"
  elif [[ -z "$ROOTFS" && "$path" != *.dtb ]]; then
    ROOTFS="$path"
  fi
done
if [[ -z "$ANDROID_BOOT" ]]; then
  fail "No Android boot image (ANDROID! magic) was exported." || exit 1
fi
if [[ -z "$ROOTFS" ]]; then
  fail "No root filesystem image or archive was exported." || exit 1
fi
BOOT_IMAGE="${ANDROID_BOOT#"$ARTIFACTS"/}"
ROOTFS_IMAGE="${ROOTFS#"$ARTIFACTS"/}"

{
  echo "Basic file identification only; this does not demonstrate device bootability."
  echo "boot_image:"
  file "$ANDROID_BOOT"
  echo "rootfs_or_install_artifact:"
  file "$ROOTFS"
  echo "architecture_evidence=aarch64 declared in official device and kernel APKBUILD files"
  echo "kernel_package_directory=$KERNEL_DIR"
  echo "deviceinfo_dtb_selection=$DTB_SELECTION"
  echo "export_destination=$EXPORT_DIR"
  echo "generated_dtb_files:"
  find "$EXPORT_DIR" \( -type f -o -type l \) -name '*.dtb' -print0 \
    | sort -z | xargs -0 -r file || true
  echo "kernel_image_candidates:"
  find "$EXPORT_DIR" \( -type f -o -type l \) \
    \( -iname '*Image*' -o -iname '*zImage*' -o -iname '*.ko' \) \
    -print0 | sort -z | head -z -n 100 | xargs -0 -r file || true
} | tee "$LOG_DIR/image-evidence.txt"
BOOT_IMAGE_FORMAT="$(file -b "$ANDROID_BOOT")"
ROOTFS_FORMAT="$(file -b "$ROOTFS")"

(
  cd "$ARTIFACTS"
  find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 -r sha256sum > SHA256SUMS
)
if [[ ! -s "$ARTIFACTS/SHA256SUMS" ]]; then
  fail "Could not generate SHA256 checksums for exported files." || exit 1
fi

ARTIFACT_CHECK_STATUS="passed: exported Android boot-image magic and rootfs/install artifact found; file(1) identification recorded; SHA256 sums generated. These checks do not prove device bootability."
BOOTABILITY_STATUS="NOT VERIFIED (no device or emulator boot test performed)"
ERROR="none"
RESULT="SUCCESS"
echo "Image artifacts and checksums are ready for upload."
