; vi.s - a very small vi-style editor for Breadbin
;
;       vi [file]
;
; Modes:  normal, insert, and a ":" command line.
; The screen is 40 columns.  A long line is shown wrapped over several
; screen rows but stays ONE line in the buffer.  The editor draws directly
; into screen memory, so it is fast and the kernel's scrolling and
; line-linking never interfere.  See vi.md for the command list.

.include "../../include/breadbin.inc"

BUFSZ    = 6144                 ; size of the text buffer (the largest file)
SCREEN   = $0400                ; C64 screen memory: 40 x 25 screen codes
TEXTROWS = 24                   ; rows 0-23 show text, row 24 is the status line
TILDE    = $5e                  ; screen code drawn on rows past the end of the text
TABSTOP  = 4

CTRL_E   = $05
LF       = $0a

; ---- zero page ($23-$2f is free for programs) ----
P        = $23                  ; general pointers
Q        = $25
N        = $27                  ; 16-bit count for copies
S        = $29                  ; screen pointer
U        = $2b                  ; source pointer when drawing
T0       = $2d
T1       = $2e
T2       = $2f

        .segment "BSS"

buf:      .res BUFSZ
curp:     .res 2                ; the cursor: an address inside buf
endp:     .res 2                ; one past the last byte of text (buf is never empty: it always ends in LF)
topp:     .res 2                ; start of the first line shown
lsp:      .res 2                ; start of the cursor's line
lep:      .res 2                ; the LF that ends the cursor's line
want:     .res 2                ; wanted column for j/k ($ffff = end of line)
keepw:    .res 1                ; 1: do not reset "want" after this key
mode:     .res 1                ; 0 normal, 1 insert, 2 command line
pend:     .res 1                ; first key of a two-key command, or 0
modif:    .res 1                ; the buffer has unsaved changes
locked:   .res 1                ; the file was too big to load completely
msg:      .res 2                ; message to show (address of a string), or 0
fd:       .res 1
keybuf:   .res 2
ich:      .res 1
dn:       .res 2                ; byte count for open_gap / del_n
nls:      .res 2
V:        .res 2                ; scratch 16-bit value
Ln:       .res 2                ; length of the line being drawn
rem:      .res 2
row:      .res 1                ; screen row being drawn
nrows:    .res 1
crow:     .res 1                ; screen position of the cursor
ccol:     .res 1
cfound:   .res 1
yank:     .res 256
ylen:     .res 1
have_yank:.res 1
cmdbuf:   .res 40
cmdlen:   .res 1
fname:    .res 40
stat:     .res 41
posbuf:   .res 16
poslen:   .res 1
stpos:    .res 1
lncnt:    .res 2

        .segment "CODE"

; =====================================================================
;  Start up
; =====================================================================

start:
        lda #0
        jsr SYS_ISATTY          ; standard input must be the console
        bcc @tty
        lda #<msg_notty
        ldx #>msg_notty
        jsr SYS_EPRINT
        lda #1
        jmp SYS_EXIT
@tty:
        jsr bufinit
        lda argc
        cmp #2
        bcc @nofile
        lda #1
        jsr SYS_ARGN            ; A/X = argv[1]
        bcs @nofile
        sta P
        stx P+1
        ldy #0
@cp:    lda (P),y
        sta fname,y
        beq @cpd
        iny
        cpy #39
        bne @cp
        lda #0
        sta fname,y
@cpd:   jsr load_file
@nofile:
        lda #2                  ; raw keys, no blinking cursor: we draw our own
        jsr SYS_CONMODE
main:
        jsr refresh
        jsr getkey
        pha
        lda #0
        sta msg
        sta msg+1
        pla
        jsr dispatch
        jsr fixwant
        jmp main

; leave: put the console back and clear the screen
quit_now:
        lda #0
        jsr SYS_CONMODE
        lda #$0c
        jsr SYS_PUTC
        lda #0
        jmp SYS_EXIT

; getkey: wait for one key (raw mode delivers one byte per read)
getkey:
        lda #<keybuf
        sta r0
        lda #>keybuf
        sta r0+1
        lda #1
        sta r1
        lda #0
        sta r1+1
        lda #0                  ; fd 0
        jsr SYS_READ
        bcs quit_now
        lda r1
        ora r1+1
        beq quit_now            ; end of input
        lda keybuf
        rts

; fixwant: after every key except j/k/$ the wanted column follows the cursor
fixwant:
        lda keepw
        beq @set
        lda #0
        sta keepw
        rts
@set:
        jsr curline
        sec
        lda curp
        sbc lsp
        sta want
        lda curp+1
        sbc lsp+1
        sta want+1
        rts

; =====================================================================
;  The buffer
; =====================================================================

bufinit:
        lda #<buf
        sta curp
        sta topp
        sta lsp
        sta lep
        lda #>buf
        sta curp+1
        sta topp+1
        sta lsp+1
        sta lep+1
        lda #<(buf+1)
        sta endp
        lda #>(buf+1)
        sta endp+1
        lda #LF
        sta buf
        lda #0
        sta want
        sta want+1
        sta mode
        sta pend
        sta modif
        sta locked
        sta keepw
        sta have_yank
        sta ylen
        sta fname
        sta msg
        sta msg+1
        rts

; scan_fwd: P -> the first LF at or after P
scan_fwd:
        ldy #0
@l:     lda (P),y
        cmp #LF
        beq @done
        inc P
        bne @l
        inc P+1
        jmp @l
@done:  rts

; scan_back: P -> the start of the line that P is in (or ends)
scan_back:
@l:     lda P
        cmp #<buf
        bne @step
        lda P+1
        cmp #>buf
        beq @done
