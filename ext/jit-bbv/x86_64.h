/*    x86_64.h
 *
 *    Copyright (C) 2026 by cPanel Inc. and Reini Urban
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/* The x86-64 backend of the bbv jit, for the SysV ABI: the assembler,
 * and with it the instructions of the compiler in bbv.xs, e_*. See
 * there for the interface.
 */

enum { RAX, RCX, RDX, RBX, RSP, RBP, RSI, RDI,
       R8,  R9,  R10, R11, R12, R13, R14, R15 };
/* callee-saved, set by the entry thunk */
#define R_INTERP RBX            /* my_perl, or the anchor of the globals */
#define R_PAD    R14            /* PL_curpad */

enum { CC_O = 0, CC_NO, CC_B, CC_AE, CC_E, CC_NE, CC_BE, CC_A,
       CC_S, CC_NS, CC_P, CC_NP, CC_L, CC_GE, CC_LE, CC_G };

enum { ALU_ADD = 0, ALU_OR = 1, ALU_AND = 4, ALU_SUB = 5, ALU_XOR = 6,
       ALU_CMP = 7 };

/* The scratch registers, all caller-saved. They overlap with the
   registers of the arguments, which are set last before a call. */
#define R_RET   RAX             /* the result of a call and of the code */
#define R_T0    RAX
#define R_T1    RCX
#define R_T2    RDX
#define R_T3    R8
#define R_T4    R10
#define R_T5    R11
#define R_SV0   RSI
#define R_SV1   RDI
#define R_ARG0  RDI
#define R_ARG1  RSI
#define R_ARG2  RDX
#define R_ARG3  RCX

/* the conditions after e_cmp and friends, inverted by BC_NOT */
#define BC_EQ   CC_E
#define BC_NE   CC_NE
#define BC_LT   CC_L
#define BC_GE   CC_GE
#define BC_LE   CC_LE
#define BC_GT   CC_G
#define BC_LS   CC_BE           /* unsigned <= */
#define BC_NOT(cc) ((cc) ^ 1)

#define BBV_STUB_SIZE     16
#define BBV_ARENA_MAX_MB  1024  /* the rel32 of the jumps */

/* no instruction cache to flush */
#define a_flush(p, len) NOOP

/* The REX prefix: w for a 64-bit operand, reg the /r register, base the
   r/m or base register */
static void
a_rex(bbv_asm *a, const int w, const int reg, const int base)
{
    const U8 rex = 0x40 | (w ? 8 : 0) | ((reg & 8) ? 4 : 0)
                 | ((base & 8) ? 1 : 0);
    if (rex != 0x40)
        a_byte(a, rex);
}

/* modrm for [base + disp], with the /r field reg */
static void
a_mem(bbv_asm *a, const int reg, const int base, const I32 disp)
{
    const int r = reg & 7, b = base & 7;
    const int mod = (disp == 0 && b != 5) ? 0
                  : (disp >= -128 && disp <= 127) ? 1 : 2;
    a_byte(a, (U8)((mod << 6) | (r << 3) | b));
    if (b == 4)                 /* rsp, r12: a SIB byte without index */
        a_byte(a, 0x24);
    if (mod == 1)
        a_byte(a, (U8)disp);
    else if (mod == 2)
        a_i32(a, disp);
}

/* modrm for two registers */
static void
a_rr(bbv_asm *a, const int reg, const int rm)
{
    a_byte(a, (U8)(0xC0 | ((reg & 7) << 3) | (rm & 7)));
}

static void
mov_ri(bbv_asm *a, const int r, const U64 imm)
{
    if (imm <= 0xffffffffUL) {          /* mov r32, imm32 zero-extends */
        a_rex(a, 0, 0, r);
        a_byte(a, (U8)(0xB8 | (r & 7)));
        a_i32(a, (I32)(U32)imm);
    }
    else if ((I64)imm < 0 && (I64)imm >= (I64)I32_MIN) {
        a_rex(a, 1, 0, r);
        a_byte(a, 0xC7);
        a_rr(a, 0, r);
        a_i32(a, (I32)(I64)imm);
    }
    else {
        a_rex(a, 1, 0, r);
        a_byte(a, (U8)(0xB8 | (r & 7)));
        a_i64(a, imm);
    }
}

