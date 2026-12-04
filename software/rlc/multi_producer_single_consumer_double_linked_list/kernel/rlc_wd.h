// Copyright 2025 ETH Zurich and University of Bologna.
// SPDX-License-Identifier: Apache-2.0

/* Hang watchdog (RLC_WATCHDOG=1, debug only). Every kernel hart publishes what it is doing in its
   own line of rlc_wd[]; an idle hart (RLC_WD_MONITOR) watches the progress counters and prints
   every hart's state once nothing has moved for RLC_WD_WINDOW cycles. Spinning on a lock does
   not count as progress, so a stuck hart shows the lock it waits on. */
#ifndef RLC_WD_H
#define RLC_WD_H

#include <stdint.h>
#include <snrt.h>

#ifndef RLC_WATCHDOG
#define RLC_WATCHDOG 0
#endif

enum { RLC_WD_IDLE = 0, RLC_WD_PROD = 1, RLC_WD_CONS = 2, RLC_WD_SPIN = 3, RLC_WD_MM = 4,
       RLC_WD_PRINTF = 5, RLC_WD_END = 6 };

#if RLC_WATCHDOG
#define RLC_WD_HARTS 16
#ifndef RLC_WD_MONITOR
#define RLC_WD_MONITOR 8u
#endif
#ifndef RLC_WD_WINDOW
#define RLC_WD_WINDOW 200000u
#endif
typedef struct {
  volatile uint32_t phase, info, count, pad[13];
} rlc_wd_t;
static rlc_wd_t rlc_wd[RLC_WD_HARTS] __attribute__((aligned(64))) __attribute__((section(".data")));

static inline void rlc_wd_set(uint32_t phase, uint32_t info, int progress) {
  const uint32_t h = snrt_cluster_core_idx();
  if (h >= RLC_WD_HARTS) return;
  rlc_wd[h].phase = phase;
  rlc_wd[h].info = info;
  if (progress) rlc_wd[h].count++;
}
#define RLC_WD(phase, info, progress) rlc_wd_set((phase), (uint32_t)(uintptr_t)(info), (progress))
#else
#define RLC_WD(phase, info, progress) do { } while (0)
#endif

#endif /* RLC_WD_H */
