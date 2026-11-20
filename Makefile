# Copyright 2025 ETH Zurich and University of Bologna.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Author: Diyou Shen, ETH Zurich


###############
#  Directory  #
###############
SHELL = /usr/bin/env bash
ROOT_DIR := $(patsubst %/,%, $(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
CACHEPOOL_DIR := $(shell git rev-parse --show-toplevel 2>/dev/null || echo $$CACHEPOOL_DIR)

# Software root (toolchain.mk depends on this)
SOFTWARE_DIR ?= ${CACHEPOOL_DIR}/software

# Host compilers (for DPI, simulators, tools)
CXX_PATH ?= $(shell command -v $(CXX))
CC_PATH  ?= $(shell command -v $(CC))
# Runtime library directory of CXX (rpath of the simulation DPI libraries)
GCC_LIB  ?= $(dir $(realpath $(shell $(CXX) -print-file-name=libstdc++.so)))

# Tools
CMAKE  ?= cmake-3.28.3
PYTHON ?= python3

# -------- Toolchain (exports GCC/LLVM/Spike/Bender install dirs) --------
include toolchain.mk

###############
#  Directory  #
###############

## Hardware related
HARDWARE_DIR          ?= ${CACHEPOOL_DIR}/hardware
DEP_DIR               ?= ${HARDWARE_DIR}/deps
### Spatz related
SPATZ_DIR             ?= ${DEP_DIR}/spatz
SPZ_CLS_DIR           ?= ${SPATZ_DIR}/hw/system/spatz_cluster
### DramSys
DRAMSYS_DIR           ?= ${DEP_DIR}/dram_rtl_sim
DRAMSYS_PATH          := ${DRAMSYS_DIR}/dramsys_lib/DRAMSys
DRAMSYS_LIB_PATH      := ${DRAMSYS_PATH}/build/lib
DRAMSYS_RES_PATH      := ${DRAMSYS_PATH}/configs

## Software subpaths
SPATZ_SW_DIR          ?= ${SPATZ_DIR}/sw

## Simulation related
SIM_DIR               ?= ${CACHEPOOL_DIR}/sim
SIMLIB_DIR            ?= ${SIM_DIR}/simlib
SNLIB_DIR             ?= ${SPATZ_DIR}/hw/ip/snitch_test/src
BOOTLIB_DIR           := ${SPZ_CLS_DIR}/test
WORK_DIR              := ${SIM_DIR}/work
SIMBIN_DIR            := ${SIM_DIR}/bin
TB_DIR                := ${HARDWARE_DIR}/tb
DPI_PATH              := ${TB_DIR}/dpi
DRAM_CFG_PATH         := ${TB_DIR}/dram_config
DPI_LIB               ?= work-dpi
DEBUG                 ?= 0

## Bender usage (binary comes from toolchain.mk install)
BENDER                ?= ${BENDER_INSTALL_DIR}/bender
CACHE_PATH            := $(shell [ -x "$(BENDER)" ] && $(BENDER) path insitu-cache || true)

# Configurations
# Fixed: config/config.mk always includes the flavours from here
override CFG_DIR      := ${CACHEPOOL_DIR}/config
config_default        := cachepool_fpu_4g

# Last used configuration: an explicit `config` is recorded as the symlink LRU.mk -> <config>.mk,
# and a run without `config` reuses it, falling back to config_default if there is none.
# A stale link (its flavour no longer exists, e.g. after a branch switch) is removed.
LRU_MK                := $(CFG_DIR)/LRU.mk
LRU_TARGET            := $(shell readlink $(LRU_MK) 2>/dev/null)
ifneq ($(filter command line environment,$(origin config)),)
  config_source := $(origin config)
  ifneq ($(wildcard $(CFG_DIR)/$(config).mk),)
    ifneq ($(LRU_TARGET),$(config).mk)
      $(shell ln -sfn $(config).mk $(LRU_MK))
    endif
  endif
else ifneq ($(realpath $(LRU_MK)),)
  config        := $(basename $(notdir $(LRU_TARGET)))
  config_source := last used, from $(LRU_MK)
else
  config        := $(config_default)
  config_source := default
  ifneq ($(LRU_TARGET),)
    $(shell rm -f $(LRU_MK))
    config_source := default, removed stale $(LRU_MK) -> $(LRU_TARGET)
  endif
endif

ifeq ($(MAKELEVEL),0)
  $(info Using config $(config) ($(config_source)))
endif

# Compiler choice for SW cmake
COMPILER              ?= llvm

############
#  Bender  #
############
BENDER_VERSION ?= 0.28.1
.PHONY: bender check-bender
bender: $(BENDER_INSTALL_DIR)/bender
check-bender:
	@if [ -x "$(BENDER)" ]; then \
	  req="bender $(BENDER_VERSION)"; \
	  current="$$($(BENDER) --version)"; \
	  if [ "$$(printf '%s\n' "$${req}" "$${current}" | sort -V | head -n1)" != "$${req}" ]; then \
	    echo "Existing bender is older than $(BENDER_VERSION); reinstalling..."; \
	    rm -rf $(BENDER_INSTALL_DIR); \
	    $(MAKE) bender; \
	  fi \
	else \
	  $(MAKE) bender; \
	fi

.PHONY: checkout
checkout: bender
	${BENDER} checkout

#################
# Prerequisites #
#################

.EXPORT_ALL_VARIABLES:

config_mk       := $(abspath $(CACHEPOOL_DIR)/config/config.mk)
HJSON_TEMPLATE  := $(CFG_DIR)/cachepool.hjson.tmpl
HJSON_OUT       := $(CFG_DIR)/cachepool.hjson

PERIPH_DIR             := ${HARDWARE_DIR}/cachepool_peripheral
PERIPH_HJSON_TEMPLATE  := $(PERIPH_DIR)/cachepool_peripheral_reg.hjson.tmpl
PERIPH_HJSON_OUT       := $(CFG_DIR)/cachepool_peripheral_reg.hjson

include $(config_mk)

.PHONY: gen-spatz-cfg
gen-spatz-cfg: $(config_mk) $(HJSON_TEMPLATE) ${CACHEPOOL_DIR}/util/scripts/gen_spatz_cfg.py
	@mkdir -p $(CFG_DIR)
	@python3 ${CACHEPOOL_DIR}/util/scripts/gen_spatz_cfg.py --template $(HJSON_TEMPLATE) --out $(HJSON_OUT)

.PHONY: gen-peripheral-cfg
gen-peripheral-cfg: $(config_mk) $(PERIPH_HJSON_TEMPLATE) ${CACHEPOOL_DIR}/util/scripts/gen_spatz_cfg.py
	@mkdir -p $(CFG_DIR)
	@python3 ${CACHEPOOL_DIR}/util/scripts/gen_spatz_cfg.py --template $(PERIPH_HJSON_TEMPLATE) --out $(PERIPH_HJSON_OUT)
	$(MAKE) -C $(PERIPH_DIR) all SCHEMA=$(PERIPH_HJSON_OUT)

.PHONY: init
init:
	git submodule update --init --recursive --jobs=8
	${BENDER} checkout

.PHONY: quick-tool
quick-tool:
	ln -sf /home/dishen/cachepool-32b/install $(CACHEPOOL_DIR)/install

.PHONY: generate
generate: gen-spatz-cfg gen-peripheral-cfg update_opcodes update-floonoc
	$(MAKE) -C $(SPZ_CLS_DIR) generate SPATZ_CLUSTER_CFG=${CFG_DIR}/cachepool.hjson PYTHON=${PYTHON}

.PHONY: cache-init
cache-init:
ifneq ($(CACHE_PATH),)
	cd ${CACHE_PATH} && source sourceme.sh
else
	@echo "insitu-cache path unavailable (bender not installed yet?)"
endif

BOOTROM_DIR := $(HARDWARE_DIR)/bootrom
SCRIPTS_DIR := $(CACHEPOOL_DIR)/util/scripts
TPL_DIR     := $(SPATZ_DIR)/hw/system/spatz_cluster/test

.PHONY: bootrom
bootrom: $(BOOTROM_DIR)/bootrom.sv

$(BOOTROM_DIR)/bootdata_bootrom.cc: $(SCRIPTS_DIR)/generate_bootdata.py $(HJSON_OUT)
	${PYTHON} $< -c $(HJSON_OUT) -d $(BOOTROM_DIR) -t bootdata_bootrom.cc.tpl -o $@

$(BOOTROM_DIR)/bootdata.cc: $(SCRIPTS_DIR)/generate_bootdata.py $(HJSON_OUT)
	${PYTHON} $< -c $(HJSON_OUT) -d $(BOOTROM_DIR) -t bootdata.cc.tpl -o $@

SNRT_BOOTINFO_H := $(SOFTWARE_DIR)/snRuntime/include/snrt_bootinfo.h

$(SNRT_BOOTINFO_H): $(SCRIPTS_DIR)/generate_bootdata.py $(HJSON_OUT) $(BOOTROM_DIR)/snrt_bootinfo.h.tpl
	${PYTHON} $< -c $(HJSON_OUT) -d $(BOOTROM_DIR) -t snrt_bootinfo.h.tpl -o $@

# BootROM compiler: the IIS GCC 9.5.0 wrapper when available, otherwise the repo toolchain.
# Override with BOOTROM_GCC_PREFIX=<path>/riscv32-unknown-elf-
BOOTROM_GCC_9_5 := riscv -riscv64-gcc-9.5.0 riscv64-unknown-elf-
ifeq ($(shell $(BOOTROM_GCC_9_5)gcc --version >/dev/null 2>&1 && echo ok),ok)
  BOOTROM_GCC_PREFIX ?= $(BOOTROM_GCC_9_5)
else
  BOOTROM_GCC_PREFIX ?= $(GCC_INSTALL_DIR)/bin/riscv32-unknown-elf-
endif

$(BOOTROM_DIR)/bootrom.elf $(BOOTROM_DIR)/bootrom.dump $(BOOTROM_DIR)/bootrom.bin: \
  $(BOOTROM_DIR)/bootrom.S $(BOOTROM_DIR)/bootdata_bootrom.cc $(BOOTROM_DIR)/bootrom.ld $(SNRT_BOOTINFO_H)
	$(BOOTROM_GCC_PREFIX)gcc \
		-mabi=ilp32 -march=rv32imaf -static -nostartfiles \
		-T$(BOOTROM_DIR)/bootrom.ld \
		$(BOOTROM_DIR)/bootrom.S \
		$(BOOTROM_DIR)/bootdata_bootrom.cc \
		-I$(SPATZ_DIR)/hw/ip/snitch_test/src \
		-I$(SOFTWARE_DIR)/snRuntime/include \
		-o $(BOOTROM_DIR)/bootrom.elf
	$(BOOTROM_GCC_PREFIX)objdump -D $(BOOTROM_DIR)/bootrom.elf > $(BOOTROM_DIR)/bootrom.dump
	$(BOOTROM_GCC_PREFIX)objcopy -O binary $(BOOTROM_DIR)/bootrom.elf $(BOOTROM_DIR)/bootrom.bin

$(BOOTROM_DIR)/bootrom.sv: $(BOOTROM_DIR)/bootrom.bin $(BOOTROM_DIR)/bootdata.cc
	${PYTHON} $(SCRIPTS_DIR)/generate_bootrom.py \
		$< -c $(HJSON_OUT) --output $@

###########
# FlooNoC #
###########
FLOO_DIR      ?= $(shell $(BENDER_INSTALL_DIR)/bender path floo_noc)
FLOO_GEN_OUTDIR ?= $(ROOT_DIR)/hardware/generated

# Auto-select FlooNoC YAML based on config name
ifneq ($(filter %_16g_tiny,$(config)),)
  # Same rule as the full 16g config below, with tiny AXI ID/user widths.
  ifeq ($(l2_channel),$(num_groups))
    FLOO_CFG ?= $(ROOT_DIR)/config/floonoc/floonoc_cachepool_16g_16ch_tiny.yml
  else
    FLOO_CFG ?= $(ROOT_DIR)/config/floonoc/floonoc_cachepool_16g_8ch_tiny.yml
  endif
else ifneq ($(filter %_16g,$(config)),)
  # One channel per group (16ch/16g) -> chimneys on all four mesh sides, one
  # aligned block of four channels per side. Anything else (e.g. 8ch/16g)
  # keeps the West/East-only linear layout. The 4g config also has
  # l2_channel == num_groups and is same-ID, but on West/East only -- it has a
  # single YAML, selected by the else branch below.
  ifeq ($(l2_channel),$(num_groups))
    FLOO_CFG ?= $(ROOT_DIR)/config/floonoc/floonoc_cachepool_16g_16ch.yml
  else
    FLOO_CFG ?= $(ROOT_DIR)/config/floonoc/floonoc_cachepool_16g_8ch.yml
  endif
else
  FLOO_CFG ?= $(ROOT_DIR)/config/floonoc/floonoc_cachepool_4g_4ch.yml
endif
FLOO_NAME     = cachepool
FLOO_NOC      ?= $(FLOO_GEN_OUTDIR)/floo_$(FLOO_NAME)_noc_pkg.sv

$(info FLOO_DIR: $(FLOO_DIR))

# Generates the sources for FlooNoC
.PHONY: update-floonoc install-floogen clean-floonoc
install-floogen:
	$(PYTHON) -m pip install -e $(FLOO_DIR) --quiet

update-floonoc: $(FLOO_NOC)
$(FLOO_NOC): $(FLOO_CFG)
	mkdir -p $(FLOO_GEN_OUTDIR)
	floogen pkg -c $(FLOO_CFG) -o $(FLOO_GEN_OUTDIR) --no-format

clean-floonoc:
	rm -f $(FLOO_NOC)

###########
# DramSys #
###########
USE_DRAMSYS ?= 1
VSIM_FLAGS :=
VSIM_BENDER =

.PHONY: dram-build
dram-build: $(DRAMSYS_PATH)/README.md dram-config
	cd $(DRAMSYS_PATH) && \
	if [ ! -d "build" ]; then \
		mkdir build && cd build; \
		$(CMAKE) -DCMAKE_CXX_FLAGS=-fPIC -DCMAKE_C_FLAGS=-fPIC -D DRAMSYS_WITH_DRAMPOWER=ON .. ; \
		make -j4; \
	fi

$(DRAMSYS_PATH)/README.md: dram-init

dram-config:
	cp $(DRAM_CFG_PATH)/am_hbm2e_16Gb_pc_brc.json $(DRAMSYS_PATH)/configs/addressmapping/.
	cp $(DRAM_CFG_PATH)/mc_hbm2e_fr_fcfs_grp.json $(DRAMSYS_PATH)/configs/mcconfig/.
	cp $(DRAM_CFG_PATH)/ms_hbm2e_16Gb_3600.json $(DRAMSYS_PATH)/configs/memspec/.
	cp $(DRAM_CFG_PATH)/simconfig_hbm2e.json $(DRAMSYS_PATH)/configs/simconfig/.
	@if [ -f $(DRAMSYS_PATH)/configs/hbm2-example.json ]; then \
		mv $(DRAMSYS_PATH)/configs/hbm2-example.json \
		   $(DRAMSYS_PATH)/configs/hbm2-example.json.ori; \
	fi
	cp $(DRAM_CFG_PATH)/HBM2E-3600.json $(DRAMSYS_PATH)/configs/hbm2-example.json
	cp $(DRAM_CFG_PATH)/am_ddr4.json $(DRAMSYS_PATH)/configs/addressmapping/.
	cp $(DRAM_CFG_PATH)/simconfig_ddr4.json $(DRAMSYS_PATH)/configs/simconfig/.
	@if [ -f $(DRAMSYS_PATH)/configs/ddr4-example.json ]; then \
		mv $(DRAMSYS_PATH)/configs/ddr4-example.json \
		   $(DRAMSYS_PATH)/configs/ddr4-example.json.ori; \
	fi
	cp $(DRAM_CFG_PATH)/DDR4-1866.json $(DRAMSYS_PATH)/configs/ddr4-example.json

dram-clean:
	if [ -d "$(DRAMSYS_PATH)/build" ]; then \
		rm -rf $(DRAMSYS_PATH)/build; \
	fi

dram-init:
	make -C ${DRAMSYS_DIR} -j4 dramsys CXX=$(CXX) CC=$(CC)

############
# Modelsim #
############

QUESTA_VER ?= questa-2023.4-zr
VSIM        = ${QUESTA_VER} vsim
VLOG        = ${QUESTA_VER} vlog
VSIM_HOME   = /usr/pack/${QUESTA_VER}/questasim

FESVR         ?= ${SIM_DIR}/work
FESVR_VERSION ?= c663ea20a53f4316db8cb4d591b1c8e437f4a0c4

VLOG_FLAGS += -svinputport=compat
VLOG_FLAGS += -override_timescale 1ns/1ps
VLOG_FLAGS += -suppress 2583
VLOG_FLAGS += -suppress 13314
VLOG_FLAGS += -64

# ------------------------
# Compile-time definitions
# ------------------------

CACHEPOOL_DEFS  = -DCACHEPOOL

# Cluster configuration
CACHEPOOL_DEFS += -DNUM_GROUPS=$(num_groups)
CACHEPOOL_DEFS += -DNUM_GROUPS_X=$(num_groups_x)
CACHEPOOL_DEFS += -DNUM_TILES=$(num_tiles)
CACHEPOOL_DEFS += -DNUM_CORES=$(num_cores)
CACHEPOOL_DEFS += -DDATA_WIDTH=$(data_width)
CACHEPOOL_DEFS += -DADDR_WIDTH=$(addr_width)
CACHEPOOL_DEFS += -DNUM_BARRIER_SLOTS=$(num_barrier_slots)

# Group-level configuration registers and the reset values shared with the cluster peripheral
CACHEPOOL_DEFS += -DGROUP_CFG_BASE=$(group_cfg_base)
CACHEPOOL_DEFS += -DGROUP_CFG_STRIDE=$(group_cfg_stride)
CACHEPOOL_DEFS += -DL1D_XBAR_OFFSET_RST=$(l1d_xbar_offset_rst)
CACHEPOOL_DEFS += -DL1D_PRIVATE_RST=$(l1d_private_rst)
CACHEPOOL_DEFS += -DL1D_PRIVATE_ADDR_RST=$(l1d_private_addr_rst)
CACHEPOOL_DEFS += -DICACHE_PREFETCH_RST=$(icache_prefetch_rst)
CACHEPOOL_DEFS += -DBOOTROM_DATA_WIDTH=$(bootrom_data_width)

# Tile configuration
CACHEPOOL_DEFS += -DREFILL_DATA_WIDTH=$(refill_data_width)

# L1 Data Cache
CACHEPOOL_DEFS += -DL1D_CACHELINE_WIDTH=$(l1d_cacheline_width)
CACHEPOOL_DEFS += -DL1D_COAL_WINDOW=$(l1d_coal_window)
CACHEPOOL_DEFS += -DL1D_NUM_WAY=$(l1d_num_way)
CACHEPOOL_DEFS += -DL1D_TAG_DATA_WIDTH=$(l1d_tag_data_width)
CACHEPOOL_DEFS += -DL1D_NUM_BANKS=$(l1d_num_banks)
CACHEPOOL_DEFS += -DL1D_DEPTH=$(l1d_depth)
# L1 data-bank micro-architecture knobs (1=on/0=off). Production = folded(1) +
# hash-way(1) + fwd-buffer(1). Unfolded conventional = folded(0)+hash(0)+fwd(0).
CACHEPOOL_DEFS += -DL1D_USE_FOLDED=$(l1d_use_folded)
CACHEPOOL_DEFS += -DL1D_FOLD_WAY_GROUP=$(l1d_fold_way_group)
CACHEPOOL_DEFS += -DL1D_USE_HASH_WAY=$(l1d_use_hash_way)
CACHEPOOL_DEFS += -DL1D_USE_FWD_BUF=$(l1d_use_fwd_buf)

# CachePool CC / core cluster
CACHEPOOL_DEFS += -DSPATZ_NUM_FPU=$(spatz_num_fpu)
CACHEPOOL_DEFS += -DSPATZ_NUM_IPU=$(spatz_num_ipu)
CACHEPOOL_DEFS += -DSPATZ_MAX_TRANS=$(spatz_max_trans)
CACHEPOOL_DEFS += -DSNITCH_MAX_TRANS=$(snitch_max_trans)
CACHEPOOL_DEFS += -DNUM_SCALAR_PER_CC=$(num_scalar_per_core)
CACHEPOOL_DEFS += -DSPATZ_DUAL_THREAD=$(spatz_dual_thread)
CACHEPOOL_DEFS += -DSPATZ_OFFLOAD_DEPTH=$(spatz_offload_depth)
SPATZ_PICKER_ID := $(if $(filter round-robin,$(spatz_picker)),0,$(if $(filter weighted,$(spatz_picker)),1,$(if $(filter unit-aware,$(spatz_picker)),2,$(error spatz_picker must be round-robin, weighted or unit-aware, got '$(spatz_picker)'))))
CACHEPOOL_DEFS += -DSPATZ_PICKER=$(SPATZ_PICKER_ID)
CACHEPOOL_DEFS += -DSPATZ_WRR_WEIGHT0=$(spatz_wrr_weight0)
CACHEPOOL_DEFS += -DSPATZ_WRR_WEIGHT1=$(spatz_wrr_weight1)
ifeq ($(num_scalar_per_core),2)
CACHEPOOL_DEFS += -DCACHEPOOL_DUAL_CC
endif
CACHEPOOL_DEFS += -DLG_PORT_PER_CORE=$(num_lg_ports_per_core)
CACHEPOOL_DEFS += -DRG_PORT_PER_CORE=$(num_rg_ports_per_core)
CACHEPOOL_DEFS += -DNOC_PORT_PER_TILE=$(num_noc_ports_per_tile)

# AXI configuration
CACHEPOOL_DEFS += -DAXI_USER_WIDTH=$(axi_user_width)

# L2 / main memory
CACHEPOOL_DEFS += -DL2_CHANNEL=$(l2_channel)
CACHEPOOL_DEFS += -DL2_BANK_WIDTH=$(l2_bank_width)
CACHEPOOL_DEFS += -DL2_INTERLEAVE=$(l2_interleave)

# Stack / SPM (boot_addr, stack_addr, periph_start_addr, uart_addr used by hjson
# generator via environment; not consumed as SV defines)
CACHEPOOL_DEFS += -DSTACK_HW_SIZE=$(stack_hw_size)
CACHEPOOL_DEFS += -DSTACK_HW_DEPTH=$(stack_hw_depth)
CACHEPOOL_DEFS += -DSTACK_TOT_SIZE=$(stack_tot_size)
CACHEPOOL_DEFS += -DSTACK_TOT_DEPTH=$(stack_tot_depth)

# Simulation flow: the hardware configuration above plus testbench-only defines.
# CACHEPOOL_DEFS is the single source of truth, also consumed by the PD flow
# (see pd/pd.mk), so new configuration defines only need to be added there.
VLOG_DEFS  = $(CACHEPOOL_DEFS)

# DRAM type string for DRAMSys (passed as a quoted SV string literal)
VLOG_DEFS += -DDRAM_TYPE='"$(dram_type)"'

VLOG_DEFS += -DENABLE_SPATZ_REQ_SCOREBOARD

# Simulation-only debug/profiling toggles (opt-in: add simulation overhead)

# Cycle-accurate per-router/tile/core NoC traffic logs from
# hardware/tb/cachepool_noc_profiling.sv (noc_profiling/*.log), consumed by
# util/scripts/noc_profiling_to_vis4mesh.py (see README's "NoC
# Visualization" section). L1 router/tile logs only produce data with
# num_rg_ports_per_core > 0 (multi-group configs); L2 logs are always
# populated.
noc_profiling ?= 1
ifeq ($(noc_profiling),1)
VLOG_DEFS += -DNOC_PROFILING
endif

ENABLE_CACHEPOOL_TESTS ?= 1

# Build every RLC test (software/rlc); by default only the CI regressions are built
rlc_all ?= 0

# Bender targets
VSIM_BENDER += -t test -t rtl -t simulation -t spatz -t cachepool_test -t cachepool

######
# SW #
######

include sim/sim.mk

#####################
## Data Generation  ##
#####################

TESTS_DIR := $(SOFTWARE_DIR)/tests

# Test-group roots (relative to SOFTWARE_DIR) scanned for data-generated tests.
TEST_ROOTS := cache sync kernels/fp kernels/int rlc control tests

# Auto-discover every test that has a script/gen_data.py.
# Convention: script/data_<params>.json → data/data_<params>.h
# Adding a new test or a new data variant needs no Makefile changes:
#   - new test:    drop gen_data.py + data_<params>.json into its script/ dir
#   - new variant: add data_<params>.json to an existing test's script/ dir
DATA_TESTS := $(patsubst $(SOFTWARE_DIR)/%/script/gen_data.py,%, \
                $(foreach root,$(TEST_ROOTS), \
                  $(wildcard $(SOFTWARE_DIR)/$(root)/*/script/gen_data.py)))

define gen_data_rules
$(1)_DATA    := $$(patsubst $(SOFTWARE_DIR)/$(1)/script/data_%.json, \
                             $(SOFTWARE_DIR)/$(1)/data/data_%.h, \
                             $$(wildcard $(SOFTWARE_DIR)/$(1)/script/data_*.json))
ALL_GEN_DATA += $$($(1)_DATA)

$(SOFTWARE_DIR)/$(1)/data/data_%.h: \
    $(SOFTWARE_DIR)/$(1)/script/data_%.json \
    $(SOFTWARE_DIR)/$(1)/script/gen_data.py
	$$(PYTHON) $(SOFTWARE_DIR)/$(1)/script/gen_data.py -c $$<
endef

$(foreach test,$(DATA_TESTS),$(eval $(call gen_data_rules,$(test))))

# bandwidth: always outputs data/data.h (fixed name); handled separately.
BANDWIDTH_DATA := $(TESTS_DIR)/bandwidth/data/data.h
ALL_GEN_DATA   += $(BANDWIDTH_DATA)

$(BANDWIDTH_DATA): $(TESTS_DIR)/bandwidth/script/data.json \
                   $(TESTS_DIR)/bandwidth/script/gen_data.py
	$(PYTHON) $(TESTS_DIR)/bandwidth/script/gen_data.py -c $<

# Without rlc_all=1, only the RLC headers listed in software/rlc/ci-data.txt are generated
RLC_CI_DATA := $(addprefix $(SOFTWARE_DIR)/rlc/, \
                 $(shell grep -v -e '^[[:space:]]*\#' $(SOFTWARE_DIR)/rlc/ci-data.txt))
ifeq ($(rlc_all),1)
GEN_DATA := $(ALL_GEN_DATA)
else
GEN_DATA := $(filter-out $(SOFTWARE_DIR)/rlc/%,$(ALL_GEN_DATA)) $(RLC_CI_DATA)
endif

.PHONY: gen-data
gen-data: $(GEN_DATA)

# Clean targets, used to delete generated files
.PHONY: clean.data
clean.data:
	rm -f $(ALL_GEN_DATA)

.PHONY: clean.sw
clean.sw: clean.data
	rm -rf ${SOFTWARE_DIR}/build

.PHONY: clean.generate
clean.generate:
	rm -rf $(HJSON_OUT) $(PERIPH_HJSON_OUT) $(LRU_MK) $(BOOTROM_DIR)/bootdata.cc \
	                    $(BOOTROM_DIR)/bootdata_bootrom.cc \
	                    $(BOOTROM_DIR)/bootrom.sv \
	                    $(BOOTROM_DIR)/bootrom.dump \
	                    $(BOOTROM_DIR)/bootrom.elf \
	                    $(CACHEPOOL_DIR)/wlf* \
	                    $(CACHEPOOL_DIR)/noc_profiling/* \
	                    $(SNRT_BOOTINFO_H)

.PHONY: clean.hw
clean.hw: clean.vsim clean.generate clean-floonoc

.PHONY: clean
clean: clean.hw clean.sw

# Common CMake flags shared by sw and vsim targets.
# vsim appends -DSNITCH_SIMULATOR to point tests at the compiled binary.
SW_CMAKE_FLAGS = \
  -DENABLE_CACHEPOOL_TESTS=${ENABLE_CACHEPOOL_TESTS} \
  -DCACHEPOOL_DIR=$(CACHEPOOL_DIR) \
  -DRUNTIME_DIR=${SOFTWARE_DIR} \
  -DSPATZ_SW_DIR=$(SPATZ_SW_DIR) \
  -DLLVM_PATH=${LLVM_INSTALL_DIR} \
  -DGCC_PATH=${GCC_INSTALL_DIR} \
  -DPYTHON=${PYTHON} \
  -DBUILD_TESTS=ON \
  -DNUM_SCALAR_PER_CORE=$(num_scalar_per_core) \
  -DSPATZ_DUAL_THREAD=$(spatz_dual_thread) \
  -DRLC_ALL=$(rlc_all) \
  -DL2_CHANNEL=$(l2_channel) \
  -DL2_INTERLEAVE=$(l2_interleave) \
  -DL2_BANK_WIDTH=$(l2_bank_width) \
  -DL1D_CACHELINE_WIDTH=$(l1d_cacheline_width)

.PHONY: sw
sw: generate bootrom gen-data
	mkdir -p ${SOFTWARE_DIR}/build
	cd ${SOFTWARE_DIR}/build && ${CMAKE} ${SW_CMAKE_FLAGS} \
	  $(if $(wildcard ${SIMBIN_DIR}/cachepool_cluster.vsim),-DSNITCH_SIMULATOR=${SIMBIN_DIR}/cachepool_cluster.vsim) \
	  .. && $(MAKE)

.PHONY: vsim
vsim: generate bootrom dpi ${SIMBIN_DIR}/cachepool_cluster.vsim

############
# ShortCut #
############

# Just a shortcut to build everything
.PHONY: hw
hw: generate bootrom vsim

.PHONY: all
all: hw sw

########
# Lint #
########

LINT_PATH   ?= ${CACHEPOOL_DIR}/util/lint
SNPS_SG     ?= spyglass-2024.09
STYLE_CHECK ?= ${LINT_PATH}/script/rtl_style_check.py
STYLE_PATHS ?= hardware
STYLE_ARGS  ?=
FILES_CHECK ?= ${LINT_PATH}/script/check_repo_files.py
FILES_BASE  ?= origin/main

.PHONY: spyglass
spyglass: ${LINT_PATH}/tmp/files ${LINT_PATH}/sdc/func.sdc ${LINT_PATH}/script/spyglass.tcl
	cd ${LINT_PATH} && $(SNPS_SG) sg_shell -tcl ${LINT_PATH}/script/spyglass.tcl

.PHONY: style-check
style-check:
	${PYTHON} ${STYLE_CHECK} scan ${STYLE_ARGS} ${STYLE_PATHS}

.PHONY: style-hook
style-hook:
	${PYTHON} ${STYLE_CHECK} install-hook

.PHONY: files-check
files-check:
	${PYTHON} ${FILES_CHECK} scan --changed-since ${FILES_BASE}

${LINT_PATH}/tmp/files:
	mkdir -p ${LINT_PATH}/tmp
	@if [ ! -x "$(BENDER)" ]; then echo "bender not installed; run 'make bender'"; exit 1; fi
	${BENDER} script verilator $(VLOG_DEFS) -t rtl -t spatz -t cachepool -t dramsys --define COMMON_CELLS_ASSERTS_OFF > ${LINT_PATH}/tmp/files

########
# Logs #
########
LOGS_DIR         ?= ${SIMBIN_DIR}/logs

.PHONY: avg-log
avg-log:
	rm -rf $(LOGS_DIR)/average
	$(PYTHON) $(CACHEPOOL_DIR)/util/scripts/generate_average_log.py --logs-dir $(LOGS_DIR)

#############
# Vis4Mesh  #
#############
# NoC traffic visualization frontend (fork of https://github.com/ueqri/vis4mesh
# with CachePool-specific fixes/features). Consumes the Vis4Mesh dataset
# directories produced by util/scripts/noc_profiling_to_vis4mesh.py from
# hardware/tb/cachepool_noc_profiling.sv's per-cycle NoC logs.
NPM             ?= npm
VIS4MESH_DIR    ?= ${CACHEPOOL_DIR}/util/vis4mesh
VIS4MESH_REPO   ?= https://github.com/DiyouS/vis4mesh.git
VIS4MESH_VERSION := $(shell cat ${CACHEPOOL_DIR}/util/vis4mesh.version)

.PHONY: vis4mesh vis4mesh-serve
vis4mesh: ${VIS4MESH_DIR}/dist/index.bundle.js

${VIS4MESH_DIR}/.git:
	git clone ${VIS4MESH_REPO} ${VIS4MESH_DIR}
	cd ${VIS4MESH_DIR} && git checkout ${VIS4MESH_VERSION}

${VIS4MESH_DIR}/dist/index.bundle.js: ${VIS4MESH_DIR}/.git
	cd ${VIS4MESH_DIR} && ${NPM} install && ${NPM} run build

vis4mesh-serve: vis4mesh
	cd ${VIS4MESH_DIR}/dist && ${PYTHON} -m http.server

NOC_VIS_INPUT_DIR      ?= noc_profiling
NOC_VIS_OUTPUT_PREFIX  ?= ${VIS4MESH_DIR}/visdata/$(config)
NOC_VIS_SLICE_CYCLES   ?= 500
NOC_VIS_CLK_FREQ       ?= 1000

.PHONY: vis4mesh-data
vis4mesh-data:
	@for level in l1 l2; do \
	  $(PYTHON) $(CACHEPOOL_DIR)/util/scripts/noc_profiling_to_vis4mesh.py --level $$level \
	    --input-dir $(NOC_VIS_INPUT_DIR) --output-dir $(NOC_VIS_OUTPUT_PREFIX)-$$level \
	    --num-groups-x $(num_groups_x) --num-groups-y $$(( $(num_groups) / $(num_groups_x) )) \
	    --num-tiles-per-group $(num_tiles_per_group) --num-noc-ports-per-tile $(num_noc_ports_per_tile) \
	    $$( [ $$level = l2 ] && echo --num-l2-channels $(l2_channel) ) \
	    --slice-cycles $(NOC_VIS_SLICE_CYCLES) --clk-freq $(NOC_VIS_CLK_FREQ); \
	done

###################
# Physical Design #
###################

# The PD flow lives in a separate (internal) repository, cloned into PD_DIR.
# Its pd.mk is included here so the PD flow sees the full RTL configuration.
PD_DIR    ?= $(CACHEPOOL_DIR)/pd
PD_REPO   ?= git@iis-git.ee.ethz.ch:cachepool/cachepool-be/cachepool-tsmc7.git
PD_COMMIT ?= 46a4f87426644296641beffa22cd6590709e9c80

.PHONY: pd-init
pd-init:
	@if [ ! -d $(PD_DIR)/.git ]; then \
	  git clone --no-checkout $(PD_REPO) $(PD_DIR); \
	elif ! git -C $(PD_DIR) cat-file -e $(PD_COMMIT)^{commit} 2>/dev/null; then \
	  git -C $(PD_DIR) fetch origin; \
	fi
	git -C $(PD_DIR) checkout $(PD_COMMIT)
	$(MAKE) pd-cockpit

-include $(PD_DIR)/pd.mk

########
# Help #
########
.PHONY: help
help:
	@echo ""
	@echo "--------------------------------------------------------------------------------------------------------"
	@echo "CachePool Main Makefile"
	@echo "--------------------------------------------------------------------------------------------------------"
	@echo "Initialization:"
	@echo ""
	@echo "*init*:           clone git submodules and run bender checkout"
	@echo "*bender*:         install the bender dependency manager"
	@echo "*check-bender*:   verify bender version (>= $(BENDER_VERSION)), reinstall if outdated"
	@echo "*checkout*:       run bender checkout to fetch hardware dependencies"
	@echo "*toolchain*:      build the necessary toolchains (LLVM/GCC/Spike) [from toolchain.mk]"
	@echo "*quick-tool*:     *ETH Member Only* soft link to prebuilt toolchains"
	@echo "*generate*:       generate the Spatz package and opcodes, and the cluster config HJSON"
	@echo "*cache-init*:     source the insitu-cache environment (requires bender checkout)"
	@echo "*bootrom*:        compile and generate the bootrom SystemVerilog module"
	@echo "*update-floonoc*: regenerate FlooNoC package from FLOO_CFG (run after changing group count)"
	@echo "*install-floogen*: install the floogen Python tool (required by update-floonoc)"
	@echo "*clean-floonoc*:  remove the generated FlooNoC package"
	@echo ""
	@echo "DRAMSys:"
	@echo ""
	@echo "*dram-build*:     build the DRAMSys simulation library"
	@echo "*dram-clean*:     remove the DRAMSys build directory"
	@echo ""
	@echo "SW Build:"
	@echo ""
	@echo "*sw*:             build software (generate + bootrom + cmake); overwrites previous build"
	@echo "*clean.sw*:       remove the software build directory (also runs clean.data)"
	@echo ""
	@echo "Simulation:"
	@echo ""
	@echo "*vsim*:           build hardware for QuestaSim simulation (use 'sw' to build software separately)"
	@echo "*hw*:             shortcut for generate + bootrom + vsim"
	@echo "*all*:            shortcut for hw + sw"
	@echo "*clean.vsim*:     remove the hardware simulation build [from sim/sim.mk]"
	@echo "*clean.data*:     remove generated data files (gen-data outputs)"
	@echo "*clean.generate*: remove generated HJSON/LRU.mk/bootrom/wlf/noc_profiling files [from 'generate'/'bootrom']"
	@echo "*clean.hw*:       clean.vsim + clean.generate"
	@echo "*clean*:          clean.hw + clean.sw (remove SW build, vsim build, and all generated HW files)"
	@echo ""
	@echo "Lint:"
	@echo ""
	@echo "*spyglass*:       run SpyGlass lint (requires bender + SpyGlass in PATH)"
	@echo "*style-check*:    check RTL coding style on STYLE_PATHS (default: hardware); STYLE_ARGS='--changed-since origin/main' limits it to changed lines"
	@echo "*style-hook*:     install a git pre-commit hook running style-check and files-check on staged changes"
	@echo "*files-check*:    reject new notes/worklogs changes since FILES_BASE (default: origin/main)"
	@echo ""
	@echo "Physical design:"
	@echo ""
	@echo "*pd-init*:        *ETH Member Only* clone the PD repository into PD_DIR at PD_COMMIT and run its cockpit setup"
	@echo "*pd-help*:        list the PD targets (available once PD_DIR is populated)"
	@echo ""
	@echo "Logs:"
	@echo ""
	@echo "*avg-log*:        average the per-core/per-tile/per-group monitor_*.txt logs under LOGS_DIR"
	@echo ""
	@echo "--------------------------------------------------------------------------------------------------------"
	@echo "Vis4Mesh (NoC visualization):"
	@echo ""
	@echo "*vis4mesh*:       clone/build the Vis4Mesh frontend into util/vis4mesh (pinned, see util/vis4mesh.version)"
	@echo "*vis4mesh-serve*: build (if needed) and serve Vis4Mesh at http://localhost:8000"
	@echo "                  upload a directory from util/scripts/noc_profiling_to_vis4mesh.py's --output-dir"
	@echo "*vis4mesh-data*:  convert noc_profiling/*.log (see 'noc_profiling' above) into Vis4Mesh datasets"
	@echo "                  (l1/l2) under NOC_VIS_OUTPUT_PREFIX-<level>, using the current config's"
	@echo "                  group/tile/port counts; one dataset per session_<N>/ kernel session if present"
	@echo ""
	@echo "--------------------------------------------------------------------------------------------------------"
	@echo "Settings:"
	@echo "*config*:         cluster configuration name (default: last used one in config/LRU.mk, else $(config_default))"
	@echo "*CMAKE*:          CMake binary (default: $(CMAKE)); must be >= 3.28 for DRAMSys"
	@echo "*DEBUG*:          enable +acc for waveform visibility in vsim (default: $(DEBUG))"
	@echo "*LOGS_DIR*:       logs directory used by avg-log (default: $(LOGS_DIR))"
	@echo "*VIS4MESH_DIR*:   Vis4Mesh checkout directory (default: $(VIS4MESH_DIR))"
	@echo "*VIS4MESH_REPO*:  Vis4Mesh git remote (default: $(VIS4MESH_REPO))"
	@echo "*NOC_VIS_INPUT_DIR*:     vis4mesh-data --input-dir (default: $(NOC_VIS_INPUT_DIR))"
	@echo "*NOC_VIS_OUTPUT_PREFIX*: vis4mesh-data output dir prefix, -<level> appended (default: $(NOC_VIS_OUTPUT_PREFIX))"
	@echo "*NOC_VIS_SLICE_CYCLES*:  vis4mesh-data --slice-cycles (default: $(NOC_VIS_SLICE_CYCLES))"
	@echo "*NOC_VIS_CLK_FREQ*:      vis4mesh-data --clk-freq in MHz (default: $(NOC_VIS_CLK_FREQ))"
	@echo ""
