#include <TargetConditionals.h>

#if !TARGET_OS_MACCATALYST

#include <pthread.h>

extern int less_main(int argc, char **argv);
extern int bat_main(int argc, const char *const *argv);

// The bundled less reads the current ios_system session's window size.
// Its screen and file state are process-wide, so keep a second tab responsive
// with the previous bat pager while less is in use.
static pthread_mutex_t pagerLock = PTHREAD_MUTEX_INITIALIZER;

static void releasePager(void *unused) {
    pthread_mutex_unlock(&pagerLock);
}

__attribute__((used, visibility("default")))
int git_pager_main(int argc, char **argv) {
    if (argc < 1 || argc > 2) return 1;
    char *path = argc == 2 ? argv[1] : NULL;
    if (pthread_mutex_trylock(&pagerLock) != 0) {
        const char *args[] = {"bat", "--paging=always", "--color=never",
                              "--style=plain", "--wrap=never", path, NULL};
        return bat_main(path ? 6 : 5, args);
    }

    // Keep colors and scrollback. -~ leaves EOF padding unstyled so
    // GitPagerOutput can distinguish it from real blank lines.
    char *args[] = {"less", "-FRX~", path, NULL};
    int status;
    // ios_exit terminates the command thread even on a normal quit.
    pthread_cleanup_push(releasePager, NULL);
    status = less_main(path ? 3 : 2, args);
    pthread_cleanup_pop(1);
    return status;
}

#endif
