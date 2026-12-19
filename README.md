# FPGA Hardware-in-the-Loop Benchmark

Test your own hardware block on a real FPGA board, using MATLAB on a laptop.

MATLAB sends test data over Ethernet to a PYNQ-Z2 board. The board passes it through a
hardware block in the FPGA and sends the results back. MATLAB then checks every result.

The example block is a 32-bit adder. Replace it with your own block and keep the rest.

```text
 Laptop                         PYNQ-Z2 (Zynq-7020)
+--------+   UDP/Ethernet   +-----------+        +---------+        +------------+
| MATLAB | ---------------> | ARM (PS)  | -----> | AXI DMA | -----> | test block |
|        | <--------------- | C program | <----- |         | <----- | (PL)       |
+--------+                  +-----------+        +---------+        +------------+
```

## Folders

| Folder | What it has |
|---|---|
| `rtl/` | The test block, `adder_axis.v`. **This is the part you replace.** |
| `sim/` | Testbenches: the block alone, and the complete system |
| `vivado/` | Scripts that create the Vivado project and build the bitstream |
| `vitis/` | The C program for the ARM core, and the script that builds it |
| `scripts/` | Loads the bitstream and the program onto the board |
| `matlab/` | Makes test data, sends it and checks the results |

Everything the tools generate goes into a `build/` folder, which is not stored in git.

## What you need

- PYNQ-Z2 board, micro-USB cable and Ethernet cable
- A laptop with a **1 Gbps** Ethernet port or adapter
- Windows or Linux, with AMD Vivado and Vitis 2025.2
- MATLAB (no extra toolbox is needed)
- A serial terminal, such as Tera Term (Windows) or minicom (Linux)

## Run the example

Run these from the repo folder, in a terminal where `vivado` and `vitis` are on the PATH.

- **Windows:** the `.bat` files look for the tools in `C:\AMDDesignTools\2025.2`. If yours are
  somewhere else, set the folder first (Command Prompt): `set AMD_TOOLS=D:\your\folder\2025.2`
- **Linux:** put the tools on the PATH first, for example
  `source /tools/Xilinx/2025.2/Vivado/settings64.sh`, and the same file in the `Vitis` folder.
  To load the board, AMD's USB cable drivers must be installed.

**1. Simulate the block (no board needed)**

```
sim\run_sim.bat          (Windows)
bash sim/run_sim.sh      (Linux)
```

You should see `ALL TESTS PASSED`.

**2. Build the hardware**

```
vivado -mode batch -source vivado/create_project.tcl
vivado -mode batch -source vivado/build.tcl
```

This makes `build/design_1_wrapper.xsa`. If timing is not met, the script stops.

**3. Build the board program**

```
vitis -s vitis/build_app.py
```

**4. Connect the board**

- Set the boot jumper to **JTAG**.
- Connect the micro-USB and Ethernet cables, then switch the board on.
- Give the laptop's Ethernet port the fixed address `192.168.10.1`, mask `255.255.255.0`.
  The board uses `192.168.10.10`.
- Open the serial terminal at 115200 baud.

**5. Load the board**

```
scripts\load_board.bat           (Windows)
bash scripts/load_board.sh       (Linux)
```

The terminal should show `listening on UDP port 5001`. Check the link with
`ping 192.168.10.10`.

The board forgets the design when it is switched off. Run this step again after power-up.

**6. Run the test in MATLAB**, from the `matlab` folder

```matlab
make_test_dat                                        % makes test_vectors.dat, 10000 pairs
R = h2d_host("test_vectors.dat", "192.168.10.10");   % runs the test
h2d_show("192.168.10.10", [10 20 30], [1 2 3])       % shows a few results in a table
```

You should see `OVERALL : PASS`.

## Test your own block

**1. Put your logic in `rtl/adder_axis.v`.** Keep the module name and ports, so the block
design does not change. Each clock carries one 64-bit item in and one 64-bit item out:

| Signal | Bits | Adder example |
|---|---|---|
| `s_axis_tdata` | 31:0 | A |
| `s_axis_tdata` | 63:32 | B |
| `m_axis_tdata` | 31:0 | A + B |
| `m_axis_tdata` | 32 | carry |
| `m_axis_tdata` | 33 | signed overflow |
| `m_axis_tdata` | 63:34 | 0 |

Rules your block must follow:

- Give exactly one output for every input, in the same order.
- Every register must hold its value when `ce` is 0. Otherwise data is lost when the DMA pauses.
- `valid` and `tlast` must leave together with their data. If you add a pipeline register, delay them by one clock too.

