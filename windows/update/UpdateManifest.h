#pragma once

#include "UpdateProtocol.h"

#include <openssl/evp.h>

namespace savage::update {

inline constexpr std::size_t manifestLimit = 65536;
inline constexpr std::uint64_t packageLimit = 512ULL * 1024 * 1024;
inline constexpr std::uint64_t extractedLimit = 1024ULL * 1024 * 1024;
inline constexpr std::size_t archiveEntryLimit = 20000;

class Digest {
public:
    Digest();
    ~Digest();
    Digest(const Digest &) = delete;
    Digest &operator=(const Digest &) = delete;
    void append(std::string_view bytes);
    std::string hex();
private:
    EVP_MD_CTX *context = nullptr;
};

struct Manifest {
    std::string version;
    std::string url;
    std::string sha256;
    std::string notes;
    std::string identity;
    std::uint64_t size = 0;
};

void setupCrypto();
Manifest verifyManifest(std::string_view raw, std::string_view detachedSignature,
    std::string_view publicKey, bool german);
std::string encodeOffer(const Manifest &manifest);
void requireOffer(const Object &offer, const Manifest &manifest);

} // namespace savage::update
