# IP/net service - as-built reference

What is implemented today, and how the Beeb drives it. The forward-looking
design is in [network-service-plan.md](network-service-plan.md) /
[network-service-stages.md](network-service-stages.md); this page is the
as-built ABI and status. Source: `src/net_service.c` / `src/net_service.h`.
Off unless **`net_enable=1`** in `Pi1MHz.cfg`.

> **STATUS 2026-10-07:** as-built, checked against `net_service.[ch]`.
> `https://` is implemented (lwIP altcp TLS over mbedTLS, `LWIP_ALTCP_TLS`
> in `src/wifi/lwipopts.h`; failures report `NET_ERR_TLS` &31). The Beeb has
> handles 0-7 (`NET_BEEB_HANDLES`); higher ones belong to the Pi-side FujiNet
> device and modem. POST/PUT/DELETE/HEAD exist only through the Pi-side C API
> (`net_capi_*`, used by the FujiNet device); the Beeb's `url_open` is GET.

## Where it lives

A service on the `&FCA6` services port (command range 45-79 in `services.h`),
shaped exactly like the FAT and AUN services. The FRED write handler latches
the request in FIQ; `net_service_poll()` does every lwIP call on the main loop.
Async ops return `NET_PENDING`; the Beeb re-issues the command to poll. TCP is
written against lwIP's `altcp` (maps to `tcp_*` at `LWIP_ALTCP=0`; TLS in use for `https://`).

## Wire protocol (how the Beeb issues a command)

The command block for handle N (0-7, `NET_BEEB_HANDLES`; 8-15 answer `&23` `NET_ERR_PARAM`) is at JIM offset `&FFF000 + N*&100`.

1. Set the 24-bit address pointer: `&FCA6`=low, `&FCA7`=mid, `&FCA8`=high.
2. Write the command byte then its args through the auto-incrementing data
   port `&FCA9` (or `!&FCA6=...` to write four bytes at once).
3. Dispatch: write `&F0+N` to the command register `&FCAA`.
4. Poll `&FCAA`: **bit 7 set = busy**, the poll hasn't run yet - spin. Then the
   byte is the result: `&00`=OK, `&01`=`NET_PENDING` (async in progress -
   re-dispatch), `&20`=EOF, `&21..&3F`=errors, `&28`=`NET_ERR_DISABLED`,
   `&2A..&2F` TCP failure detail, `&30` HTTP status not 2xx (a WebSocket
   refused), `&31` TLS, `&32` the peer broke the WebSocket protocol.
5. Result fields (resolved IP, byte counts, status) are read back from the
   block through the data port. Bulk payload lives in a JIM data buffer
   addressed by a 24-bit offset in the command block.

See `beeb/net/NETDEMO.BAS` (raw sockets) and `NETHTTP.BAS` (N: device) for
worked examples, and `net_service.h` for the exact field layouts.

## Commands

Layer 1 - raw sockets (handle = command-register low nibble, like a FAT file):

