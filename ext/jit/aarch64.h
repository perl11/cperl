/*    aarch64.h
 *
 *    Copyright (C) 2026 by cPanel Inc. and Reini Urban
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/* The arm64 backend of the bbv jit, for the AAPCS64 on linux,
 * little-endian: the assembler, and with it the instructions of the
 * compiler in jit.xs, e_*. See there for the interface.
 */

/* x0 to x30, 31 is the zero register or sp */
#define A64_ZR   31
#define A64_SP   31
/* the temporaries of the instructions here, never used by the compiler:
   the intra-procedure-call registers, with which br may enter a
   function with branch target identification */
#define R_IP0    16
#define R_IP1    17
/* callee-saved, set by the entry thunk */
#define R_INTERP 19             /* my_perl, or the anchor of the globals */
#define R_PAD    20             /* PL_curpad */
/* The scratch registers, all caller-saved */
#define R_RET    0              /* the result of a call and of the code */
#define R_ARG0   0
#define R_ARG1   1
#define R_ARG2   2
#define R_ARG3   3
#define R_T0     9
#define R_T1     10
#define R_T2     11
#define R_T3     12
#define R_T4     13
#define R_T5     14
#define R_SV0    15
#define R_SV1    8
/* d0 to d2 */
#define F0       0
#define F1       1
#define F2       2

enum { A64_EQ = 0, A64_NE, A64_HS, A64_LO, A64_MI, A64_PL, A64_VS, A64_VC,
       A64_HI, A64_LS, A64_GE, A64_LT, A64_GT, A64_LE };

/* the conditions after e_cmp and friends, inverted by BC_NOT */
#define BC_EQ   A64_EQ
#define BC_NE   A64_NE
#define BC_LT   A64_LT
#define BC_GE   A64_GE
#define BC_LE   A64_LE
#define BC_GT   A64_GT
#define BC_LS   A64_LS          /* unsigned <= */
#define BC_NOT(cc) ((cc) ^ 1)

#define BBV_STUB_SIZE     16
#define BBV_ARENA_MAX_MB  128   /* the imm26 of b */

/* the instruction cache of the written code */
#define a_flush(p, len) \
    __builtin___clear_cache((char*)(p), (char*)(p) + (len))

/* an instruction, little-endian */
#define a_w(a, w) a_i32(a, (I32)(U32)(w))

static U32
a64_get(const U8 *p)
{
    return (U32)p[0] | ((U32)p[1] << 8) | ((U32)p[2] << 16)
         | ((U32)p[3] << 24);
}

static void
a64_set(U8 *p, const U32 w)
{
    p[0] = (U8)w;
    p[1] = (U8)(w >> 8);
    p[2] = (U8)(w >> 16);
    p[3] = (U8)(w >> 24);
}

/* rd = v, with movz or movn and a movk for each other halfword */
static void
a64_li(bbv_asm *a, const int rd, const U64 v)
{
    int i, zeros = 0, ones = 0;
    bool first = TRUE;
    for (i = 0; i < 4; i++) {
        const U32 hw = (U32)(v >> (16 * i)) & 0xffff;
        if (hw == 0)
            zeros++;
        else if (hw == 0xffff)
            ones++;
    }
    if (ones > zeros) {
        for (i = 0; i < 4; i++) {
            const U32 hw = (U32)(v >> (16 * i)) & 0xffff;
            if (hw == 0xffff)
                continue;
            if (first)          /* movn */
                a_w(a, 0x92800000 | ((U32)i << 21)
                       | ((~hw & 0xffff) << 5) | rd);
            else                /* movk */
                a_w(a, 0xF2800000 | ((U32)i << 21) | (hw << 5) | rd);
            first = FALSE;
        }
        if (first)              /* -1 */
            a_w(a, 0x92800000 | rd);
    }
    else {
        for (i = 0; i < 4; i++) {
            const U32 hw = (U32)(v >> (16 * i)) & 0xffff;
            if (hw == 0)
                continue;
            if (first)          /* movz */
                a_w(a, 0xD2800000 | ((U32)i << 21) | (hw << 5) | rd);
            else
                a_w(a, 0xF2800000 | ((U32)i << 21) | (hw << 5) | rd);
            first = FALSE;
        }
        if (first)              /* 0 */
            a_w(a, 0xD2800000 | rd);
    }
}

