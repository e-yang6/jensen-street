module project (CLOCK_50, SW, KEY, HEX0, HEX1, VGA_R, VGA_G, VGA_B, VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N, VGA_CLK);
	input CLOCK_50;
	input [9:0] SW;
	input [1:0] KEY;
	output [6:0] HEX0, HEX1;
	output [7:0] VGA_R, VGA_G, VGA_B;
   output VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N, VGA_CLK;

   reg key_sync1, key_sync2, pause_sync1, pause;
   wire place, ready;
   wire take_manual, take_feed, feed_valid, feed_side;
	
	wire [2:0] feed_price;
	reg manual_pending, manual_side;
	reg [2:0] manual_price;
	
	wire add, remove, book_side;
	wire [2:0] book_price;
	wire [31:0] buy, sell;
	wire [2:0] bid, ask;
	wire has_bid, has_ask;
	
	wire [7:0] x;
	wire [6:0] y;
   wire [23:0] colour;
   wire plot, start, draw_accept;
   reg first_draw;
   reg [31:0] draw_buy, draw_sell;
	
	// ---------------- Partner A (Ethan): orders, matching and HEX ----------------

	// Two flip-flops bring KEY[1] and SW[7] into the 50 MHz clock domain.
   always @(posedge CLOCK_50)
       if (!KEY[0])
       begin
           key_sync1 <= 1'b1;
           key_sync2 <= 1'b1;
           pause_sync1 <= 1'b1;
          pause <= 1'b1;
       end
       else
       begin
           key_sync1 <= KEY[1];
           key_sync2 <= key_sync1;
           pause_sync1 <= SW[7];
           pause <= pause_sync1;
       end
		 
   key_edge U0 (key_sync2, CLOCK_50, KEY[0], place);
	
   // A manual order waits in manual_pending until the matcher is ready.
   // Manual orders go before ROM orders.
	assign take_manual = ready & manual_pending;
   assign take_feed = ready & ~manual_pending & ~place & feed_valid;
	
   always @(posedge CLOCK_50)
       if (!KEY[0])
       begin
           manual_pending <= 1'b0;
           manual_side <= 1'b0;
           manual_price <= 3'b000;
       end
       else if (place && (!manual_pending || take_manual))
       begin
           manual_pending <= 1'b1;
           manual_side <= SW[9];
           manual_price <= SW[2:0];
       end
       else if (take_manual)
           manual_pending <= 1'b0;

    market_feed F (CLOCK_50, KEY[0], pause, take_feed, feed_valid, feed_side, feed_price);

    matching_fsm M (CLOCK_50, KEY[0], take_manual | take_feed,
        take_manual ? manual_side : feed_side,
        take_manual ? manual_price : feed_price,
        bid, has_bid, ask, has_ask, ready, add, remove, book_side, book_price);

    order_book U1 (add, remove, book_side, book_price, CLOCK_50, KEY[0], buy, sell);
    best_price U2 (buy, sell, bid, has_bid, ask, has_ask);
    seg7 U3 (bid, ~has_bid, HEX1);
    seg7 U4 (ask, ~has_ask, HEX0);

	// Jeremy: when to redraw
	
	assign start = first_draw | (buy != draw_buy) | (sell != draw_sell);
	
	always @(posedge CLOCK_50)
		if (!KEY[0])
			begin
				first_draw <= 1'b1;
				draw_buy <= 0;
				draw_sell <= 0;
			end
		
		else if (draw_accept)
			begin
				first_draw <= 1'b0;
				draw_buy <= buy;
				draw_sell <= sell;
			end
	
	bar_drawer D (CLOCK_50, KEY[0], start, draw_buy, draw_sell, x, y, colour, plot, draw_accept);
	vga_adapter VGA (KEY[0], CLOCK_50, colour, x, y, plot, VGA_R, VGA_G, VGA_B, VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N, VGA_CLK);
	
	defparam VGA.RESOLUTION = "160x120";
	defparam VGA.COLOR_DEPTH = 24;
	defparam VGA.BACKGROUND_IMAGE = "jensen.mif";
	
