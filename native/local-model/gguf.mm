#include "neural.hpp"
#include "session.hpp"

namespace pim {
int runChindaGGUFSession(const char *path) {
    const auto parent = getppid();
    if (parent == 1) return 1;
    auto model = loadGGUF(path);
    if (!model || parent != getppid()) return 1;
    return serve([&](std::string_view direction, const char *text, const char *style) -> Reply {
        auto operation = direction == "th-en" ? "translate-en" :
                         direction == "en-th" ? "translate-th" : direction;
        auto prompt = chindaPrompt(operation, style);
        if (prompt.prefix.empty()) return {};
        std::string output;
        int status = generateGGUF(model, prompt, text, parent, output);
        if (status == tooLong) return {@"tooLong"};
        if (status != 0) return {};
        NSString *result = [[NSString alloc] initWithBytes:output.data()
                                                    length:output.size()
                                                  encoding:NSUTF8StringEncoding];
        return result ? Reply{@"ok", result} : Reply{};
    });
}
} // namespace pim
