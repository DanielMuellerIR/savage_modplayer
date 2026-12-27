#include "UpdateManifest.h"

#include <cstdlib>
#include <fstream>
#include <iostream>

using namespace savage::update;

namespace {
void require(bool condition, const char *description) {
    if (condition) return;
    std::cerr << description << '\n';
    std::exit(1);
}

template<typename Work>
void reject(Work work, std::string_view code) {
    try {
        work();
    } catch (const Error &error) {
        require(error.what() == code, error.what());
        return;
    }
    require(false, "An invalid input was accepted");
}

void manifestChecks() {
    constexpr std::string_view raw =
        R"({"schema":1,"product":"savage-mod-player","platform":"windows","arch":"x64","package":"zip","version":"1.2.3","url":"https://github.com/x.zip","size":10,"sha256":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","notes":"English","notes_de":"\u00c4nderungen"})";
    constexpr auto sig = "0OejxBBQ5bYv2BU+9hEQtN9rH5x4JDWhmIxgf47MxHtCBp+Dp92jnvQnfEIayhyuCuoAxDRAafqnCAgb3O7gAQ==";
    constexpr auto key = "11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=";
    const auto manifest = verifyManifest(raw, sig, key, true);
    require(manifest.version == "1.2.3" && manifest.size == 10 && manifest.notes == u8"Änderungen",
        "Signed manifest not decoded");
    require(verifyManifest(raw, sig, key, false).notes == "English", "English notes missing");
    requireOffer(parseObject(encodeOffer(manifest)), manifest);
    auto stale = parseObject(encodeOffer(manifest));
    stale.at("size") = std::uint64_t{11};
    reject([&] { requireOffer(stale, manifest); }, "offer_changed");
    reject([&] { verifyManifest(std::string(raw) + "\n", sig, key, true); }, "signature");
    reject([&] { verifyManifest("not JSON", sig, key, true); }, "signature");
    reject([&] { verifyManifest(raw, "", key, true); }, "signature");
}

void stateChecks() {
    State stable{"1.2.3", "1.2.2", "", false, {}};
    require(parseState(encodeState(stable)).active == "1.2.3", "Stable version did not round-trip");
    require(eligible(stable, "1.12.0"), "Version comparison is not numeric");
    require(!eligible(stable, "1.2.3"), "Equal release was accepted");
    stable.rejected = "1.3.0";
    require(!eligible(stable, "1.2.9"), "Rejected release floor was lost");
    stable.rejected.clear();
    stable.pending = true;
    stable.attempt = "0123456789abcdef0123456789abcdef";
    require(parseState(encodeState(stable)).attempt == stable.attempt, "Startup attempt did not round-trip");
    require(!eligible(stable, "1.4.0"), "A second update was allowed while pending");
    stable.pending = false;
    reject([&] { parseState(encodeState(stable)); }, "invalid_state");
    reject([] { version("1.02.3"); }, "invalid_version");
    reject([] { version("1.2.3.4"); }, "invalid_version");
    reject([] { parseObject(R"({"v":1,"v":true})"); }, "invalid_json");
    reject([] { parseObject(R"({"v":"\ud800"})"); }, "invalid_json");
    require(stringField(parseObject(R"({"v":"\ud83c\udfb5"})"), "v") == u8"🎵", "Invalid surrogate decoding");
}

void archiveChecks(const char *table) {
    std::ifstream input(table);
    std::string line;
    unsigned count = 0;
    while (std::getline(input, line)) {
        const auto separator = line.find('\t');
        require(separator != std::string::npos, "Malformed path case");
        const auto rule = line.substr(0, separator), path = line.substr(separator + 1);
        require(rule == "both" || rule == "helper" || rule == "reject", "Unknown path rule");
        if (rule == "reject") reject([&] { archivePath(path, false); }, "archive_path");
        else require(!archivePath(path, false).empty(), path.c_str());
        ++count;
    }
    require(input.eof() && count, "Missing package path table");
    require(archivePath("qml/QtQuick/Controls/", true).size() == 3, "Valid directory rejected");
    require(archivePath("LICENSES/License text.txt", false).size() == 2, "Valid file rejected");
    for (const auto path : {"../escape", "/absolute", "C:/file", "dir\\backslash", "Dir//double", "dir/trailing ",
            "dir/a.", "dir/COM1.txt", "dir/PRN .txt", "dir/file:stream", "dir/REP~1", "dir/\t", "dir/."})
        reject([&] { archivePath(path, false); }, "archive_path");
}
} // namespace

int main(int argc, char **argv) {
    require(argc == 2, "Expected package path table");
    setupCrypto();
    manifestChecks();
    stateChecks();
    archiveChecks(argv[1]);
}