/* The loads and stores: with the scaled unsigned offset, the unscaled
   signed one, or the offset in a register */
enum { M_LDX, M_STX, M_LDW, M_STW, M_LDSW, M_STB, M_LDD, M_STD };

static const struct {
    U32 scaled, unscaled, regoff;
    U8 shift;
    bool store;
} a64_mops[] = {
    { 0xF9400000, 0xF8400000, 0xF8606800, 3, FALSE },   /* ldr x */
    { 0xF9000000, 0xF8000000, 0xF8206800, 3, TRUE  },   /* str x */
    { 0xB9400000, 0xB8400000, 0xB8606800, 2, FALSE },   /* ldr w */
    { 0xB9000000, 0xB8000000, 0xB8206800, 2, TRUE  },   /* str w */
    { 0xB9800000, 0xB8800000, 0xB8A06800, 2, FALSE },   /* ldrsw */
    { 0x39000000, 0x38000000, 0x38206800, 0, TRUE  },   /* strb */
    { 0xFD400000, 0xFC400000, 0xFC606800, 3, FALSE },   /* ldr d */
    { 0xFD000000, 0xFC000000, 0xFC206800, 3, TRUE  }    /* str d */
};

/* is base + disp encoded without a temporary? */
static bool
a64_mem_direct(const int op, const I32 disp)
{
    const int sh = a64_mops[op].shift;
    return (disp >= 0 && !(disp & ((1 << sh) - 1)) && (disp >> sh) < 4096)
        || (disp >= -256 && disp <= 255);
}

/* The op with rt at base + disp. An offset which is not encoded is in
   x16: so a store of x16 needs a direct one. */
static void
a64_mem(bbv_asm *a, const int op, const int rt, const int base,
        const I32 disp)
{
    const int sh = a64_mops[op].shift;
    assert(base != R_IP0 && base != A64_SP);
    if (disp >= 0 && !(disp & ((1 << sh) - 1)) && (disp >> sh) < 4096)
        a_w(a, a64_mops[op].scaled | ((U32)(disp >> sh) << 10)
               | ((U32)base << 5) | rt);
    else if (disp >= -256 && disp <= 255)
        a_w(a, a64_mops[op].unscaled | (((U32)disp & 0x1ff) << 12)
               | ((U32)base << 5) | rt);
    else {
        /* fp registers are numbered as the others: no store of d16 */
        assert(!(a64_mops[op].store && rt == R_IP0));
        a64_li(a, R_IP0, (U64)(I64)disp);
        a_w(a, a64_mops[op].regoff | ((U32)R_IP0 << 16) | ((U32)base << 5)
               | rt);
    }
}

/* b.cc to a local label, its imm19 is set by a_resolve */
static void
a64_bcc(bbv_asm *a, const int cc, const U32 lab)
{
    a_fixup(a, lab);
    a_w(a, 0x54000000 | cc);
}

/* ------------------------------------------------------------------ */
/* The instructions of the compiler, see jit.xs */

#define e_li(a, r, imm)                 a64_li(a, r, imm)
#define e_ld(a, r, base, disp)          a64_mem(a, M_LDX, r, base, disp)
#define e_st(a, base, disp, r)          a64_mem(a, M_STX, r, base, disp)
#define e_ld32(a, r, base, disp)        a64_mem(a, M_LDW, r, base, disp)
#define e_ld32s(a, r, base, disp)       a64_mem(a, M_LDSW, r, base, disp)
#define e_fld(a, f, base, disp)         a64_mem(a, M_LDD, f, base, disp)
#define e_fst(a, base, disp, f)         a64_mem(a, M_STD, f, base, disp)
#define e_jcc(a, cc, lab)               a64_bcc(a, cc, lab)
#define e_ret(a)                        a_w(a, 0xD65F03C0)

