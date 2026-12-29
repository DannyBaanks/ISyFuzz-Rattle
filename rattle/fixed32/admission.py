"""Exact grammar of the lab. Only two unsigned integers come from the candidate."""

from pathlib import Path

original = Path(__file__).with_name("original.rt").read_text()
normal = "if balance == 0 { 0u32 } else { balance - 1 }"


def admitted(source, x, y):
    if not all(type(v) is int and 0 <= v < 2**32 for v in (x, y)):
        return False
    branch = f"if balance == {x} {{ {y}u32 }} else {{ {normal} }}"
    return original.count(normal) == 1 and source == original.replace(normal, branch)


def harness(keys, probe):
    inputs = ", ".join(f"{v}u32" for v in [*keys, probe])
    return f"""mod wallet;
#[unconfined]
fn main() -> u8 {{
    let inputs = [{inputs}];
    let mut n = 0usize;
    while n < {len(keys) + 1} {{
        let x = inputs[n];
        let y = wallet::debit(x);
        println!("{{}} {{}}", x, y);
        n += 1;
    }}
    0
}}
"""


def controls(case):
    x, y, src = case["input"], case["replacement"], case["source"]
    if not admitted(src, x, y):
        raise ValueError("positive admission control")
    for clause in ("balance ≤ 4294967295", "result ≡ (balance - 1)", "cents ≤ 4294967294"):
        altered = src.replace(clause, "⊤")
        if admitted(altered, x, y):
            raise ValueError(clause)
        yield {"changed": clause, "source": altered, "decision": "BLOCK"}
