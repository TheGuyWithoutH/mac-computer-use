#!/usr/bin/env python3
"""Measure complete, verified AX + window PNG observations over persistent MCP stdio."""
import argparse
import asyncio
import base64
import hashlib
import json
import math
import os
import platform
import random
import re
import secrets
import signal
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

BUNDLE = "org.macuse.benchmark.fixture"
MAX_FRAME = 64 * 1024 * 1024
PROFILE = {
    "mac-use": ("get_app_state", {"app": BUNDLE}),
    "mac-cua": ("get_app_state", {"app": BUNDLE}),
    "peekaboo": ("see", {"app_target": "MacUseBenchProbe", "fresh": True, "include_elements": True}),
}

def milliseconds(start):
    return (time.perf_counter_ns() - start) / 1e6


class StdioSession:
    def __init__(self, process):
        self.process = process
        self.next_id = 0

    async def send(self, message):
        frame = json.dumps({"jsonrpc": "2.0", **message}, separators=(",", ":")).encode() + b"\n"
        self.process.stdin.write(frame)
        await self.process.stdin.drain()

    async def request(self, method, params):
        self.next_id += 1
        request_id = self.next_id
        await self.send({"id": request_id, "method": method, "params": params})
        while True:
            raw = await self.process.stdout.readline()
            if not raw:
                raise RuntimeError("MCP server closed stdout")
            message = json.loads(raw)
            if message.get("jsonrpc") != "2.0":
                raise ValueError("Invalid JSON-RPC frame")
            if "method" in message:
                if "id" in message:
                    if message["method"] == "ping":
                        await self.send({"id": message["id"], "result": {}})
                    else:
                        await self.send({"id": message["id"], "error": {"code": -32601, "message": "Unsupported client request"}})
                continue
            if message.get("id") != request_id:
                raise ValueError("Unexpected response ID")
            if "error" in message:
                raise RuntimeError("MCP error: " + str(message["error"])[:300])
            return message["result"], len(raw)

    async def initialize(self, tool):
        hello, _ = await self.request("initialize", {
            "protocolVersion": "2025-11-25", "capabilities": {},
            "clientInfo": {"name": "mac-use-snapshot-benchmark", "version": "1"},
        })
        if hello.get("protocolVersion") not in {"2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"}:
            raise ValueError("Unsupported negotiated protocol " + str(hello.get("protocolVersion")))
        await self.send({"method": "notifications/initialized"})
        cursor = None
        while True:
            inventory, _ = await self.request("tools/list", {"cursor": cursor} if cursor else {})
            if any(entry["name"] == tool for entry in inventory["tools"]):
                return {"protocol": hello["protocolVersion"], "serverInfo": hello.get("serverInfo")}
            cursor = inventory.get("nextCursor")
            if not cursor:
                raise ValueError("Missing MCP tool " + tool)


TRUNCATION = re.compile(r"(?:accessibility|ax|element|child|tree|traversal)[^\n]{0,100}(?:truncat(?:ed|ion)|limit reached|budget exceeded)|(?:truncat(?:ed|ion)|limit reached|budget exceeded)[^\n]{0,100}(?:accessibility|ax|element|child|tree|traversal)", re.I)
ROW = re.compile(r"BenchRow-([A-F0-9]{6})-(-?\d+)")


