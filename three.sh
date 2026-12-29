#!/usr/bin/env bash
# Enable FSD control + disable EU DCAS restrictions by setting QtCarTMServer
# VAPI ConfigBoolValue overrides in its QSettings INI.
#
# Target:  /home/tmserver/.Tesla/car/settings.conf
#          (ConfigValueManager builds $HOME/.Tesla/car/settings.conf from
#           QDir::homePath(); /etc/sv/qtcar-tmserver/run exports HOME=/home/tmserver.
#           It is a QSettings IniFormat file on the dm-crypt home ext4 volume,
#           NOT the dm-verity rootfs).
#
# Keys written under [vapi]:
#   forceHasFSDControl=true          bypasses country whitelist + FSD region check
#   force_disable_DCAS_behavior=true disables EU DCAS limits (speed caps, Drive On Nav, etc.)
#
# Usage (as root on the infotainment):
#   bash enable-fsd-vapi.sh            # apply
#   bash enable-fsd-vapi.sh --dry-run  # show resulting file, change nothing
#   bash enable-fsd-vapi.sh --revert   # restore most recent backup
#
# See investigations/map-fsd-region/fsd_gating_deep_re.md for the RE background.

set -euo pipefail

CONF=/home/tmserver/.Tesla/car/settings.conf
SERVICE=qtcar-tmserver
OWNER_USER=tmserver
OWNER_GROUP=car-creds

DRY_RUN=0
REVERT=0
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --revert)  REVERT=1 ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

if [ "$DRY_RUN" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
    echo "error: must run as root (use --dry-run to preview without root)" >&2
    exit 1
fi

merge_conf() {
    # Reads INI on stdin, writes merged INI to stdout.
    # Rewrites both keys under existing [vapi]; appends [vapi] at EOF if absent.
    awk '
    BEGIN { inv = 0; got_fsd = 0; got_dcas = 0; saw_vapi = 0 }
    /^\[/ {
        if (inv) {
            if (!got_fsd)  { print "forceHasFSDControl=true";          got_fsd  = 1 }
            if (!got_dcas) { print "force_disable_DCAS_behavior=true"; got_dcas = 1 }
        }
        inv = ($0 == "[vapi]")
        if (inv) saw_vapi = 1
        print
        next
    }
    inv && /^forceHasFSDControl=/ {
        print "forceHasFSDControl=true"
        got_fsd = 1
        next
    }
    inv && /^force_disable_DCAS_behavior=/ {
        print "force_disable_DCAS_behavior=true"
        got_dcas = 1
        next
    }
    { print }
    END {
        if (inv) {
            if (!got_fsd)  { print "forceHasFSDControl=true";          got_fsd  = 1 }
            if (!got_dcas) { print "force_disable_DCAS_behavior=true"; got_dcas = 1 }
        } else if (!saw_vapi) {
            print "[vapi]"
            print "forceHasFSDControl=true"
            print "force_disable_DCAS_behavior=true"
        }
    }'
}

if [ "$REVERT" -eq 1 ]; then
    backup=$(ls -1t "$CONF".bak.* 2>/dev/null | head -n 1 || true)
    if [ -z "$backup" ]; then
        echo "error: no backup matching $CONF.bak.* found" >&2
        exit 1
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] would restore $backup -> $CONF"
        exit 0
    fi
    if [ -f "$CONF" ]; then
        cp -a "$CONF" "$CONF.pre-revert.$(date +%s)"
    fi
    sv stop "$SERVICE" || true
    cp -a "$backup" "$CONF"
    chown "$OWNER_USER:$OWNER_GROUP" "$CONF" 2>/dev/null || true
    sync
    sv start "$SERVICE"
    echo "Reverted $CONF from $backup and restarted $SERVICE."
    exit 0
fi

# --- Safety check: /home/tmserver must be the dm-crypt ext4 home volume, not the
# --- read-only dm-verity squashfs rootfs. Abort rather than write to rootfs.
if [ "$DRY_RUN" -eq 0 ]; then
    src_fstype=$(findmnt -no SOURCE,FSTYPE --target /home/tmserver 2>/dev/null || true)
    echo "mount for /home/tmserver: ${src_fstype:-unknown}"
    src=$(printf '%s\n' "$src_fstype" | awk '{print $1}')
    fstype=$(printf '%s\n' "$src_fstype" | awk '{print $2}')
    case "$fstype" in
        ext4) ;;
        *) echo "error: expected ext4 for /home/tmserver, got '$fstype'; refusing to write" >&2; exit 1 ;;
    esac
    case "$src" in
        /dev/mapper/*) ;;
        *) echo "error: expected /dev/mapper/* (dm-crypt home) for /home/tmserver, got '$src'; refusing to write" >&2; exit 1 ;;
    esac
fi

mkdir -p "$(dirname "$CONF")" 2>/dev/null || true
if [ ! -f "$CONF" ] && [ "$DRY_RUN" -eq 0 ]; then
    : > "$CONF"
fi

if [ "$DRY_RUN" -eq 1 ]; then
    tmp=$(mktemp)
    if [ -f "$CONF" ]; then
        merge_conf < "$CONF" > "$tmp"
    else
        : > "$tmp"
        merge_conf < "$tmp" > "$tmp.merged"
        mv "$tmp.merged" "$tmp"
    fi
    echo "--- $CONF (dry-run result) ---"
    cat "$tmp"
    rm -f "$tmp"
    exit 0
fi

# Stop TMServer first so QSettings cannot rewrite stale values on exit.
stopped=0
cleanup() {
    if [ "$stopped" -eq 1 ]; then
        sv start "$SERVICE" || true
    fi
}
trap cleanup EXIT

sv stop "$SERVICE"
stopped=1

backup="$CONF.bak.$(date +%Y%m%d-%H%M%S)"
cp -a "$CONF" "$backup"

tmp="${CONF}.new.$$"
merge_conf < "$CONF" > "$tmp"
mv "$tmp" "$CONF"
chown "$OWNER_USER:$OWNER_GROUP" "$CONF" 2>/dev/null || true
sync

sv start "$SERVICE"
stopped=0

echo "Backup: $backup"
echo "Updated $CONF:"
sed -n '/^\[vapi\]/,/^\[/p' "$CONF" | sed '$d'
echo "Started $SERVICE. Check: sv status $SERVICE"
