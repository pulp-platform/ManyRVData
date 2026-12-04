// Copyright 2025 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Author: Diyou Shen <dishen@iis.ee.ethz.ch>

package cachepool_pkg;
  import fpnew_pkg::*;
  import cf_math_pkg::idx_width;

  /*********************
   *  COMMON INCLUDES  *
   *********************/
  `include "axi/assign.svh"
  `include "axi/typedef.svh"
  `include "reqrsp_interface/assign.svh"
  `include "reqrsp_interface/typedef.svh"
  `include "tcdm_interface/assign.svh"
  `include "tcdm_interface/typedef.svh"

  /**************************************************************
   *  PARAMETERS
   *  Order: Core -> Tile -> Group -> Cluster -> TB/L2
   **************************************************************/

  //////////////////
  //   GLOBAL HW  //
  //////////////////
  // Core Complex slot count (one Spatz per slot, shared by NumScalarPerCC harts).
  localparam int unsigned NumCC           = `ifdef NUM_CORES  `NUM_CORES  `else 0 `endif;
  localparam int unsigned NumTiles        = `ifdef NUM_TILES  `NUM_TILES  `else 0 `endif;
  // TODO: not yet passed in through config, hardcode to 1
  localparam int unsigned NumGroups       = `ifdef NUM_GROUPS `NUM_GROUPS `else 1 `endif;
  localparam int unsigned NumL2Channel    = `ifdef L2_CHANNEL `L2_CHANNEL `else 0 `endif;
  // Independent hardware barrier round trackers per tile/group/cluster.
  localparam int unsigned NumBarrierSlots = `ifdef NUM_BARRIER_SLOTS `NUM_BARRIER_SLOTS `else 2 `endif;

  ///////////////////
  //  CORE CONFIG  //
  ///////////////////
  localparam int unsigned SpatzDataWidth  = `ifdef DATA_WIDTH `DATA_WIDTH `else 0 `endif;
  localparam int unsigned BeWidth         = SpatzDataWidth / 8;
  localparam int unsigned ByteOffset      = $clog2(BeWidth);

  localparam int unsigned NFpu = `ifdef SPATZ_NUM_FPU `SPATZ_NUM_FPU `else 0 `endif;
  localparam int unsigned NIpu = `ifdef SPATZ_NUM_IPU `SPATZ_NUM_IPU `else 1 `endif;

  // Snitch scalar cores sharing one Spatz per CC (1 = cachepool_cc, 2 = cachepool_cc_dual).
  // Whole-build choice, not per-tile; default 1 until config.mk wires a real value through.
  localparam int unsigned NumScalarPerCC = `ifdef NUM_SCALAR_PER_CC `NUM_SCALAR_PER_CC `else 1 `endif;

  // Dual-thread Spatz in cachepool_cc_dual: the VRF is split between the two harts while the
  // Spatz lock is free
  localparam bit SpatzDualThread = `ifdef SPATZ_DUAL_THREAD `SPATZ_DUAL_THREAD `else 0 `endif;

  // Depth of each hart's offload request FIFO (cachepool_acc_cut)
  localparam int unsigned SpatzOffloadDepth = `ifdef SPATZ_OFFLOAD_DEPTH `SPATZ_OFFLOAD_DEPTH `else 2 `endif;

  // Free-mode thread picker of a dual-thread Spatz (acc_mux), `spatz_picker` in the config
  typedef enum int unsigned {
    PickerRoundRobin = 0,
    PickerWeighted   = 1,
    PickerUnitAware  = 2
  } spatz_picker_e;

  localparam spatz_picker_e SpatzPicker =
    spatz_picker_e'(`ifdef SPATZ_PICKER `SPATZ_PICKER `else PickerRoundRobin `endif);
  // Weighted round-robin: grants per turn of thread 0 / 1
  localparam int unsigned SpatzWrrWeight0 = `ifdef SPATZ_WRR_WEIGHT0 `SPATZ_WRR_WEIGHT0 `else 1 `endif;
  localparam int unsigned SpatzWrrWeight1 = `ifdef SPATZ_WRR_WEIGHT1 `SPATZ_WRR_WEIGHT1 `else 1 `endif;

  // Total hart count (NumCC CC-slots x NumScalarPerCC harts each) -- use for
  // per-hart addressing; use NumCC for CC/Spatz-slot units (tile/group size).
  localparam int unsigned NumCores = NumCC * NumScalarPerCC;

  localparam int unsigned NumIntOutstandingLoads   = `ifdef SNITCH_MAX_TRANS `SNITCH_MAX_TRANS `else 0 `endif;
  localparam int unsigned NumIntOutstandingMem     = `ifdef SNITCH_MAX_TRANS `SNITCH_MAX_TRANS `else 0 `endif;
  localparam int unsigned NumSpatzOutstandingLoads = `ifdef SPATZ_MAX_TRANS  `SPATZ_MAX_TRANS `else 0 `endif;

  localparam int unsigned NumAxiMaxTrans           = 64;

  ///////////////////
  //  TILE CONFIG  //
  ///////////////////
  // How many cores for each tile?
  localparam int unsigned NumCoresTile        = NumCC / NumTiles;
  // Harts per tile (NumScalarPerCC harts share one CC)
  localparam int unsigned NumHartsTile        = NumCoresTile * NumScalarPerCC;

  // Intra-group remote ports per core (to other tiles in the same group).
  localparam int unsigned NumLGPortCore   = `ifdef LG_PORT_PER_CORE `LG_PORT_PER_CORE `else 0 `endif;

  // How many cores within a tile? This is used to select the ports within a tile.
  localparam int unsigned LogNumCoresTile     = $clog2(NumCoresTile);

  // Spatz vector-FU ports (shared, one CC-slot's worth) + one dedicated scalar
  // port per hart sharing that Spatz.
  localparam int unsigned NrTCDMPortsPerCore  = (NFpu > NIpu ? NFpu : NIpu) + NumScalarPerCC;

  // Intra-group remote ports per tile, in total.
  localparam int unsigned NumLGPortTile   = NumLGPortCore * NrTCDMPortsPerCore;

  ////////////////////
  //  GROUP CONFIG  //
  ////////////////////
  // How many tiles for each group?
  localparam int unsigned NumTilesPerGroup       = NumTiles / NumGroups;

  // How many cores for each group?
  localparam int unsigned NumCoreGroup           = NumCC / NumGroups;

  // How many remote group ports for each tile?
  localparam int unsigned NumRemoteGroupPortCore = `ifdef RG_PORT_PER_CORE `RG_PORT_PER_CORE `else 0 `endif;

  // Number of inter-group NoC router channels per tile (x in the 5-to-x concentration xbar).
  localparam int unsigned NumNoCPortsPerTile = `ifdef NOC_PORT_PER_TILE `NOC_PORT_PER_TILE `else 1 `endif;

  // Group mesh dimensions. NumGroupsY is derived; NumGroupsX must be set via config.
  localparam int unsigned NumGroupsX = `ifdef NUM_GROUPS_X `NUM_GROUPS_X `else 1 `endif;
  localparam int unsigned NumGroupsY = NumGroups / NumGroupsX;


  ////////////////////
  //  CLUSTER HW    //
  ////////////////////
  localparam int unsigned TCDMDepth       = 256;
  localparam int unsigned L1Depth         = `ifdef L1D_DEPTH `L1D_DEPTH `else 0 `endif;

  localparam int unsigned ICacheLineWidth = 128;
  localparam int unsigned ICacheLineCount = 128;
  localparam int unsigned ICacheSets      = 4;

  // Group-level L2 ICache (shared read-only cache, primarily for coalescing)
  localparam int unsigned L2ICacheLineWidth = 512;
  localparam int unsigned L2ICacheSets      = 4;
  localparam int unsigned L2ICacheSizeByte  = 16384;
  localparam int unsigned L2ICacheLineCount = L2ICacheSizeByte / (L2ICacheSets * L2ICacheLineWidth / 8);

  // Be careful on unsigned long int passed in from configuration.
  // Currently use fixed values.
  localparam int unsigned TCDMStartAddr   = 32'hBFFF_F800;
  localparam int unsigned TCDMSize        = 32'h800;

  // The short address for SPM
  localparam int unsigned SPMAddrWidth    = $clog2(TCDMSize);

  localparam int unsigned PeriStartAddr   = 32'hC000_0000;
  localparam int unsigned BootAddr        = 32'h1000;
  // Bootrom word width, equal to the L2 refill width (checked in cachepool_cluster)
  localparam int unsigned BootromDataWidth = `ifdef BOOTROM_DATA_WIDTH `BOOTROM_DATA_WIDTH `else 0 `endif;
  // Bootrom address window
  localparam int unsigned BootromSize     = 32'h1_0000;

  // UART Configuration
  localparam int unsigned UartAddr        = 32'hC001_0000;

  // Group-level configuration registers: group g owns the block at GroupCfgBase + g * GroupCfgStride.
  // Only the cluster peripheral writes them, over the L2 mesh; cores never access them.
  localparam logic [31:0] GroupCfgBase    = `ifdef GROUP_CFG_BASE 32'd `GROUP_CFG_BASE `else 32'hD000_0000 `endif;
  localparam int unsigned GroupCfgStride  = `ifdef GROUP_CFG_STRIDE `GROUP_CFG_STRIDE `else 32'h100 `endif;

  // Reset values shared by the cluster peripheral and the group-level configuration registers.
  localparam int unsigned L1dXbarOffsetRst  = `ifdef L1D_XBAR_OFFSET_RST `L1D_XBAR_OFFSET_RST `else 14 `endif;
  localparam int unsigned L1dPrivateRst     = `ifdef L1D_PRIVATE_RST `L1D_PRIVATE_RST `else 0 `endif;
  localparam logic [31:0] L1dPrivateAddrRst = `ifdef L1D_PRIVATE_ADDR_RST 32'd `L1D_PRIVATE_ADDR_RST `else 32'hA000_0000 `endif;
  localparam bit          ICachePrefetchRst = `ifdef ICACHE_PREFETCH_RST `ICACHE_PREFETCH_RST `else 1'b1 `endif;

  ///////////////////////
  //  CACHEPOOL L1 CFG  //
  ///////////////////////

  // Stack: 128*32/8 = 512 Byte per core
  localparam int unsigned SpmStackDepth       = `ifdef STACK_HW_DEPTH `STACK_HW_DEPTH `else 0 `endif;
  localparam int unsigned SpmStackSize        = `ifdef STACK_HW_SIZE `STACK_HW_SIZE `else 0 `endif;

  // Total Stack Size in Byte (shared in main memory + SpmStack)
  localparam int unsigned TotStackDepth       = `ifdef STACK_TOT_DEPTH `STACK_TOT_DEPTH `else 0 `endif;
  localparam int unsigned TotStackSize        = `ifdef STACK_TOT_SIZE `STACK_TOT_SIZE `else 0 `endif;

  // Address width of cache
  localparam int unsigned L1AddrWidth         = `ifdef ADDR_WIDTH `ADDR_WIDTH `else 0 `endif;
  // Cache line width
  localparam int unsigned L1LineWidth         = `ifdef L1D_CACHELINE_WIDTH `L1D_CACHELINE_WIDTH `else 0 `endif;
  // Coalescer window
  localparam int unsigned L1CoalFactor        = `ifdef L1D_COAL_WINDOW `L1D_COAL_WINDOW `else 0 `endif;
  // Number of ways per cache controller
  localparam int unsigned L1AssoPerCtrl       = `ifdef L1D_NUM_WAY `L1D_NUM_WAY `else 0 `endif;
  // Pseudo dual bank
  localparam int unsigned L1BankFactor        = 2;
  // Data width of tag bank
  localparam int unsigned L1TagDataWidth      = `ifdef L1D_TAG_DATA_WIDTH `L1D_TAG_DATA_WIDTH `else 0 `endif;
  // Number of L1 Banks per Tile
  localparam int unsigned NumBank             = `ifdef L1D_NUM_BANKS `L1D_NUM_BANKS `else 0 `endif;

  // NOTE: these are used by AXI/L2 as well, keep here but ordered as "cluster-level cache topology"
  localparam int unsigned NumL1CacheCtrl      = NumCC;
  localparam int unsigned NumL1CtrlTile       = NumL1CacheCtrl / NumTiles;
  // L1D_PRIVATE layout: PARTITION holds 0..NumL1CtrlTile, GROUP_FOLD sits
  // immediately above, so both move with the controller count.
  localparam int unsigned L1PrivPartWidth     = $clog2(NumL1CtrlTile) + 1;
  localparam int unsigned L1PrivFoldBit       = L1PrivPartWidth;
  localparam int unsigned L1PrivWidth         = L1PrivFoldBit + 1;

  // Number of data banks assigned to each cache controller
  localparam int unsigned NumDataBankPerCtrl  = (L1LineWidth / SpatzDataWidth) * L1AssoPerCtrl * L1BankFactor;
  // Number of tag banks assigned to each cache controller
  localparam int unsigned NumTagBankPerCtrl   = L1AssoPerCtrl * L1BankFactor;
  // Number of entries of L1 Cache (total number across multiple cache controllers)
  localparam int unsigned L1NumEntry          = NumBank * L1Depth * SpatzDataWidth / L1LineWidth;
  // Number of cache entries each cache way has
  localparam int unsigned L1CacheWayEntry     = L1NumEntry / L1AssoPerCtrl / NumL1CtrlTile;
  // Number of entries per cache controller
  localparam int unsigned L1NumEntryPerCtrl   = L1NumEntry / NumL1CtrlTile;
  // Number of cache sets each cache way has
  localparam int unsigned L1NumSet            = L1CacheWayEntry / L1BankFactor;

  // Core id width within a tile => tile ID will be calculated separatly
  localparam int unsigned CoreIDWidth         = idx_width(NumCoresTile);
  localparam int unsigned TileIDWidth         = idx_width(NumTiles);
  // Each bank inside a tile needs an unique id, plus one reserved for the iCache
  localparam int unsigned BankIDWidth         = idx_width(NumL1CtrlTile + 1);

  localparam int unsigned RefillDataWidth     = `ifdef REFILL_DATA_WIDTH `REFILL_DATA_WIDTH `else 0 `endif;
  localparam int unsigned RefillStrbWidth     = RefillDataWidth / 8;

  localparam int unsigned Burst_Enable        = (L1LineWidth > RefillDataWidth);

  //////////////////
  //  AXI CONFIG  //
  //////////////////
  // AXI requires different types after xbar/mux.
  // Keep all AXI related parameters and types together for easier management.

  /***** Basic Types and Width *****/
  // AXI Data Width
  localparam int unsigned SpatzAxiDataWidth       = `ifdef REFILL_DATA_WIDTH `REFILL_DATA_WIDTH `else 0 `endif;
  localparam int unsigned SpatzAxiStrbWidth       = SpatzAxiDataWidth / 8;
  localparam int unsigned SpatzAxiNarrowDataWidth = `ifdef DATA_WIDTH `DATA_WIDTH `else 0 `endif;
  localparam int unsigned SpatzAxiNarrowStrbWidth = SpatzAxiNarrowDataWidth / 8;
  // AXI Address Width
  localparam int unsigned SpatzAxiAddrWidth       = `ifdef ADDR_WIDTH `ADDR_WIDTH `else 0 `endif;
  // AXI User Width. The `+ $bits(floo_cachepool_noc_pkg::id_t)` term is refill_user_t.l2_src_id,
  // whose width scales with NumEndpoints (groups + HBM channels). Do not fold it into the
  // per-config axi_user_width define: that breaks silently whenever NumEndpoints changes width.
  localparam int unsigned SpatzAxiUserWidth       = `ifdef AXI_USER_WIDTH `AXI_USER_WIDTH `else 0 `endif
                                                     + $clog2(NumTiles)
                                                     + $bits(floo_cachepool_noc_pkg::id_t)
                                                     // refill_user_t.bypass
                                                     + 1;

  // -----------------------
  // AXI ID field structure
  // -----------------------
  // ClusterAxiIdWidth = [cluster_route_bits][tile_index_bits][tile_local_bits]
  // Per-tile xbar ports: NumL1CtrlTile refill + 1 iCache (peripherals are on the narrow mesh)
  localparam int unsigned NumClusterMst           = 1 + NumL1CtrlTile;
  // Bank ID constants for the refill xbar response demux
  // Layout per tile: [0..NumL1CtrlTile-1] = refill, NumL1CtrlTile = iCache
  localparam int unsigned BankIdICache             = NumL1CtrlTile;

  localparam int unsigned ClusterRouteIdWidth     = $clog2(NumClusterMst);

  /***** ID Width Topology (Tile -> Group -> Cluster) *****/
  // TileAxiIdWidth: per-tile iCache/DMA AXI ID bits ("tile_local_bits" above), bounding the
  // iCache's outstanding refills to 2^TileAxiIdWidth.
  localparam int unsigned TileAxiIdWidth          = 3;
  localparam int unsigned GroupAxiIdWidth         = TileAxiIdWidth + $clog2(NumTiles);
  localparam int unsigned ClusterAxiIdWidth       = GroupAxiIdWidth + ClusterRouteIdWidth;
  // Alias used by the Spatz-generated wrapper and testbench templates.
  localparam int unsigned SpatzAxiIdInWidth       = ClusterAxiIdWidth;

  // Tile wide xbar inputs (iCache only; peripheral bypasses the xbar)
  localparam int unsigned TileWideXbarInputs      = 1;
  localparam int unsigned TileWideXbarIdExtraBits = (TileWideXbarInputs > 1) ? $clog2(TileWideXbarInputs) : 0;

  // Tile-internal wide AXI ID width (AxiIdWidthOut of groups/tiles): TileAxiIdWidth for the
  // iCache, $clog2(NumTilesPerGroup) for the group BootROM mux, plus TileWideXbarIdExtraBits.
  localparam int unsigned GroupWideIdWidth        = TileAxiIdWidth + $clog2(NumTilesPerGroup) + TileWideXbarIdExtraBits;

  // Max outstanding transactions of the DRAM-facing reqrsp_to_axi converters, sized for the
  // aggregate refill window at one DRAM channel, deliberately decoupled from the per-core
  // NumSpatzOutstandingLoads (matches its previous *4 value).
  localparam int unsigned L2RefillMaxTrans        = 128;

  // Cluster-level AXI output ID width (chimney -> DRAM): reqrsp_to_axi generates fresh
  // $clog2(MaxTrans)-bit IDs, carried through the chimney unchanged.
  localparam int unsigned SpatzAxiIdOutWidth      = $clog2(L2RefillMaxTrans);

  // Cluster wrapper external output AXI ID width, kept separate for interface stability. Must
  // equal SpatzAxiIdOutWidth: narrower, i_out_id_remap in cachepool_cluster_wrapper would
  // reintroduce the ID-reuse collision right before DRAM.
  localparam int unsigned WrapperAxiIdOutWidth        = SpatzAxiIdOutWidth;
  // External narrow output AXI ID width for the UART port (cluster → SoC direction).
  // axi_id_remap in the wrapper compresses SpatzAxiUartIdWidth to this.
  localparam int unsigned WrapperAxiNarrowIdOutWidth  = 4;

  localparam int unsigned CsrAxiMstIdWidth        = ClusterAxiIdWidth;
  // ID width after per-master serialization (legacy, kept for barrier compatibility).
  localparam int unsigned CsrSerIdWidth           = 2;
  // CSR slave ID width: 2×2 peripheral xbar adds 1 bit to CsrSerIdWidth.
  // Both the HBM0 peripheral path (serialized) and TB axi_in path (serialized)
  // feed into the xbar at CsrSerIdWidth; output is CsrSerIdWidth + 1.
  localparam int unsigned CsrAxiSlvIdWidth        = CsrSerIdWidth + 1;

  // Narrow AXI ID width = ClusterAxiIdWidth (used for barrier types).
  localparam int unsigned SpatzAxiNarrowIdWidth   = ClusterAxiIdWidth;
  // UART ID width: same as CSR slave ID width (both are xbar master outputs).
  localparam int unsigned SpatzAxiUartIdWidth     = CsrSerIdWidth + 1;

  // BootROM is at cluster level (HBM0 peripheral path), no per-group BootROM ID width needed.

  /***** Tile Ports *****/
  // Wide AXI out (iCache L2 refill only), narrow REQRSP out (UART, CSR, BootROM), and a
  // wide input bus for SoC control (enters via the mesh).

  // Wide AXI Ports: iCache L2 output only (BootROM moved to cluster level)
  localparam int unsigned TileWideAxiPorts        = 1;


  // Wide Data Ports: 1 for each controller
  localparam int unsigned TileWideDataPorts   = NumL1CtrlTile;

  /***** Group Ports *****/
  // Wide AXI ports
  localparam int unsigned GroupWideAxiPorts   = TileWideAxiPorts * NumTiles;
  // Wide Data ports
  localparam int unsigned GroupWideDataPorts  = NumL1CtrlTile;

  // Correct selection width for remote xbar at group level
  localparam int unsigned RemoteXbarSelWidth = $clog2(NumTiles * NumLGPortCore);

  /***** Cluster Ports *****/
  // Narrow AXI in: 1 from SoC (HBM0 chimney input, upsized 32->512)
  // Narrow AXI out: 1 to UART (HBM0 chimney output -> demux -> downsizer 512->32)
  localparam int unsigned ClusterNarrowInAxiPorts  = 1;
  localparam int unsigned ClusterNarrowOutAxiPorts = 1;
  // Wide AXI ports: one per HBM channel (HBM0 is shared with peripheral demux)
  localparam int unsigned ClusterWideOutAxiPorts   = NumL2Channel;


  //////////////////
  //   L2 / DRAM  //
  //////////////////
  // L2 Memory
  localparam int unsigned L2BankWidth    = `ifdef L2_BANK_WIDTH `L2_BANK_WIDTH `else 0 `endif;
  localparam int unsigned L2BankBeWidth  = L2BankWidth / 8;

