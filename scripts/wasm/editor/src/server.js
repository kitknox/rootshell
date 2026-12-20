import { WASI, Fd, File, Directory, PreopenDirectory } from '@bjorn3/browser_wasi_shim'
import { unzipSync } from 'fflate'
import { parsePrism } from '@ruby/prism/src/parsePrism.js'
import { getProcessor } from '../node_modules/sh-syntax/lib/processor.js'
import { createProcessorAPI } from '../node_modules/sh-syntax/lib/api.js'
import { LangVariant } from '../node_modules/sh-syntax/lib/types.js'
import lua from 'luaparse'
import { parse as toml } from 'smol-toml'
import { getLanguageService as yamlService } from 'yaml-language-server/out/src/languageservice/yamlLanguageService.js'
import { parseFragment } from 'parse5'
import { TextDocument } from 'vscode-languageserver-textdocument'
import { getLanguageService as jsonService } from 'vscode-json-languageservice'
import { getLanguageService as htmlService } from 'vscode-html-languageservice'
import { getCSSLanguageService } from 'vscode-css-languageservice'

const encoder = new TextEncoder()
const decoder = new TextDecoder()
const decode = base64 => Uint8Array.from(atob(base64), c => c.charCodeAt(0))

async function instantiate(bytes, mounts = []) {
  const wasi = new WASI([], [], [new Fd(), new Fd(), new Fd(), ...mounts], { debug: false })
  const { instance } = await WebAssembly.instantiate(bytes, { wasi_snapshot_preview1: wasi.wasiImport })
  wasi.initialize(instance)
  return instance.exports
}

// Use the synchronous zigtools/playground transport. No subprocesses or host filesystem.
async function zigServer(module, archive, files) {
  const lib = new Directory(new Map())
  for (const [path, bytes] of Object.entries(unzipSync(archive))) {
    const parts = path.split('/')
    const file = parts.pop()
    let dir = lib
    for (const part of parts) {
      if (!dir.contents.has(part)) dir.contents.set(part, new Directory(new Map()))
      dir = dir.contents.get(part)
    }
    dir.contents.set(file, new File(bytes, { readonly: true }))
  }
  const mounts = new Map()
  for (const [uri, text] of Object.entries(files)) {
    const path = decodeURIComponent(new URL(uri).pathname)
    const slash = path.lastIndexOf('/')
    const parent = path.slice(0, slash)
    if (!mounts.has(parent)) mounts.set(parent, new Map())
    mounts.get(parent).set(path.slice(slash + 1), new File(encoder.encode(text), { readonly: true }))
  }
  const zls = await instantiate(module, [
    new PreopenDirectory('.', new Map()), new PreopenDirectory('/lib', lib.contents),
    new PreopenDirectory('/cache', new Map()),
    ...Array.from(mounts, ([path, entries]) => new PreopenDirectory(path, entries))
  ])
  zls.createServer()
  return message => {
    const bytes = encoder.encode(JSON.stringify(message))
    const ptr = zls.allocMessage(bytes.length)
    new Uint8Array(zls.memory.buffer, ptr, bytes.length).set(bytes)
    zls.call()
    const out = []
    for (let i = 0; i < zls.outputMessageCount(); i++) {
      const data = new Uint8Array(zls.memory.buffer, zls.outputMessagePtr(i), zls.outputMessageLen(i))
      const packet = JSON.parse(decoder.decode(data))
      if (packet.method !== 'window/logMessage') out.push(packet)
    }
    return out
  }
}

function shellOptions(doc) {
  const first = doc.getText().split('\n', 1)[0]
  const variant = /^#!.*\b(?:sh|dash)\s*$/.test(first) ? LangVariant.LangPOSIX :
    /^#!.*\bzsh\b/.test(first) || /\.zsh(rc)?$/.test(doc.uri) ? LangVariant.LangZsh : LangVariant.LangBash
  return { variant }
}

async function serviceFor(name, module, files) {
  // Schema references are resolved only from the host's bounded workspace snapshot.
  const workspaceContext = { resolveRelativePath: (path, base) => new URL(path, base).href }
  const schemaRequestService = async uri => {
    if (Object.hasOwn(files, uri)) return files[uri]
    throw new Error('Schema unavailable offline')
  }
  switch (name) {
    case 'html': return htmlService()
    case 'css': return getCSSLanguageService()
    case 'json': return jsonService({ schemaRequestService, workspaceContext })
    case 'yaml': {
      const service = yamlService({ schemaRequestService, workspaceContext })
      service.configure({ validate: true, hover: true, completion: true, format: true,
        yamlVersion: '1.2', customTags: [], schemas: [] })
      return service
    }
    case 'shell': return createProcessorAPI(getProcessor(module))
    case 'ruby': return instantiate(module)
  }
}

