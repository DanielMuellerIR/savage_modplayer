#include "UpdateConfig.h"
#include "UpdateManifest.h"
#include "UpdateTransport.h"

#include <algorithm>
#include <archive.h>
#include <archive_entry.h>
#include <cerrno>
#include <cstdio>
#include <fstream>
#include <memory>

namespace savage::update {
namespace {

void print(std::string_view event) {
    std::fwrite(event.data(), 1, event.size(), stdout);
    std::fputc('\n', stdout);
    std::fflush(stdout);
}

void cancelled() {
    const auto input = GetStdHandle(STD_INPUT_HANDLE);
    if (!input || input == INVALID_HANDLE_VALUE || GetFileType(input) != FILE_TYPE_PIPE) return;
    DWORD waiting = 0;
    if (!PeekNamedPipe(input, nullptr, 0, nullptr, &waiting, nullptr) || waiting) throw Error("cancelled");
}

Object readOffer() {
    const auto input = GetStdHandle(STD_INPUT_HANDLE);
    std::string result;
    for (std::size_t index = 0; index < manifestLimit; ++index) {
        char c = 0;
        DWORD count = 0;
        if (input == INVALID_HANDLE_VALUE || !ReadFile(input, &c, 1, &count, nullptr) || !count)
            throw Error("offer_required");
        if (c == '\n') return parseObject(result);
        result += c;
    }
    throw Error("offer_required");
}

bool localizedGerman() {
    wchar_t language[3]{};
    if (GetEnvironmentVariableW(L"SAVAGE_DESKTOP_LANGUAGE", language, 3) == 2)
        return std::wstring_view(language) == L"de";
    return isGerman();
}

class Source {
public:
    explicit Source(fs::path fixtures) : local(std::move(fixtures)) {}

    bool configured() const {
        return *configuredPublicKey && (*configuredFeed || !local.empty());
    }

    Manifest manifest(const CheckCancel &cancel) const {
        std::string raw;
        std::string signature;
        load(configuredFeed, L"stable.json", manifestLimit,
            [&](std::string_view bytes) { raw += bytes; }, cancel);
        load(std::string(configuredFeed) + ".sig", L"stable.json.sig", 256,
            [&](std::string_view bytes) { signature += bytes; }, cancel);
        auto result = verifyManifest(raw, signature, configuredPublicKey, localizedGerman());
        validateUrl(result.url);
        return result;
    }

    void package(const Manifest &manifest, HANDLE file) const {
        std::uint64_t size = 0;
        unsigned percentage = 0;
        Digest digest;
        load(manifest.url, L"package.zip", manifest.size, [&](std::string_view bytes) {
            size += bytes.size();
            if (size > manifest.size) throw Error("package_size");
            digest.append(bytes);
            writeAll(file, bytes.data(), bytes.size());
            const auto next = static_cast<unsigned>(size * 100 / manifest.size);
            if (next != percentage) {
                percentage = next;
                print("{\"event\":\"progress\",\"value\":" + std::to_string(percentage / 100.0) + "}");
            }
        }, cancelled);
        if (size != manifest.size || digest.hex() != manifest.sha256) throw Error("package_digest");
    }

private:
    fs::path local;

