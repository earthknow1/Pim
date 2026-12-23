#if defined(__arm64__)
#include "coreml.hpp"
#include "neural.hpp"
#include "projection.hpp"

#include <array>
#include <algorithm>
#include <cmath>
#include <unistd.h>

namespace pim {
namespace {
constexpr int Width = 1536, Vocab = 262144, Context = 512, Batch = 8;
constexpr int Groups = 7, KeyGroups = 3, Layers = 35, LayerWidth = 256;
constexpr int LayerRow = Layers * LayerWidth;
using Output = std::array<Half, Batch * Width>;

// Fixed 8-token batches. The layer-specific embeddings are looked up on CPU.
struct Block {
    alignas(64) Half hidden[Batch * Width]{}, slot[Context * Batch]{}, mask[Batch * Context]{};
    alignas(64) Half cosine[Batch * 128], sine[Batch * 128], gcos[Batch * 256], gsin[Batch * 256];
    alignas(64) Half layers[Groups][Batch * 5 * LayerWidth];
    void fill(const int8_t *table, const Half *scales, const uint8_t *ple, const llama_token *ids,
              int pos, int count) {
        require(count > 0 && count <= Batch && pos >= 0 && pos + count <= Context, "Invalid block");
        const auto *traits = ggml_get_type_traits(GGML_TYPE_Q5_K);
        require(traits && traits->to_float, "No layer embedding support");
        const size_t bytes = ggml_row_size(GGML_TYPE_Q5_K, LayerRow);
        float row[LayerRow];
        for (int j = 0; j < Batch; ++j) {
            const auto id = ids[std::min(j, count - 1)];
            require(id >= 0 && id < Vocab, "Invalid token");
            if (j < count) {
                slot[(pos + j) * Batch + j] = 1;
                traits->to_float(ple + id * bytes, row, LayerRow);
            }
            for (int k = 0; k < Width; ++k)
                hidden[j * Width + k] =
                    Half(table[id * Width + k] * float(scales[id]) * std::sqrt(float(Width)));
            for (int g = 0; g < Groups; ++g)
                for (int k = 0; k < 5 * LayerWidth; ++k)
                    layers[g][j * 5 * LayerWidth + k] =
                        Half(row[g * 5 * LayerWidth + k] * std::sqrt(float(LayerWidth) / 2));
            for (int k = 0; k < Context; ++k)
                mask[j * Context + k] = k > pos + j ? -10000 : 0;
            for (int k = 0; k < 128; ++k) {
                double phase = (pos + j) * std::pow(10000., -k / 128.);
                cosine[j * 128 + k] = Half(std::cos(phase));
                sine[j * 128 + k] = Half(std::sin(phase));
            }
            // Global attention rotates only a quarter of the 512-dimensional heads.
            for (int k = 0; k < 256; ++k) {
                double phase = k < 64 ? (pos + j) * std::pow(1000000., -k / 256.) : 0;
                gcos[j * 256 + k] = Half(std::cos(phase));
                gsin[j * 256 + k] = Half(std::sin(phase));
            }
        }
    }
};

struct API_AVAILABLE(macos(15.0)) Editor {
    NSData *table, *scales, *norm, *layers;
    NSMutableArray<MLModel *> *groups = [NSMutableArray new];
    NSMutableArray<MLState *> *states = [NSMutableArray new];
    std::vector<float> scores = std::vector<float>(Vocab);
    pid_t parent = getppid();

    Editor(NSString *root) {
        require(parent != 1, "Missing parent process");
        auto asset = [&](NSString *name, size_t bytes) {
            return mapped([root stringByAppendingPathComponent:name], bytes);
        };
        table = asset(@"embedding.i8", Vocab * Width);
        scales = asset(@"scale.f16", Vocab * sizeof(Half));
        norm = asset(@"norm.f16", Width * sizeof(Half));
        layers = asset(@"layers.q5", Vocab * ggml_row_size(GGML_TYPE_Q5_K, LayerRow));
        for (int i = 0; i < Groups; ++i) {
            require(parent == getppid(), "Parent process exited");
            [groups addObject:loadGroup(root, i)];
            if (i < KeyGroups)
                [states addObject:[groups[i] newState]];
        }
    }