`ifndef TARGET_SYNTHESIS
  // Supported values (must match DRAMSys config names): DDR3, DDR4, LPDDR4, HBM2
  parameter string        DramType       = `ifdef DRAM_TYPE `DRAM_TYPE `else "DDR4" `endif;
  parameter  int unsigned DramBase       = 32'h8000_0000;
`endif

  // One more for UART?
  localparam int unsigned NumClusterSlv  = NumL2Channel;

  // DRAM Configuration
  localparam int unsigned DramAddr       = 32'h8000_0000;
  // 1 GiB
  localparam int unsigned DramSize       = 32'h4000_0000;
  localparam int unsigned DramPerChSize  = DramSize / NumL2Channel;

  // L1 bypass (enabled at runtime by L1D_BYPASS): the private range [L1D_ADDR, L1BypassEnd)
  // goes around the L1 cache straight to DRAM. The fixed end keeps a stack overflowing the
  // stack SPM cached. Built only where it fits a refill beat (L1BypassEn, below).
  localparam int unsigned L1BypassEnd    = TCDMStartAddr;

  // Currently set to 16 for now
  parameter int unsigned Interleave      = `ifdef L2_INTERLEAVE `L2_INTERLEAVE `else 0 `endif;

  /**************************************************************
   *  TYPES
   *  Order: Core -> Tile -> Group -> Cluster -> TB/L2
   **************************************************************/

  //////////////////
  //  CORE TYPES  //
  //////////////////
  typedef logic [$clog2(NumSpatzOutstandingLoads)-1:0]    reqid_t;

  //////////////////
  //  AXI TYPES   //
  //////////////////
  typedef logic [SpatzAxiDataWidth-1:0]         axi_wide_data_t;
  typedef logic [SpatzAxiStrbWidth-1:0]         axi_wide_strb_t;
  typedef logic [SpatzAxiNarrowDataWidth-1:0]   axi_narrow_data_t;
  typedef logic [SpatzAxiNarrowStrbWidth-1:0]   axi_narrow_strb_t;
  typedef logic [SpatzAxiAddrWidth-1:0]         axi_addr_t;
  typedef logic [SpatzAxiUserWidth-1:0]         axi_user_t;

  typedef logic [SpatzAxiIdInWidth-1:0]         axi_id_in_t;
  typedef logic [SpatzAxiIdOutWidth-1:0]        axi_id_out_t;

  typedef logic [SpatzAxiNarrowIdWidth-1:0]     axi_narrow_id_t;
  // legacy name; TODO: remove
  typedef logic [SpatzAxiNarrowIdWidth-1:0]     id_slv_t;

  typedef logic [SpatzAxiUartIdWidth-1:0]       axi_uart_id_t;

  typedef logic [CsrAxiMstIdWidth-1:0]          axi_id_csr_mst_t;
  typedef logic [CsrSerIdWidth-1:0]             axi_id_csr_ser_t;
  typedef logic [CsrAxiSlvIdWidth-1:0]          axi_id_csr_slv_t;

  typedef logic [WrapperAxiIdOutWidth-1:0]       axi_id_wrapper_out_t;
  typedef logic [WrapperAxiNarrowIdOutWidth-1:0] axi_id_wrapper_narrow_out_t;

  //////////////////
  //  TILE TYPES  //
  //////////////////
  typedef logic [TileIDWidth-1:0]               remote_tile_sel_t;

  // Tile-level wide AXI external port indices (group-facing)
  // Single port: iCache L2 output only (BootROM moved to cluster level)
  typedef enum integer {
    TileMem = 0
  } tile_wide_e;

  //////////////////////
  //  CACHE/L1 TYPES  //
  //////////////////////
  typedef logic [$clog2(L1CacheWayEntry)-1:0]             cache_ways_entry_ptr_t;
  typedef logic [$clog2(L1AssoPerCtrl)-1:0]               way_ptr_t;

  typedef logic [RefillDataWidth-1:0]                     refill_data_t;
  typedef logic [RefillStrbWidth-1:0]                     refill_strb_t;
  typedef logic [$clog2(L1LineWidth/RefillDataWidth)-1:0] burst_len_t;

  // Narrow TCDM channel (32b) for inter-tile and intra-tile connection
  typedef logic [31:0]                                    narrow_data_t;
  typedef logic [3 :0]                                    narrow_strb_t;
  typedef logic [L1AddrWidth-1:0]                         narrow_addr_t;
  typedef logic [SPMAddrWidth-1:0]                        spm_addr_t;

  // Burst port type of cachepool_cache_ctrl (refill_burst_o); not carried on the refill path.
  typedef struct packed {
    logic        is_burst;
    burst_len_t  burst_len;
  } burst_req_t;

  // style-waive: COMMENT_BLOCK: instruction encoding table
  // Cache flush/invalidation instruction issued by the group configuration register.
  // insn encoding:
  //   2'b00 : flush private banks only
  //   2'b01 : flush shared  banks only
  //   2'b10 : flush all banks
  //   2'b11 : invalidate (init) all banks
  // tile_sel: one-hot mask over the tiles of the group. For insn != 2'b00 the
  //           cluster peripheral sets tile_sel to '1 (all tiles) for consistency.
  typedef struct packed {
    logic [1:0]                  insn;
    logic [NumTilesPerGroup-1:0] tile_sel;
  } cache_insn_t;

  // Bit position of the address selecting the cache bank (cache xbar offset).
  typedef logic [$clog2(SpatzAxiAddrWidth)-1:0] xbar_offset_t;

  // Committed L1D/xbar configuration, identical in every group.
  typedef struct packed {
    logic [L1PrivWidth-1:0] l1d_private;
    axi_addr_t              private_addr;
    xbar_offset_t           xbar_offset;
    logic                   prefetch_en;
    // L1 bypass of the private range (see L1BypassEnd)
    logic                   bypass_en;
  } l1d_cfg_t;

  localparam l1d_cfg_t L1dCfgRst = '{
    l1d_private:  L1dPrivateRst,
    private_addr: L1dPrivateAddrRst,
    xbar_offset:  L1dXbarOffsetRst,
    prefetch_en:  ICachePrefetchRst,
    bypass_en:    1'b0
  };

  // Registers of a group-level configuration register block, one 32-bit word each at
  // GroupCfgBase + g * GroupCfgStride + 4 * index. Every write carries one register.
  typedef enum logic [2:0] {
    GroupCfgXbarOffset = 3'd0,
    GroupCfgL1dPrivate = 3'd1,
    GroupCfgL1dAddr    = 3'd2,
    GroupCfgPrefetch   = 3'd3,
    GroupCfgL1dInsn    = 3'd4,
    GroupCfgL1dBypass  = 3'd5
  } group_cfg_reg_e;

  typedef struct packed {
    logic                  for_write_pend;
    cache_ways_entry_ptr_t depth;
    way_ptr_t              way;
  } cache_info_t;

  typedef struct packed {
    logic [CoreIDWidth-1:0] core_id;
    logic [TileIDWidth-1:0] tile_id;
    logic                   is_amo;
    reqid_t                 req_id;
    logic                   is_fpu;
    /// SC flag and outcome, set by the AMO unit at issue and echoed back with the response.
    logic                   is_sc;
    logic                   sc_fail;
  } tcdm_user_t;

  // Width of the cache controller xbar info (coalescer_xbar_info_union_t in cachepool_cache_ctrl),
  // which an L1 bypass transaction carries in the refill data and in the DRAM AXI user.
  // Mirrors the folding setup of cachepool_tile; the controller checks it at elaboration.
  localparam bit          L1UseFolded        = `ifdef L1D_USE_FOLDED `L1D_USE_FOLDED `else 1'b1 `endif;
  localparam int unsigned L1FoldWayGroup     = `ifdef L1D_FOLD_WAY_GROUP `L1D_FOLD_WAY_GROUP `else 0 `endif;
  localparam bit          L1SkewedFolded     = L1UseFolded && (L1AssoPerCtrl > 1);
  localparam int unsigned L1PartSplit        = !L1SkewedFolded    ? 1 :
                                               (L1FoldWayGroup != 0) ? L1FoldWayGroup :
                                               (L1AssoPerCtrl >= 4)  ? 4 : 2;
  localparam int unsigned L1CoalDataWidth    = L1LineWidth / L1PartSplit;
  // The scalar ports (one per hart) bypass the coalescer
  localparam int unsigned L1CoalPorts        = (NrTCDMPortsPerCore - NumScalarPerCC)
                                             * (L1SkewedFolded ? 1 : L1CoalFactor);
  localparam int unsigned L1PartIdxWidth     = (L1PartSplit > 1) ? $clog2(L1PartSplit) : 1;
  // part_idx + id + bypass_coalescer + per port {hitmap, ofsts, infos}
  localparam int unsigned L1BypassInfoWidth  = L1PartIdxWidth + 2
                                             + L1CoalPorts * (1 + $clog2(L1CoalDataWidth / $bits(narrow_data_t))
                                                              + $bits(tcdm_user_t));
  // The bypass hardware exists only if data and xbar info fit one refill beat (folded banks);
  // otherwise L1D_BYPASS has no effect and the range stays cached.
  localparam bit          L1BypassEn         = (L1CoalDataWidth + L1BypassInfoWidth <= RefillDataWidth);

  typedef struct packed {
    // L1 bypass transaction: refill data carries the cache controller xbar payload
    logic                        bypass;
    logic [BankIDWidth-1:0]      bank_id;
    logic [TileIDWidth-1:0]      tile_id;
    // L2 mesh source endpoint, used by the HBM chimney to route the response (unlike the
    // group-local tile_id). Must stay above info/uniq_id: the iCache EnUserIdPassthrough path in
    // cachepool_group.sv truncates this struct to cache_info_t and needs them at the LSBs.
    floo_cachepool_noc_pkg::id_t l2_src_id;
    cache_info_t                 info;
    // 1: send with a fresh AXI ID (response may return out of order); 0: fixed ID, in order
    logic                        uniq_id;
  } refill_user_t;

  // DRAM AXI user: refill_user_t (zero-extended to SpatzAxiUserWidth), plus the part index and
  // xbar info of an L1 bypass transaction, so they return with the DRAM response.
  localparam int unsigned DramAxiUserWidth   = SpatzAxiUserWidth + L1PartIdxWidth + L1BypassInfoWidth;
  typedef logic [DramAxiUserWidth-1:0]          dram_axi_user_t;

  ///////////////////
  //  GROUP TYPES  //
  ///////////////////

  typedef logic [RemoteXbarSelWidth-1:0]         remote_xbar_sel_t;
  typedef logic [$clog2(NrTCDMPortsPerCore)-1:0] portid_t;

  typedef struct packed {
    logic [CoreIDWidth-1:0]           core_id;
    logic [TileIDWidth-1:0]           tile_id;
    reqid_t                           req_id;
    logic                             is_fpu;
    portid_t                          port_id;
    logic [idx_width(NumGroupsX)-1:0] src_group_x;
    logic [idx_width(NumGroupsY)-1:0] src_group_y;
    // Globally-unique destination tile ID, set by tcdm_cache_interco for
    // inter-group requests.  Upper bits (above $clog2(NumTilesPerGroup)) are
    // the linear group index; lower bits are the local tile within the group.
    logic [TileIDWidth-1:0]           dst_tile_id;
  } remote_group_user_t;

  `REQRSP_TYPEDEF_ALL(remote_group, narrow_addr_t, narrow_data_t, narrow_strb_t, remote_group_user_t)

  // XY mesh coordinates for a group. port_id selects the eject port (always 0 for single-link).
  typedef struct packed {
    logic [idx_width(NumGroupsX)-1:0] x;
    logic [idx_width(NumGroupsY)-1:0] y;
    logic                             port_id;
  } group_xy_id_t;

  // Per-group tile index used by dispatch xbar selection.
  typedef logic [idx_width(NumTilesPerGroup)-1:0] group_tile_sel_t;

  // Barrier request forwarded tile -> group: which tiles must arrive, and
  // whether the round ever needs to reach the cluster.
  typedef struct packed {
    logic [NumTilesPerGroup-1:0] tile_mask;
    logic                        local_only;
  } barrier_req_t;

  // Barrier response returned group -> tile: round completion pulse, plus a
  // debug-only mask-mismatch flag valid the same cycle. Never gates the FSM.
  typedef struct packed {
    logic done;
    logic mask_status;
  } barrier_rsp_t;

  // Routing header embedded in every inter-group NoC flit.
  typedef struct packed {
    logic [3:0]      collective_op;
    group_xy_id_t    src_id;
    group_xy_id_t    dst_id;
    group_tile_sel_t src_tile_id;
    portid_t         src_port_id;
    logic            last;
  } noc_group_hdr_t;

  // Inter-group NoC flit types (payload + routing header).
  typedef struct packed {
    remote_group_req_chan_t payload;
    noc_group_hdr_t         hdr;
  } noc_group_req_t;

  typedef struct packed {
    remote_group_rsp_chan_t payload;
    noc_group_hdr_t         hdr;
  } noc_group_rsp_t;

  //////////////////////////////
  //  L2 Refill Mesh Types    //
  //////////////////////////////
  // floo_cachepool_noc_pkg: id_t = endpoint ID (src_id, return path), route_t = source route
  // (dst_id, 3 bits/hop, LSB first). The chimney maps address -> id (SAM) -> route (RoutingTables).

  typedef struct packed {
    logic [3:0]                          collective_op;
    floo_cachepool_noc_pkg::id_t         src_id;
    floo_cachepool_noc_pkg::route_t      dst_id;
    logic                                last;
  } l2_noc_hdr_t;
  // l2_noc_req_t / l2_noc_rsp_t defined after REQRSP_TYPEDEF_ALL macros below.

  // User field of the narrow (peripheral) L2 mesh: only what routes a response back to its hart.
  // tile_id is the tile inside the source group, hart_id the hart inside that tile.
  typedef struct packed {
    floo_cachepool_noc_pkg::id_t            l2_src_id;
    logic [idx_width(NumTilesPerGroup)-1:0] tile_id;
    logic [idx_width(NumHartsTile)-1:0]     hart_id;
    logic                                   is_fpu;
    reqid_t                                 req_id;
  } peri_narrow_user_t;

  // Group ICache (L2 read-only cache control)
  // 2 rules: DRAM (cacheable) + BootROM (cacheable, avoids Bypass path)
  localparam int unsigned ROCacheNumAddrRules = 2;
  typedef struct packed {
    logic enable;
    logic flush_valid;
    axi_addr_t [ROCacheNumAddrRules-1:0] start_addr;
    axi_addr_t [ROCacheNumAddrRules-1:0] end_addr;
  } ro_cache_ctrl_t;


  /////////////////////
  //  CLUSTER TYPES  //
  /////////////////////
  typedef enum integer {
    L2Channel0  = 0,
    L2Channel1  = 1,
    L2Channel2  = 2,
    L2Channel3  = 3
  } cluster_slv_e;

  // Cache refill bus (at the interface of each cache controller)
  typedef struct packed {
    axi_addr_t      addr;
    cache_info_t    info;
    logic           write;
    refill_data_t   wdata;
    refill_strb_t   wstrb;
    logic           bypass;
  } cache_refill_req_chan_t;

  typedef struct packed {
    logic           write;
    refill_data_t   data;
    cache_info_t    info;
    logic           bypass;
  } cache_refill_rsp_chan_t;

  //////////////////
  //  L2 / DRAM   //
  //////////////////
  typedef struct packed {
    int                           dram_ctrl_id;
    logic [SpatzAxiAddrWidth-1:0] dram_ctrl_addr;
  } dram_ctrl_interleave_t;

  /**************************************************************
   *  MACROS (TYPEDEFS)
   *  Keep after base types are defined.
   **************************************************************/

  // REQRSP: L2 (wide AXI + refill_user)
  `REQRSP_TYPEDEF_ALL (l2, axi_addr_t, axi_wide_data_t, axi_wide_strb_t, refill_user_t)

  // REQRSP: cache transaction (same payload type as L2 in current code)
  `REQRSP_TYPEDEF_ALL (cache_trans, axi_addr_t, axi_wide_data_t, axi_wide_strb_t, refill_user_t)

  // L2 refill mesh flit types (payload = cache_trans channel + routing header)
  typedef struct packed {
    cache_trans_req_chan_t payload;
    l2_noc_hdr_t          hdr;
  } l2_noc_req_t;

  typedef struct packed {
    cache_trans_rsp_chan_t payload;
    l2_noc_hdr_t          hdr;
  } l2_noc_rsp_t;

  // REQRSP: narrow 32b peripheral path (core accesses to CSR/UART, group configuration writes)
  `REQRSP_TYPEDEF_ALL (peri_narrow, axi_addr_t, narrow_data_t, narrow_strb_t, peri_narrow_user_t)

  // Narrow L2 mesh flit types. The request carries no AMO: atomics never target the peripherals.
  typedef struct packed {
    axi_addr_t         addr;
    logic              write;
    narrow_data_t      data;
    narrow_strb_t      strb;
    reqrsp_pkg::size_t size;
    peri_narrow_user_t user;
  } peri_noc_req_chan_t;

  typedef struct packed {
    peri_noc_req_chan_t payload;
    l2_noc_hdr_t        hdr;
  } peri_noc_req_t;

  typedef struct packed {
    peri_narrow_rsp_chan_t payload;
    l2_noc_hdr_t           hdr;
  } peri_noc_rsp_t;

  // Peripheral xbar user: narrow user + 1-bit source ID (0=NoC, 1=TB)
  typedef struct packed {
    logic              src_id;
    peri_narrow_user_t narrow;
  } peri_xbar_user_t;

  // REQRSP: peripheral xbar path (narrow 32b, peri_xbar_user_t)
  `REQRSP_TYPEDEF_ALL (peri_xbar, axi_addr_t, narrow_data_t, narrow_strb_t, peri_xbar_user_t)

  // TCDM req/rsp bus => core to L1
  `TCDM_TYPEDEF_ALL(tcdm, narrow_addr_t, narrow_data_t, narrow_strb_t, tcdm_user_t)
  `TCDM_TYPEDEF_ALL(spm,  spm_addr_t,    narrow_data_t, narrow_strb_t, tcdm_user_t)

  // AXI typedef bundles
  `AXI_TYPEDEF_ALL(spatz_axi_narrow,  axi_addr_t, axi_narrow_id_t,  axi_narrow_data_t, axi_narrow_strb_t, axi_user_t)
  `AXI_TYPEDEF_ALL(spatz_axi_in,      axi_addr_t, axi_id_in_t,      axi_narrow_data_t, axi_narrow_strb_t, axi_user_t)
  `AXI_TYPEDEF_ALL(spatz_axi_out,     axi_addr_t, axi_id_out_t,       axi_wide_data_t,   axi_wide_strb_t,   dram_axi_user_t)
  // Wrapper-level external output type: ID from SpatzAxiIdOutWidth to WrapperAxiIdOutWidth.
  `AXI_TYPEDEF_ALL(spatz_axi_wrapper_out,         axi_addr_t, axi_id_wrapper_out_t,         axi_wide_data_t,   axi_wide_strb_t,   dram_axi_user_t)
  // Wrapper-level external narrow output type: ID compressed from SpatzAxiUartIdWidth to WrapperAxiNarrowIdOutWidth.
  `AXI_TYPEDEF_ALL(spatz_axi_wrapper_narrow_out,  axi_addr_t, axi_id_wrapper_narrow_out_t,  axi_narrow_data_t, axi_narrow_strb_t, axi_user_t)

  `AXI_TYPEDEF_ALL(axi_uart,          axi_addr_t, axi_uart_id_t,        axi_narrow_data_t, axi_narrow_strb_t, axi_user_t)
  `AXI_TYPEDEF_ALL(axi_csr_mst,       axi_addr_t, axi_id_csr_mst_t,     axi_narrow_data_t, axi_narrow_strb_t, axi_user_t)
  // Serialized CSR type: 1-bit ID output of axi_id_serialize, fed into the CSR mux slave ports.
  `AXI_TYPEDEF_ALL(axi_csr_ser,       axi_addr_t, axi_id_csr_ser_t,     axi_narrow_data_t, axi_narrow_strb_t, axi_user_t)
  `AXI_TYPEDEF_ALL(axi_csr_slv,       axi_addr_t, axi_id_csr_slv_t,     axi_narrow_data_t, axi_narrow_strb_t, axi_user_t)
  /**************************************************************
   *  FUNCTIONS
   *  Order: Core -> Tile -> Group -> Cluster -> TB/L2
   **************************************************************/

  ///////////////////
  //  CORE FUNCS   //
  ///////////////////
  localparam fpu_implementation_t FPUImplementation_Core = '{
    // FMA Block
    PipeRegs: '{
      // FP32      FP64      FP16      FP8       FP16A     FP8A
      '{ 1,        2,        1,        0,        1,        0},   // ADDMUL
      '{ 1,        1,        1,        1,        1,        1},   // DIVSQRT
      '{ 1,        1,        1,        1,        1,        1},   // NONCOMP
      '{ 2,        2,        2,        2,        2,        2},   // CONV
      '{ 4,        4,        4,        4,        4,        4}    // DOTP
    },
    UnitTypes: '{
      '{ MERGED,   MERGED,   MERGED,   MERGED,   MERGED,   MERGED   }, // FMA
      '{ DISABLED, DISABLED, DISABLED, DISABLED, DISABLED, DISABLED }, // DIVSQRT
      '{ PARALLEL, PARALLEL, PARALLEL, PARALLEL, PARALLEL, PARALLEL }, // NONCOMP
      '{ MERGED,   MERGED,   MERGED,   MERGED,   MERGED,   MERGED   }, // CONV
      '{ MERGED,   MERGED,   MERGED,   MERGED,   MERGED,   MERGED   }  // DOTP
    },
    PipeConfig:  BEFORE
  };

  //////////////////////
  //  CLUSTER FUNCS   //
  //////////////////////

  // PMA configuration (cached regions)
  function automatic snitch_pma_pkg::rule_t [snitch_pma_pkg::NrMaxRules-1:0] get_cached_regions();
    automatic snitch_pma_pkg::rule_t [snitch_pma_pkg::NrMaxRules-1:0] cached_regions;
    cached_regions = '{default: '0};
    cached_regions[0] = '{base: 32'h80000000, mask: 32'hfc000000};
    // Bootrom at 0x1000: make low 64KB cacheable for ICache
    cached_regions[1] = '{base: 32'h00000000, mask: 32'hffff0000};
    return cached_regions;
  endfunction

  localparam snitch_pma_pkg::snitch_pma_t SnitchPMACfg = '{
      NrCachedRegionRules: 2,
      CachedRegion:        get_cached_regions(),
      default:             0
  };

  //////////////////
  //  L2 / DRAM   //
  //////////////////

  // getHbmIdx / hbmIdxToXY removed — replaced by SAM-based address→ID
  // translation inside floo_tcdm_chimney (uses floo_cachepool_noc_pkg::Sam).

  /************* System Functions ************/
  function automatic dram_ctrl_interleave_t getDramCTRLInfo(axi_addr_t addr);
    automatic dram_ctrl_interleave_t res;
    localparam int unsigned ConstantBits  = $clog2(L2BankBeWidth * Interleave);
    localparam int unsigned ScrambleBits  = $clog2(NumL2Channel);
    localparam int unsigned ReminderBits  = SpatzAxiAddrWidth - ScrambleBits - ConstantBits;

    res.dram_ctrl_id    = addr[ConstantBits + ScrambleBits - 1 : ConstantBits];
    res.dram_ctrl_addr  = {addr[SpatzAxiAddrWidth-1 : SpatzAxiAddrWidth - ReminderBits],
                           {ScrambleBits{1'b0}},
                           addr[ConstantBits-1:0]};
    return res;
  endfunction

  function automatic axi_addr_t scrambleAddr(axi_addr_t addr);
    // IMPORTANT: This function will not work if size is smaller than `L2BankBeWidth * Interleave`
    automatic axi_addr_t res;
    if ((L2BankBeWidth * Interleave) < DramPerChSize) begin
      // Input address needs to move the dram_id bits to correct location for interleaving
      // [Reminder][InterChange][Scramble][Constant] => [Reminder][Scramble][InterChange][Constant]
      localparam int unsigned SizeOffsetBits  = $clog2(DramPerChSize);
      localparam int unsigned ConstantBits    = $clog2(L2BankBeWidth * Interleave);
      localparam int unsigned InterChangeBits = SizeOffsetBits - ConstantBits;
      localparam int unsigned ScrambleBits    = $clog2(NumL2Channel);
      localparam int unsigned ReminderBits    = SpatzAxiAddrWidth - ScrambleBits - SizeOffsetBits;

      res  = {addr[SpatzAxiAddrWidth              - 1 : SpatzAxiAddrWidth - ReminderBits],
              addr[ConstantBits + ScrambleBits    - 1 : ConstantBits                    ],
              addr[SizeOffsetBits + ScrambleBits  - 1 : ConstantBits + ScrambleBits     ],
              addr[ConstantBits                   - 1 : 0                               ]};

      return res;
    end else begin
      return addr;
    end
  endfunction

  function automatic axi_addr_t revertAddr(axi_addr_t addr);
    // IMPORTANT: This function will not work if size is smaller than `L2BankBeWidth * Interleave`
    // Revert the scrambled address back
    automatic axi_addr_t res;
    if ((L2BankBeWidth * Interleave) < DramPerChSize) begin
      // Input address needs to move the dram_id bits to correct location for interleaving
      // [Reminder][Scramble][InterChange][Constant] => [Reminder][InterChange][Scramble][Constant]
      localparam int unsigned SizeOffsetBits  = $clog2(DramPerChSize);
      localparam int unsigned ConstantBits    = $clog2(L2BankBeWidth * Interleave);
      localparam int unsigned InterChangeBits = SizeOffsetBits - ConstantBits;
      localparam int unsigned ScrambleBits    = $clog2(NumL2Channel);
      localparam int unsigned ReminderBits    = SpatzAxiAddrWidth - ScrambleBits - SizeOffsetBits;

      res  = {addr[SpatzAxiAddrWidth              - 1 : SpatzAxiAddrWidth - ReminderBits],
              addr[ConstantBits + InterChangeBits - 1 : ConstantBits                    ],
              addr[SizeOffsetBits + ScrambleBits  - 1 : SizeOffsetBits                  ],
              addr[ConstantBits                   - 1 : 0                               ]};

      return res;
    end else begin
      return addr;
    end
  endfunction

  // L2 mesh endpoint of the cluster peripheral: the West chimney at gy=0, next to group 0. Its
  // channel ID follows the HBM placement (see gen_hbm_west in cachepool_cluster).
  localparam int unsigned NumHbmAllSides  = 2 * NumGroupsY + 2 * NumGroupsX;
  localparam int unsigned HbmPerSide      = NumHbmAllSides / 4;
  localparam int unsigned L2PeriphChannel = (NumL2Channel == NumHbmAllSides) ? HbmPerSide : 0;
  localparam int unsigned PeriEndpointId  = NumGroups + L2PeriphChannel;

  // Narrow L2 mesh route config and SAM of the group side: every core access goes to the cluster
  // peripheral endpoint, which decodes CSR/UART itself.
  localparam int unsigned PeriCoreSamNumRules = 1;
  typedef floo_cachepool_noc_pkg::sam_rule_t [PeriCoreSamNumRules-1:0] peri_core_sam_t;

  function automatic floo_pkg::route_cfg_t gen_peri_core_route_cfg();
    floo_pkg::route_cfg_t cfg;
    cfg             = floo_cachepool_noc_pkg::RouteCfg;
    cfg.NumSamRules = PeriCoreSamNumRules;
    return cfg;
  endfunction

  localparam floo_pkg::route_cfg_t PeriCoreRouteCfg = gen_peri_core_route_cfg();
  localparam peri_core_sam_t       PeriCoreSam      = '{
    '{idx:        floo_cachepool_noc_pkg::id_t'(PeriEndpointId),
      start_addr: 32'h0000_0000,
      end_addr:   32'hFFFF_FFFF}
  };

  // Narrow L2 mesh route config and SAM of the cluster peripheral's manager port. It only ever targets
  // group configuration words, so its SAM holds just those rules; they stay out of the generated
  // Sam so core requests can never be routed to a group configuration register.
  localparam int unsigned PeriSamNumRules = NumGroups;
  typedef floo_cachepool_noc_pkg::sam_rule_t [PeriSamNumRules-1:0] peri_sam_t;

  function automatic floo_pkg::route_cfg_t gen_peri_route_cfg();
    floo_pkg::route_cfg_t cfg;
    cfg             = floo_cachepool_noc_pkg::RouteCfg;
    cfg.NumSamRules = PeriSamNumRules;
    return cfg;
  endfunction

  function automatic peri_sam_t gen_peri_sam();
    peri_sam_t sam;
    for (int unsigned g = 0; g < NumGroups; g++) begin
      // Group index g is row-major (gy * NumGroupsX + gx); L2 mesh endpoint IDs are column-major.
      sam[g].idx        = floo_cachepool_noc_pkg::id_t'((g % NumGroupsX) * NumGroupsY + g / NumGroupsX);
      sam[g].start_addr = GroupCfgBase + g * GroupCfgStride;
      sam[g].end_addr   = GroupCfgBase + (g + 1) * GroupCfgStride;
    end
    return sam;
  endfunction

  localparam floo_pkg::route_cfg_t PeriRouteCfg = gen_peri_route_cfg();
  localparam peri_sam_t            PeriSam      = gen_peri_sam();

endpackage : cachepool_pkg
