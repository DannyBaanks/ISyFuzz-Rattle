"""Repeat the 100-case debit study offline or run a fresh Rattle experiment.

Offline replay rebuilds the Zig generator and sample judge. Fresh runs additionally
ask Rattle for the module theorem, compile the observation binary with --unproved,
and execute it in a separate namespace. The final probe is excluded from Forge.
"""

import argparse
import hashlib
import json
import os
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent
base = root / "rattle/fixed32"
sys.path.insert(0, str(base))
from admission import admitted, harness
from audit import audit, witness

os.chdir(root)
os.umask(0o077)
cache = root / ".zig-cache"
cache.mkdir(exist_ok=True)
os.environ["ZIG_GLOBAL_CACHE_DIR"] = str(cache / "global")
work = Path(tempfile.mkdtemp(dir=cache, prefix="debit."))
judge = work / "judge"


def launch(args, dest, label, allowed=(0,)):
    argv = list(map(str, args))
    print("$", shlex.join(argv), flush=True)
    with (
        (dest / (label + ".stdout")).open("xb") as out,
        (dest / (label + ".stderr")).open("xb") as err,
    ):
        code = subprocess.run(
            argv, check=False, stdout=out, stderr=err, timeout=660
        ).returncode
    with (dest / "commands").open("a") as log:
        print(json.dumps({"argv": argv, "exit": code}), file=log)
    if code not in allowed:
        raise RuntimeError(f"{label} exit {code}, inspect {dest}/{label}.stderr")
    return code


def live(case, keys, home, dest):
    key = dest.name
    folder = home / key
    folder.mkdir()
    x = case["input"]
    assert admitted(case["source"], x, case["replacement"])
    (folder / "wallet.rt").write_text(case["source"])
    (folder / "main.rt").write_text(harness(keys, x))
    (folder / "Lib.antt").write_bytes((root / "rattle/Lib.antt").read_bytes())
    tool = ["bash", "rattle/tool.sh", home]
    rc = launch([*tool, "prove", key], dest, "prove", (0, 1))
    if rc:
        model = witness((dest / "prove.stderr").read_text())
        assert model == (x, max(0, x - 1), case["replacement"]) and model[1] != model[2]
    else:
        assert (folder / "wallet.theorem").stat().st_size > 0
    launch([*tool, "build", key], dest, "build")
    assert (folder / "wallet.rt").read_bytes() == case["source"].encode()
    launch(["bash", "rattle/run-app.sh", folder / "app"], dest, "observations")
    rows = (dest / "observations.stdout").read_bytes().splitlines(keepends=True)
    assert len(rows) == len(keys) + 1
    assert rows[-1] == f"{x} {case['replacement']}\n".encode()
    return rc == 0, b"".join(rows[:-1])


def stage_dependencies(folder, dest, objects):
    """Reuse only the previously pinned logic and library files."""
    manifest = (folder / "deps.sha256").read_bytes()
    assert (
        hashlib.sha256(manifest).hexdigest()
        == "9d374b0a9288ab7fdda34da9947107238946bce0253304408fd926b6972d89d4"
    )
    assert (
        hashlib.sha256(objects).hexdigest()
        == "c8cc1778749d551c74f4bbc39af83e1effb884c60980fde6c1f2b50e7f3124f3"
    )
    for line in (manifest + objects).decode().splitlines():
        expected, name = line.split("  ", 1)
        path = dest / name
        path.parent.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(folder / name, path)
        with path.open("rb") as fp:
            assert hashlib.file_digest(fp, "sha256").hexdigest() == expected, name
    print("Verified cached logic, contracts and library objects")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument(
        "--live", action="store_true", help="Build dependencies and run Rattle locally"
    )
    cli.add_argument(
        "--case", choices=[f"D{i:03d}" for i in range(1, 101)], metavar="D001..D100"
    )
    cli.add_argument("--deps", type=Path, help="Verified library cache for --live")
    opts = cli.parse_args()
    if opts.deps and not opts.live:
        cli.error("--deps requires --live")
    print("Evidence", work, flush=True)
    launch(["sha256sum", "-c", "--quiet", "SHA256SUMS"], work, "manifest")
    launch(
        [
            "zig",
            "build-exe",
            "fixed32.zig",
            "-O",
            "ReleaseSafe",
            "-fno-llvm",
            "-fstrip",
            "-femit-bin=" + str(judge),
        ],
        work,
        "compile",
    )
    launch([judge, "keys"], work, "keys")
    launch([judge, "20261228"], work, "generate")
    with tarfile.open(base / "results.tar.xz") as archive:
        data = {f.name: archive.extractfile(f).read() for f in archive if f.isfile()}
    print("Archived observations")
    reference = audit(data.__getitem__)
    for label in ("generate.stdout", "keys.stdout"):
        assert (work / label).read_bytes() == data[label]
    keys = json.loads(data["keys.stdout"])
    sources = list(map(json.loads, data["generate.stdout"].splitlines()))
    home = work / "stage"
    if opts.live:
        home.mkdir()
        if opts.deps:
            stage_dependencies(opts.deps, home, data["objects.sha256"])
        else:
            for step in ("interfaces", "objects", "logic", "core"):
                launch(["bash", "rattle/tool.sh", home, step], work, step)
    total = matches = proofs = 0
    for case, row in zip(sources, reference, strict=True):
        key = row["id"]
        if opts.case and opts.case != key:
            continue
        dest = work / key
        dest.mkdir()
        if opts.live:
            proved, sample = live(case, keys, home, dest)
            assert proved == bool(row["theorem"]) and sample == data[key + "/sample"]
        else:
            proved, sample = bool(row["theorem"]), data[key + "/sample"]
        source = dest / "wallet.rt"
        source.write_text(case["source"])
        (dest / "sample").write_bytes(sample)
        report = dest / "exam.jsonl"
        rc = launch([judge, source, dest / "sample", report], dest, "exam", (0, 1))
        assert (
            rc == 1 - row["isyfuzz"]
            and report.read_bytes() == data[key + "/exam.jsonl"]
        )
        total += 1
        matches += rc == 0
        proofs += proved
    print(
        "LIVE" if opts.live else "REPLAY",
        "reports",
        total,
        "sample_matches",
        matches,
        "fresh_theorems" if opts.live else "recorded_theorems",
        proofs,
    )


if __name__ == "__main__":
    main()
