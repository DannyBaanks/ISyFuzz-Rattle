"""Negative controls on copies in memory. Archived evidence stays unchanged."""

import json
import tarfile
import unittest

from audit import audit, base, witness


class Evidence(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with tarfile.open(base / "results.tar.xz") as archive:
            cls.files = {
                f.name: archive.extractfile(f).read() for f in archive if f.isfile()
            }

    def reject(self, key, bad):
        self.reject_all({key: bad})

    def reject_all(self, changes):
        for key, bad in changes.items():
            self.assertNotEqual(self.files[key], bad)
        with self.assertRaises(AssertionError):
            audit(lambda path: changes.get(path, self.files[path]))

    def test_mismatched_source(self):
        self.reject("D001/wallet.rt", self.files["D002/wallet.rt"])

    def test_missing_probe(self):
        self.reject("D004/local.stdout", self.files["D004/sample"])

    def test_swapped_report(self):
        self.reject("D001/exam.jsonl", self.files["D002/exam.jsonl"])

    def test_missing_theorem_digest(self):
        key = "D001/status.json"
        status = json.loads(self.files[key])
        del status["artifacts"]["wallet.theorem"]
        self.reject(key, json.dumps(status).encode())

    def test_theorem_for_wrong_program(self):
        """A consistent record of success must not outweigh the wrong output."""
        for case in ("D003", "D004"):  # One error inside the sample, one outside.
            with self.subTest(case=case):
                status = json.loads(self.files[case + "/status.json"])
                status["exit"]["prove"] = 0
                status["artifacts"]["wallet.theorem"] = "0" * 64
                log = self.files[case + "/commands"].splitlines()
                prove = json.loads(log[0])
                self.assertEqual(prove["argv"][-2:], ["prove", case])
                prove["exit"] = 0
                self.reject_all(
                    {
                        case + "/status.json": json.dumps(status).encode(),
                        case + "/commands": b"\n".join(
                            [json.dumps(prove).encode(), *log[1:]]
                        ),
                        case + "/prove.stderr": b"",
                    }
                )

    def test_diagnostic_without_model(self):
        self.assertIsNone(witness("goal returns-clause-exact, line 15"))

    def test_wrong_counterexample(self):
        key = "D004/prove.stderr"
        x = witness(self.files[key].decode())[0]
        self.reject(
            key,
            self.files[key].replace(
                f"`known.args.balance` = `{x}`".encode(), b"`known.args.balance` = `0`"
            ),
        )


if __name__ == "__main__":
    unittest.main()
