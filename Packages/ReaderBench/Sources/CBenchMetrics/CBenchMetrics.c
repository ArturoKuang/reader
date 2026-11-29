#include "CBenchMetrics.h"

#include <mach/mach.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdatomic.h>
#include <stddef.h>
#include <sys/resource.h>

// Darwin libsystem_malloc hook symbol used by Apple's own MallocStackLogging/Instruments.
typedef void (rb_malloc_logger_t)(
    uint32_t type,
    uintptr_t arg1,
    uintptr_t arg2,
    uintptr_t arg3,
    uintptr_t result,
    uint32_t num_hot_frames_to_skip
);

extern rb_malloc_logger_t *malloc_logger;

static _Atomic bool g_tracking_active = false;
static _Atomic uint64_t g_alloc_count = 0;
static _Atomic uint64_t g_alloc_bytes = 0;
static rb_malloc_logger_t *g_prev_logger = NULL;
static pthread_mutex_t g_logger_lock = PTHREAD_MUTEX_INITIALIZER;

static void rb_malloc_logger_callback(
    uint32_t type,
    uintptr_t arg1,
    uintptr_t arg2,
    uintptr_t arg3,
    uintptr_t result,
    uint32_t num_hot_frames_to_skip
) {
    if (atomic_load_explicit(&g_tracking_active, memory_order_relaxed)) {
        // MALLOC_LOG_TYPE_ALLOCATE = 2, MALLOC_LOG_TYPE_DEALLOCATE = 4.
        // realloc sets both bits (6) with new size in arg3; malloc/calloc pass size in arg2.
        if ((type & 0x2u) != 0 && result != 0) {
            atomic_fetch_add_explicit(&g_alloc_count, 1, memory_order_relaxed);
            uint64_t bytes = ((type & 0x4u) != 0) ? (uint64_t)arg3 : (uint64_t)arg2;
            atomic_fetch_add_explicit(&g_alloc_bytes, bytes, memory_order_relaxed);
        }
    }
    if (g_prev_logger != NULL) {
        g_prev_logger(type, arg1, arg2, arg3, result, num_hot_frames_to_skip);
    }
}

void rb_malloc_tracking_begin(void) {
    pthread_mutex_lock(&g_logger_lock);
    atomic_store_explicit(&g_alloc_count, 0, memory_order_relaxed);
    atomic_store_explicit(&g_alloc_bytes, 0, memory_order_relaxed);
    if (malloc_logger != rb_malloc_logger_callback) {
        g_prev_logger = malloc_logger;
        malloc_logger = rb_malloc_logger_callback;
    }
    atomic_store_explicit(&g_tracking_active, true, memory_order_release);
    pthread_mutex_unlock(&g_logger_lock);
}

rb_alloc_stats_t rb_malloc_tracking_end(void) {
    pthread_mutex_lock(&g_logger_lock);
    atomic_store_explicit(&g_tracking_active, false, memory_order_release);
    rb_alloc_stats_t out;
    out.allocation_count = atomic_load_explicit(&g_alloc_count, memory_order_acquire);
    out.allocated_bytes = atomic_load_explicit(&g_alloc_bytes, memory_order_acquire);
    if (malloc_logger == rb_malloc_logger_callback) {
        malloc_logger = g_prev_logger;
        g_prev_logger = NULL;
    }
    pthread_mutex_unlock(&g_logger_lock);
    return out;
}

uint64_t rb_phys_footprint_bytes(void) {
    task_vm_info_data_t vm_info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm_info, &count);
    if (kr != KERN_SUCCESS) {
        return 0;
    }
    return (uint64_t)vm_info.phys_footprint;
}

uint64_t rb_max_rss_bytes(void) {
    struct rusage usage;
    if (getrusage(RUSAGE_SELF, &usage) != 0) {
        return 0;
    }
    // On macOS/Darwin, ru_maxrss is reported in bytes.
    return (uint64_t)usage.ru_maxrss;
}

uint64_t rb_cpu_time_ns(void) {
    struct rusage usage;
    if (getrusage(RUSAGE_SELF, &usage) != 0) {
        return 0;
    }
    uint64_t user_ns = (uint64_t)usage.ru_utime.tv_sec * 1000000000ULL
                     + (uint64_t)usage.ru_utime.tv_usec * 1000ULL;
    uint64_t sys_ns  = (uint64_t)usage.ru_stime.tv_sec * 1000000000ULL
                     + (uint64_t)usage.ru_stime.tv_usec * 1000ULL;
    return user_ns + sys_ns;
}

void rb_malloc_pressure_relief(void) {
    malloc_zone_pressure_relief(NULL, 0);
}

rb_malloc_zone_stats_t rb_malloc_zone_stats(void) {
    malloc_statistics_t stats;
    malloc_zone_statistics(NULL, &stats);
    rb_malloc_zone_stats_t out;
    out.blocks_in_use = (uint64_t)stats.blocks_in_use;
    out.size_in_use = (uint64_t)stats.size_in_use;
    out.max_size_in_use = (uint64_t)stats.max_size_in_use;
    out.size_allocated = (uint64_t)stats.size_allocated;
    return out;
}

void rb_black_hole(const void *ptr) {
    __asm__ volatile("" : : "r"(ptr) : "memory");
}

void rb_promote_benchmark_thread(void) {
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
}
