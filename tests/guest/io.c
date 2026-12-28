// The programs behind tests/bench-io.sh.
//
//   io guest [NAME...]  measures the machine from inside: all of it, or what
//                       starts with a NAME
//   io host VSOCK       answers a guest's packets, streams and wishes
//
// The guest prints "io NAME UNIT VALUE [P95]" for each measure: the median and
// 95th percentile of single operations, or one rate.
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/aio_abi.h>
#include <linux/fs.h>
#include <linux/vm_sockets.h>
#include <netinet/ip_icmp.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/uio.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

enum { MAX = 1 << 19, DEPTH = 32, PAGE = 4096, MIB = 1 << 20 };
enum { WARM_US = 50000, TIMED_US = 500000 };
enum { ECHO_PORT = 52, CALL_PORT = 53, GUEST_PORT = 70, WISH_PORT = 5000, SINK_PORT = 5001 };
#define HOST "172.16.0.1"

static char **names;
static int wanted(const char *measure) {
  for (char **n = names; *n; n++) if (!strncmp(*n, measure, strlen(*n))) return 1;
  return !*names;
}

static double took[MAX];
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e6 + t.tv_nsec / 1e3; }
static int by_size(const void *a, const void *b) { double d = *(double *)a - *(double *)b; return (d > 0) - (d < 0); }

static void die(const char *what) { perror(what); _exit(1); }
static void need(int ok, const char *what) { if (!ok) die(what); }

static void latency(FILE *out, const char *name, int n) {
  qsort(took, n, sizeof *took, by_size);
  fprintf(out, "io %s us %.2f %.2f\n", name, took[n / 2], took[n * 95L / 100]);
  fflush(out);
}
static void rate(const char *name, const char *unit, double value) { printf("io %s %s %.0f\n", name, unit, value); }

// Times `each` until TIMED_US have passed, after an untimed warm-up.
static void sample(const char *name, void (*each)(void)) {
  if (!wanted(name)) return;
  for (double end = now() + WARM_US; now() < end;) each();
  int n = 0;
  for (double a = now(), end = a + TIMED_US; a < end && n < MAX;) {
    each();
    double b = now();
    took[n++] = b - a;
    a = b;
  }
  latency(stdout, name, n);
}

// ---- Disk: O_DIRECT, so that each request reaches the device.

static int disk;
static char *pages;
static unsigned long long disk_size, at;
static unsigned seed = 1;

static unsigned long long anywhere(void) {
  seed = seed * 1664525 + 1013904223;
  return (unsigned long long)(seed >> 4) % (disk_size / PAGE) * PAGE;
}
static void read_page(void) { need(pread(disk, pages, PAGE, anywhere()) == PAGE, "read"); }
static void write_page(void) { need(pwrite(disk, pages, PAGE, anywhere()) == PAGE, "write"); }
static void read_mib(void) {
  if (at + MIB > disk_size) at = 0;
  need(pread(disk, pages, MIB, at) == MIB, "read");
  at += MIB;
}

// The same into 256 pages that aren't neighbours, like a page cache's.
static struct iovec scattered[256];
static void read_mib_scattered(void) {
  if (at + MIB > disk_size) at = 0;
  need(preadv(disk, scattered, 256, at) == MIB, "read");
  at += MIB;
}

static void deep(const char *name, int opcode) {
  if (!wanted(name)) return;
  aio_context_t queue = 0;
  struct iocb jobs[DEPTH] = {0}, *job[DEPTH];
  struct io_event done[DEPTH];
  need(!syscall(SYS_io_setup, DEPTH, &queue), "io_setup");
  int ready = DEPTH;
  long finished = 0;
  for (int i = 0; i < DEPTH; i++) {
    jobs[i] = (struct iocb){.aio_lio_opcode = opcode, .aio_fildes = disk, .aio_buf = (unsigned long)(pages + i * PAGE), .aio_nbytes = PAGE};
    job[i] = &jobs[i];
  }
  double start = now(), end = start + WARM_US + TIMED_US;
  int warm = 0;
  while (now() < end) {
    if (!warm && now() > start + WARM_US) { warm = 1; start = now(); finished = 0; end = start + TIMED_US; }
    for (int i = 0; i < ready; i++) job[i]->aio_offset = anywhere();
    for (int sent = 0, n; sent < ready; sent += n) need((n = syscall(SYS_io_submit, queue, ready - sent, job + sent)) > 0, "io_submit");
    ready = syscall(SYS_io_getevents, queue, 1, DEPTH, done, 0);
    need(ready > 0, "io_getevents");
    for (int i = 0; i < ready; i++) {
      need(done[i].res == PAGE, "request");
      job[i] = (struct iocb *)done[i].obj;
    }
    finished += ready;
  }
  rate(name, "iops", finished / (now() - start) * 1e6);
  syscall(SYS_io_destroy, queue);
}

