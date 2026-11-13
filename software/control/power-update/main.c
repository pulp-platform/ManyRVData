// Copyright 2025 ETH Zurich and University of Bologna.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Power-update kernel of the control algorithm, on core 0 (it touches one
// row of N elements per iteration, less work than a barrier):
//
//   - CTRL_CASES updates taken from a golden run at early, middle and late
//     iterations, run in pairs. DUAL_HART=0: the primary hart runs both cases
//     of a pair back to back with the Spatz lock held (full VRF). DUAL_HART=1:
//     the two harts of core 0 run one case each at the same time: without the
//     lock on a dual-thread Spatz (two threads, each on half of the VRF), else
//     each update holding the lock.
//     Each pair restores its input state outside the timed region and runs
//     NUM_RUNS times; the last run is hot.
//   - The finalization of all M users on the final state, on the primary hart.
//
// Both are checked against the golden model.

#include <benchmark.h>
#include <snrt.h>
#include <spatz_lock.h>
#include <stdio.h>

#include DATAHEADER
#include "kernel/power_update.c"

#define NUM_RUNS 2

#ifndef DUAL_HART
#define DUAL_HART 0
#endif

#if DUAL_HART && SNRT_NUM_SCALAR_PER_CORE != 2
#error "DUAL_HART needs a dual-scalar configuration"
#endif

#ifndef SNRT_SPATZ_DUAL_THREAD
#define SNRT_SPATZ_DUAL_THREAD 0
#endif

// Cases per pair, and the per-case buffers (one per case of a pair)
#define PAIR 2

static int32_t p_row[PAIR][CTRL_N] __attribute__((section(".data"), aligned(64)));
static int32_t res_alloc[PAIR][CTRL_N] __attribute__((section(".data"), aligned(64)));
static int32_t ua_row[PAIR][CTRL_N] __attribute__((section(".data"), aligned(64)));
static int32_t klist[PAIR][CTRL_N] __attribute__((section(".data"), aligned(64)));
static int32_t nalloc[PAIR] __attribute__((section(".data")));
static int32_t delta[PAIR] __attribute__((section(".data")));
static int32_t delta_fin[CTRL_M] __attribute__((section(".data")));

// Start and end cycle of each hart's timed region (DUAL_HART=1), and of each case (DUAL_HART=0)
static unsigned int t_start[PAIR] __attribute__((section(".data")));
static unsigned int t_end[PAIR] __attribute__((section(".data")));

static void copy(int32_t *dst, const int32_t *src, unsigned int n) {
  for (unsigned int i = 0; i < n; ++i)
    dst[i] = src[i];
}

static int check(const char *name, const int32_t *got, const int32_t *exp,
                 unsigned int n) {
  int err = 0;
  for (unsigned int i = 0; i < n; ++i) {
    if (got[i] != exp[i]) {
      if (err == 0)
        printf("%s[%u] = %d, expected %d\n", name, i, got[i], exp[i]);
      ++err;
    }
  }
  return err;
}

// Restore the input state of case c into buffer b
static void load_case(unsigned int b, unsigned int c) {
  copy(p_row[b], ctrl_case_p + c * CTRL_N, CTRL_N);
  copy(res_alloc[b], ctrl_case_res + c * CTRL_N, CTRL_N);
  copy(klist[b], ctrl_case_kl + c * CTRL_N, CTRL_N);
  for (unsigned int i = 0; i < CTRL_N; ++i)
    ua_row[b][i] = 0;
  nalloc[b] = ctrl_case_nal[c];
}

static void run_case(unsigned int b, unsigned int c) {
  delta[b] = pu_update(p_row[b], ctrl_case_g + c * CTRL_N, res_alloc[b], ua_row[b], klist[b],
                       &nalloc[b], ctrl_case_k[c], CTRL_N);
}

static int check_case(unsigned int b, unsigned int c, unsigned int cyc) {
  const unsigned int k = ctrl_case_k[c];
  int e = check("P", p_row[b], ctrl_case_p_exp + c * CTRL_N, CTRL_N);
  if (delta[b] != ctrl_case_d_exp[c]) {
    printf("Delta = %d, expected %d\n", delta[b], ctrl_case_d_exp[c]);
    ++e;
  }
  if (!res_alloc[b][k] || !ua_row[b][k] || nalloc[b] != ctrl_case_nal[c] + 1 ||
      klist[b][nalloc[b] - 1] != (int32_t)k) {
    printf("allocation maps not updated\n");
    ++e;
  }
  printf("  iteration %3d: user %2d subcarrier %3d, n %2d -> %2d: %u cycles%s\n", ctrl_case_j[c],
         ctrl_case_w[c], k, ctrl_case_nal[c], nalloc[b], cyc, e ? " MISMATCH" : "");
  return e;
}

