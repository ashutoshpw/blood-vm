// The guest of tests/bench-restore.sh: as init, it waits for letters on the
// serial console, does what each asks for and answers with byte 1.
//   p: only answers
//   s: works like a small function: 800 runs of 2 or 3 pages scattered over 64
//      MiB of old data, reading two of three runs and changing the third
//   t: the same on other pages
//   w: changes 16 MiB of old data from one end to the other
//   f: writes to 256 MiB of memory that has been free since the boot
#include <fcntl.h>
#include <string.h>
#include <sys/mman.h>
#include <termios.h>
#include <unistd.h>

enum { PAGE = 4096, MIB = 1 << 20 };

static char *fresh(size_t size) { return mmap(0, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0); }

static unsigned long s;
static unsigned random_number(void) { s = s * 6364136223846793005 + 1442695040888963407; return s >> 33; }

int main(void) {
    int console = open("/dev/ttyS0", O_RDWR | O_NOCTTY);
    struct termios t;
    tcgetattr(console, &t);
    cfmakeraw(&t);
    tcsetattr(console, TCSANOW, &t);
    // A page of zeroes would look unused to the snapshot.
    char *old = fresh(64 * MIB), *run = fresh(16 * MIB), letter;
    volatile char sum = 0;  // Keeps the reads.
    for (int at = 0; at < 64 * MIB; at += 8) *(long *)(old + at) = at + 1;
    memset(run, 1, 16 * MIB);
    write(console, "\1", 1);
    while (read(console, &letter, 1) == 1) {
        s = letter;
        if (letter == 's' || letter == 't')
            for (int i = 0; i < 800; i++) {
                char *at = old + random_number() % (64 * MIB / PAGE - 3) * PAGE;
                for (int k = 0, pages = 2 + i % 2; k < pages; k++) if (i % 3) sum += at[k * PAGE]; else at[k * PAGE] = i;
            }
        if (letter == 'w') memset(run, 2, 16 * MIB);
        if (letter == 'f') memset(fresh(256 * MIB), 1, 256 * MIB);
        write(console, "\1", 1);
    }
}
