// Lomasub-open at revision 66337ad560b75ac7e440987ba603cf71838e1c95.
// The only input is mono float PCM over stdin. Never write audio or model output to a log.
#import <Foundation/Foundation.h>

#include <mlx/fast.h>
#include <mlx/fft.h>
#include <mlx/io.h>
#include <mlx/ops.h>
#include <mlx/transforms.h>

#include <array>
#include <cmath>
#include <iostream>
#include <optional>
#include <string>
#include <vector>

namespace mx = mlx::core;
using mx::array;
using std::string;

namespace {
constexpr int width = 768;
constexpr int vocabulary = 51865;
constexpr int endToken = 50257;
constexpr int group = 64;
constexpr int bits = 8;

NSDictionary *readJSON(const string &path) {
  NSData *data = [NSData dataWithContentsOfFile:@(path.c_str())];
  if (!data) throw std::runtime_error("missing data");
  NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (!json) throw std::runtime_error("invalid data");
  return json;
}

// Decode the Whisper byte alphabet except for Lomasub's prose tokens. Those
// are literal Thai strings, sometimes beginning with a space.
std::vector<string> vocabularyFor(const string &path) {
  NSDictionary *words = readJSON(path)[@"model"][@"vocab"];
  if (words.count != endToken + 1) throw std::runtime_error("invalid vocabulary");
  std::array<int, 512> byte{};
  int extra = 256;
  for (int i = 0; i < 256; ++i) {
    const bool literal = (i >= 33 && i <= 126) || (i >= 161 && i <= 172) || i >= 174;
    byte[literal ? i : extra++] = i;
  }
  std::vector<string> result(vocabulary);
  for (NSString *token in words) {
    auto &out = result.at([words[token] intValue]);
    for (NSUInteger i = 0; i < token.length; ++i) {
      auto c = [token characterAtIndex:i];
      if (c >= byte.size() || c == ' ') {
        out = token.UTF8String;
        break;
      }
      out += static_cast<char>(byte[c]);
    }
  }
  return result;
}

// Slaney's area-normalized 80-band triangular filters for a 400-point FFT at 16 kHz.
array melFilters() {
  const double logStep = std::log(6.4) / 27;
  const double maxMel = 15 + std::log(8.0) / logStep;
  double edges[82];
  for (int i = 0; i < 82; ++i) {
    double mel = i * maxMel / 81;
    edges[i] = mel < 15 ? mel * (200.0 / 3) : 1000 * std::exp(logStep * (mel - 15));
  }
  std::vector<float> filters(80 * 201);
  for (int i = 0; i < 80; ++i) {
    double a = edges[i], b = edges[i + 1], c = edges[i + 2];
    for (int j = 0; j < 201; ++j) {
      double f = 40 * j;
      double triangle = std::min((f - a) / (b - a), (c - f) / (c - b));
      filters[i * 201 + j] = std::max(0.0, triangle) * 2 / (c - a);
    }
  }
  return array(filters.begin(), {80, 201});
}

array spectrogram(const std::vector<float> &samples, const array &filters) {
  // Always preserve 30 seconds of encoder context. The last STFT frame is dropped.
  std::vector<float> padded(480400);
  std::copy(samples.begin(), samples.end(), padded.begin() + 200);
  for (int i = 1; i <= 200; ++i) padded[200 - i] = padded[200 + i];
  std::vector<float> window(400);
  for (int i = 0; i < 400; ++i) window[i] = 0.5 - 0.5 * std::cos(2 * M_PI * i / 400);
  auto frames = mx::as_strided(array(padded.begin(), {480400}), {3000, 400}, {160, 1}, 0);
  auto fft = mx::fft::rfft(frames * array(window.begin(), {400}));
  auto bands = mx::matmul(mx::square(mx::abs(fft)), mx::transpose(filters));
  auto log = mx::log10(mx::maximum(bands, array(1e-10f)));
  auto normalized = (mx::maximum(log, mx::max(log) - 8.0f) + 4.0f) / 4.0f;
  return mx::reshape(mx::astype(normalized, mx::float16), {1, 3000, 80});
}

array positions() {
  auto scale = mx::exp(mx::arange(width / 2, mx::float32) * (-std::log(10000.0) / (width / 2 - 1)));
  auto phase = mx::reshape(mx::arange(1500, mx::float32), {1500, 1}) * scale;
  return mx::astype(mx::concatenate({mx::sin(phase), mx::cos(phase)}, 1), mx::float16);
}

array gelu(const array &x) {
  return x * (1 + mx::erf(x / std::sqrt(2.0))) / 2;
}

struct KV {
  array keys, values;
};
struct LayerCache {
  std::optional<KV> self, cross;
};

class Lomasub {
  std::unordered_map<string, array> weights;
  std::unordered_map<string, std::vector<array>> quantized;
  std::vector<string> words;
  array filters = melFilters();
  array position = positions();
  std::vector<array> masks;