/* mov d, s */
static void
e_mov(bbv_asm *a, const int d, const int s)
{
    a_w(a, 0xAA0003E0 | ((U32)s << 16) | d);
}

static void
e_st32i(bbv_asm *a, const int base, const I32 disp, const U32 imm)
{
    a64_li(a, R_IP1, imm);
    a64_mem(a, M_STW, R_IP1, base, disp);
}

static void
e_st8i(bbv_asm *a, const int base, const I32 disp, const U8 imm)
{
    if (imm) {
        a64_li(a, R_IP1, imm);
        a64_mem(a, M_STB, R_IP1, base, disp);
    }
    else                        /* strb wzr */
        a64_mem(a, M_STB, A64_ZR, base, disp);
}

/* r = base + disp: add, sub or add of x16 */
static void
e_lea(bbv_asm *a, const int r, const int base, const I32 disp)
{
    if (disp >= 0 && disp < 4096)
        a_w(a, 0x91000000 | ((U32)disp << 10) | ((U32)base << 5) | r);
    else if (disp < 0 && disp > -4096)
        a_w(a, 0xD1000000 | ((U32)-disp << 10) | ((U32)base << 5) | r);
    else {
        a64_li(a, R_IP0, (U64)(I64)disp);
        a_w(a, 0x8B000000 | ((U32)R_IP0 << 16) | ((U32)base << 5) | r);
    }
}

/* add r, base, index, lsl #3 */
static void
e_lea8(bbv_asm *a, const int r, const int base, const int index)
{
    a_w(a, 0x8B000000 | ((U32)index << 16) | (3 << 10) | ((U32)base << 5)
           | r);
}

static void
e_add_m(bbv_asm *a, const int r, const int base, const I32 disp)
{
    a64_mem(a, M_LDX, R_IP0, base, disp);
    a_w(a, 0x8B000000 | ((U32)R_IP0 << 16) | ((U32)r << 5) | r);
}

/* mul d, s, x16 */
static void
e_mul_ri(bbv_asm *a, const int d, const int s, const I32 imm)
{
    a64_li(a, R_IP0, (U64)(I64)imm);
    a_w(a, 0x9B007C00 | ((U32)R_IP0 << 16) | ((U32)s << 5) | d);
}

/* orr w16, w16, w17 */
static void
e_or32i_m(bbv_asm *a, const int base, const I32 disp, const U32 imm)
{
    assert(a64_mem_direct(M_STW, disp));
    a64_mem(a, M_LDW, R_IP0, base, disp);
    a64_li(a, R_IP1, imm);
    a_w(a, 0x2A000000 | ((U32)R_IP1 << 16) | ((U32)R_IP0 << 5) | R_IP0);
    a64_mem(a, M_STW, R_IP0, base, disp);
}

/* adds, subs: with the overflow flag. mul: the high 64 bits are not the
   sign of the low ones. */
static void
e_arith(bbv_asm *a, const int optype, const int d, const int s, const U32 lab)
{
    switch (optype) {
    case OP_ADD:
        a_w(a, 0xAB000000 | ((U32)s << 16) | ((U32)d << 5) | d);
        a64_bcc(a, A64_VS, lab);
        break;
    case OP_SUBTRACT:
        a_w(a, 0xEB000000 | ((U32)s << 16) | ((U32)d << 5) | d);
        a64_bcc(a, A64_VS, lab);
        break;
    default:
        /* smulh x16, d, s; mul d, d, s; cmp x16, d, asr #63 */
        a_w(a, 0x9B407C00 | ((U32)s << 16) | ((U32)d << 5) | R_IP0);
        a_w(a, 0x9B007C00 | ((U32)s << 16) | ((U32)d << 5) | d);
        a_w(a, 0xEB800000 | ((U32)d << 16) | (63 << 10)
               | ((U32)R_IP0 << 5) | A64_ZR);
        a64_bcc(a, A64_NE, lab);
    }
}

