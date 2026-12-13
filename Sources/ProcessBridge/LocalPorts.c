#include "ProcessBridge.h"
#include <libproc.h>
#include <sys/proc_info.h>
#include <netinet/in.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>

static int matches_owner(int32_t pid, uint64_t start_us, uint32_t uid) {
    struct proc_bsdinfo info;
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) == sizeof(info) &&
           info.pbi_uid == uid && info.pbi_start_tvsec * 1000000ULL + info.pbi_start_tvusec == start_us;
}

static uint8_t loopback_family(const struct in_sockinfo *ip) {
    if (ip->insi_vflag & INI_IPV4) {
        uint32_t addr = ntohl(ip->insi_laddr.ina_46.i46a_addr4.s_addr);
        if (addr == INADDR_ANY || addr == INADDR_LOOPBACK) return 4;
    }
    const struct in6_addr *addr = &ip->insi_laddr.ina_6;
    if ((ip->insi_vflag & INI_IPV6) && (IN6_IS_ADDR_UNSPECIFIED(addr) || IN6_IS_ADDR_LOOPBACK(addr))) return 6;
    return 0;
}

// Existing port search can match client sockets too. Listing shows service bindings only.
static size_t local_bindings(int32_t pid, uint64_t start_us, uint32_t uid, uint16_t filter, PBLocalBinding **out) {
    if (pid <= 0 || !start_us || uid != geteuid() || !matches_owner(pid, start_us, uid)) return 0;
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (bytes <= 0 || bytes > 8 * 1024 * 1024) return 0;
    bytes += 16 * (int)sizeof(struct proc_fdinfo);
    struct proc_fdinfo *files = malloc(bytes);
    if (!files) return 0;
    int received = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, files, bytes);
    size_t count = 0, capacity = 0;
    PBLocalBinding *entries = NULL;
    for (int i = 0; received <= bytes && i < received / (int)sizeof(*files); ++i) {
        if (files[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo socket;
        if (proc_pidfdinfo(pid, files[i].proc_fd, PROC_PIDFDSOCKETINFO, &socket, sizeof(socket)) != sizeof(socket)) continue;
        const struct socket_info *s = &socket.psi;
        if (s->soi_family != AF_INET && s->soi_family != AF_INET6) continue;
        const struct in_sockinfo *ip;
        int udp = s->soi_kind == SOCKINFO_IN && s->soi_protocol == IPPROTO_UDP;
        if (udp) {
            ip = &s->soi_proto.pri_in;
            if (!filter && ip->insi_fport != 0) continue;
        } else if (s->soi_kind == SOCKINFO_TCP && s->soi_protocol == IPPROTO_TCP) {
            if (!filter && s->soi_proto.pri_tcp.tcpsi_state != TSI_S_LISTEN) continue;
            ip = &s->soi_proto.pri_tcp.tcpsi_ini;
        } else continue;
        uint16_t port = ntohs((uint16_t)ip->insi_lport);
        if (!port) continue;
        if (filter) {
            if (filter == port) { count = 1; break; }
            continue;
        }
        if (count == capacity) {
            capacity = capacity ? capacity * 2 : 8;
            PBLocalBinding *more = realloc(entries, capacity * sizeof(*entries));
            if (!more) { count = 0; break; }
            entries = more;
        }
        entries[count++] = (PBLocalBinding){port, udp, loopback_family(ip)};
    }
    free(files);
    if (!count || !matches_owner(pid, start_us, uid)) { free(entries); return 0; }
    if (out) *out = entries;
    return count;
}

int pb_owns_local_port(int32_t pid, uint64_t start_us, uint32_t uid, uint16_t port) {
    return port && local_bindings(pid, start_us, uid, port, NULL) != 0;
}

PBLocalBinding *pb_copy_local_bindings(int32_t pid, uint64_t start_us, uint32_t uid, size_t *count) {
    PBLocalBinding *entries = NULL;
    *count = local_bindings(pid, start_us, uid, 0, &entries);
    return entries;
}

void pb_free_local_bindings(PBLocalBinding *bindings) { free(bindings); }

int pb_local_cwd(int32_t pid, uint64_t start_us, uint32_t uid, char *path, size_t capacity) {
    if (!path || !capacity || uid != geteuid() || !matches_owner(pid, start_us, uid)) return 0;
    struct proc_vnodepathinfo info;
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof(info)) != sizeof(info) ||
        !matches_owner(pid, start_us, uid)) return 0;
    const char *src = info.pvi_cdir.vip_path;
    size_t len = strnlen(src, sizeof(info.pvi_cdir.vip_path));
    if (!len || len >= capacity || len == sizeof(info.pvi_cdir.vip_path)) return 0;
    memcpy(path, src, len + 1);
    return 1;
}
