#include "WindowsRuntime.h"

#ifndef _M_X64
#error The Windows updater requires the MSVC x64 ABI.
#endif

#include <algorithm>
#include <bcrypt.h>
#include <objbase.h>
#include <shellapi.h>
#include <shlobj.h>
#include <utility>

// Export hält die Kennung auch bei Linkeroptimierung in allen drei Programmen.
#ifdef SAVAGE_UPDATE_TESTING
extern "C" __declspec(dllexport) const char savageBuildKind[] = "SavageModPlayer-Update-Testing";
#else
extern "C" __declspec(dllexport) const char savageBuildKind[] = "SavageModPlayer-Update-Production";
#endif

namespace savage::update {
namespace {

DWORD attributes(const fs::path &path) {
    return GetFileAttributesW(nativePath(path).c_str());
}

void requireKind(const fs::path &path, bool directory) {
    const auto flags = attributes(path);
    if (flags == INVALID_FILE_ATTRIBUTES || (flags & FILE_ATTRIBUTE_REPARSE_POINT) ||
        ((flags & FILE_ATTRIBUTE_DIRECTORY) != 0) != directory)
        throw Error(directory ? "installation_directory" : "installation_file");
}

void requireFileHandle(HANDLE file) {
    BY_HANDLE_FILE_INFORMATION information{};
    if (!GetFileInformationByHandle(file, &information) ||
        information.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY))
        throw Error("installation_file");
}

fs::path executablePath() {
    std::wstring name(32768, L'\0');
    const DWORD length = GetModuleFileNameW(nullptr, name.data(), static_cast<DWORD>(name.size()));
    if (length == 0 || length >= name.size()) throw Error("installation_directory");
    name.resize(length);
    return fs::path(name);
}

std::wstring quote(std::wstring_view argument) {
    if (!argument.empty() && argument.find_first_of(L" \t\n\v\"") == std::wstring_view::npos)
        return std::wstring(argument);
    std::wstring result = L"\"";
    std::size_t backslashes = 0;
    for (const auto c : argument) {
        if (c == L'\\') {
            ++backslashes;
        } else {
            result.append(c == L'"' ? 2 * backslashes + 1 : backslashes, L'\\');
            result += c;
            backslashes = 0;
        }
    }
    result.append(2 * backslashes, L'\\');
    return result + L'"';
}

} // namespace

Handle::Handle(Handle &&other) noexcept : handle(std::exchange(other.handle, INVALID_HANDLE_VALUE)) {}

Handle &Handle::operator=(Handle &&other) noexcept {
    if (this != &other) {
        reset();
        handle = std::exchange(other.handle, INVALID_HANDLE_VALUE);
    }
    return *this;
}

void Handle::reset() {
    if (*this) CloseHandle(handle);
    handle = INVALID_HANDLE_VALUE;
}

TemporaryPath::TemporaryPath(fs::path path, bool isDirectory) : target(std::move(path)), directory(isDirectory) {
    if (directory && !CreateDirectoryW(nativePath(target).c_str(), nullptr)) throw Error("create_directory");
}

TemporaryPath::~TemporaryPath() {
    if (!owned) return;
    if (directory) {
        std::error_code error;
        const fs::path directoryPath(nativePath(target));
        for (unsigned attempt = 0; attempt < 6; ++attempt) {
            if (attempt) Sleep(50 * attempt);
            fs::remove_all(directoryPath, error);
            if (error.value() != ERROR_SHARING_VIOLATION && error.value() != ERROR_ACCESS_DENIED) break;
        }
    } else {
        DeleteFileW(nativePath(target).c_str());
    }
}

std::wstring wide(std::string_view text) {
    if (text.empty()) return {};
    const int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
        static_cast<int>(text.size()), nullptr, 0);
    if (!size) throw Error("invalid_utf8");
    std::wstring result(size, L'\0');
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()),
        result.data(), size);
    return result;
}

std::string narrow(std::wstring_view text) {
    if (text.empty()) return {};
    const int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
        static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
    if (!size) throw Error("invalid_utf8");
    std::string result(size, '\0');
    WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()),
        result.data(), size, nullptr, nullptr);
    return result;
}

std::wstring nativePath(const fs::path &path) {
    auto absolute = path.native();
    if (!path.is_absolute() || absolute.rfind(L"\\\\?\\", 0) == 0) return absolute;
    std::replace(absolute.begin(), absolute.end(), L'/', L'\\');
    if (absolute.rfind(L"\\\\", 0) == 0) return L"\\\\?\\UNC\\" + absolute.substr(2);
    return L"\\\\?\\" + absolute;
}