@step:  lda P
        bne @a
        dec P+1
@a:     dec P
        ldy #0
        lda (P),y
        cmp #LF
        bne @l
        inc P
        bne @done
        inc P+1
@done:  rts

; curline: find the start (lsp) and the end (lep) of the cursor's line
curline:
        lda curp
        sta P
        lda curp+1
        sta P+1
        jsr scan_fwd
        lda P
        sta lep
        lda P+1
        sta lep+1
        lda curp
        sta P
        lda curp+1
        sta P+1
        jsr scan_back
        lda P
        sta lsp
        lda P+1
        sta lsp+1
        rts

; copy_fwd: copy N bytes from Q up to P, going upward (P below Q)
copy_fwd:
        ldy #0
@pages: lda N+1
        beq @tail
@pl:    lda (Q),y
        sta (P),y
        iny
        bne @pl
        inc Q+1
        inc P+1
        dec N+1
        jmp @pages
@tail:  lda N
        beq @done
@tl:    lda (Q),y
        sta (P),y
        iny
        cpy N
        bne @tl
@done:  rts

; copy_bwd: copy N bytes from Q to P, going downward (P above Q)
copy_bwd:
        clc
        lda Q
        adc N
        sta Q
        lda Q+1
        adc N+1
        sta Q+1
        clc
        lda P
        adc N
        sta P
        lda P+1
        adc N+1
        sta P+1
@pages: lda N+1
        beq @tail
        dec Q+1
        dec P+1
        ldy #0
@pl:    dey
        lda (Q),y
        sta (P),y
        cpy #0
        bne @pl
        dec N+1
        jmp @pages
@tail:  lda N
        beq @done
        sec
        lda Q
        sbc N
        sta Q
        lda Q+1
        sbc #0
        sta Q+1
        sec
        lda P
        sbc N
        sta P
        lda P+1
        sbc #0
        sta P+1
        ldy N
@tl:    dey
        lda (Q),y
        sta (P),y
        cpy #0
        bne @tl
@done:  rts

; open_gap: make room for dn bytes at curp.  Carry set if the buffer is full.
open_gap:
        clc
        lda endp
        adc dn
        sta T0
        lda endp+1
        adc dn+1
        sta T1
        sec                     ; new end must not pass buf+BUFSZ
        lda T0
        sbc #<(buf+BUFSZ+1)
        lda T1
        sbc #>(buf+BUFSZ+1)
        bcs @full
        lda curp
        sta Q
        lda curp+1
        sta Q+1
        clc
        lda curp
        adc dn
        sta P
        lda curp+1
        adc dn+1
        sta P+1
        sec
        lda endp
        sbc curp
        sta N
        lda endp+1
        sbc curp+1
        sta N+1
        jsr copy_bwd
        lda T0
        sta endp
        lda T1
        sta endp+1
        lda #1
        sta modif
        clc
        rts
@full:
        lda #<msg_full
        sta msg
        lda #>msg_full
        sta msg+1
        sec
        rts

; ins_char: insert A at the cursor and step over it.  Carry set if full.
ins_char:
        sta ich
        lda #1
        sta dn
        lda #0
        sta dn+1
        jsr open_gap
        bcs @r
        lda curp
        sta P
        lda curp+1
        sta P+1
        ldy #0
        lda ich
        sta (P),y
        inc curp
        bne @ok
        inc curp+1
@ok:    clc
@r:     rts

; del_n: delete dn bytes at the cursor
del_n:
        clc
        lda curp
        adc dn
        sta Q
        lda curp+1
        adc dn+1
        sta Q+1
        lda curp
        sta P
        lda curp+1
        sta P+1
        sec
        lda endp
        sbc Q
        sta N
        lda endp+1
        sbc Q+1
        sta N+1
        jsr copy_fwd
        sec
        lda endp
        sbc dn
        sta endp
        lda endp+1
        sbc dn+1
        sta endp+1
        lda #1
        sta modif
        rts

del1:
        lda #1
        sta dn
        lda #0
        sta dn+1
        jmp del_n

; =====================================================================
;  The screen
; =====================================================================

; div40: V / 40 -> A, V mod 40 -> X.  V is destroyed.
div40:
        ldy #0
@l:     lda V+1
        bne @sub
        lda V
        cmp #40
        bcc @done
@sub:   sec
        lda V
        sbc #40
        sta V
        lda V+1
        sbc #0
        sta V+1
        iny
        jmp @l
@done:  ldx V
        tya
        rts

; line_rows: P = a line start.  Returns Q = its LF, Ln = its length,
; A = the number of screen rows it needs (a line is always at least one row).
; The cursor's own line gets one extra row when the cursor sits just past
; the end of a line whose length is a multiple of 40.
line_rows:
        lda P
        sta Q
        lda P+1
        sta Q+1
        ldy #0
@s:     lda (Q),y
        cmp #LF
        beq @e
        inc Q
        bne @s
        inc Q+1
        jmp @s
@e:     sec
        lda Q
        sbc P
        sta Ln
        sta V
        lda Q+1
        sbc P+1
        sta Ln+1
        sta V+1
        jsr div40
        cpx #0
        bne @partial
        cmp #0
        bne @exact
        lda #1
        rts
@partial:
        clc
        adc #1
        rts
@exact: pha
        lda P
        cmp lsp
        bne @no
        lda P+1
        cmp lsp+1
        bne @no
        lda Q
        cmp curp
        bne @no
        lda Q+1
        cmp curp+1
        bne @no
        pla
        clc
        adc #1
        rts
@no:    pla
        rts

