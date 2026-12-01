// Copyright 2025 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51

// Author: Diyou Shen <dishen@iis.ee.ethz.ch>

`include "axi/typedef.svh"
`include "common_cells/assertions.svh"
`include "common_cells/registers.svh"
`include "reqrsp_interface/typedef.svh"
`include "snitch_vm/typedef.svh"

/// Tile implementation for CachePool
module cachepool_tile
  import cachepool_pkg::*;
  import spatz_pkg::*;
  import fpnew_pkg::fpu_implementation_t;
  import snitch_pma_pkg::snitch_pma_t;
  import snitch_icache_pkg::icache_l1_events_t;
  #(
    /// Width of physical address.
    parameter int                     unsigned               AxiAddrWidth                       = 48,
    /// Width of AXI port.
    parameter int                     unsigned               AxiDataWidth                       = 512,
    /// AXI: id width in.
    parameter int                     unsigned               AxiIdWidthIn                       = 2,
    /// AXI: id width out.
    parameter int                     unsigned               AxiIdWidthOut                      = 2,
    /// AXI: user width.
    parameter int                     unsigned               AxiUserWidth                       = 1,
    /// Address from which to fetch the first instructions.
    parameter logic                            [31:0]        BootAddr                           = 32'h0,
    /// Address to indicate start of UART
    parameter logic                            [31:0]        UartAddr                           = 32'h0,
    /// Number of Core Complex (CC) slots in this tile.
    parameter int                     unsigned               NumCC                              = 8,
    /// Number of Snitch scalar cores sharing one Spatz per CC (1 = today's
    /// cachepool_cc, 2 = cachepool_cc_dual). Whole-build choice; defaults to
    /// the package-level constant (single source of truth), not per-tile.
    parameter int                     unsigned               NumScalarPerCC                     = cachepool_pkg::NumScalarPerCC,
    /// Data/TCDM memory depth per cut (in words).
    parameter int                     unsigned               TCDMDepth                          = 1024,
    /// Cluster peripheral address region size (in kB).
    parameter int                     unsigned               ClusterPeriphSize                  = 64,
    /// Number of TCDM Banks.
    parameter int                     unsigned               NrBanks                            = 2 * NumCC,
    /// Width of a single icache line.
    parameter                         unsigned               ICacheLineWidth                    = 0,
    /// Number of icache lines per set.
    parameter int                     unsigned               ICacheLineCount                    = 0,
    /// Number of icache sets.
    parameter int                     unsigned               ICacheSets                         = 0,
    // PMA Configuration
    parameter snitch_pma_t                                   SnitchPMACfg                       = '{default: 0},
    /// # Core-global parameters
    /// FPU configuration.
    parameter fpu_implementation_t                           FPUImplementation                  = '0,
    /// Spatz FPU/IPU Configuration
    parameter int                     unsigned               NumSpatzFPUs                       = 4,
    parameter int                     unsigned               NumSpatzIPUs                       = 1,
    /// Tile ID Width
    parameter int                     unsigned               TileIDWidth                        = 0,
    /// Number of dedicated inter-group remote ports per xbar plane.
    /// When 0, no inter-group ports are generated (single-group mode).
    parameter int                     unsigned               NumRemoteGroupPortCore             = 0,
    /// Number of tiles within a single group (passed to interco for
    /// group-id extraction from the address).
    parameter int                     unsigned               NumTilesPerGroup                   = 0,
    /// This tile's position within its group (0..NumTilesPerGroup-1), used
    /// by the tile barrier to detect a single-tile-only round.
    parameter int                     unsigned               TileIdxInGroup                     = 0,
    /// # Per-core parameters
    /// Per-core integer outstanding loads
    parameter int                     unsigned               NumIntOutstandingLoads             = '0,
    /// Per-core integer outstanding memory operations (load and stores)
    parameter int                     unsigned               NumIntOutstandingMem               = '0,
    /// Per-core Spatz outstanding loads
    parameter int                     unsigned               NumSpatzOutstandingLoads           = '0,
    /// ## Timing Tuning Parameters
    /// Insert Pipeline registers into off-loading path (response)
    parameter bit                                            RegisterOffloadRsp                 = 1'b0,
    /// Insert a register cut into off-loading path (request)
    parameter bit                                            RegisterOffloadReq                 = 1'b0,
    /// Insert Pipeline registers into data memory path (request)
    parameter bit                                            RegisterCoreReq                    = 1'b0,
    /// Insert Pipeline registers into data memory path (response)
    parameter bit                                            RegisterCoreRsp                    = 1'b0,
    /// Insert Pipeline registers after each memory cut
    parameter bit                                            RegisterTCDMCuts                   = 1'b0,
    /// Decouple external AXI plug
    parameter bit                                            RegisterExt                        = 1'b0,
    parameter axi_pkg::xbar_latency_e                        XbarLatency                        = axi_pkg::CUT_ALL_PORTS,
    /// Outstanding transactions on the AXI network
    parameter int                     unsigned               MaxMstTrans                        = 4,
    parameter int                     unsigned               MaxSlvTrans                        = 4,
    /// # Interface
    /// AXI Ports
    parameter type                                           axi_in_req_t                       = logic,
    parameter type                                           axi_in_resp_t                      = logic,
    parameter type                                           axi_narrow_req_t                   = logic,
    parameter type                                           axi_narrow_resp_t                  = logic,
    parameter type                                           axi_out_req_t                      = logic,
    parameter type                                           axi_out_resp_t                     = logic,
    /// SRAM configuration
    parameter type                                           impl_in_t                          = logic,
    // TCDM read latency: 1 for most macros, adjust for pipelined macros (breaks the
    // instruction cache macros). `RegisterTCDMCuts` adds one cycle, accounted for here.
    parameter int                     unsigned               MemoryMacroLatency                 = 1 + RegisterTCDMCuts,
    /// # SRAM Configuration rules needed: L1D Tag + L1D Data + L1D FIFO + L1I Tag + L1I Data
    /*** ATTENTION: `NrSramCfg` should be changed if `L1NumDataBank` and `L1NumTagBank` is changed ***/
    parameter int                     unsigned               NrSramCfg                          = 1,
    /// Folded data bank configuration (0 = auto: min(4, L1AssoPerCtrl)).
    parameter bit                                            UseFoldedDataBanks               = 1'b1,
    parameter int                     unsigned               FoldWayGroup                     = 0,
    /// Use hash-based way selection (1 way per lookup, no LRU).
    parameter bit                                            UseHashWaySelect                 = 1'b0,
    /// Enable the SRAM forwarding buffer (default on; requires UseHashWaySelect).
    parameter bit                                            UseForwardingBuffer              = 1'b1,
    localparam int                    unsigned               TotRGPorts                         = (NumRemoteGroupPortCore == 0) ? 0 : NumRemoteGroupPortCore*NrTCDMPortsPerCore-1,
    /// Derived parameter *Do not override*: true hart count (NumCC = CC-slot count).
    localparam int                    unsigned               NrHarts                            = NumCC * NumScalarPerCC
  ) (
    /// System clock.
    input  logic                                          clk_i,
    /// Asynchronous active high reset. This signal is assumed to be _async_.
    input  logic                                          rst_ni,
    /// Per-core debug request signal. Asserting this signals puts the
    /// corresponding core into debug mode. This signal is assumed to be _async_.
    input  logic                                          debug_req_i,
    /// Machine external interrupt pending. Usually those interrupts come from a
    /// platform-level interrupt controller. This signal is assumed to be _async_.
    input  logic                                          meip_i,
    /// Machine timer interrupt pending. Usually those interrupts come from a
    /// core-local interrupt controller such as a timer/RTC. This signal is
    /// assumed to be _async_.
    input  logic                                          mtip_i,
    /// Core software interrupt pending. Usually those interrupts come from
    /// another core to facilitate inter-processor-interrupts. This signal is
    /// assumed to be _async_.
    input  logic                                          msip_i,
    /// First hartid of the cluster. Cores of a cluster are monotonically
    /// increasing without a gap, i.e., a cluster with 8 cores and a
    /// `hart_base_id_i` of 5 get the hartids 5 - 12.
    input  logic              [9:0]                       hart_base_id_i,
    /// Base address of cluster. TCDM and cluster peripheral location are derived from
    /// it. This signal is pseudo-static.
    input  axi_addr_t                                     cluster_base_addr_i,
    /// Tile ID, internal ID, the base is always 0, in theory should not change during use
    input  remote_tile_sel_t                              tile_id_i,
    /// Partitioning address
    input  axi_addr_t                                     private_start_addr_i,
    /// L1 bypass enable: the private range skips the L1 data cache
    input  logic                                          l1d_bypass_i,
    /// Cache Refill ports
    output cache_trans_req_t  [NumL1CtrlTile-1:0]         cache_refill_req_o,
    input  cache_trans_rsp_t  [NumL1CtrlTile-1:0]         cache_refill_rsp_i,
    /// Peripheral REQRSP port (narrow, 32b, to the narrow L2 mesh)
    output peri_narrow_req_t                               periph_req_o,
    input  peri_narrow_rsp_t                               periph_rsp_i,
    /// Wide AXI port: iCache L2 refill only (BootROM at cluster level)
    output axi_out_req_t      [TileWideAxiPorts-1:0]      axi_wide_req_o,
    input  axi_out_resp_t     [TileWideAxiPorts-1:0]      axi_wide_rsp_i,
    /// Remote Tile access ports (to remote tiles)
    output tcdm_req_t         [NumLGPortTile-1:0]     remote_req_o,
    output remote_tile_sel_t  [NumLGPortTile-1:0]     remote_req_dst_o,
    input  tcdm_rsp_t         [NumLGPortTile-1:0]     remote_rsp_i,
    input  logic              [NumLGPortTile-1:0]     remote_rsp_ready_i,
    /// Remote Tile access ports (from remote tiles)
    input  tcdm_req_t         [NumLGPortTile-1:0]     remote_req_i,
    output tcdm_rsp_t         [NumLGPortTile-1:0]     remote_rsp_o,
    output logic              [NumLGPortTile-1:0]     remote_rsp_ready_o,
    /// Inter-group remote ports (NumRemoteGroupPortCore * NrTCDMPortsPerCore, REQRSP-style),
    /// flat index j + r * NrTCDMPortsPerCore (j = interco instance, r = inter-group slot).
    output remote_group_req_t [TotRGPorts:0]              remote_group_req_o,
    input  remote_group_rsp_t [TotRGPorts:0]              remote_group_rsp_i,
    /// Inter-group remote access ports (from other groups)
    input  remote_group_req_t [TotRGPorts:0]              remote_group_req_i,
    output remote_group_rsp_t [TotRGPorts:0]              remote_group_rsp_o,
    /// Peripheral signals
    output icache_l1_events_t [NrHarts-1:0]               icache_events_o,
    input  logic                                          icache_prefetch_enable_i,
    input  logic              [$clog2(AxiAddrWidth)-1:0]  dynamic_offset_i,
    input  cache_insn_t                                   l1d_insn_i,
    input  logic              [L1PrivWidth-1:0]           l1d_private_i,
    input  logic                                          l1d_insn_valid_i,
    output logic                                          l1d_insn_ready_o,
    input  logic                                          l1d_busy_i,



    // Direct-wire barrier interface to group level (bypasses NoC), one per slot
    output logic          [NumBarrierSlots-1:0] barrier_o,
    output barrier_req_t  [NumBarrierSlots-1:0] barrier_req_o,
    input  barrier_rsp_t  [NumBarrierSlots-1:0] barrier_rsp_i,

    /// SRAM Configuration Ports, usually not used.
    input  impl_in_t          [NrSramCfg-1:0]       impl_i,
    /// Indicate the program execution is error
    output logic                                    error_o
  );
  // ---------
  // Imports
  // ---------
  import snitch_pkg::*;

  // ---------
  // Constants
  // ---------
  // TODO: Should be imported from Memory-mapped Reg
  logic   [$clog2(NumL1CtrlTile):0] num_private_cache;
  assign num_private_cache = l1d_private_i  [$clog2(NumL1CtrlTile):0];
  // The register's GROUP_FOLD bit must sit above the PARTITION field, or the
  // two would overlap. Widen both the hjson field and L1PrivPartWidth together.
`ifndef TARGET_SYNTHESIS
  initial assert (L1PrivFoldBit >= $clog2(NumL1CtrlTile) + 1)
    else $fatal(1, "L1D_PRIVATE: PARTITION field overlaps GROUP_FOLD bit.");
