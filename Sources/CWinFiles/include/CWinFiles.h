#ifndef SAVAGE_WIN_FILES_H
#define SAVAGE_WIN_FILES_H

#include <stddef.h>
#include <stdint.h>

typedef void *SWFHandle;

typedef struct {
    int64_t size;
    uint64_t volume;
    uint64_t id_low;
    uint64_t id_high;
    int64_t modified_ticks;
    int64_t created_ticks;
} SWFStamp;

enum {
    SWF_ENTRY_FILE = 1,
    SWF_ENTRY_DIRECTORY = 2,
    SWF_ENTRY_REPARSE_POINT = 3,
};

enum {
    SWF_FROM_BEGIN = 0,
    SWF_FROM_CURRENT = 1,
    SWF_FROM_END = 2,
};

enum {
    SWF_ERROR_OTHER = 0,
    SWF_ERROR_MISSING = 1,
    SWF_ERROR_EXISTS = 2,
    SWF_ERROR_BUSY = 3,
};

/* Rückgabewert: 0 bei Erfolg, sonst der Win32-Fehlercode. */
int32_t swf_error_kind(uint32_t error);
uint32_t swf_open_regular(const uint16_t *path, int32_t reject_reparse, SWFHandle *handle, SWFStamp *stamp);
uint32_t swf_open_for_rename(const uint16_t *path, SWFHandle *handle, SWFStamp *stamp);
uint32_t swf_rename_exclusive(SWFHandle handle, const uint16_t *path);
uint32_t swf_delete_open_file(SWFHandle handle);
uint32_t swf_resolve(const uint16_t *path, uint16_t *buffer, uint32_t capacity, uint32_t *length);
uint32_t swf_create_exclusive(const uint16_t *path, SWFHandle *handle);
uint32_t swf_read(SWFHandle handle, void *bytes, uint32_t count, uint32_t *read_count);
uint32_t swf_write(SWFHandle handle, const void *bytes, uint32_t count);
uint32_t swf_seek(SWFHandle handle, int32_t origin, int64_t distance, uint64_t *offset);
uint32_t swf_flush(SWFHandle handle);
uint32_t swf_close(SWFHandle handle);
uint32_t swf_entry_kind(const uint16_t *path, int32_t *kind);
uint32_t swf_create_directory_exclusive(const uint16_t *path);
uint32_t swf_remove_file(const uint16_t *path);
uint32_t swf_publish(const uint16_t *from, const uint16_t *to, int32_t replace_existing);
uint32_t swf_lock(const uint16_t *path, SWFHandle *handle);
void swf_unlock(SWFHandle handle);

#endif
