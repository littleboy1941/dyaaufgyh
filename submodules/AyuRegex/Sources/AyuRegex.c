#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include "AyuRegex.h"

#include <stdlib.h>
#include <time.h>
#include <unicode/uregex.h>

enum {
    AyuRegexEngineTimeLimit = 4,
    AyuRegexEngineStackLimit = 256 * 1024,
    AyuRegexFindClockInterval = 64,
};

struct AyuRegex {
    URegularExpression *pattern;
};

typedef struct AyuRegexDeadline {
    uint64_t nanoseconds;
    unsigned int positionsScanned;
} AyuRegexDeadline;

static bool monotonicNanoseconds(uint64_t *nanoseconds) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) {
        return false;
    }
    *nanoseconds = (uint64_t)now.tv_sec * UINT64_C(1000000000) + (uint64_t)now.tv_nsec;
    return true;
}

static bool hasTimeRemaining(const AyuRegexDeadline *deadline) {
    uint64_t now;
    return monotonicNanoseconds(&now) && now < deadline->nanoseconds;
}

static UBool U_CALLCONV continueMatch(const void *context, int32_t steps) {
    (void)steps;
    return hasTimeRemaining(context);
}

static UBool U_CALLCONV continueFind(const void *context, int64_t matchIndex) {
    (void)matchIndex;
    AyuRegexDeadline *deadline = (AyuRegexDeadline *)context;
    // The find callback may run at each input position, even for a simple miss.
    ++deadline->positionsScanned;
    return deadline->positionsScanned % AyuRegexFindClockInterval != 0 || hasTimeRemaining(deadline);
}

AyuRegex *AyuRegexCompile(const uint16_t *pattern, size_t length, bool caseInsensitive) {
    if (pattern == NULL || length == 0 || length > AYU_REGEX_MAX_PATTERN_LENGTH) {
        return NULL;
    }

    uint32_t flags = UREGEX_MULTILINE | UREGEX_ERROR_ON_UNKNOWN_ESCAPES;
    if (caseInsensitive) {
        flags |= UREGEX_CASE_INSENSITIVE;
    }
    UErrorCode status = U_ZERO_ERROR;
    URegularExpression *compiled = uregex_open(pattern, (int32_t)length, flags, NULL, &status);
    if (compiled == NULL) {
        return NULL;
    }
    if (U_FAILURE(status)) {
        uregex_close(compiled);
        return NULL;
    }

    AyuRegex *regex = malloc(sizeof(*regex));
    if (regex == NULL) {
        uregex_close(compiled);
        return NULL;
    }
    regex->pattern = compiled;
    return regex;
}

void AyuRegexDestroy(AyuRegex *regex) {
    if (regex != NULL) {
        uregex_close(regex->pattern);
        free(regex);
    }
}

int32_t AyuRegexFind(const AyuRegex *regex, const uint16_t *text, size_t length, uint64_t timeLimitNanoseconds) {
    if (regex == NULL || (text == NULL && length != 0) || length > AYU_REGEX_MAX_TEXT_LENGTH || timeLimitNanoseconds == 0) {
        return AYU_REGEX_ERROR;
    }
    if (length == 0) {
        return AYU_REGEX_NO_MATCH;
    }

    uint64_t now;
    if (!monotonicNanoseconds(&now)) {
        return AYU_REGEX_ERROR;
    }
    if (timeLimitNanoseconds > AYU_REGEX_MAX_TIME_NS) {
        timeLimitNanoseconds = AYU_REGEX_MAX_TIME_NS;
    }
    AyuRegexDeadline deadline = { .nanoseconds = now + timeLimitNanoseconds };

    // A clone shares the compiled pattern and owns the mutable match state.
    UErrorCode status = U_ZERO_ERROR;
    URegularExpression *matcher = uregex_clone(regex->pattern, &status);
    if (matcher == NULL) {
        return AYU_REGEX_ERROR;
    }
    uregex_setTimeLimit(matcher, AyuRegexEngineTimeLimit, &status);
    uregex_setStackLimit(matcher, AyuRegexEngineStackLimit, &status);
    uregex_setMatchCallback(matcher, continueMatch, &deadline, &status);
    uregex_setFindProgressCallback(matcher, continueFind, &deadline, &status);
    uregex_setText(matcher, text, (int32_t)length, &status);
    UBool matched = uregex_find(matcher, 0, &status);
    uregex_close(matcher);

    if (U_FAILURE(status) || !hasTimeRemaining(&deadline)) {
        return AYU_REGEX_ERROR;
    }
    return matched ? AYU_REGEX_MATCH : AYU_REGEX_NO_MATCH;
}
