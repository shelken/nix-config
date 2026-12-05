import json
import os
import subprocess
import sys
import unittest
from pathlib import Path

from testenv import FAKE_MSB, SbEnv

DELEGATE_FAKE_MSB = (
    FAKE_MSB.replace(
        '    elif rest[1:2] == ["/fake/launcher"]:\n        rc = st["run_rc"]\n',
        '    elif rest[1:2] == ["/fake/launcher"]:\n'
        '        spec_path = os.environ.get("FAKE_AGENT_SPEC")\n'
        '        if spec_path and os.path.isfile(spec_path):\n'
        '            import subprocess as _sp\n'
        '            spec = json.load(open(spec_path))\n'
        '            work_cwd = rest[4]\n'
        '            if spec.get("mode") == "commit":\n'
        '                p = os.path.join(work_cwd, spec.get("file", "change.txt"))\n'
        '                with open(p, "w", encoding="utf-8") as _f:\n'
        '                    _f.write(spec.get("content", "hello\\n"))\n'
        '                _sp.run(["git", "-C", work_cwd, "add", "."], check=True)\n'
        '                _sp.run(["git", "-C", work_cwd, "commit", "-q", "-m", spec.get("commit_msg", "agent commit")], check=True)\n'
        '            if spec.get("stdout"):\n'
        '                print(spec["stdout"])\n'
        '            if spec.get("stderr"):\n'
        '                print(spec["stderr"], file=sys.stderr)\n'
        '            rc = int(spec.get("rc", 0))\n'
        '        else:\n'
        '            rc = st["run_rc"]\n',
    )
)

FAKE_GH = r'''#!{python}
import json, os, sys
log_path = os.environ["FAKE_GH_LOG"]
entries = json.load(open(log_path)) if os.path.isfile(log_path) else []
args = sys.argv[1:]
body = None
if "--body-file" in args:
    bf = args[args.index("--body-file") + 1]
    body = open(bf, encoding="utf-8").read()
entries.append({"args": args, "body": body})
json.dump(entries, open(log_path, "w"))
rc = int(os.environ.get("FAKE_GH_RC", "0"))
if rc == 0:
    print(os.environ.get("FAKE_GH_URL", "https://github.com/acme/demo/pull/42"))
else:
    print("gh failed", file=sys.stderr)
sys.exit(rc)
'''

FAKE_SSH = r'''#!{python}
import json, os, shlex, subprocess, sys
args = sys.argv[1:]
opts = []
i = 0
while i < len(args) and args[i].startswith("-"):
    if args[i] == "-o" and i + 1 < len(args):
        opts.append(args[i + 1])
        i += 2
    else:
        opts.append(args[i])
        i += 1
if i + 1 >= len(args):
    print("bad ssh invocation", file=sys.stderr)
    sys.exit(2)
node = args[i]
remote_cmd = args[i + 1]
log_path = os.environ.get("FAKE_SSH_LOG")
if log_path:
    entries = json.load(open(log_path)) if os.path.isfile(log_path) else []
    entries.append({"node": node, "opts": opts, "cmd": remote_cmd})
    json.dump(entries, open(log_path, "w"))
routes = json.load(open(os.environ["FAKE_SSH_ROUTES"]))
if node not in routes:
    print(f"ssh: Could not resolve hostname {node}", file=sys.stderr)
    sys.exit(255)
marker = "; exec sb "
if marker not in remote_cmd:
    print(f"unexpected remote cmd: {remote_cmd}", file=sys.stderr)
    sys.exit(2)
sb_args = shlex.split(remote_cmd.split(marker, 1)[1])
target_env = {**os.environ, **routes[node]}
proc = subprocess.run([sys.executable, "-P", "-m", "sb", *sb_args], env=target_env)
sys.exit(proc.returncode)
'''


