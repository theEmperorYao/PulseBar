/*
 * Narrow AppleSMC fan backend. Protocol/sequence reference:
 * Stats d3677f1abfeaf809d52c70f31d337f8161b9eaa1 / SMC/smc.swift.
 * MIT License
 * Copyright (c) 2019 Serhiy Mytrovtsiy
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
#include "FanControlBridge.h"
#include <IOKit/IOKitLib.h>
#include <mach/mach_time.h>
#include <mach-o/dyld.h>
#include <math.h>
#include <stddef.h>
#include <stdlib.h>
#include <stdio.h>
#include <unistd.h>
#include <string.h>

typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } Version;
typedef struct { uint16_t version, length; uint32_t cpu, gpu, memory; } Limits;
typedef struct { uint32_t size, type; uint8_t attributes; } Info;
typedef struct {
    uint32_t key; Version version; Limits limits; Info info;
    uint8_t result, status, command; uint32_t argument; uint8_t bytes[32];
} Message;
_Static_assert(sizeof(Message) == 80, "AppleSMC message size");
_Static_assert(offsetof(Message, result) == 40, "AppleSMC result offset");
_Static_assert(offsetof(Message, bytes) == 48, "AppleSMC payload offset");
struct PBFCConnection { io_connect_t port; PBFCReport report; };
PBFCReport pb_fc_last_report(PBFCConnection *c) { return c ? c->report : (PBFCReport){0}; }
static uint32_t code(const char key[4]) {
    return (uint32_t)(uint8_t)key[0] << 24 | (uint32_t)(uint8_t)key[1] << 16
        | (uint32_t)(uint8_t)key[2] << 8 | (uint32_t)(uint8_t)key[3];
}
static int32_t call(PBFCConnection *c, Message *in, Message *out) {
    if (!c || !c->port) return kIOReturnNotOpen;
    size_t size = sizeof(*out);
    kern_return_t error = IOConnectCallStructMethod(c->port, 2, in, sizeof(*in), out, &size);
    if (error) return error;
    if (size != sizeof(*out)) return kIOReturnUnderrun;
    if (out->result == 0x84) return kIOReturnNotFound;
    return out->result == 0 ? 0 : kIOReturnError;
}
static int32_t metadata(PBFCConnection *c, const char *key, Info *info) {
    Message in = {0}, out = {0}; in.key = code(key); in.command = 9;
    int32_t error = call(c, &in, &out);
    if (error) return error;
    if (!out.info.size || out.info.size > 32) return kIOReturnBadArgument;
    *info = out.info; return 0;
}
static int32_t read_bytes(PBFCConnection *c, const char *key, Info *info, uint8_t *bytes) {
    int32_t error = metadata(c, key, info); if (error) return error;
    Message in = {0}, out = {0}; in.key = code(key); in.info.size = info->size; in.command = 5;
    error = call(c, &in, &out); if (!error) memcpy(bytes, out.bytes, info->size);
    return error;
}
static int32_t number(PBFCConnection *c, const char *key, double *value) {
    Info info; uint8_t bytes[32] = {0}; int32_t error = read_bytes(c, key, &info, bytes);
    if (error) return error;
    if (info.type == code("flt ") && info.size == 4) { float f; memcpy(&f, bytes, 4); *value = f; }
    else if (info.type == code("fpe2") && info.size == 2) *value = ((uint16_t)bytes[0] << 8 | bytes[1]) / 4.0;
    else if (info.type == code("ui8 ") && info.size == 1) *value = bytes[0];
    else if (info.type == code("ui16") && info.size == 2) *value = (uint16_t)bytes[0] << 8 | bytes[1];
    else return kIOReturnUnsupported;
    return isfinite(*value) ? 0 : kIOReturnBadArgument;
}
static int32_t write_bytes(PBFCConnection *c, const char *key, Info info, const uint8_t *bytes) {
    Message in = {0}, out = {0}; in.key = code(key); in.info.size = info.size;
    in.command = 6; memcpy(in.bytes, bytes, info.size);
    // Retry only transient IOKit failures. Never retry a permission denial.
    for (int i = 0; ; i++) {
        out = (Message){0};
        int32_t result = call(c, &in, &out);
        if (i == 2 || (result != kIOReturnBusy && result != kIOReturnNotReady)) return result;
        usleep(50000);
    }
}
static int32_t fan_key(PBFCConnection *c, int32_t index, const char *suffix, char key[5]) {
    int32_t count = 0; int32_t error = pb_fc_fan_count(c, &count);
    if (error) return error;
    if (index < 0 || index >= count || index > 9) return kIOReturnBadArgument;
    snprintf(key, 5, "F%d%s", index, suffix); return 0;
}
// Stats FanMode.auto3 (pinned above). Normalize reads only, never send 3.
int32_t pb_fc_normalize_mode(double raw) {
    if (raw == 0 || raw == 3) return 0;
    return raw == 1 ? 1 : -1;
}
// SMC target readback can lag the write. Poll the target, never the tachometer.
// This bounded wait runs on the helper's serial queue, not the UI thread.
static int32_t verify_value(PBFCConnection *c, const char *key, double expected, int mode) {
    c->report = (PBFCReport){ .step = mode ? 2 : 4, .requested = expected };
    for (int i = 0; i < 9; i++) {
        if (i) usleep(50000);
        int32_t error = number(c, key, &c->report.observed);
        if (error) return error;
        if (mode ? pb_fc_normalize_mode(c->report.observed) == expected :
                   fabs(c->report.observed - expected) <= 1) return 0;
    }
    c->report.mismatch = 1;
    return kIOReturnError;
}
static int32_t write_mode(PBFCConnection *c, int32_t index, uint8_t mode) {
    char key[5]; int32_t error = fan_key(c, index, "Md", key); if (error) return error;
    Info info; error = metadata(c, key, &info); if (error) return error;
    if (info.type != code("ui8 ") || info.size != 1 || mode > 1) return kIOReturnUnsupported;
    c->report = (PBFCReport){ .step = 1, .requested = mode };
    uint8_t bytes[32] = {mode};
    error = write_bytes(c, key, info, bytes);
    return error ? error : verify_value(c, key, mode, 1);
}
PBFCConnection *pb_fc_open(int32_t *status) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) { if (status) *status = kIOReturnNotFound; return NULL; }
    PBFCConnection *c = calloc(1, sizeof(*c));
    if (!c) { IOObjectRelease(service); if (status) *status = kIOReturnNoMemory; return NULL; }
    int32_t result = IOServiceOpen(service, mach_task_self(), 0, &c->port); IOObjectRelease(service);
    if (status) *status = result;
    if (result) { free(c); return NULL; } return c;
}
void pb_fc_close(PBFCConnection *c) { if (c) { if (c->port) IOServiceClose(c->port); free(c); } }
int32_t pb_fc_fan_count(PBFCConnection *c, int32_t *count) {
    if (!count) return kIOReturnBadArgument;
    double value = 0; int32_t error = number(c, "FNum", &value); if (error) return error;
    if (value < 0 || value > 10 || floor(value) != value) return kIOReturnBadArgument;
    *count = (int32_t)value; return 0;
}
int32_t pb_fc_read_fan(PBFCConnection *c, int32_t index, PBFCFan *fan) {
    if (!fan) return kIOReturnBadArgument;
    memset(fan, 0, sizeof(*fan)); fan->mode = -1;
    char key[5]; int32_t error = fan_key(c, index, "Ac", key); if (error) return error;
    error = number(c, key, &fan->current_rpm); if (error) return error;
    if (fan->current_rpm < 0 || fan->current_rpm > 30000) return kIOReturnBadArgument;
    snprintf(key, 5, "F%dMn", index); if (number(c, key, &fan->minimum_rpm)) return 0;
    snprintf(key, 5, "F%dMx", index); if (number(c, key, &fan->maximum_rpm)) return 0;
    snprintf(key, 5, "F%dMd", index); Info mode_info;
    double mode = -1; if (metadata(c, key, &mode_info) || mode_info.type != code("ui8 ") || mode_info.size != 1 || number(c, key, &mode)) return 0;
    fan->mode = pb_fc_normalize_mode(mode);
    snprintf(key, 5, "F%dTg", index); Info target_info;
    if (metadata(c, key, &target_info) || !((target_info.type == code("flt ") && target_info.size == 4) || (target_info.type == code("fpe2") && target_info.size == 2)) || number(c, key, &fan->target_rpm)) return 0;
    fan->supports_control = fan->mode >= 0 && fan->minimum_rpm >= 0 && fan->maximum_rpm > 0
        && fan->maximum_rpm <= 30000 && fan->minimum_rpm <= fan->maximum_rpm;
    return 0;
}
int32_t pb_fc_set_automatic(PBFCConnection *c, int32_t index) {
    if (c) c->report = (PBFCReport){0};
    char key[5]; int32_t error = fan_key(c, index, "Md", key); if (error) return error;
    double mode = -1; error = number(c, key, &mode); if (error) return error;
    if (pb_fc_normalize_mode(mode) == 0) return 0; /* No needless write. */
    if (mode != 1) return kIOReturnUnsupported;
    return write_mode(c, index, 0);
}
int32_t pb_fc_set_target(PBFCConnection *c, int32_t index, double requested, double *effective) {
    if (c) c->report = (PBFCReport){0};
    if (!isfinite(requested) || requested <= 0 || !effective) return kIOReturnBadArgument;
    PBFCFan fan; int32_t error = pb_fc_read_fan(c, index, &fan); if (error) return error;
    if (!fan.supports_control) return kIOReturnUnsupported;
    double target = fmin(fan.maximum_rpm, fmax(fan.minimum_rpm, requested));
    char key[5]; snprintf(key, 5, "F%dTg", index); Info info;
    error = metadata(c, key, &info); if (error) return error;
    uint8_t bytes[32] = {0};
    if (info.type == code("flt ") && info.size == 4) { float f = (float)target; memcpy(bytes, &f, 4); }
    else if (info.type == code("fpe2") && info.size == 2 && target <= 16383.75) {
        uint16_t bits = (uint16_t)llround(target * 4); bytes[0] = bits >> 8; bytes[1] = bits & 255;
    } else return kIOReturnUnsupported;
    /* Per-fan mode first, then target, as in pinned Stats. No Ftst / FS! global writes. */
    /* The persisted lease manager owns recovery and must verify the expected
       mode/target before restoring; never reset a potentially foreign owner here. */
    if (fan.mode != 1) {
        error = write_mode(c, index, 1);
        if (error) return error;
    }
    c->report = (PBFCReport){ .step = 3, .requested = target };
    error = write_bytes(c, key, info, bytes);
    if (error) return error;
    error = verify_value(c, key, target, 0);
    if (!error) *effective = c->report.observed;
    return error;
}
double pb_fc_continuous_seconds(void) {
    mach_timebase_info_data_t info; mach_timebase_info(&info);
    return (double)mach_continuous_time() * info.numer / info.denom / 1000000000.0;
}
int32_t pb_fc_own_executable_path(char *buffer, uint32_t size) {
    char path[4096]; uint32_t capacity = sizeof(path);
    if (_NSGetExecutablePath(path, &capacity) != 0) return -1;
    char *canonical = realpath(path, NULL); if (!canonical) return -1;
    size_t length = strlen(canonical);
    if (length + 1 > size) { free(canonical); return -1; }
    memcpy(buffer, canonical, length + 1); free(canonical); return 0;
}
