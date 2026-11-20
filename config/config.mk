# Copyright 2025 ETH Zurich and University of Bologna.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Author: Diyou Shen, ETH Zurich


########################
##  CachePool flavor  ##
########################

# The flavour `config` is resolved in the top-level Makefile, see the README
include $(CACHEPOOL_DIR)/config/$(config).mk

#####################
##  DRAM Type       ##
#####################

# DRAM type used by DRAMSys.
# Supported values: DDR3, DDR4, LPDDR4, HBM2
dram_type ?= HBM2

# Refill data width: always one full 512b cache line per beat. The DRAM converters send
# single beats only, and the L1 bypass path packs data + routing info into one beat.
# DDR variants waste part of the width (1866*8/1000 = 15B/cyc of real bandwidth).
refill_data_width_default := 512

#########################
##  CachePool Cluster  ##
#########################

# Number of groups
num_groups ?= 1

# X dimension of the group mesh (Y = num_groups / num_groups_x)
num_groups_x ?= 1

# Number of tiles
num_tiles_per_group ?= 4
num_tiles = $(shell echo $$(( $(num_groups) * $(num_tiles_per_group))))

# Intra-group remote ports per core (to other tiles in the same group)
num_lg_ports_per_core ?= 1

# Number of cores
num_cores_per_tile ?= 4
num_cores ?= $(shell echo $$(( $(num_tiles) * $(num_cores_per_tile))))

# Inter-group remote ports per core (to remote groups, via the L1 NoC)
num_rg_ports_per_core ?= 0

# NoC router channels per tile (concentrates each tile's inter-group traffic)
num_noc_ports_per_tile ?= 1

# Core datawidth
data_width ?= 32

# Core addrwidth
addr_width ?= 32

# Bootrom datawidth: must equal the L2 refill width, the bootrom is only read by full-line
# iCache refills on the wide L2 path
bootrom_data_width ?= $(refill_data_width)


######################
##  CachePool Tile  ##
######################

# Refill interconnection data width (auto-derived from dram_type; override in flavor files)
refill_data_width ?= $(refill_data_width_default)

##### L1 Data Cache #####

# L1 data cacheline width (in Bit)
l1d_cacheline_width ?= 512

# L1 data cache banking factor (how many banks per core?)
l1d_bank_factor ?= 1

# L1 coalecsing window
l1d_coal_window ?= 2

# L1 data cache number of ways per
l1d_num_way ?= 4

# L1 data cache size per tile (KiB)
l1d_tile_size ?= 256

# L1 data cache tag width (TODO: should be calcualted)
l1d_tag_data_width ?= 92

### Derieved parameters, do NOT change ###
# L1 data cache number of banks per tile
l1d_num_banks := $(shell echo $$(( $(num_cores_per_tile) * $(l1d_num_way) * $(l1d_bank_factor) )))

# L1 data cache number of cacheline
l1d_depth     := $(shell echo $$(( $(l1d_tile_size) * 8192 / $(l1d_cacheline_width) )))


####################
##  CachePool CC  ##
####################
# Spatz fpu support?
spatz_fpu_en ?= 1

# Spatz number of FPU
spatz_num_fpu ?= 4

# Spatz number of IPU
spatz_num_ipu ?= 4

# Spatz max outstanding transactions
spatz_max_trans ?= 32

# Snitch/FPU max outstanding transactions
snitch_max_trans ?= 16

# Number of Snitch scalar harts sharing one Spatz per Core Complex (1 or 2)
num_scalar_per_core ?= 1

# Dual-thread Spatz (1 or 0), only with num_scalar_per_core=2: while the Spatz lock is free, the
# VRF is split between the two harts, each getting half-length vector registers
spatz_dual_thread ?= 0

# Depth of each hart's offload request FIFO in front of Spatz (>= 2)
spatz_offload_depth ?= 2

# Thread picker of a dual-thread Spatz in Free mode:
#   round-robin: alternate between the threads
#   weighted:    weighted round-robin (spatz_wrr_weight0/1 grants per turn)
#   unit-aware:  offer only a thread whose next instruction's unit can take it, weighted round-robin
spatz_picker ?= round-robin
# Weighted round-robin: grants per turn of thread 0 / thread 1 (1 to 15)
spatz_wrr_weight0 ?= 1
spatz_wrr_weight1 ?= 1

