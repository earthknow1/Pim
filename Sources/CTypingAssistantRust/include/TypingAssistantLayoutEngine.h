#ifndef TYPING_ASSISTANT_LAYOUT_ENGINE_H
#define TYPING_ASSISTANT_LAYOUT_ENGINE_H
#include "TypingAssistantRust.h"

// ABI v1 of the Auto and Suggest engine. Text is UTF-8, every position and length of text counts
// UTF-16 units. Layouts are 0 unknown, 1 ABC, 2 Thai.
//
// A handle holds the whole model and remembers what it was asked before. One is enough: another
// app or field starts a new history by itself. Ask in the order of typing.
// Two calls at once on one handle wait for each other. Free it once, when no call uses it.
typedef struct TALayoutEngine TALayoutEngine;

// All views are borrowed for the call. A view of length 0 may have a null pointer.
typedef struct {
    TAView text;      // At most 4 MiB. Beyond 65,536 units the answer has no corrections.
    TAView layouts;   // The layout each unit of text was typed in, one byte per unit.
    TAView app;       // Any name that tells apps apart, at most 4,096 bytes, may be empty.
    TAView field;     // The same for the field. If it says `password`, `passcode` or `secure`,
                      // the network does not take part and the answers can differ.
    size_t caret;
    uint32_t has_caret;     // 0: the caret is at the end of the text.
    uint32_t has_layouts;   // 0: judge by the script of each letter, `layouts` must be empty.
    uint32_t mode;          // 1 Auto, 2 Suggest.
    uint32_t source_layout; // The layout that is active now, 1 or 2.
} TALayoutQuestion;

typedef struct {
    size_t location, length;                   // Of the wrong text.
    size_t sentence_location, sentence_length; // The sentence it was found in.
    TAView replacement; // As many UTF-16 units as `length`.
    TAView reason;      // For logs and tests, not for display.
    double confidence;  // 0 to 1.
    uint32_t from_layout; // The layout it was typed in, 1 or 2. The replacement is in the other.
    uint32_t certain;     // 0 likely, 1 certain. Always 1 in Auto.
} TALayoutCorrection;

typedef struct {
    const TALayoutCorrection *corrections; // `count` records, ascending, never overlapping.
    size_t count;
    size_t sentence_location, sentence_length; // The sentence at the caret.
    size_t active_location, active_length;     // Suggest: the sentence with the current corrections.
    uint32_t next_layout; // Auto: the layout to switch to, 0 leaves it alone.
    uint32_t flags;       // Bit 0: active range. Bit 1: unfinished final word at the caret.
} TALayoutAnswer;

// `data` is the whole engine.bin, needed only for this call.
// NULL when it is missing, damaged or made for another engine. All other calls accept NULL.
TALayoutEngine *ta_layout_engine_new(TAView data);
void ta_layout_engine_free(TALayoutEngine *engine);
// The version of the data, for example "11 (0123456789ab)". It lives as long as the engine.
TAView ta_layout_engine_version(const TALayoutEngine *engine);
// Starts a new session.
void ta_layout_engine_reset(const TALayoutEngine *engine);
// NULL when something failed inside, or a part of the question is malformed: wrong UTF-8, a null pointer with a length,
// a view over its limit, `layouts` of another length than the text, a caret behind the end,
// an unknown mode or layout.
// Everything the answer points to belongs to it. Read only, and free it once.
TALayoutAnswer *ta_layout_engine_analyze(const TALayoutEngine *engine, TALayoutQuestion question);
// What Auto would change if Return ended the last word now. Later answers do not depend on it.
TALayoutAnswer *ta_layout_engine_at_return(const TALayoutEngine *engine, TALayoutQuestion question);
void ta_layout_answer_free(TALayoutAnswer *answer);
#endif