    void block(const llama_token *ids, int pos, int count, Output *output) {
        @autoreleasepool {
            require(parent == getppid(), "Parent process exited");
            Block b;
            b.fill(static_cast<const int8_t *>(table.bytes),
                   static_cast<const Half *>(scales.bytes),
                   static_cast<const uint8_t *>(layers.bytes), ids, pos, count);
            Array embedding = view(b.hidden, @[ @1, @(Batch), @(Width) ]);
            NSMutableDictionary *input = [@{
                @"hidden" : embedding,
                @"slot" : view(b.slot, @[ @1, @1, @(Context), @(Batch) ]),
                @"mask" : view(b.mask, @[ @1, @(Batch), @1, @(Context) ]),
                @"cosine" : view(b.cosine, @[ @1, @(Batch), @1, @128 ]),
                @"sine" : view(b.sine, @[ @1, @(Batch), @1, @128 ]),
                @"gcos" : view(b.gcos, @[ @1, @(Batch), @1, @256 ]),
                @"gsin" : view(b.gsin, @[ @1, @(Batch), @1, @256 ])
            } mutableCopy];
            // Only the first 15 layers write K/V. Skip the other 20 on prefill blocks.
            for (int i = 0; i < (output ? Groups : KeyGroups); ++i) {
                input[@"ple"] = view(b.layers[i], @[ @1, @(Batch), @5, @(LayerWidth) ]);
                NSError *error = nil;
                MLDictionaryFeatureProvider *features =
                    [[MLDictionaryFeatureProvider alloc] initWithDictionary:input error:&error];
                checked(features != nil, error);
                id<MLFeatureProvider> result = i < KeyGroups ? [groups[i]
                                                                   predictionFromFeatures:features
                                                                               usingState:states[i]
                                                                                    error:&error]
                                                             : [groups[i]
                                                                   predictionFromFeatures:features
                                                                                    error:&error];
                checked(result != nil, error);
                Array hidden = [result featureValueForName:@"result"].multiArrayValue;
                require(hidden && hidden.count == Batch * Width, "Invalid layer output");
                input[@"hidden"] = hidden;
                if (i == 0)
                    input[@"embedding"] = embedding;
                if (i == KeyGroups - 1 && output) {
                    [input removeObjectForKey:@"slot"];
                    for (NSString *key in @[ @"swak", @"swav", @"fullk", @"fullv" ]) {
                        Array kv = [result featureValueForName:key].multiArrayValue;
                        require(kv != nil, "Missing shared key/value output");
                        input[key] = kv;
                    }
                }
            }
            if (output)
                [(Array)input[@"hidden"]
                    transferToMultiArray:view(output->data(), @[ @1, @(Batch), @(Width) ])];
        }
    }

    llama_token sample(const Output &out, int row) {
        int rc =
            project<Width, Vocab>(out.data() + row * Width, static_cast<const Half *>(norm.bytes),
                                  static_cast<const int8_t *>(table.bytes),
                                  static_cast<const Half *>(scales.bytes), scores.data());
        require(rc == 0, "Non-finite logits");
        // A monotone softcap cannot change the greedy argmax.
        return std::max_element(scores.begin(), scores.end()) - scores.begin();
    }

    int generate(const llama_vocab *vocab, const Tokens &prompt, std::string &output) {
        Output out;
        int pos = 0;
        while (pos < int(prompt.size())) {
            int count = std::min(Batch, int(prompt.size()) - pos);
            block(prompt.data() + pos, pos, count,
                  pos + count == int(prompt.size()) ? &out : nullptr);
            pos += count;
        }
        auto id = sample(out, (pos - 1) % Batch);
        std::string answer;
        while (!llama_vocab_is_eog(vocab, id)) {
            if (pos == Context)
                return 2;
            char piece[512];
            int n = llama_token_to_piece(vocab, id, piece, sizeof(piece), 0, false);
            require(n > 0 && answer.size() + n <= 65536, "Bad output token");
            answer.append(piece, n);
            block(&id, pos++, 1, &out);
            id = sample(out, 0);
        }
        if (answer.empty())
            return 1;
        output = std::move(answer);
        return 0;
    }
};
} // namespace

int runGemma(const char *root, const llama_vocab *vocab, const Tokens &prefix, const Tokens &text,
             const Tokens &suffix, std::string &output) {
    if (@available(macOS 15.0, *)) {
        @autoreleasepool {
            if (llama_vocab_n_tokens(vocab) != Vocab || text.empty())
                return 1;
            if (prefix.size() + 2 * text.size() + suffix.size() > Context)
                return 2;
            Tokens prompt = prefix;
            prompt.insert(prompt.end(), text.begin(), text.end());
            prompt.insert(prompt.end(), suffix.begin(), suffix.end());
            try {
                Editor editor([NSString stringWithUTF8String:root]);
                return editor.generate(vocab, prompt, output);
            } catch (const std::exception &) {
                return 1;
            }
        }
    }
    return 1;
}
} // namespace pim
#endif
