`timescale 1ns / 1ps

// ============================================================
// SYNCHRONOUS FIFO  (used by the UART TX and RX paths)
//
// DEPTH must be a power of 2. First-word-fall-through:
// rd_data always shows the oldest entry while !empty.
// Writes when full and reads when empty are ignored.
// ============================================================

module sync_fifo #(

    parameter WIDTH = 8,
    parameter DEPTH = 8

) (

    input  wire             clk,
    input  wire             rst_n,

    input  wire             wr_en,
    input  wire [WIDTH-1:0] wr_data,

    input  wire             rd_en,
    output wire [WIDTH-1:0] rd_data,

    output wire             full,
    output wire             empty,
    output reg  [$clog2(DEPTH):0] count

);

localparam AW = $clog2(DEPTH);

reg [WIDTH-1:0] mem [0:DEPTH-1];
reg [AW-1:0]    wr_ptr;
reg [AW-1:0]    rd_ptr;

wire do_write = wr_en && !full;
wire do_read  = rd_en && !empty;

assign full    = (count == DEPTH);
assign empty   = (count == 0);
assign rd_data = mem[rd_ptr];

always @(posedge clk or negedge rst_n) begin

    if (!rst_n) begin
        wr_ptr <= 0;
        rd_ptr <= 0;
        count  <= 0;
    end

    else begin

        if (do_write) begin
            mem[wr_ptr] <= wr_data;
            wr_ptr      <= wr_ptr + 1'b1;
        end

        if (do_read)
            rd_ptr <= rd_ptr + 1'b1;

        case ({do_write, do_read})
            2'b10:   count <= count + 1'b1;
            2'b01:   count <= count - 1'b1;
            default: count <= count;
        endcase

    end

end

endmodule
