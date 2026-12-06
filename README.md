# Jensen Street

**An FPGA low-latency exchange and trading bot.**

A stock exchange and an automated trading bot, built entirely in Verilog on a DE1-SoC FPGA. The bot spots mispriced orders and gets its own order into the matching engine **40 ns (2 clock cycles)** after they appear.

No CPU, no operating system, no software: every part runs directly as digital hardware.

Built by **Jeremy Liu** and **Ethan Yang** for ECE241 (Digital Systems) at the University of Toronto.

<p align="center">
  <img src="docs/images/demo.webp" alt="The DE1-SoC board driving a VGA monitor that shows the live order book" width="420">
</p>

---

## Why we built this

Trading firms like Jane Street run their most latency-sensitive trading on FPGAs. Hardware reacts in nanoseconds, and it takes the same number of clock cycles every time.

We wanted to see both sides of that up close, so we built:

- **A mini stock exchange:** an order book and a matching engine that executes trades the moment prices cross.
- **A live market:** a scripted ROM feed or a pseudorandom LFSR feed, sending orders and news.
- **A trading bot in hardware:** it buys shares listed below their fair value and sells to buyers paying above it.

## Features

| | |
|---|---|
| **40 ns bot reaction** | The bot gets its order into the matcher 2 clock cycles (at 50 MHz) after a bargain appears, measured on-chip and shown on HEX3. |
| **Order book + matching engine** | 8 price levels × buy/sell, best bid and ask found combinationally, and every order matched or rested in a fixed 3 clock cycles. |
| **News-driven fair value** | News events (or KEY[2] / KEY[3]) move the stock's fair price, which instantly creates bargains for the bot. |
| **Two market modes** | A scripted ROM market for repeatable demos, and an 8-bit LFSR market that cycles through 255 states before repeating. |
| **Live P&L** | Profit per trade (fair − ask on a buy, bid − fair on a sell), totalled on HEX5:HEX4. |
| **VGA order book** | A 160 × 120, 24-bit depth chart: buy bars, sell bars and a yellow fair-price line, redrawn whenever the book changes. |

---

## How the market works

- **Best bid:** the highest price any buyer is willing to pay.
- **Best ask:** the lowest price any seller is willing to accept.
- **Fair price:** what the share is actually worth (0–7). It's set by news, or by you with KEY[2] / KEY[3].

A trade happens when a buyer will pay at least the best ask, or a seller will accept at most the best bid. The bot makes money whenever the book is on the wrong side of the fair price.

## High-level block diagram

![High-level block diagram](docs/images/block-diagram.png)

Orders come from three sources: your switches and keys, the market feed, and the trading bot. A mux sends one order at a time into the matching FSM, with priority **bot > manual > market**. The matcher updates the order book, `best_price` computes the best bid and ask, and those feed back into the matcher, the bot, the HEX displays and the VGA drawer.

---

## The exchange

### Order book

![Order book](docs/images/order-book.png)

The book is **16 up/down counters**: one buy counter and one sell counter for each price 0–7. Each counter holds 0–15 orders.

1. An order arrives, e.g. *buy at 3*.
2. A decoder selects that price's counter on that side.
3. The counter goes **+1** when an order rests in the book, and **−1** when an order there is traded against.
4. Priority encoders scan all 16 counters. The highest non-empty buy price is the **best bid**, and the lowest non-empty sell price is the **best ask**.

Example:

| Price | 7 | 6 | 5 | 4 | 3 | 2 | 1 | 0 |
|---|---|---|---|---|---|---|---|---|
| Buys waiting | 0 | 0 | 0 | 0 | **2** | 1 | 0 | 0 |
| Sells waiting | 0 | 1 | **2** | 0 | 0 | 0 | 0 | 0 |

Best bid = 3, best ask = 5. Buyers won't pay what sellers ask, so nothing trades yet.

### Matching engine

```mermaid
stateDiagram-v2
    direction LR
    WAIT --> CHECK: valid (save side and price)
    CHECK --> TRADE: can_trade
    CHECK --> ADD: otherwise
    TRADE --> WAIT: remove one order from the opposite side
    ADD --> WAIT: add the order to its own side
```

```verilog
// order_side: 1 = buy, 0 = sell
assign can_trade = ( order_side && has_ask && order_price >= ask) ||
                   (!order_side && has_bid && order_price <= bid);
```

