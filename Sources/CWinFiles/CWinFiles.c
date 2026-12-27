#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <string.h>

#include "CWinFiles.h"

int32_t swf_error_kind(uint32_t error) {
    switch (error) {
        case ERROR_FILE_NOT_FOUND:
        case ERROR_PATH_NOT_FOUND: return SWF_ERROR_MISSING;
        case ERROR_FILE_EXISTS:
        case ERROR_ALREADY_EXISTS: return SWF_ERROR_EXISTS;
        case ERROR_LOCK_VIOLATION:
        case ERROR_SHARING_VIOLATION: return SWF_ERROR_BUSY;
        default: return SWF_ERROR_OTHER;
    }
}

// Lokale Cloud-Dateien sind keine Verzeichnisumleitungen. Unbekannte Tags,
// Junctions und Symlinks bleiben für geschützte Schreibpfade gesperrt.
static BOOL is_cloud_entry(DWORD tag) {
    return (tag & ~IO_REPARSE_TAG_CLOUD_MASK) == IO_REPARSE_TAG_CLOUD;
}

static DWORD regular_file(HANDLE file, BOOL reject_reparse) {
    if (GetFileType(file) != FILE_TYPE_DISK) return ERROR_INVALID_HANDLE;
    FILE_ATTRIBUTE_TAG_INFO attributes;
    if (!GetFileInformationByHandleEx(file, FileAttributeTagInfo, &attributes, sizeof(attributes))) {
        return GetLastError();
    }
    if (attributes.FileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_DEVICE)) return ERROR_INVALID_DATA;
    if (reject_reparse && (attributes.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)
        && !is_cloud_entry(attributes.ReparseTag)) return ERROR_INVALID_DATA;
    return ERROR_SUCCESS;
}

static DWORD file_stamp(HANDLE file, SWFStamp *stamp) {
    FILE_BASIC_INFO basic;
    if (!GetFileInformationByHandleEx(file, FileBasicInfo, &basic, sizeof(basic))) return GetLastError();
    FILE_STANDARD_INFO standard;
    if (!GetFileInformationByHandleEx(file, FileStandardInfo, &standard, sizeof(standard))) return GetLastError();
    stamp->size = standard.EndOfFile.QuadPart;
    stamp->created_ticks = basic.CreationTime.QuadPart;
    stamp->modified_ticks = basic.LastWriteTime.QuadPart;
    FILE_ID_INFO id;
    if (GetFileInformationByHandleEx(file, FileIdInfo, &id, sizeof(id))) {
        stamp->volume = id.VolumeSerialNumber;
        memcpy(&stamp->id_low, id.FileId.Identifier, sizeof(stamp->id_low));
        memcpy(&stamp->id_high, id.FileId.Identifier + sizeof(stamp->id_low), sizeof(stamp->id_high));
        return ERROR_SUCCESS;
    }
    DWORD error = GetLastError();
    if (error != ERROR_INVALID_PARAMETER && error != ERROR_INVALID_FUNCTION && error != ERROR_NOT_SUPPORTED) return error;
    // Manche Dateisysteme und SMB-Server liefern nur die ältere Datei-ID.
    BY_HANDLE_FILE_INFORMATION legacy;
    if (!GetFileInformationByHandle(file, &legacy)) return GetLastError();
    stamp->volume = legacy.dwVolumeSerialNumber;
    stamp->id_low = ((uint64_t)legacy.nFileIndexHigh << 32) | legacy.nFileIndexLow;
    stamp->id_high = 0;
    return ERROR_SUCCESS;
}

uint32_t swf_open_regular(const uint16_t *path, int32_t reject_reparse, SWFHandle *handle, SWFStamp *stamp) {
    DWORD flags = reject_reparse ? FILE_FLAG_OPEN_REPARSE_POINT : FILE_ATTRIBUTE_NORMAL;
    HANDLE file = CreateFileW((LPCWSTR)path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE | (reject_reparse ? 0 : FILE_SHARE_WRITE),
                              NULL, OPEN_EXISTING, flags, NULL);
    if (file == INVALID_HANDLE_VALUE) return GetLastError();
    DWORD error = regular_file(file, reject_reparse != 0);
    if (!error) error = file_stamp(file, stamp);
    if (error) {
        CloseHandle(file);
        return error;
    }
    *handle = file;
    return ERROR_SUCCESS;
}