/* adds or subs r, r, #1 */
static void
e_incdec(bbv_asm *a, const int r, const bool inc, const U32 lab)
{
    a_w(a, (inc ? 0xB1000400 : 0xF1000400) | ((U32)r << 5) | r);
    a64_bcc(a, A64_VS, lab);
}

/* cmp r1, r2 */
static void
e_cmp(bbv_asm *a, const int r1, const int r2)
{
    a_w(a, 0xEB00001F | ((U32)r2 << 16) | ((U32)r1 << 5));
}

static void
e_cmp_m(bbv_asm *a, const int r, const int base, const I32 disp)
{
    a64_mem(a, M_LDX, R_IP0, base, disp);
    e_cmp(a, r, R_IP0);
}

/* cmp w, w16 */
static void
e_cmp32_m(bbv_asm *a, const int r, const int base, const I32 disp)
{
    a64_mem(a, M_LDW, R_IP0, base, disp);
    a_w(a, 0x6B00001F | ((U32)R_IP0 << 16) | ((U32)r << 5));
}

static void
e_cmp32i(bbv_asm *a, const int r, const U32 imm)
{
    if (imm < 4096)             /* cmp w, #imm */
        a_w(a, 0x7100001F | (imm << 10) | ((U32)r << 5));
    else {
        a64_li(a, R_IP0, imm);
        a_w(a, 0x6B00001F | ((U32)R_IP0 << 16) | ((U32)r << 5));
    }
}

/* cmp x16, #0 */
static void
e_cmpz_m(bbv_asm *a, const int size, const int base, const I32 disp)
{
    a64_mem(a, size == 8 ? M_LDX : M_LDW, R_IP0, base, disp);
    a_w(a, 0xF100001F | ((U32)R_IP0 << 5));
}

/* ands w, w, w16 */
static void
e_and32i(bbv_asm *a, const int r, const U32 imm)
{
    a64_li(a, R_IP0, imm);
    a_w(a, 0x6A000000 | ((U32)R_IP0 << 16) | ((U32)r << 5) | r);
}

/* csel d, s, d, cc */
static void
e_cmov(bbv_asm *a, const int cc, const int d, const int s)
{
    a_w(a, 0x9A800000 | ((U32)d << 16) | ((U32)cc << 12) | ((U32)s << 5)
           | d);
}

/* fadd, fsub, fdiv, fmul */
static void
e_farith(bbv_asm *a, const int optype, const int f1, const int f2)
{
    a_w(a, (optype == OP_ADD ? 0x1E602800
            : optype == OP_SUBTRACT ? 0x1E603800
            : optype == OP_DIVIDE ? 0x1E601800 : 0x1E600800)
           | ((U32)f2 << 16) | ((U32)f1 << 5) | f1);
}

/* fsqrt d, d */
#define e_fsqrt(a, f)     a_w(a, 0x1E61C000 | ((U32)(f) << 5) | (f))
/* fmov d, x and fmov x, d */
#define e_fmov_g(a, f, r) a_w(a, 0x9E670000 | ((U32)(r) << 5) | (f))
#define e_gmov_f(a, r, f) a_w(a, 0x9E660000 | ((U32)(f) << 5) | (r))
/* eor d, d, s */
#define e_xor(a, d, s) \
    a_w(a, 0xCA000000 | ((U32)(s) << 16) | ((U32)(d) << 5) | (d))
