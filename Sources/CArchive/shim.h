#pragma once
#include <archive.h>
#include <archive_entry.h>

// libarchive definiert den Dateityp je nach C-Laufzeit unterschiedlich.
static inline int savage_archive_kind(struct archive_entry *entry) {
    if (archive_entry_is_encrypted(entry) ||
        archive_entry_hardlink_w(entry) || archive_entry_symlink_w(entry))
        return 0;
    switch (archive_entry_filetype(entry)) {
        case AE_IFREG: return 1;
        case AE_IFDIR: return 2;
        default: return 0;
    }
}

#if defined(_WIN32) && !defined(__CYGWIN__)
#include <locale.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    int previous_mode;
    char *previous_ctype;
} SavageArchiveLocale;

// Der 7z-Reader konvertiert UTF-16LE-Namen bereits beim Lesen des Headers
// in die C-Locale. Beschränke UTF-8 auf den synchronen Aufruf dieses Threads.
static inline int savage_archive_begin_utf8_locale(SavageArchiveLocale *scope) {
    scope->previous_mode = _configthreadlocale(_ENABLE_PER_THREAD_LOCALE);
    if (scope->previous_mode == -1) return 0;
    const char *current = setlocale(LC_CTYPE, NULL);
    scope->previous_ctype = current ? _strdup(current) : NULL;
    if (!scope->previous_ctype || !setlocale(LC_CTYPE, ".UTF8")) {
        free(scope->previous_ctype);
        _configthreadlocale(scope->previous_mode);
        return 0;
    }
    return 1;
}

static inline void savage_archive_end_utf8_locale(SavageArchiveLocale *scope) {
    setlocale(LC_CTYPE, scope->previous_ctype);
    free(scope->previous_ctype);
    _configthreadlocale(scope->previous_mode);
}
#endif
