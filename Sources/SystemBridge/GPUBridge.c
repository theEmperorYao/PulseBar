#include "SystemBridge.h"
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <string.h>
#include <limits.h>

static bool gpu_dictionary_number(CFDictionaryRef dictionary, CFStringRef key, double *value) {
    CFTypeRef item = CFDictionaryGetValue(dictionary, key);
    return item && CFGetTypeID(item) == CFNumberGetTypeID()
        && CFNumberGetValue(item, kCFNumberDoubleType, value) && isfinite(*value);
}

static bool gpu_percentage(CFDictionaryRef dictionary, CFStringRef key, double *value) {
    if (!gpu_dictionary_number(dictionary, key, value)) return false;
    *value = fmin(100.0, fmax(0.0, *value));
    return true;
}

static bool gpu_dictionary_bytes(CFDictionaryRef dictionary, CFStringRef key, uint64_t *value) {
    CFTypeRef item = CFDictionaryGetValue(dictionary, key);
    if (!item || CFGetTypeID(item) != CFNumberGetTypeID()) return false;
    // The registry publishes signed CFNumber integers; reject negative/float memory values.
    if (CFNumberIsFloatType(item)) return false;
    int64_t bytes = 0;
    if (!CFNumberGetValue(item, kCFNumberSInt64Type, &bytes) || bytes < 0) return false;
    *value = (uint64_t)bytes;
    return true;
}

static CFTypeRef gpu_property(io_registry_entry_t service, CFStringRef key, bool parents) {
    if (parents) {
        return IORegistryEntrySearchCFProperty(service, kIOServicePlane, key, kCFAllocatorDefault,
                                               kIORegistryIterateParents | kIORegistryIterateRecursively);
    }
    return IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
}

static void gpu_model_name(io_registry_entry_t service, char *output, size_t capacity) {
    CFTypeRef model = gpu_property(service, CFSTR("model"), true);
    if (model) {
        if (CFGetTypeID(model) == CFStringGetTypeID()) {
            CFStringGetCString(model, output, capacity, kCFStringEncodingUTF8);
        } else if (CFGetTypeID(model) == CFDataGetTypeID()) {
            CFIndex length = CFDataGetLength(model);
            const UInt8 *bytes = CFDataGetBytePtr(model);
            while (length > 0 && bytes[length - 1] == 0) length--;
            CFStringRef string = CFStringCreateWithBytes(kCFAllocatorDefault, bytes, length,
                                                        kCFStringEncodingUTF8, false);
            if (string) {
                CFStringGetCString(string, output, capacity, kCFStringEncodingUTF8);
                CFRelease(string);
            }
        }
        CFRelease(model);
    }
    if (!output[0]) {
        io_name_t name = {0};
        if (IORegistryEntryGetName(service, name) == KERN_SUCCESS) strlcpy(output, name, capacity);
    }
    if (!output[0]) strlcpy(output, "GPU", capacity);
}

static int32_t gpu_count(CFTypeRef property) {
    if (!property) return 0;
    int64_t result = 0;
    if (CFGetTypeID(property) == CFNumberGetTypeID()) {
        if (!CFNumberGetValue(property, kCFNumberSInt64Type, &result)) return 0;
    } else if (CFGetTypeID(property) == CFDataGetTypeID() && CFDataGetLength(property) == 4) {
        const uint8_t *bytes = CFDataGetBytePtr(property);
        result = (uint32_t)bytes[0] | ((uint32_t)bytes[1] << 8)
            | ((uint32_t)bytes[2] << 16) | ((uint32_t)bytes[3] << 24);
    }
    return result > 0 && result <= 1024 ? (int32_t)result : 0;
}

static bool gpu_builtin(io_registry_entry_t service) {
    CFTypeRef value = gpu_property(service, CFSTR("built-in"), true);
    bool builtin = false;
    if (value) {
        if (CFGetTypeID(value) == CFBooleanGetTypeID()) builtin = CFBooleanGetValue(value);
        if (CFGetTypeID(value) == CFDataGetTypeID() && CFDataGetLength(value) > 0)
            builtin = CFDataGetBytePtr(value)[0] != 0;
        CFRelease(value);
    }
    return builtin;
}

static void gpu_read_service(io_registry_entry_t service, PBGPUStats *reading) {
    memset(reading, 0, sizeof(*reading));
    gpu_model_name(service, reading->device_name, sizeof(reading->device_name));
    CFTypeRef raw = gpu_property(service, CFSTR("PerformanceStatistics"), false);
    if (raw && CFGetTypeID(raw) == CFDictionaryGetTypeID()) {
        CFDictionaryRef stats = raw;
        reading->has_utilization = gpu_percentage(stats, CFSTR("Device Utilization %"), &reading->utilization);
        reading->has_renderer_utilization = gpu_percentage(stats, CFSTR("Renderer Utilization %"), &reading->renderer_utilization);
        reading->has_tiler_utilization = gpu_percentage(stats, CFSTR("Tiler Utilization %"), &reading->tiler_utilization);
        reading->has_allocated = gpu_dictionary_bytes(stats, CFSTR("Alloc system memory"), &reading->allocated_bytes);
        reading->has_device_memory = gpu_dictionary_bytes(stats, CFSTR("In use system memory"), &reading->device_memory_bytes);
        if (!reading->has_device_memory)
            reading->has_device_memory = gpu_dictionary_bytes(stats, CFSTR("vramUsedBytes"), &reading->device_memory_bytes);
    }
    if (raw) CFRelease(raw);
    CFTypeRef cores = gpu_property(service, CFSTR("gpu-core-count"), true);
    reading->core_count = gpu_count(cores);
    if (cores) CFRelease(cores);
    if (reading->core_count == 0) {
        CFTypeRef config = gpu_property(service, CFSTR("GPUConfigurationVariable"), false);
        if (config && CFGetTypeID(config) == CFDictionaryGetTypeID())
            reading->core_count = gpu_count(CFDictionaryGetValue(config, CFSTR("num_cores")));
        if (config) CFRelease(config);
    }
    reading->has_core_count = reading->core_count > 0;
}

bool pb_read_gpu(PBGPUStats *output) {
    if (!output) return false;
    memset(output, 0, sizeof(*output));
    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) != KERN_SUCCESS)
        return false;
    bool found = false;
    int best_score = INT_MIN;
    uint64_t best_id = UINT64_MAX;
    io_service_t service;
    while ((service = IOIteratorNext(iterator))) {
        PBGPUStats candidate;
        gpu_read_service(service, &candidate);
        uint64_t registry_id = UINT64_MAX;
        IORegistryEntryGetRegistryEntryID(service, &registry_id);
        // This one-GPU API prioritizes a measurable built-in Apple GPU, then a measurable
        // accelerator, and uses a stable registry ID tie-breaker. Never combine devices.
        int score = candidate.has_utilization ? 20 : 0;
        if (strncmp(candidate.device_name, "Apple ", 6) == 0) score += 10;
        if (gpu_builtin(service)) score += 5;
        if (!found || score > best_score || (score == best_score && registry_id < best_id)) {
            *output = candidate; best_score = score; best_id = registry_id; found = true;
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return found;
}
