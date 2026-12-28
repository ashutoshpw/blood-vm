/* A page fault handler for tests: uffd_handler SOCKET MEMORY_FILE.
 * It is the peer Firecracker documents for `mem_backend` type `Uffd`: it gets
 * the userfaultfd and the memory layout over SOCKET, then copies pages in from
 * MEMORY_FILE as they are touched. Prints how many it served. */
#include <errno.h>
#include <fcntl.h>
#include <linux/userfaultfd.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static void need(int ok, const char *what) { if (!ok) { perror(what); exit(1); } }

int main(int argc, char **argv) {
    need(argc == 3, "usage: uffd_handler SOCKET MEMORY_FILE");
    int file = open(argv[2], O_RDONLY);
    struct stat st;
    need(file >= 0 && fstat(file, &st) == 0, argv[2]);
    char *memory = mmap(NULL, st.st_size, PROT_READ, MAP_PRIVATE, file, 0);
    need(memory != MAP_FAILED, "mmap");

    int listener = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un at = {.sun_family = AF_UNIX};
    strncpy(at.sun_path, argv[1], sizeof at.sun_path - 1);
    need(bind(listener, (void *)&at, sizeof at) == 0 && listen(listener, 1) == 0, "listen");
    int peer = accept(listener, NULL, NULL);

    char text[1024] = {0};
    char control[CMSG_SPACE(sizeof(int))];
    struct iovec body = {text, sizeof text - 1};
    struct msghdr message = {.msg_iov = &body, .msg_iovlen = 1, .msg_control = control, .msg_controllen = sizeof control};
    need(recvmsg(peer, &message, 0) > 0 && CMSG_FIRSTHDR(&message), "recvmsg");
    int uffd = *(int *)CMSG_DATA(CMSG_FIRSTHDR(&message));
    struct { unsigned long base, size, offset, page; } regions[4], *r;
    int count = 0;
    for (char *at = text; count < 4 && (at = strchr(at, '{')); at++, count++) {
        r = &regions[count];
        need(sscanf(at, "{\"base_host_virt_addr\":%lu,\"size\":%lu,\"offset\":%lu,\"page_size\":%lu", &r->base, &r->size, &r->offset, &r->page) == 4, text);
    }

    long served = 0;
    /* The kernel copies nothing while it has news of removed memory, as from a
     * balloon, that nobody read. So faults wait here until all is read. A page
     * that comes back gets its old contents, which its guest doesn't rely on. */
    unsigned long faults[64];
    int waiting = 0;
    struct pollfd wait[2] = {{uffd, POLLIN, 0}, {peer, POLLIN, 0}};
    while (poll(wait, 2, waiting ? 0 : -1) >= 0 && !wait[1].revents) {
        struct uffd_msg event;
        if (wait[0].revents && read(uffd, &event, sizeof event) == sizeof event && event.event == UFFD_EVENT_PAGEFAULT) {
            need(waiting < 64, "too many faults at once");
            faults[waiting++] = event.arg.pagefault.address;
        }
        for (int i = waiting; i-- > 0;) {
            unsigned long at = faults[i];
            for (r = regions; at < r->base || at - r->base >= r->size;) need(++r < regions + count, "a fault outside every region");
            unsigned long start = at & ~(r->page - 1);
            struct uffdio_copy copy = {.dst = start, .src = (unsigned long)memory + r->offset + (start - r->base), .len = r->page};
            if (ioctl(uffd, UFFDIO_COPY, &copy) == 0) served++;
            else if (errno == EAGAIN) continue;
            faults[i] = faults[--waiting];
        }
    }
    printf("uffd_handler: served %ld pages\n", served);
    return 0;
}