| # | Command | Notes |
|---|---------|-------|
| 45 | open | `[1]` type (0 TCP, 1 UDP) |
| 46 | dns | `[1..]` hostname → `[4..7]` IPv4 (async) |
| 47 | connect | `[1..4]` IPv4, `[5..6]` port (async) |
| 48 | bind | `[1..2]` local port (UDP bind now / TCP listen later) |
| 49 | listen | opens a listener; each poll yields an accepted handle in `[1]` |
| 50 | send | `[1..3]` len, `[4..7]` JIM src → `[1..3]` queued |
| 51 | recv | `[1..3]` max, `[4..7]` JIM dst → `[1..3]` read (EOF once closed+drained) |
| 52 | recv_avail | → `[1..3]` bytes waiting |
| 53 | close | graceful |
| 54 | status | `[1]` state, `[2]` flags, `[3..6]` remote IP, `[7..8]` port, `[9..11]` rx_avail |
| 55 | udp_sendto | `[1..4]` IP, `[5..6]` port, `[7..9]` len, `[10..13]` JIM src |
| 56 | udp_recvfrom | → `[1..4]` peer IP, `[5..6]` port, `[7..9]` len, payload to `[10..13]` JIM dst |
| 57 | irq | `[1]` 0=off (default) / 1=hold nIRQ while any handle has unread data / 2=nIRQ for events on this handle, see [Events](#events) - only with a handler installed |
| 58 | copy_public | internal: `[1]` count (1-240), `[2..3]` dest - copies from the scratch page `&FFF100` into the public 64K JIM |

Layer 2 - the N: device (open a URL like a file):

| # | Command | Notes |
|---|---------|-------|
| 60 | url_open | `[1]` open mode (FujiNet aux: 4=read, 8=write, 12=read-write, 13=dir), `[2..]` `scheme://host[:port][/path]`; async |
| 61 | url_read | like recv; the HTTP adapter strips response headers, returns only the body |
| 62 | url_write | like send |
| 63 | url_close | |
| 64 | url_status | `[1..4]` FujiNet **DVSTAT** {bytes_waiting_lo, hi, connected, error}; then native `[5]` state, `[6]` flags, `[7..8]` HTTP code |

WebSocket messages, on a handle opened with `WS:` or `WSS:`:

| # | Command | Notes |
|---|---------|-------|
| 66 | ws_recv | `[1..3]` max, `[4..7]` JIM dst → `[1..3]` read, `[8]` type (1 text, 2 binary, 255 nothing waiting), `[9]` bit 0 = this message is not finished, ask again (even after 0 bytes); at EOF `[10..11]` close code |
| 67 | ws_send | `[1..3]` len, `[4..7]` JIM src, `[8]` type (1 text, 2 binary): one whole message. `NET_PENDING` until all of it is queued; re-issue it unchanged |
| 68 | ws_headers | `[1..3]` len, `[4..7]` JIM src: extra `Name: value` CR LF lines (up to 1024 bytes) for this handle's next WebSocket open, such as `Authorization`. Used once |

Schemes: `TCP:` (raw stream wrapper), `HTTP:`/`HTTPS:` (GET + header-strip + status; HTTPS default port 443),
`UDP:` (connectionless - `url_open` binds an ephemeral local port and remembers
the URL's host:port; `url_write` sends a datagram there, `url_read` returns the
next datagram's payload, no EOF), and `TNFS:` (a TNFS server over UDP :16384).
For TNFS a URL path naming a file (`TNFS://host/path/file`) does MOUNT `/` ->
OPEN read-only, `url_read` reads chunks until EOF, `url_close` does CLOSE +
UMOUNT; a path ending in `/` (`TNFS://host/dir/`) does OPENDIR instead, and each
`url_read` returns one directory entry name until end-of-directory (EOF).
Opening a TNFS file with the `url_open` write bit (`[1]` bit 3) does OPEN
`O_WRONLY|O_CREAT|O_TRUNC`, and `url_write` sends WRITE chunks (returns bytes
written); a read-only handle refuses writes. `TELNET:` is a raw TCP stream
(default port 23) run through an IAC filter: server option negotiation is
answered minimally (accept `WILL ECHO`/`WILL SGA`, refuse the rest), `IAC IAC`
unescapes to `0xFF`, subnegotiations and `CR NUL` are dropped, so `url_read`
gives the Beeb clean text - for BBSs/MUDs; url_write escapes outbound 0xFF as IAC IAC. The Beeb's `url_open` always
sends GET (POST/PUT/DELETE/HEAD are Pi-side C API only); chunked transfer
encoding is not implemented. TCP:/UDP: need an explicit `:port` (TNFS: 16384, TELNET: 23).

`WS:`/`WSS:` (default ports 80 and 443) are a WebSocket client, RFC 6455, in
`src/net_ws.[ch]`: `url_open` is done once the server has accepted the upgrade.
The service does the framing and masking and answers pings and closes, so the
Beeb sees whole messages. `ws_recv` never crosses from one message into the
next; `url_read` runs them together, and `url_write` sends each call as one text
message. `url_status` counts the few bytes of frame header still in the ring in
its bytes waiting. The close code is 1005 if the server gave none and 1006 if the
connection just ended. No extensions (so no compression), no subprotocol check,
and text is not checked to be UTF-8. No redirects: a 3xx is `&30`.

## Events

The Beeb can learn that a handle has news without running a command, by looking
at registers in FRED at `net_addr` (`&FC18` as shipped):

| Address | Register | |
|---|---|---|
| `&FC18` | pending | bit N: something happened on handle N. For the program |
| `&FC19` | interrupt | the same, for handles that asked with command 57 mode 2; nIRQ is low while it is not 0. For the interrupt handler |
| `&FC1A` | ID | reads `&A9` when the registers are there |
| `&FC1B` | opened | an open worked |
| `&FC1C` | message | there is something to read: for a WebSocket, a whole message |
| `&FC1D` | closed | an open connection has ended, for any reason |
| `&FC1E` | failed | an open did not work |

Writing a register clears the bits written as 1, so `LDA &FC19 : STA &FC19`
answers an interrupt and loses nothing that arrives in between. An event is
anything the network did that a command would now show: data, a finished or
failed open, a lookup, a connection to accept, a close, or room for the rest of
a send. The first two registers do not say which; the last four do. Pings and the Beeb's own commands raise none.
An open goes forward only when it is re-issued. For a URL open on a handle with mode
2 on, the Pi does that itself, until opened or failed.

`message` comes back when a read leaves another waiting, without an interrupt, and
goes when nothing is left. So clear it, read one message, and look again.

The handler must not run a command. The services port is one address pointer and
one result register, and the program it interrupted may be half way through using
them. It answers the interrupt and sets a flag. The program then clears its flag,
clears `&FC18`, and reads the handle until nothing is waiting, in that order.

Four ways to use them:

- **No interrupts**: look at `&FC18`, one byte, as often as you like. Often enough.
- **A BASIC procedure that runs by itself** (`beeb/netevent-rom`): `*ONNET 0 MESSAGE
  PROCmessage`, on a Model B with BASIC II. See that directory's README, and
  `beeb/net/ONNET.BAS`.
- **NetEvent ROM, for machine code**: `*NETEVENT <handle>` turns events into the
  MOS's user event, `EVNTV` with A=9 and Y=the handles. It answers service call 5, so
  takes no vector and no RAM.
- **Your own handler** on `IRQ2V`. `beeb/net/NETEVT.BAS` has one, and one for the ROM's
  event.

Closing the handle or BREAK stops its interrupts. If one is not answered for a
second, the Pi lets go of nIRQ and stops that handle interrupting, so a missing
handler costs a second and not the machine.

## Design notes

- **RX**: an 8 KB per-handle NOINIT ring. TCP is a byte stream; UDP holds
  `[4 ip][2 port][2 len][payload]` records. Drop-free back-pressure - `recv_cb`
  returns `ERR_MEM` (without freeing) to park a pbuf lwIP re-presents once the
  Beeb drains, and the advertised window is clamped to the ring.
- **WebSocket RX**: a 64 KB ring of its own, allocated by the open. It holds a
  full TCP window, so nothing is ever refused; the window reopens as the Beeb
  reads. Refusing a segment makes lwIP drop the ones behind it, and the sender's
  retransmission backoff then grows with every stall (seen on the host with real
  lwIP: a 64 KB message timed out after 10 s, and takes 0.02 s this way).
- **nIRQ**: **opt-in** (`irq`, command 57) and **disarmed by default**. When
  armed with mode 1 it is level-triggered via `services_irq_set` - asserted while any handle
  has unread RX, cleared when drained. A purely polling client (NETDEMO/NETHTTP)
  installs no IRQ handler, so it must leave nIRQ disarmed: a level-triggered
  line that stayed asserted with RX unread would lock the Beeb in an IRQ storm.
  A Beeb reset disarms it (the handler is gone). Found on hardware.
- **BBC reset**: all pcbs are torn down from the poll (never lwIP from
  init/FIQ); the handle table (BSS) is clean on first boot.
- Every JIM offset/length and the hostname/URL strings are bounds-checked
  (`net_buffer_ok`/`net_string_ok`) - the command block is untrusted.

## Status

- **Raw sockets (45-56): DONE, host-tested + hardware-validated** on a real
  BBC Master + Pi - TCP connect over WiFi, send, live DNS resolve, a raw connect
  to a LAN server, and a UDP `sendto`/`recvfrom` echo round-trip (payload back,
  peer IP/port decoded), all over the bus. See `beeb/net/NETUDP.BAS`.
- **N: device (60-64): host-tested + hardware-validated** - HTTP GET on a real
  Master against a controlled LAN server: body returned with response headers
  stripped, HTTP status 200, clean EOF. UDP: host-tested. **TNFS:
  hardware-validated** - a real BBC Master listed a share (OPENDIR/READDIR of
  HELLO.TXT + README), read a 36-byte file (OPEN/READ/EOF), and wrote a 31-byte
  file then read it back (OPEN-for-write/WRITE/CLOSE, then OPEN/READ) off a TNFS
  server over the 1MHz bus, with correct MOUNT/UMOUNT sessions; the codec
  (`src/net_tnfs.[ch]`) is separately unit-tested. **TELNET: hardware-validated**
  - a real Master connected to a telnet server, showed the IAC-stripped banner
  (`IAC IAC` -> one `0xFF`), and its negotiation replies were exactly
  `DO ECHO`/`DO SGA`/`WONT NAWS`. Host tests: `src/tests/net`, 184 + 35 + 17
  checks under ASan/UBSan incl. a fuzzer. See `beeb/net/NETTNFS.BAS`, `NETTEL.BAS`.
- **nIRQ**: opt-in (`irq`, 57), default disarmed - see Design notes; a stuck
  nIRQ froze the Beeb when asserted for a polling client, fixed 2026-08-03.
- HTTPS: implemented (see STATUS above).
- **WebSocket (66-68): host-tested only, not yet run on a Pi.** `src/tests/net`,
  and this service with real lwIP and mbedTLS on a Linux tap device against the
  Python `websockets` server: `ws://` and `wss://`, messages of 0 to 200,000
  bytes both ways, fragments, pings, closes from both ends, a refusal and an
  untrusted certificate. `beeb/net/NETWS.BAS` ran against the same thing from an
  emulated Model B and Master.
- **Events: host-tested and run in an emulator, not yet on a Pi.** `src/tests/net`;
  and jsbeeb as a Model B and a Master, with this service answering its bus and
  real WebSocket traffic: 60 messages at random times, all received in order,
  with the ROM and without it. `*ONNET` on the Model B: 60 messages and 158 echoes
  of its own sends, each delivered once and in order to a procedure while the
  program checked its own arithmetic, and again while it wrote and read files on
  disc. The registers' timing on a real bus is untested.
- Not started: a native sideways-ROM `*`-command API.