; rows_to_cursor: screen rows from the top line down to the cursor's row
rows_to_cursor:
        lda topp
        sta P
        lda topp+1
        sta P+1
        lda #0
        sta T2
@l:     lda P
        cmp lsp
        bne @before
        lda P+1
        cmp lsp+1
        beq @cursorline
@before:
        jsr line_rows
        clc
        adc T2
        bcs @cap
        sta T2
        cmp #200
        bcs @cap
        clc
        lda Q
        adc #1
        sta P
        lda Q+1
        adc #0
        sta P+1
        jmp @l
@cap:   lda #200
        rts
@cursorline:
        sec
        lda curp
        sbc lsp
        sta V
        lda curp+1
        sbc lsp+1
        sta V+1
        jsr div40
        clc
        adc #1
        adc T2
        bcc @r
        lda #255
@r:     rts

; scroll_fix: move the top line so that the cursor's row is on the screen
scroll_fix:
@again:
        lda lsp+1               ; cursor line above the top line?
        cmp topp+1
        bcc @up
        bne @chk
        lda lsp
        cmp topp
        bcc @up
@chk:   jsr rows_to_cursor
        cmp #TEXTROWS+1
        bcc @ok
        lda topp                ; cannot scroll past the cursor line itself
        cmp lsp
        bne @adv
        lda topp+1
        cmp lsp+1
        beq @ok
@adv:   lda topp
        sta P
        lda topp+1
        sta P+1
        jsr scan_fwd
        clc
        lda P
        adc #1
        sta topp
        lda P+1
        adc #0
        sta topp+1
        jmp @again
@up:    lda lsp
        sta topp
        lda lsp+1
        sta topp+1
@ok:    rts

; set_srow: S = address of screen row A
set_srow:
        tax
        lda rowlo,x
        sta S
        lda rowhi,x
        sta S+1
        rts

; write_row: S = screen row, U = text, T2 = characters (max 40); the rest is blanked
write_row:
        ldy #0
@c:     cpy T2
        beq @pad
        lda (U),y
        bmi @q
        tax
        lda a2s,x
        jmp @st
@q:     lda #63
@st:    sta (S),y
        iny
        jmp @c
@pad:   lda #32
@p:     cpy #40
        beq @done
        sta (S),y
        iny
        jmp @p
@done:  rts

write_tilde:
        ldy #0
        lda #TILDE
        sta (S),y
        iny
        lda #32
@p:     cpy #40
        beq @d
        sta (S),y
        iny
        jmp @p
@d:     rts

; draw_all: draw the text area from the top line, then the cursor
draw_all:
        lda topp
        sta P
        lda topp+1
        sta P+1
        lda #0
        sta row
        sta cfound
@line:
        lda row
        cmp #TEXTROWS
        bcc @inrows
        jmp @fin
@inrows:
        lda P+1
        cmp endp+1
        bcc @have
        bne @tildej
        lda P
        cmp endp
        bcc @have
@tildej:
        jmp @tilde
@have:
        jsr line_rows
        sta nrows
        lda Ln
        sta rem
        lda Ln+1
        sta rem+1
        lda P
        cmp lsp
        bne @notcur
        lda P+1
        cmp lsp+1
        bne @notcur
        sec
        lda curp
        sbc P
        sta V
        lda curp+1
        sbc P+1
        sta V+1
        jsr div40
        clc
        adc row
        sta crow
        stx ccol
        lda #1
        sta cfound
@notcur:
        lda P
        sta U
        lda P+1
        sta U+1
        lda #0
        sta T0
@rowloop:
        lda T0
        cmp nrows
        bcs @linedone
        clc
        adc row
        cmp #TEXTROWS
        bcs @linedone
        jsr set_srow
        lda rem+1
        bne @forty
        lda rem
        cmp #40
        bcc @cnt
@forty: lda #40
@cnt:   sta T2
        jsr write_row
        clc
        lda U
        adc #40
        sta U
        bcc @u
        inc U+1
@u:     sec
        lda rem
        sbc T2
        sta rem
        bcs @nb
        dec rem+1
@nb:    inc T0
        jmp @rowloop
@linedone:
        clc
        lda row
        adc nrows
        sta row
        clc
        lda Q
        adc #1
        sta P
        lda Q+1
        adc #0
        sta P+1
        jmp @line
@tilde:
        lda row
        cmp #TEXTROWS
        bcs @fin
        jsr set_srow
        jsr write_tilde
        inc row
        jmp @tilde
@fin:
        lda mode
        cmp #2
        beq @r
        lda cfound
        beq @r
        lda crow
        cmp #TEXTROWS
        bcc @inr
        lda #TEXTROWS-1
@inr:   jsr set_srow
        ldy ccol
        lda (S),y
        eor #$80
        sta (S),y
@r:     rts

; ---- status line ----

; put_str: append the string at P to stat (at stpos)
put_str:
        ldy #0
@l:     lda (P),y
        beq @d
        ldx stpos
        cpx #40
        bcs @d
        sta stat,x
        inc stpos
        iny
        jmp @l
@d:     rts

; fmt_num: append the decimal digits of A/X to posbuf
fmt_num:
        jsr SYS_DECSTR
        sta P
        stx P+1
        sty T0
        ldy #0
@l:     cpy T0
        beq @d
        lda (P),y
        ldx poslen
        sta posbuf,x
        inc poslen
        iny
        jmp @l
@d:     rts

; count_lines: lncnt = the number of the cursor's line (1 is the first)
count_lines:
        lda #<buf
        sta P
        lda #>buf
        sta P+1
        lda #1
        sta lncnt
        lda #0
        sta lncnt+1
