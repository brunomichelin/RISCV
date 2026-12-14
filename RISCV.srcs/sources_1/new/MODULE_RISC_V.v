`timescale 1ns / 1ps

// Multicycle RV64I integer core. Memory requests remain asserted until ready.
// Addresses are byte-addressed; data reads return the containing aligned word.
// Stores use byte-lane strobes.
// Synchronous exceptions halt the core and report the standard cause/value.
module MODULE_RISC_V #(
    parameter [63:0] RESET_PC = 64'b0
) (
    input wire clk,
    input wire rst,

    output wire        imem_valid,
    output wire [63:0] imem_addr,
    input wire [31:0]  imem_rdata,
    input wire         imem_ready,

    output wire        dmem_valid,
    output wire        dmem_write,
    output wire [63:0] dmem_addr,
    output wire [63:0] dmem_wdata,
    output wire [7:0]  dmem_wstrb,
    input wire [63:0]  dmem_rdata,
    input wire         dmem_ready,

    output reg         halted,
    output reg         trap,
    output reg [63:0]  trap_cause,
    output reg [63:0]  trap_value,
    output reg [63:0]  program_counter
);

    localparam [1:0] STATE_FETCH = 2'd0;
    localparam [1:0] STATE_EXEC  = 2'd1;
    localparam [1:0] STATE_LOAD  = 2'd2;
    localparam [1:0] STATE_STORE = 2'd3;

    reg [1:0] state;
    reg [31:0] instruction;
    reg [63:0] registers [0:31];
    reg [63:0] memory_address;
    reg [63:0] memory_write_data;
    reg [7:0] memory_write_strobe;
    reg [4:0] memory_rd;
    reg [2:0] memory_funct3;
    reg [2:0] memory_offset;
    reg [63:0] shifted_read_data;
    reg [31:0] word_result;
    integer i;

    wire [6:0] opcode = instruction[6:0];
    wire [4:0] rd = instruction[11:7];
    wire [2:0] funct3 = instruction[14:12];
    wire [4:0] rs1 = instruction[19:15];
    wire [4:0] rs2 = instruction[24:20];
    wire [6:0] funct7 = instruction[31:25];
    wire [63:0] immediate_i = {{52{instruction[31]}}, instruction[31:20]};
    wire [63:0] immediate_s = {{52{instruction[31]}}, instruction[31:25], instruction[11:7]};
    wire [63:0] immediate_b = {{51{instruction[31]}}, instruction[31], instruction[7],
                               instruction[30:25], instruction[11:8], 1'b0};
    wire [63:0] immediate_u = {{32{instruction[31]}}, instruction[31:12], 12'b0};
    wire [63:0] immediate_j = {{43{instruction[31]}}, instruction[31], instruction[19:12],
                               instruction[20], instruction[30:21], 1'b0};
    wire [63:0] effective_load_address = registers[rs1] + immediate_i;
    wire [63:0] effective_store_address = registers[rs1] + immediate_s;
    wire [63:0] effective_jalr_target = (registers[rs1] + immediate_i) & 64'hfffffffffffffffe;
    wire [63:0] effective_jal_target = program_counter + immediate_j;
    wire [63:0] effective_branch_target = program_counter + immediate_b;
    wire [31:0] word_immediate_result = registers[rs1][31:0] + immediate_i[31:0];

    // The data-memory read bus supplies the aligned 64-bit word containing dmem_addr.
    assign imem_valid = (state == STATE_FETCH) && !halted && (program_counter[1:0] == 2'b00);
    assign imem_addr = program_counter;
    assign dmem_valid = (state == STATE_LOAD) || (state == STATE_STORE);
    assign dmem_write = (state == STATE_STORE);
    assign dmem_addr = memory_address;
    assign dmem_wdata = memory_write_data;
    assign dmem_wstrb = memory_write_strobe;

    always @* begin
        shifted_read_data = dmem_rdata >> (memory_offset * 8);
    end

    always @(posedge clk) begin
        if (rst) begin
            state <= STATE_FETCH;
            instruction <= 32'b0;
            program_counter <= RESET_PC;
            memory_address <= 64'b0;
            memory_write_data <= 64'b0;
            memory_write_strobe <= 8'b0;
            memory_rd <= 5'b0;
            memory_funct3 <= 3'b0;
            memory_offset <= 3'b0;
            halted <= 1'b0;
            trap <= 1'b0;
            trap_cause <= 64'b0;
            trap_value <= 64'b0;
            for (i = 0; i < 32; i = i + 1)
                registers[i] <= 64'b0;
        end else if (!halted) begin
            case (state)
                STATE_FETCH: begin
                    if (program_counter[1:0] != 2'b00) begin
                        trap <= 1'b1;
                        halted <= 1'b1;
                        trap_cause <= 64'd0;
                        trap_value <= program_counter;
                    end else if (imem_ready) begin
                        instruction <= imem_rdata;
                        state <= STATE_EXEC;
                    end
                end

                STATE_EXEC: begin
                    case (opcode)
                        7'b0110111: begin
                            if (rd != 5'b0)
                                registers[rd] <= immediate_u;
                            program_counter <= program_counter + 64'd4;
                            state <= STATE_FETCH;
                        end

                        7'b0010111: begin
                            if (rd != 5'b0)
                                registers[rd] <= program_counter + immediate_u;
                            program_counter <= program_counter + 64'd4;
                            state <= STATE_FETCH;
                        end

                        7'b1101111: begin
                            if (effective_jal_target[1:0] != 2'b00) begin
                                trap <= 1'b1;
                                halted <= 1'b1;
                                trap_cause <= 64'd0;
                                trap_value <= effective_jal_target;
                            end else begin
                                if (rd != 5'b0)
                                    registers[rd] <= program_counter + 64'd4;
                                program_counter <= effective_jal_target;
                                state <= STATE_FETCH;
                            end
                        end

                        7'b1100111: begin
                            if (funct3 == 3'b000) begin
                                if (effective_jalr_target[1]) begin
                                    trap <= 1'b1;
                                    halted <= 1'b1;
                                    trap_cause <= 64'd0;
                                    trap_value <= effective_jalr_target;
                                end else begin
                                    if (rd != 5'b0)
                                        registers[rd] <= program_counter + 64'd4;
                                    program_counter <= effective_jalr_target;
                                    state <= STATE_FETCH;
                                end
                            end else begin
                                trap <= 1'b1;
                                halted <= 1'b1;
                                trap_cause <= 64'd2;
                                trap_value <= {32'b0, instruction};
                            end
                        end

                        7'b1100011: begin
                            case (funct3)
                                3'b000: begin
                                    if (registers[rs1] == registers[rs2]) begin
                                        if (effective_branch_target[1]) begin
                                            trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd0;
                                            trap_value <= effective_branch_target;
                                        end else program_counter <= effective_branch_target;
                                    end else program_counter <= program_counter + 64'd4;
                                end
                                3'b001: begin
                                    if (registers[rs1] != registers[rs2]) begin
                                        if (effective_branch_target[1]) begin
                                            trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd0;
                                            trap_value <= effective_branch_target;
                                        end else program_counter <= effective_branch_target;
                                    end else program_counter <= program_counter + 64'd4;
                                end
                                3'b100: begin
                                    if ($signed(registers[rs1]) < $signed(registers[rs2])) begin
                                        if (effective_branch_target[1]) begin
                                            trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd0;
                                            trap_value <= effective_branch_target;
                                        end else program_counter <= effective_branch_target;
                                    end else program_counter <= program_counter + 64'd4;
                                end
                                3'b101: begin
                                    if ($signed(registers[rs1]) >= $signed(registers[rs2])) begin
                                        if (effective_branch_target[1]) begin
                                            trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd0;
                                            trap_value <= effective_branch_target;
                                        end else program_counter <= effective_branch_target;
                                    end else program_counter <= program_counter + 64'd4;
                                end
                                3'b110: begin
                                    if (registers[rs1] < registers[rs2]) begin
                                        if (effective_branch_target[1]) begin
                                            trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd0;
                                            trap_value <= effective_branch_target;
                                        end else program_counter <= effective_branch_target;
                                    end else program_counter <= program_counter + 64'd4;
                                end
                                3'b111: begin
                                    if (registers[rs1] >= registers[rs2]) begin
                                        if (effective_branch_target[1]) begin
                                            trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd0;
                                            trap_value <= effective_branch_target;
                                        end else program_counter <= effective_branch_target;
                                    end else program_counter <= program_counter + 64'd4;
                                end
                                default: begin
                                    trap <= 1'b1;
                                    halted <= 1'b1;
                                    trap_cause <= 64'd2;
                                    trap_value <= {32'b0, instruction};
                                end
                            endcase
                            if (funct3 == 3'b010 || funct3 == 3'b011) begin
                                trap <= 1'b1;
                                halted <= 1'b1;
                                trap_cause <= 64'd2;
                                trap_value <= {32'b0, instruction};
                            end else begin
                                state <= STATE_FETCH;
                            end
                        end

                        7'b0000011: begin
                            case (funct3)
                                3'b000, 3'b001, 3'b010, 3'b011, 3'b100, 3'b101, 3'b110: begin
                                    if (((funct3 == 3'b001 || funct3 == 3'b101) && effective_load_address[0]) ||
                                        ((funct3 == 3'b010 || funct3 == 3'b110) && |effective_load_address[1:0]) ||
                                        (funct3 == 3'b011 && |effective_load_address[2:0])) begin
                                        trap <= 1'b1;
                                        halted <= 1'b1;
                                        trap_cause <= 64'd4;
                                        trap_value <= effective_load_address;
                                    end else begin
                                        memory_address <= effective_load_address;
                                        memory_offset <= effective_load_address[2:0];
                                        memory_rd <= rd;
                                        memory_funct3 <= funct3;
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_LOAD;
                                    end
                                end
                                default: begin
                                    trap <= 1'b1;
                                    halted <= 1'b1;
                                    trap_cause <= 64'd2;
                                    trap_value <= {32'b0, instruction};
                                end
                            endcase
                        end

                        7'b0100011: begin
                            case (funct3)
                                3'b000, 3'b001, 3'b010, 3'b011: begin
                                    if (((funct3 == 3'b001) && effective_store_address[0]) ||
                                        ((funct3 == 3'b010) && |effective_store_address[1:0]) ||
                                        ((funct3 == 3'b011) && |effective_store_address[2:0])) begin
                                        trap <= 1'b1;
                                        halted <= 1'b1;
                                        trap_cause <= 64'd6;
                                        trap_value <= effective_store_address;
                                    end else begin
                                        memory_address <= effective_store_address;
                                        memory_offset <= effective_store_address[2:0];
                                        memory_write_data <= registers[rs2] << (effective_store_address[2:0] * 8);
                                        case (funct3)
                                            3'b000: memory_write_strobe <= 8'b00000001 << effective_store_address[2:0];
                                            3'b001: memory_write_strobe <= 8'b00000011 << effective_store_address[2:0];
                                            3'b010: memory_write_strobe <= 8'b00001111 << effective_store_address[2:0];
                                            default: memory_write_strobe <= 8'b11111111;
                                        endcase
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_STORE;
                                    end
                                end
                                default: begin
                                    trap <= 1'b1;
                                    halted <= 1'b1;
                                    trap_cause <= 64'd2;
                                    trap_value <= {32'b0, instruction};
                                end
                            endcase
                        end

                        7'b0010011: begin
                            case (funct3)
                                3'b000: begin
                                    if (rd != 5'b0) registers[rd] <= registers[rs1] + immediate_i;
                                    program_counter <= program_counter + 64'd4;
                                    state <= STATE_FETCH;
                                end
                                3'b010: begin
                                    if (rd != 5'b0) registers[rd] <= ($signed(registers[rs1]) < $signed(immediate_i));
                                    program_counter <= program_counter + 64'd4;
                                    state <= STATE_FETCH;
                                end
                                3'b011: begin
                                    if (rd != 5'b0) registers[rd] <= (registers[rs1] < immediate_i);
                                    program_counter <= program_counter + 64'd4;
                                    state <= STATE_FETCH;
                                end
                                3'b100: begin
                                    if (rd != 5'b0) registers[rd] <= registers[rs1] ^ immediate_i;
                                    program_counter <= program_counter + 64'd4;
                                    state <= STATE_FETCH;
                                end
                                3'b110: begin
                                    if (rd != 5'b0) registers[rd] <= registers[rs1] | immediate_i;
                                    program_counter <= program_counter + 64'd4;
                                    state <= STATE_FETCH;
                                end
                                3'b111: begin
                                    if (rd != 5'b0) registers[rd] <= registers[rs1] & immediate_i;
                                    program_counter <= program_counter + 64'd4;
                                    state <= STATE_FETCH;
                                end
                                3'b001: begin
                                    if (instruction[31:26] == 6'b000000) begin
                                        if (rd != 5'b0) registers[rd] <= registers[rs1] << instruction[25:20];
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_FETCH;
                                    end else begin
                                        trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                    end
                                end
                                3'b101: begin
                                    if (instruction[31:26] == 6'b000000 || instruction[31:26] == 6'b010000) begin
                                        if (rd != 5'b0)
                                            registers[rd] <= (instruction[31:26] == 6'b010000) ?
                                                $signed(registers[rs1]) >>> instruction[25:20] :
                                                registers[rs1] >> instruction[25:20];
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_FETCH;
                                    end else begin
                                        trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                    end
                                end
                                default: begin
                                    trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                end
                            endcase
                        end

                        7'b0110011: begin
                            case (funct3)
                                3'b000: begin
                                    if (funct7 == 7'b0000000) begin
                                        if (rd != 5'b0) registers[rd] <= registers[rs1] + registers[rs2];
                                    end else if (funct7 == 7'b0100000) begin
                                        if (rd != 5'b0) registers[rd] <= registers[rs1] - registers[rs2];
                                    end else begin
                                        trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                    end
                                    if (funct7 == 7'b0000000 || funct7 == 7'b0100000) begin
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_FETCH;
                                    end
                                end
                                3'b001, 3'b010, 3'b011, 3'b100, 3'b110, 3'b111: begin
                                    if (funct7 == 7'b0000000) begin
                                        if (rd != 5'b0) begin
                                            case (funct3)
                                                3'b001: registers[rd] <= registers[rs1] << registers[rs2][5:0];
                                                3'b010: registers[rd] <= ($signed(registers[rs1]) < $signed(registers[rs2]));
                                                3'b011: registers[rd] <= (registers[rs1] < registers[rs2]);
                                                3'b100: registers[rd] <= registers[rs1] ^ registers[rs2];
                                                3'b110: registers[rd] <= registers[rs1] | registers[rs2];
                                                default: registers[rd] <= registers[rs1] & registers[rs2];
                                            endcase
                                        end
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_FETCH;
                                    end else if (funct3 == 3'b101 &&
                                                 (funct7 == 7'b0000000 || funct7 == 7'b0100000)) begin
                                        if (rd != 5'b0)
                                            registers[rd] <= (funct7 == 7'b0100000) ?
                                                $signed(registers[rs1]) >>> registers[rs2][5:0] :
                                                registers[rs1] >> registers[rs2][5:0];
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_FETCH;
                                    end else begin
                                        trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                    end
                                end
                                default: begin
                                    trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                end
                            endcase
                        end

                        7'b0011011: begin
                            case (funct3)
                                3'b000: begin
                                    if (rd != 5'b0)
                                        registers[rd] <= {{32{word_immediate_result[31]}}, word_immediate_result};
                                    program_counter <= program_counter + 64'd4;
                                    state <= STATE_FETCH;
                                end
                                3'b001: begin
                                    if (funct7 == 7'b0000000) begin
                                        word_result = registers[rs1][31:0] << instruction[24:20];
                                        if (rd != 5'b0) registers[rd] <= {{32{word_result[31]}}, word_result};
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_FETCH;
                                    end else begin
                                        trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                    end
                                end
                                3'b101: begin
                                    if (funct7 == 7'b0000000 || funct7 == 7'b0100000) begin
                                        word_result = (funct7 == 7'b0100000) ?
                                            $signed(registers[rs1][31:0]) >>> instruction[24:20] :
                                            registers[rs1][31:0] >> instruction[24:20];
                                        if (rd != 5'b0) registers[rd] <= {{32{word_result[31]}}, word_result};
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_FETCH;
                                    end else begin
                                        trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                    end
                                end
                                default: begin
                                    trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                end
                            endcase
                        end

                        7'b0111011: begin
                            case (funct3)
                                3'b000: begin
                                    if (funct7 == 7'b0000000)
                                        word_result = registers[rs1][31:0] + registers[rs2][31:0];
                                    else if (funct7 == 7'b0100000)
                                        word_result = registers[rs1][31:0] - registers[rs2][31:0];
                                    else begin
                                        trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                    end
                                    if (funct7 == 7'b0000000 || funct7 == 7'b0100000) begin
                                        if (rd != 5'b0) registers[rd] <= {{32{word_result[31]}}, word_result};
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_FETCH;
                                    end
                                end
                                3'b001: begin
                                    if (funct7 == 7'b0000000) begin
                                        word_result = registers[rs1][31:0] << instruction[24:20];
                                        if (rd != 5'b0) registers[rd] <= {{32{word_result[31]}}, word_result};
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_FETCH;
                                    end else begin
                                        trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                    end
                                end
                                3'b101: begin
                                    if (funct7 == 7'b0000000 || funct7 == 7'b0100000) begin
                                        word_result = (funct7 == 7'b0100000) ?
                                            $signed(registers[rs1][31:0]) >>> instruction[24:20] :
                                            registers[rs1][31:0] >> instruction[24:20];
                                        if (rd != 5'b0) registers[rd] <= {{32{word_result[31]}}, word_result};
                                        program_counter <= program_counter + 64'd4;
                                        state <= STATE_FETCH;
                                    end else begin
                                        trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                    end
                                end
                                default: begin
                                    trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                                end
                            endcase
                        end

                        7'b0001111: begin
                            if (funct3 == 3'b000 || funct3 == 3'b001) begin
                                program_counter <= program_counter + 64'd4;
                                state <= STATE_FETCH;
                            end else begin
                                trap <= 1'b1; halted <= 1'b1; trap_cause <= 64'd2; trap_value <= {32'b0, instruction};
                            end
                        end

                        7'b1110011: begin
                            if (instruction == 32'h00000073) begin
                                trap <= 1'b1;
                                halted <= 1'b1;
                                trap_cause <= 64'd11;
                                trap_value <= 64'b0;
                            end else if (instruction == 32'h00100073) begin
                                trap <= 1'b1;
                                halted <= 1'b1;
                                trap_cause <= 64'd3;
                                trap_value <= program_counter;
                            end else begin
                                trap <= 1'b1;
                                halted <= 1'b1;
                                trap_cause <= 64'd2;
                                trap_value <= {32'b0, instruction};
                            end
                        end

                        default: begin
                            trap <= 1'b1;
                            halted <= 1'b1;
                            trap_cause <= 64'd2;
                            trap_value <= {32'b0, instruction};
                        end
                    endcase
                end

                STATE_LOAD: begin
                    if (dmem_ready) begin
                        if (memory_rd != 5'b0) begin
                            case (memory_funct3)
                                3'b000: registers[memory_rd] <= {{56{shifted_read_data[7]}}, shifted_read_data[7:0]};
                                3'b001: registers[memory_rd] <= {{48{shifted_read_data[15]}}, shifted_read_data[15:0]};
                                3'b010: registers[memory_rd] <= {{32{shifted_read_data[31]}}, shifted_read_data[31:0]};
                                3'b011: registers[memory_rd] <= dmem_rdata;
                                3'b100: registers[memory_rd] <= {56'b0, shifted_read_data[7:0]};
                                3'b101: registers[memory_rd] <= {48'b0, shifted_read_data[15:0]};
                                default: registers[memory_rd] <= {32'b0, shifted_read_data[31:0]};
                            endcase
                        end
                        state <= STATE_FETCH;
                    end
                end

                STATE_STORE: begin
                    if (dmem_ready)
                        state <= STATE_FETCH;
                end

                default: begin
                    trap <= 1'b1;
                    halted <= 1'b1;
                    trap_cause <= 64'd2;
                    trap_value <= {32'b0, instruction};
                end
            endcase
        end
    end

endmodule
