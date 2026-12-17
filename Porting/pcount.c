/* pcount: count hardware events of a command with perf_event_open(2),
   without the perf tool. User space only (works with
   perf_event_paranoid <= 2), the children of the command are counted.

     cc -O2 -o pcount Porting/pcount.c
     ./pcount [-r runs] [-q] [-n] -- command args...

   Prints the median of the runs (default 5) of: instructions, cycles,
   L1-icache misses, L1-dcache misses, iTLB misses, dTLB misses, wall
   seconds. The TLB misses are counted in a second run of the command,
   so that each run needs at most 4 counters. Events multiplexed by the
   kernel are scaled. With -q one tab separated line of the medians,
   else a table. -n discards the output of the command. Linux only. */

#define _GNU_SOURCE
#include <linux/perf_event.h>
#include <sys/syscall.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <sys/types.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>

#define CACHE(c, op, res) \
    ((c) | (PERF_COUNT_HW_CACHE_OP_##op << 8) \
         | (PERF_COUNT_HW_CACHE_RESULT_##res << 16))

static const struct {
    const char *name;
    uint32_t type;
    uint64_t config;
} events[] = {
    { "instructions", PERF_TYPE_HARDWARE, PERF_COUNT_HW_INSTRUCTIONS },
    { "cycles",       PERF_TYPE_HARDWARE, PERF_COUNT_HW_CPU_CYCLES },
    { "L1i-misses",   PERF_TYPE_HW_CACHE,
      CACHE(PERF_COUNT_HW_CACHE_L1I, READ, MISS) },
    { "L1d-misses",   PERF_TYPE_HW_CACHE,
      CACHE(PERF_COUNT_HW_CACHE_L1D, READ, MISS) },
    { "iTLB-misses",  PERF_TYPE_HW_CACHE,
      CACHE(PERF_COUNT_HW_CACHE_ITLB, READ, MISS) },
    { "dTLB-misses",  PERF_TYPE_HW_CACHE,
      CACHE(PERF_COUNT_HW_CACHE_DTLB, READ, MISS) },
};
#define NEV (sizeof(events) / sizeof(events[0]))
#define MAXRUNS 101
#define GROUP 4 /* the first group: instructions, cycles, L1 misses */

static int
cmp(const void *a, const void *b)
{
    const double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

static double
median(double *v, int n)
{
    qsort(v, n, sizeof(double), cmp);
    return n % 2 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2;
}

/* One run: returns the wall seconds, fills counts[NEV] (-1 if the event
   is not supported) */
static int discard;

static double
run(char **argv, double *counts, unsigned first, unsigned last)
{
    int fds[NEV];
    int go[2];
    unsigned i;
    pid_t pid;
    int status;
    char c;
    struct timespec t0, t1;

    if (pipe(go)) {
        perror("pipe");
        exit(2);
    }
    pid = fork();
    if (pid < 0) {
        perror("fork");
        exit(2);
    }
    if (!pid) { /* wait for the counters, then exec */
        close(go[1]);
        if (read(go[0], &c, 1) != 1)
            _exit(127);
        close(go[0]);
        if (discard) {
            const int fd = open("/dev/null", O_WRONLY);
            if (fd >= 0) {
                dup2(fd, 1);
                close(fd);
            }
        }
        execvp(argv[0], argv);
        perror(argv[0]);
        _exit(127);
    }
    close(go[0]);
    for (i = first; i < last; i++) {
        struct perf_event_attr a;
        memset(&a, 0, sizeof(a));
        a.size = sizeof(a);
        a.type = events[i].type;
        a.config = events[i].config;
        a.disabled = 1;
        a.enable_on_exec = 1;
        a.inherit = 1;
        a.exclude_kernel = 1;
        a.exclude_hv = 1;
        a.read_format = PERF_FORMAT_TOTAL_TIME_ENABLED
                      | PERF_FORMAT_TOTAL_TIME_RUNNING;
        fds[i] = (int)syscall(__NR_perf_event_open, &a, pid, -1, -1,
                              PERF_FLAG_FD_CLOEXEC);
    }
    clock_gettime(CLOCK_MONOTONIC, &t0);
    if (write(go[1], "x", 1) != 1) {
        perror("write");
        exit(2);
    }
    close(go[1]);
    if (waitpid(pid, &status, 0) < 0) {
        perror("waitpid");
        exit(2);
    }
    clock_gettime(CLOCK_MONOTONIC, &t1);
    if (!WIFEXITED(status) || WEXITSTATUS(status)) {
        fprintf(stderr, "pcount: %s failed with status 0x%x\n", argv[0],
                status);
        exit(1);
    }
    for (i = first; i < last; i++) {
        uint64_t v[3];
        counts[i] = -1;
        if (fds[i] < 0)
            continue;
        if (read(fds[i], v, sizeof(v)) == sizeof(v) && v[2])
            counts[i] = (double)v[0] * ((double)v[1] / (double)v[2]);
        close(fds[i]);
    }
    return (double)(t1.tv_sec - t0.tv_sec)
         + (double)(t1.tv_nsec - t0.tv_nsec) / 1e9;
}

int
main(int argc, char **argv)
{
    static double counts[NEV + 1][MAXRUNS];
    int runs = 5, quiet = 0, r;
    unsigned i;

    while (argc > 1 && argv[1][0] == '-') {
        if (!strcmp(argv[1], "--")) {
            argv++, argc--;
            break;
        }
        if (!strcmp(argv[1], "-q"))
            quiet = 1;
        else if (!strcmp(argv[1], "-n"))
            discard = 1;
        else if (!strcmp(argv[1], "-r") && argc > 2) {
            runs = atoi(argv[2]);
            argv++, argc--;
        }
        else {
            fprintf(stderr, "usage: pcount [-r runs] [-q] [-n] -- command...\n");
            return 2;
        }
        argv++, argc--;
    }
    if (argc < 2 || runs < 1 || runs > MAXRUNS) {
        fprintf(stderr, "usage: pcount [-r runs] [-q] [-n] -- command...\n");
        return 2;
    }
    for (r = 0; r < runs; r++) {
        double c[NEV];
        /* in two groups, which fit into the counters of the CPU without
           multiplexing, also with the NMI watchdog using one */
        counts[NEV][r] = run(argv + 1, c, 0, GROUP);
        (void)run(argv + 1, c, GROUP, NEV);
        for (i = 0; i < NEV; i++)
            counts[i][r] = c[i];
    }
    for (i = 0; i <= NEV; i++) {
        const double m = median(counts[i], runs);
        if (quiet)
            printf(i < NEV ? "%.0f\t" : "%.4f\n", m);
        else
            printf("%-14s %16.*f\n", i < NEV ? events[i].name : "seconds",
                   i < NEV ? 0 : 4, m);
    }
    return 0;
}
