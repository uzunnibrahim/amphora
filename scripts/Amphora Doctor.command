#!/bin/sh
# Double-click in Finder. Runs amphora doctor, saves a Markdown report next to
# this file and opens it. The Terminal window stays open so that errors stay
# readable instead of vanishing with the window.
#
# `make dist` copies this file next to the amphora binary; it does not work
# from scripts/.

cd "$(dirname "$0")" || exit 1

if [ ! -x ./amphora ]; then
    echo "The amphora binary is not next to this file: $(pwd)"
    printf "Press Return to close this window."
    read -r _
    exit 1
fi

report="amphora-doctor-$(date +%Y-%m-%d-%H%M).md"
./amphora doctor
# doctor exits non-zero when something is missing, which is exactly when the
# report is wanted, so opening it depends on the file and not on the status.
./amphora doctor --format markdown --output "$report"
[ -f "$report" ] && open "$report"

echo
echo "Report saved: $(pwd)/$report"
printf "Press Return to close this window."
read -r _
