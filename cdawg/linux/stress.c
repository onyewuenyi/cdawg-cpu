// stress.c - self-checking tests of what Linux needs from the core and a boot barely uses: task switches with integer, floating-point and
// vector state, page faults, copy on write, protection changes, signals, threads and code written at run time.  Exit status: tests failed
// usage: stress [test]
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#define _GNU_SOURCE
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
typedef uint64_t u64; typedef uint32_t u32;
#define NEED(c) do { if (!(c)) { printf("  line %d: %s\n", __LINE__, #c); fflush(stdout); return 1; } } while (0)
#define PAGE 4096
static u64 mix(u64 x) { x ^= x >> 31; x *= 0x9e3779b97f4a7c15ull; return x ^ x >> 29; }
static u64 now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000ull + t.tv_nsec; }
static void *map(size_t n, int prot, int fl) { return mmap(0, n, prot, MAP_PRIVATE | MAP_ANONYMOUS | fl, -1, 0); }

// n children run f(k) at the same time; the result is how many failed
static int children(int n, int (*f)(int)) {
  int bad = 0, st; fflush(stdout);
  for (int k = 0; k < n; k++) { pid_t p = fork(); if (p < 0) return 100; if (!p) _exit(f(k)); }
  for (int k = 0; k < n; k++) { if (wait(&st) < 0 || !WIFEXITED(st) || WEXITSTATUS(st)) { bad++; printf("  child status %x\n", st); } }
  return bad;
}

// registers across timer preemption: no system call in the loop, since a system call may discard the vector registers
static int regs_child(int k) {
  u64 seed = mix(k + 1), end = now() + 60000000, bad = 0, v[8], w[8]; double d = k + 0.5, e = d; size_t vl;
  for (int i = 0; i < 8; i++) v[i] = mix(seed + i);
  do {
    long n = 20000;
    asm volatile("vsetivli %[vl], 2, e64, m1, ta, ma\n vle64.v v1, (%[v])\n vadd.vx v2, v1, %[s]\n vmv.v.v v31, v2\n fmv.d ft11, %[d]\n fmv.d fs11, %[d]\n"
      "1: addi %[n], %[n], -1\n vadd.vx v3, v1, %[s]\n vmsne.vv v0, v3, v31\n vcpop.m t0, v0\n add %[b], %[b], t0\n"
      "vmsne.vv v0, v2, v31\n vcpop.m t0, v0\n add %[b], %[b], t0\n feq.d t0, ft11, fs11\n xori t0, t0, 1\n add %[b], %[b], t0\n bnez %[n], 1b\n"
      "vse64.v v31, (%[w])\n fmv.d %[e], ft11"
      : [vl] "=&r"(vl), [n] "+&r"(n), [b] "+&r"(bad), [e] "=f"(e) : [v] "r"(v), [w] "r"(w), [s] "r"(seed), [d] "f"(d)
      : "t0", "ft11", "fs11", "v0", "v1", "v2", "v3", "v31", "memory");
    NEED(!bad); NEED(e == d); NEED(vl == 2 && w[0] == v[0] + seed && w[1] == v[1] + seed);
  } while (now() < end);
  return 0;
}
static int regs(void) { return children(4, regs_child); }

static u64 *cow; enum { COWN = 64 };
static int cow_child(int k) {
  for (int r = 0; r < 3; r++) {
    for (int p = 0; p < COWN; p++) { u64 *q = cow + p * 512; NEED(q[p] == (r ? mix(p * 8 + k + r - 1) : mix(p))); q[p] = mix(p * 8 + k + r); }
    sched_yield();
  }
  return 0;
}
static int copy_on_write(void) {
  NEED((cow = map(COWN * PAGE, 3, 0)) != MAP_FAILED);
  for (int p = 0; p < COWN; p++) cow[p * 512 + p] = mix(p);
  NEED(!children(4, cow_child));
  for (int p = 0; p < COWN; p++) NEED(cow[p * 512 + p] == mix(p));
  return munmap(cow, COWN * PAGE);
}