static void
mov_rr(bbv_asm *a, const int dst, const int src)
{
    a_rex(a, 1, src, dst); a_byte(a, 0x89); a_rr(a, src, dst);
}

/* r = [base + disp] */
static void
mov_rm(bbv_asm *a, const int r, const int base, const I32 disp)
{
    a_rex(a, 1, r, base); a_byte(a, 0x8B); a_mem(a, r, base, disp);
}

static void
mov_mr(bbv_asm *a, const int base, const I32 disp, const int r)
{
    a_rex(a, 1, r, base); a_byte(a, 0x89); a_mem(a, r, base, disp);
}

static void
mov32_rm(bbv_asm *a, const int r, const int base, const I32 disp)
{
    a_rex(a, 0, r, base); a_byte(a, 0x8B); a_mem(a, r, base, disp);
}

/* r = (I64)*(I32*)[base + disp] */
static void
movsxd_rm(bbv_asm *a, const int r, const int base, const I32 disp)
{
    a_rex(a, 1, r, base); a_byte(a, 0x63); a_mem(a, r, base, disp);
}

static void
mov_mi32(bbv_asm *a, const int base, const I32 disp, const U32 imm)
{
    a_rex(a, 0, 0, base); a_byte(a, 0xC7); a_mem(a, 0, base, disp);
    a_i32(a, (I32)imm);
}

static void
mov_mi8(bbv_asm *a, const int base, const I32 disp, const U8 imm)
{
    a_rex(a, 0, 0, base); a_byte(a, 0xC6); a_mem(a, 0, base, disp);
    a_byte(a, imm);
}

static void
lea(bbv_asm *a, const int r, const int base, const I32 disp)
{
    a_rex(a, 1, r, base); a_byte(a, 0x8D); a_mem(a, r, base, disp);
}

/* r = base + index * 8 */
static void
lea_idx8(bbv_asm *a, const int r, const int base, const int index)
{
    a_byte(a, (U8)(0x48 | ((r & 8) ? 4 : 0) | ((index & 8) ? 2 : 0)
                        | ((base & 8) ? 1 : 0)));
    a_byte(a, 0x8D);
    if ((base & 7) == 5) {      /* rbp, r13 need a disp */
        a_byte(a, (U8)(0x44 | ((r & 7) << 3)));
        a_byte(a, (U8)(0xC0 | ((index & 7) << 3) | (base & 7)));
        a_byte(a, 0);
    }
    else {
        a_byte(a, (U8)(0x04 | ((r & 7) << 3)));
        a_byte(a, (U8)(0xC0 | ((index & 7) << 3) | (base & 7)));
    }
}

/* dst op= src, 64-bit */
static void
alu_rr(bbv_asm *a, const int op, const int dst, const int src)
{
    a_rex(a, 1, src, dst); a_byte(a, (U8)((op << 3) | 1)); a_rr(a, src, dst);
}

/* r op= [base + disp], 64-bit */
static void
alu_rm(bbv_asm *a, const int op, const int r, const int base, const I32 disp)
{
    a_rex(a, 1, r, base); a_byte(a, (U8)((op << 3) | 3));
    a_mem(a, r, base, disp);
}

/* r op= [base + disp], 32-bit */
static void
alu32_rm(bbv_asm *a, const int op, const int r, const int base,
         const I32 disp)
{
    a_rex(a, 0, r, base); a_byte(a, (U8)((op << 3) | 3));
    a_mem(a, r, base, disp);
}

/* r op= imm, 64-bit */
static void
alu_ri(bbv_asm *a, const int op, const int r, const I32 imm)
{
    a_rex(a, 1, 0, r);
    if (imm >= -128 && imm <= 127) {
        a_byte(a, 0x83); a_rr(a, op, r); a_byte(a, (U8)imm);
    }
    else {
        a_byte(a, 0x81); a_rr(a, op, r); a_i32(a, imm);
    }
}

