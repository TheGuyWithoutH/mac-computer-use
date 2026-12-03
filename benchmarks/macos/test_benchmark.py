import asyncio
import base64
import json
import struct
import subprocess
import sys
import tempfile
import time
import unittest
import zlib
from argparse import Namespace
from pathlib import Path

import benchmark as b

ROOT = Path(__file__).resolve().parent
VERIFIER = ROOT / "build/MacUseBenchProbe.app/Contents/MacOS/BenchProbe"


def png(token):
    width, height = 480, 322
    bits = "Y" + f"{int(token, 16):024b}" + "Y"
    rgb = {"Y": (255, 230, 0), "1": (237, 30, 25), "0": (20, 204, 201)}
    background = bytes([58, 61, 66]) * width
    stripe = background[:45 * 3] + b"".join(bytes(rgb[key]) * 15 for key in bits) + background[:45 * 3]
    raw = b"".join(b"\x00" + (stripe if 115 < y < 215 else background) for y in range(height))
    def chunk(key, data):
        return struct.pack(">I", len(data)) + key + data + struct.pack(">I", zlib.crc32(key + data))
    ihdr = struct.pack(">2I5B", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def response(text_nonce, pixel_nonce):
    return {"structuredContent": {"snapshot": {"elements": [{"label": "BenchAX-" + text_nonce}]}}, "content": [
        {"type": "text", "text": "AXButton BenchAX-" + text_nonce},
        {"type": "image", "mimeType": "image/png", "data": base64.b64encode(png(pixel_nonce)).decode()},
    ]}


def fake_server(state, condition):
    for raw in sys.stdin:
        req = json.loads(raw)
        if "id" not in req:
            continue
        if req["method"] == "initialize":
            result = {"protocolVersion": "2025-06-18", "serverInfo": {"name": "fake"}}
        elif req["method"] == "tools/list":
            result = {"tools": [{"name": "get_app_state"}]}
        elif req["method"] == "tools/call":
            if condition == "timeout":
                time.sleep(30)
            ack = json.loads((state / "ack").read_text())
            token = ack["token"]
            result = response(token, f"{int(token, 16) ^ 1:06X}" if condition == "stale" else token)
            if ack["workload"] == "large-table":
                result["structuredContent"]["snapshot"]["elements"].append({"id": "BenchTable-" + token,
                    "children": [{"value": f"BenchRow-{token}-{i:05d}"} for i in ack["visible"]]})
                result["content"][0]["text"] += "\nAXTable BenchTable-" + token
                result["content"][0]["text"] += "".join(f"\nAXCell BenchRow-{token}-{i:05d}" for i in ack["visible"])
        else:
            raise ValueError(req["method"])
        print(json.dumps({"jsonrpc": "2.0", "id": req["id"], "result": result}), flush=True)


def ack(token="CE3721", workload="ordinary"):
    return {"token": token, "workload": workload, "rows": 1000 if workload == "large-table" else 0,
            "visible": [0, 1, 2] if workload == "large-table" else []}


def table_text(rows, token="CE3721"):
    return "AXTable BenchTable-" + token + "\n" + "\n".join(f"AXCell BenchRow-{token}-{i:05d}" for i in rows)


class Tests(unittest.TestCase):
    def test_valid_screenshot(self):
        result = b.verify_result(response("CE3721", "CE3721"), ack(), VERIFIER)
        self.assertEqual((result["width"], result["height"]), (480, 322))

    def test_profiles_validate_the_exported_accessibility_values(self):
        scope = ack(workload="large-table")
        token = scope["token"]
        for profile in b.PROFILE:
            with self.subTest(profile=profile):
                payload = response(token, token)
                table = "BenchTable-" + token
                label = "BenchAX-" + token
                cells = [{"value": f"BenchRow-{token}-{i:05d}"} for i in scope["visible"]]
                if profile == "peekaboo":
                    self.assertEqual(b.PROFILE[profile][1], {"app_target": "MacUseBenchProbe", "fresh": True, "include_elements": True})
                    payload["content"][0]["text"] = "Elements found: 5"
                    payload["_meta"] = {"ui_elements": [{"label": label}, {"identifier": table}, *cells]}
                elif profile == "mac-use":
                    payload["content"][0]["text"] = "Snapshot"
                    payload["structuredContent"] = {"snapshot": {"elements": [
                        {"title": label}, {"id": table, "children": cells}]}}
                else:
                    payload["content"][0]["text"] = "<app_state>\n0 button " + label + "\n[1] table " + table + "\n" + "\n".join(
                        f"  [{i+2}] cell {cell['value']}" for i, cell in enumerate(cells)) + "\n</app_state>"
                actual = b.verify_result(payload, scope, VERIFIER, profile)
                self.assertEqual(actual["coverage"], "visible-covered")
                self.assertEqual(actual["returnedRows"], 3)
                self.assertEqual(actual["axElementCount"], 5)
                payload["content"][0]["text"] += "\nBenchAX-A0A0A0"
                with self.assertRaisesRegex(ValueError, "accessibility marker"):
                    b.verify_result(payload, scope, VERIFIER, profile)

    def test_ordinary_requires_the_exported_description_and_reports_its_size(self):
        token = "CE3721"
        for profile in ("peekaboo","mac-use"):
            payload = response(token, token)
            if profile == "peekaboo":
                payload["_meta"] = {"ui_elements": [{"label": "BenchAX-" + token}, {"role": "window"}]}
            else:
                payload["structuredContent"]["snapshot"]["elements"].append({"role": "AXWindow"})
            self.assertEqual(b.verify_result(payload, ack(), VERIFIER, profile)["axElementCount"], 2)
            payload.pop("_meta" if profile == "peekaboo" else "structuredContent")
            with self.assertRaisesRegex(ValueError, "element table"):
                b.verify_result(payload, ack(), VERIFIER, profile)
        payload = response(token, token)
        payload["content"][0]["text"] = "<app_state>\n[0] window\n  [1] button BenchAX-" + token + "\n</app_state>"
        self.assertEqual(b.verify_result(payload, ack(), VERIFIER, "mac-cua")["axElementCount"], 2)

    def test_ordinary_latency_groups_separate_exported_element_counts(self):
        first = {"product": "test", "workload": "ordinary", "mode": "warm", "status": "valid",
                 "width": 480, "height": 322, "callMs": 30, "axElementCount": 3, "heartbeat": {"longestStallMs": 0}}
        groups = b.summary([first, {**first, "axElementCount": 5, "callMs": 60}])["test"]["ordinary"]["warm"]["coverage"]["ordinary"]
        self.assertEqual([(g["axElementCount"], g["callMs"]["median"]) for g in groups], [(3, 30), (5, 60)])

    def test_recognizes_mac_cua_collapse_in_its_own_tree(self):
        data = b.table_evidence({}, table_text([0]) + "\n  ... (55 more items hidden)", ack(workload="large-table"), profile="mac-cua")
        self.assertEqual(data["coverage"], "explicitly-truncated")

    def test_truncation_diagnostic_cannot_supply_a_missing_element(self):
        payload = response("CE3721", "CE3721")
        payload["_meta"] = {"observation": {"warnings": ["AX tree truncated. BenchTable-CE3721. BenchRow-CE3721-00002"]},
                            "ui_elements": [{"label": "BenchAX-CE3721"}, {"value": "BenchRow-CE3721-00000"}]}
        with self.assertRaisesRegex(ValueError, "table sentinel"):
            b.verify_result(payload, ack(workload="large-table"), VERIFIER, "peekaboo")
        payload["_meta"]["ui_elements"].append({"identifier": "BenchTable-CE3721"})
        data = b.verify_result(payload, ack(workload="large-table"), VERIFIER, "peekaboo")
        self.assertEqual((data["coverage"], data["returnedRows"]), ("explicitly-truncated", 1))

    def test_latency_groups_match_pixels_and_the_exact_returned_rows(self):
        scope = ack(workload="large-table")
        base = {"product": "test", "mode": "warm", "workload": "large-table", "status": "valid", "heartbeat": {"longestStallMs": 1}}
        rows = []
        for width, ids, time_ms in [(480, [0, 1, 2], 10), (960, [0, 1, 2], 20),
                                    (480, [0, 1, 2, 3], 30), (480, [0, 1, 2, 4], 40)]:
            evidence = b.table_evidence({}, table_text(ids), scope)
            rows.append({**base, **evidence, "width": width, "height": width * 2 // 3, "callMs": time_ms})
        groups = b.summary(rows)["test"]["large-table"]["warm"]["coverage"]["visible-covered"]
        self.assertEqual(sorted(g["callMs"]["median"] for g in groups), [10, 20, 30, 40])
        self.assertTrue(all(g["count"] == 1 for g in groups))

    def test_stale_tree_and_stale_image_are_detected_separately(self):
        with self.assertRaisesRegex(ValueError, "accessibility marker"):
            b.verify_result(response("ABCDEF", "CE3721"), ack(), VERIFIER)
        with self.assertRaisesRegex(ValueError, "barcode"):
            b.verify_result(response("CE3721", "ABCDEF"), ack(), VERIFIER)

    def test_missing_png_fails(self):
        with self.assertRaisesRegex(ValueError, "inline window PNG"):
            payload = response("CE3721", "CE3721")
            payload["content"].pop()
            b.verify_result(payload, ack(), VERIFIER)

    def test_complete_viewport_and_truncated_are_different_coverage(self):
        scope = ack(workload="large-table")
        for rows, expected in ((range(1000), "full-model"), ([0, 0, 1, 2, 9], "visible-covered"), ([0], "explicitly-truncated")):
            payload = {"structuredContent": {"warnings": ["Accessibility tree truncated for large child lists."]}}
            evidence = b.table_evidence(payload, table_text(rows), scope)
            self.assertEqual(evidence["coverage"], expected)
            self.assertEqual(evidence["returnedRows"], len(set(rows)))
        flagged = b.table_evidence({"structuredContent":{"snapshot":{"truncated":True}}}, table_text([0]), scope)
        self.assertEqual(flagged["coverage"], "explicitly-truncated")
        for text in [table_text([]), table_text([0]), table_text([0, 1, 1000]),
                     table_text([0, 1, 2]) + "\nBenchRow-020202-00003", table_text([0], "030303"),
                     table_text([0]) + "\nThe screenshot was truncated"]:
            with self.assertRaises(ValueError):
                b.table_evidence({}, text, scope)

    def test_shared_monotonic_heartbeat_clips_intervals_at_the_call_boundary(self):
        subprocess.run([VERIFIER, "--heartbeat-self-test"], check=True, capture_output=True, timeout=5)

    def test_candidate_uses_same_request_with_a_separate_result_id(self):
        products = [{"profile": profile, "pin": "fixture", "argv": ["fixture"]} for profile in b.PROFILE]
        candidate = {**products[0], "pin": "candidate", "id": "mac-use-candidate"}
        b.validate_products(products + [candidate])
        with self.assertRaises(ValueError):
            b.validate_products(products + [products[0]])

    def test_protocol_preserves_invalid_timeout_and_heartbeat_evidence(self):
        async def sample():
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                async def acknowledge():
                    while True:
                        req = root / "request"
                        if req.exists():
                            data = json.loads(req.read_text())
                            b.atomic_json(root / "ack", ack(data["token"], data["workload"]))
                        measure = root / "heartbeat-request"
                        if measure.exists():
                            q = json.loads(measure.read_text())
                            b.atomic_json(root / "heartbeat", {"id": q["id"], "stats": {
                                "timerPeriodMs": 10, "intervalMs": (q["end"] - q["start"])/1e6,
                                "tickCount": 1, "longestGapMs": 11.5, "longestStallMs": 1.5}})
                        await asyncio.sleep(0.002)
                service = asyncio.create_task(acknowledge())
                rows, seen = [], set()
                try:
                    patterns = [("good","ordinary"), ("stale","ordinary"), ("timeout","ordinary"), ("good","large-table")]
                    for block, (condition, workload) in enumerate(patterns, 1):
                        product = {"profile": "mac-use", "id": "mac-use-candidate",
                                   "argv": [sys.executable, __file__, "--fake-server", tmp, condition]}
                        timeout = 0.5 if condition == "timeout" else 5
                        await b.session_block(product, root / "config", Namespace(timeout=timeout, warm=2, table_rows=1000),
                                              block, workload, (root, VERIFIER, root), seen, rows.append)
                finally:
                    service.cancel()
                self.assertEqual(len(seen), 10)
                self.assertEqual([r["status"] for r in rows], ["valid"]*3 + ["invalid"]*3 + ["error","skipped","skipped"] + ["valid"]*3)
                sums = b.summary(rows)["mac-use-candidate"]
                plain = sums["ordinary"]
                self.assertEqual(plain["fresh"]["valid"], 1)
                self.assertEqual(plain["warm"]["invalid"], 2)
                self.assertEqual(plain["warm"]["skipped"], 2)
                self.assertEqual(plain["fresh"]["observedStallMsByStatus"]["error"]["n"], 1)
                self.assertNotIn("p95", plain["warm"]["coverage"]["ordinary"][0]["callMs"])
                self.assertIn("startToObservationMs", plain["fresh"]["coverage"]["ordinary"][0])
                self.assertEqual(sums["large-table"]["warm"]["coverage"]["visible-covered"][0]["returnedRows"], 3)
        asyncio.run(sample())


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--fake-server":
        fake_server(Path(sys.argv[2]), sys.argv[3])
    else:
        unittest.main()