static volatile int faults; static void *volatile fault_at;
static void on_segv(int s, siginfo_t *i, void *c) { faults++; fault_at = i->si_addr; if (mprotect((void *)((u64)i->si_addr & -PAGE), PAGE, 3)) _exit(99); }
static int protection(void) {
  enum { N = 48 }; char *m = map(N * PAGE, 3, 0); NEED(m != MAP_FAILED);
  struct sigaction a = {.sa_sigaction = on_segv, .sa_flags = SA_SIGINFO}; sigaction(SIGSEGV, &a, 0);
  for (int r = 0; r < 3; r++) {
    memset(m, r + 1, N * PAGE); NEED(!mprotect(m, N * PAGE, r == 1 ? PROT_NONE : PROT_READ)); faults = 0;
    for (int p = 0; p < N; p++) { char *q = m + p * PAGE + p * 8; if (r != 1) NEED(*q == r + 1 && faults == p); *(volatile char *)q = 77; NEED(faults == p + 1 && fault_at == q && *q == 77 && q[1] == r + 1); }
  }
  NEED(!madvise(m, N * PAGE, MADV_DONTNEED)); for (int p = 0; p < N; p++) NEED(m[p * PAGE + p * 8] == 0);
  m[5 * PAGE] = 9; char *g = mremap(m, N * PAGE, 4 * N * PAGE, MREMAP_MAYMOVE); NEED(g != MAP_FAILED && g[5 * PAGE] == 9 && g[(4 * N - 1) * PAGE] == 0);
  signal(SIGSEGV, SIG_DFL); return munmap(g, 4 * N * PAGE);
}

static int huge_pages(void) {                                   // 2 MiB pages, then split by a protection change and an unmap
  size_t H = 2 << 20; char *m = map(3 * H, 3, 0), *h = (char *)(((u64)m + H - 1) & -H); NEED(m != MAP_FAILED);
  madvise(h, 2 * H, MADV_HUGEPAGE);
  for (size_t i = 0; i < 2 * H; i += PAGE) *(u64 *)(h + i) = mix(i);
  NEED(!mprotect(h + 16 * PAGE, PAGE, PROT_READ)); NEED(!munmap(h + 32 * PAGE, PAGE));
  for (size_t i = 0; i < 2 * H; i += PAGE) if (i != 32 * PAGE) NEED(*(u64 *)(h + i) == mix(i));
  return munmap(m, 3 * H);
}

static int ring[5][2]; enum { TURNS = 150 };
static int ring_child(int k) {
  u64 t; for (int i = 0; i < TURNS; i++) { NEED(read(ring[k][0], &t, 8) == 8); t = t * 3 + k; NEED(write(ring[k + 1][1], &t, 8) == 8); } return 0;
}
static int pipes(void) {                                        // a token through four processes: two switches per step
  u64 t = 1, x = 1; int st; for (int k = 0; k < 5; k++) NEED(!pipe(ring[k])); fflush(stdout);
  for (int k = 0; k < 4; k++) { pid_t p = fork(); NEED(p >= 0); if (!p) _exit(ring_child(k)); }
  for (int i = 0; i < TURNS; i++) { NEED(write(ring[0][1], &t, 8) == 8 && read(ring[4][0], &t, 8) == 8); for (int k = 0; k < 4; k++) x = x * 3 + k; NEED(t == x); }
  for (int k = 0; k < 4; k++) NEED(wait(&st) > 0 && st == 0);
  for (int k = 0; k < 5; k++) { close(ring[k][0]); close(ring[k][1]); }
  return 0;
}

static int code_child(int k) {                                  // functions rewritten in place: lui a0, x; addiw a0, a0, y; ret
  u32 *c = map(PAGE, 7, 0); NEED(c != MAP_FAILED);
  for (int i = 0; i < 60; i++) {
    int v = (int)mix(i * 4 + k); u32 hi = ((u32)v + 0x800) & 0xfffff000; int at = i % 3 * 16;
    c[at] = hi | 0x537; c[at + 1] = ((u32)v - hi) << 20 | 0x5051b; c[at + 2] = 0x8067;
    __builtin___clear_cache((char *)c, (char *)c + PAGE); NEED(((int (*)(void))(c + at))() == v);
    if (i % 8 == 0) sched_yield();
  }
  return 0;
}
static int new_code(void) { return children(3, code_child); }

