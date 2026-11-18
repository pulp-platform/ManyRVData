// Copyright 2025 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51

// Author: Diyou Shen <dishen@iis.ee.ethz.ch>
//         Hong Pang  <hopang@iis.ee.ethz.ch>
//         Zexin Fu   <zexifu@iis.ee.ethz.ch>

`include "common_cells/assertions.svh"
`include "common_cells/registers.svh"
`include "snitch_vm/typedef.svh"
`include "reqrsp_interface/typedef.svh"

/// CachePool Core Complex (CC)
/// Contains the Snitch Integer Core + Spatz Vector Unit
module cachepool_cc
  import snitch_pkg::interrupts_t;
  import snitch_pkg::core_events_t;
  import fpnew_pkg::fpu_implementation_t; #(
    /// Address width of the buses
    parameter int                          unsigned        AddrWidth                = 0,
    /// Data width of the buses.
    parameter int                          unsigned        DataWidth                = 0,
    /// User width of the buses.
    parameter int                          unsigned        UserWidth                = 0,

    parameter int                          unsigned        SpmStackDepth            = 512,
    /// Data port request type.
    parameter type                                         dreq_t                   = logic,
    /// Data port response type.
    parameter type                                         drsp_t                   = logic,
    parameter type                                         dreq_chan_t              = logic,
    parameter type                                         drsp_chan_t              = logic,
    // TCDM port types
    parameter type                                         tcdm_req_t               = logic,
    parameter type                                         tcdm_user_t              = logic,
    parameter type                                         tcdm_req_chan_t          = logic,
    parameter type                                         tcdm_rsp_t               = logic,
    parameter type                                         tcdm_rsp_chan_t          = logic,
    /// TCDM Address Width
    parameter int                          unsigned        TCDMAddrWidth            = 0,
    /// TCDM User Payload
    parameter type                                         axi_req_t                = logic,
    parameter type                                         axi_ar_chan_t            = logic,
    parameter type                                         axi_aw_chan_t            = logic,
    parameter type                                         axi_rsp_t                = logic,
    parameter type                                         hive_req_t               = logic,
    parameter type                                         hive_rsp_t               = logic,
    parameter type                                         acc_issue_req_t          = logic,
    /// Offload request bundled with the FPU mode
    parameter type                                         acc_req_mode_t           = logic,
    parameter type                                         acc_issue_rsp_t          = logic,
    parameter type                                         acc_rsp_t                = logic,
    // parameter type                                         dma_events_t             = logic,
    // parameter type                                         dma_perf_t               = logic,
    /// FPU configuration.
    parameter fpu_implementation_t                         FPUImplementation        = fpu_implementation_t'(0),
    /// Boot address of core.
    parameter logic                                 [31:0] BootAddr                 = 32'h0000_1000,

    /// Address to indicate start of L2
    parameter logic                        [AddrWidth-1:0] UartAddr                 = 32'h0C00_0000,
    /// Reduced-register extension
    parameter bit                                          RVE                      = 0,
    /// Enable F and D Extension
    parameter bit                                          RVF                      = 1,
    parameter bit                                          RVD                      = 0,
    parameter bit                                          XDivSqrt                 = 0,
    parameter bit                                          XF8                      = 0,
    parameter bit                                          XF16                     = 0,
    parameter bit                                          XF16ALT                  = 0,
    parameter bit                                          XF8ALT                   = 0,
    /// Enable Snitch DMA
    parameter int                          unsigned        NumIntOutstandingLoads   = 0,
    parameter int                          unsigned        NumIntOutstandingMem     = 0,
    parameter int                          unsigned        NumSpatzOutstandingLoads = 0,
    // Enable V Extension
    parameter bit                                          RVV                      = 1,
    // Spatz paramaters
    parameter int                          unsigned        NumSpatzFPUs             = 4,
    parameter int                          unsigned        NumSpatzIPUs             = 1,
    /// Add isochronous clock-domain crossings e.g., make it possible to operate
    /// the core in a slower clock domain.
    parameter bit                                          IsoCrossing              = 0,
    /// Timing Parameters
    /// Insert Pipeline registers into off-loading path (response)
    parameter bit                                          RegisterOffloadRsp       = 0,
    /// Insert a register cut into off-loading path (request)
    parameter bit                                          RegisterOffloadReq       = 0,
    /// Insert Pipeline registers into data memory path (request)
    parameter bit                                          RegisterCoreReq          = 0,
    /// Insert Pipeline registers into data memory path (response)
    parameter bit                                          RegisterCoreRsp          = 0,
    parameter snitch_pma_pkg::snitch_pma_t                 SnitchPMACfg             = '{default: 0},
    /// Debug: Spatz<->TCDM request/response scoreboard with a stuck-port watchdog, visible in the
    /// waveform under gen_spatz_req_scoreboard. Enable with +define+ENABLE_SPATZ_REQ_SCOREBOARD.
`ifdef ENABLE_SPATZ_REQ_SCOREBOARD
    parameter bit                                          EnableSpatzReqScoreboard = 1'b1,
`else
    parameter bit                                          EnableSpatzReqScoreboard = 1'b0,
