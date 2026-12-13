#include "SystemBridge.h"
#include <CoreFoundation/CoreFoundation.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/ps/IOPSKeys.h>
#include <mach/mach.h>
#include <mach/processor_info.h>
#include <mach/host_info.h>
#include <sys/sysctl.h>
#include <sys/socket.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/if_types.h>
#include <net/route.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <stdlib.h>
#include <string.h>

int pb_sysctl_int(const char *name) {
    int result = 0;
    size_t length = sizeof(result);
    return sysctlbyname(name, &result, &length, NULL, 0) == 0 ? result : 0;
}

size_t pb_read_cpu_ticks(PBCPUTicks *output, size_t capacity) {
    natural_t count = 0;
    processor_info_array_t info = NULL;
    mach_msg_type_number_t info_count = 0;
    host_t host = mach_host_self();
    kern_return_t status = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO,
                                               &count, &info, &info_count);
    mach_port_deallocate(mach_task_self(), host);
    if (status != KERN_SUCCESS || info == NULL) return 0;
    size_t actual = count < capacity ? count : capacity;
    for (size_t i = 0; i < actual; i++) {
        size_t offset = i * CPU_STATE_MAX;
        if (offset + CPU_STATE_MAX > info_count) { actual = i; break; }
        output[i] = (PBCPUTicks){
            (uint32_t)info[offset + CPU_STATE_USER],
            (uint32_t)info[offset + CPU_STATE_SYSTEM],
            (uint32_t)info[offset + CPU_STATE_IDLE],
            (uint32_t)info[offset + CPU_STATE_NICE]
        };
    }
    vm_deallocate(mach_task_self(), (vm_address_t)info, info_count * sizeof(integer_t));
    return actual;
}

static uint64_t multiply_saturating(uint64_t count, uint64_t size) {
    return count > UINT64_MAX / size ? UINT64_MAX : count * size;
}

bool pb_read_memory(PBMemoryStats *output) {
    memset(output, 0, sizeof(*output));
    size_t length = sizeof(output->total);
    if (sysctlbyname("hw.memsize", &output->total, &length, NULL, 0) != 0) return false;
    host_t host = mach_host_self();
    vm_statistics64_data_t vm = {0};
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    kern_return_t status = host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count);
    vm_size_t page_size = 0;
    host_page_size(host, &page_size);
    mach_port_deallocate(mach_task_self(), host);
    if (status != KERN_SUCCESS || page_size == 0) return false;
    // Internal non-purgeable pages + wired pages + compressor storage.
    // File-backed (external) and purgeable pages remain reusable cache.
    uint64_t app_pages = vm.internal_page_count > vm.purgeable_count
        ? vm.internal_page_count - vm.purgeable_count : 0;
    output->app = multiply_saturating(app_pages, page_size);
    output->active = multiply_saturating(vm.active_count, page_size);
    output->inactive = multiply_saturating(vm.inactive_count, page_size);
    output->free_bytes = multiply_saturating(vm.free_count, page_size);
    output->speculative = multiply_saturating(vm.speculative_count, page_size);
    output->purgeable = multiply_saturating(vm.purgeable_count, page_size);
    output->pageins = vm.pageins;
    output->pageouts = vm.pageouts;
    output->swapins = vm.swapins;
    output->swapouts = vm.swapouts;
    output->compressions = vm.compressions;
    output->decompressions = vm.decompressions;
    output->wired = multiply_saturating(vm.wire_count, page_size);
    output->compressed = multiply_saturating(vm.compressor_page_count, page_size);
    output->cached = multiply_saturating((uint64_t)vm.external_page_count + vm.purgeable_count, page_size);
    uint64_t used = multiply_saturating(app_pages + vm.wire_count + vm.compressor_page_count, page_size);
    output->used = used < output->total ? used : output->total;
    output->pressure_level = pb_sysctl_int("kern.memorystatus_vm_pressure_level");
    struct xsw_usage swap = {0};
    length = sizeof(swap);
    if (sysctlbyname("vm.swapusage", &swap, &length, NULL, 0) == 0) {
        output->has_swap = true;
        output->swap_used = swap.xsu_used;
        output->swap_total = swap.xsu_total;
    }
    return true;
}

static void primary_interface(char *output, size_t capacity) {
    const CFStringRef keys[] = { CFSTR("State:/Network/Global/IPv4"), CFSTR("State:/Network/Global/IPv6") };
    for (size_t i = 0; i < 2; i++) {
        CFPropertyListRef value = SCDynamicStoreCopyValue(NULL, keys[i]);
        if (!value) continue;
        if (CFGetTypeID(value) == CFDictionaryGetTypeID()) {
            CFTypeRef name = CFDictionaryGetValue(value, CFSTR("PrimaryInterface"));
            if (name && CFGetTypeID(name) == CFStringGetTypeID())
                CFStringGetCString(name, output, capacity, kCFStringEncodingUTF8);
        }
        CFRelease(value);
        if (output[0]) return;
    }
}

static bool active_physical(const struct ifaddrs *entry) {
    if (!entry->ifa_addr || entry->ifa_addr->sa_family != AF_LINK || !entry->ifa_data) return false;
    if ((entry->ifa_flags & (IFF_UP | IFF_RUNNING)) != (IFF_UP | IFF_RUNNING)) return false;
    if (entry->ifa_flags & IFF_LOOPBACK) return false;
    // One real Ethernet/Wi-Fi interface only; never sum utun, bridge, awdl, llw or lo.
    return ((struct if_data *)entry->ifa_data)->ifi_type == IFT_ETHER
        && strncmp(entry->ifa_name, "en", 2) == 0;
}