@l:     lda P
        cmp lsp
        bne @c
        lda P+1
        cmp lsp+1
        beq @d
@c:     ldy #0
        lda (P),y
        cmp #LF
        bne @n
        inc lncnt
        bne @n
        inc lncnt+1
@n:     inc P
        bne @l
        inc P+1
        jmp @l
@d:     rts

draw_status:
        ldx #39                 ; blank the line
        lda #32
@b:     sta stat,x
        dex
        bpl @b
        lda #0
        sta stpos
        lda mode
        cmp #2
        bne @notcmd
        lda #':'
        sta stat
        inc stpos
        ldy #0
@cc:    cpy cmdlen
        beq @cdone
        lda cmdbuf,y
        ldx stpos
        sta stat,x
        inc stpos
        iny
        jmp @cc
@cdone: jmp @show
@notcmd:
        lda msg
        ora msg+1
        beq @nomsg
        lda msg
        sta P
        lda msg+1
        sta P+1
        jsr put_str
        jmp @pos
@nomsg: lda mode
        cmp #1
        bne @name
        lda #<txt_insert
        sta P
        lda #>txt_insert
        sta P+1
        jsr put_str
        jmp @pos
@name:  lda fname
        beq @noname
        lda #<fname
        sta P
        lda #>fname
        sta P+1
        jmp @nm
@noname:
        lda #<txt_noname
        sta P
        lda #>txt_noname
        sta P+1
@nm:    jsr put_str
        lda modif
        beq @pos
        lda #<txt_modif
        sta P
        lda #>txt_modif
        sta P+1
        jsr put_str
@pos:   lda #0                  ; "line,column" at the right-hand end
        sta poslen
        jsr count_lines
        lda lncnt
        ldx lncnt+1
        jsr fmt_num
        ldx poslen
        lda #','
        sta posbuf,x
        inc poslen
        sec
        lda curp
        sbc lsp
        sta T1
        lda curp+1
        sbc lsp+1
        tax
        lda T1
        clc
        adc #1
        bcc @nc
        inx
@nc:    jsr fmt_num
        lda #40
        sec
        sbc poslen
        tax
        ldy #0
@cp:    cpy poslen
        beq @show
        lda posbuf,y
        sta stat,x
        inx
        iny
        jmp @cp
@show:  lda #STATROW
        jsr set_srow
        ldy #0
@o:     lda stat,y
        bmi @q
        tax
        lda a2s,x
        jmp @r
@q:     lda #63
@r:     ldx mode
        cpx #2
        beq @n
        ora #$80                ; reverse video except on the command line
@n:     sta (S),y
        iny
        cpy #40
        bne @o
        lda mode
        cmp #2
        bne @done
        ldy cmdlen              ; the cursor of the command line
        iny
        cpy #40
        bcs @done
        lda (S),y
        eor #$80
        sta (S),y
@done:  rts

refresh:
        jsr curline
        jsr scroll_fix
        jsr draw_all
        jmp draw_status

STATROW = TEXTROWS

        .segment "RODATA"

rowlo:  .repeat 25, i
        .byte <(SCREEN + i*40)
        .endrepeat
rowhi:  .repeat 25, i
        .byte >(SCREEN + i*40)
        .endrepeat

; ASCII to C64 screen code (lower-case character set)
a2s:    .repeat 128, i
        .if i = 9
        .byte 32
        .elseif i < 32
        .byte 46
        .elseif i < 64
        .byte i
        .elseif i = 64
        .byte 0
        .elseif i < 91
        .byte i
        .elseif i = 91
        .byte 27
        .elseif i = 92
        .byte 77
        .elseif i = 93
        .byte 29
        .elseif i = 94
        .byte 30
        .elseif i = 95
        .byte 100
        .elseif i = 96
        .byte 39
        .elseif i < 123
        .byte i - 96
        .elseif i = 124
        .byte 93
        .elseif i = 127
        .byte 46
        .else
        .byte 63
        .endif
        .endrepeat

        .segment "CODE"

; =====================================================================
;  Keys
; =====================================================================

        .segment "BSS"
keyv:     .res 1
exw:      .res 1
exq:      .res 1
exbang:   .res 1
        .segment "CODE"

dispatch:
        sta keyv
        ldx mode
        cpx #1
        bne @n
        jmp insert_key
@n:     cpx #2
        bne @normal
        jmp cmd_key
@normal:
        jmp normal_key

; ---------------------------------------------------------------------
;  Normal mode
; ---------------------------------------------------------------------

normal_key:
        jsr curline
        ldx pend
        beq @fresh
        lda #0
        sta pend
        lda keyv
        cpx #'d'
        bne @n1
        cmp #'d'
        bne @ret
        jmp do_dd
@n1:    cpx #'y'
        bne @n2
        cmp #'y'
        bne @ret
        jmp do_yy
@n2:    cpx #'g'
        bne @n3
        cmp #'g'
        bne @ret
        jmp do_gg
@n3:    cpx #'r'
        bne @n4
        jmp do_r
@n4:    cpx #'Z'
        bne @ret
        cmp #'Z'
        bne @ret
        jmp do_zz
@ret:   rts
@fresh:
        lda keyv
        ldx #0
@find:  cmp cmdkeys,x
        beq @found
        inx
        cpx #NCMDS
        bne @find
        rts
@found: lda cmdhi,x
        pha
        lda cmdlo,x
        pha
        rts

c_setpend:
        lda keyv
        sta pend
        rts

c_left:
        lda curp
        cmp lsp
        bne @m
        lda curp+1
        cmp lsp+1
        beq @r