/* r op= imm, 32-bit */
static void
alu32_ri(bbv_asm *a, const int op, const int r, const U32 imm)
{
    a_rex(a, 0, 0, r); a_byte(a, 0x81); a_rr(a, op, r); a_i32(a, (I32)imm);
}

/* [base + disp] op= imm, of size 1, 4 or 8 bytes */
static void
alu_mi(bbv_asm *a, const int op, const int size, const int base,
       const I32 disp, const I32 imm)
{
    a_rex(a, size == 8, 0, base);
    if (size == 1) {
        a_byte(a, 0x80); a_mem(a, op, base, disp); a_byte(a, (U8)imm);
    }
    else if (imm >= -128 && imm <= 127) {
        a_byte(a, 0x83); a_mem(a, op, base, disp); a_byte(a, (U8)imm);
    }
    else {
        a_byte(a, 0x81); a_mem(a, op, base, disp); a_i32(a, imm);
    }
}

static void
imul_rr(bbv_asm *a, const int dst, const int src)
{
    a_rex(a, 1, dst, src); a_byte(a, 0x0F); a_byte(a, 0xAF);
    a_rr(a, dst, src);
}

static void
imul_rri(bbv_asm *a, const int dst, const int src, const I32 imm)
{
    a_rex(a, 1, dst, src); a_byte(a, 0x69); a_rr(a, dst, src);
    a_i32(a, imm);
}

static void
cmov(bbv_asm *a, const int cc, const int dst, const int src)
{
    a_rex(a, 1, dst, src); a_byte(a, 0x0F); a_byte(a, (U8)(0x40 | cc));
    a_rr(a, dst, src);
}

static void
push_r(bbv_asm *a, const int r)
{
    if (r & 8) a_byte(a, 0x41);
    a_byte(a, (U8)(0x50 | (r & 7)));
}

static void
pop_r(bbv_asm *a, const int r)
{
    if (r & 8) a_byte(a, 0x41);
    a_byte(a, (U8)(0x58 | (r & 7)));
}

static void
call_r(bbv_asm *a, const int r)
{
    if (r & 8) a_byte(a, 0x41);
    a_byte(a, 0xFF); a_rr(a, 2, r);
}

static void
jmp_r(bbv_asm *a, const int r)
{
    if (r & 8) a_byte(a, 0x41);
    a_byte(a, 0xFF); a_rr(a, 4, r);
}

static void
call_m(bbv_asm *a, const int base, const I32 disp)
{
    a_rex(a, 0, 0, base); a_byte(a, 0xFF); a_mem(a, 2, base, disp);
}

static void
jmp_m(bbv_asm *a, const int base, const I32 disp)
{
    a_rex(a, 0, 0, base); a_byte(a, 0xFF); a_mem(a, 4, base, disp);
}

/* SSE2, with xmm0 to xmm7 */
static void
movsd_xm(bbv_asm *a, const int x, const int base, const I32 disp)
{
    a_byte(a, 0xF2); a_rex(a, 0, 0, base); a_byte(a, 0x0F); a_byte(a, 0x10);
    a_mem(a, x, base, disp);
}

static void
movsd_mx(bbv_asm *a, const int base, const I32 disp, const int x)
{
    a_byte(a, 0xF2); a_rex(a, 0, 0, base); a_byte(a, 0x0F); a_byte(a, 0x11);
    a_mem(a, x, base, disp);
}

#define SSE_MOV  0x10
#define SSE_SQRT 0x51
#define SSE_ADD  0x58
#define SSE_MUL  0x59
#define SSE_SUB  0x5C
#define SSE_DIV  0x5E

static void
sse_rr(bbv_asm *a, const int op, const int x1, const int x2)
{
    a_byte(a, 0xF2); a_byte(a, 0x0F); a_byte(a, (U8)op); a_rr(a, x1, x2);
}

static void
cvttsd2si(bbv_asm *a, const int r, const int x)
{
    a_byte(a, 0xF2); a_rex(a, 1, r, 0); a_byte(a, 0x0F); a_byte(a, 0x2C);
    a_rr(a, r, x);
}

