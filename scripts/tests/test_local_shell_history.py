"""Run on macOS with python3 scripts/tests/test_local_shell_history.py.

Use the real helper's injection and login exec line inside disposable PTYs.
Skip /usr/bin/login itself so no test can touch the user's home or dotfiles.
"""
from contextlib import suppress
import json
import os
from pathlib import Path
import pty
import select
import signal
import subprocess
import tempfile
import time
import unittest
import uuid

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "rootshell-helper/Sources"
INTEGRATION = ROOT / "Resources/shell-integration"
SHELLS = [Path("/bin/zsh"), Path("/bin/bash")]
for name in ("bash", "fish"):
    for prefix in ("/opt/homebrew/bin", "/usr/local/bin"):
        if (Path(prefix) / name).exists():
            SHELLS.append(Path(prefix) / name)
            break

INJECTOR = r"""
#import "ProcessSpawner.m"
int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *dir = @(argv[2]);
        NSMutableDictionary *env = [@{@"HOME": @(argv[3]), @"ROOTSHELL_HISTORY_DIR": @(argv[4]),
                                     @"GHOSTTY_SHELL_INTEGRATION_DIR": dir} mutableCopy];
        NSString *shell = [ProcessSpawner injectShellIntegrationForShell:@(argv[1])
                                                          integrationDir:dir environment:env];
        NSArray *args = [ProcessSpawner buildLoginCommandWithUsername:@"test" shell:shell];
        NSData *json = [NSJSONSerialization dataWithJSONObject:@[env, args.lastObject] options:0 error:nil];
        fwrite(json.bytes, 1, json.length, stdout);
    }
}
"""


def prompt(fd):
    data = bytearray()
    deadline = time.monotonic() + 6
    while time.monotonic() < deadline:
        if not select.select([fd], [], [], 0.1)[0]:
            if b"READY>" in data and b"\x1b]133;B" in data:
                return bytes(data)
            continue
        chunk = os.read(fd, 65536)
        if not chunk:
            break
        # fish asks for terminal attributes and cursor position before input.
        if b"\x1b[6n" in chunk:
            os.write(fd, b"\x1b[1;1R")
        if b"\x1b[0c" in chunk:
            os.write(fd, b"\x1b[?1;2c")
        data.extend(chunk)
    raise AssertionError(f"Missing prompt: {data!r}")


class ShellHistoryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        build = tempfile.TemporaryDirectory()
        cls.addClassCleanup(build.cleanup)
        cls.injector = Path(build.name) / "inject"
        subprocess.run(["clang", "-fobjc-arc", "-Wno-nullability-completeness", "-framework", "Foundation", "-I", SOURCES,
                        "-x", "objective-c", "-", SOURCES / "PTYManagerImpl.m", "-o", cls.injector],
                       input=INJECTOR, text=True, check=True)

    def prepare(self, disabled=False):
        temp = tempfile.TemporaryDirectory(prefix="history test ")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        (self.home / ".zshrc").write_text(
            'PS1="READY> "\nsetopt histignorespace extendedhistory\n' +
            ('SAVEHIST=0\n' if disabled else ''))
        (self.home / ".bash_profile").write_text(
            'PS1="READY> "\nHISTCONTROL=ignorespace\n' +
            ('HISTFILE=/dev/null\n' if disabled else ''))
        fish = self.home / ".config/fish"
        fish.mkdir(parents=True)
        (self.home / ".cache/fish/generated_completions").mkdir(parents=True)
        (fish / "config.fish").write_text(
            'set -g fish_greeting ""\nfunction fish_prompt; echo -n "READY> "; end\n' +
            ('set -g fish_history ""\n' if disabled else ''))

    def session(self, shell, pane, *commands, **environment):
        directory = self.home / pane
        directory.mkdir(mode=0o700, exist_ok=True)
        env, command = json.loads(subprocess.check_output(
            [self.injector, shell, INTEGRATION, self.home, directory]))
        env.update(PATH="/usr/bin:/bin", TERM="xterm-256color", LANG="en_US.UTF-8",
                   TERM_PROGRAM="ghostty", GHOSTTY_SHELL_FEATURES="title")
        env.update(environment)
        pid, fd = pty.fork()
        if not pid:
            os.chdir(self.home)
            os.execve("/bin/bash", ["bash", "--noprofile", "--norc", "-c", command], env)
        try:
            self.assertNotIn(b"parameter not set", prompt(fd))
            for line in commands:
                os.write(fd, line.encode() + b"\r")
                self.assertNotIn(b"parameter not set", prompt(fd))
        finally:
            # No exit/logout hook. Simulate losing a live shell on app quit.
            with suppress(ProcessLookupError):
                os.kill(pid, signal.SIGKILL)
            os.close(fd)
            os.waitpid(pid, 0)

    def test_restore(self):
        for shell in SHELLS:
            with self.subTest(shell=shell):
                self.prepare()
                first, second = (str(uuid.uuid4()).upper() for _ in range(2))
                self.session(shell, first, "echo earlier", "echo alpha >> actions", " echo ignored")
                self.session(shell, second, "echo beta >> actions")
                history = self.home / first / shell.name
                self.assertIn(b"echo earlier", history.read_bytes())
                self.assertNotIn(b"ignored", history.read_bytes())
                # Startup never executes stored text. Real Up + Return does.
                self.session(shell, first)
                self.assertEqual((self.home / "actions").read_text(), "alpha\nbeta\n")
                self.session(shell, first, "\x1b[A", "echo next >> actions")
                self.session(shell, second, "\x1b[A")
                self.session(shell, first, "\x1b[A")
                self.assertEqual((self.home / "actions").read_text(),
                                 "alpha\nbeta\nalpha\nnext\nbeta\nnext\n")

    def test_history_search(self):
        for shell in SHELLS:
            with self.subTest(shell=shell):
                self.prepare()
                pane = str(uuid.uuid4()).upper()
                self.session(shell, pane, "echo needle >> output", "echo later")
                if shell.name == "fish":
                    # Ctrl-R opens fish's interactive history pager.
                    self.session(shell, pane, "builtin history search --prefix 'echo needle' >> output")
                    expected = "needle\necho needle >> output\n"
                else:
                    self.session(shell, pane, "\x12needle")
                    expected = "needle\nneedle\n"
                self.assertEqual((self.home / "output").read_text(), expected)

    def test_multiline(self):
        for shell in SHELLS:
            with self.subTest(shell=shell):
                self.prepare()
                pane = str(uuid.uuid4()).upper()
                self.session(shell, pane, "echo 'first\nsecond' >> output")
                self.session(shell, pane, "\x1b[A")
                self.assertEqual((self.home / "output").read_text(), "first\nsecond\n" * 2)

    def test_history_disabled(self):
        for shell in SHELLS:
            with self.subTest(shell=shell):
                self.prepare(disabled=True)
                pane = str(uuid.uuid4()).upper()
                self.session(shell, pane, "echo private")
                self.assertFalse((self.home / pane / shell.name).exists())

    def test_apple_prompt_hooks(self):
        self.prepare()
        pane = str(uuid.uuid4()).upper()
        with (self.home / ".bash_profile").open("a") as profile:
            profile.write('before() { echo before >> hooks; }\n'
                          'after() { echo after >> hooks; }\n'
                          'PROMPT_COMMAND="before; $PROMPT_COMMAND; after"\n')
        self.session(Path("/bin/bash"), pane, "echo first >> output", "echo last >> output")
        self.assertEqual((self.home / "hooks").read_text(), "before\nafter\n" * 3)
        self.session(Path("/bin/bash"), pane, "\x1b[A")
        self.assertEqual((self.home / "output").read_text(), "first\nlast\nlast\n")

    def test_apple_profile_execs_newer_bash(self):
        bash = next((s for s in SHELLS if s.name == "bash" and s != Path("/bin/bash")), None)
        if not bash:
            self.skipTest("Homebrew Bash not installed")
        self.prepare()
        pane = str(uuid.uuid4()).upper()
        with (self.home / ".bash_profile").open("a") as profile:
            profile.write(f'export PS1\nexec {bash} --norc -i\n')
        self.session(Path("/bin/bash"), pane, "echo 'first\nsecond' >> output")
        self.session(Path("/bin/bash"), pane, "\x1b[A", 'echo "$HISTFILE" > file')
        self.assertEqual((self.home / "output").read_text(), "first\nsecond\n" * 2)
        self.assertEqual(Path((self.home / "file").read_text().strip()), self.home / ".bash_history")

    def test_zsh_nounset(self):
        self.prepare()
        pane = str(uuid.uuid4()).upper()
        with (self.home / ".zshrc").open("a") as profile:
            profile.write("unset SAVEHIST\nsetopt nounset\n")
        self.session(Path("/bin/zsh"), pane, "echo done > result")
        self.assertEqual((self.home / "result").read_text(), "done\n")
        self.assertFalse((self.home / pane / "zsh").exists())

    def fish_pane(self):
        shell = next((s for s in SHELLS if s.name == "fish"), None)
        if not shell:
            self.skipTest("fish not installed")
        self.prepare()
        pane = str(uuid.uuid4()).upper()
        link = self.home / ".local/share/fish" / ("rootshell_" + pane.replace("-", "") + "_history")
        return shell, pane, link

    def test_fish_delete_and_clear(self):
        shell, pane, link = self.fish_pane()
        link.parent.mkdir(parents=True)
        (link.parent / "fish_history").write_text("- cmd: echo seed\n  when: 1000000000\n")
        self.session(shell, pane, "echo old", "echo kept")
        self.session(shell, pane, "builtin history delete --exact --case-sensitive 'echo old'",
                     "builtin history save", "builtin history merge")
        self.session(shell, pane, "builtin history search > after-delete")
        entries = (self.home / "after-delete").read_text().splitlines()
        self.assertIn("echo kept", entries)
        self.assertIn("echo seed", entries)
        self.assertNotIn("echo old", entries)
        self.session(shell, pane, "builtin history clear")
        self.session(shell, pane, "builtin history search > after-clear")
        entries = (self.home / "after-clear").read_text().splitlines()
        self.assertNotIn("echo kept", entries)
        self.assertNotIn("echo seed", entries)

    def test_fish_atomic_replacement(self):
        shell, pane, link = self.fish_pane()
        self.session(shell, pane, "echo obsolete")
        replacement = link.with_suffix(".tmp")
        replacement.write_text("- cmd: echo replaced >> output\n  when: 1000000000\n")
        replacement.replace(link)
        self.session(shell, pane, "\x1b[A")
        self.assertEqual((self.home / "output").read_text(), "replaced\n")
        self.assertTrue(link.is_symlink())
        self.assertNotIn(b"obsolete", (self.home / pane / "fish").read_bytes())
        # A clear on implementations that unlink the file itself.
        link.unlink()
        self.session(shell, pane, "builtin history search > after-clear")
        self.assertNotIn("echo replaced >> output", (self.home / "after-clear").read_text().splitlines())

    def test_fish_data_directory_change(self):
        shell, pane, link = self.fish_pane()
        self.session(shell, pane, "echo moved >> output")
        data = self.home / "new data"
        self.session(shell, pane, "\x1b[A", XDG_DATA_HOME=str(data))
        self.assertEqual((self.home / "output").read_text(), "moved\nmoved\n")
        self.assertFalse(link.is_symlink())
        new_link = data / "fish" / link.name
        self.assertTrue(new_link.is_symlink())
        self.assertEqual(os.readlink(self.home / pane / "fish-link"), str(new_link))

    def test_bash_clear(self):
        for shell in SHELLS:
            if shell.name == "bash":
                with self.subTest(shell=shell):
                    self.prepare()
                    pane = str(uuid.uuid4()).upper()
                    self.session(shell, pane, "echo forgotten", "history -c")
                    self.assertNotIn(b"forgotten", (self.home / pane / "bash").read_bytes())


if __name__ == "__main__":
    unittest.main(verbosity=2)
