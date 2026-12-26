#pragma once

#include <array>
#include <cstdint>
#include <map>
#include <stdexcept>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

namespace savage::update {

class Error : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

using Value = std::variant<std::string, std::uint64_t, bool>;
using Object = std::map<std::string, Value, std::less<>>;
using Version = std::array<unsigned, 3>;

Object parseObject(std::string_view input);
std::string jsonString(std::string_view value);
const std::string &stringField(const Object &object, std::string_view field);
std::uint64_t numberField(const Object &object, std::string_view field);
Version version(std::string_view text);

struct State {
    std::string active;
    std::string previous;
    std::string rejected;
    bool pending = false;
    std::string attempt;
};

State parseState(std::string_view raw);
std::string encodeState(const State &state);
bool eligible(const State &state, std::string_view candidate);
std::vector<std::string> archivePath(std::string_view name, bool directory);

} // namespace savage::update
