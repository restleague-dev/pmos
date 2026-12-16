#!/usr/bin/env bash
set -Eeuo pipefail

OUTPUT="${PMOS_OUTPUT_DIR:-$PWD/santoni-pmos-output}"
LOG_DIR="$OUTPUT/logs"
ARTIFACTS="$OUTPUT/artifacts"
REPORT="$OUTPUT/build-report.md"
SOURCE_DIR="${RUNNER_TEMP:-$OUTPUT}/official-sources"
WORK_DIR="${RUNNER_TEMP:-$OUTPUT}/pmbootstrap-work"
EXPORT_DIR="${RUNNER_TEMP:-$OUTPUT}/santoni-pmos-export"
PMBOOTSTRAP_CONFIG="${RUNNER_TEMP:-$OUTPUT}/pmbootstrap_v3.cfg"
PMBOOTSTRAP_LOG="${RUNNER_TEMP:-$OUTPUT}/pmbootstrap.log"
CHANNELS_CFG="${RUNNER_TEMP:-$OUTPUT}/channels-build.cfg"
mkdir -p "$LOG_DIR" "$ARTIFACTS"
exec > >(tee -a "$LOG_DIR/build.log") 2>&1

RESULT="FAILED"
ERROR="Build did not complete."
PMBOOTSTRAP_SHA=""
PMAPORTS_SHA=""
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
ARTIFACT_CHECK_STATUS="not completed"
BOOTABILITY_STATUS="NOT VERIFIED (no device or emulator boot test performed)"
redact_sensitive_logs() {
  [[ -n "${PMOS_IMAGE_PASSWORD:-}" ]] || return 0
  python3 - "$PMOS_IMAGE_PASSWORD" "$LOG_DIR" "$PMBOOTSTRAP_LOG" <<'PY' || true
import pathlib, sys
secret = sys.argv[1].encode()
for raw in sys.argv[2:]:
    path = pathlib.Path(raw)
    candidates = path.rglob("*") if path.is_dir() else [path]
    for item in candidates:
        if not item.is_file():
            continue
        try:
            data = item.read_bytes()
            if secret in data:
                item.write_bytes(data.replace(secret, b"[REDACTED]"))
        except OSError:
            pass
PY
}
trap 'status=$?; redact_sensitive_logs; write_report "$status"; exit "$status"' EXIT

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
  if [[ -n "${PMOS_IMAGE_PASSWORD:-}" ]]; then
    safe_error="$(python3 - "$PMOS_IMAGE_PASSWORD" "$ERROR" <<'PY'
