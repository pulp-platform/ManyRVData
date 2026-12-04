// Generated register defines for cachepool_peripheral

// Copyright information found in source file:
// Copyright 2020 ETH Zurich and University of Bologna.

// Licensing information found in source file:
// Licensed under Solderpad Hardware License, Version 0.51, see LICENSE for
// details. SPDX-License-Identifier: SHL-0.51

#ifndef _CACHEPOOL_PERIPHERAL_REG_DEFS_
#define _CACHEPOOL_PERIPHERAL_REG_DEFS_

#ifdef __cplusplus
extern "C" {
#endif
// Number of 32-bit tile-select registers. Default 2 covers up to 64 tiles
// (16 groups x 4 tiles).
#define CACHEPOOL_PERIPHERAL_PARAM_NUM_TILE_SEL_REGS 2

// Number of independent hardware barrier round trackers (must match
// hardware/src/cachepool_pkg.sv NumBarrierSlots).
#define CACHEPOOL_PERIPHERAL_PARAM_NUM_BARRIER_SLOTS 4

// Register width
#define CACHEPOOL_PERIPHERAL_PARAM_REG_WIDTH 32

// Hardware barrier register. Loads to this register will block until all
// cores have
#define CACHEPOOL_PERIPHERAL_HW_BARRIER_REG_OFFSET 0x0

// Spatz ownership acquire for dual-Snitch core complexes. Load
#define CACHEPOOL_PERIPHERAL_SPATZ_LOCK_ACQUIRE_REG_OFFSET 0x4

// Spatz ownership release for dual-Snitch core complexes. Load
#define CACHEPOOL_PERIPHERAL_SPATZ_LOCK_RELEASE_REG_OFFSET 0x8

// Controls prefetching of the instruction cache.
#define CACHEPOOL_PERIPHERAL_ICACHE_PREFETCH_ENABLE_REG_OFFSET 0xc
#define CACHEPOOL_PERIPHERAL_ICACHE_PREFETCH_ENABLE_ICACHE_PREFETCH_ENABLE_BIT 0

// Sets the status of the Spatz cluster.
#define CACHEPOOL_PERIPHERAL_SPATZ_STATUS_REG_OFFSET 0x10
#define CACHEPOOL_PERIPHERAL_SPATZ_STATUS_SPATZ_CLUSTER_PROBE_BIT 0

// Store cycle counts of kernels
#define CACHEPOOL_PERIPHERAL_SPATZ_CYCLE_REG_OFFSET 0x14

// Controls the cluster boot process.
#define CACHEPOOL_PERIPHERAL_CLUSTER_BOOT_CONTROL_REG_OFFSET 0x18

// End of computation and exit status register
#define CACHEPOOL_PERIPHERAL_CLUSTER_EOC_EXIT_REG_OFFSET 0x1c
#define CACHEPOOL_PERIPHERAL_CLUSTER_EOC_EXIT_EOC_EXIT_MASK 0xf
#define CACHEPOOL_PERIPHERAL_CLUSTER_EOC_EXIT_EOC_EXIT_OFFSET 0
#define CACHEPOOL_PERIPHERAL_CLUSTER_EOC_EXIT_EOC_EXIT_FIELD                   \
  ((bitfield_field32_t){                                                       \
      .mask = CACHEPOOL_PERIPHERAL_CLUSTER_EOC_EXIT_EOC_EXIT_MASK,             \
      .index = CACHEPOOL_PERIPHERAL_CLUSTER_EOC_EXIT_EOC_EXIT_OFFSET})

// Controls the configurations of L1 DCache SPM size.
#define CACHEPOOL_PERIPHERAL_CFG_L1D_SPM_REG_OFFSET 0x20
#define CACHEPOOL_PERIPHERAL_CFG_L1D_SPM_SPM_SIZE_MASK 0x3ff
#define CACHEPOOL_PERIPHERAL_CFG_L1D_SPM_SPM_SIZE_OFFSET 0
#define CACHEPOOL_PERIPHERAL_CFG_L1D_SPM_SPM_SIZE_FIELD                        \
  ((bitfield_field32_t){                                                       \
      .mask = CACHEPOOL_PERIPHERAL_CFG_L1D_SPM_SPM_SIZE_MASK,                  \
      .index = CACHEPOOL_PERIPHERAL_CFG_L1D_SPM_SPM_SIZE_OFFSET})

// Controls the L1 DCache flushing and invalidation.
#define CACHEPOOL_PERIPHERAL_CFG_L1D_INSN_REG_OFFSET 0x24
#define CACHEPOOL_PERIPHERAL_CFG_L1D_INSN_INSN_MASK 0x3
#define CACHEPOOL_PERIPHERAL_CFG_L1D_INSN_INSN_OFFSET 0
#define CACHEPOOL_PERIPHERAL_CFG_L1D_INSN_INSN_FIELD                           \
  ((bitfield_field32_t){.mask = CACHEPOOL_PERIPHERAL_CFG_L1D_INSN_INSN_MASK,   \
                        .index =                                               \
                            CACHEPOOL_PERIPHERAL_CFG_L1D_INSN_INSN_OFFSET})

// One-hot tile selection mask for private-partition flush.
#define CACHEPOOL_PERIPHERAL_CFG_L1D_TILE_SEL_TILE_FIELD_WIDTH 32
#define CACHEPOOL_PERIPHERAL_CFG_L1D_TILE_SEL_TILE_FIELDS_PER_REG 1
#define CACHEPOOL_PERIPHERAL_CFG_L1D_TILE_SEL_MULTIREG_COUNT 2

// One-hot tile selection mask for private-partition flush.
#define CACHEPOOL_PERIPHERAL_CFG_L1D_TILE_SEL_0_REG_OFFSET 0x28

// One-hot tile selection mask for private-partition flush.
#define CACHEPOOL_PERIPHERAL_CFG_L1D_TILE_SEL_1_REG_OFFSET 0x2c

// Per-slot group participation mask for the cluster-level hardware
#define CACHEPOOL_PERIPHERAL_HW_BARRIER_PARTICIPATION_MASK_GROUP_FIELD_WIDTH 32
#define CACHEPOOL_PERIPHERAL_HW_BARRIER_PARTICIPATION_MASK_GROUP_FIELDS_PER_REG \
  1
#define CACHEPOOL_PERIPHERAL_HW_BARRIER_PARTICIPATION_MASK_MULTIREG_COUNT 4

// Per-slot group participation mask for the cluster-level hardware
#define CACHEPOOL_PERIPHERAL_HW_BARRIER_PARTICIPATION_MASK_0_REG_OFFSET 0x30

// Per-slot group participation mask for the cluster-level hardware
#define CACHEPOOL_PERIPHERAL_HW_BARRIER_PARTICIPATION_MASK_1_REG_OFFSET 0x34

// Per-slot group participation mask for the cluster-level hardware
#define CACHEPOOL_PERIPHERAL_HW_BARRIER_PARTICIPATION_MASK_2_REG_OFFSET 0x38

// Per-slot group participation mask for the cluster-level hardware
#define CACHEPOOL_PERIPHERAL_HW_BARRIER_PARTICIPATION_MASK_3_REG_OFFSET 0x3c

// Controls the L1 DCache flushing and invalidation.
#define CACHEPOOL_PERIPHERAL_L1D_SPM_COMMIT_REG_OFFSET 0x40
#define CACHEPOOL_PERIPHERAL_L1D_SPM_COMMIT_COMMIT_BIT 0

// Starts the L1D instruction in CFG_L1D_INSN on the tiles selected by
#define CACHEPOOL_PERIPHERAL_L1D_INSN_COMMIT_REG_OFFSET 0x44
#define CACHEPOOL_PERIPHERAL_L1D_INSN_COMMIT_COMMIT_BIT 0

// Busy while a committed L1D instruction or a changed setting is still being
#define CACHEPOOL_PERIPHERAL_L1D_FLUSH_STATUS_REG_OFFSET 0x48
#define CACHEPOOL_PERIPHERAL_L1D_FLUSH_STATUS_STATUS_BIT 0

// L1D partitioning: private bank count and how it is folded. Applied when
// the
#define CACHEPOOL_PERIPHERAL_L1D_PRIVATE_REG_OFFSET 0x4c
#define CACHEPOOL_PERIPHERAL_L1D_PRIVATE_PARTITION_MASK 0x7
#define CACHEPOOL_PERIPHERAL_L1D_PRIVATE_PARTITION_OFFSET 0
#define CACHEPOOL_PERIPHERAL_L1D_PRIVATE_PARTITION_FIELD                       \
  ((bitfield_field32_t){                                                       \
      .mask = CACHEPOOL_PERIPHERAL_L1D_PRIVATE_PARTITION_MASK,                 \
      .index = CACHEPOOL_PERIPHERAL_L1D_PRIVATE_PARTITION_OFFSET})
#define CACHEPOOL_PERIPHERAL_L1D_PRIVATE_GROUP_FOLD_BIT 3

// Starting address of private L1D partition. Applied when the value changes,
// no
#define CACHEPOOL_PERIPHERAL_L1D_ADDR_REG_OFFSET 0x50

// L1D bypass: requests from L1D_ADDR up (below the stack) skip the L1 data
// cache.
#define CACHEPOOL_PERIPHERAL_L1D_BYPASS_REG_OFFSET 0x54
#define CACHEPOOL_PERIPHERAL_L1D_BYPASS_EN_BIT 0

// Cache xbar offset setting. Applied when the value changes, no commit
#define CACHEPOOL_PERIPHERAL_XBAR_OFFSET_REG_OFFSET 0x58
#define CACHEPOOL_PERIPHERAL_XBAR_OFFSET_OFFSET_MASK 0x1f
#define CACHEPOOL_PERIPHERAL_XBAR_OFFSET_OFFSET_OFFSET 0
#define CACHEPOOL_PERIPHERAL_XBAR_OFFSET_OFFSET_FIELD                          \
  ((bitfield_field32_t){.mask = CACHEPOOL_PERIPHERAL_XBAR_OFFSET_OFFSET_MASK,  \
                        .index =                                               \
                            CACHEPOOL_PERIPHERAL_XBAR_OFFSET_OFFSET_OFFSET})

#ifdef __cplusplus
} // extern "C"
#endif
#endif // _CACHEPOOL_PERIPHERAL_REG_DEFS_
       // End generated register defines for cachepool_peripheral