// Compares how fast monitors restore a snapshot and how fast the restored guest
// works. Each monitor makes its own snapshot of a guest that has printed byte 1;
// then they take turns.
// Usage: restore RUNS MIB CONFIG_JSON LETTERS MONITOR...
// LETTERS are typed to the guest one by one, the first with the load, and each
// lasts until the guest prints byte 1. Without any, the load lasts that long.
// `MONITOR+list` gives the monitor the working set of an earlier restore, which
// did what the letters in LIST ask (default: the first of LETTERS).
// From the environment: DIR, where the files go (/tmp); COLD=1 empties the page
// cache before each load; PAUSED=MS resumes only MS after the load, and the
// first letter counts from there; CLONES=N adds what N idle clones use.
#include "client.h"

static const char *dir;
static char body[2048];

static void load(struct run r, const char *name, int list, int resume) {
    int n = snprintf(body, sizeof body, "{\"snapshot_path\":\"%s/%s.state\",\"mem_backend\":{\"backend_path\":\"%s/%s.memory\",\"backend_type\":\"File\"},\"resume_vm\":%s", dir, name, dir, name, resume ? "true" : "false");
    if (list) n += snprintf(body + n, sizeof body - n, ",\"working_set_path\":\"%s/%s.set\"", dir, name);
    snprintf(body + n, sizeof body - n, "}");
    ask(r.api, "PUT", "/snapshot/load", body);
}

// The kB behind a line of the process's memory summary.
static double memory_of(pid_t pid, const char *line) {
    char path[64], text[4096];
    snprintf(path, sizeof path, "/proc/%d/smaps_rollup", pid);
    int f = open(path, O_RDONLY);
    ssize_t n = read(f, text, sizeof text - 1);
    close(f);
    text[n > 0 ? n : 0] = 0;
    char *at = strstr(text, line);
    return at ? atof(at + strlen(line)) : -1;
}

struct tested { char name[64]; int list; };

static void snapshot(struct tested t, const char *config, int mib) {
    char file[256];
    struct run r = launch(t.name);
    snprintf(body, sizeof body, "{\"vcpu_count\":1,\"mem_size_mib\":%d}", mib);
    done(&r, "PUT", "/machine-config", body);
    done(&r, "PUT", "/boot-source", config);
    done(&r, "PUT", "/actions", "{\"action_type\":\"InstanceStart\"}");
    await(&r, 0);
    // Past the start-up work.
    for (double until = now() + 300e3; now() < until;) { struct pollfd w = {r.out, POLLIN, 0}; char text[4096]; if (poll(&w, 1, 10) == 1) need(read(r.out, text, sizeof text) > 0, "read"); }
    done(&r, "PATCH", "/vm", "{\"state\":\"Paused\"}");
    snprintf(file, sizeof file, "%s/%s.memory", dir, t.name);
    snprintf(body, sizeof body, "{\"snapshot_path\":\"%s/%s.state\",\"mem_file_path\":\"%s\"}", dir, t.name, file);
    enum { TIMES = 5 };
    double took[2][TIMES];
    // Into a new file, then over it.
    for (int i = 0; i < 2 * TIMES; i++) {
        if (i % 2 == 0) unlink(file);
        double start = now();
        done(&r, "PUT", "/snapshot/create", body);
        took[i % 2][i / 2] = now() - start;
    }
    for (int i = 0; i < 2; i++) qsort(took[i], TIMES, sizeof(double), by_size);
    end(r);
    sync();
    struct stat s;
    need(!stat(file, &s), "no memory file");
    printf("snapshot %d MiB %s: median %.1f ms (%.1f to %.1f), over an old one %.1f ms (%.1f to %.1f), %.1f MiB on disk\n", mib, t.name,
        took[0][TIMES / 2] / 1e3, took[0][0] / 1e3, took[0][TIMES - 1] / 1e3, took[1][TIMES / 2] / 1e3, took[1][0] / 1e3, took[1][TIMES - 1] / 1e3, s.st_blocks / 2048.0);
}

