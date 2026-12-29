# ISyFuzz for Rattle

An independent, local research lab for a fixed debit contract. A Zig oracle
specifies saturating subtraction by one. A controlled generator changes two
integer literals in the implementation. The precondition, postconditions,
ghost bound and proof tactic stay outside those edits.

Run `python3 -B lab.py` with Zig 0.16.0 and Python 3.12 on Linux x86_64.
It rebuilds the generator and sample judge, checks the archived inputs,
counterexamples and outputs, and compares every regenerated report byte for
byte. See [GUIA.md](GUIA.md) for operation and [cases.csv](rattle/fixed32/cases.csv)
for the full table. All commands, exit codes and streams go into a new
directory under .zig-cache. The driver prints every subprocess invocation.

| Mutations | Programs | Recorded module theorems | Sample matches |
|---|---:|---:|---:|
| Equivalent branch | 20 | 20 | 20 |
| One wrong value inside the sample | 40 | 0 | 0 |
| One wrong value outside the sample | 40 | 0 | 40 |

The domain has 2^32 inputs. The examiner uses 4,100. A separate observation
checks the planted branch against the model in each proof diagnostic.
The deliberately chosen split cannot estimate a real-world error rate.
The default replay uses recorded proof outcomes. The optional live path
regenerates theorems and observations in separate processes.

## Scope and provenance

This is a controlled grammar for one program. Do not pass arbitrary code.
The [upstream research preview](https://github.com/anthropics/rattle) warns
against untrusted inputs and deployment. This project has no upstream
affiliation. The optional toolchain is the unofficial rattle-tools 0.2.0
build, reporting upstream 3237c1496bb7566637d2bacf51c67d8c984d4e56.
No compiler, library cache, executable, theorem files or authority keys ship here.

The observations were exported from the fixed32 study of 2026-12-28.
Host-specific working directories in recorded argument lists are relative.
The original source and sample bytes are unchanged. The observation build
uses --unproved. A module theorem does not certify that binary. A successful
replay grants no deployment permissions. Review the oracle and retain a
trusted copy of the manifest separately before relying on a comparison.

See [the registration protocol and full-domain argument](PREREGISTRATION.md) for the assumptions behind these results.

## License

Apache License 2.0, see [LICENSE](LICENSE). Some files include or adapt material
from Rattle, copyright 2026 Anthropic PBC, under the same license. See
[NOTICE](NOTICE) for the list.