  array norm(const array &x, const string &name) {
    return mx::fast::layer_norm(x, weights.at(name + ".weight"), weights.at(name + ".bias"), 1e-5f);
  }

  array linear(const array &x, const string &name) {
    auto bias = weights.find(name + ".bias");
    if (auto it = quantized.find(name); it != quantized.end()) {
      auto &q = it->second;
      auto y = mx::quantized_matmul(x, q[0], q[1], q[2], true, group, bits);
      return bias == weights.end() ? y : y + bias->second;
    }
    auto w = mx::transpose(weights.at(name + ".weight"));
    return bias == weights.end() ? mx::matmul(x, w) : mx::addmm(bias->second, x, w);
  }

  array attention(const array &input, const array &context, const string &name,
                  std::optional<KV> &cache, bool decoder, bool cross) {
    auto query = linear(input, name + ".q_proj");
    if (!cross || !cache) {
      KV next{linear(context, name + ".k_proj"), linear(context, name + ".v_proj")};
      if (cache) {
        next.keys = mx::concatenate({cache->keys, next.keys}, 1);
        next.values = mx::concatenate({cache->values, next.values}, 1);
      }
      cache = std::move(next);
    }
    auto heads = [](const array &x) {
      return mx::transpose(mx::reshape(x, {1, -1, 12, 64}), {0, 2, 1, 3});
    };
    const bool causal = decoder && !cross && query.shape(1) > 1;
    auto values = mx::fast::scaled_dot_product_attention(
        heads(query), heads(cache->keys), heads(cache->values), 0.125f, -1, causal ? "causal" : "");
    auto joined = mx::reshape(mx::transpose(values, {0, 2, 1, 3}), {1, -1, width});
    return linear(joined, name + ".out_proj");
  }

  array block(array x, const string &name, LayerCache &cache, const array *encoded = nullptr) {
    auto y = norm(x, name + ".self_attn_layer_norm");
    x = x + attention(y, y, name + ".self_attn", cache.self, encoded != nullptr, false);
    if (encoded) {
      y = norm(x, name + ".encoder_attn_layer_norm");
      x = x + attention(y, *encoded, name + ".encoder_attn", cache.cross, true, true);
    }
    y = norm(x, name + ".final_layer_norm");
    return x + linear(gelu(linear(y, name + ".fc1")), name + ".fc2");
  }

  array encode(const std::vector<float> &samples) {
    auto x = spectrogram(samples, filters);
    for (int stride : {1, 2}) {
      auto name = "model.encoder.conv" + std::to_string(stride);
      auto kernel = mx::transpose(weights.at(name + ".weight"), {0, 2, 1});
      x = gelu(mx::conv1d(x, kernel, stride, 1) + weights.at(name + ".bias"));
    }
    x = x + position;
    for (int i = 0; i < 12; ++i) {
      LayerCache layer;
      x = block(x, "model.encoder.layers." + std::to_string(i), layer);
    }
    return norm(x, "model.encoder.layer_norm");
  }

