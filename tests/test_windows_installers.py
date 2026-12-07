from __future__ import annotations

import base64
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[1]


def ps_quote(value: str | Path) -> str:
    return "'" + str(value).replace("'", "''") + "'"


@unittest.skipUnless(os.name == "nt", "Windows installers require Windows")
class WindowsInstallerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="apm overlay ")
        self.root = Path(self.temp.name)
        self.local_app_data = self.root / "Local caf\u00e9"
        self.repo = self.local_app_data / "Programs" / "apm-overlay" / "repo"
        (self.repo / "tools").mkdir(parents=True)
        for name in ("apm-overlay", "local-install.ps1"):
            shutil.copy2(REPO_ROOT / "tools" / name, self.repo / "tools" / name)
        overlay = self.repo / "overlays" / "space overlay"
        overlay.mkdir(parents=True)
        (overlay / "apm.yml").write_text(
            "name: space overlay\ndescription: arguments with spaces\n", encoding="utf-8"
        )
        self.bin = self.root / "launcher bin"
        self.shells = [
            executable
            for name in ("powershell", "pwsh")
            if (executable := shutil.which(name))
        ]
        self.assertTrue(self.shells, "A PowerShell executable is required")

    def tearDown(self):
        self.temp.cleanup()

    def run_ps(self, shell: str, code: str, env: dict | None = None, policy: str = "Bypass"):
        environment = os.environ.copy()
        environment.pop("APM_OVERLAYS_DIRS", None)
        environment.pop("APM_OVERLAYS_DIR", None)
        environment.pop("APM_OVERLAY_VERSION", None)
        environment["PYTHONIOENCODING"] = "utf-8"
        environment["LOCALAPPDATA"] = str(self.local_app_data)
        if env:
            environment.update(env)
        script = (
            "$ErrorActionPreference = 'Stop'; "
            "[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); " + code
            + "; exit 0"
        )
        encoded = base64.b64encode(script.encode("utf-16-le")).decode("ascii")
        return subprocess.run(
            [shell, "-NoProfile", "-ExecutionPolicy", policy, "-EncodedCommand", encoded],
            env=environment,
            capture_output=True,
            encoding="utf-8-sig",
            check=False,
        )

    def local_command(self, **options):
        command = f"& {ps_quote(self.repo / 'tools' / 'local-install.ps1')}"
        command += f" -BinDir {ps_quote(self.bin)} -Python {ps_quote(sys.executable)}"
        for key, value in options.items():
            command += f" -{key}"
            if value is not True:
                command += f" {ps_quote(value)}"
        return command

    def test_environment_configuration_without_user_writes(self):
        for shell in self.shells:
            with self.subTest(shell=shell):
                result = self.run_ps(
                    shell,
                    f"& {ps_quote(REPO_ROOT / 'tests' / 'windows_environment_tests.ps1')}",
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("Environment tests passed", result.stdout)

    def test_local_install_repeat_and_launcher_arguments_and_exit_code(self):
        for shell in self.shells:
            with self.subTest(shell=shell):
                command = self.local_command(NoPersist=True)
                result = self.run_ps(
                    shell,
                    command + "; " + command
                    + "; apm-overlay --version; if ($LASTEXITCODE -ne 0) { throw 'Launcher failed' }; "
                    + "apm-overlay list; if ($LASTEXITCODE -ne 0) { throw 'List failed' }; "
                    + "apm-overlay show 'space overlay'; if ($LASTEXITCODE -ne 0) { throw 'Arguments lost' }; "
                    + "apm-overlay show missing; if ($LASTEXITCODE -ne 1) { throw 'Exit code lost' }",
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("apm-overlay, version", result.stdout)
                self.assertIn("arguments with spaces", result.stdout)
                launcher = (self.bin / "apm-overlay.cmd").read_bytes().decode("ascii")
                self.assertIn(
                    '"%LOCALAPPDATA%\\Programs\\apm-overlay\\repo\\.venv\\Scripts\\python.exe"',
                    launcher,
                )

    def test_short_name_local_app_data_is_tokenized(self):
        import ctypes

        buffer = ctypes.create_unicode_buffer(32768)
        ctypes.windll.kernel32.GetShortPathNameW(str(self.local_app_data), buffer, len(buffer))
        if "~" not in buffer.value:
            self.skipTest("8.3 short names are unavailable on this volume")
        self.local_app_data = Path(buffer.value)
        result = self.run_ps(
            self.shells[0],
            self.local_command(NoPersist=True)
            + "; apm-overlay --version; if ($LASTEXITCODE -ne 0) { throw 'Launcher failed' }",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("apm-overlay, version", result.stdout)
        launcher = (self.bin / "apm-overlay.cmd").read_bytes().decode("ascii")
        self.assertIn('"%LOCALAPPDATA%\\Programs\\apm-overlay\\repo\\tools\\apm-overlay"', launcher)

    def test_non_ascii_path_outside_local_app_data_fails_before_writing(self):
        self.local_app_data = self.root / "other local"
        result = self.run_ps(self.shells[0], self.local_command(NoPersist=True))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("non-ASCII path", result.stderr)
        self.assertFalse(self.bin.exists())
        self.assertFalse((self.repo / ".venv").exists())

    def test_local_dry_run_leaves_files_and_process_environment_unchanged(self):
        for shell in self.shells:
            with self.subTest(shell=shell):
                result = self.run_ps(
                    shell,
                    "$before = $env:PATH; "
                    + self.local_command(DryRun=True)
                    + "; if ($env:PATH -ne $before -or $env:APM_OVERLAYS_DIR) { throw 'Dry run changed environment' }",
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse(self.bin.exists())
                self.assertFalse((self.repo / ".venv").exists())

    def test_missing_python_fails_before_writing_launcher(self):
        for shell in self.shells:
            with self.subTest(shell=shell):
                command = self.local_command(NoPersist=True).replace(
                    ps_quote(sys.executable), ps_quote(self.root / "missing-python.exe")
                )
                result = self.run_ps(shell, command)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("working Python 3.9+", result.stderr)
                self.assertFalse(self.bin.exists())
                self.assertFalse((self.repo / ".venv").exists())

    def test_dependency_failure_does_not_publish_launcher(self):
        result = self.run_ps(
            self.shells[0], self.local_command(NoPersist=True), env={"PIP_NO_INDEX": "1"}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Python command failed", result.stderr)
        self.assertFalse(self.bin.exists())

    def create_fake_git(self):
        fake_bin = self.root / "fake git bin"
        fake_bin.mkdir()
        fake_script = fake_bin / "git.py"
        fake_script.write_text(
            """import json
import os
import sys
from pathlib import Path

args = sys.argv[1:]
with open(os.environ["TEST_GIT_LOG"], "a", encoding="utf-8") as stream:
    stream.write(json.dumps(args) + "\\n")
if "clone" in args:
    target = Path(args[-1])
    (target / ".git").mkdir(parents=True)
    (target / "tools").mkdir()
    (target / "tools" / "local-install.ps1").write_text(
        "[CmdletBinding()] param($RepoDir, $BinDir, $OverlaysDir, $OverlaysDirs, $Python, [switch]$NoPersist)\\n"
        "if ($env:TEST_INSTALL_FAIL) { throw 'local installer failed' }\\n"
        "$PSBoundParameters | ConvertTo-Json | Set-Content -Encoding UTF8 -LiteralPath $env:TEST_INSTALL_LOG\\n"
    )
elif "get-url" in args:
    print("https://github.com/imenkov/apm-overlay.git")
elif "show-ref" in args:
    sys.exit(1 if os.environ.get("TEST_TAG") else 0)
elif "checkout" in args and os.environ.get("TEST_CHECKOUT_FAIL"):
    sys.exit(23)
""",
            encoding="utf-8",
        )
        (fake_bin / "git.cmd").write_text(
            f'@echo off\n"{sys.executable}" "{fake_script}" %*\nexit /b %errorlevel%\n'
        )
        return {
            "PATH": str(fake_bin) + os.pathsep + os.environ.get("PATH", ""),
            "TEST_GIT_LOG": str(self.root / "git.jsonl"),
            "TEST_INSTALL_LOG": str(self.root / "install.json"),
        }

    def test_bootstrap_ref_update_and_parameter_forwarding(self):
        env = self.create_fake_git()
        for index, shell in enumerate(self.shells):
            with self.subTest(shell=shell):
                home = self.root / f"checkout {index}"
                command = (
                    f"& {ps_quote(REPO_ROOT / 'install.ps1')} -InstallHome {ps_quote(home)}"
                    f" -BinDir {ps_quote(self.bin)} -Version main -NoPersist"
                    " -OverlaysDirs 'C:\\team overlays;C:\\personal overlays'"
                )
                for _ in range(2):
                    result = self.run_ps(shell, command, env=env)
                    self.assertEqual(result.returncode, 0, result.stderr)
                calls = [
                    json.loads(line)
                    for line in Path(env["TEST_GIT_LOG"]).read_text().splitlines()
                ]
                self.assertIn(
                    ["-C", str(home), "checkout", "--detach", "refs/remotes/origin/main", "--"],
                    calls,
                )
                self.assertIn(["-C", str(home), "fetch", "--tags", "--prune", "origin"], calls)
                options = json.loads(Path(env["TEST_INSTALL_LOG"]).read_text(encoding="utf-8-sig"))
                self.assertTrue(options["NoPersist"])
                self.assertEqual(options["BinDir"], str(self.bin))
                self.assertEqual(options["OverlaysDirs"], "C:\\team overlays;C:\\personal overlays")

    def test_bootstrap_tag_and_explicit_singular_override(self):
        env = {
            **self.create_fake_git(),
            "TEST_TAG": "1",
            "APM_OVERLAYS_DIRS": "C:\\inherited plural",
        }
        for index, shell in enumerate(self.shells):
            with self.subTest(shell=shell):
                home = self.root / f"tag checkout {index}"
                result = self.run_ps(
                    shell,
                    f"& {ps_quote(REPO_ROOT / 'install.ps1')} -InstallHome {ps_quote(home)}"
                    " -Version '@v1.0' -NoPersist -OverlaysDir 'C:\\explicit library'",
                    env=env,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                calls = [
                    json.loads(line)
                    for line in Path(env["TEST_GIT_LOG"]).read_text().splitlines()
                ]
                self.assertIn(["-C", str(home), "checkout", "--detach", "v1.0", "--"], calls)
                options = json.loads(Path(env["TEST_INSTALL_LOG"]).read_text(encoding="utf-8-sig"))
                self.assertEqual(options["OverlaysDir"], "C:\\explicit library")
                self.assertNotIn("OverlaysDirs", options)

    def test_in_memory_bootstrap_under_restricted_policy_uses_defaults(self):
        env = {
            **self.create_fake_git(),
            "TEST_TAG": "1",
            "APM_OVERLAY_VERSION": "v2.0",
            "VERSION": "ignored",
        }
        programs = self.local_app_data / "Programs" / "apm-overlay"
        for shell in self.shells:
            with self.subTest(shell=shell):
                shutil.rmtree(programs, ignore_errors=True)
                result = self.run_ps(
                    shell,
                    "$installer = [IO.File]::ReadAllText("
                    f"{ps_quote(REPO_ROOT / 'install.ps1')}, [Text.Encoding]::UTF8); "
                    "& ([scriptblock]::Create($installer)) -NoPersist",
                    env=env,
                    policy="Restricted",
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                calls = [
                    json.loads(line)
                    for line in Path(env["TEST_GIT_LOG"]).read_text().splitlines()
                ]
                self.assertIn(
                    ["-C", str(programs / "repo"), "checkout", "--detach", "v2.0", "--"], calls
                )
                options = json.loads(Path(env["TEST_INSTALL_LOG"]).read_text(encoding="utf-8-sig"))
                self.assertEqual(options["BinDir"], str(programs / "bin"))

    def test_bootstrap_dry_run_does_not_clone(self):
        env = self.create_fake_git()
        home = self.root / "dry checkout"
        for shell in self.shells:
            with self.subTest(shell=shell):
                result = self.run_ps(
                    shell,
                    f"& {ps_quote(REPO_ROOT / 'install.ps1')} -InstallHome {ps_quote(home)} -DryRun",
                    env=env,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse(home.exists())
                self.assertFalse(Path(env["TEST_GIT_LOG"]).exists())

    def test_bootstrap_propagates_git_and_local_installer_failures(self):
        env = self.create_fake_git()
        for index, shell in enumerate(self.shells):
            for failure in ("TEST_CHECKOUT_FAIL", "TEST_INSTALL_FAIL"):
                with self.subTest(shell=shell, failure=failure):
                    home = self.root / f"{index} {failure}"
                    result = self.run_ps(
                        shell,
                        f"& {ps_quote(REPO_ROOT / 'install.ps1')} -InstallHome {ps_quote(home)} -NoPersist",
                        env={**env, failure: "1"},
                    )
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(
                        "Git command failed" if failure == "TEST_CHECKOUT_FAIL" else "local installer failed",
                        result.stderr,
                    )


if __name__ == "__main__":
    unittest.main()
