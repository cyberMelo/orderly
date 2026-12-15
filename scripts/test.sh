#!/bin/bash
# Esegue i test del motore (CoreEngine) su cartelle temporanee fittizie.
set -euo pipefail
cd "$(dirname "$0")/../Packages/CoreEngine"
swift test "$@"