class DelegateEnv:
    def __init__(self):
        self.local = SbEnv()
        self.remote = SbEnv()
        self.remotes_root = self.local.tmp / "remotes"
        self.origin = self.remotes_root / "acme" / "demo.git"
        self.origin.parent.mkdir(parents=True)
        self._git("init", "-q", "--bare", str(self.origin))

        self._install_fakes(self.local)
        self._install_fakes(self.remote)

        self.routes_file = self.local.tmp / "ssh-routes.json"
        self.ssh_log = self.local.tmp / "ssh-log.json"
        self.routes_file.write_text(
            json.dumps(
                {
                    "yuuko": {
                        "HOME": str(self.remote.home),
                        "SB_CONFIG_FILE": str(self.remote.config_file),
                        "FAKE_MSB_STATE": str(self.remote.state),
                        "FAKE_AGENT_SPEC": str(self.remote.tmp / "agent-spec.json"),
                        "FAKE_GH_LOG": str(self.remote.tmp / "gh-log.json"),
                        "PATH": self.remote.env["PATH"],
                    }
                }
            )
        )
        self.local.env["FAKE_SSH_ROUTES"] = str(self.routes_file)
        self.local.env["FAKE_SSH_LOG"] = str(self.ssh_log)

        self.work_repo = self.local.home / "Code" / "demo"
        self._git("clone", "-q", str(self.origin), str(self.work_repo))
        self._git("-C", str(self.work_repo), "checkout", "-q", "-b", "main")
        (self.work_repo / "README.md").write_text("demo\n")
        self._git("-C", str(self.work_repo), "add", "README.md")
        self._git("-C", str(self.work_repo), "commit", "-q", "-m", "init")
        self._git("-C", str(self.work_repo), "push", "-q", "-u", "origin", "main")
        self._git("-C", str(self.work_repo), "remote", "set-url", "origin", "git@github.com:acme/demo.git")

    def _install_fakes(self, env: SbEnv) -> None:
        bindir = env.tmp / "bin"
        msb = bindir / "msb"
        msb.write_text(DELEGATE_FAKE_MSB.format(python=sys.executable))
        msb.chmod(0o755)

        gh = bindir / "gh"
        gh.write_text(FAKE_GH.replace("{python}", sys.executable))
        gh.chmod(0o755)

        ssh = bindir / "ssh"
        ssh.write_text(FAKE_SSH.replace("{python}", sys.executable))
        ssh.chmod(0o755)

        gitconfig = env.home / ".gitconfig"
        gitconfig.write_text(
            "[user]\n"
            "  name = Test Bot\n"
            "  email = bot@example.com\n"
            f'[url "file://{self.remotes_root}/"]\n'
            "  insteadOf = https://github.com/\n"
            "  insteadOf = git@github.com:\n"
        )
        env.env["FAKE_AGENT_SPEC"] = str(env.tmp / "agent-spec.json")
        env.env["FAKE_GH_LOG"] = str(env.tmp / "gh-log.json")

    def set_agent(self, target: SbEnv, **spec) -> None:
        (target.tmp / "agent-spec.json").write_text(json.dumps(spec))

    def gh_calls(self, target: SbEnv) -> list[dict]:
        p = target.tmp / "gh-log.json"
        return json.loads(p.read_text()) if p.is_file() else []

    def ssh_calls(self) -> list[dict]:
        return json.loads(self.ssh_log.read_text()) if self.ssh_log.is_file() else []

    def _git_local(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["git", "-c", "user.name=Test Bot", "-c", "user.email=bot@example.com", *args],
            check=True,
            capture_output=True,
            text=True,
            env=self.local.env,
        )

    @staticmethod
    def _git(*args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["git", "-c", "user.name=Test Bot", "-c", "user.email=bot@example.com", *args],
            check=True,
            capture_output=True,
            text=True,
        )

    def close(self) -> None:
        self.local.close()
        self.remote.close()