def exported_tree(result, profile, text):
    if profile == "mac-use":
        snapshot = result.get("structuredContent", {}).get("snapshot", {})
        elements = snapshot.get("elements", [])
    elif profile == "peekaboo":
        elements = result.get("_meta", {}).get("ui_elements", [])
    else:
        # The pinned mac-cua serializer writes one indexed line per presented
        # node in <app_state>. Strip instructions before counting its AX nodes.
        match = re.search(r"<app_state>(.*?)</app_state>", text, re.S)
        if not match:
            raise ValueError("Missing mac-cua app_state tree")
        tree = re.sub(r"<app_specific_instructions>.*?</app_specific_instructions>", "", match[1], flags=re.S)
        nodes = re.findall(r"^[ \t]*(?:\[\d+\]|\d+)[ \t]+", tree, re.M)
        if not nodes:
            raise ValueError("Missing mac-cua indexed Accessibility elements")
        return tree, len(nodes)
    if not isinstance(elements, list) or not elements:
        raise ValueError("Missing or invalid exported Accessibility element table")
    values = []
    stack = list(elements)
    count = 0
    while stack:
        element = stack.pop()
        count += 1
        if not isinstance(element, dict):
            raise ValueError("Invalid MCP element record")
        for key in ("title", "description", "label", "value", "id", "identifier"):
            value = element.get(key)
            if isinstance(value, str):
                values.append(value)
        children = element.get("children", [])
        if not isinstance(children, list):
            raise ValueError("Invalid MCP element children")
        stack.extend(children)
    return "\n".join(values), count


def table_evidence(result, text, ack, diagnostic_text="", profile=None):
    model, token, visible = ack["rows"], ack["token"], set(ack["visible"])
    structured = result.get("structuredContent", {})
    warnings = structured.get("warnings", []) + result.get("_meta", {}).get("observation", {}).get("warnings", [])
    # The selected, known fixture has no row names containing a truncation message.
    summary = "\n".join([text, diagnostic_text, *(w for w in warnings if isinstance(w, str))])
    if set(re.findall(r"BenchTable-([A-F0-9]{6})\b", text)) != {token}:
        raise ValueError("Missing or stale AX table sentinel")
    hits = ROW.findall(text)
    rows = {int(index) for _, index in hits}
    if not hits or any(nonce != token or len(index) != 5 for nonce, index in hits) or any(not 0 <= index < model for index in rows):
        raise ValueError("No current table rows, mixed generations, or an out-of-range table row")
    match = TRUNCATION.search(summary)
    truncation = match.group(0)[:150] if match else None
    if profile == "mac-cua" and not truncation:
        # These are the pinned serializer's own collapse markers.
        match = re.search(r"^[ \t]*(?:\.\.\. \(\d+ more items hidden\)|<summary>\(collapsed content is hidden\)</summary>)[ \t]*$", text, re.M)
        truncation = match.group(0).strip() if match else None
    snapshot = structured.get("snapshot", {})
    if isinstance(snapshot, dict) and snapshot.get("truncated") is True:
        truncation = "structuredContent.snapshot.truncated=true"
    if len(rows) == model:
        coverage = "full-model"
    elif visible <= rows:
        coverage = "visible-covered"
    elif truncation:
        coverage = "explicitly-truncated"
    else:
        raise ValueError("Table omitted visible rows without an explicit AX truncation signal")
    row_set = ",".join(str(i) for i in sorted(rows)).encode("ascii")
    return {"coverage": coverage, "returnedRows": len(rows), "modelRows": model,
            "returnedRowSetSha256": hashlib.sha256(row_set).hexdigest(),
            "visibleRows": sorted(visible), "missingVisibleRows": sorted(visible - rows),
            "explicitTruncation": truncation}


def verify_result(result, ack, verifier, profile="mac-use"):
    token = ack["token"]
    structured = result.get("structuredContent", {})
    if result.get("isError") or structured.get("ok") is False:
        error = structured.get("error", {})
        messages = [b.get("text", "") for b in result.get("content", []) if b.get("type") == "text"]
        detail = error.get("message") or next(iter(messages), "No diagnostic returned")
        raise ValueError(f"MCP tool error {error.get('code', '')}: {detail[:300]}")
    content = result.get("content", [])
    text = "\n".join(block.get("text", "") for block in content if block.get("type") == "text")
    # The unique AX name never occurs on screen, in the app name or in request arguments.
    tree, count = exported_tree(result, profile, text)
    observed = text + "\n" + tree
    marker = r"BenchAX-([A-F0-9]{6})\b"
    if set(re.findall(marker, tree)) != {token} or set(re.findall(marker, observed)) != {token}:
        # Permission prompts and tool failures can arrive as ordinary text.
        hint = " ".join(text.split())[:240]
        raise ValueError("Missing current accessibility marker" + (": " + hint if hint else ""))
    images = [block for block in content if block.get("type") == "image" and block.get("mimeType") == "image/png"]
    if len(images) != 1:
        raise ValueError("Expected one inline window PNG")
    png = base64.b64decode(images[0]["data"], validate=True)
    check = subprocess.run([str(verifier), "--verify-png", token], input=png, capture_output=True, timeout=10)
    if check.returncode:
        raise ValueError(check.stderr.decode(errors="replace")[:300].strip())
    data = {"axElementCount": count, "pngBytes": len(png), "textBytes": len(text.encode()), **json.loads(check.stdout)}
    if ack["workload"] == "large-table":
        if any(nonce != token for nonce, _ in ROW.findall(observed)) or set(re.findall(r"BenchTable-([A-F0-9]{6})\b", observed)) != {token}:
            raise ValueError("Missing or stale AX table sentinel or row")
        data.update(table_evidence(result, tree, ack, diagnostic_text=text, profile=profile))
    return data