/* neg r, r and mvn r, r */
#define e_neg(a, r)       a_w(a, 0xCB0003E0 | ((U32)(r) << 16) | (r))
#define e_not(a, r)       a_w(a, 0xAA2003E0 | ((U32)(r) << 16) | (r))
/* lsl and lsr r, r, #n with 0 < n < 64 */
#define e_shl_i(a, r, n) \
    a_w(a, 0xD3400000 | ((U32)((64 - (n)) & 63) << 16) \
           | ((U32)(63 - (n)) << 10) | ((U32)(r) << 5) | (r))
#define e_shr_i(a, r, n) \
    a_w(a, 0xD340FC00 | ((U32)(n) << 16) | ((U32)(r) << 5) | (r))

/* add, sub, mul without the overflow */
static void
e_arith_w(bbv_asm *a, const int optype, const int d, const int s)
{
    a_w(a, (optype == OP_ADD ? 0x8B000000
            : optype == OP_SUBTRACT ? 0xCB000000 : 0x9B007C00)
           | ((U32)s << 16) | ((U32)d << 5) | d);
}

/* R_T0 = R_T0 / s, or R_T0 % s with rem, signed as in C: sdiv x16, x9,
   s, and msub x9, x16, s, x9 */
static void
e_divrem(bbv_asm *a, const bool rem, const int s)
{
    a_w(a, 0x9AC00C00 | ((U32)s << 16) | ((U32)R_T0 << 5) | R_IP0);
    if (rem)
        a_w(a, 0x9B008000 | ((U32)s << 16) | ((U32)R_T0 << 10)
               | ((U32)R_IP0 << 5) | R_T0);
    else
        e_mov(a, R_T0, R_IP0);
}

/* r = f1 op f2 ? 1 : 0, with optype OP_LT, ... OP_NE, false for a NaN
   but with OP_NE: fcmp f1, f2 and cset r */
static void
e_fcmp_set(bbv_asm *a, const int optype, const int r, const int f1,
           const int f2)
{
    const U32 cc = optype == OP_LT ? A64_MI : optype == OP_LE ? A64_LS
                 : optype == OP_GT ? A64_GT : optype == OP_GE ? A64_GE
                 : optype == OP_EQ ? A64_EQ : A64_NE;
    a_w(a, 0x1E602000 | ((U32)f2 << 16) | ((U32)f1 << 5));
    a_w(a, 0x9A9F07E0 | ((cc ^ 1) << 12) | r);
}

/* As lossless_NV_to_IV: back from the truncated integer it is another
   number, or it is a NaN. fcvtzs saturates, and an unordered fcmp is
   not equal. */
static void
e_fnotint(bbv_asm *a, const int f, const U32 lab)
{
    a_w(a, 0x9E780000 | ((U32)f << 5) | R_T0);          /* fcvtzs x, d */
    a_w(a, 0x9E620000 | ((U32)R_T0 << 5) | F2);         /* scvtf d2, x */
    a_w(a, 0x1E602000 | ((U32)f << 16) | ((U32)F2 << 5)); /* fcmp d2, d */
    a64_bcc(a, A64_NE, lab);
}

/* b to a local label, its imm26 is set by a_resolve */
static void
e_jmp(bbv_asm *a, const U32 lab)
{
    a_fixup(a, lab);
    a_w(a, 0x14000000);
}

/* a short forward b.cc, its imm19 is set by e_bind_fwd */
static U32
e_jcc_fwd(bbv_asm *a, const int cc)
{
    const U32 pos = a->len;
    a_w(a, 0x54000000 | cc);
    return pos;
}

static void
e_bind_fwd(bbv_asm *a, const U32 from)
{
    const U32 d = (a->len - from) >> 2;
    assert(d < (1 << 18));
    a64_set(a->buf + from, a64_get(a->buf + from) | (d << 5));
}

/* A b which is patched while other threads run it: one aligned word.
   Returns its position. */
static U32
e_jmp_patch(bbv_asm *a)
{
    const U32 pos = a->len;
    a_w(a, 0x14000000);
    return pos;
}

/* The imm19 of b.cc does not reach all code: the inverted one over the
   patched b */
