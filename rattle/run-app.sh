#!/usr/bin/env bash
# A fresh namespace exposes only the executable, never the proof cache or the exam.
set -euo pipefail
app=$(realpath "$1")
exec /usr/bin/systemd-run --user --wait --quiet --pipe --collect \
    -p MemoryMax=256M -p TasksMax=12 -p NoNewPrivileges=yes -p RuntimeMaxSec=10s \
    /usr/bin/env -i /usr/bin/bwrap --unshare-all --unshare-user --disable-userns --new-session --die-with-parent \
    --clearenv --ro-bind "$app" /app --dev /dev --size 16777216 --tmpfs /tmp --remount-ro / /app
