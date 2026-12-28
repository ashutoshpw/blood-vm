// Measures how long a busy guest (guest/busy.c) stands still while its VM is
// snapshotted, by the guest's own clock, and checks the snapshots.
// Usage: live RUNS MIB CONFIG_JSON DIR MONITOR...
// `MONITOR+ahead` copies the memory with PUT /snapshot/prepare first. As many
// more of those snapshots are compared with a full one of the same moment.
#include "client.h"

static char body[2048];
static const char *dir;

static void create(struct run *r, const char *type, const char *file) {
    snprintf(body, sizeof body, "{\"snapshot_type\":\"%s\",\"snapshot_path\":\"%s/state\",\"mem_file_path\":\"%s/%s\"}", type, dir, dir, file);
    done(r, "PUT", "/snapshot/create", body);
}

// The longest gap the guest told of.
static double gap;
static void find_gap(const char *text, long len) {
    static char line[64];
    static int n;
    for (long i = 0; i < len; i++) {
        if (text[i] != '\n') { if (n < 63) line[n++] = text[i]; continue; }
        line[n] = 0; n = 0;
        char *at = strstr(line, "gap ");
        if (at && atof(at + 4) > gap) gap = atof(at + 4);
    }
}

// Hears the guest for a while.
static void listen_for(struct run *r, int ms) {
    char text[4096];
    for (double until = now() + ms * 1e3; now() < until;) {
        struct pollfd w = {r->out, POLLIN, 0};
        if (poll(&w, 1, 1) != 1) continue;
        ssize_t n = read(r->out, text, sizeof text);
        need(n > 0, "the monitor ended");
        find_gap(text, n);
    }
}

// Pages that differ between two files of memory.
static long differ(const char *one, const char *other, int mib) {
    static char a[1 << 20], b[1 << 20];
    char path[256];
    long pages = 0;
    snprintf(path, sizeof path, "%s/%s", dir, one); int f = open(path, O_RDONLY);
    snprintf(path, sizeof path, "%s/%s", dir, other); int g = open(path, O_RDONLY);
    for (int i = 0; i < mib; i++) {
        need(read(f, a, sizeof a) == sizeof a && read(g, b, sizeof b) == sizeof b, "a short memory file");
        for (int k = 0; k < sizeof a; k += 4096) pages += memcmp(a + k, b + k, 4096) != 0;
    }
    close(f); close(g);
    return pages;
}

// Takes a snapshot, with the guest running again afterwards unless `stay`.
static void take(struct run *r, int ahead, int stay) {
    char path[256];
    snprintf(path, sizeof path, "%s/memory", dir); unlink(path);
    if (ahead) {
        snprintf(body, sizeof body, "{\"mem_file_path\":\"%s/memory\"}", dir);
        done(r, "PUT", "/snapshot/prepare", body);
    }
    done(r, "PATCH", "/vm", "{\"state\":\"Paused\"}");
    create(r, ahead ? "Diff" : "Full", "memory");
    if (!stay) done(r, "PATCH", "/vm", "{\"state\":\"Resumed\"}");
}

int main(int argc, char **argv) {
    int runs = atoi(argv[1]), mib = atoi(argv[2]);
    dir = argv[4];
    heard = find_gap;
    for (int m = 5; m < argc; m++) {
        char name[64];
        snprintf(name, sizeof name, "%s", argv[m]);
        char *plus = strstr(name, "+ahead");
        if (plus) *plus = 0;
        struct run r = launch(name);
        snprintf(body, sizeof body, "{\"vcpu_count\":1,\"mem_size_mib\":%d,\"track_dirty_pages\":true}", mib);
        done(&r, "PUT", "/machine-config", body);
        done(&r, "PUT", "/boot-source", argv[3]);
        done(&r, "PUT", "/actions", "{\"action_type\":\"InstanceStart\"}");
        await(&r, 0);
        listen_for(&r, 200);
        double *stood = calloc(runs, sizeof *stood), *took = calloc(runs, sizeof *took), first = 0;
        // The first one also begins the tracking, so it is told apart.
        for (int i = -1; i < runs; i++) {
            gap = 0;
            double start = now();
            take(&r, plus != 0, 0);
            double end = now() - start;
            listen_for(&r, 100);
            if (i < 0) first = gap; else { stood[i] = gap; took[i] = end; }
        }
        gap = 0; listen_for(&r, 300);
        qsort(stood, runs, sizeof *stood, by_size); qsort(took, runs, sizeof *took, by_size);
        printf("live %d MiB %s: longest standstill median %.1f ms (%.1f to %.1f), the first time %.1f, without snapshots %.1f; took %.0f ms", mib, argv[m],
            stood[runs / 2] / 1e3, stood[0] / 1e3, stood[runs - 1] / 1e3, first / 1e3, gap / 1e3, took[runs / 2] / 1e3);
        long wrong = 0, changed = 0;
        for (int i = 0; plus && i < runs; i++) {
            // What was there before, to see that the guest did change it meanwhile.
            done(&r, "PATCH", "/vm", "{\"state\":\"Paused\"}");
            create(&r, "Full", "before");
            done(&r, "PATCH", "/vm", "{\"state\":\"Resumed\"}");
            take(&r, 1, 1);
            create(&r, "Full", "full");
            wrong += differ("memory", "full", mib);
            changed += differ("before", "full", mib);
            done(&r, "PATCH", "/vm", "{\"state\":\"Resumed\"}");
        }
        if (plus) printf("; checked %d: %ld pages wrong of %ld changed meanwhile%s", runs, wrong, changed, wrong ? ", not ok" : "");
        printf("\n");
        end(r);
    }
}
