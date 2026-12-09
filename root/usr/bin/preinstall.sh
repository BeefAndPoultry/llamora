#!/bin/bash
# preinstall.sh — wrapper for the live installer that requires internet.
#
# The real installer is /usr/bin/liveinst.real (renamed in config.sh at image
# build time). This script loops `dnf check-upgrade --refresh` until an
# internet connection is available. While offline it shows a zenity dialog
# asking the user to connect; the dialog is closed automatically as soon as
# the check succeeds, and the real installer is launched.
set -u

REAL_INSTALLER=/usr/bin/liveinst.real

# dnf check-upgrade exit codes:
#   0   - nothing to do
#   100 - updates available (still fine: repos were refreshed)
# anything else - error, e.g. no network connectivity
internet_ok() {
	local rc=0
	dnf -q check-upgrade --refresh >/dev/null 2>&1 || rc=$?
	case "$rc" in
		0|100) return 0 ;;
		*)     return 1 ;;
	esac
}

show_dialog() {
	zenity --warning \
		--title="Internet connection required" \
		--width=420 \
		--text="The Llamora installer needs an internet connection.\n\nPlease connect to a network and try again."
}

# Already online? Skip straight to the installer.
if internet_ok; then
	exec "$REAL_INSTALLER" "$@"
fi

while ! internet_ok; do
	# Background watchdog: kills the dialog the moment connectivity returns,
	# so the popup closes itself without user interaction.
	(
		while ! internet_ok; do
			sleep 5
		done
		pkill -x zenity 2>/dev/null
	) &
	watchdog_pid=$!

	show_dialog || true

	kill "$watchdog_pid" 2>/dev/null
	wait "$watchdog_pid" 2>/dev/null
	# Dialog closed (user or watchdog): re-check and loop if still offline.
done

exec "$REAL_INSTALLER" "$@"