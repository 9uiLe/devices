#ifndef RustDevicesBridge_h
#define RustDevicesBridge_h

#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint8_t *data;
    size_t length;
    int32_t failed;
} DevicesBuffer;

DevicesBuffer devices_core_call(const uint8_t *request, size_t length);
void devices_core_free(DevicesBuffer buffer);

#endif
