#!/bin/bash
# preinstall.sh — wrapper for the live installer that requires internet.
#
# The real installer is /usr/bin/liveinst.real (renamed in config.sh at image
# build time). This script loops `dnf check-upgrade --refresh` until an
# internet connection is available. While offline it shows a buttonless
# zenity progress dialog asking the user to connect; the dialog closes
# automatically as soon as the check succeeds, and the real installer is
# launched.
set -u

REAL_INSTALLER=/usr/bin/liveinst.real
DIALOG_FIFO=/tmp/preinstall-dialog.fifo
# /tmp is world-writable and tmpfs on the live image, so it is cleared on
# reboot; /run would require root to create files here.
LOCK_FILE=/tmp/llamora-preinstall.lock

# Ensure only one instance shows the dialog at a time (e.g. the installer
# icon was clicked more than once). The lock lives on an open file descriptor,
# so it is released automatically when this script exits — even if killed.
# A second instance exits silently; the running one launches the real
# installer as soon as connectivity is available.
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
	exit 0
fi

# Alt+F4 / closing the zenity window kills the dialog without stopping
# this script, so check its liveness while polling and show it again.
dialog_alive() {
	kill -0 "$DIALOG_PID" 2>/dev/null
}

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
	rm -f "$DIALOG_FIFO"
	mkfifo "$DIALOG_FIFO"
	# Buttonless dialog: --no-cancel hides the only button, --auto-close
	# dismisses it once "100" is written to its stdin (the FIFO below).
	zenity --progress \
		--pulsate \
		--no-cancel \
		--auto-close \
		--title="Internet connection required" \
		--width=420 \
		--text="The Llamora installer needs an internet connection.\n\nPlease connect to a network. This window will close automatically once the connection is available." \
		<"$DIALOG_FIFO" &
	DIALOG_PID=$!
	# Hold the FIFO's write end open (fd 3) so zenity never sees EOF.
	# Writing "100" to fd 3 closes the dialog gracefully.
	exec 3>"$DIALOG_FIFO"
}

# Show the dialog immediately, otherwise the delay is awkward.
show_dialog

# Wait for an internet connection before launching the real installer.
while ! internet_ok; do
	# The user may have closed the dialog (Alt+F4); show it again.
	if ! dialog_alive; then
		show_dialog
	fi
	sleep 3
done

# Launch the real installer now that connectivity is available.
"$REAL_INSTALLER" "$@" &
INSTALLER_PID=$!

# Give the installer a moment to initialize before closing the dialog.
sleep 3

# Tell the dialog to auto-close since connectivity is up and the installer
# is starting.
echo 100 >&3
exec 3>&-
wait "$DIALOG_PID" 2>/dev/null
rm -f "$DIALOG_FIFO"

# Wait for the installer to finish.
wait "$INSTALLER_PID"
