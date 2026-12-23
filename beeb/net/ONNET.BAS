10 REM > ONNET
20 REM Pi1MHz - procedures that run by themselves when messages arrive
30 REM Needs a BBC with BASIC II (a Model B), the NetEvent ROM, and
40 REM net_enable=1 in Pi1MHz.cfg.
50 REM The main program is the counter. Nothing in it asks the network
60 REM anything. S sends a message, ESCAPE ends.
70 :
80 MODE 7
90 DIM net 7,buf 255
100 INPUT "URL, such as ws://192.168.0.2:8765/chat"'url$
110 ON ERROR PROCend:END
120 *ONNET 0 OPENED PROCopened
130 *ONNET 0 MESSAGE PROCmessage
140 *ONNET 0 CLOSED PROCclosed
150 *ONNET 0 FAILED PROCfailed
160 CLS:PRINT "Counting. S sends, ESCAPE ends."
170 VDU 28,0,24,39,3
180 open=FALSE:PROCopen(0,url$)
190 T%=0
200 REPEAT
210   T%=T%+1:PROCcount
220   IF INKEY$(0)="S" AND open THEN PROCsend(0,"Count is "+STR$(T%))
230 UNTIL FALSE
240 :
250 REM The four that run by themselves
260 DEF PROCopened
270 open=TRUE:PRINT "Connected."
280 ENDPROC
290 DEF PROCmessage
300 PRINT FNread(0)
310 ENDPROC
320 DEF PROCclosed
330 open=FALSE:PRINT "The server has gone."
340 ENDPROC
350 DEF PROCfailed
360 PRINT "Cannot connect, code &";~FNwhy(0)
370 ENDPROC
380 :
390 REM The counter, on the top lines, outside the text window
400 DEF PROCcount
410 LOCAL S$,I%
420 S$=STR$(T%)
430 FOR I%=1 TO LEN(S$):?(&7C28+I%)=ASC(MID$(S$,I%,1)):NEXT
440 ENDPROC
450 :
460 DEF PROCend
470 *ONNET OFF
480 VDU 26:PRINT TAB(0,23);
490 IF ERR<>17 THEN REPORT:PRINT " at line ";ERL
500 PROCclose(0)
510 ENDPROC
520 :
530 REM The network, by OSWORD &67. The block net and buffer buf are used by
540 REM the program and by the procedures above, so *ONNET WAIT keeps
550 REM those from starting until *ONNET GO.
560 DEF PROCopen(H%,A$)
570 LOCAL R%
580 R%=FNnet(0,H%,A$)
590 ENDPROC
600 DEF PROCsend(H%,A$)
610 LOCAL R%
620 R%=FNnet(1,H%,A$)
630 ENDPROC
640 DEF PROCclose(H%)
650 LOCAL R%
660 R%=FNnet(3,H%,"")
670 ENDPROC
680 DEF FNwhy(H%)=FNnet(4,H%,"")
690 :
700 REM A message, or its next 255 characters: then PROCmessage is
710 REM called again for the rest
720 DEF FNread(H%)
730 LOCAL R%,A$
740 *ONNET WAIT
750 net?4=255:R%=FNcall(2,H%):A$=$buf
760 *ONNET GO
770 =A$
780 :
790 DEF FNnet(O%,H%,A$)
800 LOCAL R%
810 *ONNET WAIT
820 $buf=A$:net?4=LEN(A$):R%=FNcall(O%,H%)
830 *ONNET GO
840 =R%
850 :
860 DEF FNcall(O%,H%)
870 LOCAL A%,X%,Y%
880 ?net=O%:net?1=H%:net?2=buf MOD 256:net?3=buf DIV 256
890 X%=net MOD 256:Y%=net DIV 256:A%=&67:CALL &FFF1
900 =net?5