static U32
e_jcc_patch(bbv_asm *a, const int cc)
{
    a_w(a, 0x54000000 | (2 << 5) | BC_NOT(cc));
    return e_jmp_patch(a);
}

/* blr x16 */
static void
e_call(bbv_asm *a, const U64 addr)
{
    a64_li(a, R_IP0, addr);
    a_w(a, 0xD63F0000 | ((U32)R_IP0 << 5));
}

static void
e_call_m(bbv_asm *a, const int base, const I32 disp)
{
    a64_mem(a, M_LDX, R_IP0, base, disp);
    a_w(a, 0xD63F0000 | ((U32)R_IP0 << 5));
}

/* br x16 */
static void
e_jmp_abs(bbv_asm *a, const U64 addr)
{
    a64_li(a, R_IP0, addr);
    a_w(a, 0xD61F0000 | ((U32)R_IP0 << 5));
}

static void
e_jmp_m(bbv_asm *a, const int base, const I32 disp)
{
    a64_mem(a, M_LDX, R_IP0, base, disp);
    a_w(a, 0xD61F0000 | ((U32)R_IP0 << 5));
}

/* The frame of the jitted code, with the frame record for the
   unwinders */
static void
e_enter(bbv_asm *a)
{
    a_w(a, 0xA9BE7BFD);         /* stp x29, x30, [sp, #-32]! */
    a_w(a, 0x910003FD);         /* mov x29, sp */
    a_w(a, 0xA90153F3);         /* stp x19, x20, [sp, #16] */
}

static void
e_leave(bbv_asm *a)
{
    a_w(a, 0xA94153F3);         /* ldp x19, x20, [sp, #16] */
    a_w(a, 0xA8C27BFD);         /* ldp x29, x30, [sp], #32 */
}

static void
a_resolve(bbv_asm *a)
{
    U32 i;
    for (i = 0; i < a->nfix; i++) {
        U8 * const p = a->buf + a->fix[i].pos;
        const I32 d = ((I32)a->lab[a->fix[i].lab] - (I32)a->fix[i].pos) / 4;
        const U32 w = a64_get(p);
        assert(a->lab[a->fix[i].lab] != BBV_NOLAB);
        if ((w & 0xFC000000) == 0x14000000)
            a64_set(p, w | ((U32)d & 0x03ffffff));
        else {
            assert(d >= -(1 << 18) && d < (1 << 18));
            a64_set(p, w | (((U32)d & 0x7ffff) << 5));
        }
    }
}

/* jmp is a b: one aligned word, so the store is atomic for the threads
   running it, which run the old or the new jump */
static void
a_patch(U8 *jmp, const U8 *code)
{
    const IV d = (code - jmp) / 4;
    assert(d >= -(1 << 25) && d < (1 << 25));
    *(U32*)jmp = 0x14000000 | ((U32)d & 0x03ffffff);
}

static void
a_stub(U8 *p, const void *br, const U8 *tramp)
{
    const IV d = (tramp - (p + 4)) / 4;
    a64_set(p, 0x58000040);                             /* ldr x0, .+8 */
    a64_set(p + 4, 0x14000000 | ((U32)d & 0x03ffffff)); /* b tramp */
    memcpy(p + 8, &br, 8);
}

/* x0 = the branch, kept on the stack */
static void
a_tramp(bbv_asm *a, const U64 hit, const I32 off_op)
{
    a_w(a, 0xF81F0FE0);         /* str x0, [sp, #-16]! */
    e_mov(a, R_ARG1, R_INTERP);
    e_call(a, hit);
    a_w(a, 0xF84107E1);         /* ldr x1, [sp], #16 */
    a_w(a, 0xB4000040);         /* cbz x0, .+8 */
    a_w(a, 0xD61F0000);         /* br x0 */
    /* no memory: the op is interpreted */
    e_ld(a, R_RET, R_ARG1, off_op);
    e_leave(a);
    e_ret(a);
}
