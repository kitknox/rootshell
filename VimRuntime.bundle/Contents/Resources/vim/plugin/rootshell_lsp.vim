" Vim plugin for rootshell's host-managed language services.
" Maintainer: rootshell
" Last Change: 2026 Dec 19
" Start explicitly for the current buffer. No project-supplied commands.
if exists('g:loaded_rootshell_lsp') || $ROOTSHELL_DEVTOOLS !=# '1' || !has('timers')
  finish
endif
let g:loaded_rootshell_lsp = 1
let s:tools = {'c':'llvm', 'cpp':'llvm', 'python':'python', 'go':'go', 'swift':'swift', 'rust':'rust',
      \ 'zig':'zig', 'sh':'shell', 'bash':'shell', 'zsh':'shell', 'lua':'lua', 'ruby':'ruby',
      \ 'json':'json', 'jsonc':'json', 'html':'html', 'css':'css', 'toml':'toml', 'yaml':'yaml',
      \ 'javascript':'typescript', 'typescript':'typescript',
      \ 'typescriptreact':'typescript', 'javascriptreact':'typescript'}

function! s:exchange(request) abort
  " The iOS build has no dash executable. Direct the fixed exchange
  " command to the registered host function and restore user settings.
  " ios_system accepts redirected files only under the shell's home.
  " Vim creates and removes its own private directory beneath this path.
  let tempdir = $TMPDIR
  let saved = [&shell, &shellcmdflag, &shellredir, &shellxquote, &shellquote]
  try
    let $TMPDIR = $ROOTSHELL_LSP_TMP
    let [&shell, &shellcmdflag, &shellredir, &shellxquote, &shellquote] = ['rs-lsp', '', '>', '', '']
    let reply = system('exchange', json_encode(a:request))
  finally
    let $TMPDIR = tempdir
    let [&shell, &shellcmdflag, &shellredir, &shellxquote, &shellquote] = saved
  endtry
  if v:shell_error || empty(reply)
    throw 'rootshell: ' . (empty(reply) ? 'No editor transport' : reply)
  endif
  return json_decode(reply)
endfunction

function! s:packet(method, params, ...) abort
  let req = {'jsonrpc':'2.0', 'method':a:method, 'params':a:params}
  if a:0
    let req.id = a:1
  endif
  return req
endfunction

function! s:stop(buf) abort
  let ctx = getbufvar(a:buf, 'rs_lsp', {})
  if empty(ctx)
    return
  endif
  call setbufvar(a:buf, 'rs_lsp', {})
  call timer_stop(ctx.timer)
  silent! call sign_unplace('rootshell', {'buffer':a:buf})
  try
    call s:exchange({'id':ctx.id, 'close':v:true})
  catch
  endtry
endfunction

function! s:diagnostics(ctx, entries) abort
  let items = []
  call sign_unplace('rootshell', {'buffer':a:ctx.buf})
  for d in a:entries
    let pos = d.range.start
    let line = pos.line + 1
    let text = get(getbufline(a:ctx.buf, line), 0, '')
    let byte = byteidx(text, pos.character, 1)
    let kind = get(d, 'severity', 1) == 1 ? 'E' : 'W'
    call add(items, {'bufnr':a:ctx.buf, 'lnum':line, 'col':byte < 0 ? strlen(text)+1 : byte+1,
          \ 'type':kind, 'text':d.message})
    call sign_place(0, 'rootshell', 'Rootshell' . kind, a:ctx.buf, {'lnum':line})
  endfor
  let a:ctx.diagnostics = items
  if bufnr() == a:ctx.buf
    call setloclist(0, [], 'r', {'title':'Language diagnostics', 'items':items})
  endif
endfunction