static void
cvtsi2sd(bbv_asm *a, const int x, const int r)
{
    a_byte(a, 0xF2); a_rex(a, 1, 0, r); a_byte(a, 0x0F); a_byte(a, 0x2A);
    a_rr(a, x, r);
}

static void
ucomisd(bbv_asm *a, const int x1, const int x2)
{
    a_byte(a, 0x66); a_byte(a, 0x0F); a_byte(a, 0x2E); a_rr(a, x1, x2);
}

/* neg (3) or not (2) r */
static void
unary_r(bbv_asm *a, const int op, const int r)
{
    a_rex(a, 1, 0, r); a_byte(a, 0xF7); a_rr(a, op, r);
}

/* shl (4) or shr (5) r, imm */
static void
shift_ri(bbv_asm *a, const int op, const int r, const int n)
{
    a_rex(a, 1, 0, r); a_byte(a, 0xC1); a_rr(a, op, r); a_byte(a, (U8)n);
}

/* movq xmm, r64 */
static void
movq_xr(bbv_asm *a, const int x, const int r)
{
    a_byte(a, 0x66); a_rex(a, 1, x, r); a_byte(a, 0x0F); a_byte(a, 0x6E);
    a_rr(a, x, r);
}

/* movq r64, xmm */
static void
movq_rx(bbv_asm *a, const int r, const int x)
{
    a_byte(a, 0x66); a_rex(a, 1, x, r); a_byte(a, 0x0F); a_byte(a, 0x7E);
    a_rr(a, x, r);
}

/* the rel32 to a local label, see a_resolve */
static void
jmp_lab(bbv_asm *a, const U32 lab)
{
    a_byte(a, 0xE9); a_fixup(a, lab); a_i32(a, 0);
}

static void
jcc_lab(bbv_asm *a, const int cc, const U32 lab)
{
    a_byte(a, 0x0F); a_byte(a, (U8)(0x80 | cc)); a_fixup(a, lab);
    a_i32(a, 0);
}

/* A jump which is patched while other threads run it: its rel32 is
   aligned, so that the store is atomic. Returns the position of the
   rel32. */
static U32
jmp_patch(bbv_asm *a)
{
    U32 pos;
    while ((a->len + 1) & 3)
        a_byte(a, 0x90);
    a_byte(a, 0xE9);
    pos = a->len;
    a_i32(a, 0);
    return pos;
}

static U32
jcc_patch(bbv_asm *a, const int cc)
{
    U32 pos;
    while ((a->len + 2) & 3)
        a_byte(a, 0x90);
    a_byte(a, 0x0F); a_byte(a, (U8)(0x80 | cc));
    pos = a->len;
    a_i32(a, 0);
    return pos;
}

/* a short forward jump, bound by a_short_bind */
static U32
jcc_short(bbv_asm *a, const int cc)
{
    a_byte(a, (U8)(0x70 | cc));
    a_byte(a, 0);
    return a->len;
}

static void
a_short_bind(bbv_asm *a, const U32 from)
{
    assert(a->len - from < 128);
    a->buf[from - 1] = (U8)(a->len - from);
}


/* ------------------------------------------------------------------ */
/* The instructions of the compiler, see bbv.xs */

#define F0 0
#define F1 1
#define F2 2

#define e_li(a, r, imm)                 mov_ri(a, r, imm)
#define e_mov(a, d, s)                  mov_rr(a, d, s)
#define e_ld(a, r, base, disp)          mov_rm(a, r, base, disp)
#define e_st(a, base, disp, r)          mov_mr(a, base, disp, r)
#define e_ld32(a, r, base, disp)        mov32_rm(a, r, base, disp)
#define e_ld32s(a, r, base, disp)       movsxd_rm(a, r, base, disp)
#define e_st32i(a, base, disp, imm)     mov_mi32(a, base, disp, imm)
#define e_st8i(a, base, disp, imm)      mov_mi8(a, base, disp, imm)
#define e_lea(a, r, base, disp)         lea(a, r, base, disp)
#define e_lea8(a, r, base, index)       lea_idx8(a, r, base, index)
#define e_add_m(a, r, base, disp)       alu_rm(a, ALU_ADD, r, base, disp)
#define e_mul_ri(a, d, s, imm)          imul_rri(a, d, s, imm)
#define e_or32i_m(a, base, disp, imm) \
    alu_mi(a, ALU_OR, 4, base, disp, (I32)(imm))