async function validate(name, service, doc, tree) {
  const text = doc.getText()
  const error = (message, index) => ({
    message, source: name, severity: 1,
    range: { start: doc.positionAt(index), end: doc.positionAt(index + 1) }
  })
  const byteOffset = (bytes, offset) => decoder.decode(bytes.subarray(0, offset)).length
  switch (name) {
    case 'css': return service.doValidation(doc, tree)
    case 'json': {
      const relaxed = doc.languageId === 'jsonc'
      return service.doValidation(doc, tree, {
        comments: relaxed ? 'ignore' : 'error', trailingCommas: relaxed ? 'ignore' : 'error'
      })
    }
    case 'html': {
      const errors = []
      parseFragment(text, { onParseError: e => errors.push(error(e.code, e.startOffset)) })
      return errors
    }
    case 'yaml': return service.doValidation(doc)
    case 'ruby': {
      const bytes = encoder.encode(text)
      return parsePrism(service, bytes).errors.slice(0, 100).map(e =>
        error(e.message, byteOffset(bytes, e.location.startOffset)))
    }
    case 'shell':
      try { await service.parse(text, shellOptions(doc)) }
      catch (e) {
        if (!e.pos) throw e
        return [error(e.message, byteOffset(encoder.encode(text), e.pos.offset))]
      }
      break
    case 'lua':
      try { lua.parse(text, { luaVersion: '5.3' }) }
      catch (e) { return [error(e.message, e.index)] }
      break
    case 'toml':
      try { toml(text) }
      catch (e) {
        return [error(e.message.split('\n')[0], doc.offsetAt({ line: e.line - 1, character: e.column - 1 }))]
      }
  }
  return []
}

export async function start(name, binary = '', std = '', files = {}) {
  if (name === 'zig') return zigServer(decode(binary), decode(std), files)
  const service = await serviceFor(name, decode(binary), files)
  const docs = new Map()
  const rich = ['json', 'css', 'html', 'yaml'].includes(name)
  const capabilities = { textDocumentSync: 1, positionEncoding: 'utf-16' }
  if (rich) {
    capabilities.hoverProvider = true
    capabilities.completionProvider = { triggerCharacters: ['<', '"', ':', ' ', '.'] }
  }
  if (rich || name === 'shell') capabilities.documentFormattingProvider = true
  return async ({ id, method, params }) => {
    const reply = result => [{ jsonrpc: '2.0', id, result }]
    const change = params?.textDocument
    const uri = change?.uri
    const current = docs.get(uri)
    const publish = diagnostics => [{ jsonrpc: '2.0', method: 'textDocument/publishDiagnostics',
      params: { uri, version: change.version, diagnostics: diagnostics.slice(0, 500) } }]
    switch (method) {
      case 'initialize': return reply({ capabilities })
      case 'shutdown': docs.clear(); return reply(null)
      case 'textDocument/didClose': docs.delete(uri); return publish([])
      case 'textDocument/didOpen':
      case 'textDocument/didChange': {
        const doc = change.text !== undefined
          ? TextDocument.create(uri, change.languageId, change.version, change.text)
          : TextDocument.update(current.doc, params.contentChanges, change.version)
        const tree = service?.parseJSONDocument?.(doc) ?? service?.parseStylesheet?.(doc) ?? service?.parseHTMLDocument?.(doc)
        docs.set(uri, { doc, tree })
        return publish(await validate(name, service, doc, tree))
      }
    }
    if (id === undefined) return []
    if (current) {
      const { doc, tree } = current
      if (rich && method === 'textDocument/hover') return reply(await service.doHover(doc, params.position, tree))
      if (rich && method === 'textDocument/completion') return reply(await service.doComplete(doc, params.position, tree))
      if (method === 'textDocument/formatting') {
        if (name === 'yaml') return reply(await service.doFormat(doc, params.options))
        if (rich) return reply(service.format(doc, undefined, params.options))
        if (name === 'shell') {
          const newText = await service.print(doc.getText(), { ...shellOptions(doc),
            useTabs: !params.options.insertSpaces, tabWidth: params.options.tabSize })
          return reply([{ range: { start: doc.positionAt(0), end: doc.positionAt(doc.getText().length) }, newText }])
        }
      }
    }
    return [{ jsonrpc: '2.0', id, error: { code: -32601, message: 'Unsupported method' } }]
  }
}
