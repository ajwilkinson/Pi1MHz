\ *ONNET: a BASIC procedure that calls itself.
\
\ BASIC II looks at the escape flag in one place, at the end of nearly every
\ statement, and raises "Escape" if it is set.  So:
\
\ - The network interrupt sets the flag (.kick).
\ - .brkstub, on BRKV, sees that error before BASIC does.  If BASIC was about to
\   go on to the next statement (.safe), it puts where BASIC had got to on
\   BASIC's own GOSUB stack, and points it at a line in RAM (.line):
\
\       :PROCname:CALL&A00:RETURN
\
\   CALL &A00 lets the next event in.  If BASIC was doing something else, such as
\   UNTIL or GOTO, it lets it, with the flag still set, and gets the next one.
\ - Nothing but BASIC may see the flag set, or INPUT, GET and the filing systems
\   would think that ESCAPE had been pressed.  So the vectors for those go through
\   .common, which hides it while they run.
\
\ The real ESCAPE still works: the MOS shifts a 1 into the top of the flag, so on
\ top of ours it leaves bit 6 set too.
\
\ RAM: &380-&3DF and &9C0-&AFF, which the MOS uses only for cassette, *ROM and
\ RS423.
\
\ The RAM is out of date once BASIC has been back to its prompt.  .common notices
\ any MOS call from there, as BASIC then runs the line at &700.

\ The procedures: a byte with the event in bits 4-5 and the handle in 0-2, the
\ name, 13; and &FF after the last.
names = &380
NAMESPACE = 96
line = &9C0                 \ the hidden line
MAXNAME = 40                \ the longest name, with any parameters
flag = line + MAXNAME + 12  \ an event may be waiting to be called
busy = flag + 1             \ a procedure is running, or being chosen, or how
                            \ many WAITs are in force
armed = flag + 2            \ the escape flag is ours
inside = flag + 3           \ how many MOS calls are running
stale = flag + 4            \ BASIC has been back to its prompt
savedx = flag + 5
savedy = flag + 6
kind = flag + 7
bits = flag + 8
savedrom = flag + 9
savedtag = flag + 10
stateend = flag + 11
ASSERT stateend <= &A00

\ ---- the part that runs in RAM --------------------------------------------

ORG &A00
.ram
\ The hidden line's CALL &A00: the procedure has finished.
.finished       lda #0
                sta busy
\ Set the escape flag if there is an event to call and it is safe to.  Uses A.
.kick           php
                sei
                lda flag
                beq kickdone
                lda busy
                ora inside
                ora armed
                bne kickdone
                bit ESCFLAG
                bmi kickdone
                lda #&80
                sta armed
                sta ESCFLAG
.kickdone       plp
                rts

.brkstub        stx savedx
                sty savedy
                lda armed
                beq notours2
                bit ESCFLAG                 \ a real one on top of ours
                bvs notours2
                lda &FD
                cmp #LO(ESCAPEBRK)
                bne notours2
                lda &FE
                cmp #HI(ESCAPEBRK)
                bne notours2
                lda ROMSEL
                sta savedrom
                lda #0                      \ our ROM number is put here
.ourrom         sta ROMSEL
                sta ROMSELREG
                jmp dispatch
.back           lda savedrom
                sta ROMSEL
                sta ROMSELREG
                ldx savedx
                ldy savedy
                rts
.notours2       lda #0                      \ an error ends every procedure and
                sta busy                    \ MOS call that was running
                sta inside
                sta armed
                equb &4C                    \ JMP the old BRKV
.oldbrk         equw 0

\ One for each vector in .vectors: the old one is kept after its JSR.
.stubs
FOR n, 1, 10
                jsr common
                equw 0
