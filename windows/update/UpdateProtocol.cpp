#include "UpdateProtocol.h"

#include <algorithm>
#include <charconv>
#include <utility>

namespace savage::update {
namespace {

bool digit(char c) { return c >= '0' && c <= '9'; }

void utf8(std::string &out, unsigned code) {
    if (code > 0xffff) {
        out += static_cast<char>(0xf0 | (code >> 18));
        out += static_cast<char>(0x80 | ((code >> 12) & 63));
    } else if (code > 0x7ff) {
        out += static_cast<char>(0xe0 | (code >> 12));
    } else if (code > 0x7f) {
        out += static_cast<char>(0xc0 | (code >> 6));
    }
    if (code > 0x7ff) out += static_cast<char>(0x80 | ((code >> 6) & 63));
    out += static_cast<char>(code > 0x7f ? 0x80 | (code & 63) : code);
}

class Reader {
public:
    explicit Reader(std::string_view raw) : input(raw) {}

    Object object() {
        expect('{');
        Object result;
        if (!take('}')) {
            do {
                auto key = string();
                expect(':');
                if (!result.emplace(std::move(key), value()).second) invalid();
            } while (take(','));
            expect('}');
        }
        whitespace();
        if (!input.empty()) invalid();
        return result;
    }

private:
    std::string_view input;

    [[noreturn]] static void invalid() { throw Error("invalid_json"); }

    void whitespace() {
        while (!input.empty() && std::string_view(" \r\n\t").find(input.front()) != std::string_view::npos)
            input.remove_prefix(1);
    }

    bool take(char c) {
        whitespace();
        if (input.empty() || input.front() != c) return false;
        input.remove_prefix(1);
        return true;
    }

    void expect(char c) {
        if (!take(c)) invalid();
    }

    char next() {
        if (input.empty()) invalid();
        const auto c = input.front();
        input.remove_prefix(1);
        return c;
    }

    unsigned codeUnit() {
        unsigned value = 0;
        for (int i = 0; i < 4; ++i) {
            const auto c = next();
            int nibble = digit(c) ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 :
                c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
            if (nibble < 0) invalid();
            value = (value << 4) | static_cast<unsigned>(nibble);
        }
        return value;
    }

    void escaped(std::string &out) {
        switch (next()) {
        case '"': out += '"'; return;
        case '\\': out += '\\'; return;
        case '/': out += '/'; return;
        case 'b': out += '\b'; return;
        case 'f': out += '\f'; return;
        case 'n': out += '\n'; return;
        case 'r': out += '\r'; return;
        case 't': out += '\t'; return;
        case 'u': {
            unsigned code = codeUnit();
            if (code >= 0xd800 && code <= 0xdbff) {
                if (next() != '\\' || next() != 'u') invalid();
                const auto low = codeUnit();
                if (low < 0xdc00 || low > 0xdfff) invalid();
                code = 0x10000 + ((code - 0xd800) << 10) + low - 0xdc00;
            } else if (code >= 0xdc00 && code <= 0xdfff) {
                invalid();
            }
            utf8(out, code);
            return;
        }
        default: invalid();
        }
    }

    void multibyte(std::string &out, unsigned first) {
        unsigned code = 0, minimum = 0;
        int followers = 0;
        if (first >= 0xc2 && first <= 0xdf) {
            code = first & 31;
            minimum = 0x80;
            followers = 1;
        } else if (first >= 0xe0 && first <= 0xef) {
            code = first & 15;
            minimum = 0x800;
            followers = 2;
        } else if (first >= 0xf0 && first <= 0xf4) {
            code = first & 7;
            minimum = 0x10000;
            followers = 3;
        } else {
            invalid();
        }
        out += static_cast<char>(first);
        for (int i = 0; i < followers; ++i) {
            const auto continuation = static_cast<unsigned char>(next());
            if ((continuation & 0xc0) != 0x80) invalid();
            out += static_cast<char>(continuation);
            code = (code << 6) | (continuation & 63);
        }
        if (code < minimum || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff)) invalid();
    }

    std::string string() {
        expect('"');
        std::string result;
        for (;;) {
            const auto c = static_cast<unsigned char>(next());
            if (c == '"') return result;
            if (c < 32) invalid();
            if (c == '\\') escaped(result);
            else if (c > 127) multibyte(result, c);
            else result += static_cast<char>(c);
        }
    }