class DelegateValidationTest(unittest.TestCase):
    def setUp(self):
        self.d = DelegateEnv()
        self.addCleanup(self.d.close)

    def test_missing_or_conflicting_task_input_is_rejected(self):
        r1 = self.d.local.sb("delegate", "run", "--node", "local", cwd=self.d.work_repo)
        self.assertEqual(r1.returncode, 1)
        self.assertIn("必须提供任务描述", r1.stderr)

        task_file = self.d.local.tmp / "task.md"
        task_file.write_text("do something\n")
        r2 = self.d.local.sb("delegate", "run", "--node", "local", "-f", str(task_file), "inline", cwd=self.d.work_repo)
        self.assertEqual(r2.returncode, 1)
        self.assertIn("不能同时指定", r2.stderr)

        tasks_dir = self.d.local.home / "Code" / ".delegate" / "tasks"
        self.assertFalse(tasks_dir.exists())

    def test_repo_url_normalization_and_pr_github_restriction(self):
        r_bad = self.d.local.sb(
            "delegate",
            "run",
            "--node",
            "local",
            "--repo",
            "https://gitlab.example.com/team/app.git",
            "--base",
            "main",
            "fix bug",
            cwd=self.d.work_repo,
        )
        self.assertEqual(r_bad.returncode, 1)
        self.assertIn("pr 模式仅支持 GitHub 仓库", r_bad.stderr)

        self.d.set_agent(self.d.local, mode="noop", stdout="done", rc=0)
        for url in (
            "git@github.com:acme/demo.git",
            "ssh://git@github.com/acme/demo.git",
            "https://github.com/acme/demo",
        ):
            with self.subTest(url=url):
                r = self.d.local.sb(
                    "delegate",
                    "run",
                    "--node",
                    "local",
                    "--mode",
                    "report",
                    "--repo",
                    url,
                    "--base",
                    "main",
                    "--json",
                    "inspect repo",
                    cwd=self.d.work_repo,
                )
                self.assertEqual(r.returncode, 0, r.stderr)
                out = json.loads(r.stdout)
                self.assertEqual(out["repo"], "https://github.com/acme/demo.git")
                wait = self.d.local.sb("delegate", "wait", out["id"], "--node", "local", "--interval", "0.05", "--timeout", "30")
                self.assertEqual(wait.returncode, 0, wait.stderr)

    def test_base_branch_unpushed_check_targets_base_not_head(self):
        self.d._git_local("-C", str(self.d.work_repo), "checkout", "-q", "-b", "other")
        (self.d.work_repo / "other.txt").write_text("v1\n")
        self.d._git_local("-C", str(self.d.work_repo), "add", "other.txt")
        self.d._git_local("-C", str(self.d.work_repo), "commit", "-q", "-m", "other pushed")
        self.d._git_local("-C", str(self.d.work_repo), "push", "-q", "-u", "origin", "other")

        self.d._git_local("-C", str(self.d.work_repo), "checkout", "-q", "main")
        (self.d.work_repo / "main-local.txt").write_text("unpushed\n")
        self.d._git_local("-C", str(self.d.work_repo), "add", "main-local.txt")
        self.d._git_local("-C", str(self.d.work_repo), "commit", "-q", "-m", "unpushed on main")

        self.d.set_agent(self.d.local, mode="noop", stdout="ok", rc=0)
        r_ok = self.d.local.sb(
            "delegate",
            "run",
            "--node",
            "local",
            "--mode",
            "report",
            "--base",
            "other",
            "--wait",
            "--interval",
            "0.05",
            "check other",
            cwd=self.d.work_repo,
        )
        self.assertEqual(r_ok.returncode, 0, r_ok.stderr)

        self.d._git_local("-C", str(self.d.work_repo), "push", "-q", "origin", "main")
        self.d._git_local("-C", str(self.d.work_repo), "checkout", "-q", "other")
        (self.d.work_repo / "other2.txt").write_text("unpushed\n")
        self.d._git_local("-C", str(self.d.work_repo), "add", "other2.txt")
        self.d._git_local("-C", str(self.d.work_repo), "commit", "-q", "-m", "unpushed on other")
        self.d._git_local("-C", str(self.d.work_repo), "checkout", "-q", "main")

        r_ahead = self.d.local.sb(
            "delegate",
            "run",
            "--node",
            "local",
            "--base",
            "other",
            "should reject ahead",
            cwd=self.d.work_repo,
        )
        self.assertEqual(r_ahead.returncode, 1)
        self.assertIn("分支 other 有 1 个未推送提交", r_ahead.stderr)

        self.d._git("-C", str(self.d.work_repo), "branch", "no-upstream")
        r_no_up = self.d.local.sb(
            "delegate",
            "run",
            "--node",
            "local",
            "--base",
            "no-upstream",
            "should reject no upstream",
            cwd=self.d.work_repo,
        )
        self.assertEqual(r_no_up.returncode, 1)
        self.assertIn("分支 no-upstream 没有上游", r_no_up.stderr)

    def test_path_traversal_task_id_is_rejected(self):
        for sub in ("log", "wait"):
            with self.subTest(sub=sub):
                r = self.d.local.sb("delegate", sub, "../evil", "--node", "local")
                self.assertEqual(r.returncode, 1)
                self.assertIn("非法任务 ID", r.stderr)


