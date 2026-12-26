#pragma once

#include "WindowsRuntime.h"

#include <functional>

namespace savage::update {

using Receive = std::function<void(std::string_view)>;
using CheckCancel = std::function<void()>;

void validateUrl(std::string_view url);
void downloadHttps(std::string_view url, std::uint64_t maximum, const Receive &receive, const CheckCancel &cancel);

} // namespace savage::update
