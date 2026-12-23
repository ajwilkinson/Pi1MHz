\ netevent.rom - Pi1MHz network events, for BASIC programs and for machine code.
\
\ *ONNET <handle> <event> PROC<name>   BASIC II only.  Calls the procedure by
\       itself when the event happens on that network handle (0-7), and carries on
\       with the program.  <event> is OPENED, MESSAGE, CLOSED or FAILED.
\ *ONNET WAIT   holds them off until *ONNET GO, while the program uses something
\       that they use too.
\ *ONNET OFF   stops them all.
\ OSWORD &67   opens, sends, reads and closes a WebSocket: see .osword.
\ *NETEVENT <handle>   makes anything that happens on that handle call the event
\       vector EVNTV at &220, with the event enabled by *FX 14,9 in the usual way:
\
\               A = 9 (the user event)    Y = the handles, bit N for handle N
\
\       The routine there must be quick, and must not use the services port at
\       &FCA6-&FCAB: the program it interrupted may be using it.
\       *NETEVENT <handle> OFF stops it, and so do closing the handle and BREAK.
\
\ The interrupt arrives as service call 5, which the MOS sends the ROMs for one it
\ does not recognise.  *NETEVENT takes no vector and no RAM.  *ONNET takes both,
\ until *ONNET OFF: see .onnet.  The registers are described in
\ src/net_service.h.  Plain 6502 code.
\
\ Build: beeb/netevent-rom/build.sh (needs beebasm).

OSEVEN = &FFBF
OSNEWL = &FFE7
OSASCI = &FFE3
CMDPTR = &F2                \ (CMDPTR),Y is the command line
SVC_ADDR = &FCA6            \ the services port: a 24-bit address, ...
SVC_DATA = &FCA9            \ ... the byte there, stepping on, ...
SVC_CMD = &FCAA             \ ... and the command register, then the result
EV_IRQ = &FC19              \ NET_EV_IRQ: write a bit back to clear it
EV_ID = &FC1A               \ NET_EV_ID: reads EV_THERE with the registers there
EV_THERE = &A9
CMD_IRQ = 57                \ NET_CMD_IRQ, and its modes
IRQ_OFF = 0
IRQ_EVENTS = 2
USER_EVENT = 9
SETTLE = 32                 \ about 80 us, as the 1MHz-WiFi ROM allows
BRKBLOCK = &100             \ errors are built here
OSRDRM = &FFB9
OSBYTE = &FFF4
ESCFLAG = &FF
ROMSEL = &F4                \ the MOS's copy of ...
ROMSELREG = &FE30           \ ... the ROM select register
BRKV = &202
EV_KINDS = &FC1B            \ NET_EV_OPENED, MESSAGE, CLOSED, FAILED
KINDS = 4
CMD_URL_OPEN = 60
CMD_URL_CLOSE = 63
CMD_URL_STATUS = 64
CMD_WS_RECV = 66
CMD_WS_SEND = 67
NET_PENDING = 1
OSWORD_NET = &67
WORK = &A8                  \ for * commands to use; .osword puts back what it found
HANDLE = WORK + 2           \ the handle last given to .block, with &F0 set
WORKSIZE = 6

\ BASIC II
PTRA = &0B                  \ the statement being run ...
PTRAOFF = &0A               \ ... and how far along it
GOSUBS = &25                \ how many GOSUBs are waiting to return ...
GOSUBLO = &5CC              \ ... and where to
GOSUBHI = &5E6
MAXGOSUBS = 26
ESCAPEBRK = &9839           \ the "Escape" error of its only escape check
TOKEN_PROC = &F2
TOKEN_CALL = &D6
TOKEN_RETURN = &F8

ORG &8000
GUARD &C000

.romstart       equb 0, 0, 0                \ no language entry
                jmp service
                equb &82                    \ service ROM
                equb copyright - romstart
                equb 1
.title          equs "NetEvent"
                equb 0
                equs "0.2"
.copyright      equb 0
                equs "(C)2026 Pi1MHz"
                equb 0

.service        cmp #5
                beq interrupt
                cmp #4
                bne notcommand
                jmp command
.notcommand     cmp #9
                beq help
                cmp #8
                bne notservice
                jmp osword
.notservice     rts

\ An empty bus must not look like an event, so check the ID first.
.interrupt      lda EV_ID
                cmp #EV_THERE
                bne notours
                lda EV_IRQ
                beq notours
                sta EV_IRQ                  \ answered: the Pi lets go of the line
                pha
                txa                         \ keep X and Y for the MOS, and A to hand on
                tsx
                pha
                tya
                pha
                lda &0101,X                 \ the handles: OSEVEN passes A on as Y
                ldy #USER_EVENT
                jsr OSEVEN
                jsr installed
                bne taken
                lda #1
                sta flag
                jsr kick
.taken
                pla
                tay
                pla
                tax
                pla
                lda #0                      \ claimed
                rts
.notours        lda #5
                rts

\ *HELP with nothing after it: the title and the command.
.help           pha
                txa
                pha
                tya
                pha
                lda (CMDPTR),Y
                cmp #13
                bne helpdone
                jsr OSNEWL
                ldx #0