@m:     lda curp
        bne @a
        dec curp+1
@a:     dec curp
@r:     rts

c_right:
        clc
        lda curp
        adc #1
        sta T0
        lda curp+1
        adc #0
        sta T1
        lda T1
        cmp lep+1
        bcc @ok
        bne @r
        lda T0
        cmp lep
        bcs @r
@ok:    lda T0
        sta curp
        lda T1
        sta curp+1
@r:     rts

c_home:
        lda lsp
        sta curp
        lda lsp+1
        sta curp+1
        rts

c_end:
        lda #1
        sta keepw
        lda #$ff
        sta want
        sta want+1
        lda lep
        cmp lsp
        bne @has
        lda lep+1
        cmp lsp+1
        beq c_home
@has:   lda lep
        bne @a
        dec lep+1
@a:     dec lep
        lda lep
        sta curp
        lda lep+1
        sta curp+1
        rts

; goto_col: P = the start of a line, V = its length.  Puts the cursor on the
; wanted column of that line.
goto_col:
        lda mode
        cmp #1
        beq @have
        lda V
        ora V+1
        beq @have
        sec
        lda V
        sbc #1
        sta V
        lda V+1
        sbc #0
        sta V+1
@have:  lda want+1
        cmp V+1
        bcc @w
        bne @m
        lda want
        cmp V
        bcc @w
@m:     lda V
        sta T0
        lda V+1
        sta T1
        jmp @set
@w:     lda want
        sta T0
        lda want+1
        sta T1
@set:   clc
        lda P
        adc T0
        sta curp
        lda P+1
        adc T1
        sta curp+1
        rts

c_down:
        lda #1
        sta keepw
        clc
        lda lep
        adc #1
        sta P
        lda P+1                 ; (P+1 not yet set: recompute below)
        lda lep+1
        adc #0
        sta P+1
        cmp endp+1
        bcc @ok
        bne @no
        lda P
        cmp endp
        bcs @no
@ok:    lda P
        sta nls
        lda P+1
        sta nls+1
        jsr scan_fwd
        sec
        lda P
        sbc nls
        sta V
        lda P+1
        sbc nls+1
        sta V+1
        lda nls
        sta P
        lda nls+1
        sta P+1
        jmp goto_col
@no:    rts

c_up:
        lda #1
        sta keepw
        lda lsp
        cmp #<buf
        bne @ok
        lda lsp+1
        cmp #>buf
        beq @no
@ok:    lda lsp
        sta P
        lda lsp+1
        sta P+1
        lda P                   ; P = the LF that ends the previous line
        bne @a
        dec P+1
@a:     dec P
        lda P
        sta nls
        lda P+1
        sta nls+1
        jsr scan_back           ; P = start of the previous line
        sec
        lda nls
        sbc P
        sta V
        lda nls+1
        sbc P+1
        sta V+1
        jmp goto_col
@no:    rts

c_G:
        lda endp
        sta P
        lda endp+1
        sta P+1
        lda P
        bne @a
        dec P+1
@a:     dec P
        jsr scan_back
        lda P
        sta curp
        lda P+1
        sta curp+1
        rts

do_gg:
        lda #<buf
        sta curp
        lda #>buf
        sta curp+1
        rts

; is the cursor's line empty?  Z set if so
line_empty:
        lda lep
        cmp lsp
        bne @n
        lda lep+1
        cmp lsp+1
@n:     rts

; after an edit: keep the cursor on a character
clampcur:
        jsr curline
        lda curp
        cmp lep
        bne @r
        lda curp+1
        cmp lep+1
        bne @r
        jsr line_empty
        beq @r
        lda curp
        bne @a
        dec curp+1
@a:     dec curp
@r:     rts

c_x:
        jsr line_empty
        beq @r
        jsr del1
        jmp clampcur
@r:     rts

do_r:
        jsr line_empty
        beq @r
        lda keyv
        cmp #32
        bcc @r
        cmp #127
        bcs @r
        lda curp
        sta P
        lda curp+1
        sta P+1
        ldy #0
        sta (P),y
        lda #1
        sta modif
@r:     rts

c_i:    lda #1
        sta mode
        rts

c_a:    jsr line_empty
        beq c_i
        inc curp
        bne c_i
        inc curp+1
        jmp c_i

c_I:    jsr c_home
        jmp c_i

c_A:    lda lep
        sta curp
        lda lep+1
        sta curp+1
        jmp c_i

c_o:    clc
        lda lep
        adc #1
        sta curp
        lda lep+1
        adc #0
        sta curp+1
        jmp open_line

c_O:    lda lsp
        sta curp
        lda lsp+1
        sta curp+1
open_line:
        lda #LF
        jsr ins_char
        bcs @r
        lda curp
        bne @a
        dec curp+1
@a:     dec curp
        jmp c_i
@r:     rts

c_D:    sec
        lda lep
        sbc curp
        sta dn
        lda lep+1
        sbc curp+1
        sta dn+1
        ora dn
        beq @r
        jsr del_n
        jmp clampcur
@r:     rts

; yank_line: copy the cursor's line (up to 254 bytes) to the register
yank_line:
        sec
        lda lep
        sbc lsp
        sta T0
        lda lep+1
        sbc lsp+1
        sta T1
        bne @long
        lda T0
        cmp #255
        bcs @long
        sta ylen
        lda lsp
        sta Q
        lda lsp+1
        sta Q+1
        lda #<yank
        sta P
        lda #>yank
        sta P+1
        lda T0
        sta N
        lda #0
        sta N+1
        jsr copy_fwd
        lda #1
        sta have_yank
        rts