#define e_cmp(a, r1, r2)                alu_rr(a, ALU_CMP, r1, r2)
#define e_cmp_m(a, r, base, disp)       alu_rm(a, ALU_CMP, r, base, disp)
#define e_cmp32_m(a, r, base, disp)     alu32_rm(a, ALU_CMP, r, base, disp)
#define e_cmp32i(a, r, imm)             alu32_ri(a, ALU_CMP, r, imm)
#define e_cmpz_m(a, size, base, disp) \
    alu_mi(a, ALU_CMP, size, base, disp, 0)
#define e_and32i(a, r, imm)             alu32_ri(a, ALU_AND, r, imm)
#define e_cmov(a, cc, d, s)             cmov(a, cc, d, s)
#define e_fld(a, f, base, disp)         movsd_xm(a, f, base, disp)
#define e_fst(a, base, disp, f)         movsd_mx(a, base, disp, f)
#define e_jmp(a, lab)                   jmp_lab(a, lab)
#define e_jcc(a, cc, lab)               jcc_lab(a, cc, lab)
#define e_jcc_fwd(a, cc)                jcc_short(a, cc)
#define e_bind_fwd(a, from)             a_short_bind(a, from)
#define e_jmp_patch(a)                  jmp_patch(a)
#define e_jcc_patch(a, cc)              jcc_patch(a, cc)
#define e_call_m(a, base, disp)         call_m(a, base, disp)
#define e_jmp_m(a, base, disp)          jmp_m(a, base, disp)
#define e_ret(a)                        a_byte(a, 0xC3)

static void
e_arith(bbv_asm *a, const int optype, const int d, const int s, const U32 lab)
{
    switch (optype) {
    case OP_ADD:      alu_rr(a, ALU_ADD, d, s); break;
    case OP_SUBTRACT: alu_rr(a, ALU_SUB, d, s); break;
    default:          imul_rr(a, d, s);
    }
    jcc_lab(a, CC_O, lab);
}

static void
e_incdec(bbv_asm *a, const int r, const bool inc, const U32 lab)
{
    alu_ri(a, inc ? ALU_ADD : ALU_SUB, r, 1);
    jcc_lab(a, CC_O, lab);
}

static void
e_farith(bbv_asm *a, const int optype, const int f1, const int f2)
{
    sse_rr(a, optype == OP_ADD ? SSE_ADD
            : optype == OP_SUBTRACT ? SSE_SUB
            : optype == OP_DIVIDE ? SSE_DIV : SSE_MUL, f1, f2);
}

#define e_fsqrt(a, f)                   sse_rr(a, SSE_SQRT, f, f)
#define e_fmov_g(a, f, r)               movq_xr(a, f, r)
#define e_gmov_f(a, r, f)               movq_rx(a, r, f)
#define e_xor(a, d, s)                  alu_rr(a, ALU_XOR, d, s)
#define e_neg(a, r)                     unary_r(a, 3, r)
#define e_not(a, r)                     unary_r(a, 2, r)
#define e_shl_i(a, r, n)                shift_ri(a, 4, r, n)
#define e_shr_i(a, r, n)                shift_ri(a, 5, r, n)

/* without the overflow */
static void
e_arith_w(bbv_asm *a, const int optype, const int d, const int s)
{
    switch (optype) {
    case OP_ADD:      alu_rr(a, ALU_ADD, d, s); break;
    case OP_SUBTRACT: alu_rr(a, ALU_SUB, d, s); break;
    default:          imul_rr(a, d, s);
    }
}

/* R_T0 = R_T0 / s, or R_T0 % s with rem, signed as in C. s is not R_T0
   nor R_T2, which is clobbered: cqo; idiv s */
static void
e_divrem(bbv_asm *a, const bool rem, const int s)
{
    assert(s != RAX && s != RDX);
    a_byte(a, 0x48); a_byte(a, 0x99);
    a_rex(a, 1, 0, s); a_byte(a, 0xF7); a_rr(a, 7, s);
    if (rem)
        mov_rr(a, RAX, RDX);
}

