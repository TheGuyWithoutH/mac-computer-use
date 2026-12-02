# macOS MCP snapshot benchmark

Compare Mac Use, mac-cua and Peekaboo on an ordinary AppKit window and a large native table. Both workloads request the full element descriptions each product can export and a fresh inline window PNG. Each new server session has one fresh-process observation followed by warm observations. Live competitor results require a disposable macOS GUI runner.

## GitHub-hosted comparison

The [GitHub Actions workflow](../../.github/workflows/benchmark-macos.yml) runs both Mac Use revisions and both competitors on one macOS 15 VM. Product/workload pairs are interleaved in seeded random order within each block.

- **Manual run.** From Actions, select *macOS snapshot benchmarks* and choose `preflight` or `full`. A manual run targets the selected ref’s commit.
- **Benchmark pull request.** Changes to the workflow or `benchmarks/macos/**` trigger the same job. The default is `full`. Include `[benchmark-preflight]` in the pull request body for the quick mode. The workflow checks out the actual PR head SHA. Baseline selection intersects the candidate parent with the default branch ancestry, then selects the highest stable ancestor tag with a published GitHub Release. The source package version must match that tag.
- **Sample count.** Preflight plans one fresh and one warm observation per product/workload, 16 observations overall. Full plans five fresh sessions and 20 warm observations per session, giving 100 warm observations per product/workload and 840 observations overall.
- **Failure handling.** Each product gets an independent setup status and log. Available competitors and Mac Use revisions share the same measurement run if another setup fails. Three consecutive executed failures stop one product/workload. A valid result resets that counter. The driver marks remaining slots skipped, keeps the specific failure diagnostics and returns a failing job status. Setup or missing permission never becomes a zero-latency sample.
- **Time limits.** Each MCP request and handshake has 30 seconds. The driver gets 10 minutes in preflight or 75 minutes in full mode. Individual setup commands are time-limited. The hosted measurement step also caps preparation plus measurement at 48 or 125 minutes, inside a 150-minute job limit.
- **Artifacts.** GitHub uploads `samples.jsonl`, `summary.json`, `setup.json`, the individual logs and raw driver output even after product failures. Sample records include release version and revision. A shared fixture build or checkout failure yields runner and step diagnostics. A hard cancellation can prevent GitHub’s final upload.

A dedicated step saves published release metadata to `published-releases.json` using the job’s read-only GitHub token. The benchmark reads that file to choose the baseline. Checkout disables persisted credentials. Third-party products run with an explicit environment allowlist. The mac-cua checkout verifies its Git commit, source tree and SHA-256 of the frozen lockfile. The official Peekaboo universal archive is checked against its release digest. The workflow also pins action commits, Node 22.16.0, uv 0.9.10 and Python 3.13.9 for mac-cua.

## Pinned implementations

