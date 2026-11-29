#ifndef CBENCH_METRICS_H
#define CBENCH_METRICS_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint64_t allocation_count;
    uint64_t allocated_bytes;
} rb_alloc_stats_t;

typedef struct {
    uint64_t blocks_in_use;
    uint64_t size_in_use;
    uint64_t max_size_in_use;
    uint64_t size_allocated;
} rb_malloc_zone_stats_t;

/// Begins counting malloc/calloc/realloc allocations via libsystem_malloc's malloc_logger.
/// Intended only for a dedicated memory/allocation pass (never active during wall-time runs).
void rb_malloc_tracking_begin(void);

/// Ends counting and returns the allocations observed since rb_malloc_tracking_begin().
rb_alloc_stats_t rb_malloc_tracking_end(void);

/// Current process physical memory footprint in bytes (task_vm_info.phys_footprint).
uint64_t rb_phys_footprint_bytes(void);

/// High-water resident set size in bytes (rusage.ru_maxrss on Darwin).
uint64_t rb_max_rss_bytes(void);

/// Cumulative process CPU time (user + system) in nanoseconds via getrusage(RUSAGE_SELF).
uint64_t rb_cpu_time_ns(void);

/// Releases unused malloc zone pages back to the OS to keep per-benchmark footprint clean.
void rb_malloc_pressure_relief(void);

/// Reads aggregate malloc zone statistics for the process.
rb_malloc_zone_stats_t rb_malloc_zone_stats(void);

/// Prevents the compiler from optimizing away computed benchmark results.
void rb_black_hole(const void *ptr);

/// Promotes the current thread to QOS_CLASS_USER_INTERACTIVE so Apple Silicon
/// schedules benchmarks on Performance cores rather than Efficiency cores.
void rb_promote_benchmark_thread(void);

#ifdef __cplusplus
}
#endif

#endif
