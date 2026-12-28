#pragma once

#include "UpdateProtocol.h"

#include <filesystem>
#include <functional>
#include <optional>
#include <windows.h>

namespace savage::update {

namespace fs = std::filesystem;
inline constexpr auto readyVariable = L"SAVAGE_UPDATE_READY_EVENT";
inline constexpr auto startupProtocolVariable = L"SAVAGE_UPDATE_STARTUP_PROTOCOL";
inline constexpr DWORD startupTimeoutMs = 30000;

class Handle {
public:
    explicit Handle(HANDLE value = INVALID_HANDLE_VALUE) : handle(value) {}
    ~Handle() { reset(); }
    Handle(const Handle &) = delete;
    Handle &operator=(const Handle &) = delete;
    Handle(Handle &&other) noexcept;
    Handle &operator=(Handle &&other) noexcept;
    explicit operator bool() const { return handle && handle != INVALID_HANDLE_VALUE; }
    HANDLE get() const { return handle; }
    void reset();
private:
    HANDLE handle;
};

class TemporaryPath {
public:
    TemporaryPath(fs::path path, bool directory);
    ~TemporaryPath();
    TemporaryPath(const TemporaryPath &) = delete;
    TemporaryPath &operator=(const TemporaryPath &) = delete;
    const fs::path &path() const { return target; }
    void release() { owned = false; }
private:
    fs::path target;
    bool directory;
    bool owned = true;
};

std::wstring wide(std::string_view text);
std::string narrow(std::wstring_view text);
std::wstring nativePath(const fs::path &path);
void checkSetupBundle(std::string_view candidate);
fs::path installRoot();
fs::path versionDirectory(const fs::path &root, std::string_view versionText);
void requireDirectory(const fs::path &path);
bool exists(const fs::path &path);
void requireFile(const fs::path &path);
std::string readSmallFile(const fs::path &path, std::size_t limit);
void writeAll(HANDLE file, const char *data, std::size_t size);
Handle createNewFile(const fs::path &path);
Handle createDownload(const fs::path &path);
std::wstring randomId();
Handle takeLock(const fs::path &root, const wchar_t *name = L"update.lock");
std::optional<State> readState(const fs::path &root);
void writeState(const fs::path &root, const State &state);
void verifyBundle(const fs::path &directory, std::string_view expectedVersion);
std::vector<std::wstring> processArguments();
Handle startProgram(const fs::path &exe, const std::vector<std::wstring> &arguments,
    DWORD flags = 0, bool inherit = false, const fs::path *workingDirectory = nullptr, HANDLE job = nullptr);
DWORD processExitCode(HANDLE process);
void preflight(const fs::path &directory, const std::function<void()> &cancel = {});
bool isGerman();

} // namespace savage::update
