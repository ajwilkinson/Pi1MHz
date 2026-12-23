   10 REM > NETWS
   20 REM Pi1MHz N: device - WebSocket terminal (commands 66-68)
   30 REM Type a line and RETURN to send it; messages show as they arrive.
   40 REM Needs net_enable=1 in Pi1MHz.cfg. Runs on a Model B or a Master.
   50 :
   60 MODE 7
   70 net=&FCA6:dat=&FCA9:cmd=&FCAA
   80 DIM code 60,blk 255,buf 255
   90 PROCasm
  100 H=0:cp=&FFF000+H*256
  110 tx=&C00000:rx=&C10000
  120 PRINT "WebSocket terminal. ESCAPE ends."'
  130 PRINT "URL, such as ws://192.168.0.2:8765/chat"
  140 INPUT LINE url$
  150 INPUT LINE "Token, or RETURN for none: " token$
  160 ON ERROR ON ERROR OFF:PRINT:PROCclose:IF ERR=17 THEN PRINT "Closed.":END ELSE REPORT:PRINT " at line ";ERL:END
  170 PROCclose
  180 IF token$<>"" THEN PROCheader("Authorization: Bearer "+token$)
  190 PROCopen
  200 PRINT "Connected"'
  210 A$="":more=FALSE
  220 REPEAT
  230   PROCreceive
  240   IF more THEN K$="" ELSE K$=INKEY$(2)
  250   IF K$=CHR$13 THEN PRINT:PROCsend(A$):A$="":K$=""
  260   IF K$=CHR$127 AND A$<>"" THEN VDU 127:A$=LEFT$(A$,LEN(A$)-1)
  270   IF K$>=" " AND K$<CHR$127 AND LEN(A$)<255 THEN PRINT K$;:A$=A$+K$
  280 UNTIL FALSE
  290 :
  300 REM Command 68: a header for the next open
  310 DEF PROCheader(A$)
  320 $buf=A$:buf?LEN(A$)=13:buf?(LEN(A$)+1)=10
  330 PROCput(tx,buf,LEN(A$)+2)
  340 ?blk=68:PROCn24(blk+1,LEN(A$)+2):blk!4=tx
  350 R%=FNdo(8):IF R%<>0 THEN PROCdie("Bad header")
  360 ENDPROC
  370 :
  380 REM Command 60: connect. Done once the server has agreed
  390 DEF PROCopen
  400 ?blk=60:blk?1=12:$(blk+2)=url$:blk?(LEN(url$)+2)=0
  410 R%=FNdo(LEN(url$)+3)
  420 IF R%=&30 THEN ?blk=64:R%=FNdo(1):PROCget(cp+7,blk,2):PROCdie("Refused: HTTP "+STR$(?blk+256*blk?1))
  430 IF R%<>0 THEN PROCdie("Cannot open it")
  440 ENDPROC
  450 :
  460 REM Command 67: send A$ as one text message
  470 DEF PROCsend(A$)
  480 $buf=A$:IF A$<>"" THEN PROCput(tx,buf,LEN(A$))
  490 ?blk=67:PROCn24(blk+1,LEN(A$)):blk!4=tx:blk?8=1
  500 R%=FNdo(9):IF R%<>0 THEN PROCdie("Cannot send")
  510 ENDPROC
  520 :
  530 REM Command 66: show the next part of a message, if there is one
  540 DEF PROCreceive
  550 LOCAL I,N
  560 ?blk=66:PROCn24(blk+1,250):blk!4=rx
  570 R%=FNdo(8)
  580 PROCget(cp+1,blk+1,11):N=blk?1
  590 IF R%=&20 THEN PROCdie("Server closed, "+STR$(blk?10+256*blk?11))
  600 IF R%<>0 THEN PROCdie("Connection lost")
  610 IF blk?8=255 THEN ENDPROC
  620 more=blk?9 AND 1
  630 IF N>0 THEN PROCget(rx,buf,N):FOR I=0 TO N-1:PROCshow(buf?I):NEXT
  640 IF more=0 THEN PRINT
  650 ENDPROC
  660 :
  670 DEF PROCshow(C)
  680 IF C=10 THEN PRINT ELSE IF C>31 AND C<127 THEN VDU C
  690 ENDPROC
  700 :
  710 DEF PROCclose
  720 ?blk=63:R%=FNdo(1)
  730 ENDPROC
  740 :
  750 DEF PROCdie(A$)
  760 LOCAL E%
  770 E%=R%
  780 PRINT'A$;:IF E%<>&20 AND E%<>0 THEN PRINT ", code &";~E%;
  790 PRINT:PROCclose
  800 END
  810 :
  820 DEF PROCn24(A,V)
  830 ?A=V:A?1=V DIV 256:A?2=V DIV 65536
  840 ENDPROC
  850 :
  860 REM Run the N-byte command in blk. Result 1 means ask again
  870 DEF FNdo(N)
  880 LOCAL R
  890 PROCput(cp,blk,N)
  900 REPEAT
  910   ?cmd=&F0+H
  920   REPEAT R=?cmd:UNTIL R<128
  930 UNTIL R<>1
  940 =R
  950 :
  960 REM Copy N bytes (1-255) between BBC memory M and Pi memory A.
  970 REM Machine code: on a Model B's 6502, ?&FCA9=X reads the port
  980 REM before writing it, which steps the address twice.
  990 DEF PROCput(A,M,N)
 1000 PROCaddr(A):!&70=M:?&72=N:CALL wr
 1010 ENDPROC
 1020 DEF PROCget(A,M,N)
 1030 PROCaddr(A):!&70=M:?&72=N:CALL rd
 1040 ENDPROC
 1050 DEF PROCaddr(A)
 1060 ?net=A:net?1=A DIV 256:net?2=A DIV 65536
 1070 ENDPROC
 1080 :
 1090 DEF PROCasm
 1100 LOCAL pass
 1110 FOR pass=0 TO 2 STEP 2
 1120 P%=code
 1130 [OPT pass
 1140 .wr LDY #0
 1150 .wl LDA (&70),Y
 1160 STA dat
 1170 INY
 1180 CPY &72
 1190 BNE wl
 1200 RTS
 1210 .rd LDY #0
 1220 .rl LDA dat
 1230 STA (&70),Y
 1240 INY
 1250 CPY &72
 1260 BNE rl
 1270 RTS
 1280 ]
 1290 NEXT
 1300 ENDPROC
