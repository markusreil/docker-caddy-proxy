#!/usr/bin/env bash
# Run the Robot Framework suites. Creates test/.venv on first use and writes
# output.xml/log.html/report.html to test/out (both gitignored).
#
# Usage:
#   test/test.sh                     # all suites
#   test/test.sh test/suites/01_*.robot
set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENV="${TEST_DIR}/.venv"
OUT="${TEST_DIR}/out"

if [[ ! -x "${VENV}/bin/robot" ]]; then
  echo "Creating venv at ${VENV}" >&2
  python3 -m venv "${VENV}"
  "${VENV}/bin/pip" install --quiet --upgrade pip
  "${VENV}/bin/pip" install --quiet -r "${TEST_DIR}/requirements.txt"
fi

mkdir -p "${OUT}"

if [[ $# -eq 0 ]]; then
  set -- "${TEST_DIR}/suites"
fi

exec "${VENV}/bin/robot" --outputdir "${OUT}" "$@"
