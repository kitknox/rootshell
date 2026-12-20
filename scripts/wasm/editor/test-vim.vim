let $ROOTSHELL_DEVTOOLS = '1'
source VimRuntime.bundle/Contents/Resources/vim/plugin/rootshell_lsp.vim
let sid = filter(getscriptinfo(), 'v:val.name =~ "rootshell_lsp.vim"')[0].sid
let prefix = '<SNR>' .. sid .. '_'
let state = getscriptinfo({'sid':sid})[0].variables
for [lang, server] in items({'zig':'zig', 'sh':'shell', 'bash':'shell', 'lua':'lua','ruby':'ruby','json':'json','jsonc':'json','html':'html','css':'css','toml':'toml','yaml':'yaml'})
  call assert_equal(server, state.tools[lang])
endfor
let b:rs_lsp = {'buf':bufnr(),'ready':1,'caps':{'hoverProvider':v:true,'completionProvider':{}},'send':[],'uri':'file:///test.zig'}
call setline(1,'😀a')
call cursor(1,5)
LspHover
call assert_equal(2,b:rs_lsp.send[0].params.position.character)
call call(prefix .. 'query',[3])
call assert_equal('textDocument/completion', b:rs_lsp.send[1].method)
call call(prefix .. 'diagnostics',[b:rs_lsp,[{'range':{'start':{'line':0,'character':2}},'severity':1,'message':'test error'}]])
call assert_equal(5, getloclist(0)[0].col)
call call(prefix .. 'diagnostics',[b:rs_lsp,[]])
call assert_equal([], getloclist(0))
unlet b:rs_lsp
if !empty(v:errors)
  for msg in v:errors | echomsg msg | endfor
  cquit
endif
qa!