static void disks(void) {
  disk = open("/dev/vda", O_RDWR | O_DIRECT);
  need(disk >= 0 && !ioctl(disk, BLKGETSIZE64, &disk_size), "/dev/vda");
  // One huge page, so that how scattered memory is never depends on luck.
  need(!posix_memalign((void **)&pages, 2 * MIB, 2 * MIB), "memory");
  memset(pages, 'x', 2 * MIB);
  need(!madvise(pages, 2 * MIB, 25), "MADV_COLLAPSE");
  for (int i = 0; i < 256; i++) scattered[i] = (struct iovec){pages + i * 97 % 256 * PAGE, PAGE};
  sample("disk-read-4k", read_page);
  sample("disk-write-4k", write_page);
  deep("disk-read-4k-q32", IOCB_CMD_PREAD);
  deep("disk-write-4k-q32", IOCB_CMD_PWRITE);
  sample("disk-read-1m", read_mib);
  sample("disk-read-1m-scattered", read_mib_scattered);
  close(disk);
}

// ---- Vsock

static int stream;
static char message[64];

static void full(int fd, int writes) {
  for (size_t n = 0; n < sizeof message;) {
    ssize_t k = writes ? write(fd, message + n, sizeof message - n) : read(fd, message + n, sizeof message - n);
    need(k > 0, "stream");
    n += k;
  }
}
static void ping_stream(void) { full(stream, 1); full(stream, 0); }

static int dial(int port) {
  struct sockaddr_vm to = {.svm_family = AF_VSOCK, .svm_cid = VMADDR_CID_HOST, .svm_port = port};
  int fd = socket(AF_VSOCK, SOCK_STREAM, 0);
  need(!connect(fd, (void *)&to, sizeof to), "vsock connect");
  return fd;
}
static void connect_once(void) {
  stream = dial(ECHO_PORT);
  ping_stream();
  close(stream);
}

static void echo(int listener) {
  char buffer[4096];
  for (int fd; (fd = accept(listener, 0, 0)) >= 0; close(fd))
    for (ssize_t n; (n = read(fd, buffer, sizeof buffer)) > 0;) need(write(fd, buffer, n) == n, "echo");
}
static void *guest_echo(void *_) {
  struct sockaddr_vm here = {.svm_family = AF_VSOCK, .svm_cid = VMADDR_CID_ANY, .svm_port = GUEST_PORT};
  int fd = socket(AF_VSOCK, SOCK_STREAM, 0);
  need(!bind(fd, (void *)&here, sizeof here) && !listen(fd, 128), "vsock listen");
  echo(fd);
  return _;
}

static void first_pings(void) {
  if (!wanted("vsock-first-ping")) return;
  for (int i = 0; i < 20; i++) {
    usleep(5000);
    stream = dial(ECHO_PORT);
    usleep(5000);
    double a = now();
    ping_stream();
    took[i] = now() - a;
    close(stream);
  }
  latency(stdout, "vsock-first-ping", 20);
}

// The host connects to us, and tells us how that went.
static void answer_calls(void) {
  if (!wanted("vsock-connect-in")) return;
  pthread_t server;
  pthread_create(&server, 0, guest_echo, 0);
  usleep(10000);
  char line[128];
  ssize_t n = read(dial(CALL_PORT), line, sizeof line);
  need(n > 0, "host's result");
  write(1, line, n);
}

static void vsocks(void) {
  first_pings();
  stream = dial(ECHO_PORT);
  sample("vsock-ping", ping_stream);
  close(stream);
  sample("vsock-connect", connect_once);
  answer_calls();
}

