// Copyright 2026 ETH Zurich and University of Bologna.
//
// SPDX-License-Identifier: Apache-2.0
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//    http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// Author: Diyou Shen     <dishen@iis.ee.ethz.ch>

// Latency and issue-rate micro benchmark of one Core Complex: the primary hart of core 0 runs a
// few short sequences with everything already in the L1 (each section runs twice, the second run
// is reported), to compare configurations cycle by cycle, e.g. in a waveform:
//   1. dependent scalar loads (pointer chase): L1 hit latency of one Snitch load
//   2. independent scalar loads: Snitch load throughput
//   3. scalar stores, then a fence
//   4. independent vmacc.vx (scalar operand from Snitch): offload issue rate, then the
//      round trip of a vmv.x.s behind them
//   5. vle32 followed by vmv.x.s: vector load latency; vse32 followed by a fence
// In the measured run, each section is one pulse of the benchmark status flag
// (start_kernel/stop_kernel, the SPATZ_STATUS peripheral register), in the order above, to find it in
// a waveform; the flag is set outside the mcycle reads. The Spatz lock is held (full VRF, no
// arbitration on dual-scalar configs).

#include <benchmark.h>
#include <snrt.h>
#include <spatz_lock.h>
#include <stdint.h>
#include <stdio.h>

#define N_OPS 64
#define N_CHAIN 64

static uint32_t chain[N_CHAIN] __attribute__((section(".data"), aligned(64)));
static uint32_t buf[N_OPS] __attribute__((section(".data"), aligned(64)));
static uint32_t vbuf[64] __attribute__((section(".data"), aligned(64)));

// Cycles of each section, for the last run
enum { S_DEP_LD, S_IND_LD, S_ST, S_ST_FENCE, S_VMACC_ISSUE, S_VMACC_DONE, S_VLE, S_VSE, S_NUM };
static uint32_t cyc[S_NUM];

// Marks a section in the measured run
static int mark;
#define SECTION_START() \
  do {                  \
    if (mark)           \
      start_kernel();   \
  } while (0)
#define SECTION_STOP() \
  do {                 \
    if (mark)          \
      stop_kernel();   \
  } while (0)

static inline uint32_t cycle(void) {
  uint32_t c;
  asm volatile("csrr %0, mcycle" : "=r"(c)::"memory");
  return c;
}

// 16 dependent loads
#define LD16(p)                                                                                    \
  asm volatile("lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n"                       \
               "lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n"                       \
               "lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n"                       \
               "lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n"                       \
               : "+r"(p)::"memory")

