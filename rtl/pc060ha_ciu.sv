//============================================================================
// pc060ha_ciu.sv - Taito PC060HA "CIU" 68000<->Z80 communication chip
//
// Reimplementation of the mode/nibble handshake used by MAME's
// tc0140syt_device / pc060ha_device (src/mame/shared/taitosnd.cpp). Mode
// ranges, side effects, nibble masking and the auto-incrementing mode
// pointers all follow that source.
//
// Each side has its own mode pointer, set by a dedicated port-select write,
// selecting which of four nibble-wide slots the next data access touches.
// The pointer auto-increments after each mode 0-3 access, so an 8-bit
// command is sent as two consecutive nibble writes: mode 0 (plain), then
// mode 1 (which sets the "full" flag and requests the Z80's NMI).
//
// Mode 4 is special. Master side: a write pulses the Z80 reset line
// (low nibble nonzero = assert), a read returns the status byte. Slave side:
// mode 4 is a no-op, modes 5/6 disable/enable the NMI output.
//
// Only the low nibble of each data byte is used.
//============================================================================

module pc060ha_ciu
(
	input        clk,
	input        reset,

	// ---- Master (68000) side --------------------------------------------
	input        m_port_cs,   // 0x3E0000-0x3E0001 window (mode select, write-only)
	input        m_comm_cs,   // 0x3E0002-0x3E0003 window (data, r/w)
	input        m_wr,        // level, asserted for the whole 68000 write cycle
	input        m_rd,        // level, asserted for the whole 68000 read cycle
	input  [7:0] m_din,
	output [7:0] m_dout,

	// ---- Slave (Z80) side --------------------------------------------------
	input        s_port_cs,   // 0xA000 (mode select, write-only)
	input        s_comm_cs,   // 0xA001 (data, r/w)
	input        s_wr,
	input        s_rd,
	input  [7:0] s_din,
	output [7:0] s_dout,

	output       slave_nmi,    // active-high -> z80_sound_wrapper.nmi_req
	output       slave_reset,  // active-high -> z80_sound_wrapper.cpu_reset_req

	// Assembled sound command, an observation port for ym_script_player.sv.
	// Reading it changes nothing about the mailbox.
	output reg       cmd_stb,  // one clk pulse when a full command has landed
	output reg [7:0] cmd_byte  // {slot1, slot0}
);

reg [3:0] mainmode, submode;
reg [3:0] status;             // bit0 PORT01_FULL, bit1 PORT23_FULL,
                               // bit2 PORT01_FULL_MASTER, bit3 PORT23_FULL_MASTER
reg       nmi_enabled;
reg       slave_reset_r;
reg [3:0] slavedata  [0:3];   // master -> slave mailbox slots
reg [3:0] masterdata [0:3];   // slave -> master mailbox slots

//------------------------------------------------------------------------
// One-shot access strobes, fired on the FALLING edge of each bus cycle.
//
// The cs/wr/rd inputs are levels held for a whole multi-cycle transaction,
// so side effects must be one-shots. The edge is not a free choice: read
// data is combinational off mainmode/submode, so a rising-edge strobe
// advances the pointer while the requesting CPU is still several cycles
// away from latching, and the bus shows the NEXT slot by the time it does.
// T80s.vhd asserts RD_n at TState 1 but latches DI_Reg at TState 2 -- a
// full cen period later, which at the sound Z80's clk_sys/12 enable is 12
// clk_sys cycles. Firing on the falling edge holds the data stable across
// the entire sampling window regardless of requester speed.
// jtrastan_pc060.v:176 gates its side effects the same way (~cs & csl).
//
// There is no read-acknowledge to key off instead -- this interface carries
// only levels (see rtl/z80_bus_decoder.sv), so end-of-cycle IS the falling
// edge. sim/tb_ciu_readtiming.sv covers every sample delay from 2 upward.
//------------------------------------------------------------------------
wire mp_w_lvl = m_port_cs & m_wr;
wire mc_w_lvl = m_comm_cs & m_wr;
wire mc_r_lvl = m_comm_cs & m_rd;
wire sp_w_lvl = s_port_cs & s_wr;
wire sc_w_lvl = s_comm_cs & s_wr;
wire sc_r_lvl = s_comm_cs & s_rd;

reg mp_w_d, mc_w_d, mc_r_d, sp_w_d, sc_w_d, sc_r_d;
always @(posedge clk) begin
	mp_w_d <= mp_w_lvl;
	mc_w_d <= mc_w_lvl;
	mc_r_d <= mc_r_lvl;
	sp_w_d <= sp_w_lvl;
	sc_w_d <= sc_w_lvl;
	sc_r_d <= sc_r_lvl;
end

wire mp_w_strobe = ~mp_w_lvl & mp_w_d;
wire mc_w_strobe = ~mc_w_lvl & mc_w_d;
wire mc_r_strobe = ~mc_r_lvl & mc_r_d;
wire sp_w_strobe = ~sp_w_lvl & sp_w_d;
wire sc_w_strobe = ~sc_w_lvl & sc_w_d;
wire sc_r_strobe = ~sc_r_lvl & sc_r_d;

// Write data must be captured while the bus cycle is still up: the strobe
// fires one cycle after the CPU releases cs/wr, by which point a real bus
// has released the data lines too. Reads need no equivalent -- they take
// their value from the mailbox, not the bus.
reg [3:0] mp_w_data, mc_w_data, sp_w_data, sc_w_data;
always @(posedge clk) begin
	if (mp_w_lvl) mp_w_data <= m_din[3:0];
	if (mc_w_lvl) mc_w_data <= m_din[3:0];
	if (sp_w_lvl) sp_w_data <= s_din[3:0];
	if (sc_w_lvl) sc_w_data <= s_din[3:0];
