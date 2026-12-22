#include <tree_sitter/api.h>
#include <regex.h>
#include <stdlib.h>
#include <string.h>

#define LANGUAGES(X) X(python) X(javascript) X(typescript) X(tsx) X(json) X(bash) \
    X(swift) X(yaml) X(toml) X(html) X(css) X(c) X(cpp) X(sql)
#define DECLARE(name) extern const TSLanguage *tree_sitter_##name(void);
LANGUAGES(DECLARE)

typedef struct {
    uint32_t capture;
    const char *literal;
    regex_t regex;
    bool matches_regex;
} Predicate;

typedef struct {
    TSParser *parser;
    TSTree *tree;
    TSQuery *query;
    Predicate *predicates;
    uint16_t *source;
    uint32_t length;
} Syntax;

typedef void (*Capture)(void *, uint32_t, uint32_t, const char *, int);

void mv_syntax_free(Syntax *syntax) {
    if (!syntax) return;
    ts_parser_delete(syntax->parser);
    if (syntax->tree) ts_tree_delete(syntax->tree);
    if (syntax->query) {
        if (syntax->predicates) {
            for (uint32_t i = 0; i < ts_query_pattern_count(syntax->query); i++) {
                if (syntax->predicates[i].matches_regex) regfree(&syntax->predicates[i].regex);
            }
            free(syntax->predicates);
        }
        ts_query_delete(syntax->query);
    }
    free(syntax->source);
    free(syntax);
}

Syntax *mv_syntax_new(const char *name, const char *query) {
    const TSLanguage *language = NULL;
#define CHOOSE(id) if (!strcmp(name, #id)) language = tree_sitter_##id();
    LANGUAGES(CHOOSE)
    if (!language) return NULL;
    Syntax *syntax = calloc(1, sizeof(Syntax));
    if (!syntax) return NULL;
    syntax->parser = ts_parser_new();
    uint32_t offset;
    TSQueryError error;
    syntax->query = ts_query_new(language, query, (uint32_t)strlen(query), &offset, &error);
    if (!ts_parser_set_language(syntax->parser, language) || !syntax->query) {
        mv_syntax_free(syntax);
        return NULL;
    }
    uint32_t patterns = ts_query_pattern_count(syntax->query);
    syntax->predicates = calloc(patterns, sizeof(Predicate));
    if (!syntax->predicates) {
        mv_syntax_free(syntax);
        return NULL;
    }
    for (uint32_t i = 0; i < patterns; i++) {
        Predicate *predicate = &syntax->predicates[i];
        uint32_t count, length;
        const TSQueryPredicateStep *steps = ts_query_predicates_for_pattern(syntax->query, i, &count);
        if (count < 4 || steps[1].type != TSQueryPredicateStepTypeCapture ||
            steps[2].type != TSQueryPredicateStepTypeString) continue;
        const char *operation = ts_query_string_value_for_id(syntax->query, steps[0].value_id, &length);
        const char *value = ts_query_string_value_for_id(syntax->query, steps[2].value_id, &length);
        predicate->capture = steps[1].value_id;
        if (!strcmp(operation, "eq?")) predicate->literal = value;
        if (!strcmp(operation, "match?")) {
            predicate->matches_regex = regcomp(&predicate->regex, value, REG_EXTENDED | REG_ENHANCED | REG_NOSUB) == 0;
        }
    }
    return syntax;
}

static bool matches_predicate(const Predicate *predicate, const TSQueryMatch *match, const uint16_t *source) {
    if (!predicate->literal && !predicate->matches_regex) return true;
    for (uint16_t i = 0; i < match->capture_count; i++) {
        if (match->captures[i].index != predicate->capture) continue;
        TSNode node = match->captures[i].node;
        uint32_t start = ts_node_start_byte(node) / 2;
        uint32_t length = ts_node_end_byte(node) / 2 - start;
        char small[256];
        char *value = length < sizeof(small) ? small : malloc(length + 1);
        if (!value) return false;
        // Bundled predicates match ASCII identifiers and comment delimiters.
        for (uint32_t j = 0; j < length; j++) {
            uint16_t unit = source[start + j];
            value[j] = unit < 128 ? (char)unit : '~';
        }
        value[length] = 0;
        bool accepted = predicate->literal ? !strcmp(value, predicate->literal)
            : regexec(&predicate->regex, value, 0, NULL, 0) == 0;
        if (value != small) free(value);
        if (!accepted) return false;
    }
    return true;
}

static TSPoint point(const uint16_t *source, uint32_t length) {
    TSPoint result = {0, 0};
    for (uint32_t i = 0; i < length; i++) {
        if (source[i] == '\n') {
            result.row++;
            result.column = 0;
        } else {
            result.column += 2;
        }
    }
    return result;
}

static void diagnostics(TSNode root, Capture capture, void *context) {
    TSTreeCursor cursor = ts_tree_cursor_new(root);
    do {
        TSNode node = ts_tree_cursor_current_node(&cursor);
        if (ts_node_is_missing(node) || ts_node_is_error(node)) {
            capture(context, ts_node_start_byte(node) / 2, ts_node_end_byte(node) / 2,
                    ts_node_type(node), ts_node_is_missing(node) ? 2 : 1);
        } else if (ts_node_has_error(node) && ts_tree_cursor_goto_first_child(&cursor)) {
            continue;
        }
        while (!ts_tree_cursor_goto_next_sibling(&cursor)) {
            if (!ts_tree_cursor_goto_parent(&cursor)) {
                ts_tree_cursor_delete(&cursor);
                return;
            }
        }
    } while (1);
}

void mv_syntax_parse(Syntax *syntax, const uint16_t *source, uint32_t length,
                     Capture capture, void *context) {
    if (syntax->tree) {
        uint32_t start = 0, oldEnd = syntax->length, newEnd = length;
        while (start < oldEnd && start < newEnd && syntax->source[start] == source[start]) start++;
        while (oldEnd > start && newEnd > start && syntax->source[oldEnd - 1] == source[newEnd - 1]) {
            oldEnd--;
            newEnd--;
        }
        TSInputEdit edit = {start * 2, oldEnd * 2, newEnd * 2,
                            point(source, start), point(syntax->source, oldEnd), point(source, newEnd)};
        ts_tree_edit(syntax->tree, &edit);
    }
    TSTree *tree = ts_parser_parse_string_encoding(syntax->parser, syntax->tree, (const char *)source,
                                                 length * 2, TSInputEncodingUTF16LE);
    if (syntax->tree) ts_tree_delete(syntax->tree);
    syntax->tree = tree;
    free(syntax->source);
    syntax->source = length ? malloc(length * 2) : NULL;
    if (length) memcpy(syntax->source, source, length * 2);
    syntax->length = length;
    if (!tree) return;
    TSNode root = ts_tree_root_node(tree);
    TSQueryCursor *cursor = ts_query_cursor_new();
    ts_query_cursor_exec(cursor, syntax->query, root);
    TSQueryMatch match;
    uint32_t index;
    while (ts_query_cursor_next_capture(cursor, &match, &index)) {
        if (!matches_predicate(&syntax->predicates[match.pattern_index], &match, source)) {
            ts_query_cursor_remove_match(cursor, match.id);
            continue;
        }
        TSQueryCapture item = match.captures[index];
        uint32_t nameLength;
        const char *name = ts_query_capture_name_for_id(syntax->query, item.index, &nameLength);
        capture(context, ts_node_start_byte(item.node) / 2, ts_node_end_byte(item.node) / 2, name, 0);
    }
    ts_query_cursor_delete(cursor);
    diagnostics(root, capture, context);
}