static bool has_address(struct ifaddrs *list, const char *name) {
    for (struct ifaddrs *item = list; item; item = item->ifa_next) {
        if (!item->ifa_addr || strcmp(item->ifa_name, name) != 0) continue;
        int family = item->ifa_addr->sa_family;
        if (family == AF_INET) return true;
        if (family == AF_INET6 && !IN6_IS_ADDR_LINKLOCAL(&((struct sockaddr_in6 *)item->ifa_addr)->sin6_addr)) return true;
    }
    return false;
}

static bool interface_counters(unsigned int index, uint64_t *received, uint64_t *sent) {
    // if_data from getifaddrs has 32-bit counters. IFLIST2 exposes 64-bit counters.
    int mib[] = { CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, (int)index };
    size_t length = 0;
    if (sysctl(mib, 6, NULL, &length, NULL, 0) != 0 || length == 0) return false;
    char *buffer = malloc(length);
    if (!buffer) return false;
    if (sysctl(mib, 6, buffer, &length, NULL, 0) != 0) { free(buffer); return false; }
    bool found = false;
    for (size_t offset = 0; offset + sizeof(struct rt_msghdr) <= length;) {
        struct rt_msghdr *message = (struct rt_msghdr *)(buffer + offset);
        if (message->rtm_msglen == 0 || offset + message->rtm_msglen > length) break;
        if (message->rtm_type == RTM_IFINFO2 && message->rtm_msglen >= sizeof(struct if_msghdr2)) {
            struct if_msghdr2 *info = (struct if_msghdr2 *)message;
            if (info->ifm_index == index && info->ifm_data.ifi_type == IFT_ETHER &&
                (info->ifm_flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)) {
                *received = info->ifm_data.ifi_ibytes;
                *sent = info->ifm_data.ifi_obytes;
                found = true;
                break;
            }
        }
        offset += message->rtm_msglen;
    }
    free(buffer);
    return found;
}

bool pb_refresh_network(PBNetworkStats *output) {
    return output->index && interface_counters(output->index, &output->received, &output->sent);
}

bool pb_read_network(PBNetworkStats *output) {
    memset(output, 0, sizeof(*output));
    char preferred[32] = {0};
    primary_interface(preferred, sizeof(preferred));
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return false;
    const char *chosen = NULL;
    for (struct ifaddrs *entry = list; entry; entry = entry->ifa_next) {
        if (!active_physical(entry) || !has_address(list, entry->ifa_name)) continue;
        if (!chosen) chosen = entry->ifa_name;
        if (strcmp(entry->ifa_name, preferred) == 0) { chosen = entry->ifa_name; break; }
    }
    if (!chosen) { freeifaddrs(list); return false; }
    strlcpy(output->interface_name, chosen, sizeof(output->interface_name));
    output->index = if_nametoindex(chosen);
    bool counters_ok = pb_refresh_network(output);
    for (int pass = 0; pass < 2 && !output->local_address[0]; pass++) {
        for (struct ifaddrs *entry = list; entry; entry = entry->ifa_next) {
            if (!entry->ifa_addr || strcmp(entry->ifa_name, chosen) != 0) continue;
            if (pass == 0 && entry->ifa_addr->sa_family == AF_INET) {
                inet_ntop(AF_INET, &((struct sockaddr_in *)entry->ifa_addr)->sin_addr,
                          output->local_address, sizeof(output->local_address));
                break;
            }
            if (pass == 1 && entry->ifa_addr->sa_family == AF_INET6) {
                struct in6_addr *address = &((struct sockaddr_in6 *)entry->ifa_addr)->sin6_addr;
                if (IN6_IS_ADDR_LINKLOCAL(address)) continue;
                inet_ntop(AF_INET6, address, output->local_address, sizeof(output->local_address));
                break;
            }
        }
    }
    freeifaddrs(list);
    return counters_ok;
}

static bool cf_integer(CFDictionaryRef dictionary, CFStringRef key, int *output) {
    CFTypeRef value = CFDictionaryGetValue(dictionary, key);
    return value && CFGetTypeID(value) == CFNumberGetTypeID()
        && CFNumberGetValue(value, kCFNumberIntType, output);
}

bool pb_read_battery(PBBatteryStats *output) {
    memset(output, 0, sizeof(*output));
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) return false;
    CFArrayRef sources = IOPSCopyPowerSourcesList(info);
    if (!sources) { CFRelease(info); return false; }
    bool found = false;
    for (CFIndex i = 0; i < CFArrayGetCount(sources); i++) {
        CFDictionaryRef source = IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(sources, i));
        if (!source) continue;
        CFTypeRef type = CFDictionaryGetValue(source, CFSTR(kIOPSTypeKey));
        if (!type || !CFEqual(type, CFSTR(kIOPSInternalBatteryType))) continue;
        int current = 0, maximum = 0;
        if (!cf_integer(source, CFSTR(kIOPSCurrentCapacityKey), &current)
            || !cf_integer(source, CFSTR(kIOPSMaxCapacityKey), &maximum) || maximum <= 0) continue;
        output->percent = (double)current / maximum * 100.0;
        if (output->percent < 0) output->percent = 0;
        if (output->percent > 100) output->percent = 100;
        CFTypeRef charging = CFDictionaryGetValue(source, CFSTR(kIOPSIsChargingKey));
        output->charging = charging && CFEqual(charging, kCFBooleanTrue);
        CFTypeRef state = CFDictionaryGetValue(source, CFSTR(kIOPSPowerSourceStateKey));
        output->on_ac = state && CFEqual(state, CFSTR(kIOPSACPowerValue));
        found = true;
        break;
    }
    CFRelease(sources);
    CFRelease(info);
    return found;
}
