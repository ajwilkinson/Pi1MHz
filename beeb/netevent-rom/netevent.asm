\ netevent.rom - turns Pi1MHz network events into BBC events.
\
\ With this ROM fitted, *NETEVENT <handle> makes anything that happens on that
\ network handle (0-7) call the event vector EVNTV at &220, with the event
\ enabled by *FX 14,9 in the usual way:
\
\       A = 9 (the user event)    Y = the handles, bit N for handle N
\
\ The routine there must be quick, and must not use the services port at
\ &FCA6-&FCAB: the program it interrupted may be using it.  Set a flag, and let
\ the program do the reading.  *NETEVENT <handle> OFF stops it, and so do closing
\ the handle and BREAK.
\
\ The interrupt arrives as service call 5, which the MOS sends the ROMs for one it
\ does not recognise, so no vector is taken and no RAM is used.  The registers are
\ described in src/net_service.h.  Works on a B, B+ and Master: plain 6502 code.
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

ORG &8000
GUARD &C000

.romstart       equb 0, 0, 0                \ no language entry
                jmp service
                equb &82                    \ service ROM
                equb copyright - romstart
                equb 1
.title          equs "NetEvent"
                equb 0
                equs "0.1"
.copyright      equb 0
                equs "(C)2026 Pi1MHz"
                equb 0

.service        cmp #5
                beq interrupt
                cmp #4
                beq command
                cmp #9
                beq help
                rts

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
.helptext       equs "NetEvent 0.1", 13
                equs "  NETEVENT <handle> (OFF)", 13, 0

\ An unknown * command.  Ours is NETEVENT, then a handle 0-7, then maybe OFF.
.command        pha
                txa
                pha
                tya
                pha
                ldx #0
.match          lda (CMDPTR),Y
                and #&DF                    \ either case
                cmp name,X
                bne nomatch
                iny
                inx
                cpx #nameend - name
                bne match
                lda (CMDPTR),Y              \ the name must end here
                cmp #' '
                beq ours
                cmp #13
                beq ours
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
                bcs syntax
                pha                         \ the handle
                iny
                lda (CMDPTR),Y              \ nothing may touch the digit but a space
                cmp #13
                beq on
                cmp #' '
                bne syntax
                jsr spaces
                cmp #13
                beq on
                ldx #0
.offloop        lda (CMDPTR),Y
                and #&DF
                cmp off,X
                bne syntax
                iny
                inx
                cpx #offend - off
                bne offloop
                jsr spaces
                cmp #13
                bne syntax
                lda #IRQ_OFF
                beq send                    \ always
.on             lda #IRQ_EVENTS
.send           tax
                lda EV_ID
                cmp #EV_THERE
                bne missing
                lda #0                      \ the handle's command block, &FFFn00
                sta SVC_ADDR
                pla
                ora #&F0
                sta SVC_ADDR + 1
                ldy #&FF
                sty SVC_ADDR + 2
                ldy #CMD_IRQ
                sty SVC_DATA
                stx SVC_DATA
                sta SVC_CMD
                ldx #SETTLE                 \ until the Pi has seen that, the last
.settle         dex                         \ command's result still shows
                bne settle
.wait           lda SVC_CMD                 \ bit 7 is set until it is done
                bmi wait
                bne missing
                pla                         \ Y, X and A of the service call
                tay
                pla
                tax
                pla
                lda #0                      \ claimed
                rts

.spaces         lda (CMDPTR),Y              \ to the next character that is not one
                cmp #' '
                bne spacesdone
                iny
                bne spaces
.spacesdone     rts

.syntax         ldx #syntaxerr - errors
                equb &2C                    \ BIT abs: skip the next LDX
.missing        ldx #missingerr - errors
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

.name           equs "NETEVENT"
.nameend
.off            equs "OFF"
.offend
.errors
.syntaxerr      equb 220, "Syntax: NETEVENT <handle> (OFF)", 0
.missingerr     equb 221, "No Pi1MHz network events", 0
.romend

SAVE "netevent.rom", romstart, &C000
