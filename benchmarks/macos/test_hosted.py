import asyncio
import json
import os
import subprocess
from pathlib import Path
import tempfile
import unittest
from unittest import mock
from argparse import Namespace

import benchmark as b
import hosted as h


class HostedTests(unittest.TestCase):
    def test_release_selection_requires_a_published_stable_ancestor(self):
        releases = [
            {"tag_name":"v0.7.0","draft":True,"prerelease":False,"published_at":None},
            {"tag_name":"v0.6.0-rc.1","draft":False,"prerelease":True,"published_at":"today"},
            {"tag_name":"v0.5.0","draft":False,"prerelease":False,"published_at":"today"},
            {"tag_name":"v0.4.0","draft":False,"prerelease":False,"published_at":"yesterday"},
        ]
        self.assertEqual(h.previous_tag(["v0.7.0","v0.6.0-rc.1","v0.4.0"], releases),"v0.4.0")
        with self.assertRaises(ValueError):
            h.previous_tag(["v0.3.0"], releases)

    def test_pr_uses_actual_head_and_a_release_shared_with_default_branch(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root/"repo"
            repo.mkdir()
            def git(*args):
                return subprocess.check_output(["git","-c","user.name=Benchmark Fixture",
                     "-c","user.email=fixture@example.invalid","-c","commit.gpgSign=false",*args],cwd=repo,text=True).strip()
            git("init","-q","-b","main")
            for version in ("0.4.0","9.0.0","0.5.0"):
                if version=="9.0.0":
                    git("checkout","-q","-b","benchmark-pr")
                (repo/"package.json").write_text(json.dumps({"version":version}))
                git("add","package.json")
                git("commit","-qm","version "+version)
                if version!="0.5.0":
                    git("tag","v"+version)
                if version=="0.4.0":
                    git("update-ref","refs/remotes/origin/main",git("rev-parse","HEAD"))
            head = git("rev-parse","HEAD")
            releases = [{"tag_name":tag,"draft":False,"prerelease":False,"published_at":"today"}
                        for tag in ("v9.0.0","v0.4.0")]
            env = {"CANDIDATE_SHA":head,"GITHUB_SHA":"0"*40,"DEFAULT_BRANCH":"main","NODE_SETUP":"failure"}
            info = {}
            release_file = root/"published-releases.json"
            release_file.write_text(json.dumps(releases))
            with mock.patch.dict(os.environ,env), (root/"setup.log").open("w") as log:
                with self.assertRaisesRegex(ValueError,"Node setup"):
                    h.prepare("mac-use-baseline",info,repo,root,h.child_env(root),log,release_file)
                release_file.unlink()
                with self.assertRaisesRegex(ValueError,"metadata is missing"):
                    h.prepare("mac-use-baseline",{},repo,root,h.child_env(root),log,release_file)
                candidate = {}
                with self.assertRaisesRegex(ValueError,"Node setup"):
                    h.prepare("mac-use-candidate",candidate,repo,root,h.child_env(root),log,release_file)
            self.assertEqual(info["version"], "0.4.0")
            self.assertEqual(info["revision"], git("rev-parse","v0.4.0"))
            self.assertEqual(candidate["revision"],head)
            self.assertEqual(candidate["version"],"0.5.0")

    def test_product_processes_receive_no_credential_or_workflow_command_variables(self):
        keys = ["NODE_AUTH_TOKEN","NPM_TOKEN","GITHUB_TOKEN","GH_TOKEN","GITHUB_ENV",
                "GITHUB_OUTPUT","ACTIONS_RUNTIME_TOKEN","ACTIONS_ID_TOKEN_REQUEST_URL","ACTIONS_RESULTS_URL"]
        with mock.patch.dict(os.environ, dict.fromkeys(keys,"mock-sensitive")):
            env = h.child_env(Path("/tmp/fixture"))
        self.assertFalse(set(keys) & set(env))
        self.assertEqual(env["NPM_CONFIG_USERCONFIG"],"/dev/null")
        self.assertIn("PATH",env)

    def test_unavailable_competitor_preserves_both_mac_use_variants_and_all_planned_slots(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            args = Namespace(mode="preflight",work=root/"work",report=root/"out",workspace=root,fixture=root)
            def prepare(product,info,*rest):
                info.update(version="1.2.3",revision="a"*40)
                if product == "mac-cua":
                    raise ValueError("wheel unavailable")
                return {"id":product,"profile":"peekaboo" if product == "peekaboo" else "mac-use","pin":info["revision"]}
            def measure(argv,*rest,**kwargs):
                specs = json.loads(Path(argv[argv.index("--config")+1]).read_text())["products"]
                self.assertEqual([p["id"] for p in specs],["mac-use-baseline","mac-use-candidate","peekaboo"])
                out = Path(argv[argv.index("--out")+1])
                out.mkdir()
                rows = []
                for product in specs:
                    for kind in h.WORKLOADS:
                        for seq in [0,1]:
                            rows.append({"product":product["id"],"block":1,"sequence":seq,"mode":"warm" if seq else "fresh",
                                         "workload":kind,"status":"valid","callMs":15,"width":480,"height":320,
                                         "heartbeat":{"longestStallMs":0.5}})
                (out/"samples.jsonl").write_text("".join(json.dumps(r)+"\n" for r in rows))
            with mock.patch.object(h,"prepare",side_effect=prepare), mock.patch.object(h,"command",side_effect=measure):
                self.assertEqual(h.main(args), 1)
            rows = [json.loads(s) for s in (args.report/"samples.jsonl").read_text().splitlines()]
            self.assertEqual(len(rows),16)
            self.assertEqual(sum(r["status"]=="valid" for r in rows),12)
            failed = [r for r in rows if r["product"]=="mac-cua"]
            self.assertTrue(all(r["status"]=="skipped" and "wheel unavailable" in r["reason"] for r in failed))
            self.assertTrue(all(r["productVersion"]=="1.2.3" and r["revision"]=="a"*40 for r in rows))

    def test_failure_breaker_applies_to_one_product_and_one_workload(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            config = root/"suite.json"
            specs = [{"id":name,"pin":"a"*40,"argv":["fixture"],"profile":"mac-use"} for name in ("bad","good")]
            config.write_text(json.dumps({"products":specs}))
            args = Namespace(config=config,fixture=root,out=root/"result",isolated_lane=True,
                             seed=7,blocks=5,warm=2,max_failures=3,workloads=h.WORKLOADS,table_rows=1000)
            launches = []
            async def fake_fixture(product, workload, config, args, block, fixture, out, seen, write, stopped):
                name = product["id"]
                launches.append((name,workload,block))
                for i,mode in enumerate(("fresh","warm","warm")):
                    row = {"product":name,"workload":workload,"block":block,"sequence":i,"mode":mode}
                    if name=="bad" and workload=="large-table":
                        row.update(status="invalid",reason="No AX evidence")
                    else:
                        row.update(status="valid",width=480,height=320,heartbeat={"longestStallMs":1})
                    write(row)
            with mock.patch.object(b,"with_fixture",side_effect=fake_fixture), \
                    mock.patch.object(b.subprocess,"check_output",return_value="fixture"), mock.patch("builtins.print"):
                self.assertEqual(asyncio.run(b.run(args)),1)
            self.assertEqual(sum(p=="bad" and w=="large-table" for p,w,_ in launches),1)
            self.assertEqual(sum(p=="good" for p,_,_ in launches),10)
            rows = [json.loads(s) for s in (args.out/"samples.jsonl").read_text().splitlines()]
            self.assertEqual(len(rows),60)
            self.assertEqual(sum(r["status"]=="invalid" for r in rows),3)
            self.assertEqual(sum(r["status"]=="skipped" for r in rows),12)

    def test_full_mode_plans_one_hundred_warm_observations_per_pair(self):
        m = h.MODES["full"]
        self.assertEqual(m["blocks"]*m["warm"],100)
        rows = h.complete_rows([],{},m,"driver deadline")
        self.assertEqual(len(rows),840)
        self.assertEqual(len({(r["product"],r["workload"],r["block"],r["sequence"]) for r in rows}),840)


if __name__ == "__main__":
    unittest.main()
