#!/usr/bin/env python3
"""Exercise real native commands, script keyboard input and foreground transport.

Set IOS_SYSTEM_PRODUCTS to the rebuilt Debug-maccatalyst products directory.
All generated sources, framework caches and command fixtures stay outside git.
"""
import argparse
import os
from pathlib import Path
import platform
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument('--products', type=Path, default=os.getenv('IOS_SYSTEM_PRODUCTS'))
    args = parser.parse_args()
    if not args.products:
        parser.error('Set IOS_SYSTEM_PRODUCTS to rebuilt Mac Catalyst framework products')
    products = args.products.resolve()
    root = args.repo.resolve()
    app = root / 'rootshell'
    names = ['ShellToken', 'ShellAST', 'ShellTokenizer', 'ShellParser', 'ShellError',
             'ShellEnvironment', 'ShellBuiltins', 'ShellGlob', 'ShellDoubleBracket',
             'ShellTilde', 'ShellInput', 'ShellJobs', 'ShellInterpreter',
             'ShellCommandCapture', 'IOSSystemSessionKey', 'ScriptInputWriter']
    sources = [app / 'Core/Shell' / f'{name}.swift' for name in names]
    sources += [app / 'Core/Foundation/UnfairLock.swift', app / 'Core/IOSSystem/IOSSystemCommand.swift']
    with tempfile.TemporaryDirectory(prefix='rootshell-native-transport-') as directory:
        work = Path(directory).resolve()
        generated = []
        # The shell is iOS-only. Compile its unchanged implementation on
        # runnable Mac Catalyst by enabling only its outer platform guard.
        for source in sources:
            target = work / source.name
            target.write_text(source.read_text().replace('#if !targetEnvironment(macCatalyst)', '#if true'))
            generated.append(target)
        shell = (app / 'Features/LocalShell/LocalShellSession+Shell.swift').read_text()
        io = (app / 'Features/LocalShell/LocalShellSession+IOSSystem.swift').read_text()
        session = (app / 'Features/LocalShell/LocalShellSession.swift').read_text()
        runner = shell[shell.index('    nonisolated func runScriptExternalCommand('):
                       shell.index('    // MARK: - Command Output Capture')]
        monitors = io[io.index('    nonisolated func makePipeReadSource('):
                      io.index('    /// Converts Unix line endings to terminal line endings')]
        detector = io[io.index('private struct ScreenControlDetector'):
                      io.index('private struct SendableBox')]
        # Include sendInput through its real script-running branch. Only the
        # unrelated embedded SSH/SFTP/UI handlers below it are omitted.
        keyboard = session[session.index('    func sendInput('):
                           session.index('        // Route to embedded SSH session if active')]
        keyboard += '    }\n'
        helper_marker = '    /// Return true when a script writer owns this command'
        helper = session[session.index(helper_marker):
                         session.index('    /// Sends input data to the shell')] if helper_marker in session else ''
        fixture = (root / 'scripts/tests/IOSNativeShellTransportTests.swift').read_text()
        fixture = fixture.replace('// PRODUCTION_METHODS', '\n' + runner + '\n' + monitors + '\n' + helper + '\n' + keyboard)
        fixture += '\n' + detector
        target = work / 'Tests.swift'
        target.write_text(fixture)
        generated.append(target)
        bridge = work / 'bridge.h'
        bridge.write_text('''#import <ios_system/ios_system.h>
bool ios_command_path_allowed(const char *path);
static inline void rootshell_cancel_command(ios_command_t *command, const void *key) {
    ios_command_kill(command);
}
''')
        (work / 'commandDictionary.plist').write_bytes((app / 'Resources/commandDictionary.plist').read_bytes())
        sdk = subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip()
        subprocess.run([
            'xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
            '-target', f'{platform.machine()}-apple-ios18.0-macabi', '-sdk', sdk,
            '-module-cache-path', work / 'cache', '-F', products,
            '-F', sdk + '/System/iOSSupport/System/Library/Frameworks',
            '-import-objc-header', bridge, '-Xlinker', '-rpath', '-Xlinker', products,
            *generated, '-o', work / 'test',
        ], check=True)
        subprocess.run([work / 'test', work], cwd=work,
                       env=dict(os.environ, DYLD_FRAMEWORK_PATH=str(products)), check=True)


if __name__ == '__main__':
    main()
