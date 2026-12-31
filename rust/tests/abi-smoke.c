#include "TypingAssistantLayoutEngine.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static TAView view(const char *s) {
    return (TAView){ (const uint8_t *)s, strlen(s) };
}

static int says(TAView actual, const char *wanted) {
    return actual.length == strlen(wanted) && memcmp(actual.data, wanted, actual.length) == 0;
}

static void check_layout_engine(const char *path) {
    // Without data there is no engine, and every call takes that.
    TALayoutQuestion question = {.text = view("l;ylfu"), .mode = 1, .source_layout = 1};
    assert(ta_layout_engine_new((TAView){NULL, 0}) == NULL);
    assert(ta_layout_engine_new((TAView){NULL, 5}) == NULL);
    assert(ta_layout_engine_new(view("PIML and nothing else that belongs here")) == NULL);
    assert(ta_layout_engine_analyze(NULL, question) == NULL);
    assert(ta_layout_engine_version(NULL).length == 0);
    ta_layout_engine_reset(NULL);
    ta_layout_engine_free(NULL);
    ta_layout_answer_free(NULL);

    FILE *file = fopen(path, "rb");
    assert(file && fseek(file, 0, SEEK_END) == 0);
    size_t size = (size_t)ftell(file);
    rewind(file);
    uint8_t *data = malloc(size);
    assert(data && fread(data, 1, size, file) == size);
    fclose(file);
    data[size / 2] ^= 1;
    assert(ta_layout_engine_new((TAView){data, size}) == NULL);
    data[size / 2] ^= 1;
    TALayoutEngine *engine = ta_layout_engine_new((TAView){data, size});
    assert(engine);
    memset(data, 0, size); // The engine keeps nothing of it.
    free(data);
    assert(ta_layout_engine_version(engine).length > 0);

    TALayoutAnswer *answer = ta_layout_engine_analyze(engine, question);
    assert(answer && answer->count == 1 && answer->next_layout == 2 && !(answer->flags & 1));
    assert(answer->corrections[0].location == 0 && answer->corrections[0].length == 6);
    assert(answer->corrections[0].from_layout == 1 && answer->corrections[0].certain == 1);
    assert(says(answer->corrections[0].replacement, "สวัสดี"));
    assert(answer->corrections[0].reason.length > 0);
    ta_layout_answer_free(answer);

    // Positions are UTF-16 units: the emoji counts two, its UTF-8 four.
    ta_layout_engine_reset(engine);
    uint8_t layouts[9] = {0, 0, 0, 1, 1, 1, 1, 1, 1};
    question = (TALayoutQuestion){.text = view("🙂 l;ylfu"), .layouts = {layouts, 9},
        .app = view("app"), .field = view("field"), .caret = 9, .has_caret = 1, .has_layouts = 1,
        .mode = 2, .source_layout = 1};
    answer = ta_layout_engine_analyze(engine, question);
    assert(answer && answer->count == 1 && answer->next_layout == 0 && (answer->flags & 1));
    assert(answer->corrections[0].location == 3 && answer->corrections[0].length == 6);
    assert(answer->active_location == 0 && answer->active_length == 9);
    ta_layout_answer_free(answer);

    // Return ends the word that Auto still waits for.
    ta_layout_engine_reset(engine);
    uint8_t thai[4] = {2, 2, 2, 2};
    TALayoutQuestion last = {.text = view("ทำำะ"), .layouts = {thai, 4}, .has_layouts = 1,
        .mode = 1, .source_layout = 2};
    answer = ta_layout_engine_at_return(engine, last);
    assert(answer && answer->count == 1 && says(answer->corrections[0].replacement, "meet"));
    ta_layout_answer_free(answer);
    assert(ta_layout_engine_at_return(NULL, last) == NULL);

    const uint8_t invalid[] = {'l', 0xff};
    TALayoutQuestion wrong = question;
    wrong.text = (TAView){invalid, 2};
    assert(ta_layout_engine_analyze(engine, wrong) == NULL);
    wrong.text = (TAView){NULL, 9};
    assert(ta_layout_engine_analyze(engine, wrong) == NULL);
    wrong = question, wrong.layouts.length = 8;
    assert(ta_layout_engine_analyze(engine, wrong) == NULL);
    wrong = question, wrong.has_layouts = 0;
    assert(ta_layout_engine_analyze(engine, wrong) == NULL);
    wrong = question, wrong.app = (TAView){invalid, 2};
    assert(ta_layout_engine_analyze(engine, wrong) == NULL);
    wrong = question, wrong.field.length = 5000;
    assert(ta_layout_engine_analyze(engine, wrong) == NULL);
    wrong = question, wrong.caret = 10;
    assert(ta_layout_engine_analyze(engine, wrong) == NULL);
    wrong = question, wrong.mode = 0;
    assert(ta_layout_engine_analyze(engine, wrong) == NULL);
    wrong = question, wrong.source_layout = 3;
    assert(ta_layout_engine_analyze(engine, wrong) == NULL);
    layouts[4] = 7;
    assert(ta_layout_engine_analyze(engine, question) == NULL);
    layouts[4] = 1;

    // An empty text with null pointers is a question like any other.
    wrong = (TALayoutQuestion){.has_layouts = 1, .mode = 1, .source_layout = 2};
    answer = ta_layout_engine_analyze(engine, wrong);
    assert(answer && answer->count == 0);
    ta_layout_answer_free(answer);
    ta_layout_engine_free(engine);
}

