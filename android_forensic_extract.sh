#!/usr/bin/env bash
# Digital Dropkick LLC — consent-based logical Android acquisition over ADB.

set -uo pipefail

readonly TOOL_NAME="Digital Dropkick Android Logical Collector"
readonly TOOL_VERSION="3.0.0"
readonly CAPTURE_TIMEOUT='5m'
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
SCRIPT_PATH="${SCRIPT_DIR}/$(basename -- "${BASH_SOURCE[0]}")"
readonly SCRIPT_PATH

if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
  readonly RED='\033[0;31m' GRN='\033[0;32m' YLW='\033[1;33m'
  readonly BLU='\033[1;34m' CYN='\033[0;36m' WHT='\033[1;37m' NC='\033[0m'
else
  readonly RED='' GRN='' YLW='' BLU='' CYN='' WHT='' NC=''
fi

CASE_ID=''
EXAMINER="${USER:-$(id -un)}"
OUTPUT_ROOT="${HOME:-.}/forensics"
REQUESTED_SERIAL=''
SELECTED_SERIAL=''
WAIT_SECONDS=120
AUTHORITY_ACKNOWLEDGED=0
NO_PAUSE=0
LIST_DEVICES=0
SKIP_STORAGE=0
SKIP_APKS=0
SKIP_BUGREPORT=0
SKIP_EXIF=0

CASE_DIR=''
CASE_START_UTC=''
CASE_END_UTC=''
MONITOR_PID=''
FINALIZED=0
HASHING=0
RESULT_OK=0
RESULT_WARN=0
RESULT_BLOCKED=0
RESULT_SKIPPED=0
ADB=()

banner() {
  printf '\n%b==============================================================%b\n' "$BLU" "$NC"
  printf '%b  %s%b\n' "$WHT" "$1" "$NC"
  printf '%b==============================================================%b\n\n' "$BLU" "$NC"
}

ok() { printf '%b  [OK] %s%b\n' "$GRN" "$1" "$NC"; }
info() { printf '%b  [..] %s%b\n' "$CYN" "$1" "$NC"; }
warn() { printf '%b  [WARN] %s%b\n' "$YLW" "$1" "$NC" >&2; }
fail() { printf '%b  [FAIL] %s%b\n' "$RED" "$1" "$NC" >&2; }
step() { printf '\n%b[ %s ]%b\n' "$WHT" "$1" "$NC"; }

die() {
  fail "$1"
  exit "${2:-1}"
}

usage() {
  cat <<'EOF'
Digital Dropkick Android Logical Collector 3.0.0

Usage:
  ./android_forensic_extract.sh [options]

Case options:
  --case-id ID             Case/job identifier (prompted when interactive)
  --examiner NAME          Examiner name (default: current local user)
  --output-root DIR        Case parent directory (default: ~/forensics)
  --acknowledge-authority  Affirm documented owner authority non-interactively

Device options:
  --serial SERIAL          Pin every ADB command to this exact device
  --wait-seconds N         Device authorization timeout (default: 120)
  --list-devices           Print `adb devices -l` and exit

Collection options:
  --skip-storage           Do not pull shared storage
  --skip-apks              Do not pull third-party base/split APKs
  --skip-bugreport         Do not request a bugreport
  --skip-exif              Do not run optional local EXIF analysis
  --no-pause               Do not pause between acquisition phases

Other:
  -h, --help               Show this help

The collector performs a consent-based logical acquisition. It does not root,
unlock, exploit, install to, remount, or bypass access controls on the device.
EOF
}

require_option_value() {
  local option=$1
  local remaining=$2
  ((remaining >= 2)) || die "$option requires a value."
}

parse_args() {
  while (($# > 0)); do
    case $1 in
      --case-id)
        require_option_value "$1" "$#"
        CASE_ID=$2
        shift 2
        ;;
      --examiner)
        require_option_value "$1" "$#"
        EXAMINER=$2
        shift 2
        ;;
      --output-root)
        require_option_value "$1" "$#"
        OUTPUT_ROOT=$2
        shift 2
        ;;
      --serial)
        require_option_value "$1" "$#"
        REQUESTED_SERIAL=$2
        shift 2
        ;;
      --wait-seconds)
        require_option_value "$1" "$#"
        [[ $2 =~ ^[1-9][0-9]*$ ]] || die "--wait-seconds must be a positive integer."
        WAIT_SECONDS=$2
        shift 2
        ;;
      --acknowledge-authority)
        AUTHORITY_ACKNOWLEDGED=1
        shift
        ;;
      --no-pause)
        NO_PAUSE=1
        shift
        ;;
      --list-devices)
        LIST_DEVICES=1
        shift
        ;;
      --skip-storage)
        SKIP_STORAGE=1
        shift
        ;;
      --skip-apks)
        SKIP_APKS=1
        shift
        ;;
      --skip-bugreport)
        SKIP_BUGREPORT=1
        shift
        ;;
      --skip-exif)
        SKIP_EXIF=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      --)
        shift
        (($# == 0)) || die "Unexpected positional arguments: $*"
        ;;
      *)
        die "Unknown option: $1 (use --help)"
        ;;
    esac
  done
}