If you add more source files, add them in `vivado/create_project.tcl` too, next to
`adder_axis.v`, and in `sim/run_sim.bat` or `sim/run_sim.sh`.

**2. Update the expected answers.** They are written for the adder in these places:

| File | What to change |
|---|---|
| `sim/tb_adder_axis.v` | function `model` |
| `sim/tb_vip.sv` | function `golden` (only for the full-system simulation) |
| `matlab/h2d_host.m` | section 2, "Golden reference" |
| `matlab/h2d_host.m` | `parseReply`, if you use result bits 63:34 |
| `matlab/h2d_show.m` | section "MATLAB's own answer" |

**3. Set the clock if you need to.** The test block runs at 100 MHz. To change it, edit
`CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ` in `vivado/design_1_bd.tcl`. This clock also drives
the DMA.

**4. Delete the `build` folder and repeat the steps above.** The C program does not change
as long as each item is 8 bytes in and 8 bytes out.

## Packet format

UDP port 5001, little-endian. Requests and replies have the same 12-byte header.

| Offset | Size | Field | Meaning |
|---|---|---|---|
| 0 | 4 | magic | `0x31443248` ("H2D1") |
| 4 | 4 | packet id | Chosen by MATLAB, copied into the reply |
| 8 | 2 | count | Number of items, 1 to 180 |
| 10 | 2 | flags | Bit 0: last packet. Bits 15:8: status, in replies (0 = OK) |
| 12 | 8 x count | data | The 64-bit items |

| Status | Meaning |
|---|---|
| 1 | Wrong magic |
| 2 | Count is 0 or more than 180 |
| 3 | Length does not match the count |
| 4 | The DMA or test block reported an error |

MATLAB sends one packet, waits for its reply, then sends the next. If no reply comes within
0.5 s, it sends the packet again, up to 3 times.

## Results with the example adder

Measured on a PYNQ-Z2 on 10 December 2026:

| Item | Result |
|---|---|
| Test pairs | 10,000 correct, 0 wrong, 0 missing |
| Bad-packet tests | 5 of 5 passed |
| Speed, MATLAB to board and back | 51,505 pairs/s |
| PL clock | 100 MHz |
| Timing | Met, worst setup slack +1.657 ns |
| FPGA use (whole design) | 2,590 LUTs, 3,642 flip-flops, 3 block RAMs, 0 DSPs |

The speed is limited by the wait for each Ethernet reply, not by the adder. Do not read it as
the speed of the test block.

These results come from the original project, which uses the same Verilog, C and MATLAB files.
The build scripts here were written later to recreate that project. What has been run from
this repo so far:

| Step | Windows 11 | Ubuntu 24.04 (WSL) |
|---|---|---|
| Block simulation (`run_sim`) | Passed | Passed |
| `create_project.tcl` | Passed | Passed |
| Full-system simulation (`run_vip_sim`) | Not run yet | Passed, 427 results checked |
| `build.tcl` and `build_app.py` | Not run yet | Not run yet |
| Loading the board | Not run yet | Not run yet |

## Full-system simulation (optional)

After `create_project.tcl`, this simulates the Zynq model, the DMA and the test block together:

```
sim\run_vip_sim.bat          (Windows)
bash sim/run_vip_sim.sh      (Linux)
```

You should see `OVERALL : PASS`.

## Common problems

| Problem | What to check |
|---|---|
| Ping fails | The laptop address is `192.168.10.1`, and the cable is in the right port |
| The board program hangs at start-up | The link must be 1 Gbps. At 100 Mbps the Ethernet driver stops, so try another cable |
| `no reply` in MATLAB | The board was loaded after the last power-up, and the firewall allows MATLAB |
| `STOP: missing file` when loading | Finish the Vivado and Vitis steps first |
| `STOP: ... already exists` | Delete that folder inside `build`, then run the script again |
| `timing NOT met` | Add pipeline registers to your block (follow the rules in "Test your own block"), or lower the clock |
| Critical warnings about DDR `DQS_TO_CLK_DELAY` | These come from the PYNQ-Z2 board settings. The tested build had them too |

## Limits

- Made for the PYNQ-Z2. Another board needs its own Zynq settings in `design_1_bd.tcl`.
- Each item is 64 bits in and 64 bits out.

## Third-party parts

The AXI DMA, interconnect, reset and Zynq blocks, and the lwIP library, come with the AMD
tools. They are not stored in this repo.