- A buy at 7 against a best ask of 6 trades at **6**, the price already in the book.
- A buy at 3 against a best ask of 6 doesn't trade, so it's added to the book.
- `ready` is high only in WAIT, so every order source knows when the matcher is free.

---

## Where orders come from

![Order sources and feed selection](docs/images/feed-select.png)

### Manual orders

Set the side with SW[9] (1 = buy) and the price with SW[2:0], then press KEY[1]. A `key_edge` FSM turns each press into exactly one clock-cycle pulse, so holding the key places one order, not millions.

### Scripted market (ROM feed)

`market_feed` plays a scripted market stored in `market_rom`, sending one event every 2 seconds.

```mermaid
stateDiagram-v2
    direction LR
    FETCH --> LOAD: ROM word arrives one cycle later
    LOAD --> LOAD: end bit set (stop)
    LOAD --> DELAY: otherwise
    DELAY --> SEND: 2 s tick
    SEND --> FETCH: send for one cycle, next address
```

Each ROM word is 6 bits:

| Bit 5 | Bit 4 | Bit 3 | Bits 2–0 |
|---|---|---|---|
| end of script | news (1) or order (0) | side (1 = buy) | price, or the new fair price for news |

The script is designed so that news creates bargains on its own. Across one run, the bot makes 5 trades (3 buys, 2 sells) and earns 6.

### Random market (LFSR feed)

![Random feed](docs/images/random-feed.png)

An 8-bit linear-feedback shift register with taps 7, 5, 4 and 3 steps through all 255 non-zero states before repeating. Reset seeds it with `10100101`. Each tick, its bits are decoded into an event:

| Bits 7–5 | Bit 4 | Bit 3 | Bits 2–0 |
|---|---|---|---|
| event type: `000` = news, otherwise order | unused | side (1 = buy) | price 0–7 |

For example, `101 0 1 101` becomes a **buy order at price 5**. For a news event (top three bits `000`, about 1 in 8 events), the price bits become the new fair price instead.

### Choosing a feed and avoiding conflicts

SW[6] selects the ROM or random feed, and SW[7] pauses both. The market only sends an event when the matcher is ready, no bot or manual order is waiting, and there's no bargain left for the bot. That way market events never collide with other orders.

---

## The trading bot

![Trading bot logic](docs/images/trading-bot-logic.png)

```verilog
assign buy_bargain = has_ask & (ask < fair);                 // a sell listed below fair value
assign bargain     = buy_bargain | (has_bid & (bid > fair)); // or a buy paying above fair value
```

| Bargain | The bot... | Gain |
|---|---|---|
| Fair = 6, best ask = 5 | buys at 5 | 6 − 5 = **1** |
| Fair = 3, best bid = 5 | sells at 5 | 5 − 3 = **2** |

The bot always trades at the price already in the book, so its order executes immediately.

```mermaid
stateDiagram-v2
    direction LR
    IDLE --> SEND: bargain
    SEND --> DONE: order sent (one cycle)
    DONE --> DONE: matcher still busy
    DONE --> IDLE: ready (book updated)
```

- **SEND** lasts exactly one cycle. A bargain only appears right after the matcher updates the book, so the matcher is always free to take the bot's order.
- **DONE** waits until the matcher has finished the trade. Without it, the bot would see the same bargain again before the book updated and trade it twice.

### Measuring reaction time

A counter runs whenever a bargain is sitting in the book, and stops when the bot sends its order:

| Edge | What happens |
|---|---|
| 0 | The book changes and a bargain appears. |
| 1 | The bot (in IDLE) sees it and moves to SEND. |
| 2 | The order goes in, and HEX3 shows **2 cycles = 40 ns**. |

If a second bargain has to wait while the bot finishes its first trade, HEX3 shows how long it waited. So the display measures real waiting time, not a hard-coded value. The ModelSim run below shows both cases: `react` = 2 for a bargain the bot catches immediately, then 6 for one that waited while the matcher was busy.

![ModelSim waveform of trading_bot](docs/images/modelsim-bot.png)

### Tracking performance

Every bot trade adds its gain to an 8-bit earnings register, shown in hex on HEX5:HEX4 (it wraps at 256). LEDR[0] lights for half a second after each trade, so a one-cycle event is visible.

---

## VGA display

<p align="center">
  <img src="docs/images/vga-display.jpg" alt="VGA order book chart" width="520">
</p>

