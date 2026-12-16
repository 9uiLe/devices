#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

int AndroidVideoOpen(uint16_t port);
uint32_t AndroidVideoSequence(const void * _Nonnull header);

void AndroidVideoStream(
    uint16_t port, const char * _Nonnull token,
    const uint8_t * _Nonnull request, size_t length, void * _Nonnull context,
    bool (* _Nonnull authorize)(void * _Nonnull context, uint16_t localPort),
    bool (* _Nonnull receive)(void * _Nonnull context, const uint8_t * _Nonnull data, size_t length),
    bool (* _Nonnull cancelled)(void * _Nonnull context));
