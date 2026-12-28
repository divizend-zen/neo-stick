#!/bin/sh
# make-sheet.sh CHROME OUTPUT.pdf: the one-page sheet for the person with the new Mac.
set -eu
"$1" --headless --no-sandbox --no-pdf-header-footer --print-to-pdf="$2" "file://$(cd "$(dirname "$0")" && pwd)/sheet.html"