void checkSetupBundle(std::string_view candidate) {
    // Die temporäre Launcher-Kopie prüft nur das Paket direkt neben sich.
    // Es gibt weder einen frei wählbaren Programmpfad noch einen Schreibzugriff auf active.json.
    const auto root = executablePath().parent_path();
    requireDirectory(root);
    requireDirectory(root / L"versions");
    const auto directory = versionDirectory(root, candidate);
    verifyBundle(directory, candidate);
    preflight(directory);
}

fs::path installRoot() {
    const auto root = executablePath().parent_path();
    requireDirectory(root);
#ifndef SAVAGE_UPDATE_TESTING
    PWSTR localAppData = nullptr;
    if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &localAppData)))
        throw Error("installation_directory");
    const auto expected = fs::path(localAppData) / L"Programs" / L"SavageModPlayer";
    CoTaskMemFree(localAppData);
    requireDirectory(expected.parent_path());
    if (CompareStringOrdinal(root.c_str(), -1, expected.c_str(), -1, TRUE) != CSTR_EQUAL)
        throw Error("installation_directory");
#endif
    requireDirectory(root / L"versions");
    return root;
}

fs::path versionDirectory(const fs::path &root, std::string_view versionText) {
    version(versionText);
    const auto directory = root / L"versions" / wide(versionText);
    requireDirectory(directory);
    return directory;
}

void requireDirectory(const fs::path &path) { requireKind(path, true); }

bool exists(const fs::path &path) {
    if (attributes(path) != INVALID_FILE_ATTRIBUTES) return true;
    const DWORD error = GetLastError();
    if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND) return false;
    throw Error("installation_file");
}

void requireFile(const fs::path &path) { requireKind(path, false); }