async def wait_text(path, expected, timeout):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if path.is_file() and path.read_text() == expected:
            return
        await asyncio.sleep(0.025)
    raise TimeoutError("Fixture did not acknowledge " + path.name)


def monotonic_ns():
    # Swift reads this exact POSIX clock in the fixture's main run loop.
    return time.clock_gettime_ns(time.CLOCK_MONOTONIC)


def atomic_json(path, value):
    tmp = path.with_suffix(".new")
    tmp.write_text(json.dumps(value))
    tmp.replace(path)


async def wait_json(path, field, expected, timeout):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if path.is_file():
            data = json.loads(path.read_text())
            if data.get(field) == expected:
                return data
        await asyncio.sleep(0.015)
    raise TimeoutError("Fixture did not acknowledge " + path.name)


async def arm_fixture(state, seen, workload, total):
    token = secrets.token_hex(3).upper()
    while token in seen:
        token = secrets.token_hex(3).upper()
    seen.add(token)
    rows = total if workload == "large-table" else 0
    atomic_json(state / "request", {"token": token, "workload": workload, "rows": rows})
    ack = await wait_json(state / "ack", "token", token, 8)
    visible = ack.get("visible")
    if ack.get("workload") != workload or ack.get("rows") != rows or not isinstance(visible, list):
        raise ValueError("Fixture acknowledged a different workload or model size")
    if rows and (len(set(visible)) < 2 or any(type(i) is not int or not 0 <= i < rows for i in visible)):
        raise ValueError("Fixture cannot independently verify at least two visible table rows")
    return ack


async def read_heartbeat(state, token, start, end):
    request_id = token + "-" + str(start)
    atomic_json(state / "heartbeat-request", {"token": token, "id": request_id, "start": start, "end": end})
    stats = (await wait_json(state / "heartbeat", "id", request_id, 5))["stats"]
    if abs(stats["intervalMs"] - (end - start) / 1e6) > 0.05 or stats["timerPeriodMs"] != 10:
        raise ValueError("Fixture heartbeat clock interval does not match requested window")
    for key in ("tickCount", "longestGapMs", "longestStallMs"):
        if not math.isfinite(stats[key]) or stats[key] < 0:
            raise ValueError("Invalid heartbeat witness " + key)
    return stats


async def close_group(process):
    # This process group belongs to the MCP server launched specifically for this run.
    process.stdin.close()
    # A cancelled or oversized line can leave asyncio's stdout pipe paused.
    # Drain it while terminating so process.wait() can complete.
    async def discard_stdout():
        while await process.stdout.read(65536):
            pass
    drain = asyncio.create_task(discard_stdout())
    try:
        await asyncio.wait_for(process.wait(), 0.5)
    except asyncio.TimeoutError:
        pass
    try:
        for sig in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(process.pid, sig)
            except ProcessLookupError:
                break
            await asyncio.sleep(0.15)
        await asyncio.wait_for(process.wait(), 3)
    finally:
        drain.cancel()
        await asyncio.gather(drain, return_exceptions=True)