static volatile int alarms; static volatile double sink; static sigjmp_buf back;
static void on_alarm(int s) { alarms++; double x = alarms; for (int i = 0; i < 20; i++) x = x * 1.25 + i; sink = x; char b[200]; memset(b, alarms, sizeof b); asm volatile("" : : "r"(b) : "memory"); }
static void on_ill(int s) { siglongjmp(back, 1); }
static __attribute__((noipa)) double work(void) { double a = 1, b = 0; float f[64]; asm volatile("" : : : "memory"); for (int i = 0; i < 64; i++) f[i] = i; for (int i = 0; i < 12000; i++) { a = a * 1.0000001 + b; b += 1e-9; f[i & 63] += (float)a; } for (int i = 0; i < 64; i++) b += f[i]; return a + b; }
static int signals(void) {                                      // floating-point and vector work gives the same result when interrupted
  double want = work(); struct itimerval t = {{0, 3000}, {0, 3000}}, off = {0}; signal(SIGALRM, on_alarm); alarms = 0; setitimer(ITIMER_REAL, &t, 0);
  for (int i = 0; alarms < 8; i++) { NEED(i < 5000); NEED(work() == want); }
  setitimer(ITIMER_REAL, &off, 0); int n = 0; signal(SIGILL, on_ill);
  for (volatile int i = 0; i < 5; i++) { if (sigsetjmp(back, 1)) n++; else { asm volatile(".word 0"); return 1; } }
  NEED(n == 5); return 0;
}

static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t cv = PTHREAD_COND_INITIALIZER; static long locked, amo; static int turn; static __thread long mine;
static void *thread(void *a) {
  int k = (int)(long)a;
  for (int i = 0; i < 100; i++) {
    pthread_mutex_lock(&mu); while (turn != k) pthread_cond_wait(&cv, &mu); turn = (k + 1) % 4; locked++; pthread_cond_broadcast(&cv); pthread_mutex_unlock(&mu);
    __atomic_fetch_add(&amo, k + 1, __ATOMIC_SEQ_CST); mine += k;
  }
  return (void *)mine;
}
static int threads(void) {
  pthread_t t[4]; void *r; for (long k = 0; k < 4; k++) NEED(!pthread_create(&t[k], 0, thread, (void *)k));
  for (long k = 0; k < 4; k++) { NEED(!pthread_join(t[k], &r)); NEED((long)r == 100 * k); }
  NEED(locked == 400 && amo == 1000); return 0;
}

static int files(void) {
  enum { N = 24 * PAGE }; static u64 b[N / 8], c[N / 8]; int f = open("/tmp/stress", O_RDWR | O_CREAT | O_TRUNC, 0600); NEED(f >= 0);
  for (int i = 0; i < N / 8; i++) b[i] = mix(i);
  NEED(write(f, b, N) == N); u64 *m = mmap(0, N, 3, MAP_SHARED, f, 0); NEED(m != MAP_FAILED && !memcmp(m, b, N));
  for (int p = 0; p < N / PAGE; p++) m[p * 512 + p] = b[p * 512 + p] = ~(u64)p;
  NEED(pread(f, c, N, 0) == N && !memcmp(b, c, N)); NEED(pread(f, (char *)c + 3, 9000, 4093) == 9000 && !memcmp((char *)c + 3, (char *)b + 4093, 9000));
  munmap(m, N); close(f); return unlink("/tmp/stress");
}
static int programs(void) { for (int i = 0; i < 4; i++) { int s = system("x=$(echo one two | cat | md5sum); [ ${#x} = 35 ] && exit 7"); NEED(WIFEXITED(s) && WEXITSTATUS(s) == 7); } return 0; }

int main(int c, char **v) {
  static const struct { const char *n; int (*f)(void); } T[] = {{"registers", regs}, {"copy_on_write", copy_on_write}, {"protection", protection}, {"huge_pages", huge_pages},
    {"pipes", pipes}, {"new_code", new_code}, {"signals", signals}, {"threads", threads}, {"files", files}, {"programs", programs}};
  int bad = 0;
  for (unsigned i = 0; i < sizeof T / sizeof *T; i++) if (c < 2 || !strcmp(v[1], T[i].n)) {
    u64 t = now(); int r = T[i].f(); bad += !!r; printf("stress %-14s %s %6llu us\n", T[i].n, r ? "FAIL" : "pass", (unsigned long long)(now() - t) / 1000); fflush(stdout); }
  return bad;
}
