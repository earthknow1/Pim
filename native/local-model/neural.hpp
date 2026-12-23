#pragma once

#include "llama.h"

#include <memory>
#include <string>
#include <string_view>
#include <vector>
#include <sys/types.h>

namespace pim {
using Tokens = std::vector<llama_token>;
using Model = std::unique_ptr<llama_model, decltype(&llama_model_free)>;

struct Prompt {
    std::string prefix;
    std::string suffix;
};

Prompt chindaPrompt(std::string_view operation, const std::string &instruction);
constexpr int tooLong = 2;
Model loadGGUF(const char *path);
int generateGGUF(const Model &model, const Prompt &prompt, std::string_view input,
                 pid_t parent, std::string &output);
int runChindaGGUFSession(const char *path);

// Return 2 only when the caller can retry a smaller chunk. Never emit a partial answer.
int runGemma(const char *root, const llama_vocab *vocab, const Tokens &prefix, const Tokens &text,
             const Tokens &suffix, std::string &output);
} // namespace pim
