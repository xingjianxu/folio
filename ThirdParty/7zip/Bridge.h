// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// 7-Zip format IDs. Descriptors passed in are borrowed. The open-source
// callback returns a descriptor whose ownership transfers to the engine.
typedef struct FAReader FAReader;
typedef struct FAWriter FAWriter;
typedef bool (*FACancel)(void);
typedef bool (*FASink)(void *, const void *, uint32_t);
typedef int (*FASource)(void *, uint32_t);
typedef struct {
    const char *name;
    uint32_t length, block;
    uint64_t size, packed;
    int64_t modifiedUnixMillis; // INT64_MIN when the archive has no timestamp.
    bool legacy, directory, encrypted, unsafeType;
} FAItem;

FAReader *fa_open(int fd, uint8_t format, const char *password, FACancel cancel, bool *needsPassword);
void fa_close(FAReader *);
uint32_t fa_count(FAReader *);
bool fa_item(FAReader *, uint32_t index, FAItem *);
bool fa_extract(FAReader *, uint32_t index, FASink, void *context);

FAWriter *fa_writer(void);
void fa_free(FAWriter *);
// A null path copies an original entry with its raw filename and properties.
bool fa_add(FAWriter *, const char *path, bool directory, uint64_t size, uint32_t originalIndex);
bool fa_write(FAWriter *, int fd, uint8_t format, uint32_t level, const char *method,
              const char *password, bool hideNames, FAReader *original, FASource,
              void *context, FACancel cancel);

#ifdef __cplusplus
}
#endif
