#pragma once
#include <string.h>

// Keep direct references to the constructors in HelixKit's static archive.
// The app linker resolves both editors to the same language tables.
typedef struct TSLanguage TSLanguage;
#define RS_GRAMMARS(X) X(bash) \
  X(c) \
  X(comment) \
  X(cpp) \
  X(css) \
  X(diff) \
  X(dockerfile) \
  X(gitcommit) \
  X(git_rebase) \
  X(go) \
  X(html) \
  X(java) \
  X(javascript) \
  X(json) \
  X(lua) \
  X(markdown) \
  X(markdown_inline) \
  X(python) \
  X(ruby) \
  X(rust) \
  X(swift) \
  X(toml) \
  X(tsx) \
  X(typescript) \
  X(xml) \
  X(yaml) \
  X(zig)
#define RS_DECLARE(name) extern const TSLanguage *tree_sitter_##name(void);
RS_GRAMMARS(RS_DECLARE)
#undef RS_DECLARE

static inline const TSLanguage *rootshell_grammar(const char *symbol) {
#define RS_FIND(name) if (strcmp(symbol, #name) == 0) return tree_sitter_##name();
    RS_GRAMMARS(RS_FIND)
#undef RS_FIND
    return NULL;
}