// ---- Network

static struct sockaddr_in peer(int port) { return (struct sockaddr_in){.sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = inet_addr(HOST)}; }

static int icmp;
static void ping_host(void) {
  static unsigned short turn;
  struct { struct icmphdr h; char data[56]; } out = {.h = {.type = ICMP_ECHO, .un.echo = {.id = 7, .sequence = ++turn}}};
  unsigned sum = 0;
  for (unsigned i = 0; i < sizeof out / 2; i++) sum += ((unsigned short *)&out)[i];
  sum = (sum >> 16) + (sum & 0xffff);
  out.h.checksum = ~(sum + (sum >> 16));
  need(send(icmp, &out, sizeof out, 0) == sizeof out, "ping");
  for (char in[128];;) {
    need(recv(icmp, in, sizeof in, 0) > 0, "pong");
    struct icmphdr *h = (void *)(in + 20);
    if (h->type == ICMP_ECHOREPLY && h->un.echo.sequence == turn) return;
  }
}

static long count(const char *path) {
  FILE *f = fopen(path, "r");
  long n = -1;
  need(f && fscanf(f, "%ld", &n) == 1, path);
  fclose(f);
  return n;
}

// Sends the smallest frames Ethernet has for `us` microseconds.
static void flood(int fd, struct sockaddr_in to, double us) {
  char data[18] = {0};
  for (double end = now() + us; now() < end;)
    for (int i = 0; i < 32; i++) sendto(fd, data, sizeof data, 0, (void *)&to, sizeof to);
}

static int sink(void) {
  struct sockaddr_in here = {.sin_family = AF_INET, .sin_port = htons(SINK_PORT)};
  int fd = socket(AF_INET, SOCK_DGRAM, 0);
  need(!bind(fd, (void *)&here, sizeof here), "sink");
  return fd;
}

static int wish;
static const char *received = "/sys/class/net/eth0/statistics/rx_packets";
static long ask_count(void) {
  long n;
  need(write(wish, "count", 5) == 5 && read(wish, &n, sizeof n) == sizeof n, "count");
  return n;
}

// Both rates count frames that crossed the interface. Nobody reads them.
static void send_frames(int fd) {
  if (!wanted("net-send")) return;
  long before = ask_count();
  double start = now();
  flood(fd, peer(SINK_PORT), TIMED_US);
  long after = ask_count();
  rate("net-send", "frames/s", (after - before) / (now() - start) * 1e6);
}
static void receive_frames(void) {
  if (!wanted("net-receive")) return;
  need(write(wish, "flood", 5) == 5, "flood");
  usleep(WARM_US);
  long before = count(received);
  double start = now();
  usleep(TIMED_US);
  long after = count(received);
  rate("net-receive", "frames/s", (after - before) / (now() - start) * 1e6);
}

static void nets(void) {
  struct sockaddr_in to = peer(0);
  struct timeval patience = {2, 0};
  icmp = socket(AF_INET, SOCK_RAW, IPPROTO_ICMP);
  need(!connect(icmp, (void *)&to, sizeof to), "icmp");
  setsockopt(icmp, SOL_SOCKET, SO_RCVTIMEO, &patience, sizeof patience);
  sample("net-ping", ping_host);
  close(icmp);
  wish = socket(AF_INET, SOCK_DGRAM, 0);
  to = peer(WISH_PORT);
  need(!connect(wish, (void *)&to, sizeof to), "wish");
  setsockopt(wish, SOL_SOCKET, SO_RCVTIMEO, &patience, sizeof patience);
  int fd = sink();
  send_frames(fd);
  receive_frames();
}

// ---- Exits

static volatile unsigned *reg;
static void load(void) { (void)*reg; }
static void store(void) { *reg = 0; }

// The first virtio device, and a register that KVM answers: one of the interrupt
// controller's, wherever that is.
#ifdef __x86_64__
enum { VIRTIO = 0xc0001000, CONTROLLER = 0xfec00000, IN_KERNEL = 0 };
#else
enum { VIRTIO = 0x40004000, CONTROLLER = 0x3fff0000, IN_KERNEL = 4 };
#endif