    Value value() {
        whitespace();
        if (input.empty()) invalid();
        if (input.front() == '"') return string();
        if (input.substr(0, 4) == "true") {
            input.remove_prefix(4);
            return true;
        }
        if (input.substr(0, 5) == "false") {
            input.remove_prefix(5);
            return false;
        }
        if (!digit(input.front())) invalid();
        const auto *const start = input.data();
        std::uint64_t integer = 0;
        const auto parsed = std::from_chars(start, start + input.size(), integer);
        if (parsed.ec != std::errc{} || (input.front() == '0' && parsed.ptr != start + 1)) invalid();
        input.remove_prefix(static_cast<std::size_t>(parsed.ptr - start));
        return integer;
    }
};

template<typename T>
const T &field(const Object &object, std::string_view key) {
    const auto item = object.find(key);
    if (item != object.end()) {
        if (const auto *value = std::get_if<T>(&item->second)) return *value;
    }
    throw Error("invalid_fields");
}

bool validPathPart(std::string_view part) {
    if (part.empty() || part.size() > 200 || part.back() == ' ' || part.back() == '.') return false;
    std::string basename;
    for (const auto c : part) {
        if (c < 32 || c > 126 || std::string_view("<>:\\\"|?*~").find(c) != std::string_view::npos)
            return false;
    }
    for (const auto c : part.substr(0, part.find('.')))
        basename += c >= 'a' && c <= 'z' ? static_cast<char>(c - 'a' + 'A') : c;
    while (!basename.empty() && basename.back() == ' ') basename.pop_back();
    if (basename == "CON" || basename == "PRN" || basename == "AUX" || basename == "NUL" ||
        basename == "CONIN$" || basename == "CONOUT$") return false;
    return !(basename.size() == 4 && (basename.substr(0, 3) == "COM" ||
        basename.substr(0, 3) == "LPT") && digit(basename.back()));
}

} // namespace

Object parseObject(std::string_view input) { return Reader(input).object(); }

std::string jsonString(std::string_view value) {
    std::string out = "\"";
    constexpr char hex[] = "0123456789abcdef";
    for (const auto c : value) {
        const auto byte = static_cast<unsigned char>(c);
        if (c == '"' || c == '\\') {
            out += '\\';
            out += c;
        } else if (byte < 32) {
            out += "\\u00";
            out += hex[byte >> 4];
            out += hex[byte & 15];
        } else {
            out += c;
        }
    }
    return out + '"';
}

const std::string &stringField(const Object &object, std::string_view key) { return field<std::string>(object, key); }

std::uint64_t numberField(const Object &object, std::string_view key) { return field<std::uint64_t>(object, key); }

Version version(std::string_view input) {
    Version result{};
    for (auto &component : result) {
        const bool last = &component == &result.back();
        const auto end = input.find('.');
        if ((end == std::string_view::npos) != last) throw Error("invalid_version");
        const auto part = input.substr(0, end);
        if (part.empty() || part.size() > 9 || (part.size() > 1 && part.front() == '0') ||
            !std::all_of(part.begin(), part.end(), digit)) throw Error("invalid_version");
        const auto parsed = std::from_chars(part.data(), part.data() + part.size(), component);
        if (parsed.ec != std::errc{}) throw Error("invalid_version");
        if (!last) input.remove_prefix(end + 1);
    }
    return result;
}

State parseState(std::string_view raw) {
    const auto object = parseObject(raw);
    const bool attempted = object.find("attempt") != object.end();
    if (object.size() != (attempted ? 5 : 4)) throw Error("invalid_state");
    State state{stringField(object, "active"), stringField(object, "previous"),
        stringField(object, "rejected"), field<bool>(object, "pending"), {}};
    if (attempted) {
        state.attempt = stringField(object, "attempt");
        if (!state.pending || state.attempt.size() != 32 ||
            !std::all_of(state.attempt.begin(), state.attempt.end(), [](char c) {
                return digit(c) || (c >= 'a' && c <= 'f');
            })) throw Error("invalid_state");
    }
    const auto active = version(state.active);
    if ((!state.previous.empty() && version(state.previous) >= active) ||
        (state.pending && state.previous.empty())) throw Error("invalid_state");
    if (!state.rejected.empty()) {
        const auto rejected = version(state.rejected);
        if (rejected == active || (state.pending && rejected > active)) throw Error("invalid_state");
    }
    return state;
}

std::string encodeState(const State &state) {
    return "{\"active\":" + jsonString(state.active) + ",\"previous\":" + jsonString(state.previous) +
        ",\"pending\":" + (state.pending ? "true" : "false") + ",\"rejected\":" +
        jsonString(state.rejected) + (state.attempt.empty() ? "" : ",\"attempt\":" + jsonString(state.attempt)) +
        "}\n";
}

bool eligible(const State &state, std::string_view candidate) {
    const auto requested = version(candidate);
    return !state.pending && requested > version(state.active) &&
        (state.rejected.empty() || requested > version(state.rejected));
}

std::vector<std::string> archivePath(std::string_view name, bool directory) {
    if (name.empty() || name.size() > 240) throw Error("archive_path");
    if (directory && name.back() == '/') name.remove_suffix(1);
    std::vector<std::string> result;
    for (;;) {
        const auto separator = name.find('/');
        const auto part = name.substr(0, separator);
        if (!validPathPart(part) || result.size() == 24) throw Error("archive_path");
        if (result.empty()) {
            std::string first(part);
            for (auto &c : first) if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
            if (first == ".savage-stage") throw Error("archive_path");
        }
        result.emplace_back(part);
        if (separator == std::string_view::npos) break;
        name.remove_prefix(separator + 1);
    }
    return result;
}

} // namespace savage::update