NEXT
\ Swap the JSR's return address for two: the old vector, then .leave.
.common         pha
                pha
                pha
                txa
                pha
                tya
                pha
                tsx
                ldy &106,X                  \ the stub's JSR, all in this page
                lda ram + 1,Y
                sta &104,X
                lda ram + 2,Y
                sta &105,X
                lda #LO(leave - 1)
                sta &106,X
                lda #HI(leave - 1)
                sta &107,X
                inc inside
                lda armed
                beq hidden
                lda #0
                sta armed
                bit ESCFLAG
                bvs hidden
                sta ESCFLAG
.hidden         lda PTRA + 1
                eor #7
                bne running
                inc stale
                bne running
                inc stale
.running        pla
                tay
                pla
                tax
                pla
                rts
.leave          php
                pha
                lda inside
                beq left
                dec inside
.left           jsr kick
                pla
                plp
                rts
.ramend
ASSERT ramend <= &B00

\ ---- the part that stays in the ROM ----------------------------------------

ORG afterwords
.ramimage       skip ramend - ram
COPYBLOCK ram, ramend, ramimage

.vectors        equb &08, &0A, &0C, &10, &12, &14, &16, &18, &1A, &1C

\ Return addresses, less one, of the escape checks after which BASIC goes on to
\ the statement at PTRA, having no other use for it.
.safelo         equb &9A, &00, &F0, &17, &10
.safehi         equb &8B, &8C, &8B, &93, &8F
SAFE = 5
\ What must be in BASIC's ROM for all this to be so: address, length, bytes.
.basic2         equw &987B : equb 5, &24, &FF, &30, &B9, &60
                equw &9838 : equb 3, &00, &11, &45
                equw &8B98 : equb 3, &20, &57, &98
                equw &8BFE : equb 3, &20, &13, &98
                equw &8BEE : equb 3, &20, &13, &98
                equw &9315 : equb 3, &20, &52, &98
                equw &8F0E : equb 3, &20, &52, &98
                equw 0
.bitmask        equb 1, 2, 4, 8, 16, 32, 64, 128

\ EQ if *ONNET is in force.
.installed      lda BRKV
                cmp #LO(brkstub)
                bne installeddone
                lda BRKV + 1
                cmp #HI(brkstub)
.installeddone  rts

\ From .brkstub, with BASIC's "Escape" error on the stack.
.dispatch       pla                         \ flags and address of the BRK: gone
                pla
                pla
                lda stale
                bne dispatchstale
                tsx
                ldy #SAFE - 1
.safeloop       lda &101,X
                cmp safelo,Y
                bne notsafe
                lda &102,X
                cmp safehi,Y
                beq issafe
.notsafe        dey
                bpl safeloop
.notnow         jmp back
.dispatchstale  jsr uninstall
                jmp back
.issafe         ldy GOSUBS
                cpy #MAXGOSUBS
                bcs notnow
                lda #1
                sta busy
                lda #0
                sta armed
                sta ESCFLAG
                sta flag
                sta kind
.kindloop       ldy kind
                lda EV_KINDS,Y
                beq nextkind
                sta bits
                ldx #0
.nameloop       lda names,X
                bmi nextkind
                lsr A
                lsr A
                lsr A
                lsr A
                cmp kind
                bne nextname
                lda names,X
                and #7
                tay
                lda bitmask,Y
                and bits
                bne found
.nextname       inx
                lda names,X
                cmp #13
                bne nextname
                inx
                bne nameloop
.nextkind       inc kind
                lda kind
                cmp #KINDS
                bne kindloop
                jsr finished                \ nothing: but one may have just come
                jmp back
.found          ldy kind
                sta EV_KINDS,Y
                lda #1                      \ look again after this one
                sta flag
                ldy #2
.copyname       inx
                lda names,X
                cmp #13
                beq copied
                sta line,Y
                iny
                bne copyname