end

//------------------------------------------------------------------------
// Combinational read data -- value only. Side effects are applied by the
// strobes below and take effect for the next access.
//------------------------------------------------------------------------
reg [7:0] m_dout_r, s_dout_r;

always_comb begin
	case (mainmode)
		4'd0:    m_dout_r = {4'h0, masterdata[0]};
		4'd1:    m_dout_r = {4'h0, masterdata[1]};
		4'd2:    m_dout_r = {4'h0, masterdata[2]};
		4'd3:    m_dout_r = {4'h0, masterdata[3]};
		4'd4:    m_dout_r = {4'h0, status};
		default: m_dout_r = 8'h00;
	endcase
end
assign m_dout = m_dout_r;

always_comb begin
	case (submode)
		4'd0:    s_dout_r = {4'h0, slavedata[0]};
		4'd1:    s_dout_r = {4'h0, slavedata[1]};
		4'd2:    s_dout_r = {4'h0, slavedata[2]};
		4'd3:    s_dout_r = {4'h0, slavedata[3]};
		4'd4:    s_dout_r = {4'h0, status};
		default: s_dout_r = 8'h00;
	endcase
end
assign s_dout = s_dout_r;

//------------------------------------------------------------------------
// Side effects, one clk cycle per real access.
//------------------------------------------------------------------------
always @(posedge clk) begin
	if (reset) begin
		mainmode <= 4'd0;
		submode  <= 4'd0;
		status   <= 4'd0;
		nmi_enabled <= 1'b0;
		slave_reset_r <= 1'b0;
		slavedata[0] <= 4'd0; slavedata[1] <= 4'd0; slavedata[2] <= 4'd0; slavedata[3] <= 4'd0;
		masterdata[0] <= 4'd0; masterdata[1] <= 4'd0; masterdata[2] <= 4'd0; masterdata[3] <= 4'd0;
	end else begin
		// ---- Master (68000) side ----
		if (mp_w_strobe) mainmode <= mp_w_data;

		if (mc_w_strobe) begin
			case (mainmode)
				4'd0: begin slavedata[0] <= mc_w_data; mainmode <= mainmode + 4'd1; end
				4'd1: begin slavedata[1] <= mc_w_data; mainmode <= mainmode + 4'd1; status[0] <= 1'b1; end
				4'd2: begin slavedata[2] <= mc_w_data; mainmode <= mainmode + 4'd1; end
				4'd3: begin slavedata[3] <= mc_w_data; mainmode <= mainmode + 4'd1; status[1] <= 1'b1; end
				4'd4: slave_reset_r <= (mc_w_data != 4'd0); // hi-lo transition resets the Z80
				default: ;                                  // modes 5-15: no-op
			endcase
		end

		if (mc_r_strobe) begin
			case (mainmode)
				4'd0: mainmode <= mainmode + 4'd1;
				4'd1: begin status[2] <= 1'b0; mainmode <= mainmode + 4'd1; end
				4'd2: mainmode <= mainmode + 4'd1;
				4'd3: begin status[3] <= 1'b0; mainmode <= mainmode + 4'd1; end
				default: ;                                   // mode 4 (status): no side effect
			endcase
		end

		// ---- Slave (Z80) side ----
		if (sp_w_strobe) submode <= sp_w_data;

		if (sc_w_strobe) begin
			case (submode)
				4'd0: begin masterdata[0] <= sc_w_data; submode <= submode + 4'd1; end
				4'd1: begin masterdata[1] <= sc_w_data; submode <= submode + 4'd1; status[2] <= 1'b1; end
				4'd2: begin masterdata[2] <= sc_w_data; submode <= submode + 4'd1; end
				4'd3: begin masterdata[3] <= sc_w_data; submode <= submode + 4'd1; status[3] <= 1'b1; end
				4'd5: nmi_enabled <= 1'b0;
				4'd6: nmi_enabled <= 1'b1;
				default: ;                                    // mode 4: no-op
			endcase
		end

		if (sc_r_strobe) begin
			case (submode)
				4'd0: submode <= submode + 4'd1;
				4'd1: begin status[0] <= 1'b0; submode <= submode + 4'd1; end
				4'd2: submode <= submode + 4'd1;
				4'd3: begin status[1] <= 1'b0; submode <= submode + 4'd1; end
				default: ;
			endcase
		end
	end
end

// NMI while there is unread master->slave data and the slave has enabled
// NMI reception (mode 6).
assign slave_nmi   = nmi_enabled & (status[0] | status[1]);
assign slave_reset = slave_reset_r;

//------------------------------------------------------------------------
// Assembled sound command.
//
// Byte order is the game's own, read from its Z80 ROM (b22-14.43 at 0x008C,
// inside the NMI handler): two reads of $A001 with the CIU auto-incrementing
// between them, the second nibble rotated into the high half, giving
// {slot1, slot0}. The command is complete when the mode-1 write lands -- the
// same write that sets PORT01_FULL and pulls NMI.
//
// Modes 2/3 are the second mailbox channel; the driver assembles it
// identically at 0x00AA-0x00B8, so it is treated the same way here.
//------------------------------------------------------------------------
always @(posedge clk) begin
	cmd_stb <= 1'b0;
	if (reset) begin
		cmd_byte <= 8'd0;
	end else if (mc_w_strobe) begin
		if (mainmode == 4'd1) begin
			cmd_byte <= {mc_w_data, slavedata[0]};
			cmd_stb  <= 1'b1;
		end else if (mainmode == 4'd3) begin
			cmd_byte <= {mc_w_data, slavedata[2]};
			cmd_stb  <= 1'b1;
		end
	end
end

endmodule
