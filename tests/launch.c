// Times a program from just before fork until it writes byte 1 to stdout, then
// kills it. Usage: launch RUNS PROGRAM ARGS... Prints microseconds.
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <poll.h>

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e6 + t.tv_nsec / 1e3; }
static int by_size(const void *a, const void *b) { double d = *(double *)a - *(double *)b; return (d > 0) - (d < 0); }

int main(int argc, char **argv) {
    int runs = atoi(argv[1]), good = 0;
    double *took = malloc(runs * sizeof *took);
    for (int i = 0; i < runs; i++) {
        int out[2];
        if (pipe(out)) return 1;
        double start = now();
        pid_t pid = fork();
        if (!pid) {
            int null = open("/dev/null", O_RDWR);
            dup2(null, 0); dup2(out[1], 1); dup2(null, 2);
            close(out[0]); close(out[1]);
            execvp(argv[2], argv + 2);
            _exit(127);
        }
        close(out[1]);
        struct pollfd wait = {out[0], POLLIN, 0};
        char buf[4096];
        ssize_t n;
        while (poll(&wait, 1, 3000) == 1 && (n = read(out[0], buf, sizeof buf)) > 0)
            if (memchr(buf, 1, n)) { took[good++] = now() - start; break; }
        kill(pid, SIGKILL);
        waitpid(pid, 0, 0);
        close(out[0]);
    }
    qsort(took, good, sizeof *took, by_size);
    if (good) printf("min %.0f median %.0f p95 %.0f us, ", took[0], took[good / 2], took[good * 95 / 100]);
    printf("%d of %d runs ok\n", good, runs);
}
