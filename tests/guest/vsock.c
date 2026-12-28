// Both ends of the vsock tests. The guest has no other AF_VSOCK program, and
// the nested KVM host no other AF_UNIX one.
//
//   vsock serve WHERE [COUNT]           echoes, for COUNT connections if given
//   vsock call WHERE BYTES COUNT [PORT] checks an echo of BYTES over COUNT
//                                       connections at once
//   vsock wait WHERE                    connects and lasts until the other end
//                                       closes or loses the connection
//
// WHERE is a vsock port, or the path of a Unix socket. With PORT, call first
// sends "CONNECT PORT" and tries again until the guest accepts.
#include <errno.h>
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
#ifdef __linux__
#include <linux/vm_sockets.h>
#endif

static char buffer[1 << 16];

static int fail(const char *what) {
  perror(what);
  return 1;
}

// Binds or connects a socket for WHERE, by which of the two calls is given.
static int open_socket(const char *where, int (*attach)(int, const struct sockaddr *, socklen_t)) {
  if (strchr(where, '/')) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    strncpy(a.sun_path, where, sizeof a.sun_path - 1);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    return attach(fd, (void *)&a, sizeof a) ? -1 : fd;
  }
#ifdef __linux__
  struct sockaddr_vm a = {.svm_family = AF_VSOCK, .svm_port = strtoul(where, 0, 10)};
  a.svm_cid = attach == connect ? VMADDR_CID_HOST : VMADDR_CID_ANY;
  int fd = socket(AF_VSOCK, SOCK_STREAM, 0);
  return attach(fd, (void *)&a, sizeof a) ? -1 : fd;
#else
  return -1;
#endif
}

static int serve(const char *where, int count) {
  int listener = open_socket(where, bind);
  if (listener < 0 || listen(listener, 128)) return fail(where);
  for (int i = 0; count == 0 || i < count; i++) {
    int fd = accept(listener, 0, 0);
    if (fd < 0) return fail("accept");
    if (fork() == 0) {
      ssize_t n;
      while ((n = read(fd, buffer, sizeof buffer)) > 0)
        for (ssize_t at = 0, w; at < n; at += w)
          if ((w = write(fd, buffer + at, n - at)) <= 0) _exit(1);
      _exit(n < 0);
    }
    close(fd);
  }
  int failed = 0, status;
  while (wait(&status) > 0) failed |= status;
  return failed != 0;
}

static unsigned char pattern(long at, int seed) { return (at * 2654435761u >> 13) + seed; }

static int check_echo(int fd, long bytes, int seed) {
  fcntl(fd, F_SETFL, O_NONBLOCK);
  for (long out = 0, in = 0; in < bytes;) {
    struct pollfd p = {fd, POLLIN | (out < bytes ? POLLOUT : 0)};
    if (poll(&p, 1, 10000) <= 0) return fprintf(stderr, "stuck: sent %ld, received %ld\n", out, in), 1;
    if (p.revents & POLLOUT) {
      long n = bytes - out < (long)sizeof buffer ? bytes - out : (long)sizeof buffer;
      for (long i = 0; i < n; i++) buffer[i] = pattern(out + i, seed);
      ssize_t w = write(fd, buffer, n);
      if (w < 0 && errno != EAGAIN) return fail("write");
      if (w > 0) out += w;
    }
    if (p.revents & (POLLIN | POLLHUP)) {
      ssize_t r = read(fd, buffer, sizeof buffer);
      if (r == 0) return fprintf(stderr, "ended after %ld bytes\n", in), 1;
      if (r < 0 && errno != EAGAIN) return fail("read");
      for (ssize_t i = 0; i < r; i++)
        if ((unsigned char)buffer[i] != pattern(in + i, seed)) return fprintf(stderr, "wrong byte at %ld\n", in + i), 1;
      if (r > 0) in += r;
    }
  }
  return 0;
}

// Reads "OK <port>\n", which must be all there is before we send something.
static int is_accepted(int fd) {
  char line[32] = "";
  for (size_t i = 0; i < sizeof line - 1 && !strchr(line, '\n'); i++)
    if (read(fd, line + i, 1) != 1) return 0;
  return !strncmp(line, "OK ", 3);
}

static int call(const char *where, long bytes, int count, const char *port) {
  for (int i = 0; i < count; i++) {
    if (fork()) continue;
    int fd = open_socket(where, connect);
    if (port) {
      for (int tries = 0; fd < 0 || dprintf(fd, "CONNECT %s\n", port) < 0 || !is_accepted(fd); tries++) {
        if (tries == 500) _exit(fail("never accepted"));
        close(fd);
        nanosleep(&(struct timespec){0, 20000000}, 0);
        fd = open_socket(where, connect);
      }
    }
    _exit(fd < 0 ? fail(where) : check_echo(fd, bytes, i));
  }
  int failed = 0, status;
  while (wait(&status) > 0) failed |= status;
  return failed != 0;
}

static int wait_for_end(const char *where) {
  int fd = open_socket(where, connect);
  if (fd < 0) return fail(where);
  puts("connected");
  fflush(stdout);
  ssize_t n = read(fd, buffer, sizeof buffer);
  return !(n == 0 || (n < 0 && errno == ECONNRESET));
}

int main(int argc, char **argv) {
  signal(SIGPIPE, SIG_IGN);
  if (argc >= 3 && !strcmp(argv[1], "serve")) return serve(argv[2], argc > 3 ? atoi(argv[3]) : 0);
  if (argc == 3 && !strcmp(argv[1], "wait")) return wait_for_end(argv[2]);
  if (argc >= 5 && !strcmp(argv[1], "call")) return call(argv[2], atol(argv[3]), atoi(argv[4]), argc > 5 ? argv[5] : 0);
  return 2;
}
