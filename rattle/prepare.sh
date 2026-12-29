#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The syscall table step is adapted, with changes, from model.bzl and call_table.bzl
# in https://github.com/anthropics/rattle. Copyright 2026 Anthropic PBC. See NOTICE.
# Run once. This installs nothing on PATH. Use only a new, private cache.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p .zig-cache/rt
cd .zig-cache/rt
name=rattle-0.2.0-linux-x86_64
if [[ ! -e toolchain.tgz ]]; then
    curl --proto '=https' --proto-redir '=https' --fail --location --retry 3 \
      "https://github.com/rattle-tools/rattle-toolchain/releases/download/v0.2.0/$name.tar.gz" -o toolchain.tgz
fi
echo 'a6bd5c569f2d0d807fcdf1638fa00a08abf07a3fa051013fc587f759c2a55da7  toolchain.tgz' | sha256sum -c -
test ! -e "$name"
python3 - <<'PY'
import tarfile
with tarfile.open("toolchain.tgz") as archive:
    root = "rattle-0.2.0-linux-x86_64/"
    for item in archive:
        if item.name.startswith(tuple(root+p for p in ("rattle/build/rattle","rattle/library/","rattle/bazel/","rattle/logic/","antt/lib/","antt/port/","TOOLCHAIN.json","LICENSE","NOTICE"))):
            archive.extract(item,filter="data")
PY
echo "f33002fbf311d44a0c1d4df229dbcbed5bdb06e401a992fb12f615fdc35747e0  $name/rattle/build/rattle" | sha256sum -c -
# The shipped source tree links individual AnTT modules into third_party.
python3 - <<'PY'
from pathlib import Path
import tarfile
base=Path("rattle-0.2.0-linux-x86_64")
links=[p for p in base.rglob("*") if p.is_symlink() and not p.exists()]
needed={str(p.resolve().relative_to(Path.cwd())) for p in links}
with tarfile.open("toolchain.tgz") as archive:
    for item in archive:
        if item.name in needed and item.isfile():
            archive.extract(item,filter="data")
assert all(p.exists() for p in links)
PY
# Materialize the syscall table per model.bzl and call_table.bzl from the locked model.
python3 - <<'PY'
from pathlib import Path
import hashlib,re,tarfile
base=Path("rattle-0.2.0-linux-x86_64")
table=base/"rattle/logic/linux/table"
entries=[line.split("  ") for line in (table/"model.lock").read_text().splitlines()]
children={}
with tarfile.open("toolchain.tgz") as archive:
    for digest,path in entries:
        name=str(base/"x86-model"/path)
        item=archive.getmember(name)
        assert item.isfile() or item.issym()
        text=archive.extractfile(item).read().decode()
        if text.startswith("-- Copyright "):
            for i,line in enumerate(text.splitlines()):
                if line.startswith(("-- SPDX-License-Identifier: ","-- Modified by ")):
                    text="\n".join(text.split("\n")[i+1:])
                    break
                if not line.startswith("--"): break
        assert hashlib.sha256(text.encode()).hexdigest()==digest, path
        text=re.sub(r'(?<![a-zA-Z0-9_])X86(?:User)?\.(?=[A-Z])','RattleCallTable.',text)
        module=path.split("/",3)[3]
        parent=table/"src"
        dest=parent/module
        dest.parent.mkdir(parents=True,exist_ok=True)
        if dest.exists(): assert dest.read_text()==text
        else:
            with dest.open("x") as f: f.write(text)
        for part in module.removesuffix(".antt").split("/"):
            children.setdefault(parent,{})[part]=None
            parent=parent/part
for parent,names in children.items():
    if not parent.with_suffix(".antt").exists():
        with (parent/"Lib.antt").open("x") as f:
            for name in names: f.write("pub mod "+name+"\n")
print("Verified locked x86 sources:",len(entries))
PY
