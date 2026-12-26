#include "UpdateManifest.h"

#include <array>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>

#ifdef _WIN32
int wmain(int argc, wchar_t **argv) {
#else
int main(int argc, char **argv) {
#endif
    if (argc != 2) return 1;
    // Öffentliche Prüfdaten aus RFC 8032, nur für lokal kompilierte Testprogramme.
    constexpr unsigned char seed[] = {
        0x9d, 0x61, 0xb1, 0x9d, 0xef, 0xfd, 0x5a, 0x60, 0xba, 0x84, 0x4a, 0xf4, 0x92, 0xec, 0x2c, 0xc4,
        0x44, 0x49, 0xc5, 0x69, 0x7b, 0x32, 0x69, 0x19, 0x70, 0x3b, 0xac, 0x03, 0x1c, 0xae, 0x7f, 0x60
    };
    savage::update::setupCrypto();
    std::ifstream input(std::filesystem::path(argv[1]), std::ios::binary);
    if (!input) return 1;
    const std::string raw((std::istreambuf_iterator<char>(input)), std::istreambuf_iterator<char>());
    const std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)> key(
        EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, nullptr, seed, sizeof(seed)), EVP_PKEY_free);
    const std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> context(EVP_MD_CTX_new(), EVP_MD_CTX_free);
    std::array<unsigned char, 64> output{};
    auto length = output.size();
    if (!key || !context || EVP_DigestSignInit(context.get(), nullptr, nullptr, nullptr, key.get()) != 1 ||
        EVP_DigestSign(context.get(), output.data(), &length,
            reinterpret_cast<const unsigned char *>(raw.data()), raw.size()) != 1 || length != output.size()) return 1;
    std::array<unsigned char, 89> encoded{};
    if (EVP_EncodeBlock(encoded.data(), output.data(), static_cast<int>(output.size())) != 88) return 1;
    std::cout << encoded.data() << '\n';
    return std::cout ? 0 : 1;
}
