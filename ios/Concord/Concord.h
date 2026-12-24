#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint32_t worker_threads;
    uint64_t memory_limit;
    uint64_t memory_safety_margin;
} ConcordIosOptions;

int32_t concord_start(const ConcordIosOptions *options);
void concord_memory_pressure(int32_t level);
uint64_t concord_adopt_fd(int32_t fd);
int32_t concord_listen(const char *path, const char *token);
void concord_listen_stop(void);

uint64_t concord_open_callback(bool (*deliver)(void *, const uint8_t *, size_t),
                               void *context, void (*release)(void *));
int32_t concord_send(uint64_t session, const uint8_t *data, size_t len);
void concord_close(uint64_t session);