static void run(void) {
  uint32_t t0, t1;

  // 1. Dependent loads: N_OPS loads, each address from the previous one
  uint32_t p = (uint32_t)&chain[0];
  SECTION_START();
  t0 = cycle();
  LD16(p);
  LD16(p);
  LD16(p);
  LD16(p);
  t1 = cycle();
  SECTION_STOP();
  cyc[S_DEP_LD] = t1 - t0;
  buf[0] = p;

  // 2. Independent loads: 8 loads into 8 registers, 8 times
  SECTION_START();
  t0 = cycle();
  for (int i = 0; i < N_OPS; i += 8) {
    asm volatile("lw t0, 0(%0)\n lw t1, 4(%0)\n lw t2, 8(%0)\n lw t3, 12(%0)\n"
                 "lw t4, 16(%0)\n lw t5, 20(%0)\n lw t6, 24(%0)\n lw a7, 28(%0)\n" ::"r"(&chain[i])
                 : "t0", "t1", "t2", "t3", "t4", "t5", "t6", "a7", "memory");
  }
  t1 = cycle();
  SECTION_STOP();
  cyc[S_IND_LD] = t1 - t0;

  // 3. Stores, then a fence
  SECTION_START();
  t0 = cycle();
  for (int i = 0; i < N_OPS; i += 8) {
    asm volatile("sw %1, 0(%0)\n sw %1, 4(%0)\n sw %1, 8(%0)\n sw %1, 12(%0)\n"
                 "sw %1, 16(%0)\n sw %1, 20(%0)\n sw %1, 24(%0)\n sw %1, 28(%0)\n" ::"r"(&buf[i]),
                 "r"(i)
                 : "memory");
  }
  t1 = cycle();
  cyc[S_ST] = t1 - t0;
  asm volatile("fence" ::: "memory");
  cyc[S_ST_FENCE] = cycle() - t1;
  SECTION_STOP();

  // 4. N_OPS independent vmacc.vx at vl 4 (one element group), rotating over 8 registers, then
  //    a vmv.x.s that waits for them
  uint32_t vl, x;
  asm volatile("vsetvli %0, %1, e32, m1, ta, ma" : "=r"(vl) : "r"(4));
  SECTION_START();
  t0 = cycle();
  for (int i = 0; i < N_OPS; i += 8) {
    asm volatile("vmacc.vx v0, %0, v8\n vmacc.vx v1, %0, v8\n vmacc.vx v2, %0, v8\n"
                 "vmacc.vx v3, %0, v8\n vmacc.vx v4, %0, v8\n vmacc.vx v5, %0, v8\n"
                 "vmacc.vx v6, %0, v8\n vmacc.vx v7, %0, v8\n" ::"r"(i));
  }
  t1 = cycle();
  asm volatile("vmv.x.s %0, v7" : "=r"(x));
  cyc[S_VMACC_ISSUE] = t1 - t0;
  cyc[S_VMACC_DONE] = cycle() - t0;
  SECTION_STOP();
  buf[1] = x;

  // 5. A vector load and the move of its first element back to Snitch, 8 times; then a vector
  //    store and a fence, 8 times
  asm volatile("vsetvli %0, %1, e32, m1, ta, ma" : "=r"(vl) : "r"(16));
  SECTION_START();
  t0 = cycle();
  for (int i = 0; i < 8; ++i) {
    asm volatile("vle32.v v16, (%0)" ::"r"(vbuf) : "memory");
    asm volatile("vmv.x.s %0, v16" : "=r"(x));
  }
  cyc[S_VLE] = cycle() - t0;
  SECTION_STOP();
  buf[2] = x;
  SECTION_START();
  t0 = cycle();
  for (int i = 0; i < 8; ++i) {
    asm volatile("vse32.v v16, (%0)" ::"r"(vbuf) : "memory");
    snrt_fence();
  }
  cyc[S_VSE] = cycle() - t0;
  SECTION_STOP();
}

int main() {
  const unsigned int hid = snrt_cluster_core_idx();

  if (hid == 0) {
    for (int i = 0; i < N_CHAIN; ++i)
      chain[i] = (uint32_t)&chain[(i + 1) % N_CHAIN];
    for (int i = 0; i < 64; ++i)
      vbuf[i] = i;
    snrt_fence();
    spatz_lock_acquire();
    // Warm-up run (instructions and data into the caches), then the measured one
    run();
    mark = 1;
    run();
    spatz_lock_release();

    printf("cc-latency, core 0, %u-op sections, hot\n", N_OPS);
    printf("  dependent loads:      %4u cycles (%u.%02u per load)\n", cyc[S_DEP_LD],
           cyc[S_DEP_LD] / N_OPS, cyc[S_DEP_LD] % N_OPS * 100 / N_OPS);
    printf("  independent loads:    %4u cycles\n", cyc[S_IND_LD]);
    printf("  stores:               %4u cycles, then fence %u\n", cyc[S_ST], cyc[S_ST_FENCE]);
    printf("  vmacc.vx issue:       %4u cycles, done (vmv.x.s back) %u\n", cyc[S_VMACC_ISSUE],
           cyc[S_VMACC_DONE]);
    printf("  vle32 + vmv.x.s x8:   %4u cycles\n", cyc[S_VLE]);
    printf("  vse32 + fence x8:     %4u cycles\n", cyc[S_VSE]);
  }
  snrt_cluster_hw_barrier();
  return 0;
}
