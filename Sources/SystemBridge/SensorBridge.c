/*
 * Read-only AppleSMC reader. ABI layout/protocol references:
 * https://github.com/exelban/stats/blob/d3677f1abfeaf809d52c70f31d337f8161b9eaa1/SMC/smc.swift
 *
 * MIT License
 * Copyright (c) 2019 Serhiy Mytrovtsiy
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
#include "SystemBridge.h"
#include <IOKit/IOKitLib.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } SMCVersion;
typedef struct { uint16_t version, length; uint32_t cpu, gpu, memory; } SMCLimits;
typedef struct { uint32_t size, type; uint8_t attributes; } SMCInfo;
typedef struct {
    uint32_t key;
    SMCVersion version;
    SMCLimits limits;
    SMCInfo info;
    uint8_t result, status, command;
    uint32_t argument;
    uint8_t bytes[32];
} SMCMessage;
_Static_assert(sizeof(SMCMessage) == 80, "AppleSMC user client ABI requires 80-byte message");
_Static_assert(offsetof(SMCMessage, result) == 40, "SMC result offset");
_Static_assert(offsetof(SMCMessage, bytes) == 48, "SMC byte payload offset");

typedef struct { uint32_t key; SMCInfo info; bool valid; } SMCInfoCache;
struct PB_SMCReader { io_connect_t connection; SMCInfoCache cache[512]; size_t count; };

static uint32_t fourcc(const char *key) {
    return ((uint32_t)(uint8_t)key[0] << 24) | ((uint32_t)(uint8_t)key[1] << 16)
        | ((uint32_t)(uint8_t)key[2] << 8) | (uint32_t)(uint8_t)key[3];
}
static void fourcc_string(uint32_t value, char *output) {
    output[0] = (char)(value >> 24); output[1] = (char)(value >> 16);
    output[2] = (char)(value >> 8); output[3] = (char)value; output[4] = 0;
}
static kern_return_t smc_call(PB_SMCReader *reader, SMCMessage *input, SMCMessage *output) {
    if (!reader || !reader->connection) return kIOReturnNotOpen;
    size_t output_size = sizeof(*output);
    kern_return_t result = IOConnectCallStructMethod(reader->connection, 2, input, sizeof(*input), output, &output_size);
    if (result != kIOReturnSuccess) return result;
    if (output_size < sizeof(*output)) return kIOReturnUnderrun;
    if (output->result == 0x84) return kIOReturnNotFound;
    if (output->result != 0) return kIOReturnError;
    return kIOReturnSuccess;
}
PB_SMCReader *pb_smc_create(int32_t *status) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) { if (status) *status = kIOReturnNotFound; return NULL; }
    PB_SMCReader *reader = calloc(1, sizeof(*reader));
    if (!reader) { IOObjectRelease(service); if (status) *status = kIOReturnNoMemory; return NULL; }
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &reader->connection);
    IOObjectRelease(service);
    if (status) *status = result;
    if (result != kIOReturnSuccess) { free(reader); return NULL; }
    return reader;
}
void pb_smc_destroy(PB_SMCReader *reader) {
    if (!reader) return;
    if (reader->connection) IOServiceClose(reader->connection);
    free(reader);
}
int32_t pb_smc_read(PB_SMCReader *reader, const char *key, PBSMCValue *value) {
    if (!reader || !key || !value || strlen(key) != 4) return kIOReturnBadArgument;
    memset(value, 0, sizeof(*value));
    uint32_t code = fourcc(key);
    SMCInfo info = {0};
    bool cached = false;
    for (size_t i = 0; i < reader->count; i++) {
        if (reader->cache[i].key == code) {
            if (!reader->cache[i].valid) return kIOReturnNotFound;
            info = reader->cache[i].info; cached = true; break;
        }
    }
    if (!cached) {
        SMCMessage input = {0}, output = {0};
        input.key = code; input.command = 9; // Read metadata only.
        kern_return_t result = smc_call(reader, &input, &output);
        bool valid = result == kIOReturnSuccess && output.info.size > 0
            && output.info.size <= 32 && output.info.type != 0;
        // A busy/asleep user client is not evidence that a sensor key is absent.
        // Only a confirmed missing key may be negatively cached.
        if (reader->count < 512 && (valid || result == kIOReturnNotFound))
            reader->cache[reader->count++] = (SMCInfoCache){code, output.info, valid};
        if (!valid) return result == kIOReturnSuccess ? kIOReturnBadArgument : result;
        info = output.info;
    }
    SMCMessage input = {0}, output = {0};
    input.key = code; input.info.size = info.size; input.command = 5; // Read payload only.
    kern_return_t result = smc_call(reader, &input, &output);
    if (result != kIOReturnSuccess) return result;
    value->data_size = info.size;
    fourcc_string(info.type, value->data_type);
    memcpy(value->bytes, output.bytes, info.size);
    return kIOReturnSuccess;
}
int32_t pb_smc_key_at_index(PB_SMCReader *reader, uint32_t index, char *key) {
    if (!key) return kIOReturnBadArgument;
    key[0] = 0;
    SMCMessage input = {0}, output = {0};
    input.command = 8; input.argument = index; // Read key index only.
    kern_return_t result = smc_call(reader, &input, &output);
    if (result == kIOReturnSuccess) fourcc_string(output.key, key);
    return result;
}
