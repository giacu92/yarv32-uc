/* CoreMark port for Linux userspace: CLOCK_MONOTONIC timing. */
#include "coremark.h"
#include <time.h>
#if VALIDATION_RUN
volatile ee_s32 seed1_volatile = 0x3415;
volatile ee_s32 seed2_volatile = 0x3415;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PERFORMANCE_RUN
volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PROFILE_RUN
volatile ee_s32 seed1_volatile = 0x8;
volatile ee_s32 seed2_volatile = 0x8;
volatile ee_s32 seed3_volatile = 0x8;
#endif
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;
static struct timespec start_time_val, stop_time_val;
void start_time(void) { clock_gettime(CLOCK_MONOTONIC, &start_time_val); }
void stop_time(void) { clock_gettime(CLOCK_MONOTONIC, &stop_time_val); }
/* Elapsed time in microseconds: fits ee_u32 for runs up to ~71 minutes. */
CORE_TICKS get_time(void) {
    long long us = (long long)(stop_time_val.tv_sec - start_time_val.tv_sec) * 1000000LL
                 + (stop_time_val.tv_nsec - start_time_val.tv_nsec) / 1000;
    return (CORE_TICKS)us;
}
secs_ret time_in_secs(CORE_TICKS t) { return (secs_ret)t / 1000000.0; }
ee_u32 default_num_contexts = 1;
void portable_init(core_portable *p, int *argc, char *argv[]) { (void)argc; (void)argv; p->portable_id = 1; }
void portable_fini(core_portable *p) { p->portable_id = 0; }
