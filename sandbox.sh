# Embedded in the custodian binary. Only the private staging directory is bound.
set -euo pipefail
src=$(realpath -- "$1")
linker=()
case "$2" in
  zig)
    tool=$(dirname "$(realpath "$(command -v zig)")")
    build='/tool/zig build-exe -j2 -mcpu=baseline -O ReleaseSafe -fno-llvm -fstrip /src/probe.zig -femit-bin=/tmp/probe'
    ;;
  rust)
    linker=(--ro-bind /usr/libexec/gcc /usr/libexec/gcc)
    tool=$(rustc --print sysroot)
    build='/tool/bin/rustc -C linker=/usr/bin/gcc --edition=2021 -C overflow-checks=yes -C opt-level=1 /src/probe.rs -o /tmp/probe'
    ;;
  *) exit 2 ;;
esac
exec /usr/bin/systemd-run --user --wait --quiet --pipe --collect \
  -p MemoryMax=1G -p TasksMax=48 -p NoNewPrivileges=yes -p RuntimeMaxSec=45s \
  /usr/bin/env -i /usr/bin/bwrap --unshare-all --unshare-user --disable-userns --die-with-parent --new-session \
  --clearenv "${linker[@]}" --ro-bind /usr/bin /usr/bin --ro-bind /usr/lib /usr/lib --ro-bind /usr/lib64 /usr/lib64 \
  --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
  --ro-bind "$tool" /tool --ro-bind "$src" /src --dev /dev --proc /proc \
  --size 402653184 --tmpfs /tmp --chdir /tmp --setenv PATH /tool/bin:/usr/bin \
  --setenv HOME /tmp --setenv LC_ALL C --remount-ro / \
  /bin/sh -ec "$build >&2; exec /tmp/probe"