endmodule

// Partner A (Ethan): one order pulse per button press
module key_edge (w, Clock, Resetn, z);

    input w;
    input Clock;
    input Resetn;
    output z;

    reg [2:1] y, Y;
    parameter A = 2'b00, B = 2'b01, C = 2'b10;

    always @(*)
        case (y)
            A: if(!w) Y = B;
                else Y = A;
            B: if(!w) Y = C;
                else Y = A;
            C: if (!w) Y = C;
                else Y = A;
            default: Y = A;
        endcase

    always @(posedge Clock)
        if(!Resetn)
            y <= A;
        else
            y <= Y;

    assign z = (y == B);
endmodule

// Partner A (Ethan): order matching FSM
// WAIT saves the order. CHECK compares it with the best bid and ask.
// TRADE removes one order from the other side. ADD adds the order to the book.
module matching_fsm (Clock, Resetn, valid, side, price,
    bid, has_bid, ask, has_ask, ready, add, remove, book_side, book_price);
    input Clock, Resetn, valid, side;
    input [2:0] price, bid, ask;
    input has_bid, has_ask;
    output ready, add, remove, book_side;
    output [2:0] book_price;

    reg [1:0] y, Y;
    parameter WAIT = 2'b00, CHECK = 2'b01, TRADE = 2'b10, ADD = 2'b11;

    reg order_side;
    reg [2:0] order_price;
    wire can_trade;
    wire [2:0] trade_price;

    // A buy trades if it is at or above the ask.
    // A sell trades if it is at or below the bid.
    assign can_trade = (order_side && has_ask && order_price >= ask) ||
                       (!order_side && has_bid && order_price <= bid);
    assign trade_price = order_side ? ask : bid;

    // State table
    always @(*)
        case (y)
            WAIT: if (valid) Y = CHECK;
                else Y = WAIT;
            CHECK: if (can_trade) Y = TRADE;
                else Y = ADD;
            TRADE: Y = WAIT;
            ADD: Y = WAIT;
            default: Y = WAIT;
        endcase

    // State FFs
    always @(posedge Clock)
        if (!Resetn)
            y <= WAIT;
        else
            y <= Y;

    // Save the order so changing the switches cannot affect it.
    always @(posedge Clock)
        if (!Resetn)
        begin
            order_side <= 1'b0;
            order_price <= 3'b000;
        end
        else if (ready && valid)
        begin
            order_side <= side;
            order_price <= price;
        end

    // FSM outputs
    assign ready = (y == WAIT);
    assign add = (y == ADD);
    assign remove = (y == TRADE);
    assign book_side = remove ? ~order_side : order_side;
    assign book_price = remove ? trade_price : order_price;
endmodule

