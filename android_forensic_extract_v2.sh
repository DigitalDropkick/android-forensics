#!/usr/bin/env bash
# =============================================================================
#  android_forensic_extract_v2.sh
#  Digital Dropkick LLC — Logical ADB Extraction for Unrooted Android
#  Combined: metadata, providers, storage, APKs, dumpsys, backup, EXIF, timelines
#  Usage: bash android_forensic_extract_v2.sh
# =============================================================================

RED='\033[0;31m'; GRN='\033[0;32m'; YLW='\033[1;33m'
BLU='\033[1;34m'; CYN='\033[0;36m'; WHT='\033[1;37m'; NC='\033[0m'
banner() { echo -e "\n${BLU}══════════════════════════════════════════════════════${NC}"; echo -e "${WHT}  $1${NC}"; echo -e "${BLU}══════════════════════════════════════════════════════${NC}\n"; }
ok()     { echo -e "${GRN}  ✔  $1${NC}"; }
info()   { echo -e "${CYN}  ➜  $1${NC}"; }
warn()   { echo -e "${YLW}  ⚠  $1${NC}"; }
fail()   { echo -e "${RED}  ✘  $1${NC}"; }
step()   { echo -e "\n${WHT}[ $1 ]${NC}"; }

# =============================================================================
#  PRE-FLIGHT
# =============================================================================
clear
banner "DIGITAL DROPKICK — ANDROID LOGICAL EXTRACTION v2"
echo -e "${YLW}  Before running, confirm the following on the device:${NC}\n"
echo "  1. UNLOCK the device"
echo "  2. Settings → About phone → Software information"
echo "     Tap BUILD NUMBER 7 times  (enter PIN when prompted)"
echo "  3. Settings → Developer options"
echo "     Toggle  USB DEBUGGING  → ON"
echo "     Toggle  STAY AWAKE     → ON"
echo "  4. Plug USB cable in, pull notification shade,"
echo "     switch USB mode to:  FILE TRANSFER (MTP)"
echo "  5. Accept RSA fingerprint prompt when it appears"
echo ""
read -p "  Press ENTER when the device is plugged in and ready..."

# dependency check — warn early, don't block
if ! command -v exiftool &>/dev/null; then
  warn "exiftool NOT installed — EXIF harvest in Phase 5 will be skipped."
  warn "Install with: sudo apt install libimage-exiftool-perl"
  echo ""
fi

# =============================================================================
#  PHASE 0 — DEVICE AUTHORIZATION
# =============================================================================
banner "PHASE 0 — DEVICE AUTHORIZATION"
info "Waiting for authorized device..."

WAIT=0
while true; do
    STATUS=$(adb devices 2>/dev/null | grep -v "List of" | grep -v "^$" | awk '{print $2}')
    if [[ "$STATUS" == "device" ]]; then
        ok "Device authorized"
        break
    elif [[ "$STATUS" == "unauthorized" ]]; then
        warn "Device shows 'unauthorized' — tap ALLOW on the phone"
    elif [[ -z "$STATUS" ]]; then
        warn "No device detected — check cable and USB mode"
    fi
    WAIT=$((WAIT+5))
    [[ $WAIT -ge 120 ]] && { fail "Timed out after 120s. Exiting."; exit 1; }
    sleep 5
done

MODEL=$(adb shell getprop ro.product.model 2>/dev/null | tr -d '\r')
SERIAL=$(adb shell getprop ro.serialno 2>/dev/null | tr -d '\r')
ANDROID=$(adb shell getprop ro.build.version.release 2>/dev/null | tr -d '\r')
BRAND=$(adb shell getprop ro.product.brand 2>/dev/null | tr -d '\r')
BUILD=$(adb shell getprop ro.build.display.id 2>/dev/null | tr -d '\r')

echo ""
ok "Connected:  $BRAND $MODEL"
ok "Serial:     $SERIAL"
ok "Android:    $ANDROID"
ok "Build:      $BUILD"
echo ""

# =============================================================================
#  CASE DIRECTORY
# =============================================================================
SAFE_MODEL=$(echo "$MODEL" | tr ' /' '_')
CASE=~/forensics/${SAFE_MODEL}_$(date +%Y%m%d_%H%M)
mkdir -p "$CASE"/{meta,providers,providers_extra,sdcard,sdcard_Android_data,sdcard_Android_obb,sdcard_Android_media,apks,dumpsys,telephony,screen,backup,extras,analysis,logs}
cd "$CASE" || exit 1

