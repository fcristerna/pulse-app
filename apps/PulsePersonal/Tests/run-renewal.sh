#!/bin/bash
# Signing renewal checks. No phone, keychain, network or real profile is used.
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
/usr/bin/python3 -I "$root/renewal_checks.py" "$@"