import sys
print(sys.argv[2].replace(sys.argv[1], "[REDACTED]"))
PY
)"
  fi
  if [[ -f "$PMBOOTSTRAP_LOG" ]]; then
    cp "$PMBOOTSTRAP_LOG" "$LOG_DIR/pmbootstrap.log" || true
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
- pmbootstrap commit: \`${PMBOOTSTRAP_SHA:-unresolved}\`
- pmaports commit: \`${PMAPORTS_SHA:-unresolved}\`
- LK2ND bootloader image: \`$LK2ND_IMAGE\`
- Boot partition image: \`$BOOT_IMAGE\`
- Boot partition file identification: $BOOT_IMAGE_FORMAT
- Root filesystem image: \`$ROOTFS_IMAGE\`
- Root filesystem file identification: $ROOTFS_FORMAT
- Basic file/artifact checks: $ARTIFACT_CHECK_STATUS
- Device bootability: $BOOTABILITY_STATUS

Runner details: [runner-specs.txt](logs/runner-specs.txt)
Official package and command inspection: [upstream-inspection.txt](logs/upstream-inspection.txt)
pmbootstrap command log: [pmbootstrap.log](logs/pmbootstrap.log)
Complete build log: [build.log](logs/build.log)
SHA256 sums, when generated: [SHA256SUMS](artifacts/SHA256SUMS)
Image format, kernel, and DTB evidence: [image-evidence.txt](logs/image-evidence.txt)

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
PMBOOTSTRAP_SHA="$(clone_ref https://gitlab.nura.eco/nura/pmbootstrap.git \
  "${PMBOOTSTRAP_REF:-main}" "$SOURCE_DIR/pmbootstrap")"
PMAPORTS_SHA="$(clone_ref https://gitlab.nura.eco/postmarketOS/pmaports.git \
  "${PMAPORTS_REF:-main}" "$SOURCE_DIR/pmaports")"
PMBOOTSTRAP_SRC="$SOURCE_DIR/pmbootstrap"
PMAPORTS_SRC="$SOURCE_DIR/pmaports"

echo "Checking official Qualcomm MSM89x7 device and kernel package definitions."
mapfile -t DEVICE_PACKAGES < <(find "$PMAPORTS_SRC" -type f \
  -path '*/device-qcom-msm89x7/APKBUILD' -print)
mapfile -t KERNEL_PACKAGES < <(find "$PMAPORTS_SRC" -type f \
  -path '*/linux-postmarketos-qcom-msm89x7/APKBUILD' -print)
if (( ${#DEVICE_PACKAGES[@]} != 1 )); then
  fail "Expected exactly one official device-qcom-msm89x7 APKBUILD; found ${#DEVICE_PACKAGES[@]}." || exit 1
fi
if (( ${#KERNEL_PACKAGES[@]} != 1 )); then
  fail "Expected exactly one official linux-postmarketos-qcom-msm89x7 APKBUILD; found ${#KERNEL_PACKAGES[@]}." || exit 1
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
if ! grep -Eq '(^|[[:space:]])lk2nd-msm8952([[:space:]]|$)' "${DEVICE_PACKAGES[0]}"; then
  fail "The Qualcomm device package does not depend on the expected LK2ND MSM8952 subpackage." || exit 1
fi
if ! grep -Fq 'CONFIG_ARCH_QCOM=y' "$KERNEL_CONFIG"; then
  fail "The Qualcomm aarch64 kernel config does not enable CONFIG_ARCH_QCOM." || exit 1
fi
if ! grep -Eq '^panel_xiaomi_santoni_' "$MODULES_INITFS"; then
  fail "The Qualcomm initramfs module list contains no Santoni panel driver." || exit 1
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
DEVICE_CODENAME="$(sed -n 's/^deviceinfo_codename=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
FLASH_METHOD="$(sed -n 's/^deviceinfo_flash_method=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
DEVICE_ARCH="$(sed -n 's/^deviceinfo_arch=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
DTB_SELECTION="$(sed -n 's/^deviceinfo_dtb=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
BOOT_FILESYSTEM="$(sed -n 's/^deviceinfo_boot_filesystem=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
GENERATE_EXTLINUX="$(sed -n 's/^deviceinfo_generate_extlinux_config=//p' "$LOG_DIR/deviceinfo.txt" | head -n 1)"
if [[ "$DEVICE_CODENAME" != qcom-msm89x7 || "$DEVICE_ARCH" != aarch64 ||
      "$FLASH_METHOD" != fastboot || "$BOOT_FILESYSTEM" != ext2 ||
      "$GENERATE_EXTLINUX" != true || "$DTB_SELECTION" != *qcom/msm8940-* ]]; then
  fail "The generic deviceinfo does not match the expected aarch64/fastboot/ext2/extlinux MSM8940 configuration." || exit 1
fi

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
DTS_BASE="https://raw.githubusercontent.com/$KERNEL_REPO/$KERNEL_TAG/arch/arm64/boot/dts/qcom"
curl --fail --silent --show-error --location --max-time 45 \
  "$DTS_BASE/Makefile" -o "$LOG_DIR/santoni-kernel-dts-makefile.txt"
curl --fail --silent --show-error --location --max-time 45 \
  "$DTS_BASE/msm8940-xiaomi-santoni.dts" -o "$LOG_DIR/santoni-kernel-dts.txt"
if ! grep -Fq 'msm8940-xiaomi-santoni.dtb' "$LOG_DIR/santoni-kernel-dts-makefile.txt"; then
  fail "The pinned Qualcomm kernel Makefile does not build msm8940-xiaomi-santoni.dtb." || exit 1
fi
if ! grep -Fq 'model = "Xiaomi Redmi 4X (santoni)"' "$LOG_DIR/santoni-kernel-dts.txt" ||
   ! grep -Fq 'compatible = "xiaomi,santoni", "qcom,msm8940"' "$LOG_DIR/santoni-kernel-dts.txt"; then
  fail "The pinned kernel DTS does not identify the Xiaomi Redmi 4X (santoni) and Qualcomm MSM8940." || exit 1
fi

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
  printf 'device_package=%s\nkernel_package=%s\n' "${DEVICE_PACKAGES[0]}" "${KERNEL_PACKAGES[0]}"
  printf 'device_codename=%s\ndevice_arch=%s\nflash_method=%s\n' "$DEVICE_CODENAME" "$DEVICE_ARCH" "$FLASH_METHOD"
  printf 'dtb_selection=%s\nboot_filesystem=%s\n' "$DTB_SELECTION" "$BOOT_FILESYSTEM"
  printf 'kernel_source_url=%s\nkernel_source_tag=%s\n' "$KERNEL_URL" "$KERNEL_TAG"
  printf 'santoni_dtb_target=present in kernel Makefile\nsantoni_dts_source=downloaded and non-empty\n'
  printf 'lk2nd_dependency=lk2nd-msm8952\nsantoni_panel_modules:\n'
  grep -E '^panel_xiaomi_santoni_' "$MODULES_INITFS"
  printf '\n--- deviceinfo ---\n'
  cat "$LOG_DIR/deviceinfo.txt"
  printf '\n--- kernel package files ---\n'
  find "$KERNEL_DIR" -maxdepth 2 -type f -printf '%P\n' | sort
} | tee "$LOG_DIR/upstream-inspection.txt"

if [[ ! -s "$PMBOOTSTRAP_SRC/pmbootstrap.py" ]]; then
  fail "The official pmbootstrap checkout does not contain pmbootstrap.py." || exit 1
fi
PMB="$RUNNER_TEMP/pmbootstrap"
ln -sf "$PMBOOTSTRAP_SRC/pmbootstrap.py" "$PMB"
if [[ ! -x "$PMB" ]]; then
  chmod +x "$PMBOOTSTRAP_SRC/pmbootstrap.py"
fi
"$PMB" --version | tee "$LOG_DIR/pmbootstrap-version.txt"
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
for option in --password --split --fde; do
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
ui = none
user = user
work = $WORK_DIR
EOF
chmod 600 "$PMBOOTSTRAP_CONFIG"

PMB_ARGS=(--config "$PMBOOTSTRAP_CONFIG" --aports "$PMAPORTS_SRC" --work "$WORK_DIR" \
  --jobs "$CPU_COUNT" --log "$PMBOOTSTRAP_LOG" --assume-yes)
export WORK_DIR PMAPORTS_SRC
echo "Initializing from the inspected official package definitions."
# pmbootstrap 3.13 asks free-form questions even with --assume-yes.
# Use a pseudo-terminal and accept displayed defaults instead of assuming
# a fixed number or order of prompts. --assume-yes handles confirmations.
python3 - "$PMB" "${PMB_ARGS[@]}" init --shallow-initial-clone <<'PY'
import errno
import os
import pty
import re
import select
import sys

command = sys.argv[1:]
pid, master = pty.fork()
if pid == 0:
    os.execv(command[0], command)

pending = bytearray()
fallbacks = {
    "Work path": os.environ.get("WORK_DIR", ""),
    "pmaports path": os.environ.get("PMAPORTS_SRC", ""),
    "Channel": "edge",
    "Vendor": "qcom",
    "Device codename": "msm89x7",
    "Username": "user",
    "User interface": "none",
    "Extra packages": "none",
    "Choose default locale for installation": "en_US.UTF-8",
    "Device hostname (short form, e.g. 'foo')": "santoni",
}
prompt = re.compile(rb"([^\r\n]{1,300}?)\[([^\]\r\n]*)\]:\s*$")
plain_prompt = re.compile(rb"([^\r\n]{1,300}?):\s*$")
status = None
while True:
    ready, _, _ = select.select([master], [], [], 1.0)
    if ready:
        try:
            chunk = os.read(master, 4096)
        except OSError as exc:
            if exc.errno == errno.EIO:
                break
            raise
        if not chunk:
            break
        sys.stdout.buffer.write(chunk)
        sys.stdout.buffer.flush()
        pending.extend(chunk)
        if len(pending) > 16384:
            del pending[:-8192]

        match = prompt.search(pending)
        if match:
            label = match.group(1).decode("utf-8", "replace").strip()
            shown_default = match.group(2).decode("utf-8", "replace").strip()
            if "/" in shown_default and "y" in shown_default.lower():
                answer = "y"
            else:
                answer = shown_default
            if not answer:
                answer = next((value for key, value in fallbacks.items()
                               if key.lower() in label.lower()), None)
            if answer is None:
                print("\nERROR: Unrecognized pmbootstrap init prompt; refusing "
                      "to guess: " + label, file=sys.stderr, flush=True)
                os.write(master, b"\x04")
                break
            print("\n[CI] Responding to init prompt using the displayed default.",
                  file=sys.stderr, flush=True)
            os.write(master, answer.encode() + b"\n")
            pending.clear()
        else:
            plain = plain_prompt.search(pending)
            if plain:
                label = plain.group(1).decode("utf-8", "replace").strip()
                answer = next((value for key, value in fallbacks.items()
                               if key.lower() in label.lower()), None)
                if answer is not None:
                    print("\n[CI] Responding to init prompt using a configured value.",
                          file=sys.stderr, flush=True)
                    os.write(master, answer.encode() + b"\n")
                    pending.clear()

    done, child_status = os.waitpid(pid, os.WNOHANG)
    if done:
        status = child_status
        break

if status is None:
    _, status = os.waitpid(pid, 0)
os.close(master)
if os.WIFEXITED(status):
    sys.exit(os.WEXITSTATUS(status))
if os.WIFSIGNALED(status):
    sys.exit(128 + os.WTERMSIG(status))
sys.exit(1)
PY
"$PMB" "${PMB_ARGS[@]}" status | tee "$LOG_DIR/pmbootstrap-status.txt"
SELECTED_DEVICE="$("$PMB" "${PMB_ARGS[@]}" config device)"
if [[ "$SELECTED_DEVICE" != *qcom-msm89x7* ]]; then
  fail "pmbootstrap initialized a different device than qcom-msm89x7: $SELECTED_DEVICE" || exit 1
fi
PMAPORTS_SHA_AFTER_INIT="$(git -C "$PMAPORTS_SRC" rev-parse HEAD)"
if [[ "$PMAPORTS_SHA_AFTER_INIT" != "$PMAPORTS_SHA" ]]; then
  fail "pmbootstrap changed the selected pmaports revision during init ($PMAPORTS_SHA_AFTER_INIT != $PMAPORTS_SHA)." || exit 1
fi
echo "Building the CLI-only system with separate boot/root images and no full-disk encryption."
# FDE is disabled by default; intentionally do not pass --fde.
"$PMB" "${PMB_ARGS[@]}" install --password "$PMOS_IMAGE_PASSWORD" --split --filesystem=ext4
echo "Exporting artifacts only; no device operation is performed."
"$PMB" "${PMB_ARGS[@]}" export "$EXPORT_DIR"

while IFS= read -r -d '' path; do
  [[ -f "$path" ]] || continue
  relative="${path#"$EXPORT_DIR"/}"
  mkdir -p "$ARTIFACTS/$(dirname "$relative")"
  cp -L -- "$path" "$ARTIFACTS/$relative"
done < <(find "$EXPORT_DIR" \( -type f -o -type l \) -print0)

mapfile -t EXPORTED_FILES < <(find "$ARTIFACTS" -type f -print | sort)
if (( ${#EXPORTED_FILES[@]} == 0 )); then
  fail "pmbootstrap export completed but produced no regular files." || exit 1
fi

mapfile -t BOOT_CANDIDATES < <(find "$ARTIFACTS" -type f -iname '*boot*.img' -print | sort)
mapfile -t ROOT_CANDIDATES < <(find "$ARTIFACTS" -type f -iname '*root*.img' -print | sort)
if (( ${#BOOT_CANDIDATES[@]} == 0 )); then
  fail "The export does not contain a separate boot-partition image." || exit 1
fi
if (( ${#ROOT_CANDIDATES[@]} == 0 )); then
  # Some pmbootstrap versions name the split root image after the device.
  mapfile -t ROOT_CANDIDATES < <(find "$ARTIFACTS" -type f -iname '*.img' \
    ! -iname '*boot*.img' ! -iname '*lk2nd*.img' -print | sort)
fi
if (( ${#ROOT_CANDIDATES[@]} == 0 )); then
  fail "The export does not contain a root filesystem image." || exit 1
fi

BOOT_FILE="${BOOT_CANDIDATES[0]}"
ROOTFS_FILE="${ROOT_CANDIDATES[0]}"
for path in "$BOOT_FILE" "$ROOTFS_FILE"; do
  if [[ ! -s "$path" ]]; then
    fail "An expected exported image is empty: $path" || exit 1
  fi
done

BOOT_IMAGE="${BOOT_FILE#"$ARTIFACTS"/}"
ROOTFS_IMAGE="${ROOTFS_FILE#"$ARTIFACTS"/}"
BOOT_IMAGE_FORMAT="$(file -b "$BOOT_FILE")"
ROOTFS_FORMAT="$(file -b "$ROOTFS_FILE")"
if ! grep -Eiq 'ext2 filesystem' <<< "$BOOT_IMAGE_FORMAT"; then
  fail "The exported boot partition is not identified as the ext2 filesystem required by deviceinfo (found: $BOOT_IMAGE_FORMAT)." || exit 1
fi
if ! grep -Eiq 'ext4 filesystem' <<< "$ROOTFS_FORMAT"; then
  fail "The exported root filesystem is not identified as ext4 (found: $ROOTFS_FORMAT)." || exit 1
fi
if ! command -v debugfs >/dev/null 2>&1; then
  fail "debugfs is unavailable; cannot inspect the boot filesystem for LK2ND, extlinux, and the Santoni DTB." || exit 1
fi

debugfs -R 'stat /lk2nd.img' "$BOOT_FILE" > "$LOG_DIR/boot-lk2nd-stat.txt" 2>&1
if ! grep -Eq '^Inode: [1-9][0-9]*' "$LOG_DIR/boot-lk2nd-stat.txt"; then
  fail "The exported boot filesystem does not contain /lk2nd.img from the required LK2ND package." || exit 1
fi
debugfs -R 'stat /extlinux/extlinux.conf' "$BOOT_FILE" > "$LOG_DIR/boot-extlinux-stat.txt" 2>&1
if ! grep -Eq '^Inode: [1-9][0-9]*' "$LOG_DIR/boot-extlinux-stat.txt"; then
  fail "The exported boot filesystem does not contain /extlinux/extlinux.conf." || exit 1
fi
debugfs -R 'stat /dtbs/qcom/msm8940-xiaomi-santoni.dtb' "$BOOT_FILE" > "$LOG_DIR/boot-santoni-dtb-stat.txt" 2>&1
if ! grep -Eq '^Inode: [1-9][0-9]*' "$LOG_DIR/boot-santoni-dtb-stat.txt"; then
  fail "The exported boot filesystem does not contain the Santoni MSM8940 device tree blob." || exit 1
fi
LK2ND_IMAGE="${BOOT_IMAGE}:/lk2nd.img"

{
  echo "File and boot-filesystem-content checks only; this does not demonstrate device bootability."
  echo "boot_partition_image:"
  file "$BOOT_FILE"
  echo "root_filesystem_image:"
  file "$ROOTFS_FILE"
  echo "lk2nd_in_boot_partition:"
  cat "$LOG_DIR/boot-lk2nd-stat.txt"
  echo "extlinux_config_in_boot_partition:"
  cat "$LOG_DIR/boot-extlinux-stat.txt"
  echo "santoni_dtb_in_boot_partition:"
  cat "$LOG_DIR/boot-santoni-dtb-stat.txt"
  echo "deviceinfo_dtb_selection=$DTB_SELECTION"
  echo "kernel_source_tag=$KERNEL_TAG"
  echo "export_destination=$EXPORT_DIR"
  echo "all_exported_files:"
  find "$ARTIFACTS" -type f -printf '%P %s bytes\n' | sort
} | tee "$LOG_DIR/image-evidence.txt"
ARTIFACT_CHECK_STATUS="passed: non-empty ext2 boot partition contains lk2nd.img, extlinux.conf, and the Santoni DTB; non-empty ext4 root filesystem exported; SHA256 sums generated. These checks do not prove device bootability."
BOOTABILITY_STATUS="NOT VERIFIED (no device or emulator boot test performed)"

(
  cd "$ARTIFACTS"
  find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 -r sha256sum > SHA256SUMS
)
if [[ ! -s "$ARTIFACTS/SHA256SUMS" ]]; then
  fail "Could not generate SHA256 checksums for exported files." || exit 1
fi

ERROR="none"
RESULT="SUCCESS"
echo "Image artifacts and checksums are ready for upload."