check_dependencies() {
  local missing=()
  local command_name
  ((BASH_VERSINFO[0] >= 4)) || die "Bash 4 or newer is required."
  for command_name in adb awk basename cat chmod cp date dirname du find grep \
    hostname id mkdir mktemp mv sed sha256sum sleep sort timeout tr uname wc xargs; do
    command -v "$command_name" >/dev/null 2>&1 || missing+=("$command_name")
  done

  ((${#missing[@]} == 0)) || die "Missing required command(s): ${missing[*]}"
}

sanitize_slug() {
  local value
  value=$(printf '%s' "$1" | LC_ALL=C tr -cs 'A-Za-z0-9_-' '_')
  while [[ $value == [_-]* ]]; do value=${value#?}; done
  while [[ $value == *[_-] ]]; do value=${value%?}; done
  value=${value:0:80}
  [[ -n $value ]] || value='unknown'
  printf '%s' "$value"
}

clean_field() {
  local value=$1
  value=${value//$'\t'/ }
  value=${value//$'\n'/ }
  value=${value//$'\r'/ }
  printf '%s' "$value"
}

utc_now() {
  date -u +'%Y-%m-%dT%H:%M:%SZ'
}

pause_between_phases() {
  local message=$1
  if ((NO_PAUSE == 0)) && [[ -t 0 ]]; then
    read -r -p "  Press ENTER to $message..."
  fi
}

confirm_case_inputs() {
  local response

  if [[ -z $CASE_ID ]]; then
    [[ -t 0 ]] || die "--case-id is required for non-interactive use."
    read -r -p '  Case/job ID: ' CASE_ID
  fi
  [[ -n $CASE_ID ]] || die "Case/job ID cannot be empty."
  [[ $CASE_ID != *$'\n'* && $CASE_ID != *$'\r'* ]] || die "Case/job ID cannot contain newlines."
  [[ -n $EXAMINER ]] || die "Examiner cannot be empty."
  [[ $EXAMINER != *$'\n'* && $EXAMINER != *$'\r'* ]] || die "Examiner cannot contain newlines."
  [[ $REQUESTED_SERIAL != *$'\n'* && $REQUESTED_SERIAL != *$'\r'* ]] || die "Serial cannot contain newlines."

  if ((AUTHORITY_ACKNOWLEDGED == 0)); then
    [[ -t 0 ]] || die "Use --acknowledge-authority only after documented authority is confirmed."
    printf '\n'
    warn "Logical acquisition can expose highly sensitive owner data."
    printf '  Confirm that you have current verbal and written authority from the owner.\n'
    read -r -p '  Type I AM AUTHORIZED to continue: ' response
    [[ $response == 'I AM AUTHORIZED' ]] || die "Authority was not affirmed; no collection started."
    AUTHORITY_ACKNOWLEDGED=1
  fi
}

wait_for_selected_device() {
  local deadline=$((SECONDS + WAIT_SECONDS))
  local state=''
  local devices_output=''
  local -a authorized=()

  info "Waiting for an authorized ADB device (timeout: ${WAIT_SECONDS}s)..."
  while ((SECONDS < deadline)); do
    if [[ -n $REQUESTED_SERIAL ]]; then
      state=$(timeout 5s adb -s "$REQUESTED_SERIAL" get-state 2>/dev/null || true)
      if [[ $state == 'device' ]]; then
        SELECTED_SERIAL=$REQUESTED_SERIAL
        break
      fi
    else
      devices_output=$(timeout 5s adb devices 2>/dev/null || true)
      mapfile -t authorized < <(
        awk 'NR > 1 && $2 == "device" {print $1}' <<<"$devices_output"
      )
      if ((${#authorized[@]} == 1)); then
        SELECTED_SERIAL=${authorized[0]}
        break
      elif ((${#authorized[@]} > 1)); then
        adb devices -l >&2
        die "Multiple authorized devices are connected. Re-run with --serial SERIAL."
      fi
    fi
    sleep 2
  done

  if [[ -z $SELECTED_SERIAL ]]; then
    adb devices -l >&2 || true
    if [[ -n $REQUESTED_SERIAL ]]; then
      die "Device '$REQUESTED_SERIAL' did not become authorized within ${WAIT_SECONDS}s."
    fi
    die "No authorized device became available within ${WAIT_SECONDS}s."
  fi

  ADB=(adb -s "$SELECTED_SERIAL")
  ok "Pinned all acquisition commands to serial: $SELECTED_SERIAL"
}

device_prop() {
  local prop=$1
  local value
  value=$(timeout 30s "${ADB[@]}" shell getprop "$prop" 2>/dev/null | tr -d '\r' || true)
  printf '%s' "$value"
}

device_is_available() {
  local state
  state=$(timeout 10s "${ADB[@]}" get-state 2>/dev/null || true)
  [[ $state == 'device' ]]
}

create_case_directory() {
  local model=$1
  local case_slug model_slug timestamp

  case_slug=$(sanitize_slug "$CASE_ID")
  model_slug=$(sanitize_slug "$model")
  timestamp=$(date -u +'%Y%m%dT%H%M%SZ')

  umask 077
  if [[ ! -d $OUTPUT_ROOT ]]; then
    mkdir -p -- "$OUTPUT_ROOT" || die "Cannot create output root: $OUTPUT_ROOT"
    chmod 700 -- "$OUTPUT_ROOT" || die "Cannot secure output root: $OUTPUT_ROOT"
  fi
  [[ -w $OUTPUT_ROOT ]] || die "Output root is not writable: $OUTPUT_ROOT"
  OUTPUT_ROOT=$(cd -- "$OUTPUT_ROOT" && pwd) || die "Cannot resolve output root: $OUTPUT_ROOT"
  CASE_DIR=$(mktemp -d -p "$OUTPUT_ROOT" -- "${case_slug}_${model_slug}_${timestamp}_XXXXXX") \
    || die "Cannot create a unique case directory under: $OUTPUT_ROOT"

  mkdir -p -- "$CASE_DIR"/{analysis,apks,bugreport,dumpsys,logs,meta,providers,reports,screen,storage/shared}
  cp -p -- "$SCRIPT_PATH" "$CASE_DIR/meta/collector_used.sh"
}

relative_artifact() {
  local path=$1
  printf '%s' "${path#"$CASE_DIR"/}"
}

record_result() {
  local status=$1 label=$2 artifact=$3 details=${4:-}
  local status_file="$CASE_DIR/logs/acquisition_status.tsv"

  printf '%s\t%s\t%s\t%s\t%s\n' \
    "$(utc_now)" \
    "$(clean_field "$status")" \
    "$(clean_field "$label")" \
    "$(clean_field "$artifact")" \
    "$(clean_field "$details")" >> "$status_file"

  case $status in
    OK) RESULT_OK=$((RESULT_OK + 1)) ;;
    WARN) RESULT_WARN=$((RESULT_WARN + 1)) ;;
    BLOCKED) RESULT_BLOCKED=$((RESULT_BLOCKED + 1)) ;;
    SKIPPED) RESULT_SKIPPED=$((RESULT_SKIPPED + 1)) ;;
  esac
}

record_command() {
  local label=$1
  shift
  local rendered=''
  printf -v rendered '%q ' "$@"
  rendered=${rendered% }
  printf '%s\t%s\t%s\n' \
    "$(utc_now)" "$(clean_field "$label")" "$(clean_field "$rendered")" \
    >> "$CASE_DIR/logs/commands.tsv"
}

capture_to_file() {
  local label=$1 destination=$2
  shift 2
  local stderr_file="${destination}.stderr.log"
  local rc size

  mkdir -p -- "$(dirname -- "$destination")"
  record_command "$label" "$@"
  if timeout --signal=TERM --kill-after=10s "$CAPTURE_TIMEOUT" \
    "$@" >"$destination" 2>"$stderr_file"; then
    size=$(wc -c < "$destination")
    record_result OK "$label" "$(relative_artifact "$destination")" "bytes=$size"
    ok "$label"
    return 0
  else
    rc=$?
  fi

  size=$(wc -c < "$destination")
  record_result WARN "$label" "$(relative_artifact "$destination")" "exit=$rc bytes=$size stderr=$(relative_artifact "$stderr_file")"
  warn "$label failed (exit $rc); partial output and stderr were retained."
  return "$rc"
}

capture_shell() {
  local label=$1 destination=$2
  shift 2
  capture_to_file "$label" "$destination" "${ADB[@]}" shell "$@"
}

capture_provider() {
  local label=$1 uri=$2 filename=$3
  local destination="$CASE_DIR/providers/$filename"
  local stderr_file="${destination}.stderr.log"
  local rc rows size

  record_command "$label" "${ADB[@]}" shell content query --uri "$uri"
  if timeout --signal=TERM --kill-after=10s "$CAPTURE_TIMEOUT" \
    "${ADB[@]}" shell content query --uri "$uri" >"$destination" 2>"$stderr_file"; then
    rc=0
  else
    rc=$?
  fi
  rows=$(grep -c '^Row:' "$destination" 2>/dev/null || true)
  size=$(wc -c < "$destination")

  if ((rc != 0)) || grep -qiE \
    'Permission Denial|SecurityException|Error while accessing provider|Unknown URI|No content provider' \
    "$destination" "$stderr_file" 2>/dev/null; then
    record_result BLOCKED "$label" "$(relative_artifact "$destination")" "exit=$rc rows=$rows bytes=$size raw_adb_output=true"
    warn "$label was unavailable or permission-blocked; raw response retained."
  else
    record_result OK "$label" "$(relative_artifact "$destination")" "rows=$rows bytes=$size raw_adb_output=true"
    ok "$label ($rows reported rows)"
  fi
}

start_progress_monitor() {
  local target_dir=$1 label=$2
  (
    while sleep 15; do
      local size files
      size=$(du -sh -- "$target_dir" 2>/dev/null | awk '{print $1}')
      files=$(find "$target_dir" -type f 2>/dev/null | wc -l)
      printf '%b  [..] %s: %s, %s files, %s%b\n' \
        "$CYN" "$label" "${size:-0}" "$files" "$(date +'%H:%M:%S')" "$NC"
    done
  ) &
  MONITOR_PID=$!
}

stop_progress_monitor() {
  if [[ -n $MONITOR_PID ]]; then
    kill "$MONITOR_PID" 2>/dev/null || true
    wait "$MONITOR_PID" 2>/dev/null || true
    MONITOR_PID=''
  fi
}

generate_hash_manifest() {
  local temp_manifest
  HASHING=1
  temp_manifest=$(mktemp -p "$OUTPUT_ROOT" '.android-forensics-hashes.XXXXXX') || return 1

  if ! (
    cd -- "$CASE_DIR" || exit 1
    find . -type f ! -path './hashes.sha256' -print0 \
      | LC_ALL=C sort -z \
      | xargs -0 -r sha256sum
  ) > "$temp_manifest"; then
    HASHING=0
    return 1
  fi

  if ! mv -- "$temp_manifest" "$CASE_DIR/hashes.sha256"; then
    HASHING=0
    return 1
  fi
  if ! (cd -- "$CASE_DIR" && sha256sum --check --quiet hashes.sha256); then
    HASHING=0
    return 1
  fi
  HASHING=0
}

write_initial_case_metadata() {
  local brand=$1 model=$2 android=$3 build=$4 device_serial_prop=$5
  local collector_hash
  collector_hash=$(sha256sum "$CASE_DIR/meta/collector_used.sh" | awk '{print $1}')

  CASE_START_UTC=$(utc_now)
  printf 'timestamp_utc\tstatus\tlabel\tartifact\tdetails\n' > "$CASE_DIR/logs/acquisition_status.tsv"
  printf 'timestamp_utc\tlabel\tcommand\n' > "$CASE_DIR/logs/commands.tsv"
  cat > "$CASE_DIR/meta/case_info.txt" <<EOF
Tool: $TOOL_NAME
Tool Version: $TOOL_VERSION
Collector SHA-256: $collector_hash
Case ID: $CASE_ID
Examiner: $EXAMINER
Authority: Operator affirmed current documented owner authority
Acquisition Type: Consent-based logical ADB collection
Start UTC: $CASE_START_UTC
Selected ADB Serial: $SELECTED_SERIAL
Device Reported Serial: $device_serial_prop
Brand: $brand
Model: $model
Android Release: $android
Build: $build
Host: $(hostname)
Host Kernel: $(uname -srmo)
Case Directory: $CASE_DIR
EOF

  capture_to_file "Host ADB version" "$CASE_DIR/meta/host_adb_version.txt" adb version
  capture_to_file "Selected ADB transport" "$CASE_DIR/meta/selected_transport.txt" "${ADB[@]}" get-serialno
}

collect_metadata() {
  banner "PHASE 1 — DEVICE METADATA AND SYSTEM STATE"
  step "Screen state"
  capture_to_file "Initial screenshot" "$CASE_DIR/screen/initial.png" "${ADB[@]}" exec-out screencap -p || true

  step "Identity and clock"
  capture_shell "System properties" "$CASE_DIR/meta/getprop.txt" getprop || true
  capture_shell "Device UTC clock" "$CASE_DIR/meta/device_clock_utc.txt" date -u +'%Y-%m-%dT%H:%M:%SZ' || true
  capture_shell "Device uptime" "$CASE_DIR/meta/uptime.txt" uptime || true

  step "Package inventories"
  capture_shell "Packages with paths" "$CASE_DIR/meta/packages_with_paths.txt" pm list packages -f || true
  capture_shell "All packages including uninstalled" "$CASE_DIR/meta/packages_all_including_uninstalled.txt" pm list packages -u || true
  capture_shell "Disabled packages" "$CASE_DIR/meta/packages_disabled.txt" pm list packages -d || true
  capture_shell "Third-party packages" "$CASE_DIR/meta/packages_third_party.txt" pm list packages -3 || true
  capture_shell "System packages" "$CASE_DIR/meta/packages_system.txt" pm list packages -s || true

  step "Settings and live state"
  capture_shell "System settings" "$CASE_DIR/meta/settings_system.txt" settings list system || true
  capture_shell "Secure settings" "$CASE_DIR/meta/settings_secure.txt" settings list secure || true
  capture_shell "Global settings" "$CASE_DIR/meta/settings_global.txt" settings list global || true
  capture_shell "Process list" "$CASE_DIR/meta/processes.txt" ps -A || true
  capture_shell "Network addresses" "$CASE_DIR/meta/ip_address.txt" ip address show || true
  capture_shell "Network routes" "$CASE_DIR/meta/ip_route.txt" ip route show || true
  capture_shell "Socket state" "$CASE_DIR/meta/sockets.txt" ss -a -n || true
  capture_shell "Battery state" "$CASE_DIR/meta/battery.txt" dumpsys battery || true
  capture_shell "Account service" "$CASE_DIR/meta/accounts.txt" dumpsys account || true
  capture_shell "Wi-Fi service" "$CASE_DIR/meta/wifi.txt" dumpsys wifi || true
  capture_shell "USB service" "$CASE_DIR/meta/usb.txt" dumpsys usb || true
  capture_shell "Shared-storage recursive listing" "$CASE_DIR/meta/shared_storage_listing.txt" ls -laR /sdcard || true

}

collect_providers() {
  banner "PHASE 2 — CONTENT PROVIDER QUERIES"
  warn "Modern Android commonly blocks shell access to protected providers; blocked results are expected and recorded honestly."

  local -a providers=(
    'Call log|content://call_log/calls|call_log.raw.txt'
    'SMS|content://sms|sms.raw.txt'
    'MMS|content://mms|mms.raw.txt'
    'MMS/SMS conversations|content://mms-sms/conversations|mms_sms_conversations.raw.txt'
    'Contact phones|content://com.android.contacts/data/phones|contacts_phones.raw.txt'
    'Contact data|content://com.android.contacts/data|contacts_data.raw.txt'
    'Raw contacts|content://com.android.contacts/raw_contacts|contacts_raw.raw.txt'
    'Contact groups|content://com.android.contacts/groups|contacts_groups.raw.txt'
    'Calendar events|content://com.android.calendar/events|calendar_events.raw.txt'
    'Calendars|content://com.android.calendar/calendars|calendars.raw.txt'
    'Calendar reminders|content://com.android.calendar/reminders|calendar_reminders.raw.txt'
    'Downloads|content://downloads/all_downloads|downloads.raw.txt'
    'Media files|content://media/external/file|media_files.raw.txt'
    'Media images|content://media/external/images/media|media_images.raw.txt'
    'Media video|content://media/external/video/media|media_video.raw.txt'
    'Media audio|content://media/external/audio/media|media_audio.raw.txt'
    'User dictionary|content://user_dictionary/words|user_dictionary.raw.txt'
    'Samsung Internet history|content://com.sec.android.app.sbrowser.SBrowserProvider/history|samsung_browser_history.raw.txt'
    'Samsung Internet bookmarks|content://com.sec.android.app.sbrowser.SBrowserProvider/bookmarks|samsung_browser_bookmarks.raw.txt'
  )
  local entry label remainder uri filename

  for entry in "${providers[@]}"; do
    label=${entry%%|*}
    remainder=${entry#*|}
    uri=${remainder%%|*}
    filename=${entry##*|}
    capture_provider "$label" "$uri" "$filename"
  done
}

collect_storage() {
  banner "PHASE 3 — SHARED STORAGE"
  local destination="$CASE_DIR/storage/shared"
  local log_file="$CASE_DIR/logs/pull_shared_storage.log"
  local rc size files

  if ((SKIP_STORAGE == 1)); then
    record_result SKIPPED "Shared-storage pull" "storage/shared" "operator option"
    warn "Shared-storage pull skipped by option."
    return
  fi

  warn "This can take a long time. Do not disconnect the device."
  info "Using adb pull -a to preserve timestamps and modes where Android exposes them."
  record_command "Shared-storage pull" "${ADB[@]}" pull -a /sdcard/. "$destination/"
  start_progress_monitor "$destination" "shared storage"
  if timeout --signal=TERM --kill-after=30s 12h \
    "${ADB[@]}" pull -a /sdcard/. "$destination/" >"$log_file" 2>&1; then
    rc=0
  else
    rc=$?
  fi
  stop_progress_monitor

  size=$(du -sh -- "$destination" 2>/dev/null | awk '{print $1}')
  files=$(find "$destination" -type f 2>/dev/null | wc -l)
  if ((rc == 0)); then
    record_result OK "Shared-storage pull" "storage/shared" "files=$files size=${size:-0} log=$(relative_artifact "$log_file")"
    ok "Shared storage: $files files, ${size:-0}"
  else
    record_result WARN "Shared-storage pull" "storage/shared" "exit=$rc files=$files size=${size:-0} log=$(relative_artifact "$log_file")"
    warn "Storage pull was partial or failed (exit $rc); all received files and the transfer log were retained."
  fi
}

collect_apks() {
  banner "PHASE 4 — THIRD-PARTY BASE AND SPLIT APKS"
  local inventory="$CASE_DIR/meta/packages_third_party.txt"
  local manifest="$CASE_DIR/apks/pulled_apks.tsv"
  local package line path_output rc package_dir remote_path base_name destination log_file
  local package_count=0 apk_count=0 failed_count=0 index valid_path_count

  printf 'package\tdevice_path\tlocal_path\tstatus\n' > "$manifest"
  if ((SKIP_APKS == 1)); then
    record_result SKIPPED "Third-party APK pull" "apks" "operator option"
    warn "Third-party APK pull skipped by option."
    return
  fi
  if [[ ! -s $inventory ]]; then
    record_result WARN "Third-party APK pull" "apks" "package inventory missing or empty"
    warn "No third-party package inventory was available."
    return
  fi

  while IFS= read -r line; do
    line=${line%$'\r'}
    [[ $line == package:* ]] || continue
    package=${line#package:}
    [[ $package =~ ^[A-Za-z0-9._]+$ ]] || {
      record_result WARN "APK package name" "apks" "rejected unsafe package value"
      continue
    }

    package_count=$((package_count + 1))
    package_dir="$CASE_DIR/apks/$package"
    mkdir -p -- "$package_dir"
    record_command "APK paths: $package" "${ADB[@]}" shell pm path "$package"
    if path_output=$(timeout 1m "${ADB[@]}" shell pm path "$package" 2>&1); then
      rc=0
    else
      rc=$?
    fi
    printf '%s\n' "$path_output" > "$package_dir/device_paths.txt"
    if ((rc != 0)); then
      failed_count=$((failed_count + 1))
      printf '%s\t\t%s\tpm-path-exit-%s\n' "$package" "$(relative_artifact "$package_dir/device_paths.txt")" "$rc" >> "$manifest"
      continue
    fi

    index=0
    valid_path_count=0
    while IFS= read -r remote_path; do
      remote_path=${remote_path%$'\r'}
      [[ $remote_path == package:* ]] || continue
      remote_path=${remote_path#package:}
      if [[ $remote_path != /* || $remote_path == *$'\t'* ]]; then
        failed_count=$((failed_count + 1))
        printf '%s\t%s\t\trejected-device-path\n' "$package" "$(clean_field "$remote_path")" >> "$manifest"
        continue
      fi
      base_name=$(basename -- "$remote_path")
      if [[ ! $base_name =~ ^[A-Za-z0-9._=-]+\.apk$ ]]; then
        failed_count=$((failed_count + 1))
        printf '%s\t%s\t\trejected-apk-name\n' "$package" "$(clean_field "$remote_path")" >> "$manifest"
        continue
      fi
      index=$((index + 1))
      valid_path_count=$((valid_path_count + 1))
      destination="$package_dir/$(printf '%02d' "$index")-$base_name"
      log_file="${destination}.pull.log"
      record_command "APK pull: $package" "${ADB[@]}" pull -a "$remote_path" "$destination"
      if timeout --signal=TERM --kill-after=10s 10m \
        "${ADB[@]}" pull -a "$remote_path" "$destination" >"$log_file" 2>&1; then
        apk_count=$((apk_count + 1))
        printf '%s\t%s\t%s\tok\n' "$package" "$remote_path" "$(relative_artifact "$destination")" >> "$manifest"
      else
        rc=$?
        failed_count=$((failed_count + 1))
        printf '%s\t%s\t%s\texit-%s\n' "$package" "$remote_path" "$(relative_artifact "$destination")" "$rc" >> "$manifest"
      fi
    done <<< "$path_output"
    if ((valid_path_count == 0)); then
      failed_count=$((failed_count + 1))
      printf '%s\t\t%s\tno-exposed-apk-paths\n' "$package" "$(relative_artifact "$package_dir/device_paths.txt")" >> "$manifest"
    fi
  done < "$inventory"

  if ((failed_count == 0)); then
    record_result OK "Third-party APK pull" "apks" "packages=$package_count apk_files=$apk_count"
    ok "Pulled $apk_count base/split APK files from $package_count packages."
  else
    record_result WARN "Third-party APK pull" "apks" "packages=$package_count apk_files=$apk_count failures=$failed_count"
    warn "APK collection completed with $failed_count failed path(s); see $(relative_artifact "$manifest")."
  fi
}

collect_deep_state() {
  banner "PHASE 5 — DEEP SYSTEM STATE, LOGS, AND BUGREPORT"
  local -a services=(
    accessibility activity alarm appops batterystats battery bluetooth_manager
    connectivity device_policy input_method jobscheduler location netpolicy netstats
    network_management notification package power procstats role telecom
    telephony.registry usb usagestats user window wifi
  )
  local service safe_service

  capture_shell "Dumpsys service inventory" "$CASE_DIR/dumpsys/_service_list.txt" dumpsys -l || true
  for service in "${services[@]}"; do
    safe_service=${service//./_}
    capture_shell "dumpsys $service" "$CASE_DIR/dumpsys/${safe_service}.txt" dumpsys "$service" || true
  done

  step "Focused state"
  capture_shell "Activity recents" "$CASE_DIR/dumpsys/activity_recents.txt" dumpsys activity recents || true
  capture_shell "Activity processes" "$CASE_DIR/dumpsys/activity_processes.txt" dumpsys activity processes || true
  capture_shell "Full network statistics" "$CASE_DIR/dumpsys/netstats_full.txt" dumpsys netstats --full || true
  capture_shell "Unredacted notification state" "$CASE_DIR/dumpsys/notification_noredact.txt" dumpsys notification --noredact || true
  capture_shell "Device-policy owners" "$CASE_DIR/dumpsys/device_policy_owners.txt" dpm list-owners || true
  capture_shell "Input methods" "$CASE_DIR/dumpsys/input_methods.txt" ime list -a || true
  capture_shell "Android users" "$CASE_DIR/dumpsys/users.txt" pm list users || true
  capture_shell "Dropbox event log" "$CASE_DIR/dumpsys/dropbox.txt" dumpsys dropbox --print || true
  capture_to_file "All logcat buffers" "$CASE_DIR/logs/logcat_all.txt" "${ADB[@]}" logcat -b all -d -v threadtime || true
  capture_to_file "Final screenshot" "$CASE_DIR/screen/final.png" "${ADB[@]}" exec-out screencap -p || true

  collect_bugreport
}

collect_bugreport() {
  local destination="$CASE_DIR/bugreport/bugreport.zip"
  local log_file="$CASE_DIR/logs/bugreport_command.log"
  local rc size

  if ((SKIP_BUGREPORT == 1)); then
    record_result SKIPPED "Bugreport" "bugreport" "operator option"
    warn "Bugreport skipped by option."
    return
  fi

  step "Bugreport (15-minute safety timeout)"
  info "The device may appear idle while Android builds the report."
  record_command "Bugreport" "${ADB[@]}" bugreport "$destination"
  if timeout --signal=TERM --kill-after=30s 15m \
    "${ADB[@]}" bugreport "$destination" >"$log_file" 2>&1; then
    rc=0
  else
    rc=$?
  fi
  size=$(du -h -- "$destination" 2>/dev/null | awk '{print $1}')
  if ((rc == 0)) && [[ -s $destination ]]; then
    record_result OK "Bugreport" "$(relative_artifact "$destination")" "size=${size:-unknown} log=$(relative_artifact "$log_file")"
    ok "Bugreport saved (${size:-unknown})."
  else
    record_result WARN "Bugreport" "bugreport" "exit=$rc size=${size:-0} log=$(relative_artifact "$log_file")"
    warn "Bugreport failed, timed out, or produced no archive; command log retained."
  fi
}

generate_package_timeline() {
  local source_file="$CASE_DIR/dumpsys/package.txt"
  local destination="$CASE_DIR/analysis/app_install_timeline.tsv"
  [[ -s $source_file ]] || return 0

  awk '
    BEGIN { print "package\tfirst_install_time\tlast_update_time" }
    function emit() {
      if (package_name != "") print package_name "\t" first_install "\t" last_update
    }
    /^[[:space:]]*Package \[/ {
      emit()
      package_name = $0
      sub(/^.*Package \[/, "", package_name)
      sub(/\].*$/, "", package_name)
      first_install = ""
      last_update = ""
      next
    }
    /firstInstallTime=/ {
      first_install = $0
      sub(/^.*firstInstallTime=/, "", first_install)
      next
    }
    /lastUpdateTime=/ {
      last_update = $0
      sub(/^.*lastUpdateTime=/, "", last_update)
      next
    }
    END { emit() }
  ' "$source_file" > "$destination"
  record_result OK "App install timeline" "$(relative_artifact "$destination")" "rows=$(($(wc -l < "$destination") - 1))"
}

run_local_analysis() {
  banner "PHASE 6 — LOCAL ANALYSIS"
  local shared="$CASE_DIR/storage/shared"
  local destination image_rows
  local -a exif_command=()

  if [[ -d $shared ]]; then
    destination="$CASE_DIR/analysis/file_timeline_newest_first.txt"
    find "$shared" -type f -printf '%T@  %TY-%Tm-%TdT%TH:%TM:%TS%Tz  %p\n' 2>/dev/null \
      | LC_ALL=C sort -rn > "$destination"
    record_result OK "Shared-file timeline" "$(relative_artifact "$destination")" "rows=$(wc -l < "$destination") host_mtime_from_adb_pull=true"

    destination="$CASE_DIR/analysis/database_candidates.txt"
    find "$shared" -type f \( -iname '*.db' -o -iname '*.db-*' -o -iname '*.sqlite' \
      -o -iname '*.sqlite3' -o -iname '*.crypt*' \) -print 2>/dev/null \
      | LC_ALL=C sort > "$destination"
    record_result OK "Database candidate inventory" "$(relative_artifact "$destination")" "rows=$(wc -l < "$destination")"

    destination="$CASE_DIR/analysis/hidden_directories.txt"
    find "$shared" -type d -name '.*' -print 2>/dev/null | LC_ALL=C sort > "$destination"
    record_result OK "Hidden-directory inventory" "$(relative_artifact "$destination")" "rows=$(wc -l < "$destination")"

    destination="$CASE_DIR/analysis/thumbnail_directories.txt"
    find "$shared" -type d \( -iname '.thumbnails' -o -iname 'thumbnails' -o -iname '.thumb' \) \
      -print 2>/dev/null | LC_ALL=C sort > "$destination"
    record_result OK "Thumbnail-directory inventory" "$(relative_artifact "$destination")" "rows=$(wc -l < "$destination")"
  fi

  generate_package_timeline

  if ((SKIP_EXIF == 1)); then
    record_result SKIPPED "EXIF analysis" "analysis" "operator option"
  elif ! command -v exiftool >/dev/null 2>&1; then
    record_result SKIPPED "EXIF analysis" "analysis" "optional exiftool not installed"
    warn "exiftool is not installed; EXIF analysis was skipped."
  elif ((SKIP_STORAGE == 1)); then
    record_result SKIPPED "EXIF analysis" "analysis" "shared storage was skipped"
  else
    destination="$CASE_DIR/analysis/exif_images.csv"
    exif_command=(exiftool -r -csv -fast2 \
      -FileName -Directory -FileSize -FileModifyDate -CreateDate -DateTimeOriginal \
      -GPSLatitude -GPSLongitude -GPSAltitude -Make -Model -Software \
      "$shared")
    record_command "EXIF analysis" "${exif_command[@]}"
    if timeout --signal=TERM --kill-after=30s 2h \
      "${exif_command[@]}" >"$destination" 2>"${destination}.stderr.log"; then
      image_rows=$(($(wc -l < "$destination") - 1))
      ((image_rows < 0)) && image_rows=0
      record_result OK "EXIF analysis" "$(relative_artifact "$destination")" "rows=$image_rows"
      ok "EXIF analysis: $image_rows rows."
    else
      record_result WARN "EXIF analysis" "$(relative_artifact "$destination")" "exiftool failed; stderr retained"
      warn "EXIF analysis failed; partial CSV and stderr were retained."
    fi
  fi
}

write_final_report() {
  local case_status=$1
  local file_count total_size expected_hash_count
  file_count=$(find "$CASE_DIR" -type f ! -path "$CASE_DIR/hashes.sha256" | wc -l)
  total_size=$(du -sh -- "$CASE_DIR" 2>/dev/null | awk '{print $1}')
  expected_hash_count=$file_count
  [[ -e $CASE_DIR/reports/summary.txt ]] || expected_hash_count=$((expected_hash_count + 1))

  cat > "$CASE_DIR/reports/summary.txt" <<EOF
$TOOL_NAME $TOOL_VERSION

Case ID: $CASE_ID
Status: $case_status
Start UTC: $CASE_START_UTC
End UTC: $CASE_END_UTC
Selected ADB Serial: $SELECTED_SERIAL
Examiner: $EXAMINER

Collection results before hashing:
  OK: $RESULT_OK
  WARN: $RESULT_WARN
  BLOCKED: $RESULT_BLOCKED
  SKIPPED: $RESULT_SKIPPED

Case files before this report and manifest: $file_count
Case size before this report and manifest: ${total_size:-unknown}
Expected hash entries after this report: $expected_hash_count

Review first:
  logs/acquisition_status.tsv
  meta/case_info.txt
  analysis/app_install_timeline.tsv
  analysis/file_timeline_newest_first.txt
  analysis/database_candidates.txt
  dumpsys/accessibility.txt
  dumpsys/device_policy.txt
  dumpsys/notification_noredact.txt
  hashes.sha256

Important limitations:
  This is a logical ADB collection, not a physical image.
  Android permissions and scoped storage can block protected app/provider data.
  ADB activity and manual USB-debugging setup can change device state and logs.
  Host mtimes are preserved with adb pull -a where the device/transport supports it.
EOF
}

finalize_case() {
  local requested_status=$1
  local case_status=$requested_status

  stop_progress_monitor
  CASE_END_UTC=$(utc_now)
  if [[ $requested_status == 'COMPLETE' ]] && ((RESULT_WARN > 0)); then
    case_status='COMPLETE_WITH_WARNINGS'
  fi

  record_result OK "Case finalization" "reports/summary.txt" "status=$case_status"
  cat >> "$CASE_DIR/meta/case_info.txt" <<EOF
End UTC: $CASE_END_UTC
Status: $case_status
Results: OK=$RESULT_OK WARN=$RESULT_WARN BLOCKED=$RESULT_BLOCKED SKIPPED=$RESULT_SKIPPED
EOF
  write_final_report "$case_status"

  banner "PHASE 7 — SHA-256 MANIFEST AND VERIFICATION"
  info "Finalizing all metadata, hashing every regular case file, then verifying the manifest."
  if ! generate_hash_manifest; then
    fail "Hash manifest generation or verification failed. The case is not finalized."
    return 1
  fi

  FINALIZED=1
  ok "Hash manifest verified: $(wc -l < "$CASE_DIR/hashes.sha256") entries"
  banner "ACQUISITION $case_status"
  printf '  Case directory: %s\n' "$CASE_DIR"
  printf '  Verify later:   (cd %q && sha256sum --check hashes.sha256)\n' "$CASE_DIR"
}

abort_handler() {
  local signal_name=$1
  trap - INT TERM
  stop_progress_monitor

  if [[ -n $CASE_DIR && -d $CASE_DIR && $FINALIZED -eq 0 && $HASHING -eq 0 ]]; then
    CASE_END_UTC=$(utc_now)
    record_result WARN "Acquisition interrupted" "" "signal=$signal_name"
    cat >> "$CASE_DIR/meta/case_info.txt" <<EOF
End UTC: $CASE_END_UTC
Status: INTERRUPTED
Signal: $signal_name
EOF
    write_final_report 'INTERRUPTED'
    if generate_hash_manifest; then
      warn "Interrupted case retained and its partial contents were hashed."
    else
      warn "Interrupted case retained, but partial hash finalization failed."
    fi
  fi
  fail "Acquisition interrupted by $signal_name."
  exit 130
}

main() {
  local brand model android build device_serial_prop exit_code=0

  parse_args "$@"
  check_dependencies
  if ((LIST_DEVICES == 1)); then
    adb devices -l
    return
  fi

  clear 2>/dev/null || true
  banner "$TOOL_NAME v$TOOL_VERSION"
  printf '  Scope: consent-based logical acquisition of data exposed to the ADB shell.\n'
  printf '  It does not root, exploit, unlock, install, remount, or bypass Android controls.\n\n'
  confirm_case_inputs
  wait_for_selected_device

  brand=$(device_prop ro.product.brand)
  model=$(device_prop ro.product.model)
  android=$(device_prop ro.build.version.release)
  build=$(device_prop ro.build.display.id)
  device_serial_prop=$(device_prop ro.serialno)
  [[ -n $model ]] || model='unknown-android'

  create_case_directory "$model"
  trap 'abort_handler INT' INT
  trap 'abort_handler TERM' TERM
  write_initial_case_metadata "$brand" "$model" "$android" "$build" "$device_serial_prop"

  ok "Connected: ${brand:-unknown} $model (Android ${android:-unknown})"
  ok "Private case directory: $CASE_DIR"
  warn "Keep the device unlocked. The operator should restore Developer options after collection."

  collect_metadata
  pause_between_phases "continue to provider queries"
  if ! device_is_available; then
    warn "Device disconnected after metadata collection. Finalizing partial case."
    finalize_case 'PARTIAL_DEVICE_DISCONNECTED' || true
    return 2
  fi

  collect_providers
  pause_between_phases "continue to shared-storage acquisition"
  if ! device_is_available; then
    warn "Device disconnected after provider queries. Finalizing partial case."
    finalize_case 'PARTIAL_DEVICE_DISCONNECTED' || true
    return 2
  fi

  collect_storage
  pause_between_phases "continue to APK acquisition"
  if ! device_is_available; then
    warn "Device disconnected after storage acquisition. Finalizing partial case."
    finalize_case 'PARTIAL_DEVICE_DISCONNECTED' || true
    return 2
  fi

  collect_apks
  pause_between_phases "continue to deep system collection"
  if ! device_is_available; then
    warn "Device disconnected after APK acquisition. Finalizing partial case."
    finalize_case 'PARTIAL_DEVICE_DISCONNECTED' || true
    return 2
  fi

  collect_deep_state
  banner "DEVICE COLLECTION COMPLETE"
  info "The device may now be disconnected; remaining work is local analysis and hashing."
  run_local_analysis

  if ! finalize_case 'COMPLETE'; then
    return 1
  fi
  ((RESULT_WARN == 0)) || exit_code=2
  return "$exit_code"
}

if [[ ${ANDROID_FORENSICS_SOURCE_ONLY:-0} != '1' ]]; then
  main "$@"
fi