`endif
    /// DEBUG: scoreboard depth (entries per port).
    parameter int                          unsigned        SpatzReqScoreboardDepth  = 64,
    /// DEBUG: watchdog timeout in ps. 0 disables the watchdog.
    parameter longint                      unsigned        SpatzReqScoreboardWdogPs = 5_000_000,
    /// Derived parameter *Do not override*
    parameter int                          unsigned        NumSpatzFUs              = (NumSpatzFPUs > NumSpatzIPUs) ? NumSpatzFPUs : NumSpatzIPUs,
    parameter int                          unsigned        NumMemPortsPerSpatz      = NumSpatzFUs,
    parameter int                          unsigned        TCDMPorts                = RVV ? NumMemPortsPerSpatz + 1 : 1,
    parameter type                                         addr_t                   = logic [AddrWidth-1:0],
    parameter type                                         req_id_t                 = logic [$clog2(NumSpatzOutstandingLoads)-1:0]
  ) (
    input  logic                         clk_i,
    input  logic                         rst_ni,
    input  logic                         testmode_i,
    input  logic         [31:0]          hart_id_i,
    input  interrupts_t                  irq_i,
    output hive_req_t                    hive_req_o,
    input  hive_rsp_t                    hive_rsp_i,
    // Core data ports
    output dreq_t                        data_req_o,
    input  drsp_t                        data_rsp_i,
    // TCDM Streamer Ports
    output tcdm_req_t    [TCDMPorts-1:0] tcdm_req_o,
    input  tcdm_rsp_t    [TCDMPorts-1:0] tcdm_rsp_i,
    // Response-side ready, reflecting real downstream capacity (Spatz ports only for now).
    output logic         [TCDMPorts-1:0] tcdm_rsp_ready_o,
    // Core event strobes
    output core_events_t                 core_events_o,
    input  addr_t                        tcdm_addr_base_i
  );

  // FMA architecture is "merged" -> mulexp and macexp instructions are supported
  localparam bit FPEn = RVF | RVD | XF16 | XF8;
  localparam int unsigned FLEN =
  RVD ? 64  :
  RVF ? 32  :
  XF16 ? 16 :
  XF8 ? 8   :
  0;

  // Spatz decodes with the FPU mode, so it travels with the offload request through the cut.
  acc_req_mode_t  snitch_acc_req, spatz_acc_req;
  acc_issue_req_t acc_snitch_req;
  acc_issue_req_t acc_snitch_demux;
  acc_issue_rsp_t acc_snitch_resp;
  acc_issue_rsp_t acc_snitch_demux_resp;

  acc_rsp_t acc_demux_snitch;
  acc_rsp_t acc_resp;

  logic acc_snitch_demux_qvalid, acc_snitch_demux_qready;
  logic acc_qvalid, acc_qready;

  logic acc_pvalid, acc_pready;
  logic acc_demux_snitch_valid, acc_demux_snitch_ready;

  // Offload request cut output, and the mul/div unit it feeds next to Spatz
  logic           cut_qvalid, cut_qready;
  acc_issue_rsp_t cut_qrsp;
  logic           muldiv_sel;
  logic           muldiv_qvalid, muldiv_qready;
  acc_rsp_t       muldiv_rsp;
  logic           muldiv_pvalid, muldiv_pready;

  fpnew_pkg::roundmode_e fpu_rnd_mode;
  fpnew_pkg::fmt_mode_t fpu_fmt_mode;
  fpnew_pkg::status_t fpu_status;

  core_events_t snitch_events;

  // Snitch Integer Core
  dreq_t snitch_dreq_d, snitch_dreq_q, merged_cache_dreq;
  drsp_t snitch_drsp_d, snitch_drsp_q, merged_cache_drsp;

  // Spatz Memory consistency signals
  logic [1:0] spatz_mem_finished;
  logic [1:0] spatz_mem_str_finished;
  logic       spatz_st_rsp_done;
  logic [1:0] snitch_mem_finished;
  logic [1:0] snitch_mem_str_finished;
  logic       snitch_st_rsp_done;

  `SNITCH_VM_TYPEDEF(AddrWidth)

  snitch #(
    .AddrWidth              (AddrWidth             ),
    .DataWidth              (DataWidth             ),
    .acc_issue_req_t        (acc_issue_req_t       ),
    .acc_issue_rsp_t        (acc_issue_rsp_t       ),
    .acc_rsp_t              (acc_rsp_t             ),
    .dreq_t                 (dreq_t                ),
    .drsp_t                 (drsp_t                ),
    .pa_t                   (pa_t                  ),
    .l0_pte_t               (l0_pte_t              ),
    .id_t                   (req_id_t              ),
    .BootAddr               (BootAddr              ),
    .SnitchPMACfg           (SnitchPMACfg          ),
    .NumIntOutstandingLoads (NumIntOutstandingLoads),
    .NumIntOutstandingMem   (NumIntOutstandingMem  ),
    .VMSupport              (1'b0                  ),
    .RVE                    (RVE                   ),
    .FP_EN                  (FPEn                  ),
    .Xdma                   (1'b0                  ),
    .RVF                    (RVF                   ),
    .RVD                    (RVD                   ),
    .RVV                    (RVV                   ),
    .XDivSqrt               (XDivSqrt              ),
    .XF16                   (XF16                  ),
    .XF16ALT                (XF16ALT               ),
    .XF8                    (XF8                   ),
    .XF8ALT                 (XF8ALT                ),
    .FLEN                   (FLEN                  )
  ) i_snitch (
    .clk_i                 (clk_i                    ),
    .rst_i                 (!rst_ni                  ),
    .hart_id_i             (hart_id_i                ),
    .irq_i                 (irq_i                    ),
    .flush_i_valid_o       (hive_req_o.flush_i_valid ),
    .flush_i_ready_i       (hive_rsp_i.flush_i_ready ),
    .inst_addr_o           (hive_req_o.inst_addr     ),
    .inst_cacheable_o      (hive_req_o.inst_cacheable),
    .inst_data_i           (hive_rsp_i.inst_data     ),
    .inst_valid_o          (hive_req_o.inst_valid    ),
    .inst_ready_i          (hive_rsp_i.inst_ready    ),
    .acc_qreq_o            (acc_snitch_demux         ),
    .acc_qrsp_i            (acc_snitch_demux_resp    ),
    .acc_qvalid_o          (acc_snitch_demux_qvalid  ),
    .acc_qready_i          (acc_snitch_demux_qready  ),
    .acc_prsp_i            (acc_demux_snitch         ),
    .acc_pvalid_i          (acc_demux_snitch_valid   ),
    .acc_pready_o          (acc_demux_snitch_ready   ),
    .acc_mem_finished_i    (snitch_mem_finished      ),
    .acc_mem_str_finished_i(snitch_mem_str_finished  ),
    .acc_st_rsp_done_i     (snitch_st_rsp_done       ),
    .data_req_o            (snitch_dreq_d            ),
    .data_rsp_i            (snitch_drsp_d            ),
    .ptw_valid_o           (hive_req_o.ptw_valid     ),
    .ptw_ready_i           (hive_rsp_i.ptw_ready     ),
    .ptw_va_o              (hive_req_o.ptw_va        ),
    .ptw_ppn_o             (hive_req_o.ptw_ppn       ),
    .ptw_pte_i             (hive_rsp_i.ptw_pte       ),
    .ptw_is_4mega_i        (hive_rsp_i.ptw_is_4mega  ),
    .fpu_rnd_mode_o        (fpu_rnd_mode             ),
    .fpu_fmt_mode_o        (fpu_fmt_mode             ),
    .fpu_status_i          (fpu_status               ),
    .core_events_o         (snitch_events            )
  );

  typedef logic [DataWidth-1:0]   data_t;
  typedef logic [DataWidth/8-1:0] strb_t;

  `REQRSP_TYPEDEF_ALL(reqrsp, addr_t, data_t, strb_t, tcdm_user_t)

  spill_register #(
    .T      ( reqrsp_req_chan_t      ),
    .Bypass ( !RegisterCoreReq       )
  ) i_spill_register_req (
    .clk_i                            ,
    .rst_ni  ( rst_ni                ),
    .valid_i ( snitch_dreq_d.q_valid ),
    .ready_o ( snitch_drsp_d.q_ready ),
    .data_i  ( snitch_dreq_d.q       ),
    .valid_o ( snitch_dreq_q.q_valid ),
    .ready_i ( snitch_drsp_q.q_ready ),
    .data_o  ( snitch_dreq_q.q       )
  );

  spill_register #(
    .T      ( reqrsp_rsp_chan_t                ),
    .Bypass ( !IsoCrossing && !RegisterCoreRsp )
  ) i_spill_register_rsp (
    .clk_i                            ,
    .rst_ni  ( rst_ni                ),
    .valid_i ( snitch_drsp_q.p_valid ),
    .ready_o ( snitch_dreq_q.p_ready ),
    .data_i  ( snitch_drsp_q.p       ),
    .valid_o ( snitch_drsp_d.p_valid ),
    .ready_i ( snitch_dreq_d.p_ready ),
    .data_o  ( snitch_drsp_d.p       )
  );

  assign snitch_acc_req = '{
    req:      acc_snitch_demux,
    rnd_mode: fpu_rnd_mode,
    fmt_mode: fpu_fmt_mode
  };
  assign acc_snitch_req = spatz_acc_req.req;

  cachepool_acc_cut #(
    .acc_issue_req_t ( acc_req_mode_t                   ),
    .acc_issue_rsp_t ( acc_issue_rsp_t                  ),
    .Bypass          ( !RegisterOffloadReq              ),
    .Depth           ( cachepool_pkg::SpatzOffloadDepth )
  ) i_acc_cut (
    .clk_i,
    .rst_ni,
    .snitch_qreq_i             ( snitch_acc_req          ),
    .snitch_qvalid_i           ( acc_snitch_demux_qvalid ),
    .snitch_qready_o           ( acc_snitch_demux_qready ),
    .snitch_qrsp_o             ( acc_snitch_demux_resp   ),
    .snitch_mem_finished_o     ( snitch_mem_finished     ),
    .snitch_mem_str_finished_o ( snitch_mem_str_finished ),
    .snitch_st_rsp_done_o      ( snitch_st_rsp_done      ),
    .spatz_qreq_o              ( spatz_acc_req           ),
    .spatz_qvalid_o            ( cut_qvalid              ),
    .spatz_qready_i            ( cut_qready              ),
    .spatz_qrsp_i              ( cut_qrsp                ),
    .spatz_mem_finished_i      ( spatz_mem_finished      ),
    .spatz_mem_str_finished_i  ( spatz_mem_str_finished  ),
    .spatz_st_rsp_done_i       ( spatz_st_rsp_done       ),
    .pending_o                 ( /* Unused */            )
  );

  // Offloads leaving the cut go to the core's own mul/div unit or to Spatz
  assign muldiv_sel = (acc_snitch_req.addr == snitch_pkg::IPU);

  stream_demux #(
    .N_OUP ( 2 )
  ) i_acc_demux (
    .inp_valid_i ( cut_qvalid                  ),
    .inp_ready_o ( cut_qready                  ),
    .oup_sel_i   ( muldiv_sel                  ),
    .oup_valid_o ( {muldiv_qvalid, acc_qvalid} ),
    .oup_ready_i ( {muldiv_qready, acc_qready} )
  );

  // A mul/div is neither a Spatz memory op nor a Spatz writeback
  always_comb begin
    cut_qrsp = acc_snitch_resp;
    if (muldiv_sel) begin
      cut_qrsp.loadstore = 1'b0;
      cut_qrsp.writeback = 1'b0;
    end
  end

  cachepool_muldiv #(
    .DataWidth       ( DataWidth       ),
    .acc_issue_req_t ( acc_issue_req_t ),
    .acc_rsp_t       ( acc_rsp_t       )
  ) i_muldiv (
    .clk_i,
    .rst_ni,
    .acc_req_i       ( acc_snitch_req ),
    .acc_req_valid_i ( muldiv_qvalid  ),
    .acc_req_ready_o ( muldiv_qready  ),
    .acc_rsp_o       ( muldiv_rsp     ),
    .acc_rsp_valid_o ( muldiv_pvalid  ),
    .acc_rsp_ready_i ( muldiv_pready  )
  );

  // The mul/div unit is per core, the hive one is unused
  assign hive_req_o.acc_qvalid = 1'b0;
  assign hive_req_o.acc_pready = 1'b0;
  assign hive_req_o.acc_req    = '0;

  // Results of the mul/div unit and Spatz share the core's response port
  stream_arbiter #(
    .DATA_T ( acc_rsp_t ),
    .N_INP  ( 2         )
  ) i_acc_rsp_arbiter (
    .clk_i,
    .rst_ni,
    .inp_data_i  ( {muldiv_rsp, acc_resp}      ),
    .inp_valid_i ( {muldiv_pvalid, acc_pvalid} ),
    .inp_ready_o ( {muldiv_pready, acc_pready} ),
    .oup_data_o  ( acc_demux_snitch            ),
    .oup_valid_o ( acc_demux_snitch_valid      ),
    .oup_ready_i ( acc_demux_snitch_ready      )
  );

  dreq_t fp_lsu_mem_req;
  drsp_t fp_lsu_mem_rsp;

  // The core's FPU sequencer (scalar FP registers, FP loads/stores) sits between the offload
  // demux and Spatz; Spatz only reports its vector memory ops
  acc_issue_req_t spatz_issue_req;
  acc_issue_rsp_t spatz_issue_rsp;
  logic           spatz_issue_valid, spatz_issue_ready;
  acc_rsp_t       spatz_rsp;
  logic           spatz_rsp_valid, spatz_rsp_ready;
  logic [1:0]     spatz_vlsu_fin, spatz_vlsu_str_fin;
  logic           fp_lsu_finished, fp_lsu_str_finished;

  if (spatz_pkg::FPU) begin : gen_fpu_sequencer
    spatz_fpu_sequencer #(
      .dreq_t             ( dreq_t                   ),
      .drsp_t             ( drsp_t                   ),
      .spatz_issue_req_t  ( acc_issue_req_t          ),
      .spatz_issue_rsp_t  ( acc_issue_rsp_t          ),
      .spatz_rsp_t        ( acc_rsp_t                ),
      .NumOutstandingLoads( NumSpatzOutstandingLoads )
    ) i_fpu_sequencer (
      .clk_i,
      .rst_ni,
      // Core side
      .issue_req_i              ( acc_snitch_req        ),
      .issue_valid_i            ( acc_qvalid            ),
      .issue_ready_o            ( acc_qready            ),
      .issue_rsp_o              ( acc_snitch_resp       ),
      .resp_o                   ( acc_resp              ),
      .resp_valid_o             ( acc_pvalid            ),
      .resp_ready_i             ( acc_pready            ),
      // Spatz side
      .issue_req_o              ( spatz_issue_req       ),
      .issue_valid_o            ( spatz_issue_valid     ),
      .issue_ready_i            ( spatz_issue_ready     ),
      .issue_rsp_i              ( spatz_issue_rsp       ),
      .resp_i                   ( spatz_rsp             ),
      .resp_valid_i             ( spatz_rsp_valid       ),
      .resp_ready_o             ( spatz_rsp_ready       ),
      // FP memory interface
      .fp_lsu_mem_req_o         ( fp_lsu_mem_req        ),
      .fp_lsu_mem_rsp_i         ( fp_lsu_mem_rsp        ),
      .fp_lsu_mem_finished_o    ( fp_lsu_finished       ),
      .fp_lsu_mem_str_finished_o( fp_lsu_str_finished   ),
      // Spatz VLSU side channel
      .spatz_mem_finished_i     ( spatz_vlsu_fin[1]     ),
      .spatz_mem_str_finished_i ( spatz_vlsu_str_fin[1] )
    );
  end else begin : gen_no_fpu_sequencer
    assign spatz_issue_req     = acc_snitch_req;
    assign spatz_issue_valid   = acc_qvalid;
    assign acc_qready          = spatz_issue_ready;
    assign acc_snitch_resp     = spatz_issue_rsp;
    assign acc_resp            = spatz_rsp;
    assign acc_pvalid          = spatz_rsp_valid;
    assign spatz_rsp_ready     = acc_pready;
    assign fp_lsu_mem_req      = '0;
    assign fp_lsu_finished     = 1'b0;
    assign fp_lsu_str_finished = 1'b0;
  end

  assign spatz_mem_finished     = {spatz_vlsu_fin[1], fp_lsu_finished};
  assign spatz_mem_str_finished = {spatz_vlsu_str_fin[1], fp_lsu_str_finished};

  tcdm_req_chan_t [NumMemPortsPerSpatz-1:0] spatz_mem_req;
  logic           [NumMemPortsPerSpatz-1:0] spatz_mem_req_valid;
  logic           [NumMemPortsPerSpatz-1:0] spatz_mem_req_ready;
  tcdm_rsp_chan_t [NumMemPortsPerSpatz-1:0] spatz_mem_rsp, spatz_mem_fifo;
  logic           [NumMemPortsPerSpatz-1:0] spatz_mem_rsp_valid;
  logic           [NumMemPortsPerSpatz-1:0] spatz_mem_rsp_ready;
  logic           [NumMemPortsPerSpatz-1:0] spatz_mem_rsp_empty, spatz_mem_rsp_full;
  logic           [NumMemPortsPerSpatz-1:0] spatz_mem_rsp_pop, spatz_mem_rsp_push;
  localparam int unsigned SpatzRspFifoDepth =
    (NumSpatzOutstandingLoads > 0) ? NumSpatzOutstandingLoads : 1;

  spatz #(
    .NrMemPorts         (NumMemPortsPerSpatz     ),
    .NumOutstandingLoads(NumSpatzOutstandingLoads),
    .FPUImplementation  (FPUImplementation       ),
    .RegisterRsp        (RegisterOffloadRsp      ),
    .dreq_t             (dreq_t                  ),
    .drsp_t             (drsp_t                  ),
    .spatz_mem_req_t    (tcdm_req_chan_t         ),
    .spatz_mem_rsp_t    (tcdm_rsp_chan_t         ),
    .spatz_issue_req_t  (acc_issue_req_t         ),
    .spatz_issue_rsp_t  (acc_issue_rsp_t         ),
    .spatz_rsp_t        (acc_rsp_t               ),
    .ExtFpuSequencer    (1'b1                    )
  ) i_spatz (
    .clk_i                   (clk_i                 ),
    .rst_ni                  (rst_ni                ),
    .testmode_i              (testmode_i            ),
    .hart_id_i               (hart_id_i             ),
    // Single hart: always the single-thread VRF layout
    .dual_mode_i             (1'b0                  ),
    .issue_thid_i            (1'b0                  ),
    .issue_valid_i           (spatz_issue_valid     ),
    .issue_ready_o           (spatz_issue_ready     ),
    .issue_req_i             (spatz_issue_req       ),
    .issue_rsp_o             (spatz_issue_rsp       ),
    .rsp_valid_o             (spatz_rsp_valid       ),
    .rsp_ready_i             (spatz_rsp_ready       ),
    .rsp_o                   (spatz_rsp             ),
    .rsp_thid_o              (/* Unused */          ),
    .spatz_mem_req_o         (spatz_mem_req         ),
    .spatz_mem_req_valid_o   (spatz_mem_req_valid   ),
    .spatz_mem_req_ready_i   (spatz_mem_req_ready   ),
    .spatz_mem_rsp_i         (spatz_mem_rsp         ),
    .spatz_mem_rsp_valid_i   (spatz_mem_rsp_valid   ),
    .spatz_mem_rsp_ready_o   (spatz_mem_rsp_ready   ),
    .spatz_mem_finished_o    (spatz_vlsu_fin        ),
    .spatz_mem_str_finished_o(spatz_vlsu_str_fin    ),
    .spatz_mem_fin_thid_o    (/* Unused */          ),
    .spatz_st_rsp_done_o     (spatz_st_rsp_done     ),
    .fp_lsu_mem_req_o        (/* Unused */          ),
    .fp_lsu_mem_rsp_i        ('0                    ),
    .fpu_rnd_mode_i          (spatz_acc_req.rnd_mode),
    .fpu_fmt_mode_i          (spatz_acc_req.fmt_mode),
    .fpu_status_o            (fpu_status            )
  );

  for (genvar p = 0; p < NumMemPortsPerSpatz; p++) begin : gen_spatz_mem_ports
    assign tcdm_req_o[p] = '{
         q      : spatz_mem_req[p],
         q_valid: spatz_mem_req_valid[p]
       };
    assign spatz_mem_req_ready[p] = tcdm_rsp_i[p].q_ready;

    fifo_v3 #(
      .dtype        (tcdm_rsp_chan_t    ),
      .DEPTH        (SpatzRspFifoDepth  ),
      .FALL_THROUGH (1                  )
    ) i_spatz_rsp_fifo (
      .clk_i     (clk_i                 ),
      .rst_ni    (rst_ni                ),
      .flush_i   (1'b0                  ),
      .testmode_i(1'b0                  ),
      .data_i    (tcdm_rsp_i[p].p       ),
      .push_i    (spatz_mem_rsp_push[p] ),
      .data_o    (spatz_mem_fifo[p]     ),
      .pop_i     (spatz_mem_rsp_pop[p]  ),
      .full_o    (spatz_mem_rsp_full[p] ),
      .empty_o   (spatz_mem_rsp_empty[p]),
      .usage_o   (/* Unused */          )
    );
    assign tcdm_rsp_ready_o[p] = !spatz_mem_rsp_full[p];

    always_comb begin
      spatz_mem_rsp_valid[p] = !spatz_mem_rsp_empty[p];
      spatz_mem_rsp[p]       = spatz_mem_fifo[p];
      // Only push once the handshake completes (valid & ready), else the fifo overflows silently.
      spatz_mem_rsp_push[p]  = tcdm_rsp_i[p].p_valid & tcdm_rsp_ready_o[p];
      spatz_mem_rsp_pop[p]   = spatz_mem_rsp_valid[p] & spatz_mem_rsp_ready[p];
    end

  end

  // ---------------------------------------------------------------------------
  // Spatz<->TCDM request/response scoreboard (debug only, EnableSpatzReqScoreboard). Loads
  // only: stores draw req_id from a separate ROB pool. Per-port slot table indexed by
  // user.req_id (banks respond out of order); SVA checks push/pop, a watchdog dumps stuck ports.
  // ---------------------------------------------------------------------------
  localparam int unsigned SpatzSbPorts    = NumMemPortsPerSpatz;
  localparam int unsigned SpatzSbReqIdW   = (NumSpatzOutstandingLoads <= 1) ? 1
                                          : $clog2(NumSpatzOutstandingLoads);
  localparam int unsigned SpatzSbDepth    = (NumSpatzOutstandingLoads <= 1) ? 1
                                          : NumSpatzOutstandingLoads;

  typedef struct packed {
    logic         valid;
    logic         write;
    // Monotonic counter at issue time
    logic [31:0]  global_id;
    logic [31:0]  addr;
    // $time at issue (sim only)
    logic [63:0]  issue_time;
  } spatz_sb_entry_t;

`ifndef TARGET_SYNTHESIS
  if (EnableSpatzReqScoreboard) begin : gen_spatz_req_scoreboard

    // Module-scope arrays.  Adding the array name once in the wave window
    // expands to all ports / all ids.
    logic            [SpatzSbPorts-1:0][31:0]                  req_id_q,      req_id_d;
    logic            [SpatzSbPorts-1:0][31:0]                  rsp_id_q,      rsp_id_d;
    logic            [SpatzSbPorts-1:0][31:0]                  outstanding_q, outstanding_d;
    spatz_sb_entry_t [SpatzSbPorts-1:0][SpatzSbDepth-1:0]      sb_q,          sb_d;
    logic            [SpatzSbPorts-1:0]                        req_fire;
    logic            [SpatzSbPorts-1:0]                        rsp_fire;
    // Per-cycle indices used (waveform aid)
    logic            [SpatzSbPorts-1:0][SpatzSbReqIdW-1:0]     req_idx;
    logic            [SpatzSbPorts-1:0][SpatzSbReqIdW-1:0]     rsp_idx;
    logic [SpatzSbPorts-1:0][63:0]                             last_progress_time_q;
    logic [SpatzSbPorts-1:0][63:0]                             last_warn_time_q;
    // Loop indices hoisted out of always blocks (debug-only).
    int unsigned                                               sb_log_pp;
    int unsigned                                               wdog_p;
    int unsigned                                               wdog_ii;

    `FFARN(req_id_q,      req_id_d,      '0, clk_i, rst_ni)
    `FFARN(rsp_id_q,      rsp_id_d,      '0, clk_i, rst_ni)
    `FFARN(outstanding_q, outstanding_d, '0, clk_i, rst_ni)
    `FFARN(sb_q,          sb_d,          '0, clk_i, rst_ni)

    for (genvar p = 0; p < SpatzSbPorts; p++) begin : gen_port
      // Loads/stores use separate req_id pools (spatz_vlsu.sv); track loads only.
      assign req_fire[p] = spatz_mem_req_valid[p] & spatz_mem_req_ready[p] & !spatz_mem_req[p].write;
      assign rsp_fire[p] = spatz_mem_rsp_valid[p] & spatz_mem_rsp_ready[p] & !spatz_mem_rsp[p].write;
      // Slot index is the lower SpatzSbReqIdW bits of user.req_id.
      // (`reqid_t` is exactly that width, so this is a width match.)
      assign req_idx[p]  = SpatzSbReqIdW'(spatz_mem_req[p].user.req_id);
      assign rsp_idx[p]  = SpatzSbReqIdW'(spatz_mem_rsp[p].user.req_id);

      always_comb begin
        req_id_d[p]      = req_id_q[p];
        rsp_id_d[p]      = rsp_id_q[p];
        sb_d[p]          = sb_q[p];

        // Push (slot indexed by request's user.req_id).
        if (req_fire[p]) begin
          req_id_d[p]                          = req_id_q[p] + 32'd1;
          sb_d[p][req_idx[p]].valid            = 1'b1;
          sb_d[p][req_idx[p]].write            = spatz_mem_req[p].write;
          sb_d[p][req_idx[p]].global_id        = req_id_q[p];
          sb_d[p][req_idx[p]].addr             = 32'(spatz_mem_req[p].addr);
          sb_d[p][req_idx[p]].issue_time       = 64'($time);
        end

        // Pop the slot of the response's user.req_id. A same-cycle push and pop of the SAME id
        // lets the pop win (rare, behaves like a straight-through hit).
        if (rsp_fire[p]) begin
          rsp_id_d[p]                          = rsp_id_q[p] + 32'd1;
          sb_d[p][rsp_idx[p]].valid            = 1'b0;
        end

        outstanding_d[p] = (req_id_d[p] - rsp_id_d[p]);
      end
    end : gen_port

    // Verbose push/pop log (gated by +spatz_sb_verbose plusarg).
    // Useful for debugging the exact request/response sequence on a port.
    // Each event prints time, port, side, req_id, addr (push only).
    bit sb_verbose_log = 1'b0;
    initial begin
      // verilog_lint: waive plusarg-assignment
      sb_verbose_log = $test$plusargs("spatz_sb_verbose");
    end
    // style-waive: DEBUG_PROBE: verbose trace, disabled by default
    always_ff @(posedge clk_i) begin
      if (rst_ni && sb_verbose_log) begin
        for (sb_log_pp = 0; sb_log_pp < SpatzSbPorts; sb_log_pp++) begin
          if (req_fire[sb_log_pp]) begin
            $display({"[SPATZ-SB-LOG %0t %m] port=%0d PUSH  req_id=0x%02h ",
                      "addr=0x%08h global_id=%0d write=%0b"},
                     $time, sb_log_pp, req_idx[sb_log_pp], spatz_mem_req[sb_log_pp].addr,
                     req_id_q[sb_log_pp], spatz_mem_req[sb_log_pp].write);
          end
          if (rsp_fire[sb_log_pp]) begin
            $display({"[SPATZ-SB-LOG %0t %m] port=%0d POP   rsp_id=0x%02h ",
                      "slot_valid_pre=%0b slot_addr_pre=0x%08h slot_gid_pre=%0d ",
                      "rsp_data=0x%08h rsp_write=%0b"},
                     $time, sb_log_pp, rsp_idx[sb_log_pp],
                     sb_q[sb_log_pp][rsp_idx[sb_log_pp]].valid,
                     sb_q[sb_log_pp][rsp_idx[sb_log_pp]].addr,
                     sb_q[sb_log_pp][rsp_idx[sb_log_pp]].global_id,
                     spatz_mem_rsp[sb_log_pp].data,
                     spatz_mem_rsp[sb_log_pp].write);
          end
        end
      end
    end

    // SVA: a request must not push to a slot that is already valid (would
    // mean Spatz reused a user.req_id while a previous one with the same
    // id was still in flight -- a protocol violation).
    for (genvar p = 0; p < SpatzSbPorts; p++) begin : gen_assert_dup_push
      property p_no_dup_push;
        @(posedge clk_i) disable iff (!rst_ni)
        req_fire[p] |-> !sb_q[p][req_idx[p]].valid;
      endproperty
      sba_no_dup_push: assert property (p_no_dup_push)
        else $error({"[SPATZ-SB %m port %0d] DUP-PUSH: req_id=0x%h slot already ",
                     "valid (prior global_id=%0d addr=0x%08h)"},
                    p, req_idx[p],
                    sb_q[p][req_idx[p]].global_id,
                    sb_q[p][req_idx[p]].addr);

      // SVA: a response must not pop a slot that is invalid (would mean
      // a response arrived for a request that was never issued or already
      // resolved).
      property p_pop_was_valid;
        @(posedge clk_i) disable iff (!rst_ni)
        rsp_fire[p] |-> sb_q[p][rsp_idx[p]].valid;
      endproperty
      sba_pop_was_valid: assert property (p_pop_was_valid)
        else $error({"[SPATZ-SB %m port %0d] STRAY-RSP: rsp_id=0x%h ",
                     "has no matching outstanding request"},
                    p, rsp_idx[p]);
    end

    // Watchdog: if a port with outstanding requests gets no rsp for SpatzReqScoreboardWdogPs,
    // dump its valid entries (the missing req_ids), re-warning every WdogPs.
    if (SpatzReqScoreboardWdogPs > 0) begin : gen_wdog
      // style-waive: DEBUG_PROBE: watchdog, prints only when a port is stuck
      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          last_progress_time_q <= '0;
          last_warn_time_q     <= '0;
        end else begin
          for (wdog_p = 0; wdog_p < SpatzSbPorts; wdog_p++) begin
            if (rsp_fire[wdog_p] || outstanding_q[wdog_p] == 32'd0) begin
              last_progress_time_q[wdog_p] <= 64'($time);
              last_warn_time_q[wdog_p]     <= 64'($time);
            end
            if (outstanding_q[wdog_p] != 32'd0 &&
                (64'($time) - last_progress_time_q[wdog_p]) > SpatzReqScoreboardWdogPs &&
                (64'($time) - last_warn_time_q[wdog_p])     > SpatzReqScoreboardWdogPs) begin
              last_warn_time_q[wdog_p] <= 64'($time);
              $display({"[%0t] [SPATZ-SB %m port %0d] STUCK: req_cnt=%0d rsp_cnt=%0d ",
                        "outstanding=%0d (entries below indexed by user.req_id)"},
                       $time, wdog_p, req_id_q[wdog_p], rsp_id_q[wdog_p], outstanding_q[wdog_p]);
              for (wdog_ii = 0; wdog_ii < SpatzSbDepth; wdog_ii++) begin
                if (sb_q[wdog_p][wdog_ii].valid) begin
                  $display({"    user.req_id=0x%02h global_id=%0d addr=0x%08h ",
                            "write=%0b issued@%0t (age=%0t)"},
                           wdog_ii, sb_q[wdog_p][wdog_ii].global_id,
                           sb_q[wdog_p][wdog_ii].addr, sb_q[wdog_p][wdog_ii].write,
                           sb_q[wdog_p][wdog_ii].issue_time,
                           64'($time) - sb_q[wdog_p][wdog_ii].issue_time);
                end
              end
            end
          end
        end
      end
    end
  end : gen_spatz_req_scoreboard
`endif

  typedef enum integer {
    SnitchMem       = 0,
    FPUMem          = 1
  } scalar_mem_mst_e;

  typedef enum integer {
    MainMem         = 0,
    TotStack        = 1,
    SpmStack        = 2,
    Periph          = 3
  } scalar_mem_slv_e;

  localparam int unsigned NrScalarXbarMst = 2;
  localparam int unsigned NrScalarXbarSlv = 4;

  // Snitch and Spatz FPU Sequencer
  dreq_chan_t [NrScalarXbarMst-1:0] core_req_chan;
  drsp_chan_t [NrScalarXbarMst-1:0] core_rsp_chan;
  logic [NrScalarXbarMst-1:0] core_req_valid, core_req_ready;
  logic [NrScalarXbarMst-1:0] core_rsp_valid, core_rsp_ready;

  // SPM Stack, L1 Stack, L1, Periph&BootROM
  dreq_chan_t [NrScalarXbarSlv-1:0] mem_req_chan;
  drsp_chan_t [NrScalarXbarSlv-1:0] mem_rsp_chan;
  logic [NrScalarXbarSlv-1:0] mem_req_valid, mem_req_ready;
  logic [NrScalarXbarSlv-1:0] mem_rsp_valid, mem_rsp_ready;

  dreq_t [NrScalarXbarSlv-1:0] mem_req;
  drsp_t [NrScalarXbarSlv-1:0] mem_rsp;

  localparam int unsigned SelectMstWidth   = cf_math_pkg::idx_width(NrScalarXbarSlv);
  localparam int unsigned SelectSlvWidth   = cf_math_pkg::idx_width(NrScalarXbarMst);
  typedef logic [SelectMstWidth-1:0] select_mst_t;
  typedef logic [SelectSlvWidth-1:0] select_slv_t;
  // select_t snitch_select;
  // select_t fpu_select;
  select_mst_t [NrScalarXbarMst-1:0] core_req_sel;
  select_slv_t [NrScalarXbarSlv-1:0] core_selected, mem_rsp_sel;


  assign core_req_chan  [SnitchMem] = snitch_dreq_q.q;
  assign core_req_valid [SnitchMem] = snitch_dreq_q.q_valid;
  assign core_rsp_ready [SnitchMem] = snitch_dreq_q.p_ready;

  assign snitch_drsp_q = '{
    p      : core_rsp_chan  [SnitchMem],
    p_valid: core_rsp_valid [SnitchMem],
    q_ready: core_req_ready [SnitchMem]
  };

  assign core_req_chan  [FPUMem]    = fp_lsu_mem_req.q;
  assign core_req_valid [FPUMem]    = fp_lsu_mem_req.q_valid;
  assign core_rsp_ready [FPUMem]    = fp_lsu_mem_req.p_ready;

  assign fp_lsu_mem_rsp = '{
    p      : core_rsp_chan  [FPUMem],
    p_valid: core_rsp_valid [FPUMem],
    q_ready: core_req_ready [FPUMem]
  };

  typedef struct packed {
    int unsigned idx;
    logic [AddrWidth-1:0] base;
    logic [AddrWidth-1:0] size;
  } reqrsp_rule_t;

  reqrsp_rule_t [NrScalarXbarSlv-2:0] addr_map;

  // Scalar core regions: DRAM => cache, stack => SPM, others => peripheral (bypass cache)

  // SPM Region (Stack SPM)
  // Give stack higher priority for winning the conflict
  assign addr_map[SpmStack] = '{
    idx : SpmStack,
    base: tcdm_addr_base_i + cachepool_pkg::TCDMSize - cachepool_pkg::SpmStackSize,
    size: cachepool_pkg::SpmStackSize
  };
  assign addr_map[TotStack] = '{
    idx : TotStack,
    base: tcdm_addr_base_i,
    size: cachepool_pkg::TotStackSize
  };
  // Main Memory Region
  assign addr_map[MainMem] = '{
    idx : MainMem,
    base: cachepool_pkg::DramAddr,
    size: cachepool_pkg::DramSize
  };

  // Snitch needs to decide: Stack, Data or Peripheral
  for (genvar i = 0; i < NrScalarXbarMst; i ++) begin : addr_decode
    always_comb begin
      // Default to peripheral
      core_req_sel[i] = Periph;
      for (int j = 0; j < NrScalarXbarSlv-1; j ++) begin
        if ((addr_map[j].base <= core_req_chan[i].addr) & (core_req_chan[i].addr < (addr_map[j].size+addr_map[j].base))) begin
          core_req_sel[i] = j;
        end
      end
    end
  end

  reqrsp_xbar #(
    .NumInp           (NrScalarXbarMst  ),
    .NumOut           (NrScalarXbarSlv  ),
    .PipeReg          (1'b0             ),
    .ExtReqPrio       (1'b0             ),
    .ExtRspPrio       (1'b0             ),
    .tcdm_req_chan_t  (dreq_chan_t      ),
    .tcdm_rsp_chan_t  (drsp_chan_t      )
  ) i_scalar_xbar (
    .clk_i            (clk_i            ),
    .rst_ni           (rst_ni           ),
    .slv_req_i        (core_req_chan    ),
    .slv_req_valid_i  (core_req_valid   ),
    .slv_req_ready_o  (core_req_ready   ),
    .slv_rsp_o        (core_rsp_chan    ),
    .slv_rsp_valid_o  (core_rsp_valid   ),
    .slv_rsp_ready_i  (core_rsp_ready   ),
    .slv_sel_i        (core_req_sel     ),
    .slv_rr_i         ('0               ),
    .slv_selected_o   (core_selected    ),
    .mst_req_o        (mem_req_chan     ),
    .mst_req_valid_o  (mem_req_valid    ),
    .mst_req_ready_i  (mem_req_ready    ),
    .mst_rsp_i        (mem_rsp_chan     ),
    .mst_rr_i         ('0               ),
    .mst_rsp_valid_i  (mem_rsp_valid    ),
    .mst_rsp_ready_o  (mem_rsp_ready    ),
    .mst_sel_i        (mem_rsp_sel      )
  );

  localparam int unsigned TotStackAddrWidth = $clog2(cachepool_pkg::TotStackSize);

  logic [$clog2(cachepool_pkg::NumCores)-1:0] stack_addr_check;
  assign stack_addr_check = mem_req_chan[TotStack].addr[($clog2(cachepool_pkg::TotStackSize)-1)-:$clog2(cachepool_pkg::NumCores)];

  always_comb begin
    for (int i = 0; i < NrScalarXbarSlv; i ++) begin
      mem_req[i].q             = mem_req_chan [i];
      mem_req[i].q_valid       = mem_req_valid[i];
      mem_req[i].p_ready       = mem_rsp_ready[i];
      mem_req[i].q.user.is_fpu = (core_selected[i] == FPUMem);
      // Alter the address for sw stack
      if (i == TotStack) begin
        // Change the higher bits to core id
        // All cores need unique stack in shared stack region
        mem_req[i].q.addr[($clog2(cachepool_pkg::TotStackSize)-1)-:$clog2(cachepool_pkg::NumCores)] =
          hart_id_i[$clog2(cachepool_pkg::NumCores)-1:0];

      end

      mem_rsp_chan [i] = mem_rsp[i].p;
      mem_rsp_valid[i] = mem_rsp[i].p_valid;
      mem_req_ready[i] = mem_rsp[i].q_ready;
      mem_rsp_sel  [i] = (mem_rsp[i].p.user.is_fpu == FPUMem);
    end
  end

  assign data_req_o = mem_req[Periph];
  assign mem_rsp[Periph] = data_rsp_i;

  // Merge the L1 stack access with L1 memory access
  reqrsp_mux #(
    .NrPorts     (2                 ),
    .AddrWidth   (AddrWidth         ),
    .DataWidth   (DataWidth         ),
    .UserWidth   ($bits(tcdm_user_t)),
    .req_t       (dreq_t            ),
    .rsp_t       (drsp_t            ),
    // TODO(zarubaf): Wire-up to top-level.
    .RespDepth   (4                 ),
    .RegisterReq ({1'b0, 1'b0}      )
  ) i_spm_reqrsp_mux (
    .clk_i     (clk_i                                ),
    .rst_ni    (rst_ni                               ),
    .slv_req_i ({mem_req[MainMem], mem_req[TotStack]}),
    .slv_rsp_o ({mem_rsp[MainMem], mem_rsp[TotStack]}),
    .mst_req_o (merged_cache_dreq                    ),
    .mst_rsp_i (merged_cache_drsp                    ),
    .idx_o     (/*not connected*/                    )
  );

  // Stack SPM
  localparam int unsigned StackLatency    = 1;
  localparam int unsigned StackAddrWidth  = $clog2(SpmStackDepth);

  typedef logic [$clog2(NumSpatzOutstandingLoads)-1:0] reqid_t;
  typedef logic [StackAddrWidth-1:0]  tcdm_stack_addr_t;

  typedef struct packed {
    tcdm_user_t user;
    logic       valid;
    logic       write;
  } stack_meta_t;

  // Memory bank signals
  logic           stack_valid, stack_we;
  tcdm_stack_addr_t stack_add;
  strb_t          stack_be;
  data_t          stack_rdata, stack_wdata;

  // Meta infomation signals
  stack_meta_t stack_req_meta, stack_rsp_meta;

  // Converter/reg signals
  tcdm_req_t stack_req;
  tcdm_rsp_t stack_rsp;

  // Converter for buffering the response if xbar congested
  reqrsp_to_tcdm #(
    .AddrWidth    (AddrWidth          ),
    .DataWidth    (DataWidth          ),
    .BufDepth     (4                  ),
    .UserWidth    ($bits(tcdm_user_t) ),
    .reqrsp_req_t (dreq_t             ),
    .reqrsp_rsp_t (drsp_t             ),
    .tcdm_req_t   (tcdm_req_t         ),
    .tcdm_rsp_t   (tcdm_rsp_t         )
  ) i_core_to_stack (
    .clk_i        (clk_i              ),
    .rst_ni       (rst_ni             ),
    .reqrsp_req_i (mem_req[SpmStack]  ),
    .reqrsp_rsp_o (mem_rsp[SpmStack]  ),
    .tcdm_req_o   (stack_req          ),
    .tcdm_rsp_i   (stack_rsp          )
  );

  // Match the type for the memory bank
  assign stack_valid = stack_req.q_valid;
  assign stack_we    = stack_req.q.write;
  assign stack_add   = stack_req.q.addr[StackAddrWidth+1:2];
  assign stack_wdata = stack_req.q.data;
  assign stack_be    = stack_req.q.strb;

  assign stack_req_meta = '{
    user:  stack_req.q.user,
    valid: stack_req.q_valid,
    write: stack_req.q.write
  };

  assign stack_rsp.p.data  = stack_rdata;
  assign stack_rsp.p.user  = stack_rsp_meta.user;
  assign stack_rsp.p.write = stack_rsp_meta.write;
  assign stack_rsp.p_valid = stack_rsp_meta.valid;
  assign stack_rsp.q_ready = 1'b1;

  tc_sram_impl #(
    .NumWords  (SpmStackDepth ),
    .DataWidth (DataWidth     ),
    .ByteWidth (8             ),
    .NumPorts  (1             ),
    .Latency   (StackLatency  ),
    .SimInit   ("zeros"       )
  ) i_spm_mem  (
    .clk_i     (clk_i         ),
    .rst_ni    (rst_ni        ),
    .impl_i    ('0            ),
    .impl_o    (/* Unused */  ),
    .req_i     (stack_valid   ),
    .we_i      (stack_we      ),
    .addr_i    (stack_add     ),
    .wdata_i   (stack_wdata   ),
    .be_i      (stack_be      ),
    .rdata_o   (stack_rdata   )
  );

  shift_reg #(
    .dtype (stack_meta_t      ),
    .Depth (StackLatency      )
  ) i_req_meta_pipe (
    .clk_i (clk_i             ),
    .rst_ni(rst_ni            ),
    .d_i   (stack_req_meta    ),
    .d_o   (stack_rsp_meta    )
  );

  reqrsp_to_tcdm #(
    .AddrWidth    (AddrWidth          ),
    .DataWidth    (DataWidth          ),
    .BufDepth     (4                  ),
    .reqrsp_req_t (dreq_t             ),
    .reqrsp_rsp_t (drsp_t             ),
    .UserWidth    ($bits(tcdm_user_t) ),
    .tcdm_req_t   (tcdm_req_t         ),
    .tcdm_rsp_t   (tcdm_rsp_t         )
  ) i_reqrsp_to_tcdm (
    .clk_i        (clk_i                          ),
    .rst_ni       (rst_ni                         ),
    .reqrsp_req_i (merged_cache_dreq              ),
    .reqrsp_rsp_o (merged_cache_drsp              ),
    .tcdm_req_o   (tcdm_req_o[NumMemPortsPerSpatz]),
    .tcdm_rsp_i   (tcdm_rsp_i[NumMemPortsPerSpatz])
  );
  // Scalar/stack port: left on its existing unconditional-accept behavior for now.
  assign tcdm_rsp_ready_o[NumMemPortsPerSpatz] = 1'b1;

  // Core events for performance counters
  assign core_events_o.retired_instr     = snitch_events.retired_instr;
  assign core_events_o.retired_load      = snitch_events.retired_load;
  assign core_events_o.retired_i         = snitch_events.retired_i;
  assign core_events_o.retired_acc       = snitch_events.retired_acc;
  assign core_events_o.issue_fpu         = '0;
  assign core_events_o.issue_core_to_fpu = '0;
  assign core_events_o.issue_fpu_seq     = '0;

  // --------------------------
  // Tracer
  // --------------------------
`ifndef VERILATOR

  // pragma translate_off
  int           f;
  string        fn;
  logic  [63:0] cycle;

  `ASSERT(stack_overflow, mem_req_valid[TotStack] |-> (&stack_addr_check == 1'b1), clk_i, !rst_ni,
            "Core ID bits cannot be used for stack")

  // style-waive: DEBUG_PROBE: instruction tracer
  initial begin
    // We need to schedule the assignment into a safe region, otherwise
    // `hart_id_i` won't have a value assigned at the beginning of the first
    // delta cycle.
    /* verilator lint_off STMTDLY */
    @(posedge clk_i);
    /* verilator lint_on STMTDLY */
    $sformat(fn, "sim/bin/logs/core/trace_hart_%05x.dasm", hart_id_i);
    f = $fopen(fn, "w");
    $display("[Tracer] Logging Hart %d to %s", hart_id_i, fn);
  end

  // verilog_lint: waive-start always-ff-non-blocking
  // style-waive: DEBUG_PROBE: instruction tracer
  always_ff @(posedge clk_i) begin
    automatic string trace_entry;
    automatic string extras_str;
    automatic snitch_pkg::snitch_trace_port_t extras_snitch;
    automatic snitch_pkg::fpu_trace_port_t extras_fpu;
    automatic snitch_pkg::fpu_sequencer_trace_port_t extras_fpu_seq_out;

    if (rst_ni) begin
      extras_snitch = '{
        // State
        source      : snitch_pkg::SrcSnitch,
        stall       : i_snitch.stall,
        exception   : i_snitch.exception,
        // Decoding
        rs1         : i_snitch.rs1,
        rs2         : i_snitch.rs2,
        rd          : i_snitch.rd,
        is_load     : i_snitch.is_load,
        is_store    : i_snitch.is_store,
        is_branch   : i_snitch.is_branch,
        pc_d        : i_snitch.pc_d,
        // Operands
        opa         : i_snitch.opa,
        opb         : i_snitch.opb,
        opa_select  : i_snitch.opa_select,
        opb_select  : i_snitch.opb_select,
        write_rd    : i_snitch.write_rd,
        csr_addr    : i_snitch.inst_data_i[31:20],
        // Pipeline writeback
        writeback   : i_snitch.alu_writeback,
        // Load/Store
        gpr_rdata_1 : i_snitch.gpr_rdata[1],
        ls_size     : i_snitch.ls_size,
        ld_result_32: i_snitch.ld_result[31:0],
        lsu_rd      : i_snitch.lsu_rd,
        retire_load : i_snitch.retire_load,
        alu_result  : i_snitch.alu_result,
        // Atomics
        ls_amo      : i_snitch.ls_amo,
        // Accelerator
        retire_acc  : i_snitch.retire_acc,
        acc_pid     : i_snitch.acc_prsp_i.id,
        acc_pdata_32: i_snitch.acc_prsp_i.data[31:0],
        // FPU offload
        fpu_offload : (i_snitch.acc_qready_i && i_snitch.acc_qvalid_o && i_snitch.acc_qreq_o.addr == 0),
        is_seq_insn : '0
      };

      cycle++;
      // Trace snitch iff:
      // we are not stalled <==> we have issued and processed an instruction (including offloads)
      // OR we are retiring (issuing a writeback from) a load or accelerator instruction
      if (!i_snitch.stall || i_snitch.retire_load || i_snitch.retire_acc) begin
        $sformat(trace_entry, "%t %1d %8d 0x%h DASM(%h) #; %s\n",
          $time, cycle, i_snitch.priv_lvl_q, i_snitch.pc_q, i_snitch.inst_data_i,
          snitch_pkg::print_snitch_trace(extras_snitch));
        $fwrite(f, trace_entry);
      end
      if (FPEn) begin
        // Trace FPU on an accelerator handshake (instruction issued), or when an FPU result, LSU
        // result or bus value is ready to be written back to an FPR or the bus.
        if (extras_fpu.acc_q_hs || extras_fpu.fpu_out_hs
            || extras_fpu.lsu_q_hs || extras_fpu.fpr_we) begin
          $sformat(trace_entry, "%t %1d %8d 0x%h DASM(%h) #; %s\n",
            $time, cycle, i_snitch.priv_lvl_q, 32'hz, extras_fpu.op_in,
            snitch_pkg::print_fpu_trace(extras_fpu));
          $fwrite(f, trace_entry);
        end
      end
    end else begin
      cycle <= '0;
    end
  end

  // style-waive: DEBUG_PROBE: instruction tracer
  final begin
    $fclose(f);
  end

  // verilog_lint: waive-stop always-ff-non-blocking
  // pragma translate_on

  `ASSERT_INIT(BootAddrAligned, BootAddr[1:0] == 2'b00)

`ifndef TARGET_SYNTHESIS
  // Loop indices hoisted out of always/final blocks (debug-only).
  int unsigned dbg_wabal_p;
  int unsigned dbg_wabal_fp;

  // ---------------------------------------------------------------------
  // Per-port write-ack balance at the cachepool_cc <-> tile interface
  // (req side) AND at the FIFO push/pop level (downstream of tile interface).
  // ---------------------------------------------------------------------
  logic [TCDMPorts-1:0][63:0] cc_wreq_n;
  logic [TCDMPorts-1:0][63:0] cc_wack_n;
  logic [TCDMPorts-1:0][63:0] cc_wfifo_push_n;
  logic [TCDMPorts-1:0][63:0] cc_wfifo_pop_n;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cc_wreq_n       <= '0;
      cc_wack_n       <= '0;
      cc_wfifo_push_n <= '0;
      cc_wfifo_pop_n  <= '0;
    end else begin
      for (dbg_wabal_p = 0; dbg_wabal_p < TCDMPorts; dbg_wabal_p++) begin
        if (tcdm_req_o[dbg_wabal_p].q_valid && tcdm_rsp_i[dbg_wabal_p].q_ready &&
            tcdm_req_o[dbg_wabal_p].q.write)
          cc_wreq_n[dbg_wabal_p] <= cc_wreq_n[dbg_wabal_p] + 64'd1;
        if (tcdm_rsp_i[dbg_wabal_p].p_valid && tcdm_rsp_i[dbg_wabal_p].p.write)
          cc_wack_n[dbg_wabal_p] <= cc_wack_n[dbg_wabal_p] + 64'd1;
        // FIFO push side: any p_valid pushes; count those with write=1
        // Only Spatz ports have a FIFO
        if (dbg_wabal_p < NumMemPortsPerSpatz) begin
          if (spatz_mem_rsp_push[dbg_wabal_p] && tcdm_rsp_i[dbg_wabal_p].p.write)
            cc_wfifo_push_n[dbg_wabal_p] <= cc_wfifo_push_n[dbg_wabal_p] + 64'd1;
          if (spatz_mem_rsp_pop[dbg_wabal_p] && spatz_mem_fifo[dbg_wabal_p].write)
            cc_wfifo_pop_n[dbg_wabal_p] <= cc_wfifo_pop_n[dbg_wabal_p] + 64'd1;
        end
      end
    end
  end

  // style-waive: DEBUG_PROBE: write-ack balance check at end of simulation
  final begin
    for (dbg_wabal_fp = 0; dbg_wabal_fp < TCDMPorts; dbg_wabal_fp++) begin
      // Hard error: the cache failed to acknowledge a write that Spatz issued
      // (a genuinely lost write-ack).  Valid at EOC because the cache drains
      // all accepted requests even after Spatz goes idle.
      if (cc_wreq_n[dbg_wabal_fp] != cc_wack_n[dbg_wabal_fp]) begin
        $error("[CC-WR-BAL %m port %0d] req-rsp IMBALANCE  wreq=%0d wack=%0d diff=%0d",
               dbg_wabal_fp, cc_wreq_n[dbg_wabal_fp], cc_wack_n[dbg_wabal_fp],
               cc_wreq_n[dbg_wabal_fp] - cc_wack_n[dbg_wabal_fp]);
      end
      // A FIFO push-pop tail is benign after EOC (Spatz never pops the last acks); only a tail
      // deeper than the FIFO means pushes were lost to overflow.
      if (dbg_wabal_fp < NumMemPortsPerSpatz &&
          cc_wfifo_push_n[dbg_wabal_fp] != cc_wfifo_pop_n[dbg_wabal_fp]) begin
        if ((cc_wfifo_push_n[dbg_wabal_fp] - cc_wfifo_pop_n[dbg_wabal_fp])
            > 64'(SpatzRspFifoDepth)) begin
          $error({"[CC-WR-BAL %m port %0d] FIFO push-pop OVERFLOW-LEVEL  ",
                  "push_w=%0d pop_w=%0d  diff=%0d > depth=%0d (pushes lost)"},
                 dbg_wabal_fp, cc_wfifo_push_n[dbg_wabal_fp], cc_wfifo_pop_n[dbg_wabal_fp],
                 cc_wfifo_push_n[dbg_wabal_fp] - cc_wfifo_pop_n[dbg_wabal_fp], SpatzRspFifoDepth);
        end else begin
          $display({"[CC-WR-BAL %m port %0d] INFO benign EOC tail  push_w=%0d ",
                    "pop_w=%0d  diff=%0d (<= depth=%0d, acks abandoned at program end)"},
                   dbg_wabal_fp, cc_wfifo_push_n[dbg_wabal_fp], cc_wfifo_pop_n[dbg_wabal_fp],
                   cc_wfifo_push_n[dbg_wabal_fp] - cc_wfifo_pop_n[dbg_wabal_fp], SpatzRspFifoDepth);
        end
      end
    end
  end
`endif
`endif

endmodule