class DelegateEndToEndTest(unittest.TestCase):
    def setUp(self):
        self.d = DelegateEnv()
        self.addCleanup(self.d.close)

    def test_pr_mode_local_and_remote_ssh_end_to_end(self):
        long_title = "修复用户登录页面在特定输入下的空指针异常并且补充完整的端到端回归测试覆盖所有边界条件确保不会再次出现类似问题"
        for node, target in (("local", self.d.local), ("yuuko", self.d.remote)):
            with self.subTest(node=node):
                branch = f"feat/test-{node}"
                self.d.set_agent(
                    target,
                    mode="commit",
                    file=f"fix-{node}.txt",
                    content=f"fixed on {node}\n",
                    commit_msg=f"fix on {node}",
                    stdout=f"已完成 {node} 修复并验证通过",
                    rc=0,
                )
                r = self.d.local.sb(
                    "delegate",
                    "run",
                    "--node",
                    node,
                    "--branch",
                    branch,
                    "--wait",
                    "--interval",
                    "0.05",
                    "--timeout",
                    "30",
                    "--json",
                    f"\n  {long_title}\n更多细节行",
                    cwd=self.d.work_repo,
                )
                self.assertEqual(r.returncode, 0, r.stderr)
                result = json.loads(r.stdout)
                meta = result["meta"]
                task_id = meta["id"]
                self.assertEqual(meta["status"], "pr_opened")
                self.assertEqual(meta["pr_url"], "https://github.com/acme/demo/pull/42")

                bare_repo = target.home / "Code" / ".delegate" / "repos" / "github.com" / "acme" / "demo.git"
                refspec = self.d._git("-C", str(bare_repo), "config", "--get", "remote.origin.fetch").stdout.strip()
                self.assertEqual(refspec, "+refs/heads/*:refs/remotes/origin/*")

                pushed = self.d._git("-C", str(self.d.origin), "rev-parse", "--verify", f"refs/heads/{branch}")
                self.assertEqual(pushed.returncode, 0)

                work_dir = target.home / "Code" / ".delegate" / "tasks" / task_id / "work"
                self.assertFalse(work_dir.exists())

                gh_calls = self.d.gh_calls(target)
                self.assertEqual(len(gh_calls), 1)
                gh_args = gh_calls[0]["args"]
                self.assertIn("-R", gh_args)
                self.assertEqual(gh_args[gh_args.index("-R") + 1], "acme/demo")
                self.assertEqual(gh_args[gh_args.index("--base") + 1], "main")
                self.assertEqual(gh_args[gh_args.index("--head") + 1], branch)
                self.assertEqual(gh_args[gh_args.index("--title") + 1], long_title[:70])
                self.assertIn(f"已完成 {node} 修复并验证通过", gh_calls[0]["body"])
                self.assertIn(task_id, gh_calls[0]["body"])

                ls_r = self.d.local.sb("delegate", "ls", "--node", node, "--json")
                self.assertEqual(ls_r.returncode, 0, ls_r.stderr)
                listed = json.loads(ls_r.stdout)
                self.assertEqual([t["id"] for t in listed], [task_id])

                ls_txt = self.d.local.sb("delegate", "ls", "--node", node)
                self.assertEqual(ls_txt.returncode, 0, ls_txt.stderr)
                self.assertIn("https://github.com/acme/demo/pull/42", ls_txt.stdout)

                log_r = self.d.local.sb("delegate", "log", task_id, "--node", node, "--json")
                self.assertEqual(log_r.returncode, 0, log_r.stderr)
                log_data = json.loads(log_r.stdout)
                self.assertEqual(log_data["meta"]["id"], task_id)
                self.assertIn(f"已完成 {node} 修复并验证通过", log_data["output"])
                self.assertIn("worker start", log_data["log"])

        ssh_calls = self.d.ssh_calls()
        self.assertTrue(any(c["node"] == "yuuko" and "BatchMode=yes" in c["opts"] for c in ssh_calls))
        self.assertTrue(any("ServerAliveInterval=30" in c["opts"] for c in ssh_calls))

    def test_pr_mode_no_commits_marks_failed_and_keeps_worktree(self):
        self.d.set_agent(self.d.local, mode="noop", stdout="nothing changed", rc=0)
        r = self.d.local.sb(
            "delegate",
            "run",
            "--node",
            "local",
            "--wait",
            "--interval",
            "0.05",
            "--json",
            "attempt change",
            cwd=self.d.work_repo,
        )
        self.assertEqual(r.returncode, 1)
        meta = json.loads(r.stdout)["meta"]
        self.assertEqual(meta["status"], "failed")
        self.assertEqual(meta["reason"], "no_commits")
        self.assertEqual(self.d.gh_calls(self.d.local), [])
        work_dir = self.d.local.home / "Code" / ".delegate" / "tasks" / meta["id"] / "work"
        self.assertTrue(work_dir.is_dir())

    def test_report_mode_success_and_failure(self):
        self.d.set_agent(self.d.local, mode="noop", stdout="## 架构分析\n结论清晰", rc=0)
        r_ok = self.d.local.sb(
            "delegate",
            "run",
            "--node",
            "local",
            "--mode",
            "report",
            "--repo",
            f"file://{self.d.origin}",
            "--base",
            "main",
            "--wait",
            "--interval",
            "0.05",
            "--json",
            "分析代码结构",
            cwd=self.d.work_repo,
        )
        self.assertEqual(r_ok.returncode, 0, r_ok.stderr)
        data_ok = json.loads(r_ok.stdout)
        self.assertEqual(data_ok["meta"]["status"], "completed")
        self.assertIn("结论清晰", data_ok["output"])
        self.assertEqual(self.d.gh_calls(self.d.local), [])
        work_ok = self.d.local.home / "Code" / ".delegate" / "tasks" / data_ok["meta"]["id"] / "work"
        self.assertFalse(work_ok.exists())

        self.d.set_agent(self.d.local, mode="noop", stdout="partial", stderr="boom", rc=3)
        r_fail = self.d.local.sb(
            "delegate",
            "run",
            "--node",
            "local",
            "--mode",
            "report",
            "--wait",
            "--interval",
            "0.05",
            "--json",
            "分析失败路径",
            cwd=self.d.work_repo,
        )
        self.assertEqual(r_fail.returncode, 1)
        data_fail = json.loads(r_fail.stdout)
        self.assertEqual(data_fail["meta"]["status"], "failed")
        self.assertEqual(data_fail["meta"]["reason"], "agent_failed")
        self.assertEqual(data_fail["meta"]["agent_rc"], 3)
        work_fail = self.d.local.home / "Code" / ".delegate" / "tasks" / data_fail["meta"]["id"] / "work"
        self.assertFalse(work_fail.exists())