STARTTIME=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
{
  echo "Case Dir:   $CASE"
  echo "Start UTC:  $STARTTIME"
  echo "Model:      $BRAND $MODEL"
  echo "Serial:     $SERIAL"
  echo "Android:    $ANDROID"
  echo "Build:      $BUILD"
  echo "Operator:   $(whoami)@$(hostname)"
} | tee logs/case_info.txt

ok "Case directory: $CASE"

# =============================================================================
#  PHASE 1 — METADATA & CONTENT PROVIDERS
# =============================================================================
banner "PHASE 1 — METADATA & CONTENT PROVIDERS"

step "System properties"
adb shell getprop > meta/getprop.txt && ok "getprop → $(wc -l < meta/getprop.txt) lines"

step "Package lists"
adb shell pm list packages -f  > meta/packages_with_paths.txt
adb shell pm list packages -u  > meta/packages_all_incl_uninstalled.txt
adb shell pm list packages -d  > meta/packages_disabled.txt
adb shell pm list packages -3  > meta/packages_thirdparty.txt
ok "Packages → $(wc -l < meta/packages_thirdparty.txt) third-party apps"

step "System state"
adb shell dumpsys battery > meta/battery.txt
adb shell dumpsys account > meta/accounts.txt
adb shell dumpsys wifi    > meta/wifi.txt
adb shell ps -A           > meta/ps.txt
adb shell ip addr         > meta/ip_addr.txt
adb shell ip route        > meta/ip_route.txt
adb shell netstat -an     > meta/netstat.txt
adb shell ls -laR /sdcard > meta/sdcard_listing.txt 2>logs/sdcard_listing_errors.log
ok "System state captured"

step "Settings"
adb shell settings list system > meta/settings_system.txt
adb shell settings list secure > meta/settings_secure.txt
adb shell settings list global > meta/settings_global.txt
ok "Settings captured"

step "Screen snapshot"
adb exec-out screencap -p > screen/screencap_phase1.png
ok "Screen snapshot saved"

step "Telephony identifiers"
adb shell service call iphonesubinfo 1                > telephony/raw_imei.txt 2>&1
adb shell getprop | grep -iE 'gsm|sim|telephony|ril' > telephony/telephony_props.txt
ok "Telephony captured"

step "Content providers"
providers=(
  "content://call_log/calls|call_log.csv"
  "content://sms|sms.csv"
  "content://mms|mms.csv"
  "content://mms-sms/conversations|mms_sms_conversations.csv"
  "content://contacts/phones|contacts_phones.csv"
  "content://com.android.contacts/data|contacts_data.csv"
  "content://com.android.contacts/raw_contacts|contacts_raw.csv"
  "content://com.android.contacts/groups|contacts_groups.csv"
  "content://com.android.calendar/events|calendar_events.csv"
  "content://com.android.calendar/calendars|calendars.csv"
  "content://com.android.calendar/reminders|calendar_reminders.csv"
  "content://downloads/all_downloads|downloads_all.csv"
  "content://media/external/file|media_files.csv"
  "content://media/external/images/media|media_images.csv"
  "content://media/external/video/media|media_video.csv"
  "content://media/external/audio/media|media_audio.csv"
  "content://user_dictionary/words|user_dictionary.csv"
)

for entry in "${providers[@]}"; do
  URI="${entry%%|*}"; FILE="${entry##*|}"; DEST="providers/$FILE"
  adb shell content query --uri "$URI" > "$DEST" 2>&1
  LINES=$(wc -l < "$DEST")
  if grep -qi "permission\|denied\|error" "$DEST" 2>/dev/null && [[ $LINES -lt 3 ]]; then
    warn "$FILE → permission denied (expected on Android 13+)"
  else
    ok "$FILE → $LINES rows"
  fi
done

step "Browser history (Samsung Internet)"
adb shell content query --uri content://com.sec.android.app.sbrowser.beta.SBrowserProvider/history   > extras/browser_history_samsung.csv 2>&1
adb shell content query --uri com.sec.android.app.sbrowser.SBrowserProvider/bookmarks               > extras/browser_bookmarks_samsung.csv 2>&1
ok "Browser queries attempted"