async def session_block(product, config, suite, block, workload, paths, seen, write, stopped=lambda: False):
    state, verifier, out = paths
    name = product.get("id", product["profile"])
    tool, arguments = PROFILE[product["profile"]]
    plan = ["fresh"] + ["warm"] * suite.warm
    base = {"product": name, "block": block, "workload": workload}
    process = None
    completed = 0
    with (out / f'{block:02d}-{name}-{workload}.stderr').open("wb") as log:
        try:
            first = await arm_fixture(state, seen, workload, suite.table_rows)
            idle_start = monotonic_ns()
            await asyncio.sleep(0.25)
            idle = await read_heartbeat(state, first["token"], idle_start, monotonic_ns())
            start = time.perf_counter_ns()
            cwd = (config.parent / product.get("cwd", ".")).resolve()
            process = await asyncio.create_subprocess_exec(
                *product["argv"], cwd=cwd, stderr=log,
                stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
                start_new_session=True, limit=MAX_FRAME,
            )
            client = StdioSession(process)
            info = await asyncio.wait_for(client.initialize(tool), suite.timeout)
            ready_ms = milliseconds(start)
            for i, mode in enumerate(plan):
                ack = first if i == 0 else await arm_fixture(state, seen, workload, suite.table_rows)
                sample = {**base, "mode": mode, "sequence": i}
                call = monotonic_ns()
                fatal = False
                try:
                    result, wire = await asyncio.wait_for(client.request("tools/call", {
                        "name": tool, "arguments": arguments,
                    }), suite.timeout)
                    end = monotonic_ns()
                    sample["responseBytes"] = wire
                except (OSError, ValueError, KeyError, TypeError, RuntimeError, asyncio.TimeoutError) as exc:
                    end = monotonic_ns()
                    fatal = True
                    reason = f"Observation exceeded {suite.timeout:g}s" if isinstance(exc, TimeoutError) else str(exc)[:350]
                    sample.update({"status": "error", "reason": type(exc).__name__ + ": " + reason})
                sample["callMs"] = (end - call) / 1e6
                if i == 0:
                    sample.update({"startToReadyMs": ready_ms, "startToObservationMs": milliseconds(start),
                                   "idleHeartbeat": idle, **info})
                if fatal:
                    # Release outstanding AX queries before asking the fixture for timer gaps.
                    await close_group(process)
                    process = None
                try:
                    sample["heartbeat"] = await read_heartbeat(state, ack["token"], call, end)
                except (OSError, KeyError, ValueError, TimeoutError) as exc:
                    sample["heartbeatError"] = str(exc)
                if not fatal:
                    try:
                        sample.update(verify_result(result, ack, verifier, product["profile"]))
                        if "heartbeat" not in sample:
                            raise ValueError("No app-side heartbeat covering the whole observation")
                        sample["status"] = "valid"
                    except (ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
                        sample.update({"status": "invalid", "reason": str(exc)})
                write(sample)
                completed += 1
                if fatal or stopped():
                    break
            for i in range(completed, len(plan)):
                reason = "Consecutive failure limit reached" if stopped() else "Session failed"
                write({**base, "mode": plan[i], "sequence": i, "status": "skipped", "reason": reason})
        except (OSError, ValueError, KeyError, TypeError, RuntimeError, asyncio.TimeoutError) as exc:
            for i in range(completed, len(plan)):
                write({**base, "mode": plan[i], "sequence": i,
                       "status": "error" if i == completed else "skipped",
                       "reason": type(exc).__name__ + ": " + str(exc)[:350]})
        finally:
            if process is not None:
                await close_group(process)


def distribution(values):
    values = sorted(values)
    if not values:
        return {}
    data = {"n": len(values), "median": round(statistics.median(values), 2),
            "min": round(values[0], 2), "max": round(values[-1], 2)}
    if len(values) >= 20:
        data["p95"] = round(values[math.ceil(len(values) * .95) - 1], 2)
    return data


def summary(rows):
    output = {}
    for product, workload, mode in sorted({(r["product"], r["workload"], r["mode"]) for r in rows}):
        samples = [r for r in rows if (r["product"], r["workload"], r["mode"]) == (product, workload, mode)]
        valid = [r for r in samples if r["status"] == "valid"]
        data = {"planned": len(samples), **{status: sum(r["status"] == status for r in samples)
                for status in ("valid", "invalid", "error", "skipped")}}
        # Invalid or timed-out requests can freeze the application too.
        data["observedStallMsByStatus"] = {
            status: distribution(r["heartbeat"]["longestStallMs"] for r in samples
                                 if r["status"] == status and "heartbeat" in r)
            for status in ("valid", "invalid", "error")
        }
        data["missingHeartbeat"] = sum("callMs" in r and "heartbeat" not in r for r in samples)
        data["idleStallMs"] = distribution(r["idleHeartbeat"]["longestStallMs"] for r in samples if "idleHeartbeat" in r)
        data["coverage"] = {}
        matched = {}
        for row in valid:
            shape = (row.get("coverage", "ordinary"), row["width"], row["height"], row.get("modelRows"),
                     row.get("returnedRows"), row.get("returnedRowSetSha256"), tuple(row.get("visibleRows", [])), row.get("axElementCount"))
            matched.setdefault(shape, []).append(row)
        for shape, group in sorted(matched.items()):
            kind, width, height, model, returned, digest, visible, ax_count = shape
            metrics = {"count": len(group), "width": width, "height": height, "axElementCount": ax_count}
            if model is not None:
                metrics.update(modelRows=model, returnedRows=returned, returnedRowSetSha256=digest,
                               visibleRows=list(visible), missingVisibleRows=group[0]["missingVisibleRows"])
            for key in ("callMs", "startToReadyMs", "startToObservationMs", "pngBytes", "responseBytes"):
                values = [r[key] for r in group if key in r]
                if values:
                    metrics[key] = distribution(values)
            metrics["longestStallMs"] = distribution(r["heartbeat"]["longestStallMs"] for r in group)
            data["coverage"].setdefault(kind, []).append(metrics)
        output.setdefault(product, {}).setdefault(workload, {})[mode] = data
    return output


def validate_products(products, *, lane=False):
    profiles = {p["profile"] for p in products}
    names = [p.get("id", p["profile"]) for p in products]
    if not profiles or not profiles <= set(PROFILE) or (not lane and profiles != set(PROFILE)):
        raise ValueError("Expected all known comparison profiles, or an explicit isolated CI lane")
    if len(names) != len(set(names)) or any(not re.fullmatch(r"[A-Za-z0-9_-]+", n) for n in names):
        raise ValueError("Give every product a unique ID")
    if any(not p.get("pin") or not isinstance(p.get("argv"), list) or not p["argv"] for p in products):
        raise ValueError("Every product needs pin and argv")


async def with_fixture(product, workload, config, args, block, fixture, out, seen, write, stopped):
    name = product.get("id", product["profile"])
    verifier = fixture / "Contents/MacOS/BenchProbe"
    with tempfile.TemporaryDirectory(prefix="mac-use-benchmark-") as temporary:
        state = Path(temporary)
        with (out / f"{block:02d}-{name}-{workload}.fixture.stderr").open("wb") as log:
            launch = await asyncio.create_subprocess_exec(
                "/usr/bin/open", "-n", "-W", str(fixture), "--args", str(state), str(os.getpid()),
                stdout=log, stderr=log,
            )
            try:
                try:
                    await wait_text(state / "ready", "ready", 15)
                except TimeoutError as exc:
                    for i, mode in enumerate(["fresh"] + ["warm"] * args.warm):
                        write({"product": name, "block": block, "workload": workload, "sequence": i, "mode": mode,
                               "status": "error" if i == 0 else "skipped", "reason": str(exc)})
                    return
                await session_block(product, config, args, block, workload, (state, verifier, out), seen, write, stopped)
            finally:
                (state / "stop").touch()
                try:
                    # Fixture owns a background watchdog for a stalled AppKit main thread.
                    await asyncio.wait_for(launch.wait(), 10)
                except asyncio.TimeoutError:
                    launch.terminate()
                    raise RuntimeError("Old fixture did not exit; refusing to target two identical applications")


async def run(args):
    config = args.config.resolve()
    products = json.loads(config.read_text())["products"]
    validate_products(products, lane=args.isolated_lane)
    fixture = args.fixture.resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    machine = {
        "macOS": platform.mac_ver()[0], "architecture": platform.machine(), "python": platform.python_version(),
        "hardware": subprocess.check_output(["sysctl", "-n", "hw.model"], text=True).strip(),
        "osBuild": subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip(),
        "runner": os.getenv("ImageVersion"), "blocks": args.blocks, "warmPerSession": args.warm,
        "seed": args.seed, "consecutiveFailureLimit": args.max_failures, "tableRows": args.table_rows, "workloads": list(args.workloads), "products": products,
    }
    (out / "run.json").write_text(json.dumps(machine, indent=2))
    rng = random.Random(args.seed)
    seen, rows, streaks = set(), [], {}
    try:
        with (out / "samples.jsonl").open("w", buffering=1) as samples:
            def write(row):
                key = (row["product"], row["workload"])
                if row["status"] == "valid":
                    streaks[key] = 0
                elif row["status"] in ("invalid", "error"):
                    streaks[key] = streaks.get(key, 0) + 1
                samples.write(json.dumps(row) + "\n")
                rows.append(row)
            for block in range(1, args.blocks + 1):
                order = [(product, workload) for product in products for workload in args.workloads]
                rng.shuffle(order)
                for product, workload in order:
                    name = product.get("id", product["profile"])
                    def stopped():
                        return streaks.get((name, workload), 0) >= args.max_failures
                    if stopped():
                        for i, mode in enumerate(["fresh"] + ["warm"] * args.warm):
                            write({"product": name, "workload": workload, "block": block, "sequence": i, "mode": mode,
                                   "status": "skipped", "reason": "Consecutive failure limit reached"})
                        continue
                    await with_fixture(product, workload, config, args, block, fixture, out, seen, write, stopped)
    finally:
        totals = summary(rows)
        (out / "summary.json").write_text(json.dumps(totals, indent=2))
    print(json.dumps(totals, indent=2))
    return 0 if rows and all(row["status"] == "valid" for row in rows) else 1


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, required=True)
    parser.add_argument("--fixture", type=Path, required=True, help="Compiled MacUseBenchProbe.app")
    parser.add_argument("--out", type=Path, required=True, help="New results directory")
    parser.add_argument("--blocks", type=int, default=5, help="Fresh MCP sessions per product")
    parser.add_argument("--warm", type=int, default=5, help="Warm calls after each first observation")
    parser.add_argument("--timeout", type=float, default=60)
    parser.add_argument("--isolated-lane", action="store_true", help="Run a manifest containing a subset of fixed comparator profiles")
    parser.add_argument("--max-failures", type=int, default=3, help="Consecutive failures per product and workload before skipping remaining calls")
    parser.add_argument("--table-rows", type=int, default=10000)
    parser.add_argument("--workloads", nargs="+", choices=["ordinary", "large-table"], default=["ordinary", "large-table"])
    parser.add_argument("--wall-timeout", type=int, default=2400, help="Whole-run deadline in seconds")
    parser.add_argument("--seed", type=int, default=4821)
    args = parser.parse_args()
    if platform.system() != "Darwin" or min(args.blocks, args.warm, args.timeout, args.wall_timeout, args.max_failures) <= 0 or not math.isfinite(args.timeout):
        parser.error("Requires a macOS desktop, positive block count, warm count, and timeout")
    if not 1000 <= args.table_rows <= 50000 or len(args.workloads) != len(set(args.workloads)):
        parser.error("Choose 1,000–50,000 rows and unique workloads")
    try:
        sys.exit(asyncio.run(asyncio.wait_for(run(args), args.wall_timeout)))
    except TimeoutError:
        sys.exit("Whole-run deadline reached; keep partial samples.jsonl and logs, and report an incomplete run.")