| Product | Version and source | MCP request |
| --- | --- | --- |
| Mac Use | The exact candidate commit and its previous published release. Each result records the package version and Git SHA. The driver builds both revisions from their own lockfiles. | `get_app_state({app: "org.macuse.benchmark.fixture"})` |
| mac-cua | v0.1.0, commit `471cd19bb1cafeaebd8721afcaecbd994becf82e`, Apache-2.0. The only downloadable release asset is a demo video. Build the Python 3.13 environment from the checked-in uv lock. [Release](https://github.com/hyprcat/mac-cua/releases/tag/v0.1.0) · [Tool and PNG contract](https://github.com/hyprcat/mac-cua/blob/471cd19bb1cafeaebd8721afcaecbd994becf82e/app/server.py#L42-L57) · [PNG response](https://github.com/hyprcat/mac-cua/blob/471cd19bb1cafeaebd8721afcaecbd994becf82e/app/server.py#L246-L256) | `get_app_state({app: "org.macuse.benchmark.fixture"})` |
| Peekaboo | v4.9.10, commit `fa2f76ed24ea8bc76e0f000124c909e96db3e29d`, MIT. Official universal release tarball SHA-256 `8144e52690aa133f5337a328fa558691bd4d2203f41bf57a11b5896f592a0737`. macOS 15 or newer. [Release](https://github.com/openclaw/Peekaboo/releases/tag/v4.9.10) · [Tool input](https://github.com/openclaw/Peekaboo/blob/fa2f76ed24ea8bc76e0f000124c909e96db3e29d/Core/PeekabooCore/Sources/PeekabooAgentRuntime/MCP/Tools/SeeTool.swift#L30-L105) · [PNG response](https://github.com/openclaw/Peekaboo/blob/fa2f76ed24ea8bc76e0f000124c909e96db3e29d/Core/PeekabooCore/Sources/PeekabooAgentRuntime/MCP/Tools/SeeTool.swift#L375-L393) | `see({app_target:"MacUseBenchProbe", fresh:true, include_elements:true})`. The fresh flag requests an uncached AX tree. OCR and annotations use the pinned defaults (off). |

## Workloads

| Workload | Independent checks |
| --- | --- |
| Ordinary document | A single 480 × 300 point AppKit content view with a changing AX button label and a separate colored barcode. |
| Large table | The same window, label and barcode, plus a native scrollable `NSTableView` backed by 10,000 model rows. The table exposes a fresh AX identity and individually numbered, nonce-tagged cells. The fixture reports the actual model count and the rows that fit completely inside its current viewport. |

Choose 1,000 to 50,000 rows with `--table-rows`. Use the same count for every product. Both workloads run by default. The fixture rebuilds the row values and waits for window presentation before each measured call. Every observation must return the current AX button label and exactly one inline PNG whose barcode, aspect ratio and window coverage match. The button label is never drawn or included in request arguments.

The driver reads MCP text for every product and also checks Mac Use’s `structuredContent.snapshot.elements`. Both Peekaboo workloads request `include_elements: true` and verify the exported `_meta.ui_elements` record. mac-cua exports formatted indexed descriptions in its MCP `<app_state>` text. Each sample records how many elements the product returned. [Peekaboo element export](https://github.com/openclaw/Peekaboo/blob/fa2f76ed24ea8bc76e0f000124c909e96db3e29d/Core/PeekabooCore/Sources/PeekabooAgentRuntime/MCP/Tools/ObservedElementTableMetadata.swift) · [mac-cua response formatter](https://github.com/hyprcat/mac-cua/blob/471cd19bb1cafeaebd8721afcaecbd994becf82e/app/server.py#L208-L257) · [mac-cua tree serializer](https://github.com/hyprcat/mac-cua/blob/471cd19bb1cafeaebd8721afcaecbd994becf82e/app/_lib/tree.py#L232-L297)

Large-table results also need the current AX table sentinel and at least one current, in-range row. The driver counts unique row IDs, rejects mixed generations, and records which visible rows were missing. Timings are grouped by the coverage actually delivered.

- **Full model** requires all expected row IDs.
- **Visible covered** requires every row the fixture independently reports as fully visible. The output records the returned row count, which can exceed the visible count.
- **Explicitly truncated** allows a missing visible row only when the MCP output also contains an explicit AX truncation message or a true `structuredContent.snapshot.truncated` flag. The result retains the evidence. Missing table contents without either proof fail validation.

Each coverage group has separate timing distributions for the same returned AX element count and PNG dimensions. Table distributions also require the same model size, fully visible row indices and set of returned rows. The summary records the row count and a SHA-256 digest of the sorted row indices so two products’ outputs can be matched. Compare speed only across matching groups, and report completion rates alongside it. The row count measures what reached the client. The benchmark does not measure the number of Accessibility calls inside each tool.

## Run on a disposable macOS desktop

Use macOS 15 or later, a logged-in desktop, Xcode command-line tools, Node 22+, uv and Python 3.13. The screen and Accessibility processes need their respective grants in that session. A standard hosted runner may provision one launch context without authorizing the other products. mac-cua may request permission on its first tool call. Limit the job to a desktop containing only disposable fixtures. [mac-cua permission checks](https://github.com/hyprcat/mac-cua/blob/471cd19bb1cafeaebd8721afcaecbd994becf82e/main.py#L18-L39) · [Peekaboo’s local MCP process](https://github.com/openclaw/Peekaboo/blob/fa2f76ed24ea8bc76e0f000124c909e96db3e29d/docs/MCP.md#L14-L23)

The workflow pins Node and uv. To reproduce it on a disposable logged-in Mac, install those versions, use a full checkout including the default branch and release tags, and run these commands from the repository root. Set `DEFAULT_BRANCH` to the repository’s default branch.

```sh
export CANDIDATE_SHA="$(git rev-parse HEAD)"
export DEFAULT_BRANCH=main
export NODE_SETUP=success UV_SETUP=success
cd benchmarks/macos
./build-fixture.sh "$PWD/build"
python3 -m unittest -v test_benchmark.py test_hosted.py
BENCH_RUN="$(mktemp -d)"
mkdir -p "$BENCH_RUN/evidence"
gh api --paginate --slurp 'repos/TheGuyWithoutH/mac-computer-use/releases?per_page=100' \
  | jq '[.[][] | select(.draft == false and .prerelease == false and .published_at != null) | {tag_name,draft,prerelease,published_at}]' \
  > "$BENCH_RUN/evidence/published-releases.json"
python3 hosted.py --mode preflight --workspace ../.. \
  --fixture "$PWD/build/MacUseBenchProbe.app" --work "$BENCH_RUN/products" --report "$BENCH_RUN/evidence"
```

For the full sample count, choose `--mode full` with a fresh run directory. Archive the evidence directory even if some products fail. Compare results within one runner and architecture.

## Timing and app responsiveness

Each block runs product/workload pairs sequentially in seeded random order. Every pair gets a new fixture process and a new MCP server. Warm requests reuse those same processes. This isolates one product’s cached AX objects and any stalled UI from the next pair. Each sample uses a nonce unique across the run.

- `startToReadyMs` covers MCP process start, initialization and tool discovery. `startToObservationMs` includes the first request. `callMs` measures the stdio round trip through decoding the JSON response. The driver stops the clock before it validates the AX output or PNG.
- A 10 ms timer runs on the fixture’s main run loop in common modes. Both the client and fixture use the same POSIX monotonic clock. The driver sends the measured request interval back to the fixture after the call. The fixture must have timer timestamps bracketing both ends.
- `heartbeat.tickCount` counts callbacks during that request. `longestGapMs` is the longest full interval between consecutive callbacks touching the request. `longestStallMs` is the longest overdue part of any callback interval, clipped to the request. A 100 ms gap in a 10 ms timer contributes at most 90 ms of stall. Each fresh sample also records a 250 ms idle measurement from the same fixture.
- Timer delays can also reflect system scheduling. Interpret them as a measurement of main-run-loop responsiveness on that runner. They do not directly measure human input latency.

`samples.jsonl` records individual outcomes. `summary.json` separates ordinary and table workloads, fresh and warm sessions, and the three table coverage groups. It preserves valid, invalid, error and skipped counts. App-stall distributions also include invalid and error calls whenever the fixture can answer. Missing heartbeat evidence is counted explicitly. Each p95 requires at least 20 measured samples within its own group. Only validated responses enter latency distributions. A call timeout closes the MCP process group and marks further calls in that session skipped. An incomplete or failed run exits nonzero. Partial samples and per-process diagnostics remain available.