`endif

  // L1D_PRIVATE.GROUP_FOLD: fold the private partition across the
  // group. Only meaningful when every bank is private; ignored otherwise.
  logic                             group_fold;
  assign group_fold        = l1d_private_i[L1PrivFoldBit];

  /// Minimum width to hold the core number.
  // localparam int unsigned CoreIDWidth       = cf_math_pkg::idx_width(NumCC);
  localparam int unsigned TCDMMemAddrWidth  = $clog2(TCDMDepth);

  // Enlarge the address width for Spatz due to cache
  localparam int unsigned TCDMAddrWidth     = 32;
  localparam int unsigned BanksPerSuperBank = AxiDataWidth / DataWidth;
  localparam int unsigned NrSuperBanks      = NrBanks / BanksPerSuperBank;

  // style-waive: AUTOMATIC: port calculation
  function automatic int unsigned get_tcdm_ports(int unsigned core);
    return spatz_pkg::N_FU + NumScalarPerCC;
  endfunction

  // style-waive: AUTOMATIC: port calculation
  function automatic int unsigned get_tcdm_port_offs(int unsigned core_idx);
    // style-waive: AUTOMATIC: index used for calculation
    automatic int n = 0;
    for (int i = 0; i < core_idx; i++) n += get_tcdm_ports(i);
    return n;
  endfunction

  localparam int unsigned NrTCDMPortsCores            = get_tcdm_port_offs(NumCC);
  localparam int unsigned NumTCDMIn                   = NrTCDMPortsCores + 1;
  localparam logic        [AxiAddrWidth-1:0] TCDMMask = ~(TCDMSize-1);

  // Narrow data path parameters (core reqrsp → upsizer)
  localparam int unsigned NarrowIdWidthIn  = AxiIdWidthIn;
  localparam int unsigned NarrowIdWidthOut = NarrowIdWidthIn;
  localparam int unsigned NarrowDataWidth  = ELEN;
  localparam int unsigned NarrowUserWidth  = AxiUserWidth;

  // ICache AXI output: no xbar needed, single master direct to port
  localparam int unsigned WideIdWidthOut = AxiIdWidthOut;
  localparam int unsigned WideIdWidthIn  = AxiIdWidthOut;

  // --------
  // Typedefs
  // --------
  typedef logic [AxiAddrWidth-1:0]      addr_t;
  typedef logic [NarrowDataWidth-1:0]   data_t;
  typedef logic [NarrowDataWidth/8-1:0] strb_t;
  typedef logic [L1TagDataWidth-1:0]    tag_data_t;
  typedef logic [AxiDataWidth-1:0]      data_wide_t;
  typedef logic [AxiDataWidth/8-1:0]    strb_wide_t;
  typedef logic [NarrowIdWidthIn-1:0]   id_mst_t;
  typedef logic [NarrowIdWidthOut-1:0]  id_slv_t;
  typedef logic [WideIdWidthIn-1:0]     id_wide_mst_t;
  typedef logic [WideIdWidthOut-1:0]    id_wide_slv_t;
  typedef logic [NarrowUserWidth-1:0]   user_t;
  typedef logic [AxiUserWidth-1:0]      user_wide_t;

  typedef logic [TCDMMemAddrWidth-1:0]  tcdm_mem_addr_t;
  typedef logic [TCDMAddrWidth-1:0]     tcdm_addr_t;

  typedef logic [$clog2(L1NumSet)-1:0] tcdm_bank_addr_t;

  // The metadata type used to restore the information from req to rsp
  typedef struct packed {
    tcdm_user_t user;
    logic       write;
  } tcdm_meta_t;

  // Regbus peripherals.
  `AXI_TYPEDEF_ALL(axi_mst, addr_t, id_mst_t, data_t, strb_t, user_t)
  `AXI_TYPEDEF_ALL(axi_slv, addr_t, id_slv_t, data_t, strb_t, user_t)
  `AXI_TYPEDEF_ALL(axi_mst_tile_wide, addr_t, id_wide_mst_t, data_wide_t, strb_wide_t, user_wide_t)

  `REQRSP_TYPEDEF_ALL(reqrsp, addr_t, data_t, strb_t, tcdm_user_t)

  typedef struct packed {
    acc_addr_e addr;
    logic [5:0] id;
    logic [31:0] data_op;
    data_t data_arga;
    data_t data_argb;
    addr_t data_argc;
  } acc_issue_req_t;

  // Offload request with the FPU mode Spatz decodes it with, so both pass the offload cut together
  typedef struct packed {
    acc_issue_req_t        req;
    fpnew_pkg::roundmode_e rnd_mode;
    fpnew_pkg::fmt_mode_t  fmt_mode;
  } acc_req_mode_t;

  typedef struct packed {
    logic accept;
    logic writeback;
    logic loadstore;
    logic exception;
    logic isfloat;
  } acc_issue_rsp_t;

  typedef struct packed {
    logic [5:0] id;
    logic error;
    data_t data;
  } acc_rsp_t;

  `SNITCH_VM_TYPEDEF(AxiAddrWidth)

  typedef struct packed {
    // Slow domain.
    logic flush_i_valid;
    addr_t inst_addr;
    logic inst_cacheable;
    logic inst_valid;
    // Fast domain.
    acc_issue_req_t acc_req;
    logic acc_qvalid;
    logic acc_pready;
    // Slow domain.
    logic [1:0] ptw_valid;
    va_t [1:0] ptw_va;
    pa_t [1:0] ptw_ppn;
  } hive_req_t;

  typedef struct packed {
    // Slow domain.
    logic flush_i_ready;
    logic [31:0] inst_data;
    logic inst_ready;
    logic inst_error;
    // Fast domain.
    logic acc_qready;
    acc_rsp_t acc_resp;
    logic acc_pvalid;
    // Slow domain.
    logic [1:0] ptw_ready;
    l0_pte_t [1:0] ptw_pte;
    logic [1:0] ptw_is_4mega;
  } hive_rsp_t;

  // -----------
  // Assignments
  // -----------
  // Calculate start and end address of TCDM based on the `cluster_base_addr_i`.
  addr_t tcdm_start_address, tcdm_end_address;
  assign tcdm_start_address = (cluster_base_addr_i & TCDMMask);
  assign tcdm_end_address   = (tcdm_start_address + TCDMSize) & TCDMMask;

  addr_t cluster_periph_start_address, cluster_periph_end_address;
  assign cluster_periph_start_address = tcdm_end_address;
  assign cluster_periph_end_address   = tcdm_end_address + ClusterPeriphSize * 1024;

  // ----------------
  // Wire Definitions
  // ----------------
  // iCache AXI output (512b, direct to port, no xbar)
  axi_mst_tile_wide_req_t  icache_axi_req;
  axi_mst_tile_wide_resp_t icache_axi_rsp;

  // 3. Memory Subsystem (Interconnect)
  tcdm_req_t [NrTCDMPortsCores-1:0] tcdm_req;
  tcdm_rsp_t [NrTCDMPortsCores-1:0] tcdm_rsp;

  // snitch_icache_pkg::icache_events_t [NumCC-1:0] icache_events;

  // 4. Memory Subsystem (Core side). Per-hart (not per-CC): each hart needs
  // its own Periph/barrier port, one per hart sharing a CC included.
  reqrsp_req_t [NrHarts-1:0] core_req, filtered_core_req;
  reqrsp_rsp_t [NrHarts-1:0] core_rsp, filtered_core_rsp;


  // 8. L1 D$
  tcdm_req_t  [NrTCDMPortsCores-1:0] unmerge_req;
  tcdm_rsp_t  [NrTCDMPortsCores-1:0] unmerge_rsp;

  tcdm_req_t  [NrTCDMPortsPerCore-1:0][NumL1CtrlTile-1:0] cache_req, cache_xbar_req;
  tcdm_rsp_t  [NrTCDMPortsPerCore-1:0][NumL1CtrlTile-1:0] cache_rsp, cache_xbar_rsp;
  // Post-xbar gated copies: cache_ctrl_req has q_valid suppressed during flush; cache_bank_rsp
  // is the raw bank/AMO response, whose q_ready is gated into cache_xbar_rsp.
  tcdm_req_t  [NrTCDMPortsPerCore-1:0][NumL1CtrlTile-1:0] cache_ctrl_req;
  tcdm_rsp_t  [NrTCDMPortsPerCore-1:0][NumL1CtrlTile-1:0] cache_bank_rsp;

  // One AMO-capable path per scalar port sharing this CC (indexed by the
  // same j as cache_ctrl_req/cache_bank_rsp; only the last NumScalarPerCC
  // planes are ever driven, see gen_cache_amo_connect).
  tcdm_req_t  [NrTCDMPortsPerCore-1:0][NumL1CtrlTile-1:0] cache_amo_req;
  tcdm_rsp_t  [NrTCDMPortsPerCore-1:0][NumL1CtrlTile-1:0] cache_amo_rsp;


  logic       [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_req_valid;
  logic       [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_req_ready;
  tcdm_addr_t [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_req_addr;
  tcdm_user_t [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_req_meta;
  logic       [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_req_write;
  data_t      [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_req_data;
  strb_t      [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_req_strb;

  logic       [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_rsp_valid;
  logic       [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_rsp_ready;
  logic       [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_rsp_write;
  data_t      [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_rsp_data;
  tcdm_user_t [NumL1CtrlTile-1:0][NrTCDMPortsPerCore-1:0] cache_rsp_meta;

  logic            [NumL1CtrlTile-1:0][NumTagBankPerCtrl-1:0] l1_tag_bank_req;
  logic            [NumL1CtrlTile-1:0][NumTagBankPerCtrl-1:0] l1_tag_bank_we;
  tcdm_bank_addr_t [NumL1CtrlTile-1:0][NumTagBankPerCtrl-1:0] l1_tag_bank_addr;
  tag_data_t       [NumL1CtrlTile-1:0][NumTagBankPerCtrl-1:0] l1_tag_bank_wdata;
  logic            [NumL1CtrlTile-1:0][NumTagBankPerCtrl-1:0] l1_tag_bank_be;
  tag_data_t       [NumL1CtrlTile-1:0][NumTagBankPerCtrl-1:0] l1_tag_bank_rdata;

  logic            [NumL1CtrlTile-1:0][NumDataBankPerCtrl-1:0] l1_data_bank_req;
  logic            [NumL1CtrlTile-1:0][NumDataBankPerCtrl-1:0] l1_data_bank_we;
  tcdm_bank_addr_t [NumL1CtrlTile-1:0][NumDataBankPerCtrl-1:0] l1_data_bank_addr;
  data_t           [NumL1CtrlTile-1:0][NumDataBankPerCtrl-1:0] l1_data_bank_wdata;
  logic            [NumL1CtrlTile-1:0][NumDataBankPerCtrl-1:0][DataWidth/8-1:0] l1_data_bank_be;
  data_t           [NumL1CtrlTile-1:0][NumDataBankPerCtrl-1:0] l1_data_bank_rdata;
  logic            [NumL1CtrlTile-1:0][NumDataBankPerCtrl-1:0] l1_data_bank_gnt;

  tcdm_bank_addr_t            cfg_spm_size;

  // TODO: Connect to stack overflow error
  assign error_o = 1'b0;


  // -----------------------
  // iCache AXI Direct Wire
  // -----------------------
  // No xbar needed: iCache is the sole wide AXI master, directly wired to output port.
  assign axi_wide_req_o[0] = axi_out_req_t'(icache_axi_req);
  assign icache_axi_rsp     = axi_mst_tile_wide_resp_t'(axi_wide_rsp_i[0]);


  logic  [NrTCDMPortsCores-1:0] unmerge_pready;
  // Per-core response-side readiness, driven by each i_cachepool_cc instance.
  logic  [NrTCDMPortsCores-1:0] tcdm_rsp_ready;
  logic  [NrTCDMPortsPerCore-1:0][NumL1CtrlTile-1:0] cache_pready, cache_xbar_pready;
  logic  [NrTCDMPortsPerCore-1:0][NumL1CtrlTile-1:0] cache_amo_pready;

  always_comb begin : cache_flush_protection
    for (int j = 0; unsigned'(j) < NrTCDMPortsCores; j++) begin
      /***** REQ *****/
      unmerge_req[j].q       = tcdm_req[j].q;
      unmerge_req[j].q_valid = tcdm_req[j].q_valid;
      unmerge_pready[j]      = tcdm_rsp_ready[j];

      /***** RSP *****/
      tcdm_rsp[j].p       = unmerge_rsp[j].p;
      tcdm_rsp[j].p_valid = unmerge_rsp[j].p_valid;
      tcdm_rsp[j].q_ready = unmerge_rsp[j].q_ready;
    end

  end

  for (genvar j = 0; j < NrTCDMPortsPerCore; j++) begin
    for (genvar cb = 0; cb < NumL1CtrlTile; cb++) begin
      always_comb begin
        cache_req   [j][cb] = unmerge_req   [cb*NrTCDMPortsPerCore+j];
        cache_req   [j][cb].q.user.tile_id = tile_id_i;
        cache_pready[j][cb] = unmerge_pready[cb*NrTCDMPortsPerCore+j];
        unmerge_rsp [cb*NrTCDMPortsPerCore+j] = cache_rsp     [j][cb];
      end

    end
  end

  // Used to determine the mapping policy between different cache banks.
  // Set through CSR
  logic [$clog2(TCDMAddrWidth)-1:0] dynamic_offset_d, dynamic_offset_q;
  `FF(dynamic_offset_q, dynamic_offset_d, '0)
  assign dynamic_offset_d = dynamic_offset_i;

  // One entry per flat remote port: flat index = j + r*NrTCDMPortsPerCore
  // where j is the xbar index and r is the remote slot within that xbar.
  logic [NumLGPortTile-1:0] remote_out_pready, remote_in_pready;

  // Intra-group remote port wiring. Incoming q_valid/q_ready pass ungated: cache_xbar_flush_gate
  // protects the banks and back-pressures the sender. remote_in_pready stays gated so in-flight
  // completions are not drained during a flush.

  tcdm_req_t [NumLGPortTile-1:0] remote_req_gated;
  tcdm_rsp_t [NumLGPortTile-1:0] remote_rsp_xbar;

  always_comb begin : remote_flush_protection
    for (int j = 0; j < NrTCDMPortsPerCore; j++) begin
      for (int r = 0; r < NumLGPortCore; r++) begin
        automatic int unsigned flat = j + r * NrTCDMPortsPerCore;

        remote_req_gated[flat].q       = remote_req_i[flat].q;
        remote_req_gated[flat].q_valid = remote_req_i[flat].q_valid;

        remote_rsp_o[flat]         = remote_rsp_xbar[flat];

        // Gate response-ready back to us: prevent draining completions
        // of requests that arrived just before the flush.
        remote_in_pready[flat] = remote_rsp_ready_i[flat] && !l1d_busy_i;
      end
    end
  end

  assign remote_rsp_ready_o = remote_out_pready;

  // -------------------------------------------------------------------------
  // Inter-group remote ports – type conversion and flush protection
  // -------------------------------------------------------------------------
  // Bridges the REQRSP-style external ports to the TCDM-style interco and applies flush
  // gating. Same flat layout as remote ports: flat = j + r * NrTCDMPortsPerCore.

  localparam int unsigned NumRemoteGroupPortTile = NumRemoteGroupPortCore * NrTCDMPortsPerCore;

  // Internal TCDM-style signals going to/from the interco.
  // Incoming: requests into the interco, their responses and response ready
  tcdm_req_t [NumRemoteGroupPortTile-1:0] rg_interco_in_req;
  tcdm_rsp_t [NumRemoteGroupPortTile-1:0] rg_interco_in_rsp;
  logic      [NumRemoteGroupPortTile-1:0] rg_interco_in_pready;

  // Outgoing: requests from the interco, returning responses, response ready and target tile
  tcdm_req_t [NumRemoteGroupPortTile-1:0] rg_interco_out_req;
  tcdm_rsp_t [NumRemoteGroupPortTile-1:0] rg_interco_out_rsp;
  logic      [NumRemoteGroupPortTile-1:0] rg_interco_out_pready;
  remote_tile_sel_t [NumRemoteGroupPortTile-1:0] rg_interco_out_dst;

  if (NumRemoteGroupPortCore > 0) begin : gen_remote_group_ports
    always_comb begin
      for (int j = 0; j < NrTCDMPortsPerCore; j++) begin
        for (int r = 0; r < NumRemoteGroupPortCore; r++) begin
          automatic int unsigned flat = j + r * NrTCDMPortsPerCore;

          // -----------------------------------------------------------
          // Incoming: REQRSP -> TCDM -> interco. q_valid/q_ready pass ungated, the
          // cache_xbar_flush_gate protects the banks.
          // -----------------------------------------------------------
          rg_interco_in_req[flat] = '{
            q: '{
              addr:  remote_group_req_i[flat].q.addr,
              write: remote_group_req_i[flat].q.write,
              data:  remote_group_req_i[flat].q.data,
              strb:  remote_group_req_i[flat].q.strb,
              amo:   remote_group_req_i[flat].q.amo,
              user: '{
                core_id: remote_group_req_i[flat].q.user.core_id,
                tile_id: remote_group_req_i[flat].q.user.tile_id,
                req_id:  remote_group_req_i[flat].q.user.req_id,
                is_fpu:  remote_group_req_i[flat].q.user.is_fpu,
                default: '0
              },
              default: '0
            },
            q_valid: remote_group_req_i[flat].q_valid,
            default: '0
          };

          // Interco response (TCDM) → REQRSP for remote_group_rsp_o.
          remote_group_rsp_o[flat] = '{
            p: '{
              data:  rg_interco_in_rsp[flat].p.data,
              write: rg_interco_in_rsp[flat].p.write,
              user: '{
                core_id: rg_interco_in_rsp[flat].p.user.core_id,
                tile_id: rg_interco_in_rsp[flat].p.user.tile_id,
                req_id:  rg_interco_in_rsp[flat].p.user.req_id,
                is_fpu:  rg_interco_in_rsp[flat].p.user.is_fpu,
                port_id: portid_t'(j),
                default: '0
              },
              default: '0
            },
            p_valid: rg_interco_in_rsp[flat].p_valid,
            q_ready: rg_interco_in_rsp[flat].q_ready,
            default: '0
          };

          // Response ready from the external port (REQRSP p_ready).
          rg_interco_in_pready[flat] = remote_group_req_i[flat].p_ready && !l1d_busy_i;

          // -----------------------------------------------------------
          // Outgoing: interco → flush gating → TCDM to REQRSP → output
          // -----------------------------------------------------------
          remote_group_req_o[flat] = '{
            q: '{
              addr:  rg_interco_out_req[flat].q.addr,
              write: rg_interco_out_req[flat].q.write,
              data:  rg_interco_out_req[flat].q.data,
              strb:  rg_interco_out_req[flat].q.strb,
              amo:   rg_interco_out_req[flat].q.amo,
              user: '{
                core_id:     rg_interco_out_req[flat].q.user.core_id,
                tile_id:     rg_interco_out_req[flat].q.user.tile_id,
                req_id:      rg_interco_out_req[flat].q.user.req_id,
                is_fpu:      rg_interco_out_req[flat].q.user.is_fpu,
                port_id:     portid_t'(j),
                dst_tile_id: rg_interco_out_dst[flat],
                default:     '0
              },
              default: '0
            },
            q_valid: rg_interco_out_req[flat].q_valid && !l1d_busy_i,
            p_ready: rg_interco_out_pready[flat] && !l1d_busy_i,
            default: '0
          };

          // Returning response (REQRSP) → TCDM for the interco.
          rg_interco_out_rsp[flat] = '{
            p: '{
              data:  remote_group_rsp_i[flat].p.data,
              write: remote_group_rsp_i[flat].p.write,
              user: '{
                core_id: remote_group_rsp_i[flat].p.user.core_id,
                tile_id: remote_group_rsp_i[flat].p.user.tile_id,
                req_id:  remote_group_rsp_i[flat].p.user.req_id,
                is_fpu:  remote_group_rsp_i[flat].p.user.is_fpu,
                default: '0
              },
              default: '0
            },
            p_valid: remote_group_rsp_i[flat].p_valid,
            // Gated like the outgoing q_valid: an ungated ready would let the interco retire a
            // request the NoC never saw, losing the response the core waits for.
            q_ready: remote_group_rsp_i[flat].q_ready && !l1d_busy_i,
            default: '0
          };
        end
      end
    end

  end else begin : gen_remote_group_no_ports
    // No inter-group remote ports: tie off outputs.
    assign remote_group_rsp_o      = '0;
    assign remote_group_req_o      = '0;
    assign rg_interco_in_req       = '0;
    assign rg_interco_in_pready    = '0;
    assign rg_interco_out_rsp      = '0;
    assign rg_interco_out_pready   = '0;
    assign rg_interco_in_rsp       = '0;
    assign rg_interco_out_req      = '0;
    assign rg_interco_out_dst      = '0;
  end

  /// Wire requests after strb handling to the cache controller. Xbar j handles the remote and
  /// inter-group remote slots at flat indices j + r*NrTCDMPortsPerCore (r below NumLGPortCore
  /// and NumRemoteGroupPortCore respectively).
  for (genvar j = 0; j < NrTCDMPortsPerCore; j++) begin : gen_cache_xbar
    // Collect the NumLGPortCore remote slots for this xbar.
    tcdm_req_t [NumLGPortCore-1:0] xbar_remote_req_gated;
    tcdm_rsp_t [NumLGPortCore-1:0] xbar_remote_rsp_xbar;
    logic      [NumLGPortCore-1:0] xbar_remote_in_pready;
    logic      [NumLGPortCore-1:0] xbar_remote_out_pready;
    tcdm_rsp_t [NumLGPortCore-1:0] xbar_remote_rsp_i;
    remote_tile_sel_t [NumLGPortCore-1:0] xbar_remote_req_dst;
    tcdm_req_t        [NumLGPortCore-1:0] xbar_remote_req_o;

    for (genvar r = 0; r < NumLGPortCore; r++) begin : gen_remote_slice
      localparam int unsigned flat = j + r * NrTCDMPortsPerCore;
      assign xbar_remote_req_gated [r]  = remote_req_gated      [flat];
      assign xbar_remote_in_pready [r]  = remote_in_pready      [flat];
      assign xbar_remote_rsp_i     [r]  = remote_rsp_i          [flat];
      assign remote_rsp_xbar       [flat] = xbar_remote_rsp_xbar  [r];
      assign remote_out_pready     [flat] = xbar_remote_out_pready[r];
      assign remote_req_dst_o      [flat] = xbar_remote_req_dst   [r];
      assign remote_req_o          [flat] = xbar_remote_req_o     [r];
    end

    // Collect the NumRemoteGroupPortCore inter-group remote slots for this xbar (same flat layout).
    // When NumRemoteGroupPortCore == 0, no inter-group remote signals exist and the interco is
    // instantiated without inter-group remote ports (backward-compatible).
    if (NumRemoteGroupPortCore > 0) begin : gen_remote_group_slice
      tcdm_req_t [NumRemoteGroupPortCore-1:0] xbar_remote_group_in_req;
      tcdm_rsp_t [NumRemoteGroupPortCore-1:0] xbar_remote_group_in_rsp;
      logic      [NumRemoteGroupPortCore-1:0] xbar_remote_group_in_pready;
      tcdm_req_t [NumRemoteGroupPortCore-1:0] xbar_remote_group_out_req;
      tcdm_rsp_t [NumRemoteGroupPortCore-1:0] xbar_remote_group_out_rsp;
      logic      [NumRemoteGroupPortCore-1:0] xbar_remote_group_out_pready;
      remote_tile_sel_t [NumRemoteGroupPortCore-1:0] xbar_remote_group_out_dst;

      for (genvar r = 0; r < NumRemoteGroupPortCore; r++) begin : gen_remote_group_slice_r
        localparam int unsigned flat = j + r * NrTCDMPortsPerCore;
        // Incoming: from conversion/flush → interco input
        assign xbar_remote_group_in_req    [r]    = rg_interco_in_req    [flat];
        assign xbar_remote_group_in_pready [r]    = rg_interco_in_pready [flat];
        assign rg_interco_in_rsp           [flat] = xbar_remote_group_in_rsp [r];
        // Outgoing: interco output → conversion/flush
        assign rg_interco_out_req          [flat] = xbar_remote_group_out_req [r];
        assign rg_interco_out_dst          [flat] = xbar_remote_group_out_dst [r];
        assign xbar_remote_group_out_rsp   [r]    = rg_interco_out_rsp   [flat];
        assign rg_interco_out_pready       [flat] = xbar_remote_group_out_pready[r];
      end

      tcdm_cache_interco #(
        .NumTiles              (NumTiles          ),
        .NumCores              (NumCC             ),
        .NumCache              (NumL1CtrlTile     ),
        .NumTotCache           (NumL1CacheCtrl    ),
        .NumLGPort             (NumLGPortCore     ),
        .NumRemoteGroupPort    (NumRemoteGroupPortCore    ),
        .NumTilesPerGroup      (NumTilesPerGroup  ),
        .AddrWidth             (TCDMAddrWidth     ),
        .TileIDWidth           (TileIDWidth       ),
        .tcdm_req_t            (tcdm_req_t        ),
        .tcdm_rsp_t            (tcdm_rsp_t        ),
        .tcdm_req_chan_t       (tcdm_req_chan_t   ),
        .tcdm_rsp_chan_t       (tcdm_rsp_chan_t   )
      ) i_cache_xbar (
        .clk_i                ( clk_i                                              ),
        .rst_ni               ( rst_ni                                             ),
        .tile_id_i            ( tile_id_i                                          ),
        .dynamic_offset_i     ( dynamic_offset_q                                   ),
        .private_start_addr_i ( private_start_addr_i                               ),
        .num_private_cache_i  ( num_private_cache                                  ),
        .group_fold_i         ( group_fold                                         ),
        .core_req_i           ({xbar_remote_group_in_req,     xbar_remote_req_gated,  cache_req        [j]}),
        .core_rsp_ready_i     ({xbar_remote_group_in_pready,  xbar_remote_in_pready,  cache_pready     [j]}),
        .core_rsp_o           ({xbar_remote_group_in_rsp,     xbar_remote_rsp_xbar,   cache_rsp        [j]}),
        .tile_sel_o           ( xbar_remote_req_dst                                                        ),
        .remote_group_sel_o   ( xbar_remote_group_out_dst                                                  ),
        .mem_req_o            ({xbar_remote_group_out_req,    xbar_remote_req_o,      cache_xbar_req   [j]}),
        .mem_rsp_ready_o      ({xbar_remote_group_out_pready, xbar_remote_out_pready, cache_xbar_pready[j]}),
        .mem_rsp_i            ({xbar_remote_group_out_rsp,    xbar_remote_rsp_i,      cache_xbar_rsp   [j]})
      );
    end else begin : gen_no_remote_group
      // No inter-group remote ports: instantiate interco without inter-group remote ports (backward-compatible).
      tcdm_cache_interco #(
        .NumTiles              (NumTiles          ),
        .NumCores              (NumCC             ),
        .NumCache              (NumL1CtrlTile     ),
        .NumTotCache           (NumL1CacheCtrl    ),
        .NumLGPort             (NumLGPortCore     ),
        .AddrWidth             (TCDMAddrWidth     ),
        .TileIDWidth           (TileIDWidth       ),
        .tcdm_req_t            (tcdm_req_t        ),
        .tcdm_rsp_t            (tcdm_rsp_t        ),
        .tcdm_req_chan_t       (tcdm_req_chan_t   ),
        .tcdm_rsp_chan_t       (tcdm_rsp_chan_t   )
      ) i_cache_xbar (
        .clk_i                ( clk_i                                              ),
        .rst_ni               ( rst_ni                                             ),
        .tile_id_i            ( tile_id_i                                          ),
        .dynamic_offset_i     ( dynamic_offset_q                                   ),
        .private_start_addr_i ( private_start_addr_i                               ),
        .num_private_cache_i  ( num_private_cache                                  ),
        .group_fold_i         ( group_fold                                         ),
        .core_req_i           ({xbar_remote_req_gated,  cache_req        [j]}     ),
        .core_rsp_ready_i     ({xbar_remote_in_pready,  cache_pready     [j]}     ),
        .core_rsp_o           ({xbar_remote_rsp_xbar,   cache_rsp        [j]}     ),
        .tile_sel_o           ( xbar_remote_req_dst                                ),
        .remote_group_sel_o   (                                                    ),
        .mem_req_o            ({xbar_remote_req_o,       cache_xbar_req   [j]}    ),
        .mem_rsp_ready_o      ({xbar_remote_out_pready,  cache_xbar_pready[j]}    ),
        .mem_rsp_i            ({xbar_remote_rsp_i,       cache_xbar_rsp   [j]}    )
      );
    end
  end

  localparam int unsigned FirstScalarPlane = NrTCDMPortsPerCore - NumScalarPerCC;
  localparam int unsigned ScalarIdxWidth   = (NumScalarPerCC > 1) ? $clog2(NumScalarPerCC) : 1;

  for (genvar cb = 0; cb < NumL1CtrlTile; cb++) begin : gen_cache_connect
    // Only Snitch will send out amo requests
    // Ports from Spatz can bypass this module

    for (genvar j = 0; j < NrTCDMPortsPerCore; j++) begin : gen_cache_amo_connect
      // The scalar planes (the last NumScalarPerCC, one per hart sharing a CC) share one AMO
      // unit per controller: its read-modify-write is atomic only against its own input, so two
      // units in front of one controller let the harts' AMOs to the same word interleave. On
      // dual-scalar builds tcdm_id_remapper joins the scalar planes on the last one (fresh
      // req_ids: both harts of a CC carry the same user.core_id) and the other scalar planes'
      // controller ports stay idle.
      if (j >= FirstScalarPlane) begin : gen_amo
        if (j != NrTCDMPortsPerCore - 1) begin : gen_merged_away
          assign cache_req_valid[cb][j] = 1'b0;
          assign cache_req_addr [cb][j] = '0;
          assign cache_req_meta [cb][j] = '0;
          assign cache_req_write[cb][j] = 1'b0;
          assign cache_req_data [cb][j] = '0;
          assign cache_req_strb [cb][j] = '0;
          assign cache_rsp_ready[cb][j] = 1'b1;
        end else begin : gen_amo_unit
          tcdm_req_t                       amo_in_req;
          tcdm_rsp_t                       amo_in_rsp;
          logic                            amo_in_pready;
          logic      [ScalarIdxWidth-1:0]  amo_in_hart;

          if (NumScalarPerCC > 1) begin : gen_merge
            tcdm_req_t [NumScalarPerCC-1:0] merge_in_req;
            tcdm_rsp_t [NumScalarPerCC-1:0] merge_in_rsp;
            logic      [NumScalarPerCC-1:0] merge_in_pready;

            for (genvar s = 0; s < NumScalarPerCC; s++) begin : gen_merge_port
              assign merge_in_req   [s] = cache_ctrl_req   [FirstScalarPlane+s][cb];
              assign merge_in_pready[s] = cache_xbar_pready[FirstScalarPlane+s][cb];
              assign cache_bank_rsp[FirstScalarPlane+s][cb] = merge_in_rsp[s];
            end

            tcdm_id_remapper #(
              .NumIn           ( NumScalarPerCC   ),
              .IdWidth         ( $bits(reqid_t)   ),
              .tcdm_req_t      ( tcdm_req_t       ),
              .tcdm_rsp_t      ( tcdm_rsp_t       ),
              .tcdm_req_chan_t ( tcdm_req_chan_t  ),
              .tcdm_rsp_chan_t ( tcdm_rsp_chan_t  )
            ) i_scalar_remapper (
              .clk_i           ( clk_i            ),
              .rst_ni          ( rst_ni           ),
              .slv_req_i       ( merge_in_req     ),
              .slv_rsp_o       ( merge_in_rsp     ),
              .slv_rsp_ready_i ( merge_in_pready  ),
              .mst_req_o       ( amo_in_req       ),
              .mst_idx_o       ( amo_in_hart      ),
              .mst_rsp_i       ( amo_in_rsp       ),
              .mst_rsp_ready_o ( amo_in_pready    )
            );
          end else begin : gen_direct
            assign amo_in_req            = cache_ctrl_req   [j][cb];
            assign amo_in_hart           = '0;
            assign amo_in_pready         = cache_xbar_pready[j][cb];
            assign cache_bank_rsp[j][cb] = amo_in_rsp;
          end

          spatz_cache_amo #(
            .DataWidth        ( DataWidth        ),
            .CoreIDWidth      ( CoreIDWidth      ),
            .TileIDWidth      ( TileIDWidth      ),
            .HartIdWidth      ( ScalarIdxWidth   ),
            .tcdm_req_t       ( tcdm_req_t       ),
            .tcdm_rsp_t       ( tcdm_rsp_t       ),
            .tcdm_req_chan_t  ( tcdm_req_chan_t  ),
            .tcdm_rsp_chan_t  ( tcdm_rsp_chan_t  ),
            .tcdm_user_t      ( tcdm_user_t      )
          ) i_cache_amo (
            .clk_i            (clk_i                    ),
            .rst_ni           (rst_ni                   ),
            .core_req_i       (amo_in_req               ),
            .core_hart_i      (amo_in_hart              ),
            .core_rsp_ready_i (amo_in_pready            ),
            .core_rsp_o       (amo_in_rsp               ),
            .mem_req_o        (cache_amo_req    [j][cb] ),
            .mem_rsp_ready_o  (cache_amo_pready [j][cb] ),
            .mem_rsp_i        (cache_amo_rsp    [j][cb] )
          );

          tcdm_req_t cache_req_reg;
          tcdm_rsp_t cache_rsp_reg;

          spill_register #(
            .T      ( tcdm_req_chan_t ),
            .Bypass ( 1'b0            )
          ) i_spill_reg_cache_req (
            .clk_i                                   ,
            .rst_ni  ( rst_ni                          ),
            .valid_i ( cache_amo_req[j][cb].q_valid    ),
            .ready_o ( cache_amo_rsp[j][cb].q_ready    ),
            .data_i  ( cache_amo_req[j][cb].q          ),
            .valid_o ( cache_req_reg.q_valid           ),
            .ready_i ( cache_rsp_reg.q_ready           ),
            .data_o  ( cache_req_reg.q                 )
          );

          spill_register #(
            .T      ( tcdm_rsp_chan_t ),
            .Bypass ( 1'b1            )
          ) i_spill_reg_cache_rsp (
            .clk_i   ( clk_i                          ),
            .rst_ni  ( rst_ni                         ),
            .valid_i ( cache_rsp_reg.p_valid          ),
            .ready_o ( cache_rsp_ready [cb][j]        ),
            .data_i  ( cache_rsp_reg.p                ),
            .valid_o ( cache_amo_rsp   [j][cb].p_valid),
            .ready_i ( cache_amo_pready[j][cb]        ),
            .data_o  ( cache_amo_rsp   [j][cb].p      )
          );

          assign cache_req_valid[cb][j] = cache_req_reg.q_valid;
          assign cache_req_addr [cb][j] = cache_req_reg.q.addr;
          assign cache_req_meta [cb][j] = cache_req_reg.q.user;
          assign cache_req_write[cb][j] = cache_req_reg.q.write;
          assign cache_req_data [cb][j] = cache_req_reg.q.data;
          assign cache_req_strb [cb][j] = cache_req_reg.q.strb;

          assign cache_rsp_reg.p_valid = cache_rsp_valid[cb][j];
          assign cache_rsp_reg.q_ready = cache_req_ready[cb][j];
          assign cache_rsp_reg.p.data  = cache_rsp_data [cb][j];
          assign cache_rsp_reg.p.user  = cache_rsp_meta [cb][j];

          assign cache_rsp_reg.p.write = cache_rsp_write[cb][j];
        end
      end else begin : gen_no_amo
        // Spill register decoupling between xbar side and cache side.
        tcdm_req_t cache_req_reg;
        tcdm_rsp_t cache_rsp_reg;

        // Extra wire for half-handshake: q_ready feedback from the response-side
        // spill register's downstream consumer back to the request-side spill
        // register's ready_i input.
        logic cache_req_ready_w;

        spill_register #(
          .T      ( tcdm_req_chan_t ),
          .Bypass ( 1'b0            )
        ) i_spill_reg_cache_req (
          .clk_i   ( clk_i                            ),
          .rst_ni  ( rst_ni                           ),
          .valid_i ( cache_ctrl_req[j][cb].q_valid    ),
          .ready_o ( cache_bank_rsp[j][cb].q_ready    ),
          .data_i  ( cache_ctrl_req[j][cb].q          ),
          .valid_o ( cache_req_reg.q_valid            ),
          .ready_i ( cache_req_ready_w                ),
          .data_o  ( cache_req_reg.q                  )
        );

        spill_register #(
          .T      ( tcdm_rsp_chan_t ),
          .Bypass ( 1'b1            )
        ) i_spill_reg_cache_rsp (
          .clk_i   ( clk_i                            ),
          .rst_ni  ( rst_ni                           ),
          .valid_i ( cache_rsp_reg.p_valid            ),
          .ready_o ( cache_rsp_ready  [cb][j]         ),
          .data_i  ( cache_rsp_reg.p                  ),
          .valid_o ( cache_bank_rsp[j][cb].p_valid    ),
          .ready_i ( cache_xbar_pready[j][cb]         ),
          .data_o  ( cache_bank_rsp[j][cb].p          )
        );

        assign cache_req_ready_w      = cache_req_ready[cb][j];

        assign cache_req_valid[cb][j] = cache_req_reg.q_valid;
        assign cache_req_addr [cb][j] = cache_req_reg.q.addr;
        assign cache_req_meta [cb][j] = cache_req_reg.q.user;
        assign cache_req_write[cb][j] = cache_req_reg.q.write;
        assign cache_req_data [cb][j] = cache_req_reg.q.data;
        assign cache_req_strb [cb][j] = cache_req_reg.q.strb;

        assign cache_rsp_reg.p_valid  = cache_rsp_valid[cb][j];
        assign cache_rsp_reg.p.data   = cache_rsp_data [cb][j];
        assign cache_rsp_reg.p.user   = cache_rsp_meta [cb][j];
        assign cache_rsp_reg.p.write  = cache_rsp_write[cb][j];

      end
    end
  end

  // Post-xbar flush gate, all ports: suppress q_valid into the banks during a flush, and gate
  // q_ready back to the interco so the xbar cannot dequeue a request already at its output.
  always_comb begin : cache_xbar_flush_gate
    for (int j = 0; j < NrTCDMPortsPerCore; j++) begin
      for (int cb = 0; cb < NumL1CtrlTile; cb++) begin
        cache_ctrl_req[j][cb]         = cache_xbar_req[j][cb];
        cache_ctrl_req[j][cb].q_valid = cache_xbar_req[j][cb].q_valid && !l1d_busy_i;
        cache_xbar_rsp[j][cb]         = cache_bank_rsp[j][cb];
        cache_xbar_rsp[j][cb].q_ready = cache_bank_rsp[j][cb].q_ready && !l1d_busy_i;
      end
    end
  end

  // Refill address inverse rotation parameters, mirroring bits_to_rotate in tcdm_cache_interco
  // gen_scramble (see refill_bits_to_rotate below).
  localparam int unsigned RefillCacheBankBits = $clog2(NumL1CtrlTile);
  localparam int unsigned RefillTileBits      = $clog2(NumL1CacheCtrl / NumL1CtrlTile);
  localparam int unsigned RefillLocalTileBits = $clog2(NumTilesPerGroup);
  localparam int unsigned RefillRotWidth      = $clog2(RefillCacheBankBits + RefillTileBits + 1) + 1;

  localparam NumWordPerLine = L1LineWidth / DataWidth;
  localparam int unsigned WordBytes = DataWidth / 8;
  localparam bit          UseSkewedFolded = UseFoldedDataBanks && (L1AssoPerCtrl > 1);
  localparam int unsigned DefaultFoldWayGroup = (L1AssoPerCtrl >= 4) ? 4 : 2;
  localparam int unsigned EffectiveFoldWayGroup = UseSkewedFolded ?
      ((FoldWayGroup == 0) ? DefaultFoldWayGroup : FoldWayGroup) :
      L1AssoPerCtrl;
  localparam int unsigned NumWayGroups = L1AssoPerCtrl / EffectiveFoldWayGroup;
  localparam int unsigned PartSplit = UseSkewedFolded ? EffectiveFoldWayGroup : 1;
  localparam int unsigned NumDataBankPerWay = NumDataBankPerCtrl / L1AssoPerCtrl;
  localparam int unsigned WordsPerPart = NumWordPerLine / PartSplit;
  localparam int unsigned NumDataBankPerWayGrouped = NumDataBankPerWay / WordsPerPart;
  localparam int unsigned BankDataWidth = DataWidth * WordsPerPart;
  localparam int unsigned BankByteCount = BankDataWidth / 8;
  localparam int unsigned FoldedDataDepth = (L1CacheWayEntry / L1BankFactor) * PartSplit;
  // Folded mode already shrinks request window to part-width; keep coalescer in
  // equal-window mode to avoid response lane remap corner cases.
  localparam int unsigned EffectiveCoalFactor = UseSkewedFolded ? 1 : L1CoalFactor;
`ifndef TARGET_SYNTHESIS
  // style-waive: DEBUG_PROBE: cache configuration report at simulation start
  initial begin
    #1ns;
    if (tile_id_i == '0) begin
      $display("Cache Configuration:");
      $display("  NumCtrl        : %0d", NumL1CtrlTile);
      $display("  LineWidth      : %0d", L1LineWidth);
      $display("  NumWordPerLine : %0d", NumWordPerLine);
      $display("  NumSet         : %0d", L1NumSet);
      $display("  AssoPerCtrl    : %0d", L1AssoPerCtrl);
      $display("  BankFactor     : %0d", L1BankFactor);
      $display("  PartSplit      : %0d", PartSplit);
      $display("  BankDataWidth  : %0d", BankDataWidth);
      $display("  NumTagBankPerCtrl : %0d", NumTagBankPerCtrl);
      $display("  NumDataBankPerCtrl: %0d", NumDataBankPerCtrl);
      $display("  CoalFactor     : %0d", EffectiveCoalFactor);
      $display("  RefillDataWidth: %0d", RefillDataWidth);
      $display("  DynamicOffset  : %0d", dynamic_offset_q);
    end
  end
`endif

  cache_refill_req_chan_t [NumL1CtrlTile-1 : 0] cache_refill_req;
  logic                   [NumL1CtrlTile-1 : 0] cache_refill_req_valid, cache_refill_req_ready;
  cache_refill_rsp_chan_t [NumL1CtrlTile-1 : 0] cache_refill_rsp;
  logic                   [NumL1CtrlTile-1 : 0] cache_refill_rsp_valid, cache_refill_rsp_ready;

  // -------------------------------------------------------------------------
  // Tile-level flush tracking
  // -------------------------------------------------------------------------
  // flush_pending_q holds off new instructions until every targeted cache_flush_q bit clears;
  // l1d_insn_ready_o pulses as cache_flush_d hits zero (no loop: it only feeds a peripheral reg).

  // Determine whether this tile should act on the incoming instruction.
  // Private flush (insn==00): only if our bit within the group is set in tile_sel.
  // All other modes: always act.
  logic tile_insn_active;
  always_comb begin : gen_tile_active
    if (l1d_insn_i.insn == 2'b00)
      tile_insn_active = l1d_insn_i.tile_sel[TileIdxInGroup];
    else
      tile_insn_active = 1'b1;
  end

  // Per-controller signals driven by the flush tracking logic.
  logic [NumL1CtrlTile-1:0]       ctrl_sync_valid;
  logic [NumL1CtrlTile-1:0][1:0]  ctrl_sync_insn;
  logic [NumL1CtrlTile-1:0]       ctrl_sync_ready;

  logic [NumL1CtrlTile-1:0]       cache_flush_d, cache_flush_q;
  logic                           flush_pending_d, flush_pending_q;

  // Activate controllers by insn: 00 private (cb < num_private_cache), 01 shared, 10/11 all
  always_comb begin : gen_ctrl_valid
    for (int cb = 0; cb < NumL1CtrlTile; cb++) begin
      ctrl_sync_valid[cb] = 1'b0;
      // Default: flush encoding for the controller
      ctrl_sync_insn[cb]  = 2'b00;

      if (l1d_insn_valid_i && tile_insn_active && !flush_pending_q) begin
        case (l1d_insn_i.insn)
          // Flush private
          2'b00: begin
            ctrl_sync_valid[cb] = (cb < int'(num_private_cache));
          end
          // Flush shared
          2'b01: begin
            ctrl_sync_valid[cb] = (cb >= int'(num_private_cache));
          end
          // Flush all
          2'b10: begin
            ctrl_sync_valid[cb] = 1'b1;
          end
          // Invalidate all
          2'b11: begin
            ctrl_sync_valid[cb] = 1'b1;
            ctrl_sync_insn[cb]  = 2'b11;
          end
          default: ctrl_sync_valid[cb] = 1'b0;
        endcase
      end
    end
  end

  // Flush pending and per-controller tracking (combinational next-state).
  always_comb begin : gen_flush_next
    cache_flush_d   = cache_flush_q;
    flush_pending_d = flush_pending_q;

    // Set bits for controllers being activated this cycle.
    for (int cb = 0; cb < NumL1CtrlTile; cb++) begin
      if (ctrl_sync_valid[cb])
        cache_flush_d[cb] = 1'b1;
      // Clear bit when controller returns ready (one-cycle pulse).
      if (ctrl_sync_ready[cb])
        cache_flush_d[cb] = 1'b0;
    end

    // Raise flush_pending when accepting a new instruction.
    if (l1d_insn_valid_i && tile_insn_active && !flush_pending_q)
      flush_pending_d = 1'b1;

    // Clear flush_pending once all controllers have finished.
    if (flush_pending_q && (cache_flush_d == '0))
      flush_pending_d = 1'b0;
  end

  `FF(cache_flush_q,   cache_flush_d,   '0, clk_i, rst_ni)
  `FF(flush_pending_q, flush_pending_d, '0, clk_i, rst_ni)

  // One-cycle ready pulse to the peripheral when flush completes.
  assign l1d_insn_ready_o = flush_pending_q && (cache_flush_d == '0);

  for (genvar cb = 0; cb < NumL1CtrlTile; cb++) begin: gen_l1_cache_ctrl
    // Address rotation applied by tcdm_cache_interco (routing bits moved to the MSBs).
    // N = refill_bits_to_rotate, per bank like gen_scramble; num_private_cache is runtime.
    logic [RefillRotWidth-1:0] refill_bits_to_rotate;

    // Mirrors gen_scramble in tcdm_cache_interco: banks below the boundary are
    // private and rotate BankSel only, the rest also rotate TileID. cb is a
    // genvar constant, so this covers all-private and all-shared as well.
    assign refill_bits_to_rotate = (cb < int'(num_private_cache))
          ? (group_fold ? RefillRotWidth'(RefillCacheBankBits + RefillLocalTileBits)
                        : RefillRotWidth'(RefillCacheBankBits))
          : RefillRotWidth'(RefillCacheBankBits + RefillTileBits);

    cachepool_cache_ctrl #(
      // Core
      .NumPorts         (NrTCDMPortsPerCore ),
      .NumBypassPorts   (NumScalarPerCC     ),
      .CoalExtFactor    (EffectiveCoalFactor),
      .AddrWidth        (L1AddrWidth        ),
      .WordWidth        (DataWidth          ),
      .ByteWidth        (8                  ),
      .TagWidth         (L1TagDataWidth     ),
      // Cache
      .NumCacheEntry    (L1NumEntryPerCtrl  ),
      .CacheLineWidth   (L1LineWidth        ),
      .SetAssociativity (L1AssoPerCtrl      ),
      .DataPartSplit    (PartSplit          ),
      .UseHashWaySelect (UseHashWaySelect   ),
      .UseForwardingBuffer (UseForwardingBuffer ),
      .BankFactor       (L1BankFactor       ),
      // .LogDebug         (0                  ),
      .RefillDataWidth  (RefillDataWidth    ),
      .L1BypassEn       (L1BypassEn         ),
      .L1BypassEnd      (L1BypassEnd        ),
      .AddrRotWidth     (RefillRotWidth     ),
      .L1BypassInfoWidth(L1BypassInfoWidth  ),
      .AddrRotOfstWidth ($bits(dynamic_offset_q)),
      // Type
      .core_meta_t      (tcdm_user_t        ),
      .impl_in_t        (impl_in_t          ),
      .refill_req_t     (cache_refill_req_chan_t),
      .refill_rsp_t     (cache_refill_rsp_chan_t),
      .burst_req_t      (burst_req_t        )
    ) i_l1_controller (
      .clk_i                 (clk_i                          ),
      .rst_ni                (rst_ni                         ),
      .impl_i                ('0                             ),
      // Sync Control
      .cache_sync_valid_i    (ctrl_sync_valid[cb]            ),
      .cache_sync_ready_o    (ctrl_sync_ready[cb]            ),
      .cache_sync_insn_i     (ctrl_sync_insn[cb]             ),
      // SPM size: computed differently from other modules (times 2); assumes a full cache
      .bank_depth_for_SPM_i  ('0                             ),
      // L1 bypass: [private_start_addr_i, L1BypassEnd) when enabled
      .l1_bypass_en_i        (l1d_bypass_i                   ),
      .l1_bypass_start_i     (private_start_addr_i           ),
      // Interco address rotation of this controller
      .addr_rot_bits_i       (refill_bits_to_rotate          ),
      .addr_rot_ofst_i       (dynamic_offset_q               ),
      // Request
      .core_req_valid_i      (cache_req_valid[cb]            ),
      .core_req_ready_o      (cache_req_ready[cb]            ),
      .core_req_addr_i       (cache_req_addr [cb]            ),
      .core_req_meta_i       (cache_req_meta [cb]            ),
      .core_req_write_i      (cache_req_write[cb]            ),
      .core_req_wdata_i      (cache_req_data [cb]            ),
      .core_req_wstrb_i      (cache_req_strb [cb]            ),
      // Response
      .core_resp_valid_o     (cache_rsp_valid[cb]            ),
      .core_resp_ready_i     (cache_rsp_ready[cb]            ),
      .core_resp_write_o     (cache_rsp_write[cb]            ),
      .core_resp_data_o      (cache_rsp_data [cb]            ),
      .core_resp_meta_o      (cache_rsp_meta [cb]            ),
      // TCDM Refill
      .refill_req_o          (cache_refill_req      [cb]     ),
      // Refills are single beats (RefillDataWidth == L1LineWidth): no burst info needed
      .refill_burst_o        (                               ),
      .refill_req_valid_o    (cache_refill_req_valid[cb]     ),
      .refill_req_ready_i    (cache_refill_req_ready[cb]     ),
      .refill_rsp_i          (cache_refill_rsp      [cb]     ),
      .refill_rsp_valid_i    (cache_refill_rsp_valid[cb]     ),
      .refill_rsp_ready_o    (cache_refill_rsp_ready[cb]     ),
      // Tag Banks
      .tcdm_tag_bank_req_o   (l1_tag_bank_req  [cb]          ),
      .tcdm_tag_bank_we_o    (l1_tag_bank_we   [cb]          ),
      .tcdm_tag_bank_addr_o  (l1_tag_bank_addr [cb]          ),
      .tcdm_tag_bank_wdata_o (l1_tag_bank_wdata[cb]          ),
      .tcdm_tag_bank_be_o    (l1_tag_bank_be   [cb]          ),
      .tcdm_tag_bank_rdata_i (l1_tag_bank_rdata[cb]          ),
      // Data Banks
      .tcdm_data_bank_req_o  (l1_data_bank_req  [cb]         ),
      .tcdm_data_bank_we_o   (l1_data_bank_we   [cb]         ),
      .tcdm_data_bank_addr_o (l1_data_bank_addr [cb]         ),
      .tcdm_data_bank_wdata_o(l1_data_bank_wdata[cb]         ),
      .tcdm_data_bank_be_o   (l1_data_bank_be   [cb]         ),
      .tcdm_data_bank_rdata_i(l1_data_bank_rdata[cb]         ),
      .tcdm_data_bank_gnt_i  (l1_data_bank_gnt  [cb]         )
    );

    // The controller stores the rotated address, so restore it before issuing to the NoC.
    logic [SpatzAxiAddrWidth-1:0] cache_refill_addr_unrot;

    cachepool_addr_unrotate #(
      .AddrWidth (SpatzAxiAddrWidth       ),
      .RotWidth  (RefillRotWidth          ),
      .OfstWidth ($bits(dynamic_offset_q) )
    ) i_refill_addr_unrotate (
      .addr_i     (cache_refill_req[cb].addr),
      .rot_bits_i (refill_bits_to_rotate    ),
      .ofst_i     (dynamic_offset_q         ),
      .addr_o     (cache_refill_addr_unrot  )
    );

    always_comb begin : bank_addr_scramble
      cache_refill_req_o[cb].q = '{
        addr : cache_refill_req[cb].addr,
        write: cache_refill_req[cb].write,
        data : cache_refill_req[cb].wdata,
        strb : cache_refill_req[cb].wstrb,
        size : $clog2(RefillDataWidth/8),
        amo  : reqrsp_pkg::AMONone,
        default : '0
      };

      cache_refill_req_o[cb].q.user = '{
        bypass  : cache_refill_req[cb].bypass,
        bank_id : cb,
        info    : cache_refill_req[cb].info,
        // Refills match responses by user, so any AXI ID will do
        uniq_id : 1'b1,
        default : '0
      };
      cache_refill_req_o[cb].q_valid = cache_refill_req_valid[cb];
      cache_refill_req_o[cb].p_ready = cache_refill_rsp_ready[cb];

      cache_refill_rsp[cb] = '{
        data  : cache_refill_rsp_i[cb].p.data,
        write : cache_refill_rsp_i[cb].p.write,
        info  : cache_refill_rsp_i[cb].p.user.info,
        bypass: cache_refill_rsp_i[cb].p.user.bypass,
        default   :'0
      };
      cache_refill_rsp_valid[cb] = cache_refill_rsp_i[cb].p_valid;
      cache_refill_req_ready[cb] = cache_refill_rsp_i[cb].q_ready;

      // Inverse rotation: recover original address from the rotated form.
      cache_refill_req_o[cb].q.addr = cache_refill_addr_unrot;
    end

    // Guard: while the L1 bypass is on, the cache never refills a line of the bypass range
    // (writebacks may: lines dirty from before the bypass was switched on, no flush in hw).
    `ASSERT(L1BypassNoCacheRefill,
            cache_refill_req_valid[cb] && !cache_refill_req[cb].write &&
            !cache_refill_req[cb].bypass && L1BypassEn && l1d_bypass_i |->
            !((cache_refill_addr_unrot >= private_start_addr_i) &&
              (cache_refill_addr_unrot <  L1BypassEnd)))


    for (genvar j = 0; j < NumTagBankPerCtrl; j++) begin
      tc_sram_impl #(
        .NumWords  (L1CacheWayEntry/L1BankFactor),
        .DataWidth ($bits(tag_data_t)           ),
        .ByteWidth ($bits(tag_data_t)           ),
        .NumPorts  (1                           ),
        .Latency   (1                           ),
        .SimInit   ("zeros"                     ),
        .impl_in_t (impl_in_t                   )
      ) i_meta_bank (
        .clk_i  (clk_i                   ),
        .rst_ni (rst_ni                  ),
        .impl_i ('0                      ),
        .impl_o (/* unused */             ),
        .req_i  (l1_tag_bank_req  [cb][j]),
        .we_i   (l1_tag_bank_we   [cb][j]),
        .addr_i (l1_tag_bank_addr [cb][j]),
        .wdata_i(l1_tag_bank_wdata[cb][j]),
        .be_i   (l1_tag_bank_be   [cb][j]),
        .rdata_o(l1_tag_bank_rdata[cb][j])
      );
    end

    if (UseSkewedFolded) begin : gen_folded_data_banks
      // Skewed folded banks: keep W*B macros, narrow width, deeper depth, and skew (way, part) -> column.
      typedef logic [$clog2(FoldedDataDepth)-1:0] folded_bank_addr_t;

      logic                [L1AssoPerCtrl-1:0][L1BankFactor-1:0]            bank_req;
      logic                [L1AssoPerCtrl-1:0][L1BankFactor-1:0]            bank_we;
      folded_bank_addr_t   [L1AssoPerCtrl-1:0][L1BankFactor-1:0]            bank_addr;
      logic                [L1AssoPerCtrl-1:0][L1BankFactor-1:0][BankDataWidth-1:0] bank_wdata;
      logic                [L1AssoPerCtrl-1:0][L1BankFactor-1:0][BankByteCount-1:0] bank_be;
      logic                [L1AssoPerCtrl-1:0][L1BankFactor-1:0][BankDataWidth-1:0] bank_rdata;

      logic                [L1AssoPerCtrl-1:0][L1BankFactor-1:0][PartSplit-1:0] part_req;
      logic                [L1AssoPerCtrl-1:0][L1BankFactor-1:0][PartSplit-1:0] part_we;
      folded_bank_addr_t   [L1AssoPerCtrl-1:0][L1BankFactor-1:0][PartSplit-1:0] part_addr;
      logic                [L1AssoPerCtrl-1:0][L1BankFactor-1:0][PartSplit-1:0][BankDataWidth-1:0]
          part_wdata;
      logic                [L1AssoPerCtrl-1:0][L1BankFactor-1:0][PartSplit-1:0][BankByteCount-1:0]
          part_be;

      // Per-way, per-column write contention: another way than W writes at col iff some part P'
      // has part_we[col][bank_sel][P'] set and (col, P') maps to a way != W. Depends only on
      // part_we, so it feeds the grant path without a combinational loop.
      logic [L1AssoPerCtrl-1:0][L1AssoPerCtrl-1:0][L1BankFactor-1:0] any_other_write_in_col;
      always_comb begin
        for (int wW = 0; wW < L1AssoPerCtrl; wW++) begin
          for (int col = 0; col < L1AssoPerCtrl; col++) begin
            for (int bsel = 0; bsel < L1BankFactor; bsel++) begin
              any_other_write_in_col[wW][col][bsel] = 1'b0;
              for (int pp = 0; pp < PartSplit; pp++) begin
                // Way that maps to (col, part=pp): same group, way =
                //   ((col - pp) mod EffectiveFoldWayGroup).
                int unsigned mapped_way;
                mapped_way =
                  (col / EffectiveFoldWayGroup) * EffectiveFoldWayGroup +
                  ((col - pp + EffectiveFoldWayGroup) % EffectiveFoldWayGroup);
                if (mapped_way != wW) begin
                  any_other_write_in_col[wW][col][bsel] |= part_we[col][bsel][pp];
                end
              end
            end
          end
        end
      end

      for (genvar group = 0; group < NumWayGroups; group++) begin : gen_skew_groups
        for (genvar way = 0; way < EffectiveFoldWayGroup; way++) begin : gen_skew_ways
          localparam int unsigned WayIdx = group * EffectiveFoldWayGroup + way;
          for (genvar part = 0; part < PartSplit; part++) begin : gen_skew_parts
            localparam int unsigned ColIdx =
                group * EffectiveFoldWayGroup + ((way + part) % EffectiveFoldWayGroup);
            for (genvar bank_sel = 0; bank_sel < L1BankFactor; bank_sel++) begin : gen_skew_banks
              localparam int unsigned BankBase = bank_sel * NumWordPerLine + part * WordsPerPart;
              assign part_req[ColIdx][bank_sel][part] =
                  |l1_data_bank_req[cb][WayIdx * NumDataBankPerWay + BankBase +: WordsPerPart];
              assign part_we[ColIdx][bank_sel][part] =
                  |l1_data_bank_we [cb][WayIdx * NumDataBankPerWay + BankBase +: WordsPerPart];
              assign part_addr[ColIdx][bank_sel][part] =
                  folded_bank_addr_t'((l1_data_bank_addr[cb][WayIdx * NumDataBankPerWay + BankBase]
                                       * PartSplit) + part);

              for (genvar w = 0; w < WordsPerPart; w++) begin : gen_part_words
                localparam int unsigned FlatIdx = WayIdx * NumDataBankPerWay + BankBase + w;
                assign part_wdata[ColIdx][bank_sel][part][w*DataWidth +: DataWidth] =
                    l1_data_bank_wdata[cb][FlatIdx];
                assign part_be[ColIdx][bank_sel][part][w*(DataWidth/8) +: (DataWidth/8)] =
                    l1_data_bank_be[cb][FlatIdx];
                assign l1_data_bank_rdata[cb][FlatIdx] =
                    bank_rdata[ColIdx][bank_sel][w*DataWidth +: DataWidth];
                // Grant propagation: writes win the skew-bank arbiter, so a read is granted only
                // if no OTHER way writes at (col, bank_sel); otherwise it would get stale rdata.
                // Own-way writes are excluded so they do not block our idle words.
                assign l1_data_bank_gnt[cb][FlatIdx] =
                    l1_data_bank_we[cb][FlatIdx]
                    | ~any_other_write_in_col[WayIdx][ColIdx][bank_sel];
              end
            end
          end
        end
      end

      always_comb begin : select_skewed_part
        for (int col = 0; col < L1AssoPerCtrl; col++) begin
          for (int bank_sel = 0; bank_sel < L1BankFactor; bank_sel++) begin
            automatic logic sel_found;
            automatic int unsigned sel_part_idx;

            // Timing: we/req equal the OR of the part bits (the cascade prefers a write part),
            // so take them directly instead of through the sel_part_idx mux, off the critical
            // path tail. addr/wdata/be still use the mux.
            bank_we[col][bank_sel]  = |part_we[col][bank_sel];
            bank_req[col][bank_sel] = (|part_we[col][bank_sel]) | (|part_req[col][bank_sel]);
            bank_addr[col][bank_sel] = '0;
            bank_wdata[col][bank_sel] = '0;
            bank_be[col][bank_sel] = '0;

            sel_found = 1'b0;
            sel_part_idx = 0;
            for (int part = 0; part < PartSplit; part++) begin
              if (part_we[col][bank_sel][part] && !sel_found) begin
                sel_found = 1'b1;
                sel_part_idx = part;
              end
            end
            if (!sel_found) begin
              for (int part = 0; part < PartSplit; part++) begin
                if (part_req[col][bank_sel][part] && !sel_found) begin
                  sel_found = 1'b1;
                  sel_part_idx = part;
                end
              end
            end

            if (sel_found) begin
              bank_addr[col][bank_sel] = part_addr[col][bank_sel][sel_part_idx];
              bank_wdata[col][bank_sel] = part_wdata[col][bank_sel][sel_part_idx];
              bank_be[col][bank_sel] = part_be[col][bank_sel][sel_part_idx];
            end
          end
        end
      end

      for (genvar col = 0; col < L1AssoPerCtrl; col++) begin : gen_skew_cols
        for (genvar bank_sel = 0; bank_sel < L1BankFactor; bank_sel++) begin : gen_skew_col_banks
          tc_sram_impl #(
            .NumWords  (FoldedDataDepth),
            .DataWidth (BankDataWidth),
            .ByteWidth (8),
            .NumPorts  (1),
            .Latency   (1),
            .SimInit   ("zeros")
          ) i_data_bank (
            .clk_i  (clk_i      ),
            .rst_ni (rst_ni     ),
            .impl_i ('0         ),
            .impl_o (/* unused */),
            .req_i  (bank_req[col][bank_sel]),
            .we_i   (bank_we[col][bank_sel]),
            .addr_i (bank_addr[col][bank_sel]),
            .wdata_i(bank_wdata[col][bank_sel]),
            .be_i   (bank_be[col][bank_sel]),
            .rdata_o(bank_rdata[col][bank_sel])
          );
        end
      end
    end else begin : gen_unfolded_data_banks
      // Unfolded banks: each SRAM stores a full cacheline per way/bank factor.
      for (genvar bank = 0; bank < NumDataBankPerWayGrouped; bank++) begin : gen_l1_data_banks
        for (genvar way = 0; way < L1AssoPerCtrl; way++) begin : gen_way_banks
          logic                  bank_req;
          logic                  bank_we;
          tcdm_bank_addr_t       bank_addr;
          logic [BankDataWidth-1:0] bank_wdata;
          logic [BankByteCount-1:0] bank_be;
          logic [BankDataWidth-1:0] bank_rdata;

          assign bank_req =
              |l1_data_bank_req[cb][way*NumDataBankPerWay + bank*WordsPerPart +: WordsPerPart];
          assign bank_we  =
              |l1_data_bank_we [cb][way*NumDataBankPerWay + bank*WordsPerPart +: WordsPerPart];
          assign bank_addr = l1_data_bank_addr[cb][way*NumDataBankPerWay + bank*WordsPerPart];

          for (genvar g = 0; g < WordsPerPart; g++) begin : gen_group_words
            localparam int unsigned FlatIdx = way * NumDataBankPerWay + bank * WordsPerPart + g;
            assign bank_wdata[g*DataWidth +: DataWidth] = l1_data_bank_wdata[cb][FlatIdx];
            assign bank_be[g*(DataWidth/8) +: (DataWidth/8)] = l1_data_bank_be[cb][FlatIdx];
            assign l1_data_bank_rdata[cb][FlatIdx] = bank_rdata[g*DataWidth +: DataWidth];
            assign l1_data_bank_gnt[cb][FlatIdx] = 1'b1;
          end

          tc_sram_impl #(
            .NumWords  (L1CacheWayEntry/L1BankFactor),
            .DataWidth (BankDataWidth),
            .ByteWidth (8),
            .NumPorts  (1),
            .Latency   (1),
            .SimInit   ("zeros")
          ) i_data_bank (
            .clk_i  (clk_i      ),
            .rst_ni (rst_ni     ),
            .impl_i ('0         ),
            .impl_o (/* unused */),
            .req_i  (bank_req   ),
            .we_i   (bank_we    ),
            .addr_i (bank_addr  ),
            .wdata_i(bank_wdata ),
            .be_i   (bank_be    ),
            .rdata_o(bank_rdata )
          );
        end
      end
    end
  end

  hive_req_t [NrHarts-1:0] hive_req;
  hive_rsp_t [NrHarts-1:0] hive_rsp;

  for (genvar i = 0; i < NumCC; i++) begin : gen_cc
    localparam int unsigned TcdmPorts     = get_tcdm_ports(i);
    localparam int unsigned TcdmPortsOffs = get_tcdm_port_offs(i);
    // First hart index served by this CC slot (the only one if
    // NumScalarPerCC==1; cachepool_cc_dual below wires up HartIdx+1 too).
    localparam int unsigned HartIdx       = i * NumScalarPerCC;

    interrupts_t irq0;

    sync #(.STAGES (2))
    i_sync_debug0 (.clk_i, .rst_ni, .serial_i (debug_req_i), .serial_o (irq0.debug));
    sync #(.STAGES (2))
    i_sync_meip0 (.clk_i, .rst_ni, .serial_i (meip_i), .serial_o (irq0.meip));
    sync #(.STAGES (2))
    i_sync_mtip0 (.clk_i, .rst_ni, .serial_i (mtip_i), .serial_o (irq0.mtip));
    sync #(.STAGES (2))
    i_sync_msip0 (.clk_i, .rst_ni, .serial_i (msip_i), .serial_o (irq0.msip));
    assign irq0.mcip = 1'b0;

    tcdm_req_t [TcdmPorts-1:0] tcdm_req_wo_user;

    logic [31:0] hart_id0;
    assign hart_id0 = hart_base_id_i + HartIdx;

    if (NumScalarPerCC == 1) begin : gen_single
      cachepool_cc #(
        .BootAddr                (BootAddr                   ),
        .UartAddr                (UartAddr                   ),
        .RVE                     (1'b0                       ),
        .RVF                     (RVF                        ),
        .RVD                     (RVD                        ),
        .RVV                     (RVV                        ),
        .AddrWidth               (AxiAddrWidth               ),
        .DataWidth               (NarrowDataWidth            ),
        .UserWidth               (AxiUserWidth               ),
        .SnitchPMACfg            (SnitchPMACfg               ),
        .dreq_t                  (reqrsp_req_t               ),
        .drsp_t                  (reqrsp_rsp_t               ),
        .dreq_chan_t             (reqrsp_req_chan_t          ),
        .drsp_chan_t             (reqrsp_rsp_chan_t          ),
        .tcdm_req_t              (tcdm_req_t                 ),
        .tcdm_user_t             (tcdm_user_t                ),
        .tcdm_req_chan_t         (tcdm_req_chan_t            ),
        .tcdm_rsp_t              (tcdm_rsp_t                 ),
        .tcdm_rsp_chan_t         (tcdm_rsp_chan_t            ),
        .axi_req_t               (axi_mst_tile_wide_req_t    ),
        .axi_ar_chan_t           (axi_mst_tile_wide_ar_chan_t),
        .axi_aw_chan_t           (axi_mst_tile_wide_aw_chan_t),
        .axi_rsp_t               (axi_mst_tile_wide_resp_t   ),
        .hive_req_t              (hive_req_t                 ),
        .hive_rsp_t              (hive_rsp_t                 ),
        .acc_issue_req_t         (acc_issue_req_t            ),
        .acc_req_mode_t          (acc_req_mode_t             ),
        .acc_issue_rsp_t         (acc_issue_rsp_t            ),
        .acc_rsp_t               (acc_rsp_t                  ),
        .XDivSqrt                (1'b0                       ),
        .XF16                    (1'b1                       ),
        .XF16ALT                 (1'b0                       ),
        .XF8                     (1'b1                       ),
        .XF8ALT                  (1'b0                       ),
        .IsoCrossing             (1'b0                       ),
        .NumIntOutstandingLoads  (NumIntOutstandingLoads     ),
        .NumIntOutstandingMem    (NumIntOutstandingMem       ),
        .NumSpatzOutstandingLoads(NumSpatzOutstandingLoads   ),
        .FPUImplementation       (FPUImplementation          ),
        .SpmStackDepth           (SpmStackDepth              ),
        .RegisterOffloadRsp      (RegisterOffloadRsp         ),
        .RegisterOffloadReq      (RegisterOffloadReq         ),
        .RegisterCoreReq         (RegisterCoreReq            ),
        .RegisterCoreRsp         (RegisterCoreRsp            ),
        .NumSpatzFPUs            (NumSpatzFPUs               ),
        .NumSpatzIPUs            (NumSpatzIPUs               ),
        .TCDMAddrWidth           (SPMAddrWidth               )
      ) i_cachepool_cc (
        .clk_i            (clk_i                                      ),
        .rst_ni           (rst_ni                                     ),
        .testmode_i       (1'b0                                       ),
        .hart_id_i        (hart_id0                                   ),
        .hive_req_o       (hive_req[HartIdx]                          ),
        .hive_rsp_i       (hive_rsp[HartIdx]                          ),
        .irq_i            (irq0                                       ),
        .data_req_o       (core_req[HartIdx]                          ),
        .data_rsp_i       (core_rsp[HartIdx]                          ),
        .tcdm_req_o       (tcdm_req_wo_user                           ),
        .tcdm_rsp_i       (tcdm_rsp[TcdmPortsOffs +: TcdmPorts]       ),
        .tcdm_rsp_ready_o (tcdm_rsp_ready[TcdmPortsOffs +: TcdmPorts] ),
        .core_events_o    (/* unused */                               ),
        .tcdm_addr_base_i (tcdm_start_address                         )
      );
    end else if (NumScalarPerCC == 2) begin : gen_dual
      // Second hart's own interrupt sync + irq assembly (mirrors hart 0's above).
      interrupts_t irq1;

      sync #(.STAGES (2))
      i_sync_debug1 (.clk_i, .rst_ni, .serial_i (debug_req_i), .serial_o (irq1.debug));
      sync #(.STAGES (2))
      i_sync_meip1 (.clk_i, .rst_ni, .serial_i (meip_i), .serial_o (irq1.meip));
      sync #(.STAGES (2))
      i_sync_mtip1 (.clk_i, .rst_ni, .serial_i (mtip_i), .serial_o (irq1.mtip));
      sync #(.STAGES (2))
      i_sync_msip1 (.clk_i, .rst_ni, .serial_i (msip_i), .serial_o (irq1.msip));
      assign irq1.mcip = 1'b0;

      interrupts_t [1:0] irq_pair;
      assign irq_pair[0] = irq0;
      assign irq_pair[1] = irq1;

      logic [1:0][31:0] hart_id_pair;
      assign hart_id_pair[0] = hart_id0;
      assign hart_id_pair[1] = hart_base_id_i + HartIdx + 1;

      cachepool_cc_dual #(
        .AddrWidth               (AxiAddrWidth               ),
        .DataWidth               (NarrowDataWidth            ),
        .UserWidth               (AxiUserWidth               ),
        .SpmStackDepth           (SpmStackDepth              ),
        .dreq_t                  (reqrsp_req_t               ),
        .drsp_t                  (reqrsp_rsp_t               ),
        .dreq_chan_t             (reqrsp_req_chan_t          ),
        .drsp_chan_t             (reqrsp_rsp_chan_t          ),
        .tcdm_req_t              (tcdm_req_t                 ),
        .tcdm_user_t             (tcdm_user_t                ),
        .tcdm_req_chan_t         (tcdm_req_chan_t            ),
        .tcdm_rsp_t              (tcdm_rsp_t                 ),
        .tcdm_rsp_chan_t         (tcdm_rsp_chan_t            ),
        .TCDMAddrWidth           (SPMAddrWidth               ),
        .hive_req_t              (hive_req_t                 ),
        .hive_rsp_t              (hive_rsp_t                 ),
        .acc_issue_req_t         (acc_issue_req_t            ),
        .acc_req_mode_t          (acc_req_mode_t             ),
        .acc_issue_rsp_t         (acc_issue_rsp_t            ),
        .acc_rsp_t               (acc_rsp_t                  ),
        .FPUImplementation       (FPUImplementation          ),
        .BootAddr                (BootAddr                   ),
        .UartAddr                (UartAddr                   ),
        .RVE                     (1'b0                       ),
        .RVF                     (RVF                        ),
        .RVD                     (RVD                        ),
        .XDivSqrt                (1'b0                       ),
        .XF8                     (1'b1                       ),
        .XF16                    (1'b1                       ),
        .XF16ALT                 (1'b0                       ),
        .XF8ALT                  (1'b0                       ),
        .NumIntOutstandingLoads  (NumIntOutstandingLoads     ),
        .NumIntOutstandingMem    (NumIntOutstandingMem       ),
        .NumSpatzOutstandingLoads(NumSpatzOutstandingLoads   ),
        .RVV                     (RVV                        ),
        .NumSpatzFPUs            (NumSpatzFPUs               ),
        .NumSpatzIPUs            (NumSpatzIPUs               ),
        .IsoCrossing             (1'b0                       ),
        .RegisterOffloadRsp      (RegisterOffloadRsp         ),
        .RegisterOffloadReq      (RegisterOffloadReq         ),
        .RegisterCoreReq         (RegisterCoreReq            ),
        .RegisterCoreRsp         (RegisterCoreRsp            ),
        .SnitchPMACfg            (SnitchPMACfg               )
      ) i_cachepool_cc_dual (
        .clk_i            (clk_i                                      ),
        .rst_ni           (rst_ni                                     ),
        .testmode_i       (1'b0                                       ),
        .hart_id_i        (hart_id_pair                               ),
        .irq_i            (irq_pair                                   ),
        .hive_req_o       (hive_req[HartIdx +: 2]                     ),
        .hive_rsp_i       (hive_rsp[HartIdx +: 2]                     ),
        .data_req_o       (core_req[HartIdx +: 2]                     ),
        .data_rsp_i       (core_rsp[HartIdx +: 2]                     ),
        .tcdm_req_o       (tcdm_req_wo_user                           ),
        .tcdm_rsp_i       (tcdm_rsp[TcdmPortsOffs +: TcdmPorts]       ),
        .tcdm_rsp_ready_o (tcdm_rsp_ready[TcdmPortsOffs +: TcdmPorts] ),
        .tcdm_addr_base_i (tcdm_start_address                         ),
        .cluster_periph_start_address_i (cluster_periph_start_address),
        .owner_id_o       (/* debug only, unused */                   )
      );
    end else begin : gen_unsupported
      `ASSERT_INIT(NumScalarPerCCSupported, 1'b0,
        "cachepool_tile: NumScalarPerCC configuration not supported (only 1 or 2)")
    end

    for (genvar j = 0; j < TcdmPorts; j++) begin : gen_tcdm_user
      always_comb begin
        tcdm_req[TcdmPortsOffs+j].q              = tcdm_req_wo_user[j].q;
        tcdm_req[TcdmPortsOffs+j].q.user.core_id = i[CoreIDWidth-1:0];
        tcdm_req[TcdmPortsOffs+j].q_valid        = tcdm_req_wo_user[j].q_valid;
      end
    end
  end

  // ----------------
  // Instruction Cache
  // ----------------

  addr_t [NrHarts-1:0]       inst_addr;
  logic  [NrHarts-1:0]       inst_cacheable;
  logic  [NrHarts-1:0][31:0] inst_data;
  logic  [NrHarts-1:0]       inst_valid;
  logic  [NrHarts-1:0]       inst_ready;
  logic  [NrHarts-1:0]       inst_error;
  logic  [NrHarts-1:0]       flush_valid;
  logic  [NrHarts-1:0]       flush_ready;

  for (genvar i = 0; i < NrHarts; i++) begin : gen_unpack_icache
    assign inst_addr[i]      = hive_req[i].inst_addr;
    assign inst_cacheable[i] = hive_req[i].inst_cacheable;
    assign inst_valid[i]     = hive_req[i].inst_valid;
    assign flush_valid[i]    = hive_req[i].flush_i_valid;
    assign hive_rsp[i]       = '{
      inst_data    : inst_data[i],
      inst_ready   : inst_ready[i],
      inst_error   : inst_error[i],
      flush_i_ready: flush_ready[i],
      default      : '0
    };
  end

  snitch_icache #(
    .NR_FETCH_PORTS     ( NrHarts                                            ),
    .L0_LINE_COUNT      ( 8                                                  ),
    .LINE_WIDTH         ( ICacheLineWidth                                    ),
    .LINE_COUNT         ( ICacheLineCount                                    ),
    .WAY_COUNT          ( ICacheSets                                         ),
    .FETCH_AW           ( AxiAddrWidth                                       ),
    .FETCH_DW           ( 32                                                 ),
    .FILL_AW            ( AxiAddrWidth                                       ),
    .FILL_DW            ( AxiDataWidth                                       ),
    .EARLY_LATCH        ( 0                                                  ),
    .L0_EARLY_TAG_WIDTH ( snitch_pkg::PAGE_SHIFT - $clog2(ICacheLineWidth/8) ),
    .ISO_CROSSING       ( 1'b1                                               ),
    .axi_req_t          ( axi_mst_tile_wide_req_t                            ),
    .axi_rsp_t          ( axi_mst_tile_wide_resp_t                           ),
    .sram_cfg_data_t    ( impl_in_t                                          ),
    .sram_cfg_tag_t     ( impl_in_t                                          )
  ) i_snitch_icache (
    .clk_i                ( clk_i                    ),
    .clk_d2_i             ( clk_i                    ),
    .rst_ni               ( rst_ni                   ),
    .enable_prefetching_i ( icache_prefetch_enable_i ),
    .enable_branch_pred_i ( '0                       ),
    .icache_l0_events_o   (                          ),
    .icache_l1_events_o   (                          ),
    .flush_valid_i        ( flush_valid              ),
    .flush_ready_o        ( flush_ready              ),
    .inst_addr_i          ( inst_addr                ),
    .inst_cacheable_i     ( inst_cacheable           ),
    .inst_data_o          ( inst_data                ),
    .inst_valid_i         ( inst_valid               ),
    .inst_ready_o         ( inst_ready               ),
    .inst_error_o         ( inst_error               ),
    .sram_cfg_tag_i       ( '0                       ),
    .sram_cfg_data_i      ( '0                       ),
    .sram_cfg_out_data_o  (),
    .sram_cfg_out_tag_o   (),
    .axi_req_o            ( icache_axi_req ),
    .axi_rsp_i            ( icache_axi_rsp )
  );

  // --------
  // Cores SoC
  // --------

  // First-level barrier for CachePool system
  cachepool_tile_barrier #(
    .AddrWidth    (AxiAddrWidth   ),
    .NrPorts      (NrHarts        ),
    .LocalTileIdx (TileIdxInGroup ),
    .dreq_t       (reqrsp_req_t   ),
    .drsp_t       (reqrsp_rsp_t   ),
    .user_t       (tcdm_user_t    )
  ) i_cachepool_tile_barrier (
    .clk_i                          (clk_i                       ),
    .rst_ni                         (rst_ni                      ),
    .in_req_i                       (core_req                    ),
    .in_rsp_o                       (core_rsp                    ),
    .out_req_o                      (filtered_core_req           ),
    .out_rsp_i                      (filtered_core_rsp           ),
    .barrier_o                      (barrier_o                   ),
    .barrier_req_o                  (barrier_req_o               ),
    .barrier_rsp_i                  (barrier_rsp_i               ),
    .cluster_periph_start_address_i (cluster_periph_start_address)
  );

  // Peripheral accesses of all harts merge into one narrow port. Every request carries its hart
  // index so the response is routed back by user.hart_id; the harts accept out-of-order
  // responses by user.req_id, so no ordering is kept here.
  typedef logic [cf_math_pkg::idx_width(NrHarts)-1:0] periph_hart_sel_t;

  peri_narrow_req_chan_t [NrHarts-1:0] periph_hart_req;
  logic                  [NrHarts-1:0] periph_hart_req_valid, periph_hart_req_ready;
  peri_narrow_rsp_chan_t [NrHarts-1:0] periph_hart_rsp;
  logic                  [NrHarts-1:0] periph_hart_rsp_valid, periph_hart_rsp_ready;
  periph_hart_sel_t                    periph_rsp_sel;

  for (genvar i = 0; i < NrHarts; i++) begin : gen_periph_hart
    always_comb begin
      periph_hart_req[i]              = '0;
      periph_hart_req[i].addr         = filtered_core_req[i].q.addr;
      periph_hart_req[i].write        = filtered_core_req[i].q.write;
      periph_hart_req[i].amo          = filtered_core_req[i].q.amo;
      periph_hart_req[i].data         = filtered_core_req[i].q.data;
      periph_hart_req[i].strb         = filtered_core_req[i].q.strb;
      periph_hart_req[i].size         = filtered_core_req[i].q.size;
      periph_hart_req[i].user.hart_id = i;
      periph_hart_req[i].user.is_fpu  = filtered_core_req[i].q.user.is_fpu;
      periph_hart_req[i].user.req_id  = filtered_core_req[i].q.user.req_id;

      filtered_core_rsp[i]               = '0;
      filtered_core_rsp[i].q_ready       = periph_hart_req_ready[i];
      filtered_core_rsp[i].p.data        = periph_hart_rsp[i].data;
      filtered_core_rsp[i].p.error       = periph_hart_rsp[i].error;
      filtered_core_rsp[i].p.write       = periph_hart_rsp[i].write;
      filtered_core_rsp[i].p.user.is_fpu = periph_hart_rsp[i].user.is_fpu;
      filtered_core_rsp[i].p.user.req_id = periph_hart_rsp[i].user.req_id;
      filtered_core_rsp[i].p_valid       = periph_hart_rsp_valid[i];
    end
    assign periph_hart_req_valid[i] = filtered_core_req[i].q_valid;
    assign periph_hart_rsp_ready[i] = filtered_core_req[i].p_ready;
  end

  assign periph_rsp_sel = periph_rsp_i.p.user.hart_id;

  reqrsp_xbar #(
    .NumInp          ( NrHarts                ),
    .NumOut          ( 1                      ),
    .PipeReg         ( 1'b0                   ),
    .tcdm_req_chan_t ( peri_narrow_req_chan_t ),
    .tcdm_rsp_chan_t ( peri_narrow_rsp_chan_t ),
    .mst_sel_t       ( periph_hart_sel_t      )
  ) i_periph_xbar (
    .clk_i           ( clk_i                  ),
    .rst_ni          ( rst_ni                 ),
    .slv_req_i       ( periph_hart_req        ),
    .slv_rr_i        ( '0                     ),
    .slv_req_valid_i ( periph_hart_req_valid  ),
    .slv_req_ready_o ( periph_hart_req_ready  ),
    .slv_rsp_o       ( periph_hart_rsp        ),
    .slv_rsp_valid_o ( periph_hart_rsp_valid  ),
    .slv_rsp_ready_i ( periph_hart_rsp_ready  ),
    .slv_sel_i       ( '0                     ),
    .slv_selected_o  ( /* unused */           ),
    .mst_req_o       ( periph_req_o.q         ),
    .mst_req_valid_o ( periph_req_o.q_valid   ),
    .mst_req_ready_i ( periph_rsp_i.q_ready   ),
    .mst_rsp_i       ( periph_rsp_i.p         ),
    .mst_rr_i        ( '0                     ),
    .mst_rsp_valid_i ( periph_rsp_i.p_valid   ),
    .mst_rsp_ready_o ( periph_req_o.p_ready   ),
    .mst_sel_i       ( periph_rsp_sel         )
  );

  `ASSERT_INIT(CheckPeriphHartWidth, NrHarts == NumHartsTile,
      "cachepool_tile: hart count does not match cachepool_pkg::NumHartsTile")

  // -------------
  // Sanity Checks
  // -------------
  `ASSERT_INIT(CheckFoldWayGroup, (EffectiveFoldWayGroup > 0) &&
    ((L1AssoPerCtrl % EffectiveFoldWayGroup) == 0));
  `ASSERT_INIT(CheckLineSplit, (NumWordPerLine % PartSplit) == 0);
  // Check that the cluster base address aligns to the TCDMSize.
  // While the L1 bypass is on, its range starts inside DRAM (only DRAM converters handle it)
  `ASSERT(L1BypassStartInDram, L1BypassEn && l1d_bypass_i |->
          ((private_start_addr_i >= DramAddr) && (private_start_addr_i < DramAddr + DramSize)))
  `ASSERT(ClusterBaseAddrAlign, ((TCDMSize - 1) & cluster_base_addr_i) == 0)


endmodule