.copied         ldx #0
.copytail       lda tail,X
                sta line,Y
                iny
                inx
                cpx #tailend - tail
                bne copytail
                lda #':'
                sta line
                lda #TOKEN_PROC
                sta line + 1
                ldy GOSUBS
                lda PTRA
                sta GOSUBLO,Y
                lda PTRA + 1
                sta GOSUBHI,Y
                inc GOSUBS
                lda #LO(line)
                sta PTRA
                lda #HI(line)
                sta PTRA + 1
                jmp back
.tail           equs ":", TOKEN_CALL, "&A00:", TOKEN_RETURN, 13
.tailend
ASSERT finished = &A00
ASSERT MAXNAME + 2 + tailend - tail <= flag - line

\ Give back the vectors that are still ours, and stop the interrupts.  Keeps
\ nothing.  Does nothing if not installed.
.uninstall      jsr installed
                bne uninstalled
                lda oldbrk
                sta BRKV
                lda oldbrk + 1
                sta BRKV + 1
                ldx #0
.unhook         lda names,X
                bmi unhookvectors
                and #7
                stx savedtag
                ldx #IRQ_OFF
                jsr setirq
                ldx savedtag
.unhookname     inx
                lda names,X
                cmp #13
                bne unhookname
                inx
                bne unhook
.unhookvectors  php
                sei
                lda #0
                sta flag
                lda armed
                beq unhookloops
                lda #0
                sta armed
                sta ESCFLAG
.unhookloops    ldx #9
                ldy #45
.unhookloop     txa
                pha
                lda vectors,X
                tax
                tya
                clc
                adc #LO(stubs)
                cmp &200,X
                bne unhooknext
                lda &201,X
                cmp #HI(stubs)
                bne unhooknext
                sec                         \ it is one less than the address
                lda stubs + 3,Y
                adc #0
                sta &200,X
                lda stubs + 4,Y
                adc #0
                sta &201,X
.unhooknext     tya
                sec
                sbc #5
                tay
                pla
                tax
                dex
                bpl unhookloop
                plp
.uninstalled    rts

.install        ldx #0
.installcopy    lda ramimage,X
                sta ram,X
                inx
                cpx #ramend - ram
                bne installcopy
                lda #&FF
                sta names
                lda ROMSEL
                sta ourrom - 1
                lda #0
                ldx #stateend - flag - 1
.installclear   sta flag,X
                dex
                bpl installclear
                php
                sei
                lda BRKV
                sta oldbrk
                lda BRKV + 1
                sta oldbrk + 1
                lda #LO(brkstub)
                sta BRKV
                lda #HI(brkstub)
                sta BRKV + 1
                ldx #9
                ldy #45
.hookloop       txa
                pha
                lda vectors,X
                tax
                sec
                lda &200,X
                sbc #1
                sta stubs + 3,Y
                lda &201,X
                sbc #0
                sta stubs + 4,Y
                tya
                clc
                adc #LO(stubs)
                sta &200,X
                lda #HI(stubs)
                sta &201,X
                tya
                sec
                sbc #5
                tay
                pla
                tax
                dex
                bpl hookloop
                plp
                rts

\ EQ if the language is BASIC II.  Keeps Y.
.isbasic2       tya
                pha
                lda #&FC                    \ the language's ROM
                ldx #0
                ldy #&FF
                jsr OSBYTE
                stx WORK
                ldx #0
.basicloop      lda basic2,X
                sta &F6
                inx
                lda basic2,X
                beq basicyes                \ the end, with EQ
                sta &F7
                inx
                lda basic2,X
                sta WORK + 1
.basicbyte      inx
                txa
                pha
                ldy WORK
                jsr OSRDRM
                sta WORK + 3
                pla
                tax
                lda WORK + 3
                cmp basic2,X
                bne basicyes                \ no, with NE
                inc &F6
                bne basicsame
                inc &F7
.basicsame      dec WORK + 1
                bne basicbyte
                inx
                bne basicloop
.basicyes       php
                pla
                sta WORK + 3
                pla
                tay
                lda WORK + 3
                pha
                plp
                rts

