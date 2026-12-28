// Starts a monitor, configures a VM through its API, waits, sends InstanceStart,
// and prints how many microseconds passed until the guest's first byte came out.
// Usage: instance MONITOR KERNEL RUNS PAUSE_US [total]
// With `total`, the time counts from before the monitor is launched.
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e6 + t.tv_nsec / 1e3; }
static int cmp(const void *a, const void *b) { double d = *(double *)a - *(double *)b; return (d > 0) - (d < 0); }
static int put(int s, const char *path, const char *body, int wait) {
  char b[2048]; int n = snprintf(b, sizeof b, "PUT %s HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: %zu\r\n\r\n%s", path, strlen(body), body);
  write(s, b, n); if (!wait) return 1;
  n = read(s, b, sizeof b - 1); b[n > 0 ? n : 0] = 0; if (!strstr(b, " 204")) { fprintf(stderr, "error: %s\n", b); return 0; } return 1;
}
int main(int argc, char **argv) {
  const char *vmm = argv[1], *kernel = argv[2]; int runs = atoi(argv[3]), pause_us = atoi(argv[4]), good = 0;
  double *took = malloc(runs * sizeof *took);
  for (int i = 0; i < runs; i++) {
    int out[2]; if (pipe(out)) return 1;
    unlink("/tmp/s");
    double start = now();
    pid_t pid = fork();
    if (!pid) {
      int null = open("/dev/null", O_RDWR); dup2(null, 0); dup2(out[1], 1); dup2(null, 2); close(out[0]); close(out[1]);
      execlp(vmm, vmm, "--api-sock", "/tmp/s", (char *)0); _exit(127);
    }
    close(out[1]);
    struct sockaddr_un at = {AF_UNIX, "/tmp/s"}; int s = socket(AF_UNIX, SOCK_STREAM, 0);
    for (int k = 0; k < 20000 && connect(s, (void *)&at, sizeof at); k++) usleep(50);
    char body[512];
    snprintf(body, sizeof body, "{\"kernel_image_path\":\"%s\",\"boot_args\":\"console=ttyS0 quiet\"}", kernel);
    int ok = put(s, "/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":128}", 1) && put(s, "/boot-source", body, 1);
    if (pause_us) usleep(pause_us);
    if (argc < 6) start = now();
    put(s, "/actions", "{\"action_type\":\"InstanceStart\"}", 0);
    struct pollfd f = {out[0], POLLIN, 0}; char b[4096]; ssize_t n;
    while (ok && poll(&f, 1, 3000) == 1 && (n = read(out[0], b, sizeof b)) > 0) if (memchr(b, 1, n)) { took[good++] = now() - start; break; }
    kill(pid, 9); waitpid(pid, 0, 0); close(out[0]); close(s);
  }
  qsort(took, good, sizeof *took, cmp);
  if (good) printf("min %.0f median %.0f p95 %.0f us, ", took[0], took[good / 2], took[good * 95 / 100]);
  printf("%d of %d runs ok\n", good, runs);
}
