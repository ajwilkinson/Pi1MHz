# NetEvent ROM

Network events from Pi1MHz, for BASIC programs and for machine code. It needs
`net_enable=1` and `net_addr=0x18` (as shipped) in `Pi1MHz.cfg`. Build it with
`build.sh`, which needs [beebasm](https://github.com/stardot/beebasm).

## Procedures that run by themselves

BASIC II only: a Model B or B+.

    10 *ONNET 0 OPENED PROCopened
    20 *ONNET 0 MESSAGE PROCmessage
    30 *ONNET 0 CLOSED PROCclosed
    40 *ONNET 0 FAILED PROCfailed

| Command | |
|---|---|
| `*ONNET <handle> <event> PROC<name>` | call this procedure when the event happens on handle 0-7. It may have parameters: `PROCmessage(0)` |
| `*ONNET WAIT`, `*ONNET GO` | hold them off, and let them in again. These nest |
| `*ONNET OFF` | stop them all |

Each open gets one `OPENED` or `FAILED`. `MESSAGE` is called once for each message, if
it reads one each time. `CLOSED` is called once, after the last message.

Things to know:

- A procedure starts between two statements of the program, usually the next two. It
  cannot start during `INPUT`, `GET` or `INKEY`, at the end of `UNTIL`, `NEXT`,
  `GOTO` or `RETURN`, or while another is running. A loop with nothing else in it,
  such as `REPEAT UNTIL FALSE`, keeps it out for ever.
- Use `LOCAL`. Where the program and a procedure share something, such as a buffer,
  put `*ONNET WAIT` and `*ONNET GO` around the program's use of it.
- Do not use the services port from BASIC while they are on: use OSWORD &67, which
  finishes one command before the next can start.
- An error in one goes to `ON ERROR` as usual, and later events still arrive.
- They stop when the program ends. Use `*ONNET OFF` before `CHAIN`.
- They use &380-&3DF and &9C0-&AFF, so not with cassette, `*ROM` or RS423. There is
  room for about seven names of ten letters.
- They claim BRKV and the vectors for the MOS calls that look at ESCAPE.

How it works is at the top of `onnet.asm`.

## OSWORD &67

A WebSocket operation in one call. X and Y point to a block:

| Offset | |
|---|---|
| 0 | 0 open, 1 send, 2 read, 3 close, 4 why it failed |
| 1 | handle, 0-7 |
| 2-3 | address of the URL, ending in 13, or of the message. Allow 256 bytes |
| 4 | length to send, or the most to read; on return, the length read |
| 5 | result: 0, or the net service's error number |
| 6 | from read, 1 if this message has more to come |
| 6-7 | the server's closing code when read gives &20, or the HTTP status from 4 |

With `*ONNET`, open returns at once. Without, it waits. `../net/ONNET.BAS` has BASIC
procedures for all five, to copy. It does not work from a second processor.

## Machine code

`*NETEVENT <handle>` turns events on a handle into the MOS's user event: with
`*FX 14,9`, `EVNTV` is called with A=9 and Y=the handles, one bit each.
`*NETEVENT <handle> OFF` stops it. This works on a Master too.