\ The command, with Y past its name, and Y, X and A of the service call stacked.
.onnet          jsr spaces
                ldx #2
.onnetverb      txa
                pha
                lda verbs,X
                tax
                jsr word
                pla
                tax
                bcs onnetverbed
                dex
                bpl onnetverb
                bmi onnetset
.onnetverbed    jsr spaces
                cmp #13
                bne onnetbad
                txa
                beq onnetoff
                jsr installed
                bne onnetquit
                dex
                beq onnetwait
                lda busy                    \ GO: .leave does the .kick
                beq onnetquit
                dec busy
.onnetquit      jmp commanddone
.onnetwait      inc busy
                bne onnetquit
.onnetoff       jsr uninstall
                jmp commanddone
.onnetbad       jmp onnetsyntax
.onnetset       sec
                lda (CMDPTR),Y
                sbc #'0'
                cmp #8
                bcs onnetbad
                pha                         \ the handle
                iny
                lda (CMDPTR),Y
                cmp #' '
                bne onnetbad1
                jsr spaces
                ldx #KINDS - 1
.onnetkind      txa
                pha
                lda kindwords,X
                tax
                jsr word
                pla
                tax
                bcs onnetproc
                dex
                bpl onnetkind
.onnetbad1      pla
                jmp onnetbad
.onnetproc      txa                         \ the event and the handle together
                asl A
                asl A
                asl A
                asl A
                sta WORK
                pla
                ora WORK
                pha
                jsr spaces
                cmp #TOKEN_PROC             \ typed, it is spelt out
                beq onnettoken
                ldx #0
.onnetspelt     lda (CMDPTR),Y
                cmp proc,X
                bne onnetbad1
                iny
                inx
                cpx #4
                bne onnetspelt
                dey
.onnettoken     iny
                lda (CMDPTR),Y
                cmp #'0'                    \ a name, at least
                bcc onnetbad1
                lda EV_ID
                cmp #EV_THERE
                bne onnetmissing
                jsr isbasic2
                bne onnetbasic
                jsr installed
                bne onnetfresh
                lda stale
                beq onnetready
                jsr keepy
.onnetfresh     jsr keepinstall
.onnetready     pla
                sta savedtag
                jsr addname
                bcs onnetfull
                lda savedtag
                and #7
                ldx #IRQ_EVENTS
                jsr setirq
.onnetdone      jmp commanddone
.onnetmissing   jmp missing
.onnetbasic     jmp basic
.onnetfull      jmp full
.proc           equs "PROC"

.keepy          tya
                pha
                jsr uninstall
                pla
                tay
                rts
.keepinstall    tya
                pha
                jsr install
                pla
                tay
                rts

\ Add the name at (CMDPTR),Y for savedtag, in place of any it had.  C set if there
\ is no room.
.addname        php
                sei
                ldx #0
.addfind        lda names,X
                bmi addend
                cmp savedtag
                beq addremove
.addskip        inx
                lda names,X
                cmp #13
                bne addskip
                inx
                bne addfind
.addremove      stx WORK                    \ close the gap
                tya
                pha
.addgap         inx
                lda names,X
                cmp #13
                bne addgap
                ldy WORK
.addmove        inx
                lda names,X
                sta names,Y
                iny
                cmp #&FF
                bne addmove
                pla
                tay
                ldx WORK
                jmp addfind
.addend         stx WORK
                lda savedtag
                sta names,X
                lda #MAXNAME
                sta WORK + 1
.addcopy        inx
                cpx #NAMESPACE - 1
                bcs addfull
                lda (CMDPTR),Y
                sta names,X
                iny
                cmp #13
                beq added
                dec WORK + 1
                bpl addcopy
.addfull        ldx WORK
                lda #&FF
                sta names,X
                plp
                sec
                rts
.added          lda #&FF
                inx
                sta names,X
                plp
                clc
                rts
