// A client for the monitors' API that also reads what the guest prints.
#pragma once
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e6 + t.tv_nsec / 1e3; }
static int by_size(const void *a, const void *b) { double d = *(double *)a - *(double *)b; return (d > 0) - (d < 0); }
static void need(int ok, const char *what) { if (!ok) { fprintf(stderr, "error: %s\n", what); exit(1); } }
static int setting(const char *name, int other) { const char *v = getenv(name); return v ? atoi(v) : other; }

static void ask(int s, const char *method, const char *path, const char *body) {
    char text[2048];
    int n = snprintf(text, sizeof text, "%s %s HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: %zu\r\n\r\n%s", method, path, strlen(body), body);
    need(write(s, text, n) == n, "write");
}

// Gets what the guest prints, if anyone wants it.
static void (*heard)(const char *text, long len);

struct run { pid_t pid; int api, in, out, printed; };

static struct run launch(const char *monitor) {
    int in[2], out[2];
    need(!pipe2(in, O_CLOEXEC) && !pipe2(out, O_CLOEXEC), "pipe");
    unlink("/tmp/s");
    pid_t pid = fork();
    if (!pid) {
        dup2(in[0], 0); dup2(out[1], 1); dup2(open("/dev/null", O_RDWR), 2);
        // Its log would end up between what the guest prints.
        execlp(monitor, monitor, "--api-sock", "/tmp/s", "--log-path", "/dev/null", (char *)0);
        _exit(127);
    }
    close(in[0]); close(out[1]);
    struct sockaddr_un at = {AF_UNIX, "/tmp/s"};
    int s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0), k = 0;
    while (connect(s, (void *)&at, sizeof at) && k++ < 20000) usleep(50);
    need(k < 20000, "no API socket");
    return (struct run){pid, s, in[1], out[0], 0};
}

static void end(struct run r) { kill(r.pid, SIGKILL); waitpid(r.pid, 0, 0); close(r.api); close(r.in); close(r.out); }

// Takes what the guest prints, for a full pipe would stop the monitor, until
// the API answers or the guest has printed byte 1.
static void await(struct run *r, int answer) {
    char text[4096];
    struct pollfd wait[] = {{r->out, POLLIN, 0}, {answer ? r->api : -1, POLLIN, 0}};
    while (answer || !r->printed) {
        need(poll(wait, 2, 20000) > 0, answer ? "no answer" : "the guest never printed");
        if (wait[0].revents) {
            ssize_t n = read(r->out, text, sizeof text);
            need(n > 0, "the monitor ended");
            if (memchr(text, 1, n)) r->printed = 1;
            if (heard) heard(text, n);
        }
        if (!wait[1].revents) continue;
        ssize_t n = read(r->api, text, sizeof text - 1);
        text[n > 0 ? n : 0] = 0;
        need(strstr(text, " 204") != 0, text);
        return;
    }
}
static void done(struct run *r, const char *method, const char *path, const char *body) { ask(r->api, method, path, body); await(r, 1); }
