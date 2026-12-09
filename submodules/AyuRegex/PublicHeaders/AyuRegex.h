#ifndef AYU_REGEX_H
#define AYU_REGEX_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define AYU_REGEX_MAX_PATTERN_LENGTH 1024
#define AYU_REGEX_MAX_TEXT_LENGTH 16384
#define AYU_REGEX_MAX_TIME_NS 2000000

#define AYU_REGEX_ERROR (-1)
#define AYU_REGEX_NO_MATCH 0
#define AYU_REGEX_MATCH 1

typedef struct AyuRegex AyuRegex;

// Lengths count UTF-16 code units. A compiled pattern owns its data.
AyuRegex *AyuRegexCompile(const uint16_t *pattern, size_t length, bool caseInsensitive);
void AyuRegexDestroy(AyuRegex *regex);

// The budget is capped at AYU_REGEX_MAX_TIME_NS. Error includes exhaustion of any limit.
int32_t AyuRegexFind(const AyuRegex *regex, const uint16_t *text, size_t length, uint64_t timeLimitNanoseconds);

#ifdef __cplusplus
}
#endif

#endif
