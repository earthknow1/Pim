#ifndef TYPING_ASSISTANT_RUST_H
#define TYPING_ASSISTANT_RUST_H
#include <stddef.h>
#include <stdint.h>

// ABI v1. Text is UTF-8; ranges use UTF-16 units, matching macOS Accessibility.
// Nonempty views and mapping arrays are borrowed, initialized and readable during the call.
// Engine handles are immutable, permit concurrent reads, and must outlive every call using them.
typedef struct TAEngine TAEngine;
typedef struct { const uint8_t *data; size_t length; } TAView;
typedef struct { uint8_t *data; size_t length; } TAOwnedBytes;
typedef struct { uint32_t source; uint32_t target[8]; uint32_t length; } TAKeyMapping;
typedef struct {
    TAOwnedBytes text;
    size_t location;
    size_t length;
    uint32_t layout; // 0 none, 1 English, 2 Thai.
    uint32_t flags;  // Bit 0 valid, bit 1 extended manual span.
} TAResult;
typedef struct {
    uint32_t suggest, truncated, on_space;
    uint32_t active_layout; // Manual caret direction: 0 unspecified, 1 English, 2 Thai.
    double auto_margin, suggest_margin, cut_penalty;
} TAOptions;

TAEngine *ta_engine_new(TAView english, TAView thai, TAView words);
void ta_engine_free(TAEngine *engine);
uint32_t ta_engine_available(const TAEngine *engine);
// Free every returned text buffer once, using the original pointer and length, even on failure.
void ta_bytes_free(TAOwnedBytes bytes);
TAResult ta_convert(TAView text, const TAKeyMapping *map, size_t count, uint32_t preserve_literals);
TAResult ta_run_append(TAView existing, uint32_t current_layout, TAView input, uint32_t layout);
TAResult ta_insertion_range(TAView text, uint32_t truncated);
TAResult ta_detect(const TAEngine *engine, TAView text, const TAKeyMapping *english, size_t english_count,
                   const TAKeyMapping *thai, size_t thai_count, TAOptions options);
TAResult ta_conversion_span(const TAEngine *engine, TAView text, const TAKeyMapping *english, size_t english_count,
                            const TAKeyMapping *thai, size_t thai_count, TAOptions options);
// A successful mixed repair returns its unanimous source layout, or 0 for both directions.
TAResult ta_repair_mixed(const TAEngine *engine, TAView text, const TAKeyMapping *english, size_t english_count,
                        const TAKeyMapping *thai, size_t thai_count, TAOptions options);
#endif