static void check_conversion(const char *input, const TAKeyMapping *map, size_t count,
                             const char *expected) {
    TAResult result = ta_convert(view(input), map, count, 0);
    assert(result.flags == (expected != NULL));
    if (expected) {
        assert(result.text.length == strlen(expected));
        assert(memcmp(result.text.data, expected, result.text.length) == 0);
    }
    ta_bytes_free(result.text);
}

static void check_mapping_updates(void) {
    TAKeyMapping forward[] = {{'a', {0x0e01}, 1}, {'a', {0x0e02, 0x0e35}, 2}};
    const TAKeyMapping reverse = {0x0e01, {'a'}, 1};
    // Alternate directions, then reuse the same storage with a different count and contents.
    for (int i = 0; i < 3; ++i) {
        check_conversion("a", forward, 2, "ขี");
        check_conversion("ก", &reverse, 1, "a");
    }
    check_conversion("a", forward, 1, "ก");
    forward[1].target[1] = 0x0e32;
    check_conversion("a", forward, 2, "ขา");
    forward[1].target[1] = 0xd800;
    check_conversion("a", forward, 2, NULL);
    forward[1].length = 1;
    check_conversion("a", forward, 2, "ข");
    forward[1].source = 0x110000;
    check_conversion("a", forward, 2, NULL);
    forward[1].source = 'b';
    check_conversion("ab", forward, 2, "กข");
    check_conversion("a", NULL, 0, NULL);
}

int main(int count, char **arguments) {
    assert(count == 2);
    check_layout_engine(arguments[1]);
    check_mapping_updates();
    const TAKeyMapping map[] = {
        {'l', {0x0e2a}, 1}, {';', {0x0e27}, 1}, {'y', {0x0e31}, 1},
        {'f', {0x0e14}, 1}, {'u', {0x0e35}, 1}, {' ', {' '}, 1},
        {'.', {0x0e43}, 1},
    };
    // Stress allocation ownership and verify the C/Rust struct layout on each platform.
    for (int i = 0; i < 1000; ++i) {
        TAResult result = ta_convert(view("l;ylfu"), map, 6, 0);
        assert(result.flags == 1);
        assert(result.text.length == strlen("สวัสดี"));
        assert(memcmp(result.text.data, "สวัสดี", result.text.length) == 0);
        ta_bytes_free(result.text);
    }
    const uint8_t nul_input[] = {'l', 0, 'l'};
    const uint8_t nul_expected[] = {0xe0, 0xb8, 0xaa, 0, 0xe0, 0xb8, 0xaa};
    TAResult with_nul = ta_convert((TAView){nul_input, sizeof nul_input}, map, 6, 0);
    assert(with_nul.flags == 1 && with_nul.text.length == sizeof nul_expected);
    assert(memcmp(with_nul.text.data, nul_expected, sizeof nul_expected) == 0);
    ta_bytes_free(with_nul.text);
    TAResult result = ta_insertion_range(view("🙂 l;ylfu "), 0);
    assert(result.flags == 1 && result.location == 3 && result.length == 7);
    ta_bytes_free(result.text);
    result = ta_run_append(view("l;ylfu"), 1, view(" "), 1);
    assert(result.flags == 1 && result.layout == 1 && result.text.length == 7);
    ta_bytes_free(result.text);
    const uint8_t invalid[] = {0xff};
    result = ta_convert((TAView){invalid, 1}, map, 6, 0);
    assert(result.flags == 0);
    ta_bytes_free(result.text);
    result = ta_convert((TAView){NULL, 1}, map, 6, 0);
    assert(result.flags == 0);
    result = ta_convert(view("l"), NULL, 1, 0);
    assert(result.flags == 0);
    TAKeyMapping invalid_map = {'l', {0x0e2a}, 9};
    result = ta_convert(view("l"), &invalid_map, 1, 0);
    assert(result.flags == 0);
    invalid_map = (TAKeyMapping){'l', {0xd800}, 1};
    result = ta_convert(view("l"), &invalid_map, 1, 0);
    assert(result.flags == 0);
    TAEngine *engine = ta_engine_new((TAView){NULL, 0}, (TAView){NULL, 0}, view("hello\n"));
    assert(engine != NULL && ta_engine_available(engine) == 0);
    TAOptions options = {0, 0, 1, 0, 3.0, 2.0, 1.0};
    result = ta_conversion_span(engine, view("prefix l;ylfu"), map, 6, NULL, 0, options);
    assert(result.flags == 1 && result.location == 7 && result.length == 6);
    ta_bytes_free(result.text);
    options.active_layout = 1;
    result = ta_conversion_span(engine, view("."), map, 7, NULL, 0, options);
    assert(result.flags == 1 && result.location == 0 && result.length == 1);
    ta_bytes_free(result.text);
    options.active_layout = 2;
    result = ta_conversion_span(engine, view("."), map, 7, NULL, 0, options);
    assert(result.flags == 0);
    ta_bytes_free(result.text);
    result = ta_repair_mixed(engine, view("l;ylfu ครับ"), map, 7, NULL, 0, options);
    assert(result.flags == 0);
    ta_bytes_free(result.text);
    ta_engine_free(engine);
    ta_engine_free(NULL);
    puts("C ABI smoke passed");
    return 0;
}
