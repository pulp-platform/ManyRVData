// Copyright 2025 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51

// Description: Merges N parallel TCDM ports into a single flow.
//
// Requests are arbitrated round-robin and leave with a fresh user.req_id from a table of RobDepth
// entries; each entry remembers the input port and the original req_id, so every response goes
// back to its port with its own req_id restored. The merged port never carries two outstanding
// requests with the same req_id, whatever the inputs send (e.g. the harts of one core complex,
// which share user.core_id). A request waits while no table entry is free.
//
// Author: Diyou Shen         <dishen@iis.ee.ethz.ch>
// Author: Matheus Cavalcante <matheusd@iis.ee.ethz.ch>

`include "common_cells/registers.svh"
`include "common_cells/assertions.svh"

module tcdm_id_remapper #(
  parameter int unsigned NumIn           = 2,
  parameter int unsigned IdWidth         = 1,
  parameter int unsigned RobDepth        = 2 ** IdWidth,
  parameter type         tcdm_req_t      = logic,
  parameter type         tcdm_rsp_t      = logic,
  parameter type         tcdm_req_chan_t = logic,
  parameter type         tcdm_rsp_chan_t = logic,
  // Dependent parameters, do not override
  parameter int unsigned InIdxWidth      = (NumIn > 1) ? $clog2(NumIn) : 1
) (
  input  logic                  clk_i,
  input  logic                  rst_ni,
  // Input ports
  input  tcdm_req_t [NumIn-1:0] slv_req_i,
  output tcdm_rsp_t [NumIn-1:0] slv_rsp_o,
  input  logic      [NumIn-1:0] slv_rsp_ready_i,
  // Merged port
  output tcdm_req_t             mst_req_o,
  /// Input port of mst_req_o (stable while it waits for q_ready)
  output logic [InIdxWidth-1:0] mst_idx_o,
  input  tcdm_rsp_t             mst_rsp_i,
  output logic                  mst_rsp_ready_o
);

  if (NumIn == 1) begin : gen_single_port
    assign mst_req_o          = slv_req_i[0];
    assign mst_idx_o          = '0;
    assign slv_rsp_o[0]       = mst_rsp_i;
    assign mst_rsp_ready_o    = slv_rsp_ready_i[0];
  end else begin : gen_remapper
    typedef logic [IdWidth-1:0]    id_t;
    typedef logic [InIdxWidth-1:0] in_idx_t;

    // ID table: one entry per merged req_id
    logic    [RobDepth-1:0] id_used_d, id_used_q;
    in_idx_t [RobDepth-1:0] id_port_d, id_port_q;
    id_t     [RobDepth-1:0] id_orig_d, id_orig_q;

    `FF(id_used_q, id_used_d, '0)
    `FF(id_port_q, id_port_d, '0)
    `FF(id_orig_q, id_orig_d, '0)

    /////////////
    // Request //
    /////////////

    tcdm_req_chan_t [NumIn-1:0] in_q;
    logic           [NumIn-1:0] in_q_valid, in_q_ready;

    for (genvar p = 0; p < NumIn; p++) begin : gen_in_unpack
      assign in_q[p]       = slv_req_i[p].q;
      assign in_q_valid[p] = slv_req_i[p].q_valid;
    end

    tcdm_req_chan_t arb_q;
    logic           arb_valid, arb_ready;
    in_idx_t        arb_idx;

    rr_arb_tree #(
      .NumIn     (NumIn          ),
      .DataType  (tcdm_req_chan_t),
      .AxiVldRdy (1'b1           ),
      .LockIn    (1'b1           )
    ) i_req_arb (
      .clk_i  (clk_i     ),
      .rst_ni (rst_ni    ),
      .flush_i(1'b0      ),
      .rr_i   ('0        ),
      .req_i  (in_q_valid),
      .gnt_o  (in_q_ready),
      .data_i (in_q      ),
      .gnt_i  (arb_ready ),
      .req_o  (arb_valid ),
      .data_o (arb_q     ),
      .idx_o  (arb_idx   )
    );

    // Lowest free entry. A request that waits for q_ready keeps the req_id it was offered with:
    // entries are only taken by this port, so the held one stays free until the handshake.
    logic [$clog2(RobDepth)-1:0] free_entry;
    id_t                         free_id, id_sel, id_held_q;
    logic                        no_free_id, hold_d, hold_q;

    lzc #(
      .WIDTH(RobDepth),
      .MODE (1'b0    )
    ) i_free_id_lzc (
      .in_i   (~id_used_q),
      .cnt_o  (free_entry),
      .empty_o(no_free_id)
    );

    assign free_id   = id_t'(free_entry);
    assign id_sel    = hold_q ? id_held_q : free_id;
    assign mst_idx_o = arb_idx;

    always_comb begin : req_comb
      mst_req_o.q             = arb_q;
      mst_req_o.q.user.req_id = id_sel;
      mst_req_o.q_valid       = arb_valid & (hold_q | ~no_free_id);
      arb_ready               = mst_rsp_i.q_ready & (hold_q | ~no_free_id);
    end

    assign hold_d = mst_req_o.q_valid & ~mst_rsp_i.q_ready;

    `FF(hold_q, hold_d, 1'b0)
    `FFL(id_held_q, id_sel, mst_req_o.q_valid, '0)

    //////////////
    // Response //
    //////////////

    id_t     rsp_id;
    in_idx_t rsp_port;

    assign rsp_id   = mst_rsp_i.p.user.req_id;
    assign rsp_port = id_port_q[rsp_id];

    always_comb begin : rsp_comb
      mst_rsp_ready_o = 1'b0;
      for (int unsigned p = 0; p < NumIn; p++) begin
        slv_rsp_o[p].p             = mst_rsp_i.p;
        slv_rsp_o[p].p.user.req_id = id_orig_q[rsp_id];
        slv_rsp_o[p].p_valid       = mst_rsp_i.p_valid & (rsp_port == in_idx_t'(p));
        slv_rsp_o[p].q_ready       = in_q_ready[p];
        if (rsp_port == in_idx_t'(p)) begin
          mst_rsp_ready_o = slv_rsp_ready_i[p];
        end
      end
    end

    //////////////
    // ID table //
    //////////////

    always_comb begin : id_table_comb
      id_used_d = id_used_q;
      id_port_d = id_port_q;
      id_orig_d = id_orig_q;
      if (mst_rsp_i.p_valid && mst_rsp_ready_o) begin
        id_used_d[rsp_id] = 1'b0;
      end
      if (mst_req_o.q_valid && mst_rsp_i.q_ready) begin
        id_used_d[id_sel] = 1'b1;
        id_port_d[id_sel] = arb_idx;
        id_orig_d[id_sel] = arb_q.user.req_id;
      end
    end

    `ASSERT_INIT(IdWidthMatch, IdWidth == $bits(arb_q.user.req_id))
    `ASSERT_INIT(RobDepthFits, RobDepth <= 2 ** IdWidth && RobDepth > 1)
    `ASSERT(RspIdUsed, mst_rsp_i.p_valid |-> id_used_q[rsp_id])
  end

endmodule