std::string readSmallFile(const fs::path &path, std::size_t limit) {
    Handle file(CreateFileW(nativePath(path).c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE, nullptr,
        OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
    if (!file) throw Error("read_file");
    requireFileHandle(file.get());
    LARGE_INTEGER size{};
    if (!GetFileSizeEx(file.get(), &size) || size.QuadPart < 0 ||
        static_cast<unsigned long long>(size.QuadPart) > limit) throw Error("file_size");
    std::string data(static_cast<std::size_t>(size.QuadPart), '\0');
    DWORD count = 0;
    if (!ReadFile(file.get(), data.data(), static_cast<DWORD>(data.size()), &count, nullptr) ||
        count != data.size()) throw Error("read_file");
    return data;
}

void writeAll(HANDLE file, const char *data, std::size_t size) {
    while (size) {
        DWORD count = 0;
        const DWORD length = static_cast<DWORD>(std::min<std::size_t>(size, 65536));
        if (!WriteFile(file, data, length, &count, nullptr) || count == 0) throw Error("write_file");
        data += count;
        size -= count;
    }
}

Handle createNewFile(const fs::path &path) {
    Handle file(CreateFileW(nativePath(path).c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr));
    if (!file) throw Error("create_file");
    return file;
}

Handle createDownload(const fs::path &path) {
    Handle file(CreateFileW(nativePath(path).c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr,
        CREATE_NEW, FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, nullptr));
    if (!file) throw Error("create_file");
    return file;
}

std::wstring randomId() {
    unsigned char bytes[16]{};
    if (BCryptGenRandom(nullptr, bytes, sizeof(bytes), BCRYPT_USE_SYSTEM_PREFERRED_RNG) < 0)
        throw Error("system");
    std::wstring result;
    result.reserve(2 * sizeof(bytes));
    constexpr wchar_t hex[] = L"0123456789abcdef";
    for (const auto byte : bytes) {
        result += hex[byte >> 4];
        result += hex[byte & 15];
    }
    return result;
}

Handle takeLock(const fs::path &root, const wchar_t *name) {
    const auto lockfile = root / name;
    const auto deadline = GetTickCount64() + startupTimeoutMs + 5000;
    for (;;) {
        Handle lock(CreateFileW(nativePath(lockfile).c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_ALWAYS,
            FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
        if (lock) {
            requireFileHandle(lock.get());
            return lock;
        }
        if (GetLastError() != ERROR_SHARING_VIOLATION || GetTickCount64() >= deadline)
            throw Error("installation_busy");
        Sleep(100);
    }
}

std::optional<State> readState(const fs::path &root) {
    const auto target = root / L"active.json";
    if (!savage::update::exists(target)) return std::nullopt;
    return parseState(readSmallFile(target, 4096));
}

void writeState(const fs::path &root, const State &state) {
    const auto target = root / L"active.json";
    if (savage::update::exists(target)) requireFile(target);
    const auto temporary = root / (L".active-" + randomId());
    auto file = createNewFile(temporary);
    TemporaryPath cleanup(temporary, false);
    try {
        const auto data = encodeState(state);
        writeAll(file.get(), data.data(), data.size());
        if (!FlushFileBuffers(file.get())) throw Error("write_state");
        file.reset();
        const auto sourceName = nativePath(temporary);
        const auto targetName = nativePath(target);
        const auto deadline = GetTickCount64() + 500;
        while (!MoveFileExW(sourceName.c_str(), targetName.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
            if (GetLastError() != ERROR_SHARING_VIOLATION || GetTickCount64() >= deadline) throw Error("write_state");
            Sleep(25);
        }
        cleanup.release();
    } catch (...) {
        file.reset();
        throw;
    }
}

void verifyBundle(const fs::path &directory, std::string_view expectedVersion) {
    auto packagedVersion = readSmallFile(directory / L"VERSION", 128);
    while (!packagedVersion.empty() && (packagedVersion.back() == '\n' || packagedVersion.back() == '\r'))
        packagedVersion.pop_back();
    version(packagedVersion);
    if (packagedVersion != expectedVersion) throw Error("bundle_version");
    requireFile(directory / L"savage-mod-player.exe");
    requireFile(directory / L"savage-desktop-engine.exe");
    requireFile(directory / L"savage-cli.exe");
}

std::vector<std::wstring> processArguments() {
    int count = 0;
    auto **arguments = CommandLineToArgvW(GetCommandLineW(), &count);
    if (!arguments) throw Error("arguments");
    std::vector<std::wstring> result(arguments + 1, arguments + count);
    LocalFree(arguments);
    return result;
}

Handle startProgram(const fs::path &exe, const std::vector<std::wstring> &arguments,
    DWORD flags, bool inherit, const fs::path *workingDirectory, HANDLE job) {
    requireFile(exe);
    std::wstring command = quote(exe.native());
    for (const auto &argument : arguments) command += L" " + quote(argument);
    STARTUPINFOW startup{};
    startup.cb = sizeof(startup);
    if (inherit) {
        startup.dwFlags = STARTF_USESTDHANDLES;
        startup.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
        startup.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
        startup.hStdError = GetStdHandle(STD_ERROR_HANDLE);
    }
    PROCESS_INFORMATION process{};
    if (!CreateProcessW(exe.c_str(), command.data(), nullptr, nullptr, inherit,
            flags | (job ? CREATE_SUSPENDED : 0), nullptr,
            workingDirectory ? workingDirectory->c_str() : nullptr, &startup, &process))
        throw Error("start_process");
    Handle child(process.hProcess);
    Handle thread(process.hThread);
    if (job && (!AssignProcessToJobObject(job, child.get()) || ResumeThread(thread.get()) == static_cast<DWORD>(-1))) {
        TerminateProcess(child.get(), 1);
        throw Error("start_process");
    }
    return child;
}

DWORD processExitCode(HANDLE process) {
    DWORD code = 1;
    if (!GetExitCodeProcess(process, &code)) throw Error("start_process");
    return code;
}

void preflight(const fs::path &directory, const std::function<void()> &cancel) {
    Handle job(CreateJobObjectW(nullptr, nullptr));
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!job || !SetInformationJobObject(job.get(), JobObjectExtendedLimitInformation, &limits, sizeof(limits)))
        throw Error("self_test");
    SetEnvironmentVariableW(readyVariable, nullptr);
    const auto process = startProgram(directory / L"savage-mod-player.exe", {L"--update-self-test"},
        0, false, &directory, job.get());
    const auto deadline = GetTickCount64() + startupTimeoutMs;
    try {
        for (;;) {
            if (cancel) cancel();
            const auto outcome = WaitForSingleObject(process.get(), 100);
            if (outcome == WAIT_OBJECT_0 && processExitCode(process.get()) == 0) {
                // Die Engine kann ihre letzten Dateigriffe erst nach dem Qt-Prozess schließen.
                for (;;) {
                    JOBOBJECT_BASIC_ACCOUNTING_INFORMATION info{};
                    if (!QueryInformationJobObject(job.get(), JobObjectBasicAccountingInformation,
                            &info, sizeof(info), nullptr)) throw Error("self_test");
                    if (!info.ActiveProcesses) return;
                    if (cancel) cancel();
                    if (GetTickCount64() >= deadline) throw Error("self_test");
                    Sleep(25);
                }
            }
            if (outcome != WAIT_TIMEOUT || GetTickCount64() >= deadline) throw Error("self_test");
        }
    } catch (...) {
        TerminateJobObject(job.get(), 1);
        WaitForSingleObject(process.get(), 5000);
        throw;
    }
}

bool isGerman() { return PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_GERMAN; }

} // namespace savage::update
