# What is fixed before the program is generated?

The 100-case run was registered in the original research workspace before
candidate generation. This repository was exported after the run. Its first
commit already contains the observations. It cannot establish the historical
ordering independently. Future studies should register the protocol and
oracle in a separate commit before writing candidates or collecting results.

## A reproducible registration

1. A reviewer chooses the law, input domain, oracle, proof assumptions,
   permitted changes and decision rule. Record the full commit ID and
   SHA-256 of the reviewed manifest outside the candidate workspace.
2. Before generating source, use a clean copy of the reviewed commit. Check
   the external digest first and verify the files it binds. The generator,
   plan, template, oracle, proof tactic and tool wrappers are all in the
   manifest. Treat a missing or mismatched file as a failed precondition.
3. Before compiling a candidate, reconstruct its entire source with the
   two approved literals and check byte equality. The checker lives in
   [admission.py](rattle/fixed32/admission.py). The live driver admits
   only generated fixtures. Changing a declaration requires a new review.
4. Measure module proof and executable observations separately. Retain
   every attempt, including a failed build or incomplete proof. Never infer
   that a failed proof establishes an error without a checked witness.

The following check runs from the reviewed repository root. Supply the
digest from the reviewer's record. A digest read from the candidate would
allow both the policy and its fingerprint to change together.

```bash
set -eu
printf '%s  SHA256SUMS\n' "${REVIEWED_SHA256:?missing reviewer digest}" | sha256sum -c -
sha256sum -c --quiet SHA256SUMS
python3 -B lab.py
```

This assumes a trusted checkout, toolchain and host that the candidate
cannot change between checks. A digest alone establishes no signing authority.

## Exhaustive reasoning for this specific template

For an unsigned 32-bit input x the registered function is
f(x) = max(0, x − 1). The only admissible change introduces a point k
and an output y. The resulting function g returns y at k and uses the
original expression everywhere else. For every x in the domain, exactly
one of these cases holds.

| Case | Result | Obligation |
|---|---|---|
| x = k | y | y must equal max(0, k − 1) |
| x differs from k and x = 0 | 0 | Equal to f(0) |
| x differs from k and x > 0 | x − 1 | Subtraction is in range and equals f(x) |

Thus g equals f on all 4,294,967,296 inputs if and only if y = f(k).
When it differs, k is the unique counterexample. The correct result
always lies between 0 and 4,294,967,294, satisfying the ghost bound.
This argument depends on the exact admitted source grammar and ordinary
unsigned arithmetic. It also explains why a bound alone misses the
deliberately selected interior errors.

## Recorded controls and limits

The generator seed is 20261228. It produces 20 equivalent modules, 40
errors on sampled points and 40 errors on unsampled points. The sample
is four boundary values plus one draw in each of 4,096 strata. The extra
observation at k is excluded from the sample decision. These counts are
design choices. They do not estimate defect frequency.

The mathematical case split covers the template. The live theorem command
checks the wallet module. The separate observation binary is built with
--unproved. No end-to-end theorem about the executable is claimed.
