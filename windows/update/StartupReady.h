#pragma once

#include <windows.h>

namespace savage::update {

// Erst signalisieren, nachdem die Hauptansicht sichtbar ist und die Engine den Start bestätigt hat.
inline void signalStartupReady() {
    wchar_t name[128]{};
    const auto size = GetEnvironmentVariableW(L"SAVAGE_UPDATE_READY_EVENT", name,
        static_cast<DWORD>(sizeof(name) / sizeof(*name)));
    if (!size || size >= sizeof(name) / sizeof(*name)) return;
    const auto event = OpenEventW(EVENT_MODIFY_STATE, FALSE, name);
    if (!event) return;
    SetEvent(event);
    CloseHandle(event);
    SetEnvironmentVariableW(L"SAVAGE_UPDATE_READY_EVENT", nullptr);
}

} // namespace savage::update
