#pragma once
#include <stdbool.h>
#include <stdint.h>

// Bits 0...7 attest a seed word in en, es, de, uk, ru, pl, fr, pt respectively.
// Bit 10 permits testing an alphanumeric spelling against number-row accent keys.
// Bit 8 protects the original spelling. Bit 9 accepts the target word shape.
// Bit 11 permits testing only an exact initialism, even with bit 8 set.
// Bit 12 attests an uppercase shared initialism, never a lowercase word.
// Bit 13 identifies a shared product spelling across compatible keyboards.
uint32_t otc_lexical_evidence(const char *word);

// Build only into a new, private staging file. Returns the unique spelling
// count (ordinary and exact-case entries), or zero on failure. All strings
// are NUL-terminated UTF-8.
uint64_t simba_build_dictionary(const char *format, const char *input_path, const char *output_path);

// An open dictionary owns its immutable bytes. Keep the handle alive until
// every lookup has completed, then release it exactly once.
void *simba_open_dictionary(const char *path);
uint64_t simba_dictionary_count(const void *handle);
bool simba_dictionary_contains(const void *handle, const char *word);
// Legacy files stay readable but lack both the exact-case entries and marker.
bool simba_dictionary_has_abbreviation_index(const void *handle);
bool simba_dictionary_contains_abbreviation(const void *handle, const char *word);
void simba_close_dictionary(void *handle);
