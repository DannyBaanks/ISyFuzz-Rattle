#!/usr/bin/env bash
# Run the pinned compiler without network access. Only a private run directory is writable.
set -euo pipefail
here=$(dirname "$(realpath "$0")")
home="$here/../.zig-cache/rt/rattle-0.2.0-linux-x86_64"
printf '%s  %s\n' f33002fbf311d44a0c1d4df229dbcbed5bdb06e401a992fb12f615fdc35747e0 "$home/rattle/build/rattle" | sha256sum -c --status
work=$(realpath "$1")
shift
exec /usr/bin/systemd-run --user --wait --quiet --pipe --collect \
    -p MemoryMax=7G -p MemorySwapMax=1G -p TasksMax=64 -p NoNewPrivileges=yes -p RuntimeMaxSec=600s \
    /usr/bin/env -i /usr/bin/bwrap --unshare-all --unshare-user --disable-userns --new-session --die-with-parent \
    --clearenv --ro-bind /usr/bin /usr/bin --ro-bind /usr/lib /usr/lib --ro-bind /usr/lib64 /usr/lib64 \
    --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
    --ro-bind "$home" /tool --ro-bind "$here/compiler.sh" /compiler.sh --bind "$work" /work \
    --size 268435456 --tmpfs /tmp --chdir /work --dev /dev --proc /proc --remount-ro / \
    --setenv PATH /usr/bin --setenv HOME /tmp --setenv LC_ALL C --setenv MALLOC_ARENA_MAX 2 \
    /bin/bash /compiler.sh "$@"