/* r = f1 op f2 ? 1 : 0, with optype OP_LT, ... OP_NE, false for a NaN
   but with OP_NE. Clobbers F2: cmpsd of the predicates eq, lt, le and
   neq, with the operands swapped for gt and ge. */
static void
e_fcmp_set(bbv_asm *a, const int optype, const int r, const int f1,
           const int f2)
{
    const bool swap = optype == OP_GT || optype == OP_GE;
    const U8 pred = optype == OP_EQ ? 0 : optype == OP_NE ? 4
                  : (optype == OP_LT || optype == OP_GT) ? 1 : 2;
    sse_rr(a, SSE_MOV, F2, swap ? f2 : f1);
    sse_rr(a, 0xC2, F2, swap ? f1 : f2);
    a_byte(a, pred);
    movq_rx(a, r, F2);
    alu32_ri(a, ALU_AND, r, 1);
}

/* as lossless_NV_to_IV: back from the truncated integer it is another
   number, or it is a NaN */
static void
e_fnotint(bbv_asm *a, const int f, const U32 lab)
{
    cvttsd2si(a, RAX, f);
    cvtsi2sd(a, F2, RAX);
    ucomisd(a, F2, f);
    jcc_lab(a, CC_NE, lab);
    jcc_lab(a, CC_P, lab);
}

static void
e_call(bbv_asm *a, const U64 addr)
{
    mov_ri(a, RAX, addr);
    call_r(a, RAX);
}

static void
e_jmp_abs(bbv_asm *a, const U64 addr)
{
    mov_ri(a, RAX, addr);
    jmp_r(a, RAX);
}

/* The frame of the jitted code. With r15 the stack is aligned for the
   calls. */
static void
e_enter(bbv_asm *a)
{
    push_r(a, R_INTERP);
    push_r(a, R_PAD);
    push_r(a, R15);
}

static void
e_leave(bbv_asm *a)
{
    pop_r(a, R15);
    pop_r(a, R_PAD);
    pop_r(a, R_INTERP);
}

static void
a_resolve(bbv_asm *a)
{
    U32 i;
    for (i = 0; i < a->nfix; i++) {
        const U32 pos = a->fix[i].pos;
        const I32 rel = (I32)(a->lab[a->fix[i].lab] - (pos + 4));
        assert(a->lab[a->fix[i].lab] != BBV_NOLAB);
        memcpy(a->buf + pos, &rel, 4);
    }
}

/* jmp is the rel32 of a jump: aligned, so the store is atomic for the
   threads running it */
static void
a_patch(U8 *jmp, const U8 *code)
{
    *(I32*)jmp = (I32)(code - (jmp + 4));
}

static void
a_stub(U8 *p, const void *br, const U8 *tramp)
{
    const U64 v = PTR2UV(br);
    I32 rel;
    int i;
    *p++ = 0x48; *p++ = 0xBF;           /* mov rdi, br */
    for (i = 0; i < 8; i++)
        *p++ = (U8)(v >> (8 * i));
    *p++ = 0xE9;                        /* jmp tramp */
    rel = (I32)(tramp - (p + 4));
    memcpy(p, &rel, 4);
}

/* rdi = the branch. The frame is aligned as in a version. */
static void
a_tramp(bbv_asm *a, const U64 hit, const I32 off_op)
{
    U32 fail;
    push_r(a, RDI);
    push_r(a, RDI);
    mov_rr(a, RSI, R_INTERP);
    mov_ri(a, RAX, hit);
    call_r(a, RAX);
    pop_r(a, RDI);
    pop_r(a, RDI);
    a_rex(a, 1, RAX, RAX); a_byte(a, 0x85); a_rr(a, RAX, RAX);
    fail = jcc_short(a, CC_E);
    jmp_r(a, RAX);
    a_short_bind(a, fail);
    /* no memory: the op is interpreted */
    mov_rm(a, RAX, RDI, off_op);
    e_leave(a);
    a_byte(a, 0xC3);
}
