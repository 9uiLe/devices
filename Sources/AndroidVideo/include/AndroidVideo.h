#pragma once
#include <stdint.h>

int AndroidVideoOpen(uint16_t port);
uint32_t AndroidVideoSequence(const void * _Nonnull header);
