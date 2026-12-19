// Passive sampler for a running TapChat. Does not alter window or pet state.
// clang -O2 Scripts/review-idle.c -o /tmp/review-idle && /tmp/review-idle "$(pgrep -x TapChat)" 30
#include <mach/mach_time.h>
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

static int number(const char *s) {
    char *end = NULL;
    long value = strtol(s, &end, 10);
    return !*end && value > 0 && value <= 1000000 ? (int)value : 0;
}

int main(int argc, char **argv) {
    int pid = argc == 3 ? number(argv[1]) : 0;
    int duration = argc == 3 ? number(argv[2]) : 0;
    char name[128] = {0};
    if (!pid || !duration || proc_name(pid, name, sizeof(name)) <= 0 || strcmp(name, "TapChat")) {
        fprintf(stderr, "Usage: review-idle tapchat_pid seconds\n");
        return 2;
    }
    struct rusage_info_v2 a = {0}, b = {0};
    // The process counters and mach_absolute_time use the same ticks.
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS) return 1;
    const double tick = (double)timebase.numer / timebase.denom / 1e9;
    uint64_t start = mach_absolute_time();
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&a)) { perror("initial reading"); return 1; }
    for (int left = duration; left > 0; ) {
        int step = left > 30 ? 30 : left;
        for (unsigned wait = step; wait; ) wait = sleep(wait);
        left -= step;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&b)) { perror("reading"); return 1; }
        if (a.ri_proc_start_abstime != b.ri_proc_start_abstime) return 1;
        double seconds = (mach_absolute_time() - start) * tick;
        double cpu = (b.ri_user_time - a.ri_user_time + b.ri_system_time - a.ri_system_time) * tick;
        printf("%.1fs cumulative CPU %.2f%% of one core, package idle wakeups/s %.2f, footprint %.1f -> %.1f MiB\n",
               seconds, cpu * 100 / seconds, (b.ri_pkg_idle_wkups - a.ri_pkg_idle_wkups) / seconds,
               a.ri_phys_footprint / 1048576., b.ri_phys_footprint / 1048576.);
        fflush(stdout);
    }
    return 0;
}
