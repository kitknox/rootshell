#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

typedef struct TSLanguage TSLanguage;
typedef struct {
  const TSLanguage *(*parser)(const char *name);
  void (*launch)(int id, char **argv, const char *cwd, char **env, int in_fd, int out_fd, int err_fd, void (*done)(int, int));
  void (*cancel)(int id);
  bool (*executable)(const char *name);
  bool (*allowed)(const char *path);
  bool (*start_lsp)(const char *name, const char *workspace, int fd);
  int (*shell)(char **argv, const char *cwd, char **env, const char *input, size_t len, char **out, size_t *count);
  const char *const *environment;  // NULL terminated KEY=VALUE entries
  const char *cwd;
  uint64_t id;
  int columns, rows;
  FILE *input, *output, *error;
} RSHost;

int rs_nvim_run(const RSHost *host, int argc, char **argv);
const TSLanguage *rs_parser(const char *name);
void rs_nvim_theme_changed(uint64_t id);
void rs_nvim_resize(uint64_t id, int columns, int rows);
