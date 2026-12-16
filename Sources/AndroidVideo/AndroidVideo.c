#include "AndroidVideo.h"
#include <curl/curl.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

int AndroidVideoOpen(uint16_t port) {
    char name[32];
    snprintf(name, sizeof(name), "videmulator%u", (unsigned)port);
    return shm_open(name, O_RDONLY, 0);
}

uint32_t AndroidVideoSequence(const void *header) {
    return __atomic_load_n((const uint32_t *)header + 3, __ATOMIC_ACQUIRE);
}

struct VideoStream {
    CURL *curl;
    void *context;
    uint16_t port;
    bool authorized;
    bool (*authorize)(void *, uint16_t);
    bool (*receive)(void *, const uint8_t *, size_t);
    bool (*cancelled)(void *);
};

static pthread_once_t curlOnce = PTHREAD_ONCE_INIT;
static CURLcode curlInitResult = CURLE_FAILED_INIT;

static void initializeCurl(void) {
    curlInitResult = curl_global_init(CURL_GLOBAL_DEFAULT);
}

static int authorizeStream(void *context, char *remoteIP, char *localIP,
                           int remotePort, int localPort) {
    struct VideoStream *stream = context;
    if (stream->authorized || remotePort != stream->port || localPort <= 0 ||
        localPort > UINT16_MAX || strcmp(remoteIP, "127.0.0.1") != 0 ||
        strcmp(localIP, "127.0.0.1") != 0 || stream->cancelled(stream->context) ||
        !stream->authorize(stream->context, (uint16_t)localPort)) {
        return CURL_PREREQFUNC_ABORT;
    }
    stream->authorized = true;
    return CURL_PREREQFUNC_OK;
}

static size_t receiveStream(char *data, size_t size, size_t count, void *context) {
    struct VideoStream *stream = context;
    size_t length = size * count;
    long status, protocol;
    if (!stream->authorized || stream->cancelled(stream->context) ||
        curl_easy_getinfo(stream->curl, CURLINFO_RESPONSE_CODE, &status) != CURLE_OK || status != 200 ||
        curl_easy_getinfo(stream->curl, CURLINFO_HTTP_VERSION, &protocol) != CURLE_OK ||
        protocol != CURL_HTTP_VERSION_2_0) {
        return 0;
    }
    return stream->receive(stream->context, (const uint8_t *)data, length) ? length : 0;
}

static int cancelStream(void *context, curl_off_t downloadTotal, curl_off_t downloaded,
                        curl_off_t uploadTotal, curl_off_t uploaded) {
    struct VideoStream *stream = context;
    (void)downloadTotal;
    (void)downloaded;
    (void)uploadTotal;
    (void)uploaded;
    return stream->cancelled(stream->context);
}

void AndroidVideoStream(uint16_t port, const char *token, const uint8_t *request, size_t length,
                        void *context, bool (*authorize)(void *, uint16_t),
                        bool (*receive)(void *, const uint8_t *, size_t), bool (*cancelled)(void *)) {
    if (port == 0 || token[0] == '\0' || strpbrk(token, "\r\n") || length > INT64_MAX ||
        cancelled(context) || pthread_once(&curlOnce, initializeCurl) != 0 || curlInitResult != CURLE_OK) {
        return;
    }
    CURL *curl = curl_easy_init();
    if (!curl) {
        return;
    }

    struct VideoStream stream = {
        .curl = curl, .context = context, .port = port,
        .authorize = authorize, .receive = receive, .cancelled = cancelled,
    };
    char url[128];
    snprintf(url, sizeof(url),
             "http://127.0.0.1:%u/android.emulation.control.EmulatorController/streamScreenshot",
             (unsigned)port);
    struct curl_slist *headers = NULL;
    char *authorization = NULL;
    if (asprintf(&authorization, "authorization: Bearer %s", token) < 0) {
        goto cleanup;
    }
    const char *headerValues[] = {"content-type: application/grpc", "te: trailers", authorization};
    for (size_t i = 0; i < sizeof(headerValues) / sizeof(headerValues[0]); i++) {
        struct curl_slist *next = curl_slist_append(headers, headerValues[i]);
        if (!next) {
            goto cleanup;
        }
        headers = next;
    }

    if (curl_easy_setopt(curl, CURLOPT_URL, url) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_PROXY, "") == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 0L) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_HTTP_VERSION, (long)CURL_HTTP_VERSION_2_PRIOR_KNOWLEDGE) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT_MS, 2000L) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_PREREQFUNCTION, authorizeStream) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_PREREQDATA, &stream) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, receiveStream) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_WRITEDATA, &stream) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_XFERINFOFUNCTION, cancelStream) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_XFERINFODATA, &stream) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_NOPROGRESS, 0L) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)length) == CURLE_OK &&
        curl_easy_setopt(curl, CURLOPT_POSTFIELDS, (const char *)request) == CURLE_OK) {
        curl_easy_perform(curl);
    }

cleanup:
    curl_easy_cleanup(curl);
    curl_slist_free_all(headers);
    free(authorization);
}
