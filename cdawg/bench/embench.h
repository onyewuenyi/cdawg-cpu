// embench.h - the part of the C library that the Embench programs use.  build_set.sh gives it to them as <string.h>, <stdio.h> and so on
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#pragma once
#include <stddef.h>
void *memcpy(void *, const void *, size_t); void *memmove(void *, const void *, size_t); void *memset(void *, int, size_t);
int memcmp(const void *, const void *, size_t); size_t strlen(const char *); char *strchr(const char *, int);
int strcmp(const char *, const char *); int strncmp(const char *, const char *, size_t);
void exit(int); void abort(void); int printf(const char *, ...); int puts(const char *);
double sqrt(double); double fabs(double); float sqrtf(float); float fabsf(float);      // instructions, with -fno-math-errno
typedef long time_t;
#define assert(x) ((void)0)
static inline int isdigit(int c) { return c >= '0' && c <= '9'; }
static inline int isxdigit(int c) { return isdigit(c) || ((c | 32) >= 'a' && (c | 32) <= 'f'); }
static inline int isspace(int c) { return c == ' ' || (c >= '\t' && c <= '\r'); }
static inline int tolower(int c) { return c >= 'A' && c <= 'Z' ? c + 32 : c; }