 public:
  explicit Lomasub(const string &path) : words(vocabularyFor(path + "/tokenizer.json")) {
    auto input = mx::load_safetensors(path + "/model.safetensors").first;
    std::vector<array> ready;
    for (const auto &[name, src] : input) {
      auto value = mx::astype(src, mx::float16);
      if (name.starts_with("model.decoder.") && src.ndim() == 2 &&
          name != "model.decoder.embed_positions.weight") {
        auto q = mx::quantize(value, group, bits);
        ready.insert(ready.end(), q.begin(), q.end());
        quantized.emplace(name.substr(0, name.size() - 7), std::move(q));
      } else if (name != "model.encoder.embed_positions.weight") {
        ready.push_back(value);
        weights.emplace(name, value);
      }
    }
    mx::eval(ready);
    std::vector<float> mask(vocabulary);
    std::fill(mask.begin() + 50363, mask.end(), -INFINITY);
    for (NSNumber *token in readJSON(path + "/generation_config.json")[@"suppress_tokens"])
      mask.at(token.intValue) = -INFINITY;
    masks.emplace_back(mask.begin(), mx::Shape{vocabulary});
    mask.at(220) = mask.at(endToken) = -INFINITY;
    masks.emplace_back(mask.begin(), mx::Shape{vocabulary});
  }

  string transcribe(const std::vector<float> &samples) {
    auto encoded = encode(samples);
    std::array<LayerCache, 4> cache;
    auto tokens = array({50258, 50289, 50359, 50363});
    auto &q = quantized.at("model.decoder.embed_tokens");
    std::vector<array> probabilities;
    int offset = 0;
    string text;
    while (offset < 443) {
      const int length = tokens.shape(0);
      auto selected = [&](int i) { return mx::take(q[i], tokens, 0); };
      auto embeddings = mx::dequantize(selected(0), selected(1), selected(2), group, bits);
      auto x = embeddings + mx::slice(weights.at("model.decoder.embed_positions.weight"),
                                      {offset, 0}, {offset + length, width});
      x = mx::reshape(x, {1, length, width});
      for (int layer = 0; layer < 4; ++layer) {
        x = block(x, "model.decoder.layers." + std::to_string(layer), cache[layer], &encoded);
      }
      x = norm(x, "model.decoder.layer_norm");
      auto logits = linear(mx::take(x, length - 1, 1), "model.decoder.embed_tokens");
      auto z = mx::astype(mx::reshape(logits, {vocabulary}), mx::float32) + masks[offset == 0];
      auto next = mx::argmax(z);
      probabilities.push_back(mx::take(z, next) - mx::logsumexp(z));
      mx::async_eval(next, probabilities.back());
      auto token = next.item<uint32_t>();
      if (token == endToken) break;
      text += words.at(token);
      tokens = mx::reshape(next, {1});
      offset += length;
    }
    // Include EOT in the mean, matching the noise gate in the evaluation.
    auto confidence = mx::mean(mx::stack(probabilities));
    return confidence.item<float>() >= -0.7f ? text : "";
  }
};
}  // namespace

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  @autoreleasepool {
    try {
      if (string(argv[1]) == "--self-test") {
        // Hosted runners may lack a Metal GPU. Silence maps to the Whisper -1.5 floor.
        mx::set_default_device(mx::Device::cpu);
        auto mel = spectrogram(std::vector<float>(16000), melFilters());
        auto error = mx::max(mx::abs(mx::astype(mel, mx::float32) + 1.5f));
        return mel.shape() == mx::Shape{1, 3000, 80} && error.item<float>() < 0.001f ? 0 : 1;
      }
      Lomasub model(argv[1]);
      std::cout.write("PIM1", 4).flush();
      uint32_t count;
      while (std::cin.read(reinterpret_cast<char *>(&count), sizeof(count))) {
        if (count == 0 || count > 20 * 16000) return 2;
        std::vector<float> samples(count);
        if (!std::cin.read(reinterpret_cast<char *>(samples.data()), count * sizeof(float))) return 2;
        string text = model.transcribe(samples);
        uint32_t length = static_cast<uint32_t>(text.size());
        std::cout.write(reinterpret_cast<const char *>(&length), sizeof(length));
        std::cout.write(text.data(), length).flush();
      }
      return 0;
    } catch (...) {
      return 1;
    }
  }
}