@long:  lda #0
        sta have_yank
        lda #<msg_longyank
        sta msg
        lda #>msg_longyank
        sta msg+1
        rts

do_yy:  jmp yank_line

do_dd:
        jsr yank_line
        lda lsp
        sta curp
        lda lsp+1
        sta curp+1
        sec
        lda lep
        sbc lsp
        sta dn
        lda lep+1
        sbc lsp+1
        sta dn+1
        inc dn                  ; and the LF
        bne @d
        inc dn+1
@d:     jsr del_n
        lda endp
        cmp #<buf
        bne @ne
        lda endp+1
        cmp #>buf
        bne @ne
        lda #LF                 ; the last line went: keep one empty line
        sta buf
        lda #<(buf+1)
        sta endp
        lda #>(buf+1)
        sta endp+1
        lda #<buf
        sta curp
        lda #>buf
        sta curp+1
        rts
@ne:    lda curp+1
        cmp endp+1
        bcc @ok
        bne @prev
        lda curp
        cmp endp
        bcc @ok
@prev:  lda endp                ; deleted the last line: go to the new last one
        sta P
        lda endp+1
        sta P+1
        lda P
        bne @a
        dec P+1
@a:     dec P
        jsr scan_back
        lda P
        sta curp
        lda P+1
        sta curp+1
@ok:    rts

c_p:    jsr have_reg
        bcs @r
        clc
        lda lep
        adc #1
        sta curp
        lda lep+1
        adc #0
        sta curp+1
        jmp put_line
@r:     rts

c_P:    jsr have_reg
        bcs @r
        lda lsp
        sta curp
        lda lsp+1
        sta curp+1
        jmp put_line
@r:     rts

have_reg:
        lda have_yank
        bne @ok
        lda #<msg_nothing
        sta msg
        lda #>msg_nothing
        sta msg+1
        sec
        rts
@ok:    clc
        rts

put_line:
        lda ylen
        sta dn
        lda #0
        sta dn+1
        inc dn
        jsr open_gap
        bcs @r
        lda curp
        sta P
        lda curp+1
        sta P+1
        lda #<yank
        sta Q
        lda #>yank
        sta Q+1
        lda ylen
        sta N
        lda #0
        sta N+1
        jsr copy_fwd
        clc
        lda curp
        adc ylen
        sta P
        lda curp+1
        adc #0
        sta P+1
        ldy #0
        lda #LF
        sta (P),y
@r:     rts

c_J:    clc
        lda lep
        adc #1
        sta nls
        lda lep+1
        adc #0
        sta nls+1
        cmp endp+1              ; is there a next line?
        bcc @ok
        bne @r
        lda nls
        cmp endp
        bcs @r
@ok:    lda nls                 ; length of the next line
        sta P
        lda nls+1
        sta P+1
        jsr scan_fwd
        sec
        lda P
        sbc nls
        sta T0
        lda P+1
        sbc nls+1
        ora T0
        sta T0                  ; zero if the next line is empty
        lda lep
        sta curp
        lda lep+1
        sta curp+1
        jsr line_empty
        beq @del                ; this line is empty: just remove the LF
        lda T0
        beq @del
        lda curp                ; replace the LF by a space
        sta P
        lda curp+1
        sta P+1
        ldy #0
        lda #' '
        sta (P),y
        lda #1
        sta modif
        rts
@del:   jsr del1
        jmp clampcur
@r:     rts

c_colon:
        lda #2
        sta mode
        lda #0
        sta cmdlen
        lda #1
        sta keepw
        rts

do_zz:  jsr do_write
        bcs @r
        jmp quit_now
@r:     rts

; ---------------------------------------------------------------------
;  Insert mode
; ---------------------------------------------------------------------

insert_key:
        jsr curline
        lda keyv
        cmp #LF
        beq i_nl
        cmp #K_DEL
        beq i_del
        cmp #ESC
        beq i_esc
        cmp #K_F1
        beq i_esc
        cmp #CTRL_E
        beq i_esc
        cmp #K_LEFT
        beq i_left
        cmp #K_RIGHT
        beq i_right
        cmp #K_UP
        beq i_up
        cmp #K_DOWN
        beq i_down
        cmp #9
        beq i_tab
        cmp #32
        bcc @ign
        cmp #127
        bcs @ign
        jmp ins_char
@ign:   rts

i_nl:   lda #LF
        jmp ins_char

i_del:  lda curp
        cmp #<buf
        bne @ok
        lda curp+1
        cmp #>buf
        beq @r
@ok:    lda curp
        bne @a
        dec curp+1
@a:     dec curp
        jmp del1
@r:     rts

i_esc:  lda #0
        sta mode
        jmp c_left

i_left: jmp c_left

i_right:
        lda curp
        cmp lep
        bne @m
        lda curp+1
        cmp lep+1
        beq @r
@m:     inc curp
        bne @r
        inc curp+1
@r:     rts

i_up:   jmp c_up
i_down: jmp c_down

i_tab:  sec
        lda curp
        sbc lsp
        and #(TABSTOP-1)
        sta T0
        lda #TABSTOP
        sec
        sbc T0
        sta T0
@l:     lda #' '
        jsr ins_char
        bcs @r
        dec T0
        bne @l
@r:     rts

; ---------------------------------------------------------------------
;  The ":" command line
; ---------------------------------------------------------------------

cmd_key:
        lda #1
        sta keepw
        lda keyv
        cmp #LF
        bne @n1
        jmp ex_exec