int main() {
  const unsigned int cid = snrt_cluster_vpu_idx();
  const unsigned int hart = !snrt_cluster_is_primary();
  // Harts that run cases: the primary hart of core 0, and its second hart with DUAL_HART
  const int active = cid == 0 && (hart == 0 || DUAL_HART);
  int err = 0;

  if (active) {
    if (!DUAL_HART)
      spatz_lock_acquire();
    pu_set_vlmax();
  }
  if (active && hart == 0) {
    pu_init_tab();
    printf("power update, M %u N %u, core 0, %s, vl %u\n", CTRL_M, CTRL_N,
           !DUAL_HART              ? "one hart, cases back to back, Spatz lock held"
           : SNRT_SPATZ_DUAL_THREAD ? "two harts, one case each, no Spatz lock"
                                    : "two harts, one case each, each update under the Spatz lock",
           pu_vlmax);
  }

  unsigned int pair_sum = 0;
  for (unsigned int c0 = 0; c0 < CTRL_CASES; c0 += PAIR) {
    const unsigned int nc = CTRL_CASES - c0 < PAIR ? CTRL_CASES - c0 : PAIR;
#pragma clang loop unroll(disable)
    for (int run = 0; run < NUM_RUNS; ++run) {
      if (active) {
        if (DUAL_HART) {
          if (hart < nc)
            load_case(hart, c0 + hart);
        } else {
          for (unsigned int b = 0; b < nc; ++b)
            load_case(b, c0 + b);
        }
        snrt_fence();
      }
      snrt_cluster_hw_barrier();

      if (active) {
        if (DUAL_HART) {
          unsigned int t0 = benchmark_get_cycle();
          if (hart < nc) {
            // Without the dual thread both harts share one set of vector registers and CSRs, so
            // each update holds the lock
            if (!SNRT_SPATZ_DUAL_THREAD)
              spatz_lock_acquire();
            run_case(hart, c0 + hart);
            snrt_fence();
            if (!SNRT_SPATZ_DUAL_THREAD)
              spatz_lock_release();
          }
          t_start[hart] = t0;
          t_end[hart] = benchmark_get_cycle();
        } else {
          for (unsigned int b = 0; b < nc; ++b) {
            unsigned int t0 = benchmark_get_cycle();
            run_case(b, c0 + b);
            snrt_fence();
            t_start[b] = t0;
            t_end[b] = benchmark_get_cycle();
          }
        }
        snrt_fence_snitch();
      }
      snrt_cluster_hw_barrier();
    }

    if (active && hart == 0) {
      // Pair time: from the first start to the last end
      unsigned int s = t_start[0], e = t_end[0];
      for (unsigned int b = 1; b < nc; ++b) {
        s = t_start[b] < s ? t_start[b] : s;
        e = t_end[b] > e ? t_end[b] : e;
      }
      // The harts read their own cycle counters: the start skew shows they agree
      printf("pair %u: %u cycles, start skew %d\n", c0 / PAIR, e - s,
             nc > 1 ? (int)(t_start[1] - t_start[0]) : 0);
      pair_sum += e - s;
      for (unsigned int b = 0; b < nc; ++b)
        err += check_case(b, c0 + b, t_end[b] - t_start[b]);
    }
    // The second hart must not load its next case before the check has read this one
    snrt_cluster_hw_barrier();
  }

  if (active && hart == 0) {
    printf("all pairs: %u cycles\n", pair_sum);

    // Finalization of all users, NUM_RUNS times on the same input
    unsigned int cyc = 0;
#pragma clang loop unroll(disable)
    for (int run = 0; run < NUM_RUNS; ++run) {
      copy(delta_fin, ctrl_fin_delta, CTRL_M);
      snrt_fence();
      unsigned int t0 = benchmark_get_cycle();
      pu_finalize(ctrl_fin_P, ctrl_fin_G, ctrl_fin_klist, ctrl_fin_nalloc,
                  delta_fin, 0, CTRL_M, CTRL_N);
      snrt_fence();
      cyc = benchmark_get_cycle() - t0;
    }
    int e = check("final P", ctrl_fin_P, ctrl_fin_P_exp, CTRL_M * CTRL_N);
    e += check("final Delta", delta_fin, ctrl_fin_delta_exp, CTRL_M);
    printf("finalization of %u users: %u cycles%s\n", CTRL_M, cyc,
           e ? " MISMATCH" : "");
    err += e;
    printf(err ? "Check Failed!\n" : "Check passed.\n");
  }
  if (active && !DUAL_HART)
    spatz_lock_release();
  snrt_cluster_hw_barrier();
  return err ? -1 : 0;
}
