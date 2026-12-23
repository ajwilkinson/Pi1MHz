   10 REM > NETEVT
   20 REM Pi1MHz - messages by interrupt while BASIC gets on with something
   30 REM The counter never stops to ask the network anything: it looks at
   40 REM one byte of memory. S sends a message, ESCAPE ends.
   50 REM Needs net_enable=1 in Pi1MHz.cfg. Runs on a Model B or a Master.
   60 :
   70 MODE 7
   80 net=&FCA6:dat=&FCA9:cmd=&FCAA
   90 REM Event registers: which handles have news, and which are interrupting
  100 pend=&FC18:irq=&FC19
  110 DIM code 160,blk 255,buf 255
  120 flag=&78:oldirq=&7A:oldev=&7C
  130 ?flag=0:!oldirq=!&206
  140 !oldev=!&220
  150 PROCasm
  160 H=0:cp=&FFF000+H*256
  170 tx=&C00000:rx=&C10000
  180 hooked=FALSE
  190 IF ?&FC1A<>&A9 THEN PRINT "No Pi1MHz network events":END
  200 PRINT "URL, such as ws://192.168.0.2:8765/chat"
  210 INPUT LINE url$
  220 ON ERROR ON ERROR OFF:PRINT TAB(0,23);:PROCunhook:PROCclose:IF ERR=17 THEN PRINT "Closed.":END ELSE REPORT:PRINT " at line ";ERL:END
  230 PROCclose
  240 PROChook
  250 PROCopen
  260 CLS:PRINT "Counting. S sends, ESCAPE ends."
  270 VDU 28,0,24,39,3
  280 T%=0:more=FALSE
  290 REPEAT
  300   T%=T%+1:PROCstatus
  310   IF ?flag THEN PROCnews
  320   IF INKEY$(0)="S" THEN PROCsend("Count is "+STR$(T%))
  330 UNTIL FALSE
  340 :
  350 REM The counter, on the top lines, outside the text window
  360 DEF PROCstatus
  370 LOCAL S$,I%
  380 S$=STR$(T%)
  390 FOR I%=1 TO LEN(S$):?(&7C28+I%)=ASC(MID$(S$,I%,1)):NEXT
  400 ENDPROC
  410 :
  420 REM Clear the flag, then the register, then read until there is no more:
  430 REM in that order, news that comes meanwhile sets the flag again
  440 DEF PROCnews
  450 LOCAL E%
  460 ?flag=0:E%=?pend:?pend=E%
  470 IF E% AND 2^H THEN REPEAT PROCreceive:UNTIL blk?8=255 OR (more AND blk?1=0)
  480 ENDPROC
  490 :
  500 REM Two handlers, both needed: with the NetEvent ROM the event vector is
  510 REM called, and without it the interrupt comes to IRQ2V.
  520 REM Then command 57, mode 2: interrupt for events on this handle
  530 DEF PROChook
  540 CALL hook:hooked=TRUE
  550 *FX 14,9
  560 ?blk=57:blk?1=2:R%=FNdo(2):IF R%<>0 THEN PROCdie("No event interrupts")
  570 ENDPROC
  580 :
  590 DEF PROCunhook
  600 IF NOT hooked THEN ENDPROC
  610 ?blk=57:blk?1=0:R%=FNdo(2)
  620 *FX 13,9
  630 CALL unhook:hooked=FALSE
  640 ENDPROC
  650 :
  660 REM Command 60: connect. Done once the server has agreed
  670 DEF PROCopen
  680 ?blk=60:blk?1=12:$(blk+2)=url$:blk?(LEN(url$)+2)=0
  690 R%=FNdo(LEN(url$)+3)
  700 IF R%=&30 THEN ?blk=64:R%=FNdo(1):PROCget(cp+7,blk,2):PROCdie("Refused: HTTP "+STR$(?blk+256*blk?1))
  710 IF R%<>0 THEN PROCdie("Cannot open it")
  720 ENDPROC
  730 :
  740 REM Command 67: send A$ as one text message
  750 DEF PROCsend(A$)
  760 $buf=A$:IF A$<>"" THEN PROCput(tx,buf,LEN(A$))
  770 ?blk=67:PROCn24(blk+1,LEN(A$)):blk!4=tx:blk?8=1
  780 R%=FNdo(9):IF R%<>0 THEN PROCdie("Cannot send")
  790 ENDPROC
  800 :
  810 REM Command 66: show the next part of a message, if there is one
  820 DEF PROCreceive
  830 LOCAL I,N
  840 ?blk=66:PROCn24(blk+1,250):blk!4=rx
  850 R%=FNdo(8)
  860 PROCget(cp+1,blk+1,11):N=blk?1
  870 IF R%=&20 THEN PROCdie("Server closed, "+STR$(blk?10+256*blk?11))
  880 IF R%<>0 THEN PROCdie("Connection lost")
  890 IF blk?8=255 THEN ENDPROC
  900 more=blk?9 AND 1
  910 IF N>0 THEN PROCget(rx,buf,N):FOR I=0 TO N-1:PROCshow(buf?I):NEXT
  920 IF more=0 THEN PRINT
  930 ENDPROC
  940 :
  950 DEF PROCshow(C)
  960 IF C=10 THEN PRINT ELSE IF C>31 AND C<127 THEN VDU C
  970 ENDPROC
  980 :
  990 DEF PROCclose
 1000 ?blk=63:R%=FNdo(1)
 1010 ENDPROC
 1020 :
 1030 DEF PROCdie(A$)
 1040 LOCAL E%
 1050 E%=R%
 1060 PRINT'A$;:IF E%<>&20 AND E%<>0 THEN PRINT ", code &";~E%;
 1070 PRINT:PROCunhook:PROCclose
 1080 END
 1090 :
 1100 DEF PROCn24(A,V)
 1110 ?A=V:A?1=V DIV 256:A?2=V DIV 65536
 1120 ENDPROC
 1130 :
 1140 REM Run the N-byte command in blk. Result 1 means ask again
 1150 DEF FNdo(N)
 1160 LOCAL R
 1170 PROCput(cp,blk,N)
 1180 REPEAT
 1190   ?cmd=&F0+H
 1200   REPEAT R=?cmd:UNTIL R<128
 1210 UNTIL R<>1
 1220 =R
 1230 :
 1240 REM Copy N bytes (1-255) between BBC memory M and Pi memory A.
 1250 REM Machine code: on a Model B's 6502, ?&FCA9=X reads the port
 1260 REM before writing it, which steps the address twice.
 1270 DEF PROCput(A,M,N)
 1280 PROCaddr(A):!&70=M:?&72=N:CALL wr
 1290 ENDPROC
 1300 DEF PROCget(A,M,N)
 1310 PROCaddr(A):!&70=M:?&72=N:CALL rd
 1320 ENDPROC
 1330 DEF PROCaddr(A)
 1340 ?net=A:net?1=A DIV 256:net?2=A DIV 65536
 1350 ENDPROC
 1360 :
 1370 DEF PROCasm
 1380 LOCAL pass
 1390 FOR pass=0 TO 2 STEP 2
 1400 P%=code
 1410 [OPT pass
 1420 .wr LDY #0
 1430 .wl LDA (&70),Y
 1440 STA dat
 1450 INY
 1460 CPY &72
 1470 BNE wl
 1480 RTS
 1490 .rd LDY #0
 1500 .rl LDA dat
 1510 STA (&70),Y
 1520 INY
 1530 CPY &72
 1540 BNE rl
 1550 RTS
 1560 \ With the ROM, EVNTV. A is 9, Y the handles
 1570 .evh CMP #9
 1580 BNE evo
 1590 PHP:PHA
 1600 TYA:ORA flag:STA flag
 1610 PLA:PLP
 1620 .evo JMP (oldev)
 1630 \ Without it, IRQ2V. A is in &FC, X and Y are still the program's
 1640 .irqh LDA irq
 1650 BEQ irqo
 1660 STA irq
 1670 ORA flag:STA flag
 1680 LDA &FC
 1690 RTI
 1700 .irqo JMP (oldirq)
 1710 .hook SEI
 1720 LDA #irqh MOD 256:STA &206
 1730 LDA #irqh DIV 256:STA &207
 1740 LDA #evh MOD 256:STA &220
 1750 LDA #evh DIV 256:STA &221
 1760 CLI:RTS
 1770 .unhook SEI
 1780 LDA oldirq:STA &206
 1790 LDA oldirq+1:STA &207
 1800 LDA oldev:STA &220
 1810 LDA oldev+1:STA &221
 1820 CLI:RTS
 1830 ]
 1840 NEXT
 1850 ENDPROC
