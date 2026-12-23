\ OSWORD &67: WebSockets for a program that has *ONNET procedures, each call a whole
\ operation so that none can come in the middle of it.  Not from a second processor.
\
\ X and Y point to:
\   +0   0 open, 1 send, 2 read, 3 close, 4 why it failed
\   +1   handle, 0-7
\   +2   address of the URL, ending in 13, or of the message
\   +4   length to send, or the most to read (up to 255)
\ On return:
\   +4   length read; a 13 is put after it, so allow one more byte
\   +5   0, or a NET_ERR_* number; &20 from read is the end of the connection
\   +6   read: 1 if there is more of this message.  Low byte of the code the server
\   +7   gave when it closed, after &20, or of the HTTP status, from 4.  High byte
\
\ With *ONNET, open returns at once, and OPENED or FAILED says how it went.
\ Without, it waits until the connection is open.  ESCAPE stops a wait, with 1 in +5.

ROOM = WORK + 3
RESULT = WORK + 4
PIECE = WORK + 5

.osword         pha
                lda &EF
                cmp #OSWORD_NET
                beq oswordours
                pla
                rts
.oswordours     txa
                pha
                tya
                pha
                ldx #WORKSIZE - 1
.oswordsave     lda WORK,X
                pha
                dex
                bpl oswordsave
                ldy #2
                lda (&F0),Y
                sta WORK
                iny
                lda (&F0),Y
                sta WORK + 1
                ldy #0
                lda (&F0),Y
                cmp #5
                bcs oswordbad
                asl A
                tax
                lda #HI(oswordend - 1)
                pha
                lda #LO(oswordend - 1)
                pha
                lda operations + 1,X
                pha
                lda operations,X
                pha
                ldy #1
                lda (&F0),Y
                and #7
                rts                         \ to it, with the handle in A
.oswordbad      lda #&23                    \ NET_ERR_PARAM
.oswordend      ldy #5
                sta (&F0),Y
                jsr installed               \ the read may have left another waiting
                bne oswordleave
                lda #1
                sta flag
.oswordleave    ldx #0
.oswordrestore  pla
                sta WORK,X
                inx
                cpx #WORKSIZE
                bne oswordrestore
                pla
                tay
                pla
                tax
                pla
                lda #0                      \ claimed
                rts
.operations     equw opopen - 1, opsend - 1, opread - 1, opclose - 1, opwhy - 1

.opclose        jsr block
                lda #CMD_URL_CLOSE
                sta SVC_DATA
                jmp run

.opopen         pha
                jsr opclose
                jsr installed
                bne openquiet
                pla
                pha
                ldx #IRQ_EVENTS             \ closing turned them off
                jsr setirq
.openquiet      pla
                jsr block
                lda #CMD_URL_OPEN
                sta SVC_DATA
                lda #12                     \ read and write
                sta SVC_DATA
                ldy #0
.openurl        lda (WORK),Y
                cmp #13
                beq openurlend
                sta SVC_DATA
                iny
                cpy #252
                bne openurl
.openurlend     lda #0
                sta SVC_DATA
                jsr installed
                bne runwait
                jsr run
                cmp #NET_PENDING
                bne openresult
                lda #0
.openresult     rts

\ Run a command until it is finished, or ESCAPE.
.runwait        jsr run
                cmp #NET_PENDING
                bne runwaited
                bit ESCFLAG
                bpl runwait
.runwaited      rts

\ Point the port at this handle's buffer, &C0nn00 to send and &C1nn00 to read.
.buffer         stx SVC_ADDR + 2
                sta SVC_ADDR + 1
                lda #0
                sta SVC_ADDR
                rts

\ The rest of a send or receive command: length Y, and that buffer.
.transfer       sty SVC_DATA
                ldy #0
                sty SVC_DATA
                sty SVC_DATA
                sty SVC_DATA
                sta SVC_DATA
                stx SVC_DATA
                sty SVC_DATA
                rts

.opsend         pha
                ldx #&C0
                jsr buffer
                ldy #4
                lda (&F0),Y
                pha
                tax
                beq sendempty
                ldy #0
.sendcopy       lda (WORK),Y
                sta SVC_DATA
                iny
                dex
                bne sendcopy
.sendempty      pla
                tay
                pla
                pha
                sty ROOM
                jsr block
                lda #CMD_WS_SEND
                sta SVC_DATA
                ldy ROOM
                pla
                ldx #&C0
                jsr transfer
                lda #1                      \ text
                sta SVC_DATA
                jmp runwait

\ A message can come in several pieces: put together what fits.
.opread         pha
                ldy #4
                lda (&F0),Y
                sta ROOM            \ room left
                lda #0
                sta (&F0),Y
.readpiece      pla
                pha
                jsr block
                lda #CMD_WS_RECV
                sta SVC_DATA
                ldy ROOM
                pla
                pha
                ldx #&C1
                jsr transfer
                jsr run
                sta RESULT
                pla
                pha
                jsr block
                lda SVC_DATA
                lda SVC_DATA
                sta PIECE            \ length of this piece
                ldx #6
.readskip       lda SVC_DATA
                dex
                bne readskip
                lda SVC_DATA                \ its type
                ldy #6
                lda SVC_DATA                \ is there more?
                sta (&F0),Y
                lda RESULT
                bne readended
                ldx PIECE
                beq readdone
                pla
                pha
                ldx #&C1
                jsr buffer
                ldy #4
                lda (&F0),Y
                tay
                ldx PIECE
.readcopy       lda SVC_DATA
                sta (WORK),Y
                iny
                dex
                bne readcopy
                tya
                ldy #4
                sta (&F0),Y
                sec
                lda ROOM
                sbc PIECE
                sta ROOM
                beq readdone
                ldy #6
                lda (&F0),Y
                bne readpiece
                beq readdone
.readended      lda SVC_DATA                \ the closing code
                sta (&F0),Y
                iny
                lda SVC_DATA
                sta (&F0),Y
.readdone       ldy #4
                lda (&F0),Y
                tay
                lda #13
                sta (WORK),Y
                pla
                lda RESULT
                rts

.opwhy          pha
                jsr block
                lda #CMD_URL_STATUS
                sta SVC_DATA
                jsr run
                pla
                jsr block
                ldx #4
.whyskip        lda SVC_DATA
                dex
                bne whyskip
                lda SVC_DATA                \ the error
                pha
                lda SVC_DATA
                lda SVC_DATA
                ldy #6
                lda SVC_DATA
                sta (&F0),Y
                iny
                lda SVC_DATA
                sta (&F0),Y
                pla
                rts
