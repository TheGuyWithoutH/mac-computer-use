#!/usr/bin/env python3
"""Prepare four pinned products independently and run one interleaved suite on one hosted VM."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import subprocess
import sys
import time
import traceback
import urllib.request

import benchmark

ROOT = Path(__file__).resolve().parent
IDS = ("mac-use-baseline", "mac-use-candidate", "mac-cua", "peekaboo")
MAC_CUA = "471cd19bb1cafeaebd8721afcaecbd994becf82e"
MAC_CUA_TREE = "9f3c86ac3055070f466b1670e31c3609ee63ac89"
MAC_CUA_LOCK = "f9bbfb22a3dedeab73eb3ab4a9d633befacb28aff2cbad73b298f9419cc30f0f"
PEEKABOO = "fa2f76ed24ea8bc76e0f000124c909e96db3e29d"
PEEK_ARCHIVE = "8144e52690aa133f5337a328fa558691bd4d2203f41bf57a11b5896f592a0737"
MODES = {
    "preflight": {"blocks": 1, "warm": 1, "call": 30, "wall": 600},
    "full": {"blocks": 5, "warm": 20, "call": 30, "wall": 4500},
}
WORKLOADS = ("ordinary", "large-table")


def child_env(work):
    # Product processes need the logged-in desktop and tool PATH. Exclude GitHub
    # command files, artifact endpoints, action tokens and registry credentials.
    keys = ("HOME", "USER", "LOGNAME", "PATH", "TMPDIR", "SHELL", "DEVELOPER_DIR",
            "SDKROOT", "IMAGE_VERSION", "ImageVersion", "ImageOS", "XPC_FLAGS", "__CF_USER_TEXT_ENCODING")
    env = {key: os.environ[key] for key in keys if key in os.environ}
    env.update(LC_ALL="C", CI="true", GIT_TERMINAL_PROMPT="0", NPM_CONFIG_USERCONFIG="/dev/null",
               NPM_CONFIG_AUDIT="false", NPM_CONFIG_FUND="false", COMPUTER_USE_BACKEND="native",
               MAC_USE_CACHE_DIR=str(work / "helper-cache"), UV_CACHE_DIR=str(work / "uv-cache"),
               UV_PYTHON_INSTALL_DIR=str(work / "python"))
    return env


def command(args, cwd, env, log, timeout=180, capture=False):
    argv = [str(a) for a in args]
    print("+ " + " ".join(argv), file=log, flush=True)
    # All setup tools run as their own process group. stdout generally streams to
    # the artifact log, version and identity queries also return a short value.
    process = subprocess.Popen(argv, cwd=cwd, env=env, stdout=subprocess.PIPE if capture else log,
                               stderr=log, text=True, start_new_session=True)
    try:
        stdout, _ = process.communicate(timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait(timeout=5)
        raise RuntimeError(f"{argv[0]} exceeded {timeout}s") from exc
    if process.returncode:
        raise RuntimeError(f"{argv[0]} exited {process.returncode}; see setup/measurement log")
    if capture:
        log.write(stdout)
        log.flush()
    return (stdout or "").strip()


def sha256(file):
    digest = hashlib.sha256()
    with file.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def previous_tag(tags, releases):
    stable = {r["tag_name"] for r in releases if not r["draft"] and not r["prerelease"] and r.get("published_at")}
    for tag in tags:
        if re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag) and tag in stable:
            return tag
    raise ValueError("No published stable release tag in candidate parent's ancestry")


def published_releases():
    releases = []
    # Public, unauthenticated GitHub release metadata. Bound this setup step.
    for page in range(1, 6):
        url = f"https://api.github.com/repos/TheGuyWithoutH/mac-computer-use/releases?per_page=100&page={page}"
        req = urllib.request.Request(url, headers={"User-Agent": "mac-use-hosted-benchmark",
                                                  "Accept": "application/vnd.github+json"})
        with urllib.request.urlopen(req, timeout=12) as response:
            batch = json.load(response)
        releases.extend(batch)
        if len(batch) < 100:
            break
    return releases


def prepare(product, info, workspace, work, env, log):
    dest = work / product
    revision = os.environ.get("CANDIDATE_SHA", "")
    if product.startswith("mac-use-"):
        if not re.fullmatch("[0-9a-f]{40}", revision):
            raise ValueError("Expected a full immutable dispatch commit SHA")
        if command(["git", "rev-parse", "HEAD"], workspace, env, log, capture=True) != revision:
            raise ValueError("Candidate checkout differs from dispatch SHA")
        if product == "mac-use-baseline":
            default_branch = os.environ["DEFAULT_BRANCH"]
            remote_ref = "refs/remotes/origin/" + default_branch
            command(["git", "check-ref-format", "refs/heads/"+default_branch], workspace, env, log)
            # The checkout fetched the base repository, including all tags and
            # refs. A PR checkout points to its actual head, never its merge ref.
            base = command(["git","merge-base",revision+"^",remote_ref],workspace,env,log,capture=True)
            info["releaseBase"] = base
            tags = command(["git", "tag", "--merged", base, "--sort=-version:refname"],
                           workspace, env, log, capture=True).splitlines()
            tag = previous_tag(tags, published_releases())
            revision = command(["git", "rev-parse", tag+"^{commit}"], workspace, env, log, capture=True)
            info["releaseTag"] = tag
        info["revision"] = revision
        package = command(["git", "show", revision+":package.json"], workspace, env, log, capture=True)
        version = json.loads(package)["version"]
        info["version"] = version
        if product == "mac-use-baseline" and info["releaseTag"] != "v" + version:
            raise ValueError("Previous release tag and package version disagree")
        if os.environ.get("NODE_SETUP") != "success":
            raise ValueError("Pinned Node setup failed")
        command(["git", "worktree", "add", "--detach", dest, revision], workspace, env, log)
        command(["npm", "ci", "--no-audit", "--no-fund"], dest, env, log, timeout=300)
        command(["npm", "run", "build"], dest, env, log)
        # Prebuild both content-addressed helpers. A missing grant is evidence of
        # an unusable setup on this VM and does not execute an observation.
        command(["node", "dist/cli.js", "doctor"], dest, env, log, timeout=180)
        return {"id": product, "profile":"mac-use", "pin":revision, "version":version,
                "cwd":str(dest), "argv":["node","dist/cli.js","server"]}

    if product == "mac-cua":
        info.update(version="0.1.0", revision=MAC_CUA, tree=MAC_CUA_TREE, lockSha256=MAC_CUA_LOCK)
        if os.environ.get("UV_SETUP") != "success":
            raise ValueError("Pinned uv setup failed")
        command(["git","init","-q",dest], work, env, log)
        command(["git","fetch","--depth","1","https://github.com/hyprcat/mac-cua.git", MAC_CUA],dest,env,log)
        command(["git","checkout","-q","--detach","FETCH_HEAD"],dest,env,log)
        actual = command(["git","rev-parse","HEAD","HEAD^{tree}"],dest,env,log,capture=True).splitlines()
        if actual != [MAC_CUA,MAC_CUA_TREE] or sha256(dest/"uv.lock") != MAC_CUA_LOCK:
            raise ValueError("mac-cua source commit, tree or uv.lock checksum mismatch")
        if command(["uv","--version"],dest,env,log,capture=True).split()[:2] != ["uv","0.9.10"]:
            raise ValueError("Unexpected uv executable")
        command(["uv","sync","--frozen","--no-dev","--python","3.13.9"],dest,env,log,timeout=360)
        command([dest/".venv/bin/python","--version"],dest,env,log,capture=True)
        # mac-cua may prompt at its first tool call. Check its exact interpreter
        # noninteractively before starting an interleaved comparison.
        probe = (
            "import json, sys; from app._lib.accessibility import check_accessibility_permission; "
            "from app._lib.screenshot import check_screen_recording_permission; "
            "grants={'accessibility':bool(check_accessibility_permission(prompt=False)),"
            "'screenRecording':bool(check_screen_recording_permission())}; print(json.dumps(grants)); "
            "sys.exit(0 if all(grants.values()) else 1)"
        )
        command([dest/".venv/bin/python","-c",probe],dest,env,log,timeout=20)
        return {"id":product,"profile":"mac-cua","pin":MAC_CUA,"version":"0.1.0",
                "cwd":str(dest),"argv":[".venv/bin/python","main.py"]}

    info.update(version="4.9.10", revision=PEEKABOO, archiveSha256=PEEK_ARCHIVE)
    dest.mkdir()
    archive = work / "peekaboo.tar.gz"
    command(["curl","--proto","=https","--retry","2","--fail","--show-error","--silent","--location",
             "--max-time","90","https://github.com/openclaw/Peekaboo/releases/download/v4.9.10/peekaboo-macos-universal.tar.gz",
             "-o",archive],dest,env,log,timeout=180)
    if sha256(archive) != PEEK_ARCHIVE:
        raise ValueError("Peekaboo archive SHA-256 mismatch")
    command(["tar","-xzf",archive,"-C",dest],dest,env,log)
    matches = [p for p in dest.rglob("peekaboo") if p.is_file() and os.access(p, os.X_OK)]
    if len(matches) != 1:
        raise ValueError(f"Expected one Peekaboo executable, found {len(matches)}")
    binary = matches[0]
    info["binarySha256"] = sha256(binary)
    return {"id":product,"profile":"peekaboo","pin":PEEKABOO,"version":"4.9.10",
            "cwd":str(binary.parent),"argv":[str(binary),"mcp","serve","--transport","stdio"]}


def complete_rows(rows, setups, mode, incomplete_reason):
    # A setup error isn't a failed latency sample. Keep all planned slots, mark
    # them skipped, and leave the single setup failure in setup.json.
    records = {(r["product"],r["workload"],r["block"],r["sequence"]):r for r in rows}
    if len(records) != len(rows):
        raise ValueError("Duplicate sample coordinates in runner output")
    missing = []
    for product in IDS:
        for workload in WORKLOADS:
            for block in range(1, mode["blocks"]+1):
                for i in range(mode["warm"]+1):
                    if (product,workload,block,i) in records:
                        continue
                    entry = setups.get(product,{})
                    reason = ("Setup unavailable: " + entry.get("reason","setup incomplete")
                              if entry.get("status") != "ready" else incomplete_reason)
                    missing.append({"product":product,"workload":workload,"block":block,"sequence":i,
                                    "mode":"fresh" if i == 0 else "warm","status":"skipped","reason":reason})
    completed = rows + missing
    for row in completed:
        product = setups.get(row["product"], {})
        row.update(productVersion=product.get("version"), revision=product.get("revision"))
        if product.get("releaseTag"):
            row["releaseTag"] = product["releaseTag"]
    return completed


def write_json(path, data):
    path.write_text(json.dumps(data, indent=2) + "\n")


def main(args):
    mode = MODES[args.mode]
    args.report.mkdir(parents=True,exist_ok=True)
    args.work.mkdir(parents=True,exist_ok=False)
    env = child_env(args.work)
    setup_file = args.report / "setup.json"
    ready, setups = [], {}
    reason = "No measurement completed"
    outcome = 1
    try:
        for product in IDS:
            info = {"product":product}
            started = time.monotonic()
            with (args.report / f"setup-{product}.log").open("w") as log:
                try:
                    spec = prepare(product, info, args.workspace, args.work, env, log)
                    ready.append(spec)
                    info["status"] = "ready"
                except Exception as exc:
                    traceback.print_exc(file=log)
                    info.update(status="unavailable", reason=str(exc)[:350])
            info["setupSeconds"] = round(time.monotonic()-started, 3)
            setups[product] = info
            write_json(setup_file, setups)
        manifest = args.report / "suite.json"
        write_json(manifest, {"products":ready})
        if ready:
            result_dir = args.report / "measurement"
            bench_args = [sys.executable, ROOT/"benchmark.py", "--isolated-lane","--config", manifest,
                          "--fixture",args.fixture,"--out",result_dir, "--blocks",mode["blocks"],"--warm",mode["warm"],
                          "--timeout",mode["call"],"--wall-timeout",mode["wall"],"--max-failures",3,
                          "--table-rows",10000,"--workloads",*WORKLOADS,"--seed",4821]
            with (args.report/"measurement.log").open("w") as log:
                command(bench_args, ROOT, env, log, timeout=mode["wall"]+120)
            outcome = 0 if len(ready) == len(IDS) else 1
    except Exception as exc:
        reason = str(exc)[:350]
        print(reason, file=sys.stderr)
    finally:
        partial = args.report / "measurement/samples.jsonl"
        rows = [json.loads(line) for line in partial.read_text().splitlines() if line] if partial.exists() else []
        rows = complete_rows(rows, setups, mode, reason)
        (args.report/"samples.jsonl").write_text("".join(json.dumps(row)+"\n" for row in rows))
        write_json(args.report/"summary.json",benchmark.summary(rows))
        source = [f"{p}: {d.get('version','unknown')} @ {d.get('revision','unknown')} ({d['status']})"
                  for p,d in setups.items()]
        print("\n".join(source))
        print(f"{sum(r['status']=='valid' for r in rows)}/{len(rows)} planned observations validated")
    return 0 if outcome == 0 and rows and all(r["status"] == "valid" for r in rows) else 1


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--mode",choices=MODES,required=True)
    for field in ("workspace","report","work","fixture"):
        ap.add_argument("--"+field,type=lambda p:Path(p).resolve(),required=True)
    params = ap.parse_args()
    if platform.system() != "Darwin":
        ap.error("Hosted measurements require a macOS desktop")
    sys.exit(main(params))
