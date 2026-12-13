// Reuse the system libcurl HTTP/1.1 connection on the selected local Unix socket.
// One session is owned by a single Swift actor. No proxy, redirects or TCP fallback.
#include "SystemBridge.h"
#include <curl/curl.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <pthread.h>

struct PBDocker {
    CURL *client;
    char *bytes;
    size_t size;
    size_t capacity;
};
static pthread_once_t once = PTHREAD_ONCE_INIT;
static int initialized;
static void setup(void) { initialized = curl_global_init(CURL_GLOBAL_DEFAULT) == CURLE_OK; }

static size_t append_data(char *data, size_t size, size_t count, void *user) {
    PBDocker *d = user;
    const size_t limit = 2097152;
    if (!size || count > (limit - d->size) / size) return 0;
    size_t len = size * count;
    if (d->size + len > d->capacity) {
        size_t capacity = (d->size + len) * 2;
        if (capacity > limit) capacity = limit;
        char *next = realloc(d->bytes, capacity);
        if (!next) return 0;
        d->bytes = next;
        d->capacity = capacity;
    }
    if (len) memcpy(d->bytes + d->size, data, len);
    d->size += len;
    return len;
}

PBDocker *pb_docker_open(const char *socket_path) {
    pthread_once(&once, setup);
    if (!initialized || !socket_path || *socket_path != '/') return NULL;
    PBDocker *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    CURL *c = d->client = curl_easy_init();
    if (!c || curl_easy_setopt(c, CURLOPT_UNIX_SOCKET_PATH, socket_path) ||
        curl_easy_setopt(c, CURLOPT_PROXY, "") ||
        curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L) ||
        curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT_MS, 500L) ||
        curl_easy_setopt(c, CURLOPT_TIMEOUT_MS, 1500L) ||
        curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, append_data) ||
        curl_easy_setopt(c, CURLOPT_WRITEDATA, d)) {
        pb_docker_close(d);
        return NULL;
    }
    return d;
}

const char *pb_docker_read(PBDocker *d, const char *id, size_t *length) {
    if (!d || !length) return NULL;
    char url[200] = "http://localhost/v1.44/containers/json?all=1";
    if (id) {
        if (strlen(id) != 64 || strspn(id, "abcdef0123456789") != 64) return NULL;
        snprintf(url, sizeof(url), "http://localhost/v1.44/containers/%s/stats?stream=false&one-shot=true", id);
    }
    d->size = 0;
    long status = 0;
    if (curl_easy_setopt(d->client, CURLOPT_URL, url) || curl_easy_perform(d->client) ||
        curl_easy_getinfo(d->client, CURLINFO_RESPONSE_CODE, &status) || status != 200 || !d->size) return NULL;
    *length = d->size;
    return d->bytes;
}

void pb_docker_close(PBDocker *d) {
    if (!d) return;
    if (d->client) curl_easy_cleanup(d->client);
    free(d->bytes);
    free(d);
}