@n1:    cmp #K_DEL
        beq @bs
        cmp #ESC
        beq @cancel
        cmp #K_F1
        beq @cancel
        cmp #CTRL_E
        beq @cancel
        cmp #32
        bcc @r
        cmp #127
        bcs @r
        ldx cmdlen
        cpx #38
        bcs @r
        sta cmdbuf,x
        inc cmdlen
@r:     rts
@bs:    lda cmdlen
        beq @cancel
        dec cmdlen
        rts
@cancel:
        lda #0
        sta mode
        rts

ex_exec:
        lda #0
        sta mode
        ldx cmdlen
        sta cmdbuf,x            ; NUL terminate
        sta exw
        sta exq
        sta exbang
        ldy #0
@sp:    lda cmdbuf,y
        cmp #' '
        bne @c
        iny
        jmp @sp
@c:     cmp #0
        bne @c2
        rts                     ; an empty command
@c2:    cmp #'0'
        bcc @letters
        cmp #':'
        bcs @letters
        jmp ex_number
@letters:
@l:     lda cmdbuf,y
        cmp #'w'
        bne @t1
        lda #1
        sta exw
        iny
        jmp @l
@t1:    cmp #'q'
        bne @t2
        lda #1
        sta exq
        iny
        jmp @l
@t2:    cmp #'x'
        bne @t3
        lda #1
        sta exw
        sta exq
        iny
        jmp @l
@t3:    cmp #'!'
        bne @t4
        lda #1
        sta exbang
        iny
        jmp @l
@t4:    cmp #0
        beq @word
        cmp #' '
        beq @word
        jmp ex_unknown
@word:  lda exw
        ora exq
        beq ex_unknown
@sp2:   lda cmdbuf,y            ; an optional file name
        cmp #' '
        bne @arg
        iny
        jmp @sp2
@arg:   cmp #0
        beq @run
        lda exw
        beq ex_unknown          ; ":q name" makes no sense
        ldx #0
@cn:    lda cmdbuf,y
        sta fname,x
        beq @cd
        iny
        inx
        cpx #39
        bne @cn
        lda #0
        sta fname,x
@cd:    lda #0
        sta locked              ; a new name: no longer the truncated original
@run:   lda exw
        beq @noW
        jsr do_write
        bcs @r
        lda exq
        beq @r
        jmp quit_now
@noW:   lda exq
        beq @r
        lda modif
        beq @quit
        lda exbang
        bne @quit
        lda #<msg_nowrite
        sta msg
        lda #>msg_nowrite
        sta msg+1
        rts
@quit:  jmp quit_now
@r:     rts

ex_unknown:
        lda #<msg_unknown
        sta msg
        lda #>msg_unknown
        sta msg+1
        rts

; ":N" goes to line N
ex_number:
        lda #0
        sta V
        sta V+1
@d:     lda cmdbuf,y
        cmp #'0'
        bcc @end
        cmp #':'
        bcs @end
        and #$0f
        sta T2
        lda V                   ; V = V*10 + digit
        sta T0
        lda V+1
        sta T1
        asl V
        rol V+1
        asl V
        rol V+1
        clc
        lda V
        adc T0
        sta V
        lda V+1
        adc T1
        sta V+1
        asl V
        rol V+1
        clc
        lda V
        adc T2
        sta V
        bcc @nc
        inc V+1
@nc:    iny
        jmp @d
@end:   cmp #0
        beq @go
        cmp #' '
        beq @go
        jmp ex_unknown
@go:    lda #<buf
        sta P
        lda #>buf
        sta P+1
        lda #1
        sta T0
        lda #0
        sta T1
@l:     lda T1                  ; reached line V?
        cmp V+1
        bcc @more
        bne @set
        lda T0
        cmp V
        bcs @set
@more:  lda P
        sta nls
        lda P+1
        sta nls+1
        jsr scan_fwd
        clc
        lda P
        adc #1
        sta P
        lda P+1
        adc #0
        sta P+1
        cmp endp+1              ; stop on the last line
        bcc @adv
        bne @back
        lda P
        cmp endp
        bcc @adv
@back:  lda nls
        sta P
        lda nls+1
        sta P+1
        jmp @set
@adv:   inc T0
        bne @l
        inc T1
        jmp @l
@set:   lda P
        sta curp
        lda P+1
        sta curp+1
        lda #0
        sta keepw               ; the wanted column becomes 0
        rts

; =====================================================================
;  Files
; =====================================================================

load_file:
        lda #<fname
        sta r0
        lda #>fname
        sta r0+1
        lda #O_RDONLY
        jsr SYS_OPEN
        bcc @opened
        cmp #ENOENT
        bne @err
        lda #<msg_newfile
        sta msg
        lda #>msg_newfile
        sta msg+1
        rts
@err:   lda #<msg_cantopen
        sta msg
        lda #>msg_cantopen
        sta msg+1
        rts
@opened:
        sta fd
        lda #<buf
        sta endp
        lda #>buf
        sta endp+1
@rd:    sec                     ; space left: buf+BUFSZ-1-endp  (one byte stays free for a final LF)
        lda #<(buf+BUFSZ-1)
        sbc endp
        sta r1
        lda #>(buf+BUFSZ-1)
        sbc endp+1
        sta r1+1
        ora r1
        beq @full
        lda endp
        sta r0
        lda endp+1
        sta r0+1
        lda fd
        jsr SYS_READ
        bcs @done
        lda r1
        ora r1+1
        beq @done
        clc
        lda endp
        adc r1
        sta endp
        lda endp+1
        adc r1+1
        sta endp+1
        jmp @rd
