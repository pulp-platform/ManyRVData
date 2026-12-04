# Copyright 2026 ETH Zurich and University of Bologna.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Author: Diyou Shen, ETH Zurich

#########################
##  CachePool Cluster  ##
#########################

# Number of groups
num_groups ?= 4

# 2×2 mesh
num_groups_x ?= 2

# Number of tiles
num_tiles_per_group ?= 4

# Number of Core Complex slots (each holding num_scalar_per_core harts)
num_cores_per_tile  ?= 4

# Core datawidth
data_width ?= 32

# Core addrwidth
addr_width ?= 32

num_lg_ports_per_core ?= 2

num_rg_ports_per_core ?= 1

num_noc_ports_per_tile ?= 4


######################
##  CachePool Tile  ##
######################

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

# Use folded (skewed) data banks
l1d_use_folded ?= 1

# Fold-way group size for skewed folded banks (0 = auto: min(4, ways))
l1d_fold_way_group ?= 0

# Use hash-based way selection (required by l1d_use_folded / l1d_use_fwd_buf)
l1d_use_hash_way ?= 1

# Enable the SRAM forwarding buffer (requires l1d_use_hash_way)
l1d_use_fwd_buf ?= 1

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

# 2 Snitch scalar harts sharing one Spatz per Core Complex
num_scalar_per_core ?= 2

# Dual-scalar builds default to more concurrent barrier slots
num_barrier_slots ?= 4

# Turn on dual thread support
spatz_dual_thread ?= 1

# Deeper offload FIFO per hart, so each thread keeps instructions for the Spatz issue picker
spatz_offload_depth ?= 8

# Thread picker: prefer a thread whose next instruction's unit (VLSU / VFU) can take it
spatz_picker ?= unit-aware


#####################
##  L2 Main Memory ##
#####################
# DRAM type (selects DRAMSys config)
dram_type ?= HBM2

# L2 number of channels
l2_channel ?= 4

# L2 bank width (DRAM width, change with care)
l2_bank_width ?= 512

# L2 interleaving factor (in order of bank_width)
l2_interleave ?= 16


##################
##  Peripherals ##
##################
# Hardware stack size (in Byte)
stack_hw_size ?= 1024

# Stack size (total, including share and private, 32'h800)
stack_tot_size ?= 2048
