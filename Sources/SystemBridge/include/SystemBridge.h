#ifndef PULSEBAR_SYSTEM_BRIDGE_H
#define PULSEBAR_SYSTEM_BRIDGE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct { uint32_t user, system, idle, nice; } PBCPUTicks;
typedef struct {
    uint64_t total, used, wired, compressed, cached, swap_used;
    uint64_t active, inactive, free_bytes, speculative, purgeable, app, swap_total;
    uint64_t pageins, pageouts, swapins, swapouts, compressions, decompressions;
    bool has_swap;
    int pressure_level;
} PBMemoryStats;
typedef struct {
    uint64_t received, sent;
    unsigned int index;
    char interface_name[32];
    char local_address[64];
} PBNetworkStats;
typedef struct { double percent; bool charging, on_ac; } PBBatteryStats;

size_t pb_read_cpu_ticks(PBCPUTicks *output, size_t capacity);
bool pb_read_memory(PBMemoryStats *output);
bool pb_refresh_network(PBNetworkStats *output);
bool pb_read_network(PBNetworkStats *output);
bool pb_read_battery(PBBatteryStats *output);
int pb_sysctl_int(const char *name);

// Read-only AppleSMC protocol. No write command is exposed.
typedef struct PB_SMCReader PB_SMCReader;
typedef struct {
    char data_type[5];
    uint32_t data_size;
    uint8_t bytes[32];
} PBSMCValue;
PB_SMCReader *pb_smc_create(int32_t *status);
void pb_smc_destroy(PB_SMCReader *reader);
int32_t pb_smc_read(PB_SMCReader *reader, const char *key, PBSMCValue *value);
int32_t pb_smc_key_at_index(PB_SMCReader *reader, uint32_t index, char *key);

// GPU statistics from one IOAccelerator registry service. Missing fields are explicit.
typedef struct {
    char device_name[128];
    double utilization, renderer_utilization, tiler_utilization;
    uint64_t device_memory_bytes, allocated_bytes;
    bool has_allocated;
    int32_t core_count;
    bool has_utilization, has_renderer_utilization, has_tiler_utilization;
    bool has_device_memory, has_core_count;
} PBGPUStats;
bool pb_read_gpu(PBGPUStats *output);

typedef struct PBMacmon PBMacmon;
PBMacmon *pulse_macmon_create(void);
char *pulse_macmon_read(PBMacmon *session, bool collect_clients);
void pulse_macmon_free(char *data);
void pulse_macmon_destroy(PBMacmon *session);

typedef struct PBDocker PBDocker;
PBDocker *pb_docker_open(const char *socket_path);
// Borrowed storage is valid until the next read or close. NULL id requests the list.
const char *pb_docker_read(PBDocker *session, const char *id, size_t *length);
void pb_docker_close(PBDocker *session);
#endif