echo ""
echo -e "${CYN}  Provider summary:${NC}"
wc -l providers/*.csv | sort -rn | head -20
echo ""
ok "Phase 1 complete"
read -p "  Press ENTER to continue to Phase 2 (storage pull)..."

# =============================================================================
#  PHASE 2 — STORAGE PULL
# =============================================================================
banner "PHASE 2 — STORAGE PULL"
warn "This is the long one. Progress updates every 15 seconds."
warn "Do NOT unplug the device."
echo ""

progress_monitor() {
    local TARGET_DIR="$1"; local LABEL="$2"
    while true; do
        sleep 15
        if [[ -d "$TARGET_DIR" ]]; then
            SIZE=$(du -sh "$TARGET_DIR" 2>/dev/null | cut -f1)
            FILES=$(find "$TARGET_DIR" -type f 2>/dev/null | wc -l)
            echo -e "${CYN}  ↳ [$LABEL]  $SIZE  |  $FILES files  |  $(date +%H:%M:%S)${NC}"
        fi
    done
}

step "Pulling /sdcard (main user storage)"
progress_monitor "$CASE/sdcard" "sdcard" & MONITOR_PID=$!
adb pull /sdcard ./sdcard/ 2>&1 | tee logs/pull_sdcard.log
kill $MONITOR_PID 2>/dev/null; wait $MONITOR_PID 2>/dev/null
ok "sdcard → $(du -sh sdcard/ 2>/dev/null | cut -f1)  |  $(find sdcard/ -type f 2>/dev/null | wc -l) files"

step "Pulling /sdcard/Android/data (app sandbox — partial on Android 13+)"
progress_monitor "$CASE/sdcard_Android_data" "Android/data" & MONITOR_PID=$!
adb pull /sdcard/Android/data ./sdcard_Android_data/ 2>&1 | tee logs/pull_android_data.log
kill $MONITOR_PID 2>/dev/null; wait $MONITOR_PID 2>/dev/null
ok "Android/data → $(du -sh sdcard_Android_data/ 2>/dev/null | cut -f1)"

step "Pulling /sdcard/Android/obb and /media"
adb pull /sdcard/Android/obb   ./sdcard_Android_obb/   2>&1 | tee logs/pull_android_obb.log
adb pull /sdcard/Android/media ./sdcard_Android_media/ 2>&1 | tee logs/pull_android_media.log
ok "Android/obb   → $(du -sh sdcard_Android_obb/ 2>/dev/null | cut -f1)"
ok "Android/media → $(du -sh sdcard_Android_media/ 2>/dev/null | cut -f1)"

echo ""
echo -e "${CYN}  Storage summary:${NC}"
du -sh sdcard/ sdcard_Android_data/ sdcard_Android_obb/ sdcard_Android_media/ 2>/dev/null
echo ""
ok "Phase 2 complete"
read -p "  Press ENTER to continue to Phase 3 (APKs + deep dumpsys)..."

# =============================================================================
#  PHASE 3 — APKS + DUMPSYS + LOGCAT + BUGREPORT
# =============================================================================
banner "PHASE 3 — APKS, DUMPSYS, LOGCAT"

step "Pulling all third-party APKs (5-20 min)"
adb shell pm list packages -3 -f | sed 's/^package://' | while IFS='=' read -r apkpath pkg; do
  safename=$(echo "$pkg" | tr '/. ' '___')
  result=$(adb pull "$apkpath" "apks/${safename}.apk" 2>&1)
  if echo "$result" | grep -q "pulled"; then
    echo -e "${GRN}  ✔  ${pkg}${NC}"
  else
    echo -e "${YLW}  ⚠  SKIP: ${pkg}${NC}"
  fi
done
adb shell pm list packages -s -f > apks/_system_packages_inventory.txt
ok "APKs → $(ls apks/*.apk 2>/dev/null | wc -l) pulled | $(du -sh apks/ 2>/dev/null | cut -f1)"

step "Extended dumpsys"
for svc in activity alarm appops batterystats bluetooth_manager device_policy \
           input_method jobscheduler location netpolicy netstats network_management \
           power procstats telephony.registry user window wifi connectivity \
           notification usagestats accessibility; do
  adb shell dumpsys "$svc" > "dumpsys/${svc}.txt" 2>&1
  info "dumpsys $svc → $(du -sh dumpsys/${svc}.txt 2>/dev/null | cut -f1)"
done
adb shell dumpsys activity recents          > dumpsys/activity_recents.txt
adb shell dumpsys activity services         > dumpsys/activity_services.txt
adb shell dumpsys activity processes        > dumpsys/activity_processes.txt
adb shell dumpsys netstats --full           > dumpsys/netstats_full.txt
adb shell dumpsys package                   > dumpsys/package_full.txt
adb shell dumpsys notification --noredact   > dumpsys/notification_full.txt 2>&1
adb shell dpm list-owners                   > dumpsys/dpm_owners.txt 2>&1
ok "Dumpsys → $(du -sh dumpsys/ 2>/dev/null | cut -f1)"

step "Input methods (keyboards — keylogger check)"
adb shell ime list -a                                  > extras/ime_all.txt 2>&1
adb shell settings get secure enabled_input_methods    > extras/ime_enabled.txt 2>&1
ok "Input methods captured"

step "Clipboard"
adb shell service call clipboard 1 > extras/clipboard_raw.txt 2>&1
adb shell dumpsys clipboard        > extras/clipboard_dumpsys.txt 2>&1
ok "Clipboard captured (usually empty on Android 10+ without foreground app)"

step "Logcat"
adb logcat -d        > logs/logcat_main.txt
adb logcat -b all -d > logs/logcat_all.txt
ok "Logcat → $(du -sh logs/logcat_all.txt 2>/dev/null | cut -f1)"

step "Bugreport (takes 2-3 min, phone will look idle)"
adb bugreport logs/bugreport.zip 2>&1 | tee logs/bugreport_cmd.log
ok "Bugreport → $(du -sh logs/bugreport.zip 2>/dev/null | cut -f1)"

step "Final screen snapshot"
adb exec-out screencap -p > screen/screencap_phase3.png
ok "Screen snapshot saved"

echo ""
ok "Phase 3 complete"
read -p "  Press ENTER to continue to Phase 4 (legacy adb backup — prompts on device)..."

# =============================================================================
#  PHASE 4 — LEGACY ADB BACKUP
# =============================================================================
banner "PHASE 4 — LEGACY ADB BACKUP"
warn "Device will prompt: 'Full backup' — tap 'Back up my data' (no password needed)"
warn "This can take 10-30 min depending on app data volume."
warn "Many modern apps opt out — partial results are normal."
read -p "  Press ENTER when ready to trigger the backup prompt..."

adb backup -all -apk -shared -nosystem -f backup/full_backup.ab 2>&1 | tee backup/backup.log
if [[ -s backup/full_backup.ab ]]; then
  ok "Backup → $(du -sh backup/full_backup.ab | cut -f1)"
else
  warn "Backup empty or declined — continuing"
fi

# =============================================================================
#  PHASE 5 — LOCAL ANALYSIS
# =============================================================================
banner "PHASE 5 — LOCAL ANALYSIS (device can be unplugged now)"

step "Scanning for messaging databases (WhatsApp/Signal/Telegram/SMS)"
{
  echo "=== WhatsApp ==="
  find sdcard/ -path '*/WhatsApp/*' -name '*.crypt*' 2>/dev/null
  find sdcard/ -path '*/WhatsApp/Databases/*' 2>/dev/null
  echo ""
  echo "=== Samsung Messages ==="
  find sdcard/ -iname 'mmssms*' 2>/dev/null
  find sdcard/ -iname '*messag*.db*' 2>/dev/null
  echo ""
  echo "=== Signal / Telegram / other ==="
  find sdcard/ -iname 'signal*' 2>/dev/null
  find sdcard/ -iname 'telegram*' 2>/dev/null
  echo ""
  echo "=== Generic .db / .sqlite on user storage ==="
  find sdcard/ -iname '*.db' -o -iname '*.sqlite*' 2>/dev/null
} > analysis/messaging_databases.txt
DB_COUNT=$(grep -cE '\.db|\.crypt|\.sqlite' analysis/messaging_databases.txt)
ok "Found $DB_COUNT potential database/encrypted files"

step "EXIF harvest from pulled images"
if command -v exiftool &>/dev/null; then
  info "Running exiftool on sdcard/ (1-5 min)..."
  exiftool -r -csv -fast2 \
    -FileName -Directory -FileModifyDate -CreateDate -DateTimeOriginal \
    -GPSLatitude -GPSLongitude -GPSAltitude \
    -Make -Model -Software -ImageWidth -ImageHeight \
    sdcard/ 2>/dev/null > analysis/exif_all_images.csv
  IMG_WITH_EXIF=$(tail -n +2 analysis/exif_all_images.csv | wc -l)
  IMG_WITH_GPS=$(awk -F, 'NR>1 && $6!="" && $6!="-" {c++} END {print c+0}' analysis/exif_all_images.csv)
  ok "EXIF → $IMG_WITH_EXIF images, $IMG_WITH_GPS with GPS coords"
else
  warn "exiftool not installed — skipped. Install: sudo apt install libimage-exiftool-perl"
fi

step "App install/update timeline"
if [[ -f dumpsys/package_full.txt ]]; then
  grep -E "Package \[|firstInstallTime|lastUpdateTime" dumpsys/package_full.txt \
    | paste - - - | sed 's/Package \[//; s/\]//g' \
    | awk '{print $1 "\t" $3 "\t" $5}' \
    > analysis/app_install_timeline.tsv
  ok "App timeline → $(wc -l < analysis/app_install_timeline.tsv) apps"
fi

step "User file timeline (most recently modified)"
find sdcard/ -type f -printf '%T@ %TY-%Tm-%Td %TH:%TM  %p\n' 2>/dev/null \
  | sort -rn | cut -d' ' -f2- > analysis/file_timeline_newest_first.txt
ok "File timeline → $(wc -l < analysis/file_timeline_newest_first.txt) files"

step "Hidden folders scan (dot-directories often hide app data)"
find sdcard/ -type d -name '.*' 2>/dev/null > analysis/hidden_dirs.txt
ok "Hidden directories → $(wc -l < analysis/hidden_dirs.txt) found"

step "Thumbnail caches (may hold thumbnails of deleted images)"
find sdcard/ -type d \( -iname '.thumbnails' -o -iname 'thumbnails' -o -iname '.thumb' \) \
  2>/dev/null > analysis/thumbnail_dirs.txt
ok "Thumbnail caches → $(wc -l < analysis/thumbnail_dirs.txt) directories"

# =============================================================================
#  PHASE 6 — HASHING & FINAL VERIFICATION
# =============================================================================
banner "PHASE 6 — INTEGRITY HASHING"
info "Hashing all files for chain of custody (several minutes)..."
find . -type f ! -name hashes.sha256 -exec sha256sum {} \; | sort -k2 > hashes.sha256
HASH_COUNT=$(wc -l < hashes.sha256)
ok "$HASH_COUNT files hashed → hashes.sha256"

ENDTIME=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
echo "End UTC: $ENDTIME" >> logs/case_info.txt

# =============================================================================
#  FINAL REPORT
# =============================================================================
banner "EXTRACTION COMPLETE"
echo -e "${WHT}  Case directory:  $CASE${NC}\n"
echo -e "${CYN}  Storage breakdown:${NC}"
du -sh "$CASE"/* | sort -rh
echo ""
echo -e "${CYN}  Provider row counts:${NC}"
wc -l providers/*.csv 2>/dev/null | sort -rn | head -15
echo ""
echo -e "${CYN}  File type breakdown (sdcard):${NC}"
find sdcard/ -type f | sed 's/.*\.//' | tr '[:upper:]' '[:lower:]' | sort | uniq -c | sort -rn | head -20
echo ""
echo -e "${CYN}  Timeline:${NC}"
echo "  Start:  $STARTTIME"
echo "  End:    $ENDTIME"
echo ""
echo -e "${WHT}  Key analysis files to review:${NC}"
echo "    analysis/exif_all_images.csv          — GPS + timestamps per photo"
echo "    analysis/app_install_timeline.tsv     — when apps installed/updated"
echo "    analysis/file_timeline_newest_first.txt — recent activity patterns"
echo "    analysis/messaging_databases.txt      — WhatsApp/Signal/etc DB locations"
echo "    analysis/thumbnail_dirs.txt           — potential deleted-image recovery"
echo "    dumpsys/notification_full.txt         — notification history"
echo "    dumpsys/accessibility.txt             — spyware indicator check"
echo "    dumpsys/dpm_owners.txt                — device admin apps"
echo ""
echo -e "${GRN}  Total files:  $(find . -type f | wc -l)${NC}"
echo -e "${GRN}  Total size:   $(du -sh . 2>/dev/null | cut -f1)${NC}"
echo -e "${GRN}  Hashes:       hashes.sha256 ($HASH_COUNT entries)${NC}"
echo ""
echo -e "${YLW}  ⚠  Call log capped at 2000 rows by Android's provider limit.${NC}"
echo -e "${YLW}     For older history: request CDR from carrier via subpoena.${NC}"
echo ""
ok "Done. Device can be unplugged."
