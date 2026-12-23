"""chezmoi-sync against a throwaway source, home and remote."""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

HELPER = Path(__file__).resolve().parent.parent / "bin" / "chezmoi-sync"


class SyncTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.src, self.home, self.remote = root / "src", root / "home", root / "remote.git"
        for folder in (self.src, self.home):
            folder.mkdir()
        # In a folder of its own: chezmoi will not manage files beside its config.
        (root / "cfg").mkdir()
        (root / "cfg" / "chezmoi.toml").write_text("")
        self.args = (f"-S {self.src} -D {self.home} --persistent-state {root / 'state.boltdb'} "
                     f"-c {root / 'cfg' / 'chezmoi.toml'}")
        self.env = dict(os.environ, CHEZMOI_SYNC_ARGS=self.args, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t",
                        GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        for name in ("local.txt", "incoming.txt", "both.txt"):
            (self.home / name).write_text("one\n")
        self.chezmoi("add", *(str(self.home / n) for n in ("local.txt", "incoming.txt", "both.txt")))
        self.git(None, "init", "-q", "--bare", "-b", "main", str(self.remote))
        self.git(self.src, "init", "-q", "-b", "main")
        self.git(self.src, "add", "-A")
        self.git(self.src, "commit", "-qm", "init")
        self.git(self.src, "remote", "add", "origin", str(self.remote))
        self.git(self.src, "push", "-q", "-u", "origin", "main")

    def tearDown(self):
        self.tmp.cleanup()

    def chezmoi(self, *args):
        subprocess.run(["chezmoi", *self.args.split(), *args], check=True, env=self.env)

    def git(self, cwd, *args):
        subprocess.run(["git", *args], cwd=cwd, check=True, env=self.env, capture_output=True)

    def helper(self, *args):
        done = subprocess.run([str(HELPER), *args], env=self.env, capture_output=True, text=True)
        return json.loads(done.stdout.strip().splitlines()[-1])

    def kinds(self):
        return {Path(f["path"]).name: f["kind"] for f in self.helper("status")["files"]}

    def test_clean(self):
        status = self.helper("status", "--fetch")
        self.assertTrue(status["ok"] and status["fetched"])
        self.assertEqual((status["ahead"], status["behind"], status["files"], status["dirty"]), (0, 0, [], []))

    def test_tells_which_side_moved(self):
        (self.home / "local.txt").write_text("one\nhere\n")
        (self.src / "incoming.txt").write_text("one\nrepo\n")
        (self.home / "both.txt").write_text("one\nhere\n")
        (self.src / "both.txt").write_text("one\nrepo\n")
        self.assertEqual(self.kinds(), {"local.txt": "local", "incoming.txt": "incoming", "both.txt": "both"})

    def test_readd_does_not_commit_and_apply_touches_one_file(self):
        (self.home / "local.txt").write_text("one\nhere\n")
        (self.src / "incoming.txt").write_text("one\nrepo\n")
        self.assertTrue(self.helper("re-add", str(self.home / "local.txt"))["ok"])
        status = self.helper("status")
        self.assertEqual(status["ahead"], 0)
        self.assertEqual([d["path"] for d in status["dirty"]], ["incoming.txt", "local.txt"])
        self.assertTrue(self.helper("apply", str(self.home / "incoming.txt"))["ok"])
        self.assertEqual((self.home / "incoming.txt").read_text(), "one\nrepo\n")
        self.assertEqual((self.home / "local.txt").read_text(), "one\nhere\n")

    def test_commit_does_not_push_and_pull_does_not_apply(self):
        (self.home / "local.txt").write_text("one\nhere\n")
        self.helper("re-add", str(self.home / "local.txt"))
        self.assertTrue(self.helper("commit", "edit local")["ok"])
        self.assertEqual(self.helper("status")["ahead"], 1)
        self.assertTrue(self.helper("push")["ok"])
        self.assertEqual(self.helper("status")["ahead"], 0)

        # Another machine pushes a change to incoming.txt.
        other = Path(self.tmp.name) / "other"
        self.git(None, "clone", "-q", str(self.remote), str(other))
        (other / "incoming.txt").write_text("one\nelsewhere\n")
        self.git(other, "commit", "-qam", "from elsewhere")
        self.git(other, "push", "-q")

        status = self.helper("status", "--fetch")
        self.assertEqual(status["behind"], 1)
        self.assertEqual(status["incoming"][0]["subject"], "from elsewhere")
        self.assertTrue(self.helper("pull")["ok"])
        self.assertEqual((self.home / "incoming.txt").read_text(), "one\n")
        self.assertEqual(self.kinds(), {"incoming.txt": "incoming"})

    def test_pull_refuses_with_uncommitted_changes(self):
        (self.src / "incoming.txt").write_text("one\nrepo\n")
        self.assertFalse(self.helper("pull")["ok"])

    def test_rebase_conflict_is_reported_and_can_be_aborted(self):
        other = Path(self.tmp.name) / "other"
        self.git(None, "clone", "-q", str(self.remote), str(other))
        (other / "both.txt").write_text("one\nelsewhere\n")
        self.git(other, "commit", "-qam", "from elsewhere")
        self.git(other, "push", "-q")
        (self.src / "both.txt").write_text("one\nhere\n")
        self.helper("commit", "from here")
        self.helper("status", "--fetch")
        result = self.helper("pull")
        self.assertFalse(result["ok"])
        self.assertTrue(result.get("rebase"))
        status = self.helper("status")
        self.assertTrue(status["rebase"])
        self.assertEqual(status["conflicts"], ["both.txt"])
        self.assertTrue(self.helper("rebase-abort")["ok"])
        self.assertFalse(self.helper("status")["rebase"])

    def test_only_managed_files(self):
        self.assertFalse(self.helper("diff", "/etc/passwd")["ok"])
        self.assertFalse(self.helper("apply", "relative.txt")["ok"])
        stray = self.home / "stray.txt"
        stray.write_text("x\n")
        self.assertFalse(self.helper("re-add", str(stray))["ok"])

    def test_diff_is_bounded_plain_lines(self):
        (self.src / "incoming.txt").write_text("one\n" + "x\n" * 1000)
        diff = self.helper("diff", str(self.home / "incoming.txt"))
        self.assertTrue(diff["ok"] and diff["truncated"])
        self.assertLessEqual(len(diff["lines"]), 400)


if __name__ == "__main__":
    unittest.main()
