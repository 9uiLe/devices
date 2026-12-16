#include "AndroidVideo.h"
#include <fcntl.h>
#include <stdio.h>
#include <sys/mman.h>

int AndroidVideoOpen(uint16_t port) {
    char name[32];
    snprintf(name, sizeof(name), "videmulator%u", (unsigned)port);
    return shm_open(name, O_RDONLY, 0);
}

uint32_t AndroidVideoSequence(const void *header) {
    return __atomic_load_n((const uint32_t *)header + 3, __ATOMIC_ACQUIRE);
}
