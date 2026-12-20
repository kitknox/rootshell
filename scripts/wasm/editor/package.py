"""Build the pinned editor-only package from a reviewed npm lock and Zig sources."""
import hashlib
import json
import re
from pathlib import Path
import subprocess
import zipfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def build():
    def run(*args):
        subprocess.run(args, cwd=HERE, check=True)

    if subprocess.check_output(['zig', 'version']).strip() != b'0.17.1':
        raise ValueError('The editor package uses Zig 0.17.1')
    run('npm', 'ci', '--ignore-scripts', '--no-fund', '--no-audit')
    run('zig', 'build')
    run('node_modules/.bin/esbuild', 'src/server.js', '--bundle', '--minify',
        '--alias:path=path-browserify', '--global-name=Editor', '--outfile=zig-out/server.js')
    env = subprocess.check_output(['zig', 'env'], text=True)
    std = Path(re.search(r'\.std_dir = "([^"]+)"', env)[1])
    out = HERE / 'zig-out'
    with zipfile.ZipFile(out / 'std.zip', 'w') as archive:
        for path in sorted(std.rglob('*.zig')):
            info = zipfile.ZipInfo(str(path.relative_to(std.parent)))
            archive.writestr(info, path.read_bytes(), compress_type=zipfile.ZIP_DEFLATED)
    run('node', 'test.mjs')
    modules = HERE / 'node_modules'
    members = {
        'module.wasm': (out / 'bin/zls.wasm').read_bytes(),
        'std.zip': (out / 'std.zip').read_bytes(),
        'server.js': (out / 'server.js').read_bytes(),
        'ruby.wasm': (modules / '@ruby/prism/src/prism.wasm').read_bytes(),
        'shell.wasm': (modules / 'sh-syntax/main.wasm').read_bytes(),
    }
    sources = ROOT / 'rootshell/Features/Wasm'
    pins = (sources / 'EmbeddedLanguageServer.swift').read_text()
    for name, data in members.items():
        digest = hashlib.sha256(data).hexdigest()
        pin = f'"{name}": "{digest}"'
        source = pins
        if name == 'module.wasm':
            pin = f'case .editor: "{digest}"'
            source = (sources / 'WasmToolchainManager.swift').read_text()
        if pin not in source:
            raise ValueError(f'Review the new {name} digest before signing: {digest}')

    licenses = [*sorted(HERE.glob('LICENSE.*')), *sorted(HERE.glob('zig-pkg/*/LICENSE'))]
    for package in sorted(json.loads((HERE / 'package-lock.json').read_text())['packages']):
        if package:
            folder = HERE / package
            if folder.is_dir() and not package.startswith('node_modules/@esbuild/'):
                licenses.extend(sorted(p for p in folder.iterdir()
                                       if p.name.lower().startswith(('license', 'thirdpartynotices'))))
    for path in licenses:
        if path.is_file():
            members['licenses/' + str(path.relative_to(HERE))] = path.read_bytes()
    members['licenses/zig'] = (std.parents[2] / 'LICENSE').read_bytes()
    return 'editor', '1.0.0', members