.helploop       lda helptext,X
                beq helpdone
                jsr OSASCI
                inx
                bne helploop
.helpdone       pla
                tay
                pla
                tax
                pla
                rts
.helptext       equs "NetEvent 0.2", 13
                equs "  NETEVENT <handle> (OFF)", 13
                equs "  ONNET <handle> <event> PROC<name>", 13
                equs "  ONNET WAIT|GO|OFF", 13, 0

\ An unknown * command.  Ours are ONNET, and NETEVENT, then a handle 0-7, then
\ maybe OFF.
.command        pha
                txa
                pha
                tya
                pha
                ldx #onnetname - words
                jsr word
                bcc notonnet
                jmp onnet
.notonnet       ldx #name - words
                jsr word
                bcs ours
.nomatch        pla
                tay
                pla
                tax
                pla
                rts

.ours           jsr spaces
                sec
                sbc #'0'
                cmp #8
                bcs badsyntax
                pha                         \ the handle
                iny
                lda (CMDPTR),Y              \ nothing may touch the digit but a space
                cmp #13
                beq on
                cmp #' '
                bne badsyntax
                jsr spaces
                cmp #13
                beq on
                ldx #off - words
                jsr word
                bcc badsyntax
                jsr spaces
                cmp #13
                bne badsyntax
                lda #IRQ_OFF
                beq send                    \ always
.on             lda #IRQ_EVENTS
.badsyntax      jmp syntax
.send           tax
                pla
                jsr setirq
                beq commanddone
                jmp missing
.commanddone    pla                         \ Y, X and A of the service call
                tay
                pla
                tax
                pla
                lda #0                      \ claimed
                rts

\ Command 57, mode X, on handle A.  Returns NE if there are no event registers.
.setirq         ldy EV_ID
                cpy #EV_THERE
                bne setirqdone
                jsr block
                lda #CMD_IRQ
                sta SVC_DATA
                stx SVC_DATA
                jsr run
.setirqdone     rts

\ Point the services port at the command block of handle A, &FFFn00.
.block          ora #&F0
                sta HANDLE
                ldy #0
                sty SVC_ADDR
                sta SVC_ADDR + 1
                ldy #&FF
                sty SVC_ADDR + 2
                rts

\ Run the command in the block that .block was last given.  Result in A, with flags.
.run            lda HANDLE
                sta SVC_CMD
                ldy #SETTLE                 \ until the Pi has seen that, the last
.settle         dey                         \ command's result still shows
                bne settle
.wait           lda SVC_CMD                 \ bit 7 is set until it is done
                bmi wait
                rts

.spaces         lda (CMDPTR),Y              \ to the next character that is not one
                cmp #' '
                bne spacesdone
                iny
                bne spaces
.spacesdone     rts

\ Is the word at (CMDPTR),Y the one at words,X, in either case?  C set, and Y past
\ it, if so.  X says which it was only when it matches.
.word           tya
                pha
.wordloop       lda words,X
                beq wordend
                lda (CMDPTR),Y
                and #&DF
                cmp words,X
                bne wordno
                iny
                inx
                bne wordloop
.wordend        lda (CMDPTR),Y              \ it must end here
                cmp #' '
                beq wordyes
                cmp #13
                bne wordno
.wordyes        pla
                sec
                rts
.wordno         pla
                tay
                clc
                rts

.syntax         ldx #syntaxerr - errors
                equb &2C                    \ BIT abs: skip the next LDX
.missing        ldx #missingerr - errors
                equb &2C
.onnetsyntax    ldx #onnetsyntaxerr - errors
                equb &2C
.basic          ldx #basicerr - errors
                equb &2C
.full           ldx #fullerr - errors
\ An error: a BRK, its number and its text, run from RAM because the MOS looks for
\ the text with BASIC's ROM, not this one, paged in.
                ldy #0
                sty BRKBLOCK
.errloop        lda errors,X
                sta BRKBLOCK + 1,Y
                inx
                iny
                cmp #0
                bne errloop
                jmp BRKBLOCK

.words
.name           equs "NETEVENT", 0
.off            equs "OFF", 0
.onnetname      equs "ONNET", 0
.wait_          equs "WAIT", 0
.go             equs "GO", 0
.verbs          equb off - words, wait_ - words, go - words
.kindwords      equb opened - words, message - words, closed - words, failed - words
.opened         equs "OPENED", 0
.message        equs "MESSAGE", 0
.closed         equs "CLOSED", 0
.failed         equs "FAILED", 0
.errors
.syntaxerr      equb 220, "Syntax: NETEVENT <handle> (OFF)", 0
.missingerr     equb 221, "No Pi1MHz network events", 0
.onnetsyntaxerr equb 220, "Syntax: ONNET <handle> OPENED|MESSAGE|CLOSED|FAILED PROC<name>", 0
.basicerr       equb 222, "ONNET needs BASIC 2", 0
.fullerr        equb 223, "Too many ONNETs", 0
ASSERT afterwords - errors < 256

.afterwords
INCLUDE "onnet.asm"
INCLUDE "osword.asm"
.romend

SAVE "netevent.rom", romstart, &C000
