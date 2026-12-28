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

enum class Startup { confirmed, failed, forwarded, badArguments, profileBusy, retry };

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
    try { writeState(root, state); }
    catch (const Error &) { return Startup::retry; }
    if (!SetEnvironmentVariableW(readyVariable, name.c_str())) throw Error("startup_event");
    if (!SetEnvironmentVariableW(startupProtocolVariable, L"2")) {
        SetEnvironmentVariableW(readyVariable, nullptr);
        throw Error("startup_protocol");
    }

    Handle process;
    try {
        process = startProgram(directory / L"savage-mod-player.exe", arguments,
            0, false, nullptr, job.get());
    } catch (const Error &) {
        SetEnvironmentVariableW(readyVariable, nullptr);
        SetEnvironmentVariableW(startupProtocolVariable, nullptr);
        return Startup::failed;
    }
    SetEnvironmentVariableW(readyVariable, nullptr);
    SetEnvironmentVariableW(startupProtocolVariable, nullptr);
    const HANDLE handles[] = {process.get(), ready.get()};
    const auto result = WaitForMultipleObjects(2, handles, FALSE, startupTimeoutMs);
    if (result == WAIT_OBJECT_0) {
        const auto code = processExitCode(process.get());
        if (code == 82 || code == 83 || code == 84) {
            state.attempt.clear();
            // Der gespeicherte Versuch bleibt auch bei einer Schreibsperre wiederholbar.
            try { writeState(root, state); } catch (const Error &) {}
            if (code == 83) return Startup::badArguments;
            if (code == 84) return Startup::profileBusy;
            return Startup::forwarded;
        }
    }
    if (result != WAIT_OBJECT_0 + 1 || WaitForSingleObject(process.get(), 0) != WAIT_TIMEOUT) {
        TerminateJobObject(job.get(), 1);
        WaitForSingleObject(process.get(), 5000);
        return Startup::failed;
    }

    // Solange die Zusage nicht gespeichert ist, beendet ein Launcher-Absturz auch die gestartete App.
    state.attempt.clear();
    state.pending = false;
    try { writeState(root, state); }
    catch (const Error &) {
        TerminateJobObject(job.get(), 1);
        WaitForSingleObject(process.get(), 5000);
        return Startup::retry;
    }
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
        // Qt erlaubt auch mehrere Kurzoptionen in einem Argument, etwa -hv.
        if (arg.size() > 1 && arg[0] == L'-' && arg.find_first_not_of(L"h?v", 1) == std::wstring::npos)
            return true;
        if (arg == L"--help" || arg == L"--help-all" || arg == L"--version" || arg == L"--update-self-test" ||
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
    const auto result = directory.empty() ? Startup::failed : startPending(root, directory, *state, arguments);
    if (result == Startup::confirmed || result == Startup::forwarded) return;
    if (result == Startup::badArguments || result == Startup::profileBusy) {
        lock.reset();
        if (result == Startup::badArguments)
            notify(L"Ungültige Startparameter. Prüfe den Aufruf.", L"Invalid arguments. Check the command line.");
        else
            notify(L"Die Sammlung ist gesperrt oder nicht beschreibbar. Die Übergabe wurde nicht bestätigt.",
                L"The library is locked or not writable. File forwarding was not confirmed.");
        return;
    }
    const auto previous = versionDirectory(root, state->previous);
    verifyBundle(previous, state->previous);
    if (result == Startup::retry) {
        startProgram(previous / L"savage-mod-player.exe", arguments);
        lock.reset();
        notify(L"Der Versionswechsel konnte nicht gespeichert werden. Die Vorversion läuft bis zum nächsten Versuch.",
            L"Could not save the update state. The previous version is running until the next attempt.");
        return;
    }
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
        launchGui(installRoot(), arguments);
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
