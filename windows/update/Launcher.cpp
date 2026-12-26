#include "WindowsRuntime.h"

namespace savage::update {
namespace {

#ifndef SAVAGE_CLI_LAUNCHER

void notify(const wchar_t *german, const wchar_t *english) {
#ifdef SAVAGE_UPDATE_TESTING
    OutputDebugStringW(english);
    (void)german;
#else
    MessageBoxW(nullptr, isGerman() ? german : english, L"Savage Mod Player", MB_OK | MB_ICONWARNING | MB_SETFOREGROUND);
#endif
}

void initialize(const fs::path &root, const std::string &candidate) {
    const auto lock = takeLock(root);
    const auto state = readState(root);
    const auto directory = versionDirectory(root, candidate);
    verifyBundle(directory, candidate);
    if (state && state->active == candidate) return;
    if (state && !eligible(*state, candidate)) throw Error("not_newer");
    preflight(directory);
    if (state) writeState(root, {candidate, state->active, state->rejected, true, {}});
    else writeState(root, {candidate, {}, {}, false, {}});
}

enum class Startup { confirmed, failed, forwarded };

Startup startPending(const fs::path &root, const fs::path &directory, State state,
    const std::vector<std::wstring> &arguments) {
    state.attempt = narrow(randomId());
    const std::wstring name = L"Local\\SavageModPlayer-Startup-" + wide(state.attempt);
    const Handle ready(CreateEventW(nullptr, TRUE, FALSE, name.c_str()));
    if (!ready || GetLastError() == ERROR_ALREADY_EXISTS) throw Error("startup_event");
    const Handle job(CreateJobObjectW(nullptr, nullptr));
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!job || !SetInformationJobObject(job.get(), JobObjectExtendedLimitInformation, &limits, sizeof(limits)))
        throw Error("startup_job");
    writeState(root, state);
    if (!SetEnvironmentVariableW(readyVariable, name.c_str())) throw Error("startup_event");

    Handle process;
    try {
        process = startProgram(directory / L"savage-mod-player.exe", arguments,
            0, false, nullptr, job.get());
    } catch (const Error &) {
        SetEnvironmentVariableW(readyVariable, nullptr);
        return Startup::failed;
    }
    SetEnvironmentVariableW(readyVariable, nullptr);
    const HANDLE handles[] = {process.get(), ready.get()};
    const auto result = WaitForMultipleObjects(2, handles, FALSE, startupTimeoutMs);
    if (result == WAIT_OBJECT_0 && processExitCode(process.get()) == 82) {
        state.attempt.clear();
        writeState(root, state);
        return Startup::forwarded;
    }
    if (result != WAIT_OBJECT_0 + 1 || WaitForSingleObject(process.get(), 0) != WAIT_TIMEOUT) {
        TerminateJobObject(job.get(), 1);
        WaitForSingleObject(process.get(), 5000);
        return Startup::failed;
    }