# Number of independent hardware barrier slots
num_barrier_slots ?= 2


#########################
##  AXI configuration  ##
#########################

# axi_user_width sets the AXI 'user' field that carries refill_user_t over the
# cache->L2 AXI.  Hard requirement: axi_user_width >= $bits(refill_user_t).
# This floor is now enforced in RTL by ASSERT_INIT(CheckAxiUserFitsRefillUser)
# in cachepool_cluster.sv, and the cluster zero-extends refill_user_t onto the
# (wider) AXI user port at the reqrsp_to_axi call site.
#
#   refill_user_t = bypass(1) + bank_id(BankIDWidth) + tile_id(TileIDWidth)
#                 + l2_src_id + cache_info_t + burst_req_t
#   cache_info_t  = {for_write_pend, depth, way}   -- NOTE: NO tile_id inside.
#
# BankIDWidth depends only on cores-per-tile (constant across a tile-count
# sweep with num_cores_per_tile fixed), not on the total tile count. So the
# only tile-count-dependent term in refill_user_t is TileIDWidth =
# clog2(NumTiles), and that's already added exactly once, downstream, by
# cachepool_pkg.sv (SpatzAxiUserWidth = AXI_USER_WIDTH + clog2(NumTiles) +
# bits(l2_id_t) + 1 for bypass) -- no need to also grow axi_user_width with NumTiles here.
#
# axi_user_base below is the width needed at NumTiles=1 (TileIDWidth=0),
# i.e. bank_id + cache_info_t + burst_req_t only.
#
# Do NOT let axi_user_width drop below that: the MSB of bank_id would be
# truncated on the AXI loopback and refill responses would route back to the
# wrong slv port (e.g. bank_id=4 aliases to bank_id=0, sending cb=3's refill
# response to the icache bypass slot, making cb=3 hang). The ASSERT_INIT
# above catches this at elaboration.

ifeq ($(l1d_cacheline_width),512)
  axi_user_base := 18
else ifeq ($(l1d_cacheline_width),256)
  axi_user_base := 19
else ifeq ($(l1d_cacheline_width),128)
  axi_user_base := 22
endif

axi_user_width := $(axi_user_base)

#####################
##  L2 Main Memory ##
#####################

# DRAM base address and size (hex: 0x8000_0000, 0x2000_0000)
dram_addr ?= 2147483648
dram_len  ?= 536870912

# Uncached region base address and size (hex: 0xC000_0000, 0x2000_0000)
uncached_addr ?= 3221225472
uncached_len  ?= 536870912

# L2 number of channels
l2_channel ?= 4

# L2 bank width (DRAM width, change with care)
l2_bank_width ?= 512

# L2 interleaving factor (in order of bank_width)
l2_interleave ?= 16


##################
##  Peripherals ##
##################
# Stack start address (32'hBFFF_F800)
stack_addr ?= 3221223424

# Hardware stack size (in Byte)
stack_hw_size ?= 1024

# Stack size (total, including share and private, 32'h800)
stack_tot_size ?= 2048

### Derieved parameters, do NOT change ###
# Hardware stack depth
stack_hw_depth := $(shell echo $$(( $(stack_hw_size) * 8 / $(data_width) )))

# Total stack depth
stack_tot_depth := $(shell echo $$(( $(stack_tot_size) * 8 / $(data_width) )))

# Peripheral start address (32'hC000_0000)
periph_start_addr ?= 3221225472

# Boot address (32'h1000)
boot_addr ?= 4096

# UART address (32'hC001_0000)
uart_addr ?= 3221291008

# Group-level configuration registers, written by the cluster peripheral over the
# L2 mesh. Group g owns one word at group_cfg_base + g * group_cfg_stride.
# Base (32'hD000_0000)
group_cfg_base ?= 3489660928
# Stride per group (32'h100)
group_cfg_stride ?= 256

# Reset values of the L1D/xbar configuration, shared by the cluster peripheral
# registers and the group-level copies so both always come out of reset equal.
# Cache xbar offset (bit position selecting the cache bank)
l1d_xbar_offset_rst ?= 14
# Private partition size and fold (L1D_PRIVATE)
l1d_private_rst ?= 0
# Start address of the private L1D partition (32'hA000_0000)
l1d_private_addr_rst ?= 2684354560
# Instruction cache prefetching enable
icache_prefetch_rst ?= 1