function! s:tick(buf, timer) abort
  let ctx = getbufvar(a:buf, 'rs_lsp', {})
  if empty(ctx) || ctx.timer != a:timer
    call timer_stop(a:timer)
    return
  endif
  try
    let tick = getbufvar(a:buf, 'changedtick')
    if ctx.ready && tick != ctx.version
      let text = join(getbufline(a:buf, 1, '$'), "\n") . "\n"
      let doc = {'uri':ctx.uri, 'version':tick}
      if ctx.version < 0
        let doc.languageId = ctx.lang
        let doc.text = text
        call add(ctx.send, s:packet('textDocument/didOpen', {'textDocument':doc}))
      else
        call add(ctx.send, s:packet('textDocument/didChange', {'textDocument':doc, 'contentChanges':[{'text':text}]}))
      endif
      let ctx.version = tick
      if ctx.tool ==# 'typescript'
        call add(ctx.send, s:packet('textDocument/diagnostic', {'textDocument':{'uri':ctx.uri}}, tick + 100))
      endif
      let ctx.poll = 100
    endif
    if empty(ctx.send) && ctx.poll <= 0
      return
    endif
    let result = s:exchange({'id':ctx.id, 'send':ctx.send})
    let ctx.send = []
    let ctx.poll -= 1
    for msg in get(result, 'messages', [])
      let id = get(msg, 'id', -1)
      if id == get(ctx, 'pending', -2)
        unlet ctx.pending
      endif
      if id == 1 && has_key(msg, 'result')
        let ctx.ready = 1
        let ctx.caps = get(msg.result, 'capabilities', {})
        call add(ctx.send, s:packet('initialized', {}))
      elseif get(msg, 'method', '') ==# 'textDocument/publishDiagnostics'
        if msg.params.uri ==# ctx.uri && get(msg.params, 'version', tick) == tick
          call s:diagnostics(ctx, msg.params.diagnostics)
          if !has_key(ctx, "pending") | let ctx.poll = 0 | endif
        endif
      elseif id == tick + 100 && type(get(msg, 'result', '')) == v:t_dict
        call s:diagnostics(ctx, get(msg.result, 'items', []))
        if !has_key(ctx, "pending") | let ctx.poll = 0 | endif
      elseif id == 2 && bufnr() == a:buf
        let info = type(get(msg,'result',0)) == v:t_dict ? get(msg.result,'contents','') : ''
        echo type(info) == v:t_dict ? get(info,'value','') : string(info)
        let ctx.poll = 0
      elseif id == 3 && bufnr() == a:buf && mode() ==# 'i'
        let entries = get(msg, 'result', [])
        if type(entries) == v:t_dict
          let entries = get(entries, 'items', [])
        endif
        if type(entries) == v:t_list
          call complete(ctx.start, map(entries, 'v:val.label'))
        endif
        let ctx.poll = 0
      endif
    endfor
  catch
    let error = v:exception
    call s:stop(a:buf)
    echohl WarningMsg | echomsg error | echohl None
  endtry
endfunction

function! s:start() abort
  call s:stop(bufnr())
  let lang = &filetype
  let tool = get(s:tools, lang, '')
  if empty(tool) || empty(expand('%:p'))
    echoerr 'Open a supported source file first'
    return
  endif
  let ctx = s:exchange({'start':tool, 'file':expand('%:p'), 'cwd':getcwd()})
  let ctx.buf = bufnr()
  let ctx.tool = tool
  let ctx.lang = lang
  let ctx.ready = 0
  let ctx.poll = 100
  let ctx.version = -1
  let ctx.diagnostics = []
  let caps = {'textDocument':{'publishDiagnostics':{},'diagnostic':{},'hover':{},'completion':{}}}
  let ctx.send = [s:packet('initialize', {'processId':v:null,'rootUri':ctx.root,'capabilities':caps}, 1)]
  let ctx.timer = timer_start(200, function('s:tick', [ctx.buf]), {'repeat':-1})
  let b:rs_lsp = ctx
  echo 'Starting ' . tool
endfunction

function! s:query(id) abort
  let ctx = get(b:, 'rs_lsp', {})
  if !get(ctx,'ready',0) || !has_key(ctx.caps, a:id == 2 ? 'hoverProvider' : 'completionProvider')
    echo 'Start a language server supporting this request with :LspStart'
    return
  endif
  let ctx.pending = a:id
  let prefix = strpart(getline('.'), 0, col('.') - 1)
  let pos = {'line':line('.')-1, 'character':strutf16len(prefix)}
  let ctx.start = match(prefix, '\k*$') + 1
  let method = a:id == 2 ? 'textDocument/hover' : 'textDocument/completion'
  call add(ctx.send, s:packet(method, {'textDocument':{'uri':ctx.uri}, 'position':pos}, a:id))
  let ctx.poll = 100
endfunction

sign define RootshellE text=E texthl=ErrorMsg
sign define RootshellW text=W texthl=WarningMsg
command! LspStart call <SID>start()
command! LspStop call <SID>stop(bufnr())
command! LspHover call <SID>query(2)
command! LspDiagnostics call setloclist(0, get(get(b:, 'rs_lsp', {}), 'diagnostics', [])) | lopen
inoremap <silent> <Plug>(RootshellComplete) <Cmd>call <SID>query(3)<CR>
augroup rootshell_lsp
  autocmd!
  autocmd BufUnload,BufFilePre * call <SID>stop(str2nr(expand('<abuf>')))
augroup END
