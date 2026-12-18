"""Run with Python 3 after npm install --package-lock-only --ignore-scripts in this directory."""
import base64
import concurrent.futures
import hashlib
import io
import json
from pathlib import Path
import re
import tarfile
import urllib.request

here = Path(__file__).resolve().parent
dest = here.parents[1] / 'rootshell/Features/Markdown'
files = {
    'markdown-it': ['dist/browser/markdown-it.umd.min.js'],
    'markdown-it-footnote': ['dist/markdown-it-footnote.min.js'],
    'markdown-it-task-lists': ['dist/markdown-it-task-lists.min.js'],
    '@highlightjs/cdn-assets': ['highlight.min.js', 'styles/github.min.css', 'styles/github-dark.min.css'],
    'dompurify': ['dist/purify.min.js'],
    'mermaid': ['dist/mermaid.min.js'],
}


def read_package(item):
    key, info = item
    name = key.split('node_modules/')[-1]
    url = info['resolved']
    if not url.startswith('https://registry.npmjs.org/'):
        raise ValueError(url)
    data = urllib.request.urlopen(url, timeout=45).read()
    digest = 'sha512-' + base64.b64encode(hashlib.sha512(data).digest()).decode()
    if digest != info['integrity']:
        raise ValueError(name)
    with tarfile.open(fileobj=io.BytesIO(data)) as package:
        def read(path):
            return package.extractfile(path).read().decode()
        notices = [read(f) for f in package.getnames()
                   if re.fullmatch('package/(licen[sc]e(-MIT)?|copying|notice|third_party_notices)([.](md|txt))?', f, re.I)]
        if not notices:
            raise ValueError('Missing notice: ' + name)
        license_type = 'Apache-2.0' if name == 'dompurify' else info['license']
        if license_type not in ('MIT', 'ISC', 'BSD-2-Clause', 'BSD-3-Clause', 'PSF-2.0', 'Apache-2.0'):
            raise ValueError(license_type)
        if name == 'dompurify':
            notices.insert(0, read('package/src/license_header'))
        assets = {Path(f).name: read('package/' + f) for f in files.get(name, [])}
        return dict(name=name, version=info['version'], license=license_type,
                    text='\n'.join(notices), url='https://www.npmjs.com/package/' + name), assets


packages = json.loads((here / 'package-lock.json').read_text())['packages']
del packages['']
packages.pop('node_modules/@types/trusted-types', None)  # Type declarations only
assets, notices = {}, []
with concurrent.futures.ThreadPoolExecutor(8) as pool:
    for notice, content in pool.map(read_package, packages.items()):
        assets.update(content)
        notices.append(notice)
for name, content in assets.items():
    (dest / ('preview-' + name + '.txt')).write_text(content)
(dest / 'MarkdownLicenses.json').write_text(json.dumps(notices, indent=2) + '\n')
