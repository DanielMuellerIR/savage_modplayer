#include "UpdateManifest.h"

#include <algorithm>
#include <memory>

namespace savage::update {
namespace {

bool base64Character(char c) {
    return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
        (c >= '0' && c <= '9') || c == '+' || c == '/';
}

std::string decodeKey(std::string_view encoded, std::size_t length) {
    while (!encoded.empty() && (encoded.back() == '\r' || encoded.back() == '\n'))
        encoded.remove_suffix(1);
    const auto paddedLength = 4 * ((length + 2) / 3);
    const auto padding = (3 - length % 3) % 3;
    if (encoded.size() != paddedLength ||
        !std::all_of(encoded.begin(), encoded.end() - padding, base64Character) ||
        encoded.substr(encoded.size() - padding) != std::string(padding, '=')) throw Error("signature");
    std::string decoded((paddedLength / 4) * 3, '\0');
    const auto decodedLength = EVP_DecodeBlock(reinterpret_cast<unsigned char *>(decoded.data()),
        reinterpret_cast<const unsigned char *>(encoded.data()), static_cast<int>(encoded.size()));
    if (decodedLength < 0 || static_cast<std::size_t>(decodedLength) != decoded.size()) throw Error("signature");
    decoded.resize(length);
    std::string roundTrip(paddedLength + 1, '\0');
    const auto count = EVP_EncodeBlock(reinterpret_cast<unsigned char *>(roundTrip.data()),
        reinterpret_cast<const unsigned char *>(decoded.data()), static_cast<int>(length));
    if (count != static_cast<int>(paddedLength) || std::string_view(roundTrip.data(), paddedLength) != encoded)
        throw Error("signature");
    return decoded;
}

void verifySignature(std::string_view raw, std::string_view encodedSignature, std::string_view encodedKey) {
    const auto signature = decodeKey(encodedSignature, 64);
    const auto key = decodeKey(encodedKey, 32);
    std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)> publicKey(EVP_PKEY_new_raw_public_key(
        EVP_PKEY_ED25519, nullptr, reinterpret_cast<const unsigned char *>(key.data()), key.size()), EVP_PKEY_free);
    std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> context(EVP_MD_CTX_new(), EVP_MD_CTX_free);
    if (!publicKey || !context || EVP_DigestVerifyInit(context.get(), nullptr, nullptr, nullptr, publicKey.get()) != 1 ||
        EVP_DigestVerify(context.get(), reinterpret_cast<const unsigned char *>(signature.data()), signature.size(),
            reinterpret_cast<const unsigned char *>(raw.data()), raw.size()) != 1) throw Error("signature");
}

bool validNotes(const std::string &notes) {
    return notes.size() <= 8192 && std::all_of(notes.begin(), notes.end(), [](unsigned char c) {
        return c >= 32 || c == '\r' || c == '\n' || c == '\t';
    });
}

bool validHash(std::string_view hash) {
    return hash.size() == 64 && std::all_of(hash.begin(), hash.end(), [](char c) {
        return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
    });
}

} // namespace

void setupCrypto() {
    // Der Helfer benötigt keine externe OpenSSL-Konfiguration oder externen Provider.
    if (OPENSSL_init_crypto(OPENSSL_INIT_NO_LOAD_CONFIG, nullptr) != 1) throw Error("signature");
}

Digest::Digest() {
    context = EVP_MD_CTX_new();
    if (context && EVP_DigestInit_ex(context, EVP_sha256(), nullptr) == 1) return;
    EVP_MD_CTX_free(context);
    throw Error("digest");
}

Digest::~Digest() { EVP_MD_CTX_free(context); }

void Digest::append(std::string_view bytes) {
    if (EVP_DigestUpdate(context, bytes.data(), bytes.size()) != 1) throw Error("digest");
}

std::string Digest::hex() {
    unsigned char bytes[32]{};
    unsigned int length = 0;
    if (EVP_DigestFinal_ex(context, bytes, &length) != 1 || length != sizeof(bytes)) throw Error("digest");
    constexpr char digits[] = "0123456789abcdef";
    std::string result;
    result.reserve(2 * length);
    for (const auto byte : bytes) {
        result += digits[byte >> 4];
        result += digits[byte & 15];
    }
    return result;
}

Manifest verifyManifest(std::string_view raw, std::string_view detachedSignature,
    std::string_view publicKey, bool german) {
    if (raw.empty() || raw.size() > manifestLimit || detachedSignature.size() > 256) throw Error("manifest_size");
    verifySignature(raw, detachedSignature, publicKey);
    const auto object = parseObject(raw);
    const auto localized = object.find("notes_de") != object.end();
    if (object.size() != (localized ? 11 : 10) || numberField(object, "schema") != 1 ||
        stringField(object, "product") != "savage-mod-player" || stringField(object, "platform") != "windows" ||
        stringField(object, "arch") != "x64" || stringField(object, "package") != "zip")
        throw Error("manifest_product");

    const auto &english = stringField(object, "notes");
    const auto &germanNotes = localized ? stringField(object, "notes_de") : english;
    if (!validNotes(english) || !validNotes(germanNotes)) throw Error("manifest_notes");

    Manifest result;
    result.notes = german ? germanNotes : english;
    result.version = stringField(object, "version");
    version(result.version);
    result.url = stringField(object, "url");
    result.sha256 = stringField(object, "sha256");
    result.size = numberField(object, "size");
    if (result.url.empty() || result.url.size() > 4096 || !validHash(result.sha256) ||
        result.size == 0 || result.size > packageLimit) throw Error("manifest_package");
    Digest digest;
    digest.append(raw);
    result.identity = digest.hex();
    return result;
}

std::string encodeOffer(const Manifest &manifest) {
    return "{\"version\":" + jsonString(manifest.version) + ",\"notes\":" + jsonString(manifest.notes) +
        ",\"size\":" + std::to_string(manifest.size) + ",\"identity\":" + jsonString(manifest.identity) + "}";
}

void requireOffer(const Object &offer, const Manifest &manifest) {
    if (stringField(offer, "identity") != manifest.identity || stringField(offer, "version") != manifest.version ||
        numberField(offer, "size") != manifest.size || stringField(offer, "notes") != manifest.notes)
        throw Error("offer_changed");
}

} // namespace savage::update