    void load(std::string_view url, const wchar_t *fixture, std::uint64_t limit,
        const Receive &receive, const CheckCancel &cancel) const {
#ifdef SAVAGE_UPDATE_TESTING
        if (!local.empty()) {
            requireDirectory(local);
            const auto path = local / fixture;
            requireFile(path);
            std::ifstream input(path, std::ios::binary);
            if (!input) throw Error("network");
            std::uint64_t size = 0;
            char buffer[65536];
            do {
                cancel();
                input.read(buffer, sizeof(buffer));
                size += static_cast<std::uint64_t>(input.gcount());
                if (size > limit) throw Error("network_size");
                if (input.gcount()) receive(std::string_view(buffer, static_cast<std::size_t>(input.gcount())));
            } while (input);
            if (!input.eof()) throw Error("network");
            return;
        }
#else
        (void)fixture;
#endif
        downloadHttps(url, limit, receive, cancel);
    }
};

enum class Entry { file, implicitDirectory, directory };

void registerPath(std::map<std::string, Entry> &entries, const std::string &key,
    const fs::path &path, Entry entry) {
    auto [existing, inserted] = entries.emplace(key, entry);
    if (!inserted) {
        if (entry == Entry::file || existing->second == Entry::file ||
            (entry == Entry::directory && existing->second == Entry::directory)) throw Error("archive_duplicate");
        if (entry == Entry::directory) existing->second = entry;
        requireDirectory(path);
    } else if (entry != Entry::file && !CreateDirectoryW(nativePath(path).c_str(), nullptr)) {
        throw Error("create_directory");
    }
    if (entries.size() > archiveEntryLimit) throw Error("archive_size");
}

fs::path extractionPath(const fs::path &root, const char *name, bool directory,
    std::map<std::string, Entry> &entries) {
    if (!name) throw Error("archive_path");
    const auto parts = archivePath(name, directory);
    auto path = root;
    std::string normalized;
    for (auto part = parts.begin(); part != parts.end(); ++part) {
        path /= wide(*part);
        if (!normalized.empty()) normalized += '/';
        for (const auto c : *part)
            normalized += c >= 'A' && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c;
        const auto kind = part + 1 == parts.end() ? (directory ? Entry::directory : Entry::file) :
            Entry::implicitDirectory;
        registerPath(entries, normalized, path, kind);
    }
    return path;
}

struct ArchiveFile {
    HANDLE handle;
    char buffer[65536]{};
};

la_ssize_t readArchive(archive *input, void *client, const void **buffer) {
    auto &file = *static_cast<ArchiveFile *>(client);
    DWORD size = 0;
    if (!ReadFile(file.handle, file.buffer, sizeof(file.buffer), &size, nullptr)) {
        archive_set_error(input, EIO, "Cannot read the update package");
        return -1;
    }
    *buffer = file.buffer;
    return size;
}

la_int64_t seekArchive(archive *input, void *client, la_int64_t offset, int origin) {
    DWORD method = FILE_BEGIN;
    if (origin == SEEK_CUR) method = FILE_CURRENT;
    else if (origin == SEEK_END) method = FILE_END;
    else if (origin != SEEK_SET) return ARCHIVE_FAILED;
    LARGE_INTEGER distance{}, position{};
    distance.QuadPart = offset;
    const auto &file = *static_cast<const ArchiveFile *>(client);
    if (!SetFilePointerEx(file.handle, distance, &position, method)) {
        archive_set_error(input, EIO, "Cannot seek in the update package");
        return ARCHIVE_FAILED;
    }
    return position.QuadPart;
}

void extract(HANDLE package, const fs::path &directory) {
    // Übergib Win32-Handles per Callback, damit die CRTs von Helfer und libarchive keine Deskriptoren teilen.
    ArchiveFile source{package, {}};
    std::unique_ptr<archive, decltype(&archive_read_free)> input(archive_read_new(), archive_read_free);
    LARGE_INTEGER beginning{};
    if (!SetFilePointerEx(package, beginning, nullptr, FILE_BEGIN) || !input ||
        archive_read_support_filter_none(input.get()) != ARCHIVE_OK ||
        archive_read_support_format_zip_seekable(input.get()) != ARCHIVE_OK ||
        archive_read_set_seek_callback(input.get(), seekArchive) != ARCHIVE_OK ||
        archive_read_open2(input.get(), &source, nullptr, readArchive, nullptr, nullptr) != ARCHIVE_OK) throw Error("archive");

    std::size_t count = 0;
    std::uint64_t total = 0;
    std::map<std::string, Entry> entries;
    char buffer[65536];
    for (;;) {
        cancelled();
        archive_entry *header = nullptr;
        const int result = archive_read_next_header(input.get(), &header);
        if (result == ARCHIVE_EOF) break;
        if (result != ARCHIVE_OK || !header || ++count > archiveEntryLimit) throw Error("archive");
        const auto type = archive_entry_filetype(header);
        if ((type != AE_IFDIR && type != AE_IFREG) || archive_entry_symlink(header) || archive_entry_hardlink(header) ||
            archive_entry_is_encrypted(header) != 0 || !archive_entry_size_is_set(header)) throw Error("archive_entry");
        const auto declared = archive_entry_size(header);
        if (declared < 0 || static_cast<std::uint64_t>(declared) > extractedLimit - total ||
            (type == AE_IFDIR && declared != 0)) throw Error("archive_size");
        const auto path = extractionPath(directory, archive_entry_pathname_utf8(header), type == AE_IFDIR, entries);
        if (type == AE_IFDIR) continue;

        auto file = createNewFile(path);
        std::int64_t written = 0;
        for (;;) {
            cancelled();
            const auto read = archive_read_data(input.get(), buffer, sizeof(buffer));
            if (read == 0) break;
            if (read < 0 || read > declared - written) throw Error("archive_size");
            writeAll(file.get(), buffer, static_cast<std::size_t>(read));
            written += read;
        }
        if (written != declared) throw Error("archive_size");
        if (!FlushFileBuffers(file.get())) throw Error("write_file");
        total += static_cast<std::uint64_t>(written);
    }
    if (!count || archive_read_has_encrypted_entries(input.get()) > 0) throw Error("archive");
}

bool samePath(const fs::path &one, const fs::path &other) {
    return CompareStringOrdinal(one.c_str(), -1, other.c_str(), -1, TRUE) == CSTR_EQUAL;
}

State requireActive(const fs::path &root, const fs::path &bundle) {
    const auto state = readState(root);
    if (!state || state->pending || !samePath(versionDirectory(root, state->active), bundle))
        throw Error("not_active");
    verifyBundle(bundle, state->active);
    return *state;
}

void activate(const fs::path &root, const fs::path &bundle, const Manifest &manifest, HANDLE package) {
    cancelled();
    const auto lock = takeLock(root);
    const auto state = requireActive(root, bundle);
    if (!eligible(state, manifest.version)) throw Error("not_newer");
    const auto versions = root / L"versions";
    const auto target = versions / wide(manifest.version);
    if (savage::update::exists(target)) {
        // Ein abgeschlossener Pakettest kann einen Abbruch unmittelbar vor der Aktivierung überleben.
        requireDirectory(target);
        if (readSmallFile(target / L".savage-stage", 64) != manifest.sha256) throw Error("version_exists");
        verifyBundle(target, manifest.version);
        cancelled();
        preflight(target, cancelled);
    } else {
        TemporaryPath staging(versions / (L".stage-" + randomId()), true);
        {
            const auto marker = createNewFile(staging.path() / L".savage-stage");
            writeAll(marker.get(), manifest.sha256.data(), manifest.sha256.size());
            if (!FlushFileBuffers(marker.get())) throw Error("write_file");
        }
        extract(package, staging.path());
        verifyBundle(staging.path(), manifest.version);
        cancelled();
        preflight(staging.path(), cancelled);
        // Windows muss sämtliche exklusiven Dateihandles im Verzeichnis vor dem Umbenennen schließen.
        const auto from = nativePath(staging.path()), to = nativePath(target);
        for (unsigned attempt = 0; ; ++attempt) {
            cancelled();
            if (MoveFileExW(from.c_str(), to.c_str(), MOVEFILE_WRITE_THROUGH)) break;
            const auto error = GetLastError();
            if (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS) throw Error("version_exists");
            if (attempt >= 10 || (error != ERROR_SHARING_VIOLATION && error != ERROR_ACCESS_DENIED))
                throw Error("move_version");
            Sleep(25 * (attempt + 1));
        }
        staging.release();
    }

    cancelled();
    writeState(root, {manifest.version, state.active, state.rejected, true, {}});
    print("{\"event\":\"installed\",\"version\":" + jsonString(manifest.version) + "}");
}

// Nur eigene, unter der Installationssperre verwaiste Arbeitsverzeichnisse.
// Eine Umleitung im Baum oder ein unlesbarer Eintrag sperrt die Bereinigung.
void cleanStaging(const fs::path &versions) {
    std::error_code error;
    for (fs::directory_iterator it(versions, error), end; !error && it != end; it.increment(error)) {
        const auto &path = it->path();
        const auto name = path.filename().wstring();
        if (name.size() != 39 || name.rfind(L".stage-", 0) ||
            name.find_first_not_of(L"0123456789abcdef", 7) != std::wstring::npos) continue;
        try {
            requireDirectory(path);
            const auto marker = readSmallFile(path / L".savage-stage", 64);
            if (marker.size() != 64 || marker.find_first_not_of("0123456789abcdef") != std::string::npos) continue;
            bool safe = true;
            for (const auto &entry : fs::recursive_directory_iterator(nativePath(path))) {
                const auto attributes = GetFileAttributesW(entry.path().c_str());
                if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) { safe = false; break; }
            }
            if (!safe) continue;
            const auto directory = nativePath(path);
            const auto markerPath = fs::path(directory) / L".savage-stage";
            for (const auto &entry : fs::directory_iterator(directory)) {
                if (entry.path() != markerPath) fs::remove_all(entry.path());
            }
            // Erst wenn jeder Nutzdateipfad entfernt ist, die Zuordnung aufgeben.
            fs::remove(markerPath);
            fs::remove(directory);
        } catch (const Error &) {
            // Fremde oder unvollständig markierte Verzeichnisse bleiben unangetastet.
        } catch (const fs::filesystem_error &) {
            // Eine Freigabesperre kann bis zum nächsten Lauf bestehen bleiben.
        }
    }
}

void run(const std::vector<std::wstring> &arguments) {
    fs::path bundle;
    fs::path fixtures;
    std::wstring action;
    if (arguments.size() % 2 != 0) throw Error("arguments");
    for (std::size_t i = 0; i < arguments.size(); i += 2) {
        if (arguments[i] == L"--action" && action.empty()) action = arguments[i + 1];
        else if (arguments[i] == L"--bundle" && bundle.empty()) bundle = arguments[i + 1];
#ifdef SAVAGE_UPDATE_TESTING
        else if (arguments[i] == L"--fixtures" && fixtures.empty()) fixtures = arguments[i + 1];
#endif
        else throw Error("arguments");
    }
    if (bundle.empty() || (action != L"check" && action != L"install")) throw Error("arguments");

    const auto root = installRoot();
    // Der Launcher braucht update.lock nur kurz. Die Deinstallation nimmt
    // dagegen beide Sperren in derselben Reihenfolge wie der Helfer.
    Handle installation;
    if (action == L"install") installation = takeLock(root, L"install.lock");
    State state;
    {
        const auto lock = takeLock(root);
        state = requireActive(root, bundle);
        cleanStaging(root / L"versions");
    }
    const Source source(fixtures);
    if (!source.configured()) throw Error("disabled");
    setupCrypto();

    if (action == L"check") {
        const auto manifest = source.manifest([] {});
        const auto offer = eligible(state, manifest.version) ? encodeOffer(manifest) : "{}";
        print("{\"event\":\"offer\",\"offer\":" + offer + "}");
        return;
    }

    const auto offer = readOffer();
    cancelled();
    const auto manifest = source.manifest(cancelled);
    requireOffer(offer, manifest);
    if (!eligible(state, manifest.version)) throw Error("not_newer");
    const auto path = root / (L".download-" + randomId());
    const auto file = createDownload(path);
    source.package(manifest, file.get());
    activate(root, bundle, manifest, file.get());
}

} // namespace
} // namespace savage::update

int wmain() {
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
    using namespace savage::update;
    try {
        run(processArguments());
        return 0;
    } catch (const Error &error) {
        print("{\"event\":\"error\",\"code\":" + jsonString(error.what()) + "}");
    } catch (const std::exception &) {
        print("{\"event\":\"error\",\"code\":\"system\"}");
    }
    return 1;
}