    // Solange die Zusage nicht gespeichert ist, beendet ein Launcher-Absturz auch die gestartete App.
    state.attempt.clear();
    state.pending = false;
    writeState(root, state);
    limits.BasicLimitInformation.LimitFlags = 0;
    if (!SetInformationJobObject(job.get(), JobObjectExtendedLimitInformation, &limits, sizeof(limits))) {
        TerminateJobObject(job.get(), 1);
        WaitForSingleObject(process.get(), 5000);
        return Startup::failed;
    }
    return Startup::confirmed;
}

// Diagnoseaufrufe öffnen kein reguläres Fenster. Sie können das Startsignal
// nicht senden und dürfen daher keinen Versionswechsel bestätigen oder verwerfen.
bool diagnosticInvocation(const std::vector<std::wstring> &arguments) {
    for (const auto &arg : arguments) {
        if (arg == L"--") break;
        if (arg == L"-h" || arg == L"--help" || arg == L"--help-all" || arg == L"-?" ||
            arg == L"-v" || arg == L"--version" || arg == L"--update-self-test" ||
            arg == L"--render-video" || arg == L"--screenshot" || arg.rfind(L"--screenshot=", 0) == 0)
            return true;
    }
    return false;
}

void launchGui(const fs::path &root, const std::vector<std::wstring> &arguments) {
    auto lock = takeLock(root);
    const auto state = readState(root);
    if (!state) throw Error("invalid_state");
    SetEnvironmentVariableW(readyVariable, nullptr);
    if (!state->pending || diagnosticInvocation(arguments)) {
        const auto &selected = state->pending ? state->previous : state->active;
        const auto directory = versionDirectory(root, selected);
        verifyBundle(directory, selected);
        startProgram(directory / L"savage-mod-player.exe", arguments);
        return;
    }
    fs::path directory;
    try {
        directory = versionDirectory(root, state->active);
        verifyBundle(directory, state->active);
    } catch (const Error &) {
        // Auch fehlende Dateien in der neuen Version führen zum Rückfall.
        directory.clear();
    }
    if (!directory.empty() && startPending(root, directory, *state, arguments) != Startup::failed)
        return;
    const auto previous = versionDirectory(root, state->previous);
    verifyBundle(previous, state->previous);
    bool recorded = true;
    try {
        writeState(root, {state->previous, {}, state->active, false, {}});
    } catch (const Error &) {
        recorded = false;
    }
    startProgram(previous / L"savage-mod-player.exe", arguments);
    lock.reset();
    if (recorded) {
        notify(L"Die neue Version konnte nicht starten. Savage Mod Player verwendet wieder die vorherige Version.",
            L"The new version failed to start. Savage Mod Player has returned to the previous version.");
    } else {
        notify(L"Die vorherige Version wurde gestartet. Der Rückfall konnte nicht gespeichert werden.",
            L"The previous version started. Windows could not save the rollback.");
    }
}

#else

BOOL WINAPI consoleControl(DWORD event) {
    return event == CTRL_C_EVENT || event == CTRL_BREAK_EVENT;
}

DWORD launchCli(const fs::path &root, const std::vector<std::wstring> &arguments) {
    auto lock = takeLock(root);
    const auto state = readState(root);
    if (!state) throw Error("invalid_state");
    const auto &selected = state->pending ? state->previous : state->active;
    const auto directory = versionDirectory(root, selected);
    verifyBundle(directory, selected);
    SetEnvironmentVariableW(readyVariable, nullptr);
    SetConsoleCtrlHandler(consoleControl, TRUE);
    const auto process = startProgram(directory / L"savage-cli.exe", arguments, 0, true);
    lock.reset();
    if (WaitForSingleObject(process.get(), INFINITE) != WAIT_OBJECT_0) throw Error("start_process");
    return processExitCode(process.get());
}

#endif

} // namespace
} // namespace savage::update

#ifndef SAVAGE_CLI_LAUNCHER

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    using namespace savage::update;
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
    bool installer = false;
    try {
        const auto arguments = processArguments();
        if (!arguments.empty() && arguments.front() == L"--setup-check") {
            installer = true;
            if (arguments.size() != 2) throw Error("arguments");
            checkSetupBundle(narrow(arguments[1]));
            return 0;
        }
        installer = !arguments.empty() && arguments.front() == L"--initialize";
        const auto root = installRoot();
        if (installer) {
            if (arguments.size() != 2) throw Error("arguments");
            initialize(root, narrow(arguments[1]));
        } else {
            launchGui(root, arguments);
        }
        return 0;
    } catch (const std::exception &) {
        if (!installer) {
            notify(L"Savage Mod Player konnte nicht gestartet werden. Prüfe die Benutzerinstallation.",
                L"Savage Mod Player could not start. Check the per-user installation.");
        }
        return 1;
    }
}

#else

#include <cstdio>

int wmain() {
    using namespace savage::update;
    try {
        return static_cast<int>(launchCli(installRoot(), processArguments()));
    } catch (const std::exception &) {
        std::fputs(isGerman() ? "Die Savage-Mod-Player-CLI konnte nicht gestartet werden.\n" :
            "The Savage Mod Player CLI could not start.\n", stderr);
        return 1;
    }
}

#endif
