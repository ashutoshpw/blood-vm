// Init of a guest that keeps changing its memory: fills MIB of it, prints byte 1,
// then writes to random pages among the first WINDOW MiB, RATE of them per
// millisecond, or as many as it can if RATE is negative. It never sleeps, and
// says "gap N" whenever it stood still for N microseconds, half a millisecond or more.
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static unsigned long s = 1;
static unsigned long number(void) { return s = s * 6364136223846793005 + 1442695040888963407, s >> 20; }
static long setting(const char *name) { const char *v = getenv(name); return v ? atol(v) : 0; }
static long now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000 + t.tv_nsec; }

int main(void) {
    long size = setting("MIB") << 20, window = setting("WINDOW") << 20, rate = setting("RATE");
    unsigned long *m = mmap(0, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    for (long i = 0; i < size / 8; i++) m[i] = number();
    write(1, "\001\n", 2);
    long last = now(), due = last;
    for (long left = 0;;) {
        if (rate < 0 || left > 0) { m[number() % (window / 8)] = number(); left--; }
        long at = now();
        if (at >= due) { left = rate; due = at + 1000000; }
        if (at - last >= 500000) {
            char text[32];
            write(1, text, sprintf(text, "gap %ld\n", (at - last) / 1000));
            at = now();
        }
        last = at;
    }
}
