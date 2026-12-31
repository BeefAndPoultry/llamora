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

# Match installer log lines case-insensitively: the webui helper emits both
# "Default browser set in ..." and "No default browser set in ..." variants.
shopt -s nocasematch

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
		--no-cancel \
		--auto-close \
		--title="$1" \
		--width=420 \
		--text="$2" \
		--percentage=5 \
		<"$DIALOG_FIFO" &
	DIALOG_PID=$!
	# Hold the FIFO's write end open (fd 3) so zenity never sees EOF.
	# Writing percentages to fd 3 updates the dialog.
	exec 3>"$DIALOG_FIFO"
}

# Show the connectivity dialog immediately, otherwise the delay is awkward.
show_dialog "Internet connection required" \
	"The Llamora installer needs an internet connection.\n\nPlease connect to a network. This window will close automatically once the connection is available."

# Loop until internet connection is available before launching the real installer.
# This replaces the original simple sleep with a check that ensures we have
# connectivity before proceeding.
while ! internet_ok; do
	# Keep the dialog showing while we wait
	sleep 2
	# If the dialog was killed, show it again
	if ! dialog_alive; then
		show_dialog "Internet connection required" \
			"The Llamora installer needs an internet connection.\n\nPlease connect to a network. This window will close automatically once the connection is available."
	fi
done

# Connectivity confirmed — close the connectivity dialog gracefully.
echo 100 >&3
exec 3>&-
wait "$DIALOG_PID" 2>/dev/null

# Now launch the real installer with splash screen parsing.
# Show the splash dialog for the installer's loading time.
show_dialog "Starting Llamora Installer" "Initializing, please wait..."

# Redirect stderr to stdout so we can parse log lines for progress updates.
# Progress ladder (matched case-insensitively):
#   30%  "Starting installer, one moment..."     — the anaconda launcher
#   45%  "anaconda <version> ... started."       — anaconda's startup banner
#   65%  "installation log files are stored..."  — anaconda's startup note
#   80%  browser picked / threads finished       — the webui installer is
#                                                 nearly ready to hand over
"$REAL_INSTALLER" "$@" 2>&1 | while read -r line; do
	# Keep terminal visibility
	echo "$line"

	# --- MAP STDOUT LINES TO PERCENTAGES (Writing to zenity stdin via FIFO) ---
	if [[ "$line" == *"Starting installer, one moment..."* ]]; then
		echo "30" >&3
		echo "#Starting installer, one moment..." >&3

	elif [[ "$line" == *anaconda*started.* ]]; then
		# Startup banner, e.g. "anaconda 45.30-1.fc45 for Fedora 45
		# started." (or the "(pre-release)" variant).
		echo "45" >&3
		echo "#Starting the installer..." >&3

	elif [[ "$line" == *"installation log files are stored in /tmp during the installation"* ]]; then
		# Startup note about where the logs live: real work is starting.
		echo "65" >&3
		echo "#Preparing the installation..." >&3

	elif [[ "$line" == *"Waiting for all threads to finish..."* || "$line" == *"default browser set in"* || "$line" == *"using default browser"* ]]; then
		# The webui installer has picked its browser (webui-desktop) or is
		# finishing its startup threads: almost there. Matches both the
		# "Default browser set in anaconda.conf: ..." line and the
		# "No default browser set in anaconda.conf, using firefox." fallback.
		echo "80" >&3
		echo "#Waiting for all threads to finish..." >&3

		# No log output when it finishes loading, so we just wait 3 seconds after hitting 80%
		(sleep 3 && kill "$DIALOG_PID" 2>/dev/null) &
	fi
done &
INSTALLER_PID=$!

# Clean up
rm -f "$DIALOG_FIFO"
exec 3>&-

# Wait for the installer to finish.
wait "$INSTALLER_PID"