// Bis zur Freigabe weder fremde Schreibzugriffe noch einen Austausch zulassen.
uint32_t swf_open_for_rename(const uint16_t *path, SWFHandle *handle, SWFStamp *stamp) {
    HANDLE file = CreateFileW((LPCWSTR)path, DELETE | FILE_READ_ATTRIBUTES, FILE_SHARE_READ,
                              NULL, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) return GetLastError();
    DWORD error = regular_file(file, TRUE);
    FILE_BASIC_INFO basic;
    if (!error && !GetFileInformationByHandleEx(file, FileBasicInfo, &basic, sizeof(basic))) error = GetLastError();
    if (!error && (basic.FileAttributes & FILE_ATTRIBUTE_READONLY)) error = ERROR_ACCESS_DENIED;
    if (!error) error = file_stamp(file, stamp);
    if (error) CloseHandle(file);
    else *handle = file;
    return error;
}

uint32_t swf_rename_exclusive(SWFHandle handle, const uint16_t *path) {
    size_t length = wcslen((LPCWSTR)path);
    if (length > 32767) return ERROR_FILENAME_EXCED_RANGE;
    DWORD size = (DWORD)(sizeof(FILE_RENAME_INFO) + length * sizeof(WCHAR));
    FILE_RENAME_INFO *info = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, size);
    if (!info) return ERROR_NOT_ENOUGH_MEMORY;
    info->FileNameLength = (DWORD)(length * sizeof(WCHAR));
    memcpy(info->FileName, path, info->FileNameLength);
    DWORD error = SetFileInformationByHandle(handle, FileRenameInfo, info, size) ? ERROR_SUCCESS : GetLastError();
    HeapFree(GetProcessHeap(), 0, info);
    return error;
}

uint32_t swf_delete_open_file(SWFHandle handle) {
    FILE_DISPOSITION_INFO info = { TRUE };
    return SetFileInformationByHandle(handle, FileDispositionInfo, &info, sizeof(info)) ? ERROR_SUCCESS : GetLastError();
}

