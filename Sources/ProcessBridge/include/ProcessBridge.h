#ifndef PULSEBAR_PROCESS_BRIDGE_H
#define PULSEBAR_PROCESS_BRIDGE_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int32_t pid;
    int32_t parent_pid;
    uint32_t uid;
    uint32_t status;
    uint32_t flags;
    uint64_t start_time_us;
    uint64_t cpu_time_ns;
    uint64_t resident_bytes;
    int has_task_info;
    int has_rusage, has_energy;
    uint64_t energy_nj;
    uint64_t footprint, disk_read, disk_written;
    int32_t threads, running_threads;
    char name[1024];
    char path[4096];
} PBProcessInfo;

/* Caller frees the returned array with pb_free_process_ids. */
int32_t *pb_copy_process_ids(size_t *count, int currentUserOnly);
void pb_free_process_ids(int32_t *pids);
typedef struct {
    uint16_t port;
    uint8_t udp;
    uint8_t loopback_family; /* 4 or 6 if localhost is usable, otherwise 0 */
} PBLocalBinding;

/* TCP listeners and unconnected UDP bindings owned by the calling user only. */
PBLocalBinding *pb_copy_local_bindings(int32_t pid, uint64_t start_us, uint32_t uid, size_t *count);
void pb_free_local_bindings(PBLocalBinding *bindings);
int pb_local_cwd(int32_t pid, uint64_t start_us, uint32_t uid, char *path, size_t capacity);
int pb_owns_local_port(int32_t pid, uint64_t start_us, uint32_t uid, uint16_t port);
int pb_sample_process(int32_t pid, PBProcessInfo *result, uint64_t start, uint32_t uid,
                      const char *name, const char *path, int usage);
int pb_read_process(int32_t pid, PBProcessInfo *result);
const char *pb_process_name(const PBProcessInfo *info);
const char *pb_process_path(const PBProcessInfo *info);
/* 0 permits user action. Nonzero reason codes are documented in ProcessController. */
int pb_process_restriction(const PBProcessInfo *info);
/* Sampling can share one ancestry snapshot instead of traversing the tree for every row. */
size_t pb_copy_ancestor_ids(int32_t *buffer, size_t capacity);
int pb_process_sample_restriction(const PBProcessInfo *info, const int32_t *ancestors, size_t count);
/* Rechecks identity, ownership, protection immediately before kill(). Returns errno on failure. */
int pb_signal_process(int32_t pid, uint64_t expected_start_us, uint32_t expected_uid, int signal_number, int *restriction);

#ifdef __cplusplus
}
#endif
#endif
