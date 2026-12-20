import fs from 'node:fs'
import assert from 'node:assert/strict'
import vm from 'node:vm'
vm.runInThisContext(fs.readFileSync('zig-out/server.js', 'utf8'))
const read = path => fs.readFileSync(path).toString('base64')
const binaries = { ruby: 'node_modules/@ruby/prism/src/prism.wasm', shell: 'node_modules/sh-syntax/main.wasm', zig: 'zig-out/bin/zls.wasm' }
for (const [name, bad, good] of [
  ['zig', 'const x = ;', 'const std = @import("std");\nconst x = std.mem;'],
  ['shell', 'if true; then', 'echo ok'], ['ruby', 'def hi(', 'puts 1'], ['lua', 'local x =', 'local x = 3'],
  ['toml', 'a = [', 'a = 1'], ['yaml', 'a: [', 'a: 1'], ['json', '{"x":}', '{"x":1}'],
  ['jsonc', '{,}', '{// ok\n"x":1,}'], ['html','<div a="', '<p>ok</p>'], ['css', 'p { color: ; }', 'p { color: red; }']
]) {
  const server = await Editor.start(name === 'jsonc' ? 'json' : name, binaries[name] && read(binaries[name]),
    name === 'zig' ? read('zig-out/std.zip') : '', {
      'file:///project/other.zig': 'pub const count: u32 = 42;',
      'file:///project/test.schema.json': JSON.stringify({type:'object', properties:{flag:{ type:'boolean',description:'A boolean flag' }}})
    })
  const send = (method, params, id) => server({ jsonrpc:'2.0', id, method, params })
  const init = await send('initialize', { processId:null, rootUri:'file:///project', capabilities:{textDocument:{publishDiagnostics:{}}} }, 1)
  assert(init.some(m=>m.result?.capabilities))
  await send('initialized', {})
  const uri = 'file:///project/main.' + name
  const opened = await send('textDocument/didOpen', { textDocument:{uri, languageId:name, version:1, text:bad} })
  console.log(name)
  assert(opened.some(m=>m.params?.diagnostics?.length))
  const fixed = await send('textDocument/didChange', {textDocument:{uri, version:2},contentChanges:[{text:good}]})
  assert(fixed.some(m=>m.params?.diagnostics?.length===0), JSON.stringify(fixed))
  if (name === 'zig') {
    const hover = await send('textDocument/hover', {textDocument:{uri},position:{line:1,character:15}},2)
    assert.match(JSON.stringify(hover), /mem.zig/)
    const completions = await send('textDocument/completion', {textDocument:{uri},position:{line:1,character:14}},5)
    assert.match(JSON.stringify(completions), /"label":"mem"/)
    await send('textDocument/didChange', {textDocument:{uri, version:3},contentChanges:[{text:'const n = @import("other.zig").count;'}]})
    const other = await send('textDocument/hover', {textDocument:{uri},position:{line:0,character:33}},3)
    assert.match(JSON.stringify(other), /u32/)
    const definition = await send('textDocument/definition', {textDocument:{uri},position:{line:0,character:33}},6)
    assert.match(JSON.stringify(definition), /other.zig/)
  }
  if (name === 'json' || name === 'yaml') {
    const text = name === 'json' ? '{"$schema":"./test.schema.json","flag":7}' :
      '# yaml-language-server: $schema=./test.schema.json\nflag: 7'
    const invalid = await send('textDocument/didChange', {textDocument:{uri, version:3},contentChanges:[{text}]})
    assert.match(JSON.stringify(invalid), /boolean/)
  }
  if (name === 'shell' || name === 'css' || name === 'html') {
    const response = await send('textDocument/formatting', {textDocument:{uri},options:{tabSize:2,insertSpaces:true}},4)
    assert(Array.isArray(response[0].result))
  }
  const samples = {
    yaml: ['# yaml-language-server: $schema=./test.schema.json\nf', 1, 1, 'flag'],
    json: ['{"$schema":"./test.schema.json", ""}', 0, 34, 'flag'],
    css: ['a { colo }', 0, 8, 'color'],
    html: ['<di', 0, 3, 'div']
  }
  if (samples[name]) {
    const [text, line, character, label] = samples[name]
    await send('textDocument/didChange', {textDocument:{uri, version:4},contentChanges:[{text}]})
    const [response] = await send('textDocument/completion', {textDocument:{uri}, position:{line, character}}, 7)
    assert(response.result.items.some(item => item.label === label))
  }
  await send('textDocument/didClose', {textDocument:{uri}})
  await send('shutdown',null,3)
}
