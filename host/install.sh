#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Kevin Hagy

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
DEVICE=""
PROVISION_READY=true

usage() {
    cat <<'EOF'
Usage: sudo ./host/install.sh [--device /dev/serial/by-id/...]

Options:
  --device PATH  Use this serial device instead of auto-detecting one CP2102.
  -h, --help     Show this help.
EOF
}

die() {
    printf 'install.sh: %s\n' "$*" >&2
    exit 1
}

while (($#)); do
    case "$1" in
        --device)
            (($# >= 2)) || die "--device requires a path"
            DEVICE=$2
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "unknown argument: $1"
            ;;
    esac
done

((EUID == 0)) || die "run this installer as root"

for command in pppd python3 systemctl install cmp cp; do
    command -v "$command" >/dev/null 2>&1 || die "required command not found: $command"
done

if ! command -v nmcli >/dev/null 2>&1; then
    printf 'install.sh: warning: nmcli is missing; provision on another machine or install NetworkManager\n' >&2
    PROVISION_READY=false
fi
if ! python3 -c 'import serial' >/dev/null 2>&1; then
    printf 'install.sh: warning: pyserial is missing; provision on another machine or install it locally\n' >&2
    PROVISION_READY=false
fi

if [[ -z "$DEVICE" ]]; then
    mapfile -t candidates < <(compgen -G '/dev/serial/by-id/*CP210*' || true)
    if ((${#candidates[@]} == 0)); then
        die "no CP2102 serial device found; reconnect it or pass --device PATH"
    fi
    if ((${#candidates[@]} > 1)); then
        printf 'Multiple CP2102 devices found:\n' >&2
        printf '  %s\n' "${candidates[@]}" >&2
        die "pass the intended device with --device PATH"
    fi
    DEVICE=${candidates[0]}
fi

[[ "$DEVICE" == /dev/* ]] || die "serial device must be an absolute /dev path"
[[ -c "$DEVICE" ]] || die "serial device is not present or is not a character device: $DEVICE"

STAGE_DIR=$(mktemp -d)
chmod 0700 "$STAGE_DIR"
trap 'rm -rf "$STAGE_DIR"' EXIT
mkdir -p "$STAGE_DIR/backup"

# Copy the mutable checkout into a root-owned snapshot, then validate it before
# stopping a working service or replacing any installed file.
install -m755 "$SCRIPT_DIR/esp32-wifi-provision" "$STAGE_DIR/esp32-wifi-provision"
install -m644 "$SCRIPT_DIR/esp32-wifi-ppp.service" "$STAGE_DIR/esp32-wifi-ppp.service"
install -m600 "$SCRIPT_DIR/esp32-wifi.pppd" "$STAGE_DIR/esp32-wifi.pppd.in"
cmp -s "$SCRIPT_DIR/esp32-wifi-provision" "$STAGE_DIR/esp32-wifi-provision" || die "provisioning helper changed during staging"
cmp -s "$SCRIPT_DIR/esp32-wifi-ppp.service" "$STAGE_DIR/esp32-wifi-ppp.service" || die "service unit changed during staging"
cmp -s "$SCRIPT_DIR/esp32-wifi.pppd" "$STAGE_DIR/esp32-wifi.pppd.in" || die "pppd template changed during staging"

python3 - "$STAGE_DIR/esp32-wifi.pppd.in" "$STAGE_DIR/esp32-wifi.pppd" "$DEVICE" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text(encoding="utf-8")
if source.count("@SERIAL_DEVICE@") != 1:
    raise SystemExit("pppd template must contain exactly one @SERIAL_DEVICE@ token")
Path(sys.argv[2]).write_text(source.replace("@SERIAL_DEVICE@", sys.argv[3]), encoding="utf-8")
PY
chmod 0600 "$STAGE_DIR/esp32-wifi.pppd"
python3 -m py_compile "$STAGE_DIR/esp32-wifi-provision"
if command -v systemd-analyze >/dev/null 2>&1; then
    systemd-analyze verify "$STAGE_DIR/esp32-wifi-ppp.service"
fi

HELPER_DEST=/usr/local/sbin/esp32-wifi-provision
SERVICE_DEST=/etc/systemd/system/esp32-wifi-ppp.service
PEER_DEST=/etc/ppp/peers/esp32-wifi

backup_file() {
    local source=$1
    local name=$2
    if [[ -e "$source" ]]; then
        cp -a -- "$source" "$STAGE_DIR/backup/$name"
    else
        : > "$STAGE_DIR/backup/$name.absent"
    fi
}

restore_file() {
    local destination=$1
    local name=$2
    rm -f -- "$destination"
    if [[ -e "$STAGE_DIR/backup/$name" ]]; then
        mkdir -p -- "$(dirname -- "$destination")"
        cp -a -- "$STAGE_DIR/backup/$name" "$destination"
    fi
}

backup_file "$HELPER_DEST" helper
backup_file "$SERVICE_DEST" service
backup_file "$PEER_DEST" peer

WAS_ACTIVE=false
if systemctl is-active --quiet esp32-wifi-ppp.service; then
    WAS_ACTIVE=true
fi

apply_install() {
    if $WAS_ACTIVE; then
        systemctl stop esp32-wifi-ppp.service || return 1
    fi
    install -Dm755 "$STAGE_DIR/esp32-wifi-provision" "$HELPER_DEST" || return 1
    install -Dm644 "$STAGE_DIR/esp32-wifi-ppp.service" "$SERVICE_DEST" || return 1
    install -Dm600 "$STAGE_DIR/esp32-wifi.pppd" "$PEER_DEST" || return 1
    systemctl daemon-reload || return 1
}

if ! apply_install; then
    printf 'install.sh: installation failed; restoring previous files\n' >&2
    restore_file "$HELPER_DEST" helper
    restore_file "$SERVICE_DEST" service
    restore_file "$PEER_DEST" peer
    systemctl daemon-reload || true
    if $WAS_ACTIVE; then
        systemctl start esp32-wifi-ppp.service || true
    fi
    exit 1
fi

printf 'Installed ESP32 PPP host files for: %s\n' "$DEVICE"
if $WAS_ACTIVE; then
    printf 'Stopped the previous service instance so the serial port is free for provisioning.\n'
fi
if $PROVISION_READY; then
    cat <<'EOF'
Next steps:
  sudo esp32-wifi-provision
  sudo systemctl enable --now esp32-wifi-ppp.service
EOF
else
    cat <<'EOF'
The PPP service is installed, but local provisioning dependencies are incomplete.
Provision the ESP32 on another Linux machine, or install NetworkManager and pyserial.
After the board is provisioned:
  sudo systemctl enable --now esp32-wifi-ppp.service
EOF
fi
