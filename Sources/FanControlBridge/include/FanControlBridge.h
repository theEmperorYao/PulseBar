#ifndef PULSEBAR_FAN_CONTROL_BRIDGE_H
#define PULSEBAR_FAN_CONTROL_BRIDGE_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct PBFCConnection PBFCConnection;
typedef struct {
    double current_rpm, minimum_rpm, maximum_rpm, target_rpm;
    int32_t mode; /* 0 automatic, 1 manual, -1 unsupported/unknown */
    int32_t supports_control;
} PBFCFan;

typedef struct {
    int32_t step; /* 1 mode write, 2 mode verification, 3 target write, 4 target verification */
    int32_t mismatch;
    double requested, observed;
} PBFCReport;
PBFCReport pb_fc_last_report(PBFCConnection *connection);
int32_t pb_fc_normalize_mode(double raw);
PBFCConnection *pb_fc_open(int32_t *status);
void pb_fc_close(PBFCConnection *connection);
int32_t pb_fc_fan_count(PBFCConnection *connection, int32_t *count);
int32_t pb_fc_read_fan(PBFCConnection *connection, int32_t index, PBFCFan *fan);
/* ONLY called by authenticated helper operations, never by sampling/client startup. */
int32_t pb_fc_set_automatic(PBFCConnection *connection, int32_t index);
int32_t pb_fc_set_target(PBFCConnection *connection, int32_t index, double requested, double *effective);
double pb_fc_continuous_seconds(void);
int32_t pb_fc_own_executable_path(char *buffer, uint32_t size);
#ifdef __cplusplus
}
#endif
#endif
