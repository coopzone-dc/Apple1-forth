; ============================================================================
; Apple-1 6502 Indirect-Threaded FORTH (Self-Contained ca65 Source)
; Hardware: 32K RAM ($0000-$7FFF), 6821 PIA ($D010-$D013), Original WozMon
; Origin:   $0300 | Top of RAM: $8000
; Build:    ca65 forth6502.s -o forth6502.o
;           ld65 -C forth6502.cfg forth6502.o -o forth6502.bin
; Run:      load at $0300, then  300R  (cold start)  /  303R  (warm start)
;
; Changes from the first version:
;  * NEXT/EXECUTE: "JMP (W)" jumped to W itself (direct threading). Indirect
;    threading needs one more level, now done via DISPATCH / CODEP.  This was
;    the cause of the complete lock-up.
;  * 0BRANCH tested the Z flag after INX had overwritten it.
;  * ENCLOSE did PHA then JSR (JSR's return address got pulled instead).
;  * Terminal I/O no longer calls WozMon's ECHO; it uses its own PUTC/GETC
;    routines on the PIA ($D010-$D012).  Input is forced to upper case.
;  * EXPECT is now a machine-code line editor ('_', BS or DEL deletes,
;    ESC cancels, CR ends the line).
;  * NUMBER rewritten (the old one corrupted the return stack on bad input).
;  * CREATE leaked a stack cell; # used a wrong divide; FORGET was wrong.
;  * Names fixed: SEMI -> ;   GT -> >   TICK -> '   Added ( and ."
;  * Removed DOES (needed a ;CODE implementation it did not have).
;  * Added SAVE and LOAD: dictionary snapshot in WozMon hex format, for
;    saving/restoring your own words by console cut and paste.
; ============================================================================
.setcpu "6502"

; --- Hardware & Memory Equates ---
ORIG    = $0300         ; Load & cold start address
RAMTOP  = $8000         ; 32K RAM ceiling + 1
TIB_ADR = $7E80         ; Terminal Input Buffer (128 bytes)
PAD_OFF = 84            ; Scratch PAD offset above HERE
R0_INIT = $01FE         ; Return stack base (6502 hardware stack)
S0_INIT = $00FE         ; Parameter stack base (Zero Page, grows downward)

KBD     = $D010         ; 6821 PIA Keyboard data (bit 7 = 1)
KBDCR   = $D011         ; 6821 PIA Keyboard control (bit 7 = key ready)
DSP     = $D012         ; 6821 PIA Display data (bit 7 = busy on read)
WOZMON  = $FF00         ; WozMon entry point (used by MON)

; --- Zero Page Workspace (Avoids WozMon $24-$2B) ---
IP      = $30           ; Interpretive Pointer (2 bytes)
W       = $32           ; Code Field / Work Pointer (2 bytes)
UP      = $34           ; User Pointer (2 bytes)
N       = $36           ; Scratch workspace (8 bytes: $36-$3D)
XSAVE   = $3E           ; Saved Data Stack Pointer (1 byte)
CODEP   = $3F           ; Code address fetched from a CFA (2 bytes: $3F-$40)
T0      = $41           ; Extra scratch (4 bytes: $41-$44)

; --- Dictionary Link & Flag Constants ---
F_IMMED = $80           ; Immediate word flag in length byte
F_SMUDG = $20           ; Smudge flag (hides incomplete colon definitions)
LENMASK = $1F           ; Max name length = 31 chars

; ============================================================================
.segment "CODE"
; ============================================================================

; --- Dictionary Header Chain ---
__whdr_0 = $0000
__w_idx .set 0

.macro HEADER name, label, flags
        .ident(.sprintf("__whdr_%u", __w_idx + 1)):
        .byte .strlen(name) | flags
        .byte name
        .addr .ident(.sprintf("__whdr_%u", __w_idx))
__w_idx .set __w_idx + 1
label:
.endmacro

.macro CODE name, label, flags
        HEADER name, label, flags
        .word * + 2
.endmacro

.macro COLON name, label, flags
        HEADER name, label, flags
        .word DOCOL
.endmacro

; --- Cold & Warm Entry Vectors ($0300 / $0303) ---
COLD:
        JMP     CLD_START
WARM:
        JMP     WRM_START

; --- Cold Start Configuration Table ---
INIT_TABLE:
        .word   S0_INIT         ; +0: S0 (Parameter stack base)
        .word   R0_INIT         ; +2: R0 (Return stack base)
        .word   TIB_ADR         ; +4: TIB (Terminal input buffer)
        .word   31              ; +6: WIDTH (Max name length)
        .word   0               ; +8: WARNING
        .word   DICT_FREE       ; +10: FENCE
        .word   DICT_FREE       ; +12: DP (Dictionary pointer)
        .word   LAST_WORD       ; +14: LATEST (Most recent word NFA)

; ============================================================================
; Inner Interpreter & Runtime Engines
; ============================================================================

NEXT:
        LDY     #$00
        LDA     (IP),Y          ; W = CFA of next word
        STA     W
        INY
        LDA     (IP),Y
        STA     W+1
        CLC
        LDA     IP
        ADC     #$02
        STA     IP
        BCC     DISPATCH
        INC     IP+1
DISPATCH:                       ; W = CFA: jump to the code address STORED at (W)
        LDY     #$00
        LDA     (W),Y
        STA     CODEP
        INY
        LDA     (W),Y
        STA     CODEP+1
        JMP     (CODEP)

DOCOL:
        LDA     IP+1
        PHA
        LDA     IP
        PHA
        CLC
        LDA     W
        ADC     #$02
        STA     IP
        LDA     W+1
        ADC     #$00
        STA     IP+1
        JMP     NEXT

DOVAR:
        CLC
        LDA     W
        ADC     #$02
        PHA
        LDA     W+1
        ADC     #$00
        JMP     PUSH_AX

DOCON:
        LDY     #$02
        LDA     (W),Y
        PHA
        INY
        LDA     (W),Y
        JMP     PUSH_AX

DOUSE:
        LDY     #$02
        CLC
        LDA     (W),Y
        ADC     UP
        PHA
        LDA     #$00
        ADC     UP+1
        JMP     PUSH_AX

DODOES:
        LDA     IP+1
        PHA
        LDA     IP
        PHA
        LDY     #$02
        LDA     (W),Y
        STA     IP
        INY
        LDA     (W),Y
        STA     IP+1
        CLC
        LDA     W
        ADC     #$04
        PHA
        LDA     W+1
        ADC     #$00
        JMP     PUSH_AX

PUSH_AX:
        DEX
        DEX
        STA     $01,X
        PLA
        STA     $00,X
        STX     XSAVE
        JMP     NEXT

; ============================================================================
; Core Machine-Code Primitives
; ============================================================================

CODE "LIT", LIT, 0
        LDY     #$00
        LDA     (IP),Y
        PHA
        INY
        LDA     (IP),Y
        PHA
        CLC
        LDA     IP
        ADC     #$02
        STA     IP
        BCC     @l1
        INC     IP+1
@l1:    PLA
        JMP     PUSH_AX

CODE "EXECUTE", EXECUTE, 0
        LDA     $00,X
        STA     W
        LDA     $01,X
        STA     W+1
        INX
        INX
        JMP     DISPATCH

CODE "EXIT", EXIT, 0
        PLA
        STA     IP
        PLA
        STA     IP+1
        JMP     NEXT

CODE "BRANCH", BRANCH, 0
        LDY     #$00
        LDA     (IP),Y
        STA     N
        INY
        LDA     (IP),Y
        STA     IP+1
        LDA     N
        STA     IP
        JMP     NEXT

CODE "0BRANCH", ZBRANCH, 0
        LDA     $00,X
        ORA     $01,X
        PHP                     ; INX would destroy Z, so save it
        INX
        INX
        STX     XSAVE
        PLP
        BEQ     @zb_take
        CLC
        LDA     IP
        ADC     #$02
        STA     IP
        BCC     @zb1
        INC     IP+1
@zb1:   JMP     NEXT
@zb_take:
        LDY     #$00
        LDA     (IP),Y
        STA     N
        INY
        LDA     (IP),Y
        STA     IP+1
        LDA     N
        STA     IP
        JMP     NEXT

CODE "(DO)", XDO, 0
        LDA     $03,X
        PHA
        LDA     $02,X
        PHA
        LDA     $01,X
        PHA
        LDA     $00,X
        PHA
        INX
        INX
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "(LOOP)", XLOOP, 0
        STX     XSAVE
        TSX
        INC     $0101,X
        BNE     @chk
        INC     $0102,X
@chk:   SEC
        LDA     $0101,X
        SBC     $0103,X
        LDA     $0102,X
        SBC     $0104,X
        BVC     @ovf
        EOR     #$80
@ovf:   BMI     @again
        PLA
        PLA
        PLA
        PLA
        LDX     XSAVE
        CLC
        LDA     IP
        ADC     #$02
        STA     IP
        BCC     @ldone
        INC     IP+1
@ldone: JMP     NEXT
@again: LDX     XSAVE
        LDY     #$00
        LDA     (IP),Y
        STA     N
        INY
        LDA     (IP),Y
        STA     IP+1
        LDA     N
        STA     IP
        JMP     NEXT

CODE "I", IDO, 0
        STX     XSAVE
        TSX
        LDA     $0101,X
        PHA
        LDA     $0102,X
        LDX     XSAVE
        JMP     PUSH_AX

CODE "J", JDO, 0
        STX     XSAVE
        TSX
        LDA     $0105,X
        PHA
        LDA     $0106,X
        LDX     XSAVE
        JMP     PUSH_AX

CODE "LEAVE", LEAVE, 0
        STX     XSAVE
        TSX
        LDA     $0103,X
        STA     $0101,X
        LDA     $0104,X
        STA     $0102,X
        LDX     XSAVE
        JMP     NEXT

CODE "DUP", DUP, 0
        DEX
        DEX
        LDA     $02,X
        STA     $00,X
        LDA     $03,X
        STA     $01,X
        STX     XSAVE
        JMP     NEXT

CODE "?DUP", QDUP, 0
        LDA     $00,X
        ORA     $01,X
        BEQ     @qd_done
        DEX
        DEX
        LDA     $02,X
        STA     $00,X
        LDA     $03,X
        STA     $01,X
        STX     XSAVE
@qd_done:
        JMP     NEXT

CODE "DROP", DROP, 0
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "SWAP", SWAP, 0
        LDA     $00,X
        LDY     $02,X
        STA     $02,X
        STY     $00,X
        LDA     $01,X
        LDY     $03,X
        STA     $03,X
        STY     $01,X
        JMP     NEXT

CODE "OVER", OVER, 0
        DEX
        DEX
        LDA     $04,X
        STA     $00,X
        LDA     $05,X
        STA     $01,X
        STX     XSAVE
        JMP     NEXT

CODE "ROT", ROT, 0
        LDA     $04,X
        STA     N
        LDA     $05,X
        STA     N+1
        LDA     $02,X
        STA     $04,X
        LDA     $03,X
        STA     $05,X
        LDA     $00,X
        STA     $02,X
        LDA     $01,X
        STA     $03,X
        LDA     N
        STA     $00,X
        LDA     N+1
        STA     $01,X
        JMP     NEXT

CODE ">R", TOR, 0
        LDA     $01,X
        PHA
        LDA     $00,X
        PHA
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "R>", RFROM, 0
        PLA
        STA     N
        PLA
        STA     N+1
        DEX
        DEX
        LDA     N
        STA     $00,X
        LDA     N+1
        STA     $01,X
        STX     XSAVE
        JMP     NEXT

CODE "R@", RFETCH, 0
        STX     XSAVE
        TSX
        LDA     $0101,X
        PHA
        LDA     $0102,X
        LDX     XSAVE
        JMP     PUSH_AX

CODE "@", FETCH, 0
        LDA     $00,X
        STA     N
        LDA     $01,X
        STA     N+1
        LDY     #$00
        LDA     (N),Y
        STA     $00,X
        INY
        LDA     (N),Y
        STA     $01,X
        JMP     NEXT

CODE "!", STORE, 0
        LDA     $00,X
        STA     N
        LDA     $01,X
        STA     N+1
        LDY     #$00
        LDA     $02,X
        STA     (N),Y
        INY
        LDA     $03,X
        STA     (N),Y
        INX
        INX
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "C@", CFETCH, 0
        LDA     $00,X
        STA     N
        LDA     $01,X
        STA     N+1
        LDY     #$00
        LDA     (N),Y
        STA     $00,X
        STY     $01,X
        JMP     NEXT

CODE "C!", CSTORE, 0
        LDA     $00,X
        STA     N
        LDA     $01,X
        STA     N+1
        LDY     #$00
        LDA     $02,X
        STA     (N),Y
        INX
        INX
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "+!", PSTORE, 0
        LDA     $00,X
        STA     N
        LDA     $01,X
        STA     N+1
        LDY     #$00
        CLC
        LDA     (N),Y
        ADC     $02,X
        STA     (N),Y
        INY
        LDA     (N),Y
        ADC     $03,X
        STA     (N),Y
        INX
        INX
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "CMOVE", CMOVE, 0
        LDA     $04,X
        STA     N
        LDA     $05,X
        STA     N+1
        LDA     $02,X
        STA     N+2
        LDA     $03,X
        STA     N+3
        LDA     $00,X
        STA     N+4
        LDA     $01,X
        STA     N+5
        TXA
        CLC
        ADC     #$06
        TAX
        STX     XSAVE
        LDY     #$00
@cm_lp: LDA     N+4
        ORA     N+5
        BEQ     @cm_dn
        LDA     (N),Y
        STA     (N+2),Y
        INC     N
        BNE     @cm1
        INC     N+1
@cm1:   INC     N+2
        BNE     @cm2
        INC     N+3
@cm2:   LDA     N+4
        BNE     @cm3
        DEC     N+5
@cm3:   DEC     N+4
        JMP     @cm_lp
@cm_dn: JMP     NEXT

CODE "FILL", FILL, 0
        LDA     $04,X
        STA     N
        LDA     $05,X
        STA     N+1
        LDA     $02,X
        STA     N+2
        LDA     $03,X
        STA     N+3
        LDA     $00,X
        STA     N+4
        TXA
        CLC
        ADC     #$06
        TAX
        STX     XSAVE
        LDY     #$00
@fl_lp: LDA     N+2
        ORA     N+3
        BEQ     @fl_dn
        LDA     N+4
        STA     (N),Y
        INC     N
        BNE     @fl1
        INC     N+1
@fl1:   LDA     N+2
        BNE     @fl2
        DEC     N+3
@fl2:   DEC     N+2
        JMP     @fl_lp
@fl_dn: JMP     NEXT

CODE "+", PLUS, 0
        CLC
        LDA     $00,X
        ADC     $02,X
        STA     $02,X
        LDA     $01,X
        ADC     $03,X
        STA     $03,X
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "-", MINUS, 0
        SEC
        LDA     $02,X
        SBC     $00,X
        STA     $02,X
        LDA     $03,X
        SBC     $01,X
        STA     $03,X
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "NEGATE", NEGATE, 0
        SEC
        LDA     #$00
        SBC     $00,X
        STA     $00,X
        LDA     #$00
        SBC     $01,X
        STA     $01,X
        JMP     NEXT

CODE "1+", ONEPLUS, 0
        INC     $00,X
        BNE     @op1
        INC     $01,X
@op1:   JMP     NEXT

CODE "1-", ONEMINUS, 0
        LDA     $00,X
        BNE     @om1
        DEC     $01,X
@om1:   DEC     $00,X
        JMP     NEXT

CODE "2+", TWOPLUS, 0
        CLC
        LDA     $00,X
        ADC     #$02
        STA     $00,X
        BCC     @tp1
        INC     $01,X
@tp1:   JMP     NEXT

CODE "2-", TWOMINUS, 0
        SEC
        LDA     $00,X
        SBC     #$02
        STA     $00,X
        BCS     @tm1
        DEC     $01,X
@tm1:   JMP     NEXT

CODE "2*", TWOSTAR, 0
        ASL     $00,X
        ROL     $01,X
        JMP     NEXT

CODE "2/", TWOSLASH, 0
        LDA     $01,X
        ASL     A
        ROR     $01,X
        ROR     $00,X
        JMP     NEXT

CODE "AND", ANDW, 0
        LDA     $00,X
        AND     $02,X
        STA     $02,X
        LDA     $01,X
        AND     $03,X
        STA     $03,X
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "OR", ORW, 0
        LDA     $00,X
        ORA     $02,X
        STA     $02,X
        LDA     $01,X
        ORA     $03,X
        STA     $03,X
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "XOR", XORW, 0
        LDA     $00,X
        EOR     $02,X
        STA     $02,X
        LDA     $01,X
        EOR     $03,X
        STA     $03,X
        INX
        INX
        STX     XSAVE
        JMP     NEXT

CODE "UM*", UMSTAR, 0
        LDA     $00,X
        STA     N
        LDA     $01,X
        STA     N+1
        LDA     $02,X
        STA     N+2
        LDA     $03,X
        STA     N+3
        LDA     #$00
        STA     N+4
        STA     N+5
        STA     N+6
        STA     N+7
        LDY     #16
@um_lp: LSR     N+1
        ROR     N
        BCC     @um_sh
        CLC
        LDA     N+4
        ADC     N+2
        STA     N+4
        LDA     N+5
        ADC     N+3
        STA     N+5
@um_sh: ROR     N+5
        ROR     N+4
        ROR     N+7
        ROR     N+6
        DEY
        BNE     @um_lp
        LDA     N+6
        STA     $02,X
        LDA     N+7
        STA     $03,X
        LDA     N+4
        STA     $00,X
        LDA     N+5
        STA     $01,X
        JMP     NEXT

CODE "UM/MOD", UMSLASHMOD, 0
        LDA     $00,X
        STA     N
        LDA     $01,X
        STA     N+1
        LDA     $02,X
        STA     N+4
        LDA     $03,X
        STA     N+5
        LDA     $04,X
        STA     N+2
        LDA     $05,X
        STA     N+3
        INX
        INX
        STX     XSAVE
        LDY     #16
@ud_lp: ASL     N+2
        ROL     N+3
        ROL     N+4
        ROL     N+5
        SEC
        LDA     N+4
        SBC     N
        STA     N+6
        LDA     N+5
        SBC     N+1
        BCC     @ud_nx
        STA     N+5
        LDA     N+6
        STA     N+4
        INC     N+2
@ud_nx: DEY
        BNE     @ud_lp
        LDA     N+4
        STA     $02,X
        LDA     N+5
        STA     $03,X
        LDA     N+2
        STA     $00,X
        LDA     N+3
        STA     $01,X
        JMP     NEXT

CODE "0=", ZEQ, 0
        LDA     $00,X
        ORA     $01,X
        BEQ     @true
        LDA     #$00
        BEQ     @set
@true:  LDA     #$FF
@set:   STA     $00,X
        STA     $01,X
        JMP     NEXT

CODE "0<", ZLESS, 0
        LDA     $01,X
        BMI     @true
        LDA     #$00
        BEQ     @set
@true:  LDA     #$FF
@set:   STA     $00,X
        STA     $01,X
        JMP     NEXT

CODE "=", EQUAL, 0
        LDA     $00,X
        CMP     $02,X
        BNE     @neq
        LDA     $01,X
        CMP     $03,X
        BNE     @neq
        LDA     #$FF
        BNE     @eq_s
@neq:   LDA     #$00
@eq_s:  INX
        INX
        STX     XSAVE
        STA     $00,X
        STA     $01,X
        JMP     NEXT

CODE "<", LESS, 0
        SEC
        LDA     $02,X
        SBC     $00,X
        LDA     $03,X
        SBC     $01,X
        BVC     @lt1
        EOR     #$80
@lt1:   BMI     @lt_t
        LDA     #$00
        BEQ     @lt_s
@lt_t:  LDA     #$FF
@lt_s:  INX
        INX
        STX     XSAVE
        STA     $00,X
        STA     $01,X
        JMP     NEXT

; ============================================================================
; Apple-1 6821 PIA & WozMon Terminal I/O Primitives
; ============================================================================

; --- Low-level PIA routines (plain subroutines, no dictionary header) ---
; PUTC: send A to the display.  Preserves X and Y.
PUTC:   BIT     DSP             ; bit 7 = display busy
        BMI     PUTC
        ORA     #$80            ; Apple-1 style: characters sent with bit 7 set
        STA     DSP
        AND     #$7F            ; restore A (7-bit)
        RTS

; GETC: wait for a key, return 7-bit ASCII in A (lower case -> upper case).
; Preserves X and Y.
GETC:   LDA     KBDCR
        BPL     GETC            ; bit 7 = key ready
        LDA     KBD             ; reading KBD clears the flag
        AND     #$7F
        CMP     #'a'
        BCC     @gc_ok
        CMP     #'z'+1
        BCS     @gc_ok
        AND     #$DF            ; to upper case
@gc_ok: RTS

CODE "EMIT", EMIT, 0
        LDA     $00,X
        INX
        INX
        STX     XSAVE
        AND     #$7F
        CMP     #$0A            ; ignore LF, Apple-1 only wants CR
        BEQ     @em_dn
        JSR     PUTC
@em_dn: JMP     NEXT

CODE "KEY", KEY, 0
        JSR     GETC
        PHA
        LDA     #$00
        JMP     PUSH_AX

CODE "?TERMINAL", QTERMINAL, 0
        LDA     KBDCR
        AND     #$80
        BEQ     @qt_no
        LDA     #$FF
        BNE     @qt_st
@qt_no: LDA     #$00
@qt_st: PHA                     ; low byte
        JMP     PUSH_AX         ; high byte = A

CODE "CR", CR, 0
        LDA     #$0D
        JSR     PUTC
        JMP     NEXT

CODE "MON", MON, 0
        JMP     WOZMON

; ----------------------------------------------------------------------------
; SAVE / LOAD  -  dictionary snapshot in WozMon hex format (console cut/paste)
;
;   SAVE   prints everything you have added (DICT_FREE .. HERE) as lines like
;              1400: 40 13 03 4C 00 00 00 12
;          preceded by "@xxxx" (the image start, checked on load) and followed
;          by "=llll dddd" (LATEST and DP).
;   LOAD   reads such lines from the console (paste them in) and restores the
;          memory, LATEST and DP.  Lines starting with \ or ; are ignored.
;          ESC aborts.  Hex is always used here, whatever BASE is set to.
; ----------------------------------------------------------------------------
; PRNIB / PRBYTE: print low nibble of A / A as two hex digits.  Keep X, Y.
PRBYTE: PHA
        LSR     A
        LSR     A
        LSR     A
        LSR     A
        JSR     PRNIB
        PLA
        AND     #$0F
PRNIB:  AND     #$0F
        ORA     #'0'
        CMP     #'9'+1
        BCC     @pn_ok
        ADC     #$06            ; carry is set: adds 7 -> 'A'..'F'
@pn_ok: JMP     PUTC

; PRWORD: print N+1,N (hi,lo) style value from A=hi, Y=lo as 4 hex digits
; (helper: A = high byte, T0 = low byte)
PRWORD: JSR     PRBYTE
        LDA     T0
        JMP     PRBYTE

; CMPEND: carry set if N (pointer) >= N+2 (end)
CMPEND: LDA     N+1
        CMP     N+3
        BCC     @ce_lt
        BNE     @ce_ge
        LDA     N
        CMP     N+2
        RTS
@ce_lt: CLC
        RTS
@ce_ge: SEC
        RTS

CODE "SAVE", SAVE, 0
        LDA     USER_AREA+12    ; N+2 = end = DP
        STA     N+2
        LDA     USER_AREA+13
        STA     N+3
        LDA     #<DICT_FREE     ; N = start
        STA     N
        LDA     #>DICT_FREE
        STA     N+1
        LDA     #$0D
        JSR     PUTC
        LDA     #$5C            ; "\ FORTH SAVE" comment line (ignored by LOAD)
        JSR     PUTC
        LDA     #' '
        JSR     PUTC
        LDY     #$00
@sv_t:  LDA     @sv_txt,Y
        BEQ     @sv_h
        JSR     PUTC
        INY
        BNE     @sv_t
@sv_h:  LDA     #$0D
        JSR     PUTC
        LDA     #'@'            ; image start marker
        JSR     PUTC
        LDA     #<DICT_FREE
        STA     T0
        LDA     #>DICT_FREE
        JSR     PRWORD
        LDA     #$0D
        JSR     PUTC
@sv_ln: JSR     CMPEND
        BCS     @sv_dn
        LDA     N
        STA     T0
        LDA     N+1
        JSR     PRWORD
        LDA     #':'
        JSR     PUTC
        LDA     #$08
        STA     N+4             ; 8 bytes per line
@sv_by: JSR     CMPEND
        BCS     @sv_el
        LDA     #' '
        JSR     PUTC
        LDY     #$00
        LDA     (N),Y
        JSR     PRBYTE
        INC     N
        BNE     @sv_nc
        INC     N+1
@sv_nc: DEC     N+4
        BNE     @sv_by
@sv_el: LDA     #$0D
        JSR     PUTC
        JMP     @sv_ln
@sv_dn: LDA     #'='            ; =LATEST DP
        JSR     PUTC
        LDA     USER_AREA+14
        STA     T0
        LDA     USER_AREA+15
        JSR     PRWORD
        LDA     #' '
        JSR     PUTC
        LDA     USER_AREA+12
        STA     T0
        LDA     USER_AREA+13
        JSR     PRWORD
        LDA     #$0D
        JSR     PUTC
        JMP     NEXT
@sv_txt:
        .byte   "FORTH6502 SAVE - PASTE BACK AFTER TYPING LOAD", 0

; PTOK: act on the token just read (value in N,N+1).
;   cmd N+3: 0 = data byte, 1 = '@' image check, 2 = '=' LATEST then DP
;   N+4,N+5 = store pointer, N+6 = token count, T0+1 = error flag,
;   T0+2 = done flag.  Keeps X.
PTOK:   LDA     N+3
        BEQ     @pt_dat
        CMP     #$01
        BEQ     @pt_img
        LDA     N+6             ; cmd 2
        BNE     @pt_dp
        INC     N+6
        LDA     T0+1
        BNE     @pt_rt2         ; error pending: leave LATEST/DP alone
        LDA     N
        STA     USER_AREA+14    ; LATEST
        LDA     N+1
        STA     USER_AREA+15
@pt_rt2:
        RTS
@pt_dp: LDA     #$01
        STA     T0+2            ; done
        LDA     T0+1
        BNE     @pt_rt3
        LDA     N
        STA     USER_AREA+12    ; DP
        LDA     N+1
        STA     USER_AREA+13
@pt_rt3:
        RTS
@pt_img:
        LDA     N
        CMP     #<DICT_FREE
        BNE     @pt_bad
        LDA     N+1
        CMP     #>DICT_FREE
        BNE     @pt_bad
        RTS
@pt_bad:
        LDA     #$01
        STA     T0+1
        RTS
@pt_dat:
        LDA     T0+1
        BNE     @pt_rt          ; error pending: ignore data
        LDA     N+5             ; pointer must lie in DICT_FREE .. TIB_ADR-1
        CMP     #>TIB_ADR
        BCS     @pt_bad
        LDY     #$00
        LDA     N
        STA     (N+4),Y
        INC     N+4
        BNE     @pt_rt
        INC     N+5
@pt_rt: RTS

CODE "LOAD", LOAD, 0
        LDA     #$00
        STA     N+3             ; cmd = data
        STA     N+6             ; token count
        STA     T0+1            ; error flag
        STA     T0+2            ; done flag
        STA     N+2             ; digit count
        STA     N
        STA     N+1
        LDA     #<TIB_ADR       ; pointer starts out of range until an
        STA     N+4             ; address (xxxx:) is read
        LDA     #>TIB_ADR
        STA     N+5
        LDA     #$00
        STA     T0+3            ; comment-skip flag
        BEQ     @ld_ch          ; (always)
@ld_crj:
        JMP     @ld_cr          ; trampoline for the long branches below
@ld_ch: JSR     GETC
        LDY     T0+3
        BEQ     @ld_nc
        CMP     #$0D            ; inside a comment: wait for CR
        BNE     @ld_ch
        LDY     #$00
        STY     T0+3
        BEQ     @ld_crj
@ld_nc: CMP     #$1B            ; ESC aborts
        BNE     @ld_a
        JMP     @ld_esc
@ld_a:  CMP     #$0D
        BEQ     @ld_crj
        CMP     #$0A
        BEQ     @ld_ch
        STA     T0              ; keep char
        LDA     N+2
        BNE     @ld_hx          ; mid-token: only hex digits / ':' matter
        LDA     T0
        CMP     #$5C            ; '\'  comment
        BEQ     @ld_cm
        CMP     #';'
        BEQ     @ld_cm
        CMP     #'@'
        BNE     @ld_e1
        LDA     #$01
        STA     N+3
        BNE     @ld_ch
@ld_e1: CMP     #'='
        BNE     @ld_hx
        LDA     #$02
        STA     N+3
        LDA     #$00
        STA     N+6
        BEQ     @ld_ch
@ld_cm: LDA     #$01
        STA     T0+3
        BNE     @ld_ch
@ld_hx: LDA     T0
        CMP     #':'
        BEQ     @ld_ad
        SEC
        SBC     #'0'
        BCC     @ld_sep
        CMP     #10
        BCC     @ld_dg
        CMP     #17
        BCC     @ld_sep
        CMP     #23
        BCS     @ld_sep
        SEC
        SBC     #$07
@ld_dg: STA     T0              ; digit
        ASL     N
        ROL     N+1
        ASL     N
        ROL     N+1
        ASL     N
        ROL     N+1
        ASL     N
        ROL     N+1
        LDA     N
        ORA     T0
        STA     N
        INC     N+2
        JMP     @ld_ch
@ld_ad: LDA     N+2             ; ':' : token is an address
        BEQ     @ld_clr
        LDA     N
        STA     N+4
        LDA     N+1
        STA     N+5
        LDA     N+5             ; reject addresses below DICT_FREE
        CMP     #>DICT_FREE
        BCC     @ld_badad
        BNE     @ld_clr
        LDA     N+4
        CMP     #<DICT_FREE
        BCS     @ld_clr
@ld_badad:
        LDA     #$01
        STA     T0+1
        LDA     #>TIB_ADR       ; park the pointer out of range
        STA     N+5
@ld_clr:
        LDA     #$00
        STA     N+2
        STA     N
        STA     N+1
        JMP     @ld_ch
@ld_sep:
        LDA     N+2             ; separator: finish token if any
        BNE     @ld_s2
        JMP     @ld_ch
@ld_s2: JSR     PTOK
        LDA     #$00
        STA     N+2
        STA     N
        STA     N+1
        LDA     T0+2
        BNE     @ld_end
        JMP     @ld_ch
@ld_cr: LDA     N+2             ; end of line: finish pending token
        BEQ     @ld_c2
        JSR     PTOK
        LDA     #$00
        STA     N+2
        STA     N
        STA     N+1
        LDA     T0+2
        BNE     @ld_end
@ld_c2: LDA     #$00
        STA     N+3             ; back to data mode
        LDA     #'.'            ; progress dot per line
        JSR     PUTC
        JMP     @ld_ch
@ld_end:
        LDA     #$0D
        JSR     PUTC
        LDA     T0+1
        BEQ     @ld_ok
        LDY     #$00
@ld_m:  LDA     @ld_bad,Y
        BEQ     @ld_ok
        JSR     PUTC
        INY
        BNE     @ld_m
@ld_ok: JMP     NEXT
@ld_esc:
        LDA     #$5C
        JSR     PUTC
        LDA     #$0D
        JSR     PUTC
        JMP     NEXT
@ld_bad:
        .byte   "LOAD ERROR: WRONG IMAGE OR BAD ADDRESS - DICTIONARY NOT RESTORED", $0D, 0

; EXPECT ( addr n -- )  Line editor. CR ends the line, '_' / BS / DEL delete,
; ESC cancels the line.  The line is stored NUL-terminated.
CODE "EXPECT", EXPECT, 0
        LDA     $02,X
        STA     N               ; N = buffer address
        LDA     $03,X
        STA     N+1
        LDA     $01,X           ; maximum length (capped at 255)
        BEQ     @ex_lo
        LDA     #$FF
        BNE     @ex_mx
@ex_lo: LDA     $00,X
@ex_mx: STA     N+2
        INX
        INX
        INX
        INX
        STX     XSAVE
        LDY     #$00            ; Y = characters in buffer
@ex_ky: JSR     GETC
        CMP     #$0D
        BEQ     @ex_cr
        CMP     #$5F            ; '_'  (Apple-1 backspace)
        BEQ     @ex_bs
        CMP     #$08
        BEQ     @ex_bs
        CMP     #$7F
        BEQ     @ex_bs
        CMP     #$1B            ; ESC
        BEQ     @ex_es
        CMP     #$20            ; ignore other control codes
        BCC     @ex_ky
        CPY     N+2
        BCS     @ex_ky          ; buffer full: ignore
        STA     (N),Y
        INY
        JSR     PUTC
        JMP     @ex_ky
@ex_bs: TYA
        BEQ     @ex_ky          ; nothing to delete
        DEY
        LDA     #'_'            ; Apple-1 display cannot back up: echo '_'
        JSR     PUTC
        JMP     @ex_ky
@ex_es: LDA     #$5C            ; backslash
        JSR     PUTC
        LDA     #$0D
        JSR     PUTC
        LDY     #$00
        JMP     @ex_ky
@ex_cr: LDA     #$00
        STA     (N),Y           ; NUL terminator
        LDA     #$0D
        JSR     PUTC
        JMP     NEXT

; ============================================================================
; User Variables & System Constants
; ============================================================================

.macro USERVAR name, label, offset
        HEADER name, label, 0
        .word DOUSE
        .byte offset
.endmacro

USERVAR "S0",      SZERO,   0
USERVAR "R0",      RZERO,   2
USERVAR "TIB",     TIB,     4
USERVAR "WIDTH",   WIDTH,   6
USERVAR "WARNING", WARNING, 8
USERVAR "FENCE",   FENCE,   10
USERVAR "DP",      DP,      12
USERVAR "LATEST",  LATEST,  14
USERVAR "BASE",    BASE,    16
USERVAR "STATE",   STATE,   18
USERVAR ">IN",     TOIN,    20
USERVAR "BLK",     BLK,     22
USERVAR "HLD",     HLD,     24

HEADER "BL", BLCON, 0
        .word DOCON
        .word $0020

HEADER "BAN_PTR", BAN_PTR, 0
        .word DOCON
        .word BANNER

HEADER "OK_PTR", OK_PTR, 0
        .word DOCON
        .word OK_MSG

; ============================================================================
; High-Level FORTH Colon Definitions
; ============================================================================

COLON "HERE", HERE, 0
        .word DP, FETCH, EXIT

COLON "ALLOT", ALLOT, 0
        .word DP, PSTORE, EXIT

COLON ",", COMMA, 0
        .word HERE, STORE, LIT, 2, ALLOT, EXIT

COLON "C,", CCOMMA, 0
        .word HERE, CSTORE, LIT, 1, ALLOT, EXIT

COLON "PAD", PAD, 0
        .word HERE, LIT, PAD_OFF, PLUS, EXIT

COLON ">", GREATER, 0
        .word SWAP, LESS, EXIT

COLON "ABS", ABSW, 0
        .word DUP, ZLESS, ZBRANCH, @abs1, NEGATE
@abs1:  .word EXIT

COLON "MIN", MIN, 0
        .word OVER, OVER, GREATER, ZBRANCH, @min1, SWAP
@min1:  .word DROP, EXIT

COLON "MAX", MAX, 0
        .word OVER, OVER, LESS, ZBRANCH, @max1, SWAP
@max1:  .word DROP, EXIT

COLON "*", STAR, 0
        .word UMSTAR, DROP, EXIT

COLON "/MOD", SLASHMOD, 0
        .word TOR, LIT, 0, RFROM, UMSLASHMOD, EXIT

COLON "/", SLASH, 0
        .word SLASHMOD, SWAP, DROP, EXIT

COLON "MOD", MODW, 0
        .word SLASHMOD, DROP, EXIT

COLON "SPACE", SPACE, 0
        .word BLCON, EMIT, EXIT

COLON "SPACES", SPACES, 0
        .word LIT, 0, MAX, QDUP, ZBRANCH, @sp2
        .word LIT, 0, XDO
@sp1:   .word SPACE, XLOOP, @sp1
@sp2:   .word EXIT

COLON "COUNT", COUNT, 0
        .word DUP, ONEPLUS, SWAP, CFETCH, EXIT

COLON "TYPE", TYPE, 0
        .word QDUP, ZBRANCH, @ty2
        .word OVER, PLUS, SWAP, XDO
@ty1:   .word IDO, CFETCH, EMIT, XLOOP, @ty1
        .word EXIT
@ty2:   .word DROP, EXIT

COLON "<#", BDIGS, 0
        .word PAD, HLD, STORE, EXIT

COLON "HOLD", HOLD, 0
        .word LIT, $FFFF, HLD, PSTORE, HLD, FETCH, CSTORE, EXIT

COLON "SIGN", SIGN, 0
        .word ZLESS, ZBRANCH, @sg1, LIT, '-', HOLD
@sg1:   .word EXIT

COLON "M/MOD", MSLASHMOD, 0
        .word TOR, LIT, 0, RFETCH, UMSLASHMOD, RFROM, SWAP, TOR
        .word UMSLASHMOD, RFROM, EXIT

COLON "#", DIG, 0
        .word BASE, FETCH, MSLASHMOD, ROT, LIT, 9, OVER, LESS
        .word ZBRANCH, @dg1, LIT, 7, PLUS
@dg1:   .word LIT, '0', PLUS, HOLD, EXIT

COLON "#S", DIGS, 0
@ds1:   .word DIG, OVER, OVER, ORW, ZEQ, ZBRANCH, @ds1, EXIT

COLON "#>", EDIGS, 0
        .word DROP, DROP, HLD, FETCH, PAD, OVER, MINUS, EXIT

COLON "U.", UDOT, 0
        .word LIT, 0, BDIGS, DIGS, EDIGS, TYPE, SPACE, EXIT

COLON ".", DOT, 0
        .word DUP, ABSW, LIT, 0, BDIGS, DIGS, ROT, SIGN, EDIGS, TYPE, SPACE, EXIT

COLON "QUERY", QUERY, 0
        .word TIB, FETCH, LIT, 80, EXPECT, LIT, 0, TOIN, STORE, EXIT

; ENCLOSE ( addr c -- addr n1 n2 n3 )   NUL-terminated text scan
;   n1 = offset of first non-delimiter, n2 = offset of end of word,
;   n3 = offset to resume scanning from.
CODE "ENCLOSE", ENCLOSE, 0
        LDA     $00,X
        STA     N+2             ; delimiter
        LDA     $02,X
        STA     N               ; text address
        LDA     $03,X
        STA     N+1
        LDY     #$00
@en_sk: LDA     (N),Y           ; skip leading delimiters
        BEQ     @en_nul1        ; hit NUL before a word
        CMP     N+2
        BNE     @en_wd
        INY
        BNE     @en_sk
@en_nul1:
        STY     N+3             ; n1 = n2 = Y, n3 = Y (no word found)
        STY     N+4
        STY     N+5
        JMP     @en_push
@en_wd: STY     N+3             ; n1 = start of word
@en_sc: INY
        LDA     (N),Y
        BEQ     @en_nul2
        CMP     N+2
        BNE     @en_sc
        STY     N+4             ; n2 = end of word
        INY
        STY     N+5             ; n3 = just past the delimiter
        JMP     @en_push
@en_nul2:
        STY     N+4             ; word ended by NUL
        STY     N+5             ; n3 = n2 (do not step past NUL)
@en_push:
        INX                     ; drop c, leave addr
        INX
        DEX
        DEX
        DEX
        DEX
        DEX
        DEX
        LDA     N+3
        STA     $04,X
        LDA     #$00
        STA     $05,X
        LDA     N+4
        STA     $02,X
        LDA     #$00
        STA     $03,X
        LDA     N+5
        STA     $00,X
        LDA     #$00
        STA     $01,X
        STX     XSAVE
        JMP     NEXT

COLON "WORD", WORDW, 0
        .word TIB, FETCH, TOIN, FETCH, PLUS, SWAP, ENCLOSE
        .word TOIN, PSTORE, OVER, MINUS, TOR
        .word RFROM, HERE, CSTORE
        .word PLUS, HERE, ONEPLUS, HERE, CFETCH, CMOVE
        .word LIT, 0, HERE, COUNT, PLUS, CSTORE
        .word HERE, EXIT

CODE "FIND", FIND, 0
        LDA     $00,X
        STA     N
        LDA     $01,X
        STA     N+1
        LDY     #14
        LDA     (UP),Y
        STA     N+2
        INY
        LDA     (UP),Y
        STA     N+3
@fn_lp: LDA     N+2
        ORA     N+3
        BEQ     @fn_no
        LDY     #$00
        LDA     (N+2),Y
        STA     N+4
        AND     #(LENMASK | F_SMUDG)
        CMP     (N),Y
        BNE     @fn_nx
        TAY
@fn_cm: LDA     (N),Y
        CMP     (N+2),Y
        BNE     @fn_nx
        DEY
        BNE     @fn_cm
        LDA     N+4
        AND     #LENMASK
        CLC
        ADC     #$03
        ADC     N+2
        STA     $00,X
        LDA     N+3
        ADC     #$00
        STA     $01,X
        DEX
        DEX
        STX     XSAVE
        LDA     N+4
        AND     #F_IMMED
        BNE     @fn_im
        LDA     #$FF
        STA     $00,X
        STA     $01,X
        JMP     NEXT
@fn_im: LDA     #$01
        STA     $00,X
        LDA     #$00
        STA     $01,X
        JMP     NEXT
@fn_nx: LDA     N+4
        AND     #LENMASK
        CLC
        ADC     #$01
        TAY
        LDA     (N+2),Y
        PHA
        INY
        LDA     (N+2),Y
        STA     N+3
        PLA
        STA     N+2
        JMP     @fn_lp
@fn_no: DEX
        DEX
        STX     XSAVE
        LDA     #$00
        STA     $00,X
        STA     $01,X
        JMP     NEXT

; NUMBER ( addr -- n -1 | addr 0 )   convert counted string using BASE
CODE "NUMBER", NUMBER, 0
        LDA     $00,X
        STA     N
        LDA     $01,X
        STA     N+1
        LDY     #$00
        LDA     (N),Y
        STA     N+2             ; N+2 = characters remaining
        BEQ     @nm_bad
        LDA     #$00
        STA     N+3             ; negative flag
        STA     N+4             ; accumulator
        STA     N+5
        INY                     ; Y = index of first character
        LDA     (N),Y
        CMP     #'-'
        BNE     @nm_dg
        LDA     #$FF
        STA     N+3
        INY
        DEC     N+2
        BNE     @nm_dg
@nm_bad:
        JMP     @nm_fail        ; empty string or a lone '-'
@nm_dg: LDA     (N),Y
        SEC
        SBC     #'0'
        BCC     @nm_bad
        CMP     #10
        BCC     @nm_ok
        CMP     #17             ; below 'A'?
        BCC     @nm_bad
        SBC     #7              ; carry is set here
@nm_ok: CMP     USER_AREA+16    ; digit must be < BASE
        BCS     @nm_bad
        STA     N+6             ; digit
        LDA     N+4             ; T0 = acc
        STA     T0
        LDA     N+5
        STA     T0+1
        LDA     #$00
        STA     N+4
        STA     N+5
        LDA     USER_AREA+16
        STA     T0+2            ; multiply by BASE with repeated addition
@nm_ml: CLC
        LDA     N+4
        ADC     T0
        STA     N+4
        LDA     N+5
        ADC     T0+1
        STA     N+5
        DEC     T0+2
        BNE     @nm_ml
        CLC
        LDA     N+4
        ADC     N+6
        STA     N+4
        BCC     @nm_nc
        INC     N+5
@nm_nc: INY
        DEC     N+2
        BNE     @nm_dg
        LDA     N+3             ; apply sign
        BEQ     @nm_pu
        SEC
        LDA     #$00
        SBC     N+4
        STA     N+4
        LDA     #$00
        SBC     N+5
        STA     N+5
@nm_pu: DEX
        DEX
        LDA     N+4
        STA     $02,X
        LDA     N+5
        STA     $03,X
        LDA     #$FF
        STA     $00,X
        STA     $01,X
        STX     XSAVE
        JMP     NEXT
@nm_fail:
        DEX
        DEX
        LDA     #$00
        STA     $00,X
        STA     $01,X
        STX     XSAVE
        JMP     NEXT

COLON "LITERAL", LITERAL, F_IMMED
        .word STATE, FETCH, ZBRANCH, @lt1
        .word LIT, LIT, COMMA, COMMA
@lt1:   .word EXIT

COLON "[", LBRAC, F_IMMED
        .word LIT, 0, STATE, STORE, EXIT

COLON "]", RBRAC, 0
        .word LIT, $FFFF, STATE, STORE, EXIT

COLON "IMMEDIATE", IMMEDIATE, 0
        .word LATEST, FETCH, DUP, CFETCH, LIT, F_IMMED, ORW, SWAP, CSTORE, EXIT

COLON "SMUDGE", SMUDGE, 0
        .word LATEST, FETCH, DUP, CFETCH, LIT, F_SMUDG, XORW, SWAP, CSTORE, EXIT

COLON "CREATE", CREATE, 0
        .word BLCON, WORDW, DUP, CFETCH, ZEQ, ZBRANCH, @cr1
        .word DROP, LIT, '?', EMIT, CR, QUIT
@cr1:   .word HERE, LATEST, FETCH, OVER, DUP, CFETCH, ONEPLUS, PLUS, STORE
        .word LATEST, STORE
        .word DROP
        .word HERE, CFETCH, LIT, 3, PLUS, ALLOT
        .word LIT, DOVAR, COMMA, EXIT

COLON ":", COLONW, 0
        .word CREATE, SMUDGE, LIT, DOCOL, HERE, TWOMINUS, STORE, RBRAC, EXIT

COLON ";", SEMICOLON, F_IMMED
        .word LIT, EXIT, COMMA, SMUDGE, LBRAC, EXIT

COLON "CONSTANT", CONSTANT, 0
        .word CREATE, LIT, DOCON, HERE, TWOMINUS, STORE, COMMA, EXIT

COLON "VARIABLE", VARIABLE, 0
        .word CREATE, LIT, 0, COMMA, EXIT

COLON "IF", IFW, F_IMMED
        .word LIT, ZBRANCH, COMMA, HERE, LIT, 0, COMMA, EXIT

COLON "THEN", THENW, F_IMMED
        .word HERE, SWAP, STORE, EXIT

COLON "ELSE", ELSEW, F_IMMED
        .word LIT, BRANCH, COMMA, HERE, LIT, 0, COMMA, SWAP, HERE, SWAP, STORE, EXIT

COLON "BEGIN", BEGIN, F_IMMED
        .word HERE, EXIT

COLON "UNTIL", UNTIL, F_IMMED
        .word LIT, ZBRANCH, COMMA, COMMA, EXIT

COLON "WHILE", WHILEW, F_IMMED
        .word IFW, SWAP, EXIT

COLON "REPEAT", REPEATW, F_IMMED
        .word LIT, BRANCH, COMMA, COMMA, THENW, EXIT

COLON "DO", DOW, F_IMMED
        .word LIT, XDO, COMMA, HERE, EXIT

COLON "LOOP", LOOPW, F_IMMED
        .word LIT, XLOOP, COMMA, COMMA, EXIT

COLON "'", TICK, 0
        .word BLCON, WORDW, FIND, ZEQ, ZBRANCH, @tk1
        .word COUNT, TYPE, LIT, '?', EMIT, CR, QUIT
@tk1:   .word EXIT

COLON "N>L", NTOL, 0
        .word DUP, CFETCH, LIT, LENMASK, ANDW, PLUS, ONEPLUS, EXIT

COLON "N>C", NTOC, 0
        .word NTOL, TWOPLUS, EXIT

COLON "FORGET", FORGET, 0
        .word BLCON, WORDW, FIND, ZEQ, ZBRANCH, @fg1
        .word DROP, EXIT
@fg1:   .word LATEST, FETCH
@fg2:   .word OVER, OVER, NTOC, EQUAL, ZBRANCH, @fg3
        .word SWAP, DROP
        .word DUP, NTOL, FETCH, LATEST, STORE
        .word DP, STORE, EXIT
@fg3:   .word NTOL, FETCH, BRANCH, @fg2

COLON "WORDS", WORDS, 0
        .word CR, LATEST, FETCH
@wd1:   .word QDUP, ZBRANCH, @wd2
        .word DUP, COUNT, LIT, LENMASK, ANDW, TYPE, SPACE
        .word DUP, CFETCH, LIT, LENMASK, ANDW, PLUS, ONEPLUS, FETCH
        .word BRANCH, @wd1
@wd2:   .word CR, EXIT

COLON "(", PAREN, F_IMMED
        .word LIT, ')', WORDW, DROP, EXIT

COLON "(.Q)", XDOTQ, 0                    ; runtime: print inline counted string
        .word RFROM, DUP, CFETCH, OVER, OVER, PLUS, ONEPLUS, TOR
        .word SWAP, ONEPLUS, SWAP, TYPE, EXIT

; ." has a quote in its name, so its header is written out by hand
; (same layout as the HEADER macro: flags+length, name, link)
        .ident(.sprintf("__whdr_%u", __w_idx + 1)):
        .byte   2 | F_IMMED, ".", 34
        .addr   .ident(.sprintf("__whdr_%u", __w_idx))
__w_idx .set __w_idx + 1
DOTQ:   .word   DOCOL
        .word LIT, 34, STATE, FETCH, ZBRANCH, @dq1
        .word LIT, XDOTQ, COMMA, WORDW, DROP
        .word HERE, CFETCH, ONEPLUS, ALLOT, EXIT
@dq1:   .word WORDW, COUNT, TYPE, EXIT

COLON "HEX", HEX, 0
        .word LIT, 16, BASE, STORE, EXIT

COLON "DECIMAL", DECIMAL, 0
        .word LIT, 10, BASE, STORE, EXIT

COLON "INTERPRET", INTERPRET, 0
@in1:   .word BLCON, WORDW, DUP, CFETCH, ZEQ, ZBRANCH, @in2
        .word DROP, EXIT
@in2:   .word FIND, QDUP, ZBRANCH, @in4
        .word STATE, FETCH, ZEQ, ZBRANCH, @in3
        .word DROP, EXECUTE, BRANCH, @in1
@in3:   .word LIT, 1, EQUAL, ZBRANCH, @in3a
        .word EXECUTE, BRANCH, @in1
@in3a:  .word COMMA, BRANCH, @in1
@in4:   .word NUMBER, ZBRANCH, @in5
        .word LITERAL, BRANCH, @in1
@in5:   .word COUNT, TYPE, LIT, '?', EMIT, CR, QUIT

COLON "QUIT", QUIT, 0
        .word LIT, 0, BLK, STORE, LBRAC
@qt1:   .word RZERO, FETCH, RPSTORE
        .word QUERY, INTERPRET
        .word STATE, FETCH, ZEQ, ZBRANCH, @qt1
        .word OK_PTR, COUNT, TYPE, CR
        .word BRANCH, @qt1

CODE "RP!", RPSTORE, 0
        STX     XSAVE
        LDA     $00,X
        TAX
        TXS
        LDX     XSAVE
        INX
        INX
        STX     XSAVE
        JMP     NEXT

COLON "ABORT", ABORT, 0
        .word SZERO, FETCH, SPSTORE
        .word DECIMAL
        .word CR, BAN_PTR, COUNT, TYPE, CR
        .word QUIT

CODE "SP!", SPSTORE, 0
        LDA     $00,X
        TAX
        STX     XSAVE
        JMP     NEXT

; ============================================================================
; Cold & Warm Startup Initialization
; ============================================================================
CLD_START:
        CLD
        SEI
        LDX     #$00
@cp_u:  LDA     INIT_TABLE,X
        STA     USER_AREA,X
        INX
        CPX     #16
        BNE     @cp_u
        LDA     #10
        STA     USER_AREA+16
        LDA     #$00
        STA     USER_AREA+18
        STA     USER_AREA+19
        LDX     #$05
@cl_z:  STA     USER_AREA+20,X  ; >IN, BLK, HLD = 0
        DEX
        BPL     @cl_z

WRM_START:
        CLD
        LDX     #<R0_INIT
        TXS
        LDX     #<S0_INIT
        STX     XSAVE
        LDA     #<USER_AREA
        STA     UP
        LDA     #>USER_AREA
        STA     UP+1
        LDA     #<(ABORT+2)
        STA     IP
        LDA     #>(ABORT+2)
        STA     IP+1
        JMP     NEXT

; --- String Literals & User Variable Storage ---
BANNER: .byte   24, "APPLE-1 6502 FORTH READY"
OK_MSG: .byte   3,  " OK"

USER_AREA:
        .res    26, $00

LAST_WORD = .ident(.sprintf("__whdr_%u", __w_idx))
DICT_FREE: