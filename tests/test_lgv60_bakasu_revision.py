import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
UPSTREAM = "https://github.com/Baka-SU/BakaSU.git"


def git(cwd, *args):
    return subprocess.check_output(["git", *args], cwd=cwd, encoding="utf-8").strip()


class LgV60BakaSuRevisionTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.source = self.root / "bakasu"
        self.source.mkdir()
        git(self.source, "init", "--quiet", "-b", "main")
        git(self.source, "config", "user.name", "LG V60 test")
        git(self.source, "config", "user.email", "lgv60@example.invalid")
        git(self.source, "config", "uploadpack.allowFilter", "true")
        (self.source / "kernel").mkdir()
        self.pinned = self.commit("baseline")
        git(self.source, "tag", "v1.0")
        self.latest = self.commit("new main revision")
        git(self.source, "branch", "stable")
        script = (ROOT / "build.sh").read_text(encoding="utf-8")
        self.section = script[script.index('if [ $KSU_ENABLE -eq 1 ]; then\n    echo "KSU is enabled"'):]
        self.section = self.section[:self.section.index('\n# ===')]

    def commit(self, text):
        (self.source / "kernel/Kbuild").write_text(text, encoding="utf-8")
        git(self.source, "add", "kernel/Kbuild")
        git(self.source, "commit", "--quiet", "-m", text)
        return git(self.source, "rev-parse", "HEAD")

    def configure(self, meta):
        with tempfile.TemporaryDirectory(dir=self.root) as tmp:
            tree = Path(tmp)
            git(tree, "init", "--quiet")
            # An existing old gitlink must never override the workflow inputs.
            (tree / ".gitmodules").write_text(
                f'[submodule "KernelSU"]\n\tpath = KernelSU\n\turl = {UPSTREAM}\n', encoding="utf-8"
            )
            git(tree, "update-index", "--add", "--cacheinfo", f"160000,{self.pinned},KernelSU")
            git(tree, "add", ".gitmodules")
            git(tree, "-c", "user.name=LG V60 test", "-c", "user.email=lgv60@example.invalid",
                "commit", "--quiet", "-m", "old KernelSU gitlink")
            env = {
                **os.environ,
                "KSU_ENABLE": "1",
                "KSU_META": meta,
                "LG60_EVOX": "true",
                "SUSFS_ENABLE": "false",
                "LG60_PATCH_DIR": "lgv60_patches",
                "GITHUB_ENV": "github.env",
                "GIT_CONFIG_COUNT": "1",
                "GIT_CONFIG_KEY_0": f"url.{self.source.as_uri()}.insteadOf",
                "GIT_CONFIG_VALUE_0": UPSTREAM,
            }
            result = subprocess.run(
                ["bash", "-e", "-o", "pipefail", "-s"],
                input=('curl() { echo "unexpected legacy setup" >&2; return 97; }\n' + self.section).encode(),
                cwd=tree, env=env,
                capture_output=True,
            )
            output = (result.stdout + result.stderr).decode("utf-8", errors="replace")
            if result.returncode:
                return result.returncode, output, None, None
            return 0, output, git(tree / "KernelSU", "rev-parse", "HEAD"), (tree / "github.env").read_text().strip()

    def assert_revision(self, meta, sha, version):
        status, output, actual, version_env = self.configure(meta)
        self.assertEqual(status, 0, output)
        self.assertEqual(actual, sha, output)
        self.assertEqual(version_env, f"KSUVER={version}")

    def test_default_tracks_main_on_each_build(self):
        self.assert_revision("main/main//", self.latest, 30702)
        next_main = self.commit("a newer main revision")
        self.assert_revision("", next_main, 30703)

    def test_explicit_branch_tag_and_sha_take_effect(self):
        self.assert_revision("main/stable//", self.latest, 30702)
        self.assert_revision("main/v1.0//", self.pinned, 30701)
        self.assert_revision(f"main/main/test/{self.pinned}", self.pinned, "30701-test")

    def test_invalid_ref_does_not_fallback_to_fixed_revision(self):
        status, output, _, _ = self.configure("main/missing//")
        self.assertNotEqual(status, 0, output)
        self.assertIn("missing", output)