// Partner A (Ethan): plays the orders stored in market_rom (market_rom.v)
// FETCH reads the ROM. LOAD checks the word. DELAY waits. SEND sends the order.
module market_feed (Clock, Resetn, pause, take, valid, side, price);
    input Clock, Resetn, pause, take;
    output valid, side;
    output [2:0] price;

    parameter TICK_CYCLES = 25000000; // 0.5 seconds at 50 MHz
    parameter FETCH = 2'b00, LOAD = 2'b01, DELAY = 2'b10, SEND = 2'b11;
    parameter ORDER = 2'b00, REWIND = 2'b10;

    reg [1:0] y, Y;
    reg [5:0] address; // 64 ROM words
    reg [7:0] wait_count;
    reg [31:0] tick_count;
    wire [15:0] word;
    wire tick;

    market_rom R (Clock, address, word);

    assign tick = (tick_count == TICK_CYCLES - 1);

    // State table
    always @(*)
        if (pause)
            Y = y;
        else
            case (y)
                FETCH: Y = LOAD;
                LOAD: if (word[15:14] != ORDER)
                        Y = FETCH;
                    else if (word[7:0] == 8'b00000000)
                        Y = SEND;
                    else
                        Y = DELAY;
                DELAY: if (tick && wait_count == 8'b00000001)
                        Y = SEND;
                    else
                        Y = DELAY;
                SEND: if (take)
                        Y = FETCH;
                    else
                        Y = SEND;
                default: Y = FETCH;
            endcase

    // State FFs
    always @(posedge Clock)
        if (!Resetn)
            y <= FETCH;
        else
            y <= Y;

    // Address, wait and tick counters
    always @(posedge Clock)
        if (!Resetn)
        begin
            address <= 0;
            wait_count <= 0;
            tick_count <= 0;
        end
        else if (!pause)
        begin
            if (y == LOAD)
            begin
                if (word[15:14] == REWIND)
                    address <= 0;
                else if (word[15:14] != ORDER)
                    address <= address + 1'b1;

                wait_count <= word[7:0];
            end
            else if (y == SEND && take)
                address <= address + 1'b1;

            if (y != DELAY || tick)
                tick_count <= 0;
            else
                tick_count <= tick_count + 1'b1;

            if (y == DELAY && tick)
                wait_count <= wait_count - 1'b1;
        end

    // FSM outputs
    assign valid = (y == SEND) & ~pause;
    assign side = word[13];
    assign price = word[12:10];
endmodule

// Partner A (Ethan): market_rom is in market_rom.v, made by market_gen.py

// Partner A (Ethan): 4-bit order counter that counts up or down
module counter4 (Up, Down, Clock, Resetn, Q);
    input Up;
    input Down;
    input Clock;
    input Resetn;

    output reg [3:0] Q;

    // Stop at 15 and 0 so the count cannot wrap around.
    always @(posedge Clock)
        if (Resetn == 0)
            Q <= 0;
        else if (Up == 1'b1 && Q != 4'b1111)
            Q <= Q + 1'b1;
        else if (Down == 1'b1 && Q != 4'b0000)
            Q <= Q - 1'b1;
        else
            Q <= Q;
endmodule

// Partner A (Ethan): buy and sell counts at each price
module order_book (add, remove, side, price, Clock, Resetn, buy, sell);
    input add;
    input remove;
    input side;
    input [2:0] price;
    input Clock, Resetn;
    output [31:0] buy, sell;

    reg [7:0] onehot;
    wire [7:0] Eb, Es;

    always @(*)
        case (price)
            3'b000: onehot = 8'b00000001;
            3'b001: onehot = 8'b00000010;
            3'b010: onehot = 8'b00000100;
            3'b011: onehot = 8'b00001000;
            3'b100: onehot = 8'b00010000;
            3'b101: onehot = 8'b00100000;
            3'b110: onehot = 8'b01000000;
            3'b111: onehot = 8'b10000000;
            default: onehot = 8'b00000000;
        endcase

    // Eb[i] picks buy counter i, Es[i] picks sell counter i.
    // add counts the picked counter up, remove counts it down.
    assign Eb[0] = onehot[0] & side;
    assign Eb[1] = onehot[1] & side;
    assign Eb[2] = onehot[2] & side;
    assign Eb[3] = onehot[3] & side;
    assign Eb[4] = onehot[4] & side;
    assign Eb[5] = onehot[5] & side;
    assign Eb[6] = onehot[6] & side;
    assign Eb[7] = onehot[7] & side;

    assign Es[0] = onehot[0] & ~side;
    assign Es[1] = onehot[1] & ~side;
    assign Es[2] = onehot[2] & ~side;
    assign Es[3] = onehot[3] & ~side;
    assign Es[4] = onehot[4] & ~side;
    assign Es[5] = onehot[5] & ~side;
    assign Es[6] = onehot[6] & ~side;
    assign Es[7] = onehot[7] & ~side;

    counter4 B0 (Eb[0] & add, Eb[0] & remove, Clock, Resetn, buy[3:0]);
    counter4 B1 (Eb[1] & add, Eb[1] & remove, Clock, Resetn, buy[7:4]);
    counter4 B2 (Eb[2] & add, Eb[2] & remove, Clock, Resetn, buy[11:8]);
    counter4 B3 (Eb[3] & add, Eb[3] & remove, Clock, Resetn, buy[15:12]);
    counter4 B4 (Eb[4] & add, Eb[4] & remove, Clock, Resetn, buy[19:16]);
    counter4 B5 (Eb[5] & add, Eb[5] & remove, Clock, Resetn, buy[23:20]);
    counter4 B6 (Eb[6] & add, Eb[6] & remove, Clock, Resetn, buy[27:24]);
    counter4 B7 (Eb[7] & add, Eb[7] & remove, Clock, Resetn, buy[31:28]);

    counter4 S0 (Es[0] & add, Es[0] & remove, Clock, Resetn, sell[3:0]);
    counter4 S1 (Es[1] & add, Es[1] & remove, Clock, Resetn, sell[7:4]);
    counter4 S2 (Es[2] & add, Es[2] & remove, Clock, Resetn, sell[11:8]);
    counter4 S3 (Es[3] & add, Es[3] & remove, Clock, Resetn, sell[15:12]);
    counter4 S4 (Es[4] & add, Es[4] & remove, Clock, Resetn, sell[19:16]);
    counter4 S5 (Es[5] & add, Es[5] & remove, Clock, Resetn, sell[23:20]);
    counter4 S6 (Es[6] & add, Es[6] & remove, Clock, Resetn, sell[27:24]);
    counter4 S7 (Es[7] & add, Es[7] & remove, Clock, Resetn, sell[31:28]);

endmodule

// Partner A (Ethan): best bid and best ask
module best_price(buy, sell, bid, has_bid, ask, has_ask);
    input [31:0] buy, sell;
    output reg [2:0] bid, ask;
    output reg has_bid, has_ask;

    wire [7:0] anyB, anyS;

    assign anyB[0] = buy[3] | buy[2] | buy[1] | buy[0];
    assign anyB[1] = buy[7] | buy[6] | buy[5] | buy[4];
    assign anyB[2] = buy[11] | buy[10] | buy[9] | buy[8];
    assign anyB[3] = buy[15] | buy[14] | buy[13] | buy[12];
    assign anyB[4] = buy[19] | buy[18] | buy[17] | buy[16];
    assign anyB[5] = buy[23] | buy[22] | buy[21] | buy[20];
    assign anyB[6] = buy[27] | buy[26] | buy[25] | buy[24];
    assign anyB[7] = buy[31] | buy[30] | buy[29] | buy[28];

    assign anyS[0] = sell[3] | sell[2] | sell[1] | sell[0];
    assign anyS[1] = sell[7] | sell[6] | sell[5] | sell[4];
    assign anyS[2] = sell[11] | sell[10] | sell[9] | sell[8];
    assign anyS[3] = sell[15] | sell[14] | sell[13] | sell[12];
    assign anyS[4] = sell[19] | sell[18] | sell[17] | sell[16];
    assign anyS[5] = sell[23] | sell[22] | sell[21] | sell[20];
    assign anyS[6] = sell[27] | sell[26] | sell[25] | sell[24];
    assign anyS[7] = sell[31] | sell[30] | sell[29] | sell[28];

    always @(*)
    begin
        has_bid = 1'b1;
        if (anyB[7] == 1'b1)
            bid = 3'b111;
        else if (anyB[6] == 1'b1)
            bid = 3'b110;
        else if (anyB[5] == 1'b1)
            bid = 3'b101;
        else if (anyB[4] == 1'b1)
            bid = 3'b100;
        else if (anyB[3] == 1'b1)
            bid = 3'b011;
        else if (anyB[2] == 1'b1)
            bid = 3'b010;
        else if (anyB[1] == 1'b1)
            bid = 3'b001;
        else if (anyB[0] == 1'b1)
            bid = 3'b000;
        else
        begin
            bid = 3'b000;
            has_bid = 1'b0;
        end
    end

    always @(*)
    begin
        has_ask = 1'b1;
        if (anyS[0] == 1'b1)
            ask = 3'b000;
        else if (anyS[1] == 1'b1)
            ask = 3'b001;
        else if (anyS[2] == 1'b1)
            ask = 3'b010;
        else if (anyS[3] == 1'b1)
            ask = 3'b011;
        else if (anyS[4] == 1'b1)
            ask = 3'b100;
        else if (anyS[5] == 1'b1)
            ask = 3'b101;
        else if (anyS[6] == 1'b1)
            ask = 3'b110;
        else if (anyS[7] == 1'b1)
            ask = 3'b111;
        else
        begin
            ask = 3'b000;
            has_ask = 1'b0;
        end
    end

endmodule

// Partner A (Ethan): HEX display decoder
module seg7 (X, b, H);
    input [2:0] X;
    input b;
    output reg [6:0] H;

    always @(*)
        if (b)
            H = 7'b0111111;
        else
            case (X)
                3'b000: H = 7'b1000000;
                3'b001: H = 7'b1111001;
                3'b010: H = 7'b0100100;
                3'b011: H = 7'b0110000;
                3'b100: H = 7'b0011001;
                3'b101: H = 7'b0010010;
                3'b110: H = 7'b0000010;
                3'b111: H = 7'b1111000;
                default: H = 7'bxxxxxxx;
            endcase
endmodule

// Jeremy: picks the order count for one price
module count_mux (counts, price, selected_count);
	input [31:0] counts;
	input [2:0] price;
	output reg [3:0] selected_count;
	
	always @(*)
		case (price)
			3'b000: selected_count = counts[3:0];
			3'b001: selected_count = counts[7:4];
			3'b010: selected_count = counts[11:8];
			3'b011: selected_count = counts[15:12];
			3'b100: selected_count = counts[19:16];
			3'b101: selected_count = counts[23:20];
         3'b110: selected_count = counts[27:24];
         default: selected_count = counts[31:28];
		endcase
endmodule

// Jeremy: draws the buy and sell bars
// four states
// 1) IDLE: waits for start
// 2) LOAD: gets one price's counts
// 3) DRAW: draws its 160 x 15 row
// 4) NEXT: moves to the next price or finishes

module bar_drawer (Clock, Resetn, start, buy_counts, sell_counts, x, y, colour, plot, accept);
	input Clock, Resetn, start;
	input [31:0] buy_counts, sell_counts;
	output reg [7:0] x;
	output reg [6:0] y;
	output reg [23:0] colour;
	output reg plot;
    output accept;
    wire [6:0] pixel_y;
    wire [14:0] bg_address;
    wire [23:0] background_colour;
    reg foreground_on, foreground_on_d;
    reg [23:0] foreground_colour, foreground_colour_d;
	
	reg [1:0] y_Q, Y_D;
	parameter S_IDLE = 2'b00, S_LOAD = 2'b01, S_DRAW = 2'b10, S_NEXT = 2'b11;
	
	reg [2:0] row;
	reg [7:0] xc;
	reg [3:0] yc, buy_len, sell_len;
	wire [2:0] current_price;
	wire [3:0] buy_count_for_row, sell_count_for_row;
	wire [7:0] buy_start, sell_end;
	
	// row 0 is price 7, at the top of the screen
	assign current_price = 3'b111 - row;
	count_mux MB (buy_counts, current_price, buy_count_for_row);
	count_mux MS (sell_counts, current_price, sell_count_for_row);
	
	// state table for drawing
	always @(*)
		case (y_Q)
			S_IDLE: if (start) Y_D = S_LOAD;
				else Y_D = S_IDLE;
			S_LOAD: Y_D = S_DRAW;
			S_DRAW: if (xc == 159 && yc == 14) Y_D = S_NEXT;
				else Y_D = S_DRAW;
			S_NEXT: if (row == 7) Y_D = S_IDLE;
				else Y_D = S_LOAD;
			default: Y_D = S_IDLE;
		endcase
	
	// state flip-flops
	always @(posedge Clock)
		if (!Resetn)
			y_Q <= S_IDLE;
		else
			y_Q <= Y_D;

	// datapath registers
	always @(posedge Clock)
		if (!Resetn)
		begin
			row <= 0;
			xc <= 0;
			yc <= 0;
			buy_len <= 0;
			sell_len <= 0;
		end
		else
			case (y_Q)
			S_IDLE: row <= 0;
			S_LOAD:
			begin
				buy_len <= buy_count_for_row;
				sell_len <= sell_count_for_row;
				xc <= 0;
				yc <= 0;
			end
			S_DRAW:
				if (xc == 159 && yc == 14)
				begin
					xc <= xc;
					yc <= yc;
				end
				else if (xc == 159)
				begin
					xc <= 0;
					yc <= yc + 1'b1;
				end
				else
					xc <= xc + 1'b1;
			S_NEXT: if (row != 7) row <= row + 1'b1;
		endcase
	
	// FSM outputs
	// black pixels are drawn too, so a shorter bar erases it's old end
	
	assign accept = (y_Q == S_IDLE) & start & Resetn;
    assign pixel_y = row * 15 + yc;
    assign bg_address = pixel_y * 160 + xc;
    background_rom BG (Clock, bg_address, background_colour);

    // Align foreground and coordinates with the synchronous ROM output.
    always @(posedge Clock)
        if (!Resetn) begin
            x <= 0;
            y <= 0;
            plot <= 0;
            foreground_on_d <= 0;
            foreground_colour_d <= 0;
        end else begin
            x <= xc;
            y <= pixel_y;
            plot <= (y_Q == S_DRAW);
            foreground_on_d <= foreground_on;
            foreground_colour_d <= foreground_colour;
        end

    // Each order adds 4 pixels
	// buy goes left, sell goes right
	
	assign buy_start = 76 - buy_len * 4;
	assign sell_end = 84 + sell_len * 4;
	
	// every row has a white price in the centre and a count on each outer edge
	// zero counts are blank
	// each digit is 3 pixels wide by 5 tall
	// at 15 orders, the left bar starts at x = 16 and the right ends at x = 143
	
	// digit stuff
	reg text_on; // 1 if this pixel is inside a digit's 3 x 5 box
	reg [3:0] digit; // which digit (0-9) that box shows
	reg [1:0] fx; // column inside the box (0-2)
	reg [23:0] text_colour; // white for price, green for buys, red for sells
	wire [2:0] fy; // row inside the box (0-4)
	wire [2:0] font_row; // the three pixels on row fy
	reg font_pixel;
	
	assign fy = yc - 5;
	digit_font FONT (digit, fy, font_row);
	
	// determines whether the current VGA pixel belongs to a text character,
	// which digit to display, and what colour it should be
	always @(*)
	begin
		// default values
		text_on = 1'b0;
		digit = 4'b0000;
		fx = 2'b00;
		text_colour = 24'hFFFFFF;
		
		// price label
		if (yc >= 5 && yc <= 9 && xc >= 79 && xc <= 81)
		begin
			text_on = 1'b1;
			digit = current_price;
			fx = xc - 79;
			text_colour = 24'hFFFFFF;
		end
		
		// buy count, tens digit (only for 10-15)
		else if (yc >= 5 && yc <= 9 && buy_len >= 10 && xc >= 9 && xc <= 11)
		begin
			text_on = 1'b1;
			digit = 4'b0001;
			fx = xc - 9;
			text_colour = 24'h00FF00;
		end
		
		// buy count, ones digit
		else if (yc >= 5 && yc <= 9 && buy_len != 0 && xc >= 13 && xc <= 15)
		begin
			text_on = 1'b1;

			if (buy_len >= 10)
				digit = buy_len - 10;
			else
				digit = buy_len;

			fx = xc - 13;
			text_colour = 24'h00FF00;
		end
		
		// sell count, first digit: tens for 10 to 15, otherwise the ones digit
		else if (yc >= 5 && yc <= 9 && sell_len != 0 && xc >= 144 && xc <= 146)
			begin
				text_on = 1'b1;
				if (sell_len >= 10)
					digit = 4'b0001;
            else
               digit = sell_len;
					fx = xc - 144;
					text_colour = 24'hFF0000;
         end
		
		// sell count, ones digit (only for 10-15)
		else if (yc >= 5 && yc <= 9 && sell_len >= 10 && xc >= 148 && xc <= 150)
		begin
			text_on = 1'b1;
			digit = sell_len - 10;
			fx = xc - 148;
			text_colour = 24'hFF0000;
		end
	end
	
	// pick a specific pixel's bit out of the font row
	// bit 2 is the left column
	
	always @(*)
		case (fx)
			2'b00: font_pixel = font_row[2]; // If fx is 0, select the leftmost pixel of the font row
			2'b01: font_pixel = font_row[1]; // If fx is 1, select the middle pixel
			default: font_pixel = font_row[0]; // Otherwise, select the rightmost pixel
		endcase
	
	// Choose foreground pixels; otherwise restore the original image.
    always @(*) begin
        foreground_on = 1'b1;
        foreground_colour = 24'h000000;
        if (text_on && font_pixel)
            foreground_colour = text_colour;
        else if (yc < 2 || yc > 12)
            foreground_on = 1'b0;
        else if (xc >= buy_start && xc < 76)
            foreground_colour = 24'h00FF00;
        else if (xc >= 84 && xc < sell_end)
            foreground_colour = 24'hFF0000;
        else
            foreground_on = 1'b0;
    end

    always @(*)
        if (foreground_on_d)
            colour = foreground_colour_d;
        else
            colour = background_colour;
endmodule

// Jeremy: 3 x 5 pixel digits for the VGA numbers
// glyph holds a digit's 5 rows of 3 pixels
// top row first (1 = lit)

module digit_font (digit, r, bits);
	input [3:0] digit;
	input [2:0] r;
	output reg [2:0] bits;
	
	reg [14:0] glyph;
	
	always @(*)
		case (digit)
			4'b0000: glyph = 15'b111_101_101_101_111;
         4'b0001: glyph = 15'b010_110_010_010_111;
			4'b0010: glyph = 15'b111_001_111_100_111;
			4'b0011: glyph = 15'b111_001_111_001_111;
			4'b0100: glyph = 15'b101_101_111_001_001;
			4'b0101: glyph = 15'b111_100_111_001_111;
			4'b0110: glyph = 15'b111_100_111_101_111;
			4'b0111: glyph = 15'b111_001_001_001_001;
			4'b1000: glyph = 15'b111_101_111_101_111;
			4'b1001: glyph = 15'b111_101_111_001_111;
			default: glyph = 15'b000_000_000_000_000;
		endcase
	
	always @(*)
		case (r)
			3'b000: bits = glyph[14:12];
         3'b001: bits = glyph[11:9];
         3'b010: bits = glyph[8:6];
         3'b011: bits = glyph[5:3];
         3'b100: bits = glyph[2:0];
         default: bits = 3'b000;
      endcase
endmodule


// One clock cycle synchronous background ROM.
module background_rom (Clock, address, colour);
    input Clock;
    input [14:0] address;
    output reg [23:0] colour;
    reg [23:0] memory [0:19199];
    initial $readmemh("jensen.mem", memory);
    always @(posedge Clock)
        colour <= memory[address];
endmodule
