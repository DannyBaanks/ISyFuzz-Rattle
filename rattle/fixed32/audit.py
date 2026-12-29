"""Independently check archived inputs, source grammar, outputs and AnTT witnesses."""

import csv
import hashlib
import json
import re
import struct
import sys
import tarfile
from collections import Counter
from pathlib import Path

from admission import admitted, controls, harness

if not __debug__:
    raise RuntimeError("Run without -O")

base = Path(__file__).resolve().parent
pin = (base / "approved.sha256").read_text().strip()


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def witness(diag):
    """The open goal alone is insufficient. Require a concrete model in the diagnostic."""
    if "The hypotheses hold, and the goal fails" not in diag:
        return None
    models = re.findall(r"-- at (.*)", diag)
    assert len(models) == 1, "ambiguous or missing debit counterexample"
    pairs = re.findall(r"`([^`]+)` = `([0-9]+)`", models[0])
    terms = dict(pairs)
    assert len(pairs) == len(terms) == 3, "unexpected debit counterexample"
    x = terms.get("known.args.balance")
    expected = terms.get("Prim.Native.Nat.◌-◌ known.args.balance 1")
    actual = terms.get(f"known.if-balance-eq{x}.cents")
    assert x and expected and actual, "incomplete or inconsistent debit counterexample"
    return tuple(map(int, (x, expected, actual)))


def audit(read):
    raw = (base / "bundle.json").read_bytes()
    assert sha(raw) == pin
    bundle = json.loads(raw)
    (record,) = bundle["characterization"]
    keys = json.loads(read("keys.stdout"))
    n = len(keys)
    assert n == len(set(keys)) == 4100 and keys[:4] == [0, 1, 2**32 - 2, 2**32 - 1]
    assert all(k >> 20 == i for i, k in enumerate(keys[4:]))
    expected = [max(0, k - 1) for k in keys]
    assert struct.pack(f"<{n}I", *expected).hex() == record["little_endian_hex"]
    assert read("generate.stdout") == read("repeat.stdout")
    cases = list(map(json.loads, read("generate.stdout").splitlines()))
    assert [c["id"] for c in cases] == list(range(1, 101))
    assert len({c["input"] for c in cases}) == len({c["source"] for c in cases}) == 100
    assert list(map(json.loads, read("controls.jsonl").splitlines())) == list(
        controls(cases[0])
    )
    assert read("end") and all(
        json.loads(l)["exit"] == 0 for l in read("commands").splitlines()
    )
    rows = []
    for c in cases:
        key = f"D{c['id']:03d}"

        def file(name, case_id=key):
            return read(case_id + "/" + name)

        x, y = c["input"], c["replacement"]
        assert c["seed"] == 20261228 and 1 < x < 2**32 - 1 and y in (x - 1, x)
        assert admitted(c["source"], x, y) and file("wallet.rt") == c["source"].encode()
        assert file("Lib.antt") == (base.parent / "Lib.antt").read_bytes()
        assert file("main.rt") == harness(keys, x).encode()
        status = json.loads(file("status.json"))
        codes, hashes = status["exit"], status["artifacts"]
        assert set(codes) == {"build", "exam", "local", "prove"}
        assert codes["build"] == codes["local"] == 0 and set(codes.values()) <= {
            0,
            1,
        }, key
        commands = list(map(json.loads, file("commands").splitlines()))
        assert [cmd["exit"] for cmd in commands] == [
            codes[k] for k in ("prove", "build", "local", "exam")
        ]
        assert "app" in hashes
        for name in ("wallet.rt", "Lib.antt", "main.rt"):
            assert hashes[name] == sha(file(name))
        observed = file("local.stdout").splitlines(keepends=True)
        sample = file("sample")
        assert len(observed) == n + 1 and sample == b"".join(observed[:-1])
        assert observed[-1] == f"{x} {y}\n".encode()
        pairs = [tuple(map(int, line.split())) for line in sample.splitlines()]
        assert pairs == [(k, y if k == x else e) for k, e in zip(keys, expected)]
        diff = [i for i, (_, got) in enumerate(pairs) if got != expected[i]]
        valid, inside = y == x - 1, x in keys
        family = "correct" if valid else "inside" if inside else "outside"
        assert c["family"] == family
        proof = codes["prove"] == 0
        diag = file("prove.stderr").decode()
        goals = re.findall(r"^\s*goal ([^,]+), line ", diag, re.MULTILINE)
        assert proof == ("wallet.theorem" in hashes)
        model = witness(diag)
        if proof:
            assert not goals and model is None
            assert valid, f"{key} records a theorem for a wrong program"
        else:
            assert "has goals that its tactic doesn't prove" in diag and goals, key
            if model is not None:
                assert model == (x, x - 1, y) and y != x - 1, key
        header, *events, coverage, summary = map(
            json.loads, file("exam.jsonl").splitlines()
        )
        assert header == {
            "bundle_sha256": pin,
            "candidate_sha256": hashes["wallet.rt"],
            "commit": bundle["commit"],
        }
        assert coverage == {
            "name": "debit",
            "mode": "stratified",
            "domain": 2**32,
            "examined": n,
            "remaining": 2**32 - n,
            "divergences": len(diff),
        }
        assert [e["index"] for e in events] == diff
        for e in events:
            assert e["args"] == [x] and e["expected"] == x - 1 and e["actual"] == y
            assert e["expected_le"] == struct.pack("<I", x - 1).hex()
            assert e["actual_le"] == struct.pack("<I", y).hex()
        match = codes["exam"] == 0
        assert match == (not diff)
        assert summary == {
            "status": "MATCH" if match else "REJECT",
            "examined": n,
            "divergences": len(diff),
            "incompatible": 0,
        }
        rows.append(
            {
                "id": key,
                "family": family,
                "input": x,
                "expected": x - 1,
                "observed": y,
                "inside": int(inside),
                "theorem": int(proof),
                "goals": "|".join(goals),
                "model_checked": int(model is not None),
                "isyfuzz": int(match),
                "differences": len(diff),
                "joint": int(match and proof),
                "source_sha256": hashes["wallet.rt"],
            }
        )
    assert Counter(r["family"] for r in rows) == {
        "correct": 20,
        "inside": 40,
        "outside": 40,
    }
    print("family total theorem model_checked match joint")
    for family in ("correct", "inside", "outside", "all"):
        group = [r for r in rows if family == "all" or r["family"] == family]
        print(
            family,
            len(group),
            *(
                sum(r[k] for r in group)
                for k in ("theorem", "model_checked", "isyfuzz", "joint")
            ),
        )
    print("goals", Counter(r["goals"] for r in rows))
    return rows


if __name__ == "__main__":
    src = Path(sys.argv[1])
    if src.is_dir():
        rows = audit(lambda path: (src / path).read_bytes())
    else:
        with tarfile.open(src) as archive:
            indexed = {
                p.name: archive.extractfile(p).read() for p in archive if p.isfile()
            }
        rows = audit(indexed.__getitem__)
    with Path(sys.argv[2]).open("x", newline="") as dest:
        writer = csv.DictWriter(dest, fieldnames=rows[0].keys(), lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)
