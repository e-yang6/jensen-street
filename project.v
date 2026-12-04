module project (CLOCK_50, SW, KEY, HEX0, HEX1, HEX2, HEX3, HEX4, HEX5, LEDR, VGA_R, VGA_G, VGA_B, VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N, VGA_CLK);
	input CLOCK_50;
	input [9:0] SW;
	input [3:0] KEY;
	output [6:0] HEX0, HEX1, HEX2, HEX3;
	output [6:0] HEX4, HEX5; // bot earnings
	output [0:0] LEDR; // trade indicator
	output [7:0] VGA_R, VGA_G, VGA_B;
	output VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N, VGA_CLK;
	
	// ethan: order source, matcher and order book signals
   wire place, ready;
   reg feed_valid, feed_side;
   reg [2:0] feed_price;
   reg next_side;
   reg [2:0] next_price;
 
   wire add, remove, book_side;
   wire [2:0] book_price;
 
   wire [31:0] buy, sell;
   wire [2:0] bid, ask;
   wire has_bid, has_ask;

	// ETHAN: fair price and trading bot signals
	wire up;
	wire down;
	reg news_valid;
	reg [2:0] news_price;
	wire [2:0] fair;
	wire buy_bargain;
	wire bargain;
	wire bot_valid;
	wire bot_took;
	wire [2:0] react;
	reg [2:0] bot_gain;
	
	// jeremy: old vga stuff
	
	wire [7:0] x;
	wire [6:0] y;
	wire [23:0] colour;
	wire plot, start, draw_accept;
	
	// jeremy: new separate signals from the two new market feeds
	
	wire rom_valid, rom_side, rom_news_valid;
	wire [2:0] rom_price, rom_news_price; // scripted order price and new fair price
	wire random_valid, random_side, random_news_valid; // random order/news flags and side
	wire [2:0] random_price, random_news_price; // random order price and new fair price
	wire market_ready; // 1 if the market is allowed to send an event
	
	// jeremy: earnings and saved fair price
	wire [7:0] earnings; // total score (0-255)
	reg [2:0] draw_fair; // snapshot of fair price for the entire current redraw
	
	reg first_draw;
	reg [31:0] draw_buy, draw_sell;
	
	// jeremy: let the market run only if the matcher is ready, no bot or manual order is waiting, and there is no bargain
	assign market_ready = ready & ~bot_valid & ~place & ~bargain;
	
	// rom market feed:
	// pause rom when sw[7] is on, random mode selected, or market is not ready
	// rom feed pauses when:
	// SW[7] = 1: the player manually pauses the market.
	// SW[6] = 1: the player selects random market mode.
	// market_ready = 0: the system isn't ready for another market event.
	market_feed F(CLOCK_50, KEY[0], SW[7] | SW[6] | ~market_ready, rom_valid, rom_side, rom_price, rom_news_valid, rom_news_price);
	
	// random market feed
	// same pause logic, but random mode runs only when sw[6] = 1
	random_feed R(CLOCK_50, KEY[0], SW[7] | ~SW[6] | ~market_ready, random_valid, random_side, random_price, random_news_valid, random_news_price);
	
	// jeremy: select random market when sw[6] is on
	always @(*)
		if (SW[6]) begin
			feed_valid = random_valid;
			feed_side = random_side;
			feed_price = random_price;
			news_valid = random_news_valid;
			news_price = random_news_price;
		end
		else begin
			feed_valid = rom_valid;
			feed_side = rom_side;
			feed_price = rom_price;
			news_valid = rom_news_valid;
			news_price = rom_news_price;
		end
		
	// ethan: fair price, bargain detection and trading bot
	key_edge U5 (KEY[2], CLOCK_50, KEY[0], up);
	key_edge U8 (KEY[3], CLOCK_50, KEY[0], down);
	fair_price P (up, down, news_valid, news_price, CLOCK_50, KEY[0], fair);
	
	assign buy_bargain = has_ask & (ask < fair);
	assign bargain = buy_bargain | (has_bid & (bid > fair));
	trading_bot T (CLOCK_50, KEY[0], bargain, ready, bot_valid, react);

	// jeremy: count the bot order only if the matcher is ready and a bargain still exists
	assign bot_took = bot_valid & ready & bargain;
	
	always @(*)
		if(buy_bargain)
			bot_gain = fair - ask;
		else
			bot_gain = bid - fair;
	
	// ETHAN: order source selection
	always @(*)
		if(bot_took)
		begin
			next_side = buy_bargain;
			if(buy_bargain)
				next_price = ask;
			else
				next_price = bid;
		end
		else if(place)
		begin
			next_side = SW[9];
			next_price = SW[2:0];
		end
		else
		begin
			next_side = feed_side;
			next_price = feed_price;
		end
		
	// ETHAN: matcher, order book and HEX displays
	matching_fsm M (CLOCK_50, KEY[0], bot_took | place | feed_valid, next_side, next_price, bid, has_bid, ask, has_ask, ready, add, remove, book_side, book_price);
	key_edge U0 (KEY[1], CLOCK_50, KEY[0], place);
	order_book U1 (add, remove, book_side, book_price, CLOCK_50, KEY[0], buy, sell);
	best_price U2 (buy, sell, bid, has_bid, ask, has_ask);
	seg7 U3 (bid, ~has_bid, HEX1);
	seg7 U4 (ask, ~has_ask, HEX0);
	seg7 U6 (fair, 1'b0, HEX2);
	seg7 U7 (react, react == 3'b000, HEX3);
	
	// jeremy: add bot_gain whenever bot_took is high
	bot_earnings E (CLOCK_50, KEY[0], bot_took, bot_gain, earnings);
	seg7_hex H4 (earnings[3:0], HEX4); // lower 4 bits = right hex digit
	seg7_hex H5 (earnings[7:4], HEX5); // upper 4 bits = left hex digit
	
	// ledr[0] on for .5 sec after each bot order is accepted
	trade_led L (CLOCK_50, KEY[0], bot_took, LEDR[0]);
	
	// redraw when the book or fair price changes
	// start stays = 1 while the live values differ from the saved ones
	assign start = first_draw | (buy != draw_buy) | (sell != draw_sell) | (fair != draw_fair);
	
	always @(posedge CLOCK_50)
		if (!KEY[0]) // if reset button pressed
			begin
				first_draw <= 1'b1; // needs initial drawings
				draw_buy <= 0; // reset the saved buy and sell counts to 0
				draw_sell <= 0;
				draw_fair <= 3'b100; // reset the saved fair price to 4
			end
			
		else if (draw_accept)
			begin
				first_draw <= 1'b0;
				draw_buy <= buy;
				draw_sell <= sell;
				draw_fair <= fair;
			end
		
	// jeremy: pass the saved fair price into bar_drawer along with the saved counts
	bar_drawer D (CLOCK_50, KEY[0], start, draw_buy, draw_sell, draw_fair, x, y, colour, plot, draw_accept);
	
	// connect the drawer to the provided VGA adapter (starter code)
	vga_adapter VGA (KEY[0], CLOCK_50, colour, x, y, plot, VGA_R, VGA_G, VGA_B, VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N, VGA_CLK);
	
	defparam VGA.RESOLUTION = "160x120";
	defparam VGA.COLOR_DEPTH = 24;
	defparam VGA.BACKGROUND_IMAGE = "jensen.mif";

endmodule

// ethan: key_edge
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

// ethan: counter4
module counter4 (E, Down, Clock, Resetn, Q);
	input E;
	input Down;
	input Clock;
	input Resetn;
	
	output reg[3:0] Q;
	
	always @(posedge Clock)
		if(Resetn == 0)
			Q <= 0;
		else if (E == 1'b1 && Q != 4'b1111)
			Q <= Q + 1'b1;
		else if (Down == 1'b1 && Q != 0)
			Q <= Q - 1'b1;	
		else 
			Q <= Q;
endmodule

// ethan: order_book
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
		endcase

		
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

// ethan: best_price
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

// ethan: seg7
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
				
			endcase
endmodule

// ethan: matching_fsm
module matching_fsm(Clock, Resetn, valid, side, price, bid, has_bid, ask, has_ask, ready, add, remove, book_side, book_price);

	input Clock, Resetn, valid, side, has_bid, has_ask;
	input [2:0] price, bid, ask;
	output ready, add, remove;
	output reg book_side;
	output reg [2:0] book_price;
	
	reg [1:0] y, Y;
	
	parameter WAIT = 2'b00, CHECK = 2'b01, TRADE = 2'b10, ADD = 2'b11;
	
	reg order_side;
	reg [2:0] order_price;
	wire can_trade;
	reg [2:0] trade_price;
	
	assign can_trade = (order_side && has_ask && order_price >= ask) || (!order_side && has_bid && order_price <= bid);
	
	always @(*)
		if(order_side)
			trade_price = ask;
		else
			trade_price = bid;
			
			
	always @(*)
		case (y)
			WAIT: if (valid) Y = CHECK;
				else Y = WAIT;
			CHECK: if (can_trade) Y = TRADE;
				else Y = ADD;
			TRADE: Y = WAIT;
			ADD: Y = WAIT;
		endcase
		
	always @(posedge Clock)
		if (!Resetn)
			y <= WAIT;
		else
			y <= Y;
		
	always @(posedge Clock)
		if (ready && valid)
		begin
			order_side <= side;
			order_price <= price;
		end
		
		
	assign ready = (y == WAIT);
	assign add = (y == ADD);
	assign remove = (y == TRADE);
	
	always @(*)
		if (remove)
		begin
			book_side = ~order_side;
			book_price = trade_price;
		end
		else
		begin
			book_side = order_side;
			book_price = order_price;
		end
		
	
endmodule

// ethan: market_feed
module market_feed(Clock, Resetn, pause, valid, side, price, news_valid, news_price);
	input Clock, Resetn, pause;
	output valid, side;
	output [2:0] price;
	output news_valid;
	output [2:0] news_price;
	
	parameter TICK_CYCLES = 100000000;
	parameter FETCH = 2'b00, LOAD = 2'b01, DELAY = 2'b10, SEND = 2'b11;
	
	reg [1:0] y, Y;
	reg [5:0] address;
	reg [31:0] tick_count;
	wire [5:0] word; // end[5] news[4] side[3] price[2:0]
	wire tick;
	
	market_rom R (Clock, address, word);
	
	assign tick = (tick_count == TICK_CYCLES - 1);
	
	
	always @(*)
		if (pause)
			Y = y;
		else
			case (y)
				FETCH: Y = LOAD;
				LOAD: if(word[5] == 1'b1)
						Y = LOAD;
					else
						Y = DELAY;
				DELAY: if (tick)
						Y = SEND;
					else
						Y = DELAY;
				SEND: Y = FETCH;
			endcase
				
	always @(posedge Clock)
		if(!Resetn)
			y <= FETCH;
		else
			y <= Y;
			
	always @(posedge Clock)
		if(!Resetn)
			address <= 0;
		else if(!pause)
		begin
			if(y == SEND)
				address <= address + 1'b1;
				
			if(y != DELAY || tick)
				tick_count <= 0;
			else
				tick_count <= tick_count + 1'b1;
		end
	
	assign valid = (y == SEND) & ~pause & ~word[4];
	assign news_valid = (y == SEND) & ~pause & word[4];
	assign side = word[3];
	assign price = word[2:0];
	assign news_price = word[2:0];
endmodule

// ethan: market_rom
module market_rom(Clock, address, word);
	input Clock;
	input [5:0] address;
	output reg [5:0] word;
	
	always @(posedge Clock)
       case (address)
           6'b000000: word <= 6'b001010;
           6'b000001: word <= 6'b000110;
           6'b000010: word <= 6'b001100;
           6'b000011: word <= 6'b000101;
           6'b000100: word <= 6'b010110;
           6'b000101: word <= 6'b001111;
           6'b000110: word <= 6'b000011;
           6'b000111: word <= 6'b000101;
           6'b001000: word <= 6'b010001;
           6'b001001: word <= 6'b001011;
           6'b001010: word <= 6'b000110;
           6'b001011: word <= 6'b010111;
           default: word <= 6'b100000;
       endcase
endmodule

// ethan: fair_price
module fair_price(E, Down, L, R, Clock, Resetn, Q);
	input E;
	input Down;
	input L;
	input [2:0] R;
	input Clock;
	input Resetn;
	
	output reg [2:0] Q;
	
	always @(posedge Clock)
		if(Resetn == 0)
			Q <= 3'b100;
		else if (L == 1'b1)
			Q <= R;
		else if (E == 1'b1 && Q != 3'b111)
			Q <= Q + 1'b1;
		else if (Down == 1'b1 && Q != 0)
			Q <= Q - 1'b1;
		else	
			Q <= Q;
endmodule

// ethan: trading_bot
module trading_bot(Clock, Resetn, bargain, ready, valid, react);
	input Clock, Resetn;
	input bargain;
	input ready;
	output valid;
	output reg [2:0] react;
	
	reg [1:0] y, Y;
	parameter IDLE = 2'b00, SEND = 2'b01, DONE = 2'b10;
	
	reg [2:0] Q;
	
	always @(*)
		case(y)
			IDLE: if (bargain)
					Y = SEND;
				else
					Y = IDLE;
			SEND: Y = DONE;
			DONE: if (ready)
					Y = IDLE;
				else
					Y = DONE;
			default: Y = IDLE;
		endcase
			
	always @(posedge Clock)
		if(!Resetn)
			y <= IDLE;
		else
			y <= Y;
			
	always @(posedge Clock)
		if(!Resetn)
		begin
			Q <= 0;
			react <= 0;
		end
		else if (valid)
		begin
			react <= Q + 1'b1;
			Q <= 0;
		end
		else if (bargain)
			Q <= Q + 1'b1;
		else
			Q <= 0;
			
	assign valid = (y == SEND);
endmodule

// jeremy: picks the order count for one price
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

// jeremy: bar drawer
// added: fair input, yellow digit, and yellow line
// four states: IDLE, LOAD, DRAW, NEXT
module bar_drawer (Clock, Resetn, start, buy_counts, sell_counts, fair, x, y, colour, plot, accept);
	input Clock, Resetn, start;
	input [31:0] buy_counts, sell_counts;
	input [2:0] fair; // saved fair price, constant for one redraw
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
	// background pixels are drawn too, so a shorter bar erases its old end
	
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
	
	// digit stuff
	reg text_on; // 1 if this pixel is inside a digit's 3 x 5 box
	reg [3:0] digit; // which digit (0-9) that box shows
	reg [1:0] fx; // column inside the box (0-2)
	reg [23:0] text_colour; // white/yellow for price, green for buys, red for sells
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
			
			// yellow for the fair price, white otherwise
			if (current_price == fair)
				text_colour = 24'hFFFF00;
			else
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
	
	// choose foreground pixels; otherwise restore the original image
	always @(*) begin
		foreground_on = 1'b1;
		foreground_colour = 24'h000000;
		if (text_on && font_pixel)
            foreground_colour = text_colour;
		
		// draw a yellow line at the top of the fair-price row
		else if (current_price == fair && yc == 0)
            foreground_colour = 24'hFFFF00;
		
		// restore the background in the gaps (after checking for yellow line)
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

// jeremy: 3 x 5 pixel digits for the VGA numbers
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

// one clock cycle synchronous background ROM
module background_rom (Clock, address, colour);
	input Clock;
	input [14:0] address;
	output reg [23:0] colour;
	reg [23:0] memory [0:19199];
	initial $readmemh("jensen.mem", memory);
	always @(posedge Clock)
		colour <= memory[address];
endmodule

// generates pseudorandom orders and news using an 8-bit LFSR
module random_feed(Clock, Resetn, pause, valid, side, price, news_valid, news_price);
	input Clock, Resetn, pause;
	output valid, side, news_valid;
	output [2:0] price, news_price;
	
	parameter TICK_CYCLES = 100000000; // 2 seconds at 50 MHz
	reg [31:0] tick_count; // counts clock cycles between events
	reg [7:0] lfsr; // the current 8-bit pseudorandom value
	wire feedback, tick, news; // next shift bit, event time, event type
	
	// XOR four bits to get the next bit (255 states before repeating)
	assign feedback = lfsr[7] ^ lfsr[5] ^ lfsr[4] ^ lfsr[3];
	// tick goes high after 100 million enabled clock cycles
	assign tick = (tick_count == TICK_CYCLES - 1);
	
	// reset the timer and LFSR
	always @(posedge Clock)
		if (!Resetn)
		begin
			tick_count <= 0;
			lfsr <= 8'b10100101; // nonzero seed (zero would get stuck), arbitrary
		end
		
		// only count while the market is running
		else if (!pause)
		begin
			// send the current event, then reset the timer and shift
			if (tick)
			begin
				tick_count <= 0;
				// shift bits left and insert feedback into bit 0
				lfsr[7:1] <= lfsr[6:0];
				lfsr[0] <= feedback;
			end
			else
				tick_count <= tick_count + 1'b1;
		end
	
	// bits 7:5 decide whether this event is news (about 1 in 8)
   assign news = (lfsr[7:5] == 3'b000);
	
	// send either an order or news at each tick, not both
   assign valid = tick & ~pause & ~news & Resetn;
	assign news_valid = tick & ~pause & news & Resetn;
   
	// use the remaining selected bits for the order or news
   assign side = lfsr[3]; // 1 = buy, 0 = sell
   assign price = lfsr[2:0]; // used by matcher when valid = 1
   assign news_price = lfsr[2:0]; // used by fair_price when news_valid = 1
endmodule

// adds the gain relative to fair price for each accepted bot order
module bot_earnings (Clock, Resetn, bot_took, bot_gain, earnings);
    input Clock, Resetn, bot_took;
    input [2:0] bot_gain; // gain calculated in the top level (0 to 7)
    output reg [7:0] earnings; // total score, 00 to FF in hex

    always @(posedge Clock)
        if (!Resetn)
            earnings <= 0; // clear score on reset
        else if (bot_took)
            earnings <= earnings + bot_gain; // add once; overflow wraps at 256
endmodule

// jeremy: displays 0 to F instead of just 0 to 7
module seg7_hex (X, H);
    input [3:0] X;
    output reg [6:0] H;

    // active low: 0 turns a segment on
    always @(*)
        case (X)
            4'h0: H = 7'b1000000;
            4'h1: H = 7'b1111001;
            4'h2: H = 7'b0100100;
            4'h3: H = 7'b0110000;
            4'h4: H = 7'b0011001;
            4'h5: H = 7'b0010010;
            4'h6: H = 7'b0000010;
            4'h7: H = 7'b1111000;
            4'h8: H = 7'b0000000;
            4'h9: H = 7'b0010000;
            4'hA: H = 7'b0001000;
            4'hB: H = 7'b0000011;
            4'hC: H = 7'b1000110;
            4'hD: H = 7'b0100001;
            4'hE: H = 7'b0000110;
            4'hF: H = 7'b0001110;
            default: H = 7'b1111111;
        endcase
endmodule

// jeremy: keeps the LED on for 0.5 seconds after a trade
module trade_led (Clock, Resetn, bot_took, led);
	input Clock, Resetn, bot_took;
	output led;
	
	parameter HOLD_CYCLES = 25000000; // 0.5 seconds at 50 MHz
	reg [24:0] count; // 25 bits needed: 2^24 < 25,000,000 < 2^25
	
	always @(posedge Clock)
		if (!Resetn)
			count <= 0;
		else if (bot_took)
			count <= HOLD_CYCLES; // restart the timer on every trade
		// count down until zero
		else if (count != 0)
			count <= count - 1'b1;
		
	// LED stays on while the counter is nonzero
	assign led = (count != 0);
endmodule