uint32_t swf_resolve(const uint16_t *path, uint16_t *buffer, uint32_t capacity, uint32_t *length) {
    HANDLE file = CreateFileW((LPCWSTR)path, FILE_READ_ATTRIBUTES,
                              FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                              NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
    if (file == INVALID_HANDLE_VALUE) return GetLastError();
    DWORD result = GetFinalPathNameByHandleW(file, (LPWSTR)buffer, capacity, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    DWORD error = result ? ERROR_SUCCESS : GetLastError();
    CloseHandle(file);
    *length = result;
    return error;
}

uint32_t swf_create_exclusive(const uint16_t *path, SWFHandle *handle) {
    HANDLE file = CreateFileW((LPCWSTR)path, GENERIC_WRITE, FILE_SHARE_READ,
                              NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return GetLastError();
    *handle = file;
    return ERROR_SUCCESS;
}

uint32_t swf_read(SWFHandle handle, void *bytes, uint32_t count, uint32_t *read_count) {
    DWORD actual;
    if (!ReadFile(handle, bytes, count, &actual, NULL)) {
        DWORD error = GetLastError();
        if (error != ERROR_HANDLE_EOF) return error;
        actual = 0;
    }
    *read_count = actual;
    return ERROR_SUCCESS;
}

uint32_t swf_write(SWFHandle handle, const void *bytes, uint32_t count) {
    const uint8_t *current = bytes;
    while (count) {
        DWORD written;
        if (!WriteFile(handle, current, count, &written, NULL)) return GetLastError();
        if (!written) return ERROR_WRITE_FAULT;
        current += written;
        count -= written;
    }
    return ERROR_SUCCESS;
}

uint32_t swf_seek(SWFHandle handle, int32_t origin, int64_t distance, uint64_t *offset) {
    DWORD method;
    switch (origin) {
        case SWF_FROM_BEGIN: method = FILE_BEGIN; break;
        case SWF_FROM_CURRENT: method = FILE_CURRENT; break;
        case SWF_FROM_END: method = FILE_END; break;
        default: return ERROR_INVALID_PARAMETER;
    }
    LARGE_INTEGER move, position;
    move.QuadPart = distance;
    if (!SetFilePointerEx(handle, move, &position, method)) return GetLastError();
    *offset = (uint64_t)position.QuadPart;
    return ERROR_SUCCESS;
}

uint32_t swf_flush(SWFHandle handle) {
    return FlushFileBuffers(handle) ? ERROR_SUCCESS : GetLastError();
}

uint32_t swf_close(SWFHandle handle) {
    return CloseHandle(handle) ? ERROR_SUCCESS : GetLastError();
}

uint32_t swf_entry_kind(const uint16_t *path, int32_t *kind) {
    DWORD attributes = GetFileAttributesW((LPCWSTR)path);
    if (attributes == INVALID_FILE_ATTRIBUTES || (attributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
        DWORD error = attributes == INVALID_FILE_ATTRIBUTES ? GetLastError() : ERROR_SUCCESS;
        // GetFileAttributesW unterstützt eine UNC-Freigabe ohne Unterpfad nicht.
        if (error && error != ERROR_BAD_NETPATH && error != ERROR_INVALID_NAME) return error;
        HANDLE file = CreateFileW((LPCWSTR)path, FILE_READ_ATTRIBUTES,
                                  FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                                  FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
        if (file == INVALID_HANDLE_VALUE) return GetLastError();
        FILE_ATTRIBUTE_TAG_INFO info;
        error = GetFileInformationByHandleEx(file, FileAttributeTagInfo, &info, sizeof(info)) ? ERROR_SUCCESS : GetLastError();
        CloseHandle(file);
        if (error) return error;
        attributes = info.FileAttributes;
        if (is_cloud_entry(info.ReparseTag)) attributes &= ~FILE_ATTRIBUTE_REPARSE_POINT;
    }
    if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) *kind = SWF_ENTRY_REPARSE_POINT;
    else if (attributes & FILE_ATTRIBUTE_DIRECTORY) *kind = SWF_ENTRY_DIRECTORY;
    else *kind = SWF_ENTRY_FILE;
    return ERROR_SUCCESS;
}

uint32_t swf_create_directory_exclusive(const uint16_t *path) {
    return CreateDirectoryW((LPCWSTR)path, NULL) ? ERROR_SUCCESS : GetLastError();
}

uint32_t swf_remove_file(const uint16_t *path) {
    return DeleteFileW((LPCWSTR)path) ? ERROR_SUCCESS : GetLastError();
}

uint32_t swf_publish(const uint16_t *from, const uint16_t *to, int32_t replace_existing) {
    DWORD flags = MOVEFILE_WRITE_THROUGH | (replace_existing ? MOVEFILE_REPLACE_EXISTING : 0);
    if (MoveFileExW((LPCWSTR)from, (LPCWSTR)to, flags)) return ERROR_SUCCESS;
    DWORD error = GetLastError();
    // Ein vorhandener Ordner kann bei MoveFileExW auch ACCESS_DENIED liefern.
    if (!replace_existing && error == ERROR_ACCESS_DENIED && GetFileAttributesW((LPCWSTR)to) != INVALID_FILE_ATTRIBUTES) {
        return ERROR_ALREADY_EXISTS;
    }
    return error;
}

uint32_t swf_lock(const uint16_t *path, SWFHandle *handle) {
    // Den Lock-Dateinamen während der Sperre vor Löschen und Austausch schützen.
    HANDLE file = CreateFileW((LPCWSTR)path, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                              NULL, OPEN_ALWAYS, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) return GetLastError();
    DWORD error = regular_file(file, TRUE);
    if (!error) {
        OVERLAPPED range = {0};
        if (!LockFileEx(file, LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY, 0, 1, 0, &range)) {
            error = GetLastError();
        }
    }
    if (error) {
        CloseHandle(file);
        return error;
    }
    *handle = file;
    return ERROR_SUCCESS;
}

void swf_unlock(SWFHandle handle) {
    OVERLAPPED range = {0};
    UnlockFileEx(handle, 0, 1, 0, &range);
    CloseHandle(handle);
}