@full:  lda #<keybuf            ; the buffer is full: is there more file?
        sta r0
        lda #>keybuf
        sta r0+1
        lda #1
        sta r1
        lda #0
        sta r1+1
        lda fd
        jsr SYS_READ
        bcs @done
        lda r1
        ora r1+1
        beq @done
        lda #1
        sta locked
        lda #<msg_toobig
        sta msg
        lda #>msg_toobig
        sta msg+1
@done:  lda fd
        jsr SYS_CLOSE
        lda endp                ; make sure the text ends with a line feed
        cmp #<buf
        bne @has
        lda endp+1
        cmp #>buf
        bne @has
        lda #LF
        sta buf
        lda #<(buf+1)
        sta endp
        lda #>(buf+1)
        sta endp+1
        rts
@has:   lda endp
        sta P
        lda endp+1
        sta P+1
        lda P
        bne @a
        dec P+1
@a:     dec P
        ldy #0
        lda (P),y
        cmp #LF
        beq @r
        lda #LF
        ldy #0
        lda #LF
        ldy #0
        sty T0
        lda endp
        sta P
        lda endp+1
        sta P+1
        ldy #0
        lda #LF
        sta (P),y
        inc endp
        bne @r
        inc endp+1
@r:     rts

; do_write: save the buffer.  Carry set on failure (a message is set).
do_write:
        lda fname
        bne @named
        lda #<msg_noname
        sta msg
        lda #>msg_noname
        sta msg+1
        sec
        rts
@named: lda locked
        beq @ok
        lda #<msg_locked
        sta msg
        lda #>msg_locked
        sta msg+1
        sec
        rts
@ok:    lda #<fname
        sta r0
        lda #>fname
        sta r0+1
        lda #(O_WRONLY|O_CREAT|O_TRUNC)
        jsr SYS_OPEN
        bcc @opened
        jmp @werr
@opened:
        sta fd
        sec                     ; bytes to write
        lda endp
        sbc #<buf
        sta N
        lda endp+1
        sbc #>buf
        sta N+1
        lda N+1                 ; an untouched empty buffer is written as an empty file
        bne @go
        lda N
        cmp #1
        bne @go
        lda buf
        cmp #LF
        bne @go
        lda #0
        sta N
@go:    lda #<buf
        sta Q
        lda #>buf
        sta Q+1
@wl:    lda N
        ora N+1
        beq @done
        lda Q
        sta r0
        lda Q+1
        sta r0+1
        lda N
        sta r1
        lda N+1
        sta r1+1
        lda fd
        jsr SYS_WRITE
        bcs @cerr
        lda r1
        ora r1+1
        beq @cerr               ; no progress
        clc
        lda Q
        adc r1
        sta Q
        lda Q+1
        adc r1+1
        sta Q+1
        sec
        lda N
        sbc r1
        sta N
        lda N+1
        sbc r1+1
        sta N+1
        jmp @wl
@done:  lda fd
        jsr SYS_CLOSE
        lda #0
        sta modif
        lda #<msg_written
        sta msg
        lda #>msg_written
        sta msg+1
        clc
        rts
@cerr:  lda fd
        jsr SYS_CLOSE
@werr:  lda #<msg_werr
        sta msg
        lda #>msg_werr
        sta msg+1
        sec
        rts

; =====================================================================
;  Tables and text
; =====================================================================

        .segment "RODATA"

cmdkeys:
        .byte 'h', K_LEFT, 'l', K_RIGHT, 'j', K_DOWN, 'k', K_UP
        .byte '0', K_HOME, '$', 'G'
        .byte 'g', 'd', 'y', 'r', 'Z'
        .byte 'x', 'i', 'a', 'I', 'A', 'o', 'O'
        .byte 'p', 'P', 'D', 'J', ':'
cmdkeys_end:
NCMDS = cmdkeys_end - cmdkeys

cmdlo:  .lobytes c_left-1, c_left-1, c_right-1, c_right-1, c_down-1, c_down-1, c_up-1, c_up-1
        .lobytes c_home-1, c_home-1, c_end-1, c_G-1
        .lobytes c_setpend-1, c_setpend-1, c_setpend-1, c_setpend-1, c_setpend-1
        .lobytes c_x-1, c_i-1, c_a-1, c_I-1, c_A-1, c_o-1, c_O-1
        .lobytes c_p-1, c_P-1, c_D-1, c_J-1, c_colon-1
cmdhi:  .hibytes c_left-1, c_left-1, c_right-1, c_right-1, c_down-1, c_down-1, c_up-1, c_up-1
        .hibytes c_home-1, c_home-1, c_end-1, c_G-1
        .hibytes c_setpend-1, c_setpend-1, c_setpend-1, c_setpend-1, c_setpend-1
        .hibytes c_x-1, c_i-1, c_a-1, c_I-1, c_A-1, c_o-1, c_O-1
        .hibytes c_p-1, c_P-1, c_D-1, c_J-1, c_colon-1

msg_notty:    .asciiz "vi: standard input is not a terminal"
msg_full:     .asciiz "buffer full"
msg_nowrite:  .asciiz "unsaved changes (:q! to discard)"
msg_unknown:  .asciiz "unknown command"
msg_noname:   .asciiz "no file name"
msg_locked:   .asciiz "file too big: :w othername"
msg_written:  .asciiz "written"
msg_werr:     .asciiz "can't write file"
msg_newfile:  .asciiz "[New File]"
msg_cantopen: .asciiz "can't open file"
msg_toobig:   .asciiz "file too big, only part loaded"
msg_nothing:  .asciiz "nothing to put"
msg_longyank: .asciiz "line too long to yank"
txt_insert:   .asciiz "-- INSERT --"
txt_noname:   .asciiz "[No Name]"
txt_modif:    .asciiz " [+]"

