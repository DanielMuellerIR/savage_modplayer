#include "WindowsGui.h"
#include "../update/StartupReady.h"

#include <QDebug>
#include <QDir>
#include <QProcess>
#include <QWindow>
#include <array>
#include <memory>
#include <windows.h>
#include <dwmapi.h>
#include <shlobj.h>

namespace savage::windows {

struct EngineJob::State {
    HANDLE job = nullptr;
    std::unique_ptr<unsigned char[]> attributesStorage;
    LPPROC_THREAD_ATTRIBUTE_LIST attributes = nullptr;
    STARTUPINFOEXW startup{};
    std::array<HANDLE, 3> pipes{};
    DWORD startupError = ERROR_SUCCESS;

    ~State() {
        if (attributes) DeleteProcThreadAttributeList(attributes);
        if (job) CloseHandle(job);
    }

    bool prepare() {
        job = CreateJobObjectW(nullptr, nullptr);
        if (!job) return false;
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
        limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof(limits)))
            return false;

        SIZE_T size = 0;
        InitializeProcThreadAttributeList(nullptr, 2, 0, &size);
        if (!size) return false;
        attributesStorage = std::make_unique<unsigned char[]>(size);
        auto list = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(attributesStorage.get());
        if (!InitializeProcThreadAttributeList(list, 2, 0, &size)) return false;
        attributes = list;
        return UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_JOB_LIST,
                                         &job, sizeof(job), nullptr, nullptr);
    }

    void modify(QProcess::CreateProcessArguments &args) {
        // Qt stellt die drei vererbbaren Pipes bereit. Die Attributliste bindet
        // den Worker schon beim Start an den Job und beschränkt die Vererbung.
        startup.StartupInfo = *args.startupInfo;
        startup.StartupInfo.cb = sizeof(startup);
        startup.lpAttributeList = attributes;
        pipes = {startup.StartupInfo.hStdInput, startup.StartupInfo.hStdOutput, startup.StartupInfo.hStdError};
        if (!UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                       pipes.data(), sizeof(HANDLE) * pipes.size(), nullptr, nullptr)) {
            startupError = GetLastError();
            args.startupInfo = nullptr; // Erzwingt einen Startfehler, falls die Pipes nicht begrenzt werden können.
            return;
        }
        args.flags |= EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW;
        args.inheritHandles = true;
        args.startupInfo = &startup.StartupInfo;
    }
};

EngineJob::EngineJob() = default;
EngineJob::~EngineJob() = default;

bool EngineJob::start(QProcess &process, const QString &executable, QString &error, const QStringList &arguments) {
    state = std::make_unique<State>();
    if (!state->prepare()) {
        error = QString::number(GetLastError());
        state.reset();
        return false;
    }
    process.setCreateProcessArgumentsModifier([this](auto *arguments) { state->modify(*arguments); });
    process.start(executable, arguments);
    if (state->startupError != ERROR_SUCCESS) {
        error = QString::number(state->startupError);
        return false;
    }
    return true; // Normale Startfehler meldet QProcess über errorOccurred.
}

void signalStartupReady() {
    savage::update::signalStartupReady();
}

void setTitleBarTheme(QWindow &window, bool dark) {
    if (!window.isVisible()) return;
    const auto hwnd = reinterpret_cast<HWND>(window.winId());
    const BOOL useDarkMode = dark ? TRUE : FALSE;
    const auto result = DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE,
                                              &useDarkMode, sizeof(useDarkMode));
    if (FAILED(result)) qWarning() << "DWM-Fensterthema konnte nicht gesetzt werden:" << Qt::hex << result;
}

bool revealInExplorer(const QString &path) {
    const auto nativePath = QDir::toNativeSeparators(path).toStdWString();
    PIDLIST_ABSOLUTE item = nullptr;
    if (FAILED(SHParseDisplayName(nativePath.c_str(), nullptr, &item, 0, nullptr))) return false;
    const auto result = SHOpenFolderAndSelectItems(item, 0, nullptr, 0);
    CoTaskMemFree(item);
    return SUCCEEDED(result);
}

} // namespace savage::windows