int main(int argc, char **argv) {
    int runs = atoi(argv[1]), mib = atoi(argv[2]), count = argc - 5, steps = strlen(argv[4]), paused = setting("PAUSED", 0);
    const char *letters = argv[4], *list = getenv("LIST");
    struct tested tested[16] = {0};
    dir = getenv("DIR") ? getenv("DIR") : "/tmp";
    for (int m = 0; m < count; m++) {
        struct tested *t = &tested[m];
        snprintf(t->name, sizeof t->name, "%s", argv[5 + m]);
        char *plus = strstr(t->name, "+list");
        if (plus) { *plus = 0; t->list = 1; }
        int made = 0;
        for (int k = 0; k < m; k++) made |= !strcmp(tested[k].name, t->name);
        if (!made) snapshot(*t, argv[3], mib);
        if (!t->list) continue;
        struct run r = launch(t->name);
        load(r, t->name, 0, 1);
        await(&r, 1);
        if (!steps) await(&r, 0);
        for (int k = 0; steps && k < (list ? strlen(list) : 1); k++) { r.printed = 0; write(r.in, (list ? list : letters) + k, 1); await(&r, 0); }
        snprintf(body, sizeof body, "{\"path\":\"%s/%s.set\"}", dir, t->name);
        done(&r, "PUT", "/snapshot/working-set", body);
        end(r);
    }
    // Per monitor: the answer, each step, then private memory.
    int kinds = 2 + (steps ? steps : 1);
    double *took = calloc(count * runs * kinds, sizeof *took);
#define TOOK(m, kind, i) took[((m) * kinds + (kind)) * runs + (i)]
    for (int i = 0; i < runs; i++)
        for (int k = 0; k < count; k++) {
            int m = (i + k) % count;  // Neither always goes first.
            struct run r = launch(tested[m].name);
            usleep(5000);
            if (setting("COLD", 0)) { sync(); int f = open("/proc/sys/vm/drop_caches", O_WRONLY); need(write(f, "3", 1) == 1, "drop_caches"); close(f); }
            double start = now();
            if (steps && !paused) write(r.in, letters, 1);
            load(r, tested[m].name, tested[m].list, !paused);
            await(&r, 1);
            TOOK(m, 0, i) = now() - start;
            if (paused) {
                usleep(paused * 1000);
                start = now();
                if (steps) write(r.in, letters, 1);
                done(&r, "PATCH", "/vm", "{\"state\":\"Resumed\"}");
            }
            await(&r, 0);
            TOOK(m, 1, i) = now() - start;
            for (int s = 1; s < steps; s++) {
                usleep(5000);
                r.printed = 0;
                start = now();
                write(r.in, letters + s, 1);
                await(&r, 0);
                TOOK(m, 1 + s, i) = now() - start;
            }
            TOOK(m, kinds - 1, i) = memory_of(r.pid, "Anonymous:");
            end(r);
        }
    for (int kind = 0; kind < kinds; kind++)
        for (int m = 0; m < count; m++) {
            double *t = &TOOK(m, kind, 0);
            char what[32] = "answer";
            if (kind == kinds - 1) strcpy(what, "private kB"); else if (kind) snprintf(what, sizeof what, "%s%.1s", steps ? "letter " : "output", steps ? letters + kind - 1 : "");
            qsort(t, runs, sizeof *t, by_size);
            printf("restore %d MiB %-10s %s: min %.0f median %.0f p95 %.0f%s, %d runs\n", mib, what, argv[5 + m], t[0], t[runs / 2], t[runs * 95 / 100], kind == kinds - 1 ? "" : " us", runs);
        }
    int clones = setting("CLONES", 0);
    for (int m = 0; clones && m < count; m++) {
        struct run r[64];
        double pss = 0, anonymous = 0;
        for (int i = 0; i < clones; i++) {
            r[i] = launch(tested[m].name);
            load(r[i], tested[m].name, tested[m].list, 1);
            await(&r[i], 1);
        }
        for (double until = now() + 1500e3; now() < until; usleep(1000)) for (int i = 0; i < clones; i++) {
            struct pollfd w = {r[i].out, POLLIN, 0};
            char text[4096];
            if (poll(&w, 1, 0) == 1) need(read(r[i].out, text, sizeof text) > 0, "a clone ended");
        }
        for (int i = 0; i < clones; i++) { pss += memory_of(r[i].pid, "Pss:"); anonymous += memory_of(r[i].pid, "Anonymous:"); }
        for (int i = 0; i < clones; i++) end(r[i]);
        printf("clones %d MiB %s: Pss %.0f kB, of it private %.0f kB, each of %d idle\n", mib, argv[5 + m], pss / clones, anonymous / clones, clones);
    }
}
