#include "StartupReady.h"
#include "WindowsRuntime.h"

#include <cstdio>
#include <fstream>

int wmain() {
    using namespace savage::update;
    std::wstring name(32768, L'\0');
    const auto length = GetModuleFileNameW(nullptr, name.data(), static_cast<DWORD>(name.size()));
    if (length == 0 || length >= name.size()) return 1;
    name.resize(length);
    const auto directory = fs::path(name).parent_path();
    const auto options = processArguments();
    if (!options.empty() && options.front() == L"--update-self-test")
        return savage::update::exists(directory / L"self-test.fail") ? 1 : 0;
    if (!options.empty() && options.front() == L"--cli-probe") {
        std::puts(directory.filename().string().c_str());
        for (auto item = options.begin() + 1; item != options.end(); ++item)
            std::puts(narrow(*item).c_str());
        return 17;
    }
    if (options.size() == 1 && options.front() == L"--engine") return 83;
    if (savage::update::exists(directory / L"startup.busy")) return 84;
    if (savage::update::exists(directory / L"startup.fail")) return 1;
    if (savage::update::exists(directory / L"startup.forwarded")) return 82;
    if (savage::update::exists(directory / L"startup.hang")) Sleep(INFINITE);
    std::ofstream(directory / L"started.txt") << "started\n";
    signalStartupReady();
    Sleep(1000);
}
