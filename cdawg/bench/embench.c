// embench.c - what the Embench programs (addins/embench-iot) need around them: start code, board functions, a few library functions.
// The toolchain comes without a C library.  Embench checks its results itself: main returns 0 if they are right
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#include "embench.h"
typedef unsigned long u64;
extern volatile u64 tohost;
int main(void);
void initialise_board(void) {}
void start_trigger(void) { *(volatile char *)0x10000007 = 1; }      // the simulator's statistics cover only the timed part
void stop_trigger(void) { *(volatile char *)0x10000007 = 2; __asm__ volatile("fence"); }
void exit(int code) { tohost = code ? 3 : 1; for (;;); }
void abort(void) { exit(1); }
void enter(void) { exit(main()); }
__asm__(".section .text.init,\"ax\"\n.globl _start\n_start: la sp, stk\n li t0, 0x2000\n csrs mstatus, t0\n call enter\n"
        ".section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n.bss\n.balign 16\n.skip 65536\nstk:\n.text\n");

void *memcpy(void *d, const void *s, size_t n) {
  char *a = d; const char *b = s;
  if (!(((u64)a | (u64)b) & 7)) for (; n >= 8; n -= 8, a += 8, b += 8) *(u64 *)a = *(const u64 *)b;
  while (n--) *a++ = *b++;
  return d; }
void *memmove(void *d, const void *s, size_t n) {
  char *a = d; const char *b = s;
  if (a < b) while (n--) *a++ = *b++; else while (n--) a[n] = b[n];
  return d; }
void *memset(void *d, int c, size_t n) {
  char *a = d; u64 w = (c & 255) * 0x0101010101010101ul;
  for (; n && ((u64)a & 7); n--) *a++ = c;
  for (; n >= 8; n -= 8, a += 8) *(u64 *)a = w;
  while (n--) *a++ = c;
  return d; }
int memcmp(const void *x, const void *y, size_t n) { const unsigned char *a = x, *b = y; for (; n--; a++, b++) if (*a != *b) return *a - *b; return 0; }
size_t strlen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
char *strchr(const char *s, int c) { for (;; s++) { if (*s == (char)c) return (char *)s; if (!*s) return 0; } }
int strcmp(const char *a, const char *b) { while (*a && *a == *b) a++, b++; return *(const unsigned char *)a - *(const unsigned char *)b; }
int strncmp(const char *a, const char *b, size_t n) { while (n && *a && *a == *b) a++, b++, n--; return n ? *(const unsigned char *)a - *(const unsigned char *)b : 0; }
int printf(const char *f, ...) { return 0; }      // only for finding faults in the programs
int puts(const char *s) { return 0; }
