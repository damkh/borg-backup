#!/usr/bin/env bash
set -Eeuo pipefail

# =========================
# CONFIG
# =========================
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${ENV_FILE:-${SCRIPT_DIR}/.env}"

if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck source=/dev/null
  source "$ENV_FILE"
  set +a
fi

SRC_DIR="${SRC_DIR:-/path/to/backup/src}"
SRC_TAG="${SRC_TAG:-nextcloud_data}"

WIN_HOST="${WIN_HOST:-10.10.10.10}"
WIN_SHARE="${WIN_SHARE:-win_share_name}"
MOUNT_POINT="${MOUNT_POINT:-/mnt/win_backup}"

# SMB credentials file (recommended)
CRED_FILE="${CRED_FILE:-/root/.smbcredentials}"
SMB_OPTS="${SMB_OPTS:-credentials=${CRED_FILE},vers=3.0,sec=ntlmssp,iocharset=utf8,noperm,serverino,actimeo=30,cache=strict}"

# Borg repo on SMB
BORG_REPO="${BORG_REPO:-${MOUNT_POINT}/borg-repo}"
HOST_TAG="${HOST_TAG:-$(hostname -s)}"

# Retention
KEEP_DAYS="${KEEP_DAYS:-14}"

# Borg tuning (logical chunks inside borg; max chunk <= 3G)
BORG_COMPRESSION="${BORG_COMPRESSION:-zstd,3}"
BORG_CHUNKER_PARAMS="${BORG_CHUNKER_PARAMS:-buzhash,19,23,21,4095}"

# Borg cache (important for large repos)
BORG_CACHE_DIR="${BORG_CACHE_DIR:-/var/cache/borg}"

# Borg passphrase
# Best practice: store in root-only env/file, not hardcoded.
: "${BORG_PASSPHRASE:?BORG_PASSPHRASE is not set (export it before running)}"
export BORG_CACHE_DIR
export BORG_PASSPHRASE
export BORG_REPO

# Telegram
TG_CHAT_ID="${TG_CHAT_ID:-}"
TG_BOT_TOKEN="${TG_BOT_TOKEN:-}"

# Full backup on Saturday (date +%u: 1..7 Mon..Sun; Sat=6)
FULL_BACKUP_DOW="${FULL_BACKUP_DOW:-6}"

# =========================
# GLOBAL STATE
# =========================
START_TS="$(date '+%F %T')"
STATUS="✅"
ARCHIVE_NAME=""
ARCHIVE_PATH=""
ARCHIVE_SIZE="N/A"
SMB_MOUNTED_BY_SCRIPT=false
#BACKUP_KIND=""

# =========================
# HELPERS
# =========================
log() { echo "[$(date '+%F %T')] $*" >&2; }
die() { echo "ERROR: $*" >&2; exit 1; }

send_telegram() {
  local text="$1"
  [[ -z "$TG_BOT_TOKEN" || -z "$TG_CHAT_ID" ]] && return 0
  command -v curl >/dev/null || return 0

  curl -sS -X POST "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage" \
    -d "chat_id=${TG_CHAT_ID}" \
    -d parse_mode="HTML" -d disable_web_page_preview="True" \
    --data-urlencode "text=${text}" \
    >/dev/null || true
}

is_mounted() {
  mountpoint -q "$MOUNT_POINT"
}

should_run_full_today() {
  local dow
  dow="$(date +%u)"
  [[ "$dow" -eq "$FULL_BACKUP_DOW" ]]
}

require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Run as root (needed for mount/umount)."
}

ensure_deps() {
  for c in borg mount umount mountpoint date awk stat find; do
    command -v "$c" >/dev/null || die "Missing dependency: $c"
  done
  command -v mount.cifs >/dev/null || die "Missing mount.cifs (install cifs-utils)"
  [[ -f "$CRED_FILE" ]] || die "Missing credentials file: $CRED_FILE"
}

mount_smb() {
  mkdir -p "$MOUNT_POINT"

  if is_mounted; then
    log "SMB already mounted: $MOUNT_POINT"
    SMB_MOUNTED_BY_SCRIPT=false
    return 0
  fi

  log "Mounting SMB: //$WIN_HOST/$WIN_SHARE -> $MOUNT_POINT"
  mount -t cifs "//${WIN_HOST}/${WIN_SHARE}" "$MOUNT_POINT" -o "$SMB_OPTS"
  SMB_MOUNTED_BY_SCRIPT=true
  log "Mounted."
}

umount_smb() {
  if [[ "$SMB_MOUNTED_BY_SCRIPT" == true ]]; then
    if is_mounted; then
      log "Unmounting SMB: $MOUNT_POINT"
      umount "$MOUNT_POINT" || true
    fi
  else
    log "SMB was mounted before script start — leaving mounted."
  fi
}

compute_archive_info() {
  # Try to compute archive size for telegram; don't fail script if it can't.
  if [[ -n "$ARCHIVE_NAME" ]]; then
    ARCHIVE_PATH="${BORG_REPO}::${ARCHIVE_NAME}"
    ARCHIVE_SIZE="$(
      borg info "$BORG_REPO"::"$ARCHIVE_NAME" 2>/dev/null |
        awk '
          /^This archive:/ && NF >= 6 { print $5 " " $6; exit }
          /^This archive:/ { in_archive = 1; next }
          in_archive && /Original size/ && /Compressed size/ { getline; print $3 " " $4; exit }
        ' || true
    )"
    [[ -n "$ARCHIVE_SIZE" ]] || ARCHIVE_SIZE="N/A"
  fi
}

notify() {
  local finish_ts
  finish_ts="$(date '+%F %T')"

  compute_archive_info

  local msg
  
#    cat <<EOF
  msg="
<b>${HOST_TAG}</b>
    Backup status: ${STATUS} Borg
    Backup path: ${ARCHIVE_PATH:-N/A}
    Backup started: ${START_TS}
    Backup finished: ${finish_ts}
    Backup size: ${ARCHIVE_SIZE}
"
#EOF
  send_telegram "$msg"
}

cleanup() {
  # Ensure telegram notification + unmount always happen
  notify || true
  umount_smb || true
}
trap cleanup EXIT

# =========================
# MAIN
# =========================
main() {
  require_root
  ensure_deps
  [[ -d "$SRC_DIR" ]] || die "Source directory not found: $SRC_DIR"
  mkdir -p "$BORG_CACHE_DIR"

  mount_smb

#  if should_run_full_today; then
#    BACKUP_KIND="FULL"
#  else
#    BACKUP_KIND="INCREMENTAL"
#  fi

  ARCHIVE_NAME="${HOST_TAG}-$(date '+%F_%H-%M-%S')"_"$SRC_TAG"

  log "Creating archive: $ARCHIVE_NAME"
  if ! borg create \
    --stats \
    --compression "$BORG_COMPRESSION" \
    --chunker-params "$BORG_CHUNKER_PARAMS" \
    ::"$ARCHIVE_NAME" \
    "$SRC_DIR"; then
    STATUS="FAIL"
  fi

  log "Pruning archives: keep within ${KEEP_DAYS} days"
  if ! borg prune \
    --keep-within "${KEEP_DAYS}d" \
    --list; then
    STATUS="FAIL"
  fi

  # Repository integrity check (repository-only to avoid long full data verify over SMB)
  log "Checking repository integrity (repository-only)"
  if ! borg check --repository-only; then
    STATUS="FAIL"
  fi

  log "Done: ${STATUS}"
}

main "$@"
