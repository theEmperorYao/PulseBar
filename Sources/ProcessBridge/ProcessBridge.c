#include "ProcessBridge.h"
#include <libproc.h>
#include <sys/resource.h>
#include <sys/proc.h>
#include <sys/proc_info.h>
#include <sys/types.h>
#include <signal.h>
#include <unistd.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

int32_t *pb_copy_process_ids(size_t *count, int currentUserOnly) {
    if (!count) return NULL;
    *count = 0;
    int bytes = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (bytes <= 0 || bytes > 16 * 1024 * 1024) return NULL;
    /* Allow room for processes created between sizing and enumeration. */
    size_t capacity = (size_t)bytes / sizeof(int32_t) + 256;
    int32_t *pids = calloc(capacity, sizeof(int32_t));
    if (!pids) return NULL;
    int received = proc_listpids(currentUserOnly ? PROC_UID_ONLY : PROC_ALL_PIDS,
                                currentUserOnly ? geteuid() : 0, pids, (int)(capacity * sizeof(int32_t)));
    if (received <= 0) { free(pids); return NULL; }
    *count = (size_t)received / sizeof(int32_t);
    return pids;
}

void pb_free_process_ids(int32_t *pids) { free(pids); }

static int pb_bsd_info(int32_t pid, struct proc_bsdinfo *info) {
    memset(info, 0, sizeof(*info));
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, info, (int)sizeof(*info)) == sizeof(*info);
}

int pb_read_process(int32_t pid, PBProcessInfo *result) {
    return pb_sample_process(pid, result, 0, 0, NULL, NULL, 1);
}

int pb_sample_process(int32_t pid, PBProcessInfo *result, uint64_t start, uint32_t uid,
                      const char *name, const char *path, int usageRequested) {
    if (!result || pid <= 0) return 0;
    memset(result, 0, sizeof(*result));
    struct proc_bsdinfo info;
    struct proc_taskallinfo all = {0};
    int combined = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &all, sizeof(all)) == sizeof(all);
    if (combined) info = all.pbsd;
    else if (!pb_bsd_info(pid, &info)) return 0;
    result->pid = pid;
    result->parent_pid = (int32_t)info.pbi_ppid;
    result->uid = info.pbi_uid;
    result->status = info.pbi_status;
    result->flags = info.pbi_flags;
    result->start_time_us = info.pbi_start_tvsec * 1000000ULL + info.pbi_start_tvusec;
    snprintf(result->name, sizeof(result->name), "%.*s", (int)sizeof(info.pbi_name), info.pbi_name);
    if (result->name[0] == '\0') {
        snprintf(result->name, sizeof(result->name), "%.*s", (int)sizeof(info.pbi_comm), info.pbi_comm);
    }
    int cached = start && result->start_time_us == start && uid == result->uid &&
                 path && name && strcmp(result->name, name) == 0;
    if (cached) strlcpy(result->path, path, sizeof(result->path));
    else if (proc_pidpath(pid, result->path, sizeof(result->path)) <= 0) result->path[0] = '\0';
    struct proc_taskinfo task = all.ptinfo;
    if (combined || proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, (int)sizeof(task)) == sizeof(task)) {
        result->cpu_time_ns = task.pti_total_user + task.pti_total_system;
        result->resident_bytes = task.pti_resident_size;
        result->threads = task.pti_threadnum;
        result->running_threads = task.pti_numrunning;
        result->has_task_info = 1;
        if (!usageRequested && combined && cached) return 1;
    }
    if (result->has_task_info && usageRequested) {
        struct rusage_info_v6 usage = {0};
        if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&usage) == 0) {
            result->has_energy = 1;
            result->energy_nj = usage.ri_energy_nj;
        }
        if (result->has_energy || proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&usage) == 0) {
            result->has_rusage = 1;
            result->footprint = usage.ri_phys_footprint;
            result->disk_read = usage.ri_diskio_bytesread;
            result->disk_written = usage.ri_diskio_byteswritten;
        }
    }
    /* Do not mix metadata and task counters if this PID was recycled during the reads. */
    struct proc_bsdinfo after;
    if (!pb_bsd_info(pid, &after) || after.pbi_start_tvsec != info.pbi_start_tvsec ||
        after.pbi_start_tvusec != info.pbi_start_tvusec || after.pbi_uid != info.pbi_uid) return 0;
    return 1;
}

const char *pb_process_name(const PBProcessInfo *info) { return info ? info->name : ""; }
const char *pb_process_path(const PBProcessInfo *info) { return info ? info->path : ""; }

size_t pb_copy_ancestor_ids(int32_t *buffer, size_t capacity) {
    if (!buffer || capacity == 0) return 0;
    size_t count = 0;
    int32_t ancestor = (int32_t)getpid();
    while (count < capacity && ancestor > 1) {
        buffer[count++] = ancestor;
        struct proc_bsdinfo info;
        if (!pb_bsd_info(ancestor, &info)) break;
        if ((int32_t)info.pbi_ppid == ancestor) break;
        ancestor = (int32_t)info.pbi_ppid;
    }
    return count;
}

static int pb_base_restriction(const PBProcessInfo *info) {
    if (!info || info->pid <= 1) return 1;
    if (info->uid != (uint32_t)geteuid()) return 2;
    if (info->pid == (int32_t)getpid()) return 3;
    if (info->status == SZOMB || (info->flags & PROC_FLAG_INEXIT)) return 5;
    if (info->flags & PROC_FLAG_SYSTEM) return 6;
    if (strncmp(info->path, "/System/Library/", 16) == 0 ||
        strncmp(info->path, "/usr/libexec/", 13) == 0 ||
        strncmp(info->path, "/usr/sbin/", 10) == 0 ||
        strncmp(info->path, "/sbin/", 6) == 0) return 6;
    /* Unknown executable identity is inspectable, but not actionable. */
    if (info->path[0] == '\0' || info->start_time_us == 0) return 7;
    return 0;
}

int pb_process_sample_restriction(const PBProcessInfo *info, const int32_t *ancestors, size_t count) {
    int reason = pb_base_restriction(info);
    if (reason) return reason;
    for (size_t i = 0; ancestors && i < count; ++i) {
        if (ancestors[i] == info->pid) return 4;
    }
    return 0;
}

int pb_process_restriction(const PBProcessInfo *info) {
    int32_t ancestors[128];
    size_t count = pb_copy_ancestor_ids(ancestors, 128);
    return pb_process_sample_restriction(info, ancestors, count);
}

int pb_signal_process(int32_t pid, uint64_t expected_start_us, uint32_t expected_uid,
                      int signal_number, int *restriction) {
    if (restriction) *restriction = 0;
    if (signal_number != SIGTERM && signal_number != SIGKILL) return EINVAL;
    PBProcessInfo info;
    if (!pb_read_process(pid, &info)) return ESRCH;
    if (info.start_time_us != expected_start_us || info.uid != expected_uid) return ESTALE;
    int reason = pb_process_restriction(&info);
    if (reason) {
        if (restriction) *restriction = reason;
        return EPERM;
    }
    /* A final minimal identity read immediately precedes the signal. macOS has no pidfd API. */
    struct proc_bsdinfo final;
    if (!pb_bsd_info(pid, &final)) return ESRCH;
    if (final.pbi_start_tvsec * 1000000ULL + final.pbi_start_tvusec != expected_start_us ||
        final.pbi_uid != expected_uid) return ESTALE;
    if (final.pbi_status == SZOMB || (final.pbi_flags & (PROC_FLAG_SYSTEM | PROC_FLAG_INEXIT))) return EPERM;
    if (kill(pid, signal_number) != 0) return errno;
    return 0;
}
