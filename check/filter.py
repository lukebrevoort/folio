import re
import sys

phase = r"(?:configuration|candidate-tree|inventory|create|boot|boot-status|pins|bun|rust|rust-version|dependencies|cargo-fetch|hermes|host-bake-tool|exact-build|binary|contract-compiler|install|page-two-platform|live-cold-reopen|shutdown|delete|workspace-cleanup)"
patterns = [
    re.compile(r"(?:START|TIMEOUT|FAIL) " + phase),
    re.compile(r"BUILD state=(?:started|observed|heartbeat|timed-out|failed|completed) exact-step=(?:awaiting-exact|prepare|cargo|swift|arms|modules|package) elapsed-seconds=[0-9]{1,4} budget-seconds=[0-9]{1,4}"),
    re.compile(r"CARGO dispatch=(?:trust-gate|exact-svg-raster|exact-canvas-vello|exact-js-bake-tool|ios-staticlib) elapsed-seconds=[0-9]{1,4}"),
    re.compile("PASS page-two-and-independent-live-reopen"),
]
for raw in sys.stdin.buffer:
    if len(raw)>150 or not raw.endswith(b"\n") or not raw.isascii():
        continue
    line=raw[:-1].decode()
    if any(pattern.fullmatch(line) for pattern in patterns):
        print(line, flush=True)