static void exits(void) {
  int mem = open("/dev/mem", O_RDWR | O_SYNC);
  unsigned char *virtio = mmap(0, PAGE, PROT_READ | PROT_WRITE, MAP_SHARED, mem, VIRTIO);
  unsigned char *gic = mmap(0, PAGE, PROT_READ, MAP_SHARED, mem, CONTROLLER);
  need(virtio != MAP_FAILED && gic != MAP_FAILED, "/dev/mem");
  // The first virtio device's magic number.
  reg = (void *)virtio;
  if (*reg != 0x74726976) { puts("io wrong register"); _exit(1); }
  sample("exit-load", load);
  // Its queue selector, which means nothing to a running device.
  reg = (void *)(virtio + 0x30);
  sample("exit-store", store);
  // A register of the interrupt controller, which KVM answers.
  reg = (void *)(gic + IN_KERNEL);
  sample("exit-kernel", load);
}

// ---- Host

static void *serve_echo(void *listener) { echo(*(int *)listener); return 0; }

static int unix_socket(const char *base, int port, int listens) {
  struct sockaddr_un a = {.sun_family = AF_UNIX};
  snprintf(a.sun_path, sizeof a.sun_path, port ? "%s_%d" : "%s", base, port);
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (listens) { unlink(a.sun_path); need(!bind(fd, (void *)&a, sizeof a) && !listen(fd, 128), a.sun_path); }
  else need(!connect(fd, (void *)&a, sizeof a), a.sun_path);
  return fd;
}

static const char *vsock_path;
static void call_guest(void) {
  stream = unix_socket(vsock_path, 0, 0);
  char line[32], c = 0;
  dprintf(stream, "CONNECT %d\n", GUEST_PORT);
  for (unsigned i = 0; i < sizeof line && c != '\n'; i++) { need(read(stream, &c, 1) == 1, "accept"); line[i] = c; }
  need(!memcmp(line, "OK ", 3), "CONNECT");
  ping_stream();
  close(stream);
}
static void *serve_calls(void *listener) {
  for (int fd; (fd = accept(*(int *)listener, 0, 0)) >= 0; close(fd)) {
    int n = 0;
    for (double end = now() + WARM_US; now() < end;) call_guest();
    for (double a = now(), end = a + TIMED_US; a < end; a = now()) { call_guest(); took[n++] = now() - a; }
    FILE *out = fdopen(dup(fd), "w");
    latency(out, "vsock-connect-in", n);
    fclose(out);
  }
  return 0;
}

static int host(const char *path) {
  vsock_path = path;
  int echoes = unix_socket(path, ECHO_PORT, 1), calls = unix_socket(path, CALL_PORT, 1);
  pthread_t t;
  pthread_create(&t, 0, serve_echo, &echoes);
  pthread_create(&t, 0, serve_calls, &calls);
  sink();
  int fd = socket(AF_INET, SOCK_DGRAM, 0);
  struct sockaddr_in here = {.sin_family = AF_INET, .sin_port = htons(WISH_PORT)}, from;
  need(!bind(fd, (void *)&here, sizeof here), "wishes");
  char wish[16];
  for (socklen_t len;;) {
    len = sizeof from;
    if (recvfrom(fd, wish, sizeof wish, 0, (void *)&from, &len) < 5) continue;
    if (wish[0] == 'c') {
      long n = count("/sys/class/net/tap0/statistics/rx_packets");
      sendto(fd, &n, sizeof n, 0, (void *)&from, len);
    } else {
      from.sin_port = htons(SINK_PORT);
      flood(fd, from, WARM_US + TIMED_US + 50000);
    }
  }
}

int main(int argc, char **argv) {
  signal(SIGPIPE, SIG_IGN);
  setvbuf(stdout, 0, _IOLBF, 0);
  if (argc == 3 && !strcmp(argv[1], "host")) return host(argv[2]);
  names = argv + 2;
  static const struct { const char *name; void (*run)(void); } all[] = {{"disk", disks}, {"vsock", vsocks}, {"net", nets}, {"exit", exits}};
  for (unsigned i = 0; i < sizeof all / sizeof *all; i++) {
    int runs = !*names;
    for (char **n = names; *n; n++) runs |= !strncmp(*n, all[i].name, strlen(all[i].name));
    if (runs) all[i].run();
  }
  return 0;
}
