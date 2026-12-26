#include "UpdateTransport.h"

#include <algorithm>
#include <charconv>
#include <iterator>
#include <winhttp.h>

namespace savage::update {
namespace {

class InternetHandle {
public:
    explicit InternetHandle(HINTERNET value) : handle(value) {
        if (!handle) throw Error("network");
    }
    ~InternetHandle() { WinHttpCloseHandle(handle); }
    InternetHandle(const InternetHandle &) = delete;
    InternetHandle &operator=(const InternetHandle &) = delete;
    HINTERNET get() const { return handle; }
private:
    HINTERNET handle;
};

struct Url {
    std::wstring host;
    std::wstring path;
};

Url parseUrl(std::string_view raw) {
    if (raw.size() > 4096 || raw.substr(0, 8) != "https://" || raw.find_first_of("\\#") != std::string_view::npos ||
        !std::all_of(raw.begin(), raw.end(), [](unsigned char c) { return c > 32 && c < 127; }))
        throw Error("source");
    const auto authority = raw.substr(8, raw.find_first_of("/?", 8) - 8);
    if (authority.empty() || authority.find('@') != std::string_view::npos) throw Error("source");
    const auto input = wide(raw);
    URL_COMPONENTS parts{};
    parts.dwStructSize = sizeof(parts);
    parts.dwHostNameLength = static_cast<DWORD>(-1);
    parts.dwUserNameLength = static_cast<DWORD>(-1);
    parts.dwPasswordLength = static_cast<DWORD>(-1);
    parts.dwUrlPathLength = static_cast<DWORD>(-1);
    parts.dwExtraInfoLength = static_cast<DWORD>(-1);
    if (!WinHttpCrackUrl(input.c_str(), static_cast<DWORD>(input.size()), 0, &parts) ||
        parts.nScheme != INTERNET_SCHEME_HTTPS || parts.nPort != INTERNET_DEFAULT_HTTPS_PORT ||
        parts.dwUserNameLength || parts.dwPasswordLength || !parts.dwHostNameLength) throw Error("source");
    Url result{std::wstring(parts.lpszHostName, parts.dwHostNameLength), L"/"};
    std::transform(result.host.begin(), result.host.end(), result.host.begin(), [](wchar_t c) {
        return c >= L'A' && c <= L'Z' ? static_cast<wchar_t>(c - L'A' + L'a') : c;
    });
    if (result.host != L"github.com" && result.host != L"release-assets.githubusercontent.com" &&
        result.host != L"objects.githubusercontent.com" && result.host != L"danielmuellerir.github.io")
        throw Error("source");
    if (parts.dwUrlPathLength) result.path.assign(parts.lpszUrlPath, parts.dwUrlPathLength);
    if (parts.dwExtraInfoLength) result.path.append(parts.lpszExtraInfo, parts.dwExtraInfoLength);
    return result;
}

std::wstring header(HINTERNET request, DWORD id, bool required) {
    wchar_t result[4097]{};
    DWORD size = sizeof(result);
    if (WinHttpQueryHeaders(request, id, WINHTTP_HEADER_NAME_BY_INDEX, result, &size, WINHTTP_NO_HEADER_INDEX))
        return std::wstring(result, size / sizeof(wchar_t));
    if (!required && GetLastError() == ERROR_WINHTTP_HEADER_NOT_FOUND) return {};
    throw Error("network_header");
}

std::string location(const Url &url, std::string_view redirect) {
    if (redirect.substr(0, 2) == "//") return "https:" + std::string(redirect);
    if (redirect.find(':') != std::string_view::npos || redirect.substr(0, 8) == "https://")
        return std::string(redirect);
    const auto host = "https://" + narrow(url.host);
    if (redirect.empty()) throw Error("source");
    if (redirect.front() == '/') return host + std::string(redirect);
    const auto path = narrow(url.path.substr(0, url.path.find(L'?')));
    if (redirect.front() == '?') return host + path + std::string(redirect);
    return host + path.substr(0, path.rfind('/') + 1) + std::string(redirect);
}

void transfer(HINTERNET request, std::uint64_t maximum, const Receive &receive,
    const CheckCancel &cancel, ULONGLONG deadline) {
    std::uint64_t declared = 0;
    const auto contentLength = narrow(header(request, WINHTTP_QUERY_CONTENT_LENGTH, false));
    if (!contentLength.empty()) {
        const auto limit = contentLength.data() + contentLength.size();
        const auto parsed = std::from_chars(contentLength.data(), limit, declared);
        if (parsed.ec != std::errc{} || parsed.ptr != limit || declared > maximum) throw Error("network_size");
    }

    char buffer[65536];
    std::uint64_t total = 0;
    for (;;) {
        cancel();
        if (GetTickCount64() >= deadline) throw Error("network_timeout");
        DWORD read = 0;
        if (!WinHttpReadData(request, buffer, sizeof(buffer), &read)) throw Error("network");
        if (!read) break;
        total += read;
        if (total > maximum || (!contentLength.empty() && total > declared)) throw Error("network_size");
        receive(std::string_view(buffer, read));
    }
    if (!contentLength.empty() && total != declared) throw Error("network_size");
}

} // namespace

void validateUrl(std::string_view url) { parseUrl(url); }

void downloadHttps(std::string_view initial, std::uint64_t maximum, const Receive &receive, const CheckCancel &cancel) {
    InternetHandle session(WinHttpOpen(L"SavageModPlayer-Updater/1", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
        WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0));
    if (!WinHttpSetTimeouts(session.get(), 15000, 15000, 15000, 15000)) throw Error("network");
    auto current = std::string(initial);
    const auto deadline = GetTickCount64() + 8 * 60 * 1000;
    for (unsigned redirectCount = 0; redirectCount <= 5; ++redirectCount) {
        cancel();
        auto url = parseUrl(current);
        InternetHandle connection(WinHttpConnect(session.get(), url.host.c_str(), INTERNET_DEFAULT_HTTPS_PORT, 0));
        InternetHandle request(WinHttpOpenRequest(connection.get(), L"GET", url.path.c_str(), nullptr,
            WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE));
        DWORD disable = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_AUTHENTICATION;
        if (!WinHttpSetOption(request.get(), WINHTTP_OPTION_DISABLE_FEATURE, &disable, sizeof(disable)) ||
            !WinHttpSendRequest(request.get(), WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
            !WinHttpReceiveResponse(request.get(), nullptr)) throw Error("network");
        DWORD status = 0;
        DWORD size = sizeof(status);
        if (!WinHttpQueryHeaders(request.get(), WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                WINHTTP_HEADER_NAME_BY_INDEX, &status, &size, WINHTTP_NO_HEADER_INDEX)) throw Error("network_header");

        if (status == 200) {
            transfer(request.get(), maximum, receive, cancel, deadline);
            return;
        }
        if (status != 301 && status != 302 && status != 303 && status != 307 && status != 308)
            throw Error("network_status");
        current = location(url, narrow(header(request.get(), WINHTTP_QUERY_LOCATION, true)));
    }
    throw Error("source");
}

} // namespace savage::update