class NodesAndGcTest(unittest.TestCase):
    def setUp(self):
        self.d = DelegateEnv()
        self.addCleanup(self.d.close)

    def test_nodes_aggregates_local_remote_and_unreachable_nodes(self):
        self.d.local.write_config(
            delegate={
                "default_node": "yuuko",
                "nodes": ["yuuko", "offline-node"],
                "root_dir": str(self.d.local.home / "Code" / ".delegate"),
            }
        )
        self.d.local.sb("up")
        self.d.remote.sb("up")
        self.d.set_agent(self.d.remote, mode="noop", stdout="ok", rc=0)
        r_task = self.d.local.sb(
            "delegate",
            "run",
            "--node",
            "yuuko",
            "--mode",
            "report",
            "--wait",
            "--interval",
            "0.05",
            "count me",
            cwd=self.d.work_repo,
        )
        self.assertEqual(r_task.returncode, 0, r_task.stderr)

        r_json = self.d.local.sb("nodes", "--json")
        self.assertEqual(r_json.returncode, 0, r_json.stderr)
        nodes = {n["node"]: n for n in json.loads(r_json.stdout)}
        self.assertEqual(set(nodes.keys()), {"local", "yuuko", "offline-node"})

        self.assertTrue(nodes["local"]["reachable"])
        self.assertEqual(nodes["local"]["vm"]["status"], "Running")
        self.assertEqual(nodes["local"]["delegate"]["tasks_total"], 0)

        self.assertTrue(nodes["yuuko"]["reachable"])
        self.assertEqual(nodes["yuuko"]["vm"]["status"], "Running")
        self.assertEqual(nodes["yuuko"]["delegate"]["tasks_total"], 1)
        self.assertGreater(nodes["yuuko"]["disk"]["repos_bytes"], 0)

        self.assertFalse(nodes["offline-node"]["reachable"])
        self.assertIn("Could not resolve", nodes["offline-node"]["error"])

        r_table = self.d.local.sb("nodes")
        self.assertEqual(r_table.returncode, 0, r_table.stderr)
        self.assertIn("NODE", r_table.stdout)
        self.assertIn("yuuko", r_table.stdout)
        self.assertIn("offline-node", r_table.stdout)

    def test_gc_dry_run_expired_worktree_active_guard_and_all_repos(self):
        self.d.set_agent(self.d.local, mode="noop", stdout="no commit", rc=0)
        r_old = self.d.local.sb(
            "delegate",
            "run",
            "--node",
            "local",
            "--wait",
            "--interval",
            "0.05",
            "--json",
            "old failed task with worktree",
            cwd=self.d.work_repo,
        )
        self.assertEqual(r_old.returncode, 1)
        old_id = json.loads(r_old.stdout)["meta"]["id"]

        r_recent = self.d.local.sb(
            "delegate",
            "run",
            "--node",
            "local",
            "--mode",
            "report",
            "--wait",
            "--interval",
            "0.05",
            "--json",
            "recent task",
            cwd=self.d.work_repo,
        )
        self.assertEqual(r_recent.returncode, 0, r_recent.stderr)
        recent_id = json.loads(r_recent.stdout)["meta"]["id"]

        tasks_root = self.d.local.home / "Code" / ".delegate" / "tasks"
        old_meta_path = tasks_root / old_id / "meta.json"
        old_meta = json.loads(old_meta_path.read_text())
        old_meta["finished_at"] = "2020-01-01T00:00:00Z"
        old_meta_path.write_text(json.dumps(old_meta))

        running_id = "20200101-000001-abcd"
        running_dir = tasks_root / running_id
        running_dir.mkdir(parents=True)
        (running_dir / "meta.json").write_text(
            json.dumps(
                {
                    "id": running_id,
                    "node": "local",
                    "mode": "pr",
                    "repo": "https://github.com/acme/demo.git",
                    "owner_repo": "acme/demo",
                    "base": "main",
                    "branch": f"delegate/{running_id}",
                    "agent": "pi",
                    "status": "running",
                    "created_at": "2020-01-01T00:00:01Z",
                }
            )
        )

        dry = self.d.local.sb("gc", "--days", "7", "--dry-run", "--json")
        self.assertEqual(dry.returncode, 0, dry.stderr)
        dry_data = json.loads(dry.stdout)
        self.assertTrue(dry_data["dry_run"])
        self.assertEqual(dry_data["removed_tasks"], [old_id])
        self.assertGreater(dry_data["reclaimed_bytes"], 0)
        self.assertTrue((tasks_root / old_id).is_dir())

        real = self.d.local.sb("gc", "--days", "7", "--json")
        self.assertEqual(real.returncode, 0, real.stderr)
        real_data = json.loads(real.stdout)
        self.assertEqual(real_data["removed_tasks"], [old_id])
        self.assertFalse((tasks_root / old_id).exists())
        self.assertTrue((tasks_root / recent_id).is_dir())
        self.assertTrue(running_dir.is_dir())

        bare_repo = self.d.local.home / "Code" / ".delegate" / "repos" / "github.com" / "acme" / "demo.git"
        self.assertTrue(bare_repo.is_dir())
        keep_repo = self.d.local.sb("gc", "--days", "0", "--all-repos", "--json")
        self.assertEqual(keep_repo.returncode, 0, keep_repo.stderr)
        keep_data = json.loads(keep_repo.stdout)
        self.assertEqual(keep_data["removed_tasks"], [recent_id])
        self.assertEqual(keep_data["removed_repos"], [])
        self.assertTrue(bare_repo.is_dir())

        running_meta = json.loads((running_dir / "meta.json").read_text())
        running_meta["status"] = "completed"
        running_meta["finished_at"] = "2020-01-01T00:00:02Z"
        (running_dir / "meta.json").write_text(json.dumps(running_meta))

        clean_all = self.d.local.sb("gc", "--days", "0", "--all-repos", "--json")
        self.assertEqual(clean_all.returncode, 0, clean_all.stderr)
        all_data = json.loads(clean_all.stdout)
        self.assertEqual(all_data["removed_tasks"], [running_id])
        self.assertEqual(all_data["removed_repos"], ["github.com/acme/demo.git"])
        self.assertFalse(bare_repo.exists())
        self.assertFalse(Path(f"{bare_repo}.lock").exists())


if __name__ == "__main__":
    unittest.main()