- **Green bars** are buy orders and **red bars** are sell orders: each order adds 4 pixels to its bar.
- The **yellow line** marks the current fair price.
- **Numbers** show the price levels and order counts.

![VGA drawer](docs/images/vga-drawer.png)

A drawing FSM (IDLE → LOAD → DRAW → NEXT) redraws the screen whenever the book or fair price changes. It snapshots the book first, so the picture is never half old and half new. It goes row by row, one pixel per clock, at 160 × 120 with 24-bit colour, over a background image. The pixel outputs are delayed one cycle to line up with the background ROM.

---

## Controls

| Input | Function |
|---|---|
| KEY[0] | Reset (fair price back to 4) |
| KEY[1] | Place a manual order |
| KEY[2] / KEY[3] | Fair price +1 / −1 |
| SW[9] | Order side: 1 = buy, 0 = sell |
| SW[2:0] | Order price (0–7) |
| SW[7] | Pause the market |
| SW[6] | Market mode: 0 = scripted ROM, 1 = random |

| Output | Shows |
|---|---|
| HEX0 / HEX1 | Best ask / best bid (dash = that side is empty) |
| HEX2 | Fair price |
| HEX3 | Bot reaction time in clock cycles (dash until the first trade) |
| HEX5:HEX4 | Total bot earnings in hex (00–FF) |
| LEDR[0] | Bot just traded |
| VGA | Live order book chart |

### Try it

1. Pause the market (SW[7] up), then press KEY[0] to reset.
2. Place a sell at 5: SW[9] down, SW[2:0] = `101`, press KEY[1].
3. Press KEY[2] twice to raise the fair price to 6. The bot buys the sell instantly: HEX3 shows 2, earnings go up by 1 and the LED flashes.
4. Unpause, flip SW[6] and watch the bot trade the random market on its own.

---

## Modules

| Module | What it does |
|---|---|
| `project` | Top level: order-source mux, bargain logic, wiring |
| `key_edge` | One-cycle pulse per key press |
| `counter4`, `order_book` | 16 up/down counters, one per price per side |
| `best_price` | Priority encoders for best bid and ask |
| `matching_fsm` | WAIT / CHECK / TRADE / ADD matching engine |
| `market_feed`, `market_rom` | Scripted market FSM and its ROM |
| `random_feed` | 8-bit LFSR market |
| `fair_price` | Fair-price register (news load, +1/−1) |
| `trading_bot` | Bot FSM and reaction-time counter |
| `bot_earnings`, `seg7`, `seg7_hex`, `trade_led` | Earnings, HEX displays and trade LED |
| `bar_drawer`, `count_mux`, `digit_font`, `background_rom` | VGA drawing pipeline |

## Building and running

**Hardware:** Terasic DE1-SoC (Cyclone V, 5CSEMA5F31C6), with a VGA monitor.

| File | What it is |
|---|---|
| `project.v` | All of the design's Verilog (top level `project`) |
| `project.qpf`, `project.qsf` | Quartus project and settings, including the DE1-SoC pin assignments |
| `jensen.mif` | Background image for the VGA adapter |
| `jensen.mem` | The same image for `background_rom` |

The VGA adapter (`vga_adapter.v`, `vga_address_translator.v`, `vga_controller.v`, `vga_pll.v`) is ECE241 course material and isn't included in this repo. Get those four files from the course and put them in a `vga_adapter/` folder next to `project.v`. `project.qsf` already expects them there.

1. Clone the repo and open `project.qpf` in Quartus Prime.
2. Add the VGA adapter files to `vga_adapter/` as described above.
3. Compile (Processing → Start Compilation).
4. Program the board with `output_files/project.sof` (Tools → Programmer).
5. Connect a VGA monitor, press KEY[0] to reset, and the scripted market starts trading.

## Future work

- Multiple bots with different strategies, competing on the same book.
- More price levels and deeper order-book counters.
- A live chart of the bot's portfolio on the VGA display.

## Credits

| | |
|---|---|
| **Ethan Yang**: exchange and bot | Manual order input, order book, best-price logic, matching FSM, scripted feed, fair-price register, trading bot and reaction counter, order selector, trade gain and HEX displays |
| **Jeremy Liu**: market and display | VGA drawer, font and background ROM, fair-price marker and redraw logic, random market feed and selection, earnings accumulator and hex decoder, trade LED |

The VGA output uses the `vga_adapter` module from the University of Toronto's ECE241 course materials.
