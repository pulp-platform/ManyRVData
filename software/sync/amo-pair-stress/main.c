// Copyright 2025 ETH Zurich and University of Bologna.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Lock and AMO stress for the harts of one tile, aimed at dual-scalar builds where the two harts
// of a core complex issue AMOs to the same word at once. Each participating hart takes the RLC
// spin lock (amoswap test-and-set, fence + amoswap release) AMO_ITERS times and bumps a plain
// counter inside it, then does AMO_ITERS amoadds on a shared word. A lock acquire that spins
// longer than AMO_SPIN_LIMIT cycles reports the lock word and fails the test.
// AMO_HARTS: number of participating harts, ids 0 .. AMO_HARTS-1 (2 = one CC on dual builds).

#include <benchmark.h>
#include <snrt.h>
#include <stdio.h>
#include <stdint.h>

#ifndef AMO_HARTS
#define AMO_HARTS 8
#endif
#ifndef AMO_ITERS
#define AMO_ITERS 200
#endif
#ifndef AMO_SPIN_LIMIT
#define AMO_SPIN_LIMIT 200000u
#endif

static volatile int lock __attribute__((section(".data"))) = 0;
static volatile uint32_t counter __attribute__((section(".data"))) = 0;
static volatile uint32_t amo_word __attribute__((section(".data"))) = 0;
static volatile uint32_t stuck __attribute__((section(".data"))) = 0;

static void delay(volatile int n) { for (; n > 0; n--); }

static int lock_acquire(void) {
  const uint32_t t0 = benchmark_get_cycle();
  while (__sync_lock_test_and_set(&lock, 1)) {
    delay(10);
    if (benchmark_get_cycle() - t0 > AMO_SPIN_LIMIT) return -1;
  }
  return 0;
}

static void lock_release(void) {
  asm volatile("fence rw, rw" ::: "memory");
  asm volatile("amoswap.w zero, zero, %0" : "+A"(lock));
  delay(10);
}

int main() {
  const unsigned int cid = snrt_cluster_core_idx();
  const int active = cid < AMO_HARTS;

  snrt_cluster_hw_barrier();
  const uint32_t t0 = benchmark_get_cycle();
  if (active) {
    for (int i = 0; i < AMO_ITERS && !stuck; i++) {
      if (lock_acquire()) {
        stuck = 1;
        printf("[amo] hart %u stuck in acquire, iteration %d, lock word %d, counter %u\n", cid, i,
               lock, counter);
        break;
      }
      counter = counter + 1;
      lock_release();
    }
    for (int i = 0; i < AMO_ITERS; i++) {
      __atomic_fetch_add(&amo_word, 1u, __ATOMIC_RELAXED);
    }
  }
  const uint32_t t1 = benchmark_get_cycle();
  snrt_cluster_hw_barrier();

  int ret = 0;
  if (cid == 0) {
    const uint32_t gold = AMO_HARTS * AMO_ITERS;
    printf("[amo] harts %u, iters %u: counter %u, amo_word %u, gold %u, lock %d, cycles %u\n",
           (unsigned)AMO_HARTS, (unsigned)AMO_ITERS, counter, amo_word, gold, lock, t1 - t0);
    ret = (stuck || counter != gold || amo_word != gold) ? -1 : 0;
  }
  snrt_cluster_hw_barrier();
  return ret;
}
