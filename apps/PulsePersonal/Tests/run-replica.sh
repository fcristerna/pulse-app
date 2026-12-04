#!/bin/bash
# Mac copy job checks. No phone, network or real data is used.
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
/usr/bin/python3 -I "$root/replica_checks.py" "$@"
