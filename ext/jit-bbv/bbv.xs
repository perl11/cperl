/*    bbv.xs
 *
 *    Copyright (C) 2026 by cPanel Inc. and Reini Urban
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/* The basic block versioning jit for perl -jb, cperl #220. As YJIT for
 * ruby: Maxime Chevalier-Boisvert, Marc Feeley, "Simple and Effective
 * Type Check Removal through Lazy Basic Block Versioning", ECOOP 2015.
 * Loaded by perl -jb or PERL_JIT=bbv perl -j, it registers its compiler
 * with jit_register(), see jit.c in the core for the call counters.
 *
 * It emits x86-64 code for the SysV ABI itself, without any library.
 *
 * A block is a sequence of ops, in the order of op_next, compiled for a
 * context: the types known for some lexicals at its first op. A block
 * with a context is a version. The versions are compiled lazily, when
 * they are run for the first time: a branch to a version which does not
 * exist yet jumps to a stub, which calls the compiler and is patched to
 * jump to the new code. So the compiler sees the values of the lexicals
 * and of the stack with which the block is run, and specializes the ops
 * for their types (IV or NV), behind a guard for each type it does not
 * know yet from the context. A guard which fails is a side exit to
 * another version of the block starting at this op, which calls the pp
 * function of the op, as the interpreter.
 *
 * A specialized op does exactly what the fast path of its pp function
 * does, and exits for everything else: the values, their flags and body
 * types are the same as in the interpreter. All other ops are called as
 * pp functions (call-threaded, as the LLVM jit does). When such a
 * function returns another op than op_next or op_other the jitted code
 * returns it to the run loop.
 *
 * In a block the values of padsv and const stay off the perl stack, in
 * a virtual stack of the compiler, until a pp function needs them. At
 * the end of a block the state is the state of the interpreter: all
 * values are on the perl stack, PL_stack_sp is set.
 *
 * The run loop enters the jitted code at the entries: the start op of
 * a sub, the ops after a call, the loop ops. Their op_ppaddr is a thunk,
 * which jumps to the version of the op with the empty context. All
 * other ops keep their op_ppaddr, and are interpreted when the run loop
 * gets there in another way (goto, die).
 *
 * -Dk traces the compiled versions, -Dkv dumps the code as hex.
 */

#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

#if defined(USE_BBVJIT) && !defined(PERL_IS_MINIPERL)

#include <sys/mman.h>

#define BBV_VS_MAX        16    /* the virtual stack */
#define BBV_CTX_MAX       8     /* typed lexicals in a context */
#define BBV_MAX_OPS       128   /* per block */
#define BBV_MAX_VERSIONS  5     /* per op, then the empty context */
#define BBV_ARENA_MB      16    /* default of PERL_JIT_MEM */

/* ------------------------------------------------------------------ */
/* The x86-64 assembler */

enum { RAX, RCX, RDX, RBX, RSP, RBP, RSI, RDI,
       R8,  R9,  R10, R11, R12, R13, R14, R15 };
/* callee-saved, set by the entry thunk */
#define R_INTERP RBX            /* my_perl, or the anchor of the globals */
#define R_PAD    R14            /* PL_curpad */

enum { CC_O = 0, CC_NO, CC_B, CC_AE, CC_E, CC_NE, CC_BE, CC_A,
       CC_S, CC_NS, CC_P, CC_NP, CC_L, CC_GE, CC_LE, CC_G };

enum { ALU_ADD = 0, ALU_OR = 1, ALU_AND = 4, ALU_SUB = 5, ALU_XOR = 6,
       ALU_CMP = 7 };

struct bbv_fix { U32 pos, lab; };

typedef struct {
    U8 *buf;
    U32 len, alloc;
    U32 *lab;                   /* the positions of the local labels */
    U32 nlab, laballoc;
    struct bbv_fix *fix;        /* rel32 to a local label */
    U32 nfix, fixalloc;
} bbv_asm;

#define BBV_NOLAB ((U32)-1)

static void
a_byte(bbv_asm *a, const U8 b)
{
    if (a->len == a->alloc) {
        a->alloc = a->alloc ? a->alloc * 2 : 256;
        Renew(a->buf, a->alloc, U8);
    }
    a->buf[a->len++] = b;
}

static void
a_i32(bbv_asm *a, const I32 v)
{
    const U32 u = (U32)v;
    a_byte(a, (U8)u);
    a_byte(a, (U8)(u >> 8));
    a_byte(a, (U8)(u >> 16));
    a_byte(a, (U8)(u >> 24));
}

static void
a_i64(bbv_asm *a, const U64 v)
{
    a_i32(a, (I32)(U32)v);
    a_i32(a, (I32)(U32)(v >> 32));
}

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

#define SSE_ADD 0x58
#define SSE_MUL 0x59
#define SSE_SUB 0x5C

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

/* local labels */
static U32
a_label(bbv_asm *a)
{
    if (a->nlab == a->laballoc) {
        a->laballoc = a->laballoc ? a->laballoc * 2 : 16;
        Renew(a->lab, a->laballoc, U32);
    }
    a->lab[a->nlab] = BBV_NOLAB;
    return a->nlab++;
}

static void
a_bind(bbv_asm *a, const U32 lab)
{
    a->lab[lab] = a->len;
}

static void
a_fixup(bbv_asm *a, const U32 lab)
{
    if (a->nfix == a->fixalloc) {
        a->fixalloc = a->fixalloc ? a->fixalloc * 2 : 16;
        Renew(a->fix, a->fixalloc, struct bbv_fix);
    }
    a->fix[a->nfix].pos = a->len;
    a->fix[a->nfix].lab = lab;
    a->nfix++;
    a_i32(a, 0);
}

static void
jmp_lab(bbv_asm *a, const U32 lab)
{
    a_byte(a, 0xE9); a_fixup(a, lab);
}

static void
jcc_lab(bbv_asm *a, const int cc, const U32 lab)
{
    a_byte(a, 0x0F); a_byte(a, (U8)(0x80 | cc)); a_fixup(a, lab);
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

static void
a_free(bbv_asm *a)
{
    Safefree(a->buf);
    Safefree(a->lab);
    Safefree(a->fix);
}

/* ------------------------------------------------------------------ */
/* The types of the lexicals */

/* What is known about the SV in a pad slot, each checked by one test of
   its flags. The bodyless IV and the NV can be set as TARGi and TARGn
   do. */
enum {
    T_UNK = 0,
    T_IVB,      /* SVt_IV with IOK, not a UV, RV or readonly */
    T_IV,       /* IOK, not a UV, no get magic: IV arithmetic */
    T_NVB,      /* SVt_NV with NOK, not readonly */
    T_NV,       /* NOK, not IOK, no get magic: NV arithmetic */
    /* not in a context */
    C_OTHER,    /* seen as something else: call the pp function */
    C_DEFER     /* not known here: the block ends before the op */
};

#define IVB_MASK (SVTYPEMASK|SVf_THINKFIRST|SVf_IVisUV|SVf_IOK|SVp_IOK)
#define IVB_VAL  (SVt_IV|SVf_IOK|SVp_IOK)
#define IV_MASK  (SVf_IOK|SVf_IVisUV|SVs_GMG|SVf_ROK)
#define IV_VAL   SVf_IOK
#define NVB_MASK (SVTYPEMASK|SVf_THINKFIRST|SVf_IVisUV|SVf_IOK|SVf_NOK|SVp_NOK)
#define NVB_VAL  (SVt_NV|SVf_NOK|SVp_NOK)
#define NV_MASK  (SVf_NOK|SVf_IOK|SVf_IVisUV|SVs_GMG|SVf_ROK)
#define NV_VAL   SVf_NOK
/* the fast paths of TARGi and TARGn */
#define WIV_MASK (SVTYPEMASK|SVf_THINKFIRST|SVf_IVisUV)
#define WIV_VAL  SVt_IV
#define WNV_MASK (SVTYPEMASK|SVf_THINKFIRST)
#define WNV_VAL  SVt_NV

#define IS_IV(c) ((c) == T_IVB || (c) == T_IV)
#define IS_NV(c) ((c) == T_NVB || (c) == T_NV)

#define OFF_FLAGS ((I32)offsetof(SV, sv_flags))
#define OFF_SVU   ((I32)offsetof(SV, sv_u))
#define OFF_XIV   ((I32)offsetof(XPVIV, xiv_u))
#define OFF_XNV   ((I32)offsetof(XPVNV, xnv_u))

static U8
S_sv_class(const SV *sv)
{
    const U32 f = SvFLAGS(sv);
    if ((f & IVB_MASK) == IVB_VAL) return T_IVB;
    if ((f & IV_MASK)  == IV_VAL)  return T_IV;
    if ((f & NVB_MASK) == NVB_VAL) return T_NVB;
    if ((f & NV_MASK)  == NV_VAL)  return T_NV;
    return C_OTHER;
}

/* have is known: is want known? */
static bool
S_implies(const U8 have, const U8 want)
{
    return have == want || (have == T_IVB && want == T_IV)
        || (have == T_NVB && want == T_NV);
}

/* The context of a version: the types of some lexicals, as slot << 4 |
   type, sorted by slot. Compared with memcmp. */
typedef struct {
    U32 ent[BBV_CTX_MAX];
    U32 flags;
} bbv_ctx;

/* the first op is called as pp function, after a failed guard */
#define BBV_CTX_GENFIRST 1
/* PL_stack_sp is the base of the stack of the current context, as set
   by nextstate and unstack */
#define BBV_CTX_ATBASE   2

static U8
S_ctx_get(const bbv_ctx *c, const PADOFFSET slot)
{
    int i;
    for (i = 0; i < BBV_CTX_MAX && c->ent[i]; i++)
        if ((c->ent[i] >> 4) == slot)
            return (U8)(c->ent[i] & 15);
    return T_UNK;
}

static void
S_ctx_set(bbv_ctx *c, const PADOFFSET slot, const U8 type)
{
    int i, n;
    if (slot >= ((PADOFFSET)1 << 28) || !slot)
        return;
    for (n = 0; n < BBV_CTX_MAX && c->ent[n]; n++)
        if ((c->ent[n] >> 4) == slot) {
            c->ent[n] = ((U32)slot << 4) | type;
            return;
        }
    if (n == BBV_CTX_MAX)
        return;                 /* full: the type stays unknown */
    for (i = n; i > 0 && (c->ent[i-1] >> 4) > slot; i--)
        c->ent[i] = c->ent[i-1];
    c->ent[i] = ((U32)slot << 4) | type;
}

/* ------------------------------------------------------------------ */
/* The versions, branches, entries and regions */

typedef struct bbv_region bbv_region;

/* A version: the code of the block at op for a context */
typedef struct bbv_block {
    OP *op;
    bbv_ctx ctx;
    U8 *code;
    U32 size;
    struct bbv_block *next_ver; /* of the same op */
    struct bbv_block *next;     /* of the region */
} bbv_block;

/* A jump to the version of op with ctx, to its stub until it exists */
typedef struct bbv_branch {
    OP *op;                     /* read by the trampoline, see S_init */
    bbv_ctx ctx;
    U8 *jmp;                    /* the rel32 to patch */
    U8 *stub;
    bbv_region *region;
    struct bbv_branch *next;    /* of the region */
} bbv_branch;

/* An op of a region */
typedef struct bbv_opinfo {
    OP *op;
    bbv_region *region;
    bbv_block *versions;
    U32 nversions;
    U8 *thunk;                  /* an entry: its op_ppaddr */
    U32 thunksize;
    Perl_ppaddr_t orig;         /* the op_ppaddr of an entry */
    struct bbv_opinfo *next;    /* of the region */
} bbv_opinfo;

/* The code of an optree, freed with it */
struct bbv_region {
    OP *root;
    bbv_block *blocks;
    bbv_branch *branches;
    bbv_opinfo *ops;
    bbv_region *next, **prevp;
};

/* The optrees are shared by all threads, so the jit is process global,
   protected by this mutex. No perl code is run while it is held. */
#ifdef USE_ITHREADS
static perl_mutex bbv_mutex;
#  define BBV_LOCK   MUTEX_LOCK(&bbv_mutex)
#  define BBV_UNLOCK MUTEX_UNLOCK(&bbv_mutex)
#else
#  define BBV_LOCK   NOOP
#  define BBV_UNLOCK NOOP
#endif

static bbv_region *bbv_regions;

/* The ops with an opinfo: an open addressing hash on the op address */
static bbv_opinfo **bbv_tbl;
static Size_t bbv_tbl_max;      /* size - 1, a power of 2 minus 1 */
static Size_t bbv_tbl_used;

#define BBV_HASH(op) ((PTR2UV(op) >> 4) * (UV)2654435761U)

static struct {
    UV regions, entries, versions, stubs, hits, exits, special, generic,
       bytes, freed;
} bbv_stats;

static bbv_opinfo *
S_op_find(const OP *o)
{
    Size_t i;
    if (!bbv_tbl)
        return NULL;
    i = BBV_HASH(o) & bbv_tbl_max;
    while (bbv_tbl[i]) {
        if (bbv_tbl[i]->op == o)
            return bbv_tbl[i];
        i = (i + 1) & bbv_tbl_max;
    }
    return NULL;
}

static bbv_opinfo *
S_op_add(bbv_region *region, OP *o)
{
    Size_t i;
    bbv_opinfo *info = S_op_find(o);
    if (info)
        return info;
    if (!bbv_tbl) {
        bbv_tbl_max = 1023;
        Newxz(bbv_tbl, bbv_tbl_max + 1, bbv_opinfo*);
    }
    else if (bbv_tbl_used * 2 > bbv_tbl_max) {
        bbv_opinfo ** const old = bbv_tbl;
        const Size_t oldmax = bbv_tbl_max;
        Size_t j;
        bbv_tbl_max = bbv_tbl_max * 2 + 1;
        Newxz(bbv_tbl, bbv_tbl_max + 1, bbv_opinfo*);
        for (j = 0; j <= oldmax; j++) {
            if (old[j]) {
                i = BBV_HASH(old[j]->op) & bbv_tbl_max;
                while (bbv_tbl[i])
                    i = (i + 1) & bbv_tbl_max;
                bbv_tbl[i] = old[j];
            }
        }
        Safefree(old);
    }
    Newxz(info, 1, bbv_opinfo);
    info->op = o;
    info->region = region;
    info->next = region->ops;
    region->ops = info;
    i = BBV_HASH(o) & bbv_tbl_max;
    while (bbv_tbl[i])
        i = (i + 1) & bbv_tbl_max;
    bbv_tbl[i] = info;
    bbv_tbl_used++;
    return info;
}

/* Deletion by backward shift, keeping the probe sequences intact */
static void
S_op_delete(const OP *o)
{
    Size_t i = BBV_HASH(o) & bbv_tbl_max, j;
    while (bbv_tbl[i] && bbv_tbl[i]->op != o)
        i = (i + 1) & bbv_tbl_max;
    if (!bbv_tbl[i])
        return;
    bbv_tbl[i] = NULL;
    bbv_tbl_used--;
    j = i;
    for (;;) {
        Size_t k;
        j = (j + 1) & bbv_tbl_max;
        if (!bbv_tbl[j])
            return;
        k = BBV_HASH(bbv_tbl[j]->op) & bbv_tbl_max;
        /* keep j if its home k is cyclically in (i, j] */
        if (i <= j ? (i < k && k <= j) : (i < k || k <= j))
            continue;
        bbv_tbl[i] = bbv_tbl[j];
        bbv_tbl[j] = NULL;
        i = j;
    }
}

/* ------------------------------------------------------------------ */
/* The executable memory: one mapping, with a first fit free list */

typedef struct bbv_hole {
    Size_t off, size;
    struct bbv_hole *next;
} bbv_hole;

static U8 *bbv_arena;
static Size_t bbv_arena_size;
static Size_t bbv_arena_top;
static bbv_hole *bbv_holes;     /* sorted by off */
static bool bbv_failed;         /* no executable memory */
static U8 *bbv_tramp;           /* called by the stubs */

static U8 *
S_code_alloc(Size_t size)
{
    bbv_hole *h, **hp;
    size = (size + 15) & ~(Size_t)15;
    for (hp = &bbv_holes; (h = *hp); hp = &h->next) {
        if (h->size >= size) {
            U8 * const p = bbv_arena + h->off;
            h->off  += size;
            h->size -= size;
            if (!h->size) {
                *hp = h->next;
                Safefree(h);
            }
            return p;
        }
    }
    if (bbv_arena_top + size > bbv_arena_size)
        return NULL;
    bbv_arena_top += size;
    return bbv_arena + bbv_arena_top - size;
}

static void
S_code_free(U8 *p, Size_t size)
{
    Size_t off;
    bbv_hole *h, **hp, *n;
    if (!p)
        return;
    off = p - bbv_arena;
    size = (size + 15) & ~(Size_t)15;
    bbv_stats.freed += size;
    for (hp = &bbv_holes; (h = *hp) && h->off < off; hp = &h->next)
        ;
    Newx(n, 1, bbv_hole);
    n->off = off;
    n->size = size;
    n->next = h;
    *hp = n;
    /* merge with the next and the previous hole */
    if (h && n->off + n->size == h->off) {
        n->size += h->size;
        n->next = h->next;
        Safefree(h);
    }
    if (hp != &bbv_holes) {
        bbv_hole * const prev = (bbv_hole*)((char*)hp
                                            - offsetof(bbv_hole, next));
        if (prev->off + prev->size == n->off) {
            prev->size += n->size;
            prev->next = n->next;
            Safefree(n);
            n = prev;
        }
    }
    /* and with the unused end */
    if (n->off + n->size == bbv_arena_top) {
        bbv_arena_top = n->off;
        for (hp = &bbv_holes; *hp != n; hp = &(*hp)->next)
            ;
        *hp = NULL;
        Safefree(n);
    }
}

/* ------------------------------------------------------------------ */
/* The interpreter variables */

/* Under MULTIPLICITY R_INTERP is my_perl, and the variables of the
   interpreter and its immortals are addressed relative to it, as the
   code is shared by all threads. Else it is the address of PL_stack_sp,
   with the other globals of perl near it. */
#ifdef MULTIPLICITY
#  define BBV_ANCHOR ((const char*)aTHX)
#else
#  define BBV_ANCHOR ((const char*)&PL_stack_sp)
#endif

typedef struct { int base; I32 disp; } bbv_mem;

/* The address p as memory operand, with tmp for an address which is
   not near the anchor */
static bbv_mem
S_var(pTHX_ bbv_asm *a, const void *p, const int tmp)
{
    bbv_mem m;
    const IV d = (const char*)p - BBV_ANCHOR;
#ifdef MULTIPLICITY
    if (d >= 0 && d < (IV)sizeof(struct interpreter))
#else
    if (d >= (IV)I32_MIN && d <= (IV)I32_MAX)
#endif
    {
        m.base = R_INTERP;
        m.disp = (I32)d;
    }
    else {
        mov_ri(a, tmp, PTR2UV(p));
        m.base = tmp;
        m.disp = 0;
    }
    return m;
}

#define VAR(name, tmp) S_var(aTHX_ a, &PL_##name, tmp)

/* reg = &sv, for an immortal */
static void
S_lea_sv(pTHX_ bbv_asm *a, const int reg, const SV *sv)
{
    const bbv_mem m = S_var(aTHX_ a, sv, reg);
    if (m.base == R_INTERP)
        lea(a, reg, m.base, m.disp);
}

/* the first argument of a perl function */
#ifdef PERL_IMPLICIT_CONTEXT
#  define EMIT_aTHX(a) mov_rr(a, RDI, R_INTERP)
#  define ARG1 RSI
#  define ARG2 RDX
#else
#  define EMIT_aTHX(a) NOOP
#  define ARG1 RDI
#  define ARG2 RSI
#endif

/* leaves the frame of the entry thunk */
static void
S_emit_leave(bbv_asm *a)
{
    pop_r(a, R15);
    pop_r(a, R_PAD);
    pop_r(a, R_INTERP);
}

/* ------------------------------------------------------------------ */
/* The state of the compiler */

/* An entry of the virtual stack */
enum { VS_PAD, VS_CONST, VS_BOOL, VS_REAL };
typedef struct {
    U8 kind;
    bool real;          /* it is on the perl stack */
    PADOFFSET slot;     /* VS_PAD */
    SV *sv;             /* VS_CONST */
} bbv_vs;

/* The stack: vs[j] is at the offset base + j + 1 from PL_stack_sp at
   the entry of the block, in SV*. The entries below vs[0] are on the
   perl stack. */
typedef struct {
    bbv_vs vs[BBV_VS_MAX];
    I32 nvs;
    I32 base;
    I32 sp;             /* the offset of PL_stack_sp at run-time */
    I32 ext;            /* the highest offset known to be allocated */
} bbv_stk;

typedef struct {
    U32 lab;
    OP *op;
    bbv_stk st;
    bbv_ctx ctx;
} bbv_exit;

typedef struct {
    U32 pos;
    OP *op;
    bbv_ctx ctx;
} bbv_pend;

typedef struct {
    bbv_asm a;
    bbv_region *region;
    OP *start;
    bbv_ctx ctx;
    bbv_stk st;
    I32 low;            /* the lowest offset written by the block */
    bool peek_pad;      /* the lexicals are as when it is compiled */
    bool peek_stack;    /* and the stack below its entries */
    SV **pad0, **sp0;   /* PL_curpad and PL_stack_sp when compiled */
    bool cxb_valid;     /* the base of the stack of the current context */
    I32 cxb;            /* is known: its offset */
    U32 nops;
    U32 nspecial;
    bbv_exit *exits;
    U32 nexits, exitalloc;
    bbv_pend *br;
    U32 nbr, bralloc;
    U32 lab_ret;        /* returns rax to the run loop */
    OP **ops;
    U32 nseen, seenalloc;
} bbv_cc;

/* An operand: the kth entry from the top of the stack */
typedef struct {
    U8 kind;
    bool real;
    PADOFFSET slot;
    SV *sv;
    I32 off;            /* its stack offset */
    U8 cls;             /* T_* or C_* */
    bool known;         /* without a guard */
    bool imm;           /* a constant IV */
} bbv_opnd;

static void
S_opnd(pTHX_ bbv_cc *cc, const int k, bbv_opnd *p)
{
    const I32 j = cc->st.nvs - 1 - k;
    Zero(p, 1, bbv_opnd);
    p->off = cc->st.base + j + 1;
    if (j >= 0) {
        const bbv_vs * const v = &cc->st.vs[j];
        p->kind = v->kind;
        p->real = v->real;
        p->slot = v->slot;
        p->sv   = v->sv;
    }
    else {
        p->kind = VS_REAL;
        p->real = TRUE;
    }
    switch (p->kind) {
    case VS_PAD:
        p->cls = S_ctx_get(&cc->ctx, p->slot);
        if (p->cls)
            p->known = TRUE;
        else
            p->cls = cc->peek_pad ? S_sv_class(cc->pad0[p->slot]) : C_DEFER;
        break;
    case VS_CONST:
        p->cls = S_sv_class(p->sv);
        /* a constant gets more flags when it is used as string or NV,
           but stays an IV */
        if (p->cls == T_IV && SvREADONLY(p->sv))
            p->known = p->imm = TRUE;
        break;
    case VS_BOOL:
        p->cls = C_OTHER;
        break;
    default:
        /* a value of the caller of the block */
        if (j < 0 && cc->peek_stack && p->off < cc->low)
            p->cls = S_sv_class(cc->sp0[p->off]);
        else
            p->cls = C_DEFER;
    }
    PERL_UNUSED_CONTEXT;
}

static void
S_pop(bbv_cc *cc, int n)
{
    while (n-- > 0) {
        if (cc->st.nvs)
            cc->st.nvs--;
        else
            cc->st.base--;
    }
}

#if defined DEBUGGING && !defined DEBUGGING_RE_ONLY
/* the high-water mark of the stack, checked by runops_debug */
static void
S_bbv_hwm(pTHX_ SSize_t n)
{
    EXTEND_HWM_SET(PL_stack_sp, n);
}
#endif

/* Allocates the perl stack up to the offset off, as EXTEND. Clobbers
   all scratch registers. */
static void
S_extend_stk(pTHX_ bbv_cc *cc, bbv_stk *st, const I32 off)
{
    bbv_asm * const a = &cc->a;
    bbv_mem m;
    U32 ok;
    if (off <= st->ext)
        return;
#if defined DEBUGGING && !defined DEBUGGING_RE_ONLY
    EMIT_aTHX(a);
    mov_ri(a, ARG1, (U64)(off - st->sp));
    mov_ri(a, RAX, PTR2UV(S_bbv_hwm));
    call_r(a, RAX);
#endif
    m = VAR(stack_sp, RAX);
    mov_rm(a, RAX, m.base, m.disp);
#ifndef STRESS_REALLOC
    lea(a, RCX, RAX, 8 * (off - st->sp));
    m = VAR(stack_max, RDX);
    alu_rm(a, ALU_CMP, RCX, m.base, m.disp);
    ok = jcc_short(a, CC_BE);
#endif
    /* stack_grow(sp, sp, n) */
    EMIT_aTHX(a);
    mov_rr(a, ARG1, RAX);
    mov_rr(a, ARG2, RAX);
#ifdef PERL_IMPLICIT_CONTEXT
    mov_ri(a, RCX, (U64)(off - st->sp));
#else
    mov_ri(a, RDX, (U64)(off - st->sp));
#endif
    mov_ri(a, RAX, PTR2UV(Perl_stack_grow));
    call_r(a, RAX);
#ifndef STRESS_REALLOC
    a_short_bind(a, ok);
#else
    PERL_UNUSED_VAR(ok);
#endif
    st->ext = off;
}

#define S_extend(cc, off) S_extend_stk(aTHX_ cc, &(cc)->st, off)

/* reg = the SV of the operand */
static void
S_load(pTHX_ bbv_cc *cc, const int reg, const bbv_opnd *p)
{
    bbv_asm * const a = &cc->a;
    if (p->kind == VS_PAD)
        mov_rm(a, reg, R_PAD, 8 * (I32)p->slot);
    else if (p->kind == VS_CONST)
        mov_ri(a, reg, PTR2UV(p->sv));
    else {
        const bbv_mem m = VAR(stack_sp, reg);
        mov_rm(a, reg, m.base, m.disp);
        mov_rm(a, reg, reg, 8 * (p->off - cc->st.sp));
    }
}

/* Puts the entries of the virtual stack, but the keep top ones, on the
   perl stack, and sets PL_stack_sp to the top of them. Clobbers rax,
   rcx, and all scratch registers when the stack grows. */
static void
S_flush_stk(pTHX_ bbv_cc *cc, bbv_stk *st, const int keep)
{
    bbv_asm * const a = &cc->a;
    const I32 n = st->nvs - keep;
    const I32 top = st->base + n;
    I32 j;
    bool loaded = FALSE;
    bbv_mem m;

    for (j = 0; j < n; j++)
        if (!st->vs[j].real)
            break;
    if (j >= n && top == st->sp)
        return;
    S_extend_stk(aTHX_ cc, st, top);
    m = VAR(stack_sp, RAX);
    for (j = 0; j < n; j++) {
        bbv_vs * const v = &st->vs[j];
        const I32 off = st->base + j + 1;
        if (v->real)
            continue;
        if (!loaded) {
            mov_rm(a, RAX, m.base, m.disp);
            loaded = TRUE;
        }
        if (v->kind == VS_PAD)
            mov_rm(a, RCX, R_PAD, 8 * (I32)v->slot);
        else
            mov_ri(a, RCX, PTR2UV(v->sv));
        mov_mr(a, RAX, 8 * (off - st->sp), RCX);
        v->real = TRUE;
        if (off < cc->low)
            cc->low = off;
    }
    if (top != st->sp) {
        if (!loaded)
            mov_rm(a, RAX, m.base, m.disp);
        lea(a, RAX, RAX, 8 * (top - st->sp));
        m = VAR(stack_sp, RCX);
        mov_mr(a, m.base, m.disp, RAX);
        st->sp = top;
    }
}

#define S_flush(cc, keep) S_flush_stk(aTHX_ cc, &(cc)->st, keep)

static void
S_push(pTHX_ bbv_cc *cc, const U8 kind, const PADOFFSET slot, SV *sv)
{
    bbv_vs *v;
    if (cc->st.nvs == BBV_VS_MAX) {
        /* the bottom entry becomes a value of the perl stack */
        S_flush(cc, 0);
        Move(cc->st.vs + 1, cc->st.vs, BBV_VS_MAX - 1, bbv_vs);
        cc->st.nvs--;
        cc->st.base++;
    }
    v = &cc->st.vs[cc->st.nvs++];
    v->kind = kind;
    v->real = FALSE;
    v->slot = slot;
    v->sv   = sv;
}

/* Pushes the SV in reg on the perl stack. All entries are on it, and
   it is allocated, see S_extend. Clobbers r11. */
static void
S_push_reg(pTHX_ bbv_cc *cc, const int reg, const U8 kind)
{
    bbv_asm * const a = &cc->a;
    const I32 off = cc->st.base + cc->st.nvs + 1;
    bbv_mem m = VAR(stack_sp, R11);
    bbv_vs *v;
    assert(cc->st.nvs < BBV_VS_MAX);
    assert(off <= cc->st.ext);
    mov_rm(a, R11, m.base, m.disp);
    mov_mr(a, R11, 8 * (off - cc->st.sp), reg);
    if (off != cc->st.sp) {
        lea(a, R11, R11, 8 * (off - cc->st.sp));
        m = VAR(stack_sp, R10);
        mov_mr(a, m.base, m.disp, R11);
        cc->st.sp = off;
    }
    if (off < cc->low)
        cc->low = off;
    v = &cc->st.vs[cc->st.nvs++];
    v->kind = kind;
    v->real = TRUE;
    v->slot = 0;
    v->sv   = NULL;
}

/* After a pp function was called: the stack is as it left it */
static void
S_reset(bbv_cc *cc, const bool pure)
{
    cc->st.nvs = 0;
    cc->st.base = 0;
    cc->st.sp = 0;
    cc->st.ext = 0;
    cc->low = I32_MAX;
    cc->peek_stack = FALSE;
    cc->cxb_valid = FALSE;      /* e.g. enterloop */
    if (!pure) {
        /* it may have changed every lexical */
        Zero(&cc->ctx, 1, bbv_ctx);
        cc->peek_pad = FALSE;
    }
}

/* A side exit with the current state: to the version at o which calls
   its pp function. Returns its label. */
static U32
S_exit(bbv_cc *cc, OP *o)
{
    bbv_exit *e;
    if (cc->nexits == cc->exitalloc) {
        cc->exitalloc = cc->exitalloc ? cc->exitalloc * 2 : 8;
        Renew(cc->exits, cc->exitalloc, bbv_exit);
    }
    e = &cc->exits[cc->nexits++];
    e->lab = a_label(&cc->a);
    e->op  = o;
    e->st  = cc->st;
    e->ctx = cc->ctx;
    e->ctx.flags |= BBV_CTX_GENFIRST;
    return e->lab;
}

/* A branch at pos to the version of o for ctx. live: for the current
   state, with all values on the perl stack. */
static void
S_pend(bbv_cc *cc, const U32 pos, OP *o, const bbv_ctx *ctx, const bool live)
{
    bbv_pend *b;
    if (cc->nbr == cc->bralloc) {
        cc->bralloc = cc->bralloc ? cc->bralloc * 2 : 8;
        Renew(cc->br, cc->bralloc, bbv_pend);
    }
    b = &cc->br[cc->nbr++];
    b->pos = pos;
    b->op  = o;
    b->ctx = *ctx;
    if (live && cc->cxb_valid && cc->st.sp == cc->cxb)
        b->ctx.flags |= BBV_CTX_ATBASE;
}

/* jumps to the version of o for the current context */
#define S_branch_jmp(cc, o) \
    S_pend(cc, jmp_patch(&(cc)->a), o, &(cc)->ctx, TRUE)
#define S_branch_jcc(cc, ccode, o) \
    S_pend(cc, jcc_patch(&(cc)->a, ccode), o, &(cc)->ctx, TRUE)

/* nextstate and unstack reset the stack */
#define S_is_stmt(o) \
    ((o)->op_type == OP_NEXTSTATE || (o)->op_type == OP_UNSTACK)

/* Ends the block before o */
static void
S_goto(pTHX_ bbv_cc *cc, OP *o)
{
    /* the values of the statement are not needed */
    if (S_is_stmt(o))
        while (cc->st.nvs && !cc->st.vs[cc->st.nvs - 1].real)
            cc->st.nvs--;
    S_flush(cc, 0);
    S_branch_jmp(cc, o);
}

/* Checks the type of the SV of the operand in reg, else exits. Clobbers
   rdx. */
static void
S_guard(pTHX_ bbv_cc *cc, const int reg, const bbv_opnd *p, const U8 want,
        const U32 ex)
{
    bbv_asm * const a = &cc->a;
    U32 mask, val;
    if (p->kind == VS_PAD) {
        if (S_implies(S_ctx_get(&cc->ctx, p->slot), want))
            return;
    }
    else if (p->known && S_implies(p->cls, want))
        return;
    switch (want) {
    case T_IVB: mask = IVB_MASK; val = IVB_VAL; break;
    case T_IV:  mask = IV_MASK;  val = IV_VAL;  break;
    case T_NVB: mask = NVB_MASK; val = NVB_VAL; break;
    default:    mask = NV_MASK;  val = NV_VAL;  break;
    }
    mov32_rm(a, RDX, reg, OFF_FLAGS);
    alu32_ri(a, ALU_AND, RDX, mask);
    alu32_ri(a, ALU_CMP, RDX, val);
    jcc_lab(a, CC_NE, ex);
    if (p->kind == VS_PAD)
        S_ctx_set(&cc->ctx, p->slot, want);
    PERL_UNUSED_CONTEXT;
}

/* reg = the IV of the SV in sv, of the class cls */
static void
S_iv(bbv_cc *cc, const int reg, const int sv, const bbv_opnd *p)
{
    bbv_asm * const a = &cc->a;
    if (p->imm)
        mov_ri(a, reg, (U64)SvIVX(p->sv));
    else if (p->cls == T_IVB)
        mov_rm(a, reg, sv, OFF_SVU);
    else {
        mov_rm(a, reg, sv, 0);
        mov_rm(a, reg, reg, OFF_XIV);
    }
}

/* PERL_ASYNC_CHECK: exits with a pending signal */
static void
S_async(pTHX_ bbv_cc *cc, const U32 ex)
{
    bbv_asm * const a = &cc->a;
    const bbv_mem m = VAR(sig_pending, RDX);
    alu_mi(a, ALU_CMP, 4, m.base, m.disp, 0);
    jcc_lab(a, CC_NE, ex);
}

/* ------------------------------------------------------------------ */
/* The ops */

enum { SP_NO, SP_DONE, SP_END, SP_DEFER };

/* The ops which may leave or free the optree of their code: they are
   called as the last thing of the jitted code */
static bool
S_is_tail(const OP *o)
{
    switch (o->op_type) {
    case OP_LEAVESUB: case OP_LEAVESUBLV: case OP_LEAVEEVAL:
    case OP_LEAVEWRITE: case OP_RETURN: case OP_GOTO: case OP_EXIT:
    case OP_LAST: case OP_NEXT: case OP_REDO: case OP_DUMP: case OP_DIE:
        return TRUE;
    }
    return !o->op_next;
}

/* The ops with an op_ppaddr which changes at run-time, by OpTYPE_set in
   pp_entersub, pp_enteriter and the method ops */
static bool
S_is_dynamic(const OP *o)
{
    switch (o->op_type) {
    case OP_ENTERSUB: case OP_ENTERXSSUB: case OP_ENTERFFI:
    case OP_ITER: case OP_ITER_ARY: case OP_ITER_LAZYIV:
        return TRUE;
    }
    return FALSE;
}

/* The ops which do not change a lexical, nor run other code */
static bool
S_is_pure(const OP *o)
{
    switch (o->op_type) {
    case OP_PUSHMARK: case OP_GV: case OP_GVSV: case OP_ENTERLOOP:
    case OP_NULL: case OP_SCOPE: case OP_LINESEQ: case OP_STUB:
    case OP_CONST: case OP_PADRANGE:
        return TRUE;
    case OP_PADSV:
        return !(o->op_private & OPpDEREF);
    }
    return FALSE;
}

/* Calls the pp function of o, as the run loop. Returns TRUE if the
   block ends with it. */
static bool
S_generic(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const bbv_opinfo * const info = S_op_find(o);
    const Perl_ppaddr_t pp = info && info->thunk ? info->orig : o->op_ppaddr;
    const bool dyn = S_is_dynamic(o) && !(info && info->thunk);
    bbv_mem m;

    S_flush(cc, 0);
    bbv_stats.generic++;
    mov_ri(a, RAX, PTR2UV(o));
    m = VAR(op, RCX);
    mov_mr(a, m.base, m.disp, RAX);
    EMIT_aTHX(a);
    if (S_is_tail(o)) {
        /* nothing of this code runs after it */
        S_emit_leave(a);
        if (dyn)
            jmp_m(a, RAX, (I32)offsetof(OP, op_ppaddr));
        else {
            mov_ri(a, RAX, PTR2UV(pp));
            jmp_r(a, RAX);
        }
        return TRUE;
    }
    if (dyn)
        call_m(a, RAX, (I32)offsetof(OP, op_ppaddr));
    else {
        mov_ri(a, RAX, PTR2UV(pp));
        call_r(a, RAX);
    }
    m = VAR(curpad, RCX);
    mov_rm(a, R_PAD, m.base, m.disp);
    S_reset(cc, S_is_pure(o));

    mov_ri(a, RCX, PTR2UV(o->op_next));
    alu_rr(a, ALU_CMP, RAX, RCX);
    if (OP_CLASS(o) == OA_LOGOP && cLOGOPo->op_other
        && cLOGOPo->op_other != o->op_next) {
        S_branch_jcc(cc, CC_E, o->op_next);
        mov_ri(a, RCX, PTR2UV(cLOGOPo->op_other));
        alu_rr(a, ALU_CMP, RAX, RCX);
        S_branch_jcc(cc, CC_E, cLOGOPo->op_other);
        jmp_lab(a, cc->lab_ret);
        return TRUE;
    }
    /* another op, e.g. the first of a called sub: back to the run loop */
    jcc_lab(a, CC_NE, cc->lab_ret);
    return FALSE;
}

/* rcx = CX_CUR(). Clobbers rax. */
static void
S_emit_cx(pTHX_ bbv_cc *cc)
{
    bbv_asm * const a = &cc->a;
    const bbv_mem m = VAR(curstackinfo, RAX);
    mov_rm(a, RAX, m.base, m.disp);
    movsxd_rm(a, RCX, RAX, (I32)offsetof(PERL_SI, si_cxix));
    imul_rri(a, RCX, RCX, (I32)sizeof(PERL_CONTEXT));
    alu_rm(a, ALU_ADD, RCX, RAX, (I32)offsetof(PERL_SI, si_cxstack));
}

/* TAINT_NOT; PL_stack_sp = PL_stack_base + cx->blk_oldsp. cx: it is in
   rcx. */
static void
S_emit_stmt(pTHX_ bbv_cc *cc, const bool cx)
{
    bbv_asm * const a = &cc->a;
    bbv_mem m;
#ifndef NO_TAINT_SUPPORT
    m = VAR(tainted, RAX);
    mov_mi8(a, m.base, m.disp, 0);
#endif
    if (cc->cxb_valid) {
        /* the base is known since the last statement */
        if (cc->st.sp != cc->cxb) {
            m = VAR(stack_sp, RDX);
            mov_rm(a, RAX, m.base, m.disp);
            lea(a, RAX, RAX, 8 * (cc->cxb - cc->st.sp));
            mov_mr(a, m.base, m.disp, RAX);
        }
    }
    else {
        if (!cx)
            S_emit_cx(aTHX_ cc);
        movsxd_rm(a, RCX, RCX, (I32)offsetof(PERL_CONTEXT, blk_oldsp));
        m = VAR(stack_base, RDX);
        mov_rm(a, RDX, m.base, m.disp);
        lea_idx8(a, RDX, RDX, RCX);
        m = VAR(stack_sp, RAX);
        mov_mr(a, m.base, m.disp, RDX);
    }
    /* the stack of the statement is empty */
    cc->st.nvs = 0;
    cc->st.base = 0;
    cc->st.sp = 0;
    cc->st.ext = 0;
    cc->low = I32_MAX;
    cc->peek_stack = FALSE;
    cc->cxb = 0;
    cc->cxb_valid = TRUE;
}

/* FREETMPS: exits with temps to free */
static void
S_emit_tmps(pTHX_ bbv_cc *cc, const U32 ex)
{
    bbv_asm * const a = &cc->a;
    bbv_mem m = VAR(tmps_ix, RAX);
    mov_rm(a, RAX, m.base, m.disp);
    m = VAR(tmps_floor, RDX);
    alu_rm(a, ALU_CMP, RAX, m.base, m.disp);
    jcc_lab(a, CC_G, ex);
}

/* The exit of a statement op: its pp function resets the stack */
static U32
S_exit_stmt(bbv_cc *cc, OP *o)
{
    const U32 ex = S_exit(cc, o);
    cc->exits[cc->nexits - 1].st.nvs = 0;
    return ex;
}

/* pp_nextstate without temps and signals */
static int
S_nextstate(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const U32 ex = S_exit_stmt(cc, o);
    bbv_mem m;
    S_emit_tmps(aTHX_ cc, ex);
    S_async(aTHX_ cc, ex);
    mov_ri(a, RAX, PTR2UV(o));
    m = VAR(curcop, RCX);
    mov_mr(a, m.base, m.disp, RAX);
    S_emit_stmt(aTHX_ cc, FALSE);
    return SP_DONE;
}

/* pp_unstack without temps, signals and a scope to leave */
static int
S_unstack(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const U32 ex = S_exit_stmt(cc, o);
    const bool scope = !(o->op_flags & OPf_SPECIAL);
    S_async(aTHX_ cc, ex);
    S_emit_tmps(aTHX_ cc, ex);
    if (scope) {
        /* CX_LEAVE_SCOPE */
        bbv_mem m;
        S_emit_cx(aTHX_ cc);
        m = VAR(savestack_ix, RAX);
        mov32_rm(a, RAX, m.base, m.disp);
        alu32_rm(a, ALU_CMP, RAX, RCX,
                 (I32)offsetof(PERL_CONTEXT, blk_oldsaveix));
        jcc_lab(a, CC_G, ex);
    }
    S_emit_stmt(aTHX_ cc, scope);
    return SP_DONE;
}

/* Can the op set its target in the slot as TARGi or TARGn do? want is
   T_IVB or T_NVB. */
static bool
S_targ_ok(bbv_cc *cc, const PADOFFSET slot, const U8 want,
          const bbv_opnd *l, const bbv_opnd *r)
{
    const U8 t = S_ctx_get(&cc->ctx, slot);
    if (t)
        return t == want;
    /* it is an operand, checked before */
    if ((l && l->kind == VS_PAD && l->slot == slot && l->cls == want)
        || (r && r->kind == VS_PAD && r->slot == slot && r->cls == want))
        return TRUE;
    if (cc->peek_pad) {
        /* a new target gets its body with the first value */
        const SV * const sv = cc->pad0[slot];
        if (SvTYPE(sv) != SVt_NULL
            && SvTYPE(sv) != (want == T_IVB ? SVt_IV : SVt_NV))
            return FALSE;
        if (SvFLAGS(sv) & SVf_THINKFIRST)
            return FALSE;
    }
    return TRUE;
}

/* Checks the target in reg, unless it is known to be of the type want */
static void
S_guard_targ(bbv_cc *cc, const int reg, const PADOFFSET slot, const U8 want,
             const U32 ex)
{
    bbv_asm * const a = &cc->a;
    if (S_ctx_get(&cc->ctx, slot) == want)
        return;
    mov32_rm(a, RDX, reg, OFF_FLAGS);
    alu32_ri(a, ALU_AND, RDX, want == T_IVB ? WIV_MASK : WNV_MASK);
    alu32_ri(a, ALU_CMP, RDX, want == T_IVB ? WIV_VAL : WNV_VAL);
    jcc_lab(a, CC_NE, ex);
}

/* Sets the SV in reg, a target as checked by S_guard_targ, to the IV in
   val. known: it has IOK already. */
static void
S_set_iv(bbv_cc *cc, const int reg, const int val, const bool known)
{
    bbv_asm * const a = &cc->a;
    if (!known)
        alu_mi(a, ALU_OR, 4, reg, OFF_FLAGS, (I32)(SVf_IOK|SVp_IOK));
    mov_mr(a, reg, OFF_SVU, val);
}

/* and to the NV in xmm0. Clobbers rax. */
static void
S_set_nv(bbv_cc *cc, const int reg, const bool known)
{
    bbv_asm * const a = &cc->a;
    if (!known)
        alu_mi(a, ALU_OR, 4, reg, OFF_FLAGS, (I32)(SVf_NOK|SVp_NOK));
    mov_rm(a, RAX, reg, 0);
    movsd_mx(a, RAX, OFF_XNV, 0);
}

/* pp_add, pp_subtract and pp_multiply for two IVs without overflow, or
   two NVs which are not both integers */
static int
S_arith(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const bool stacked = cBOOL(o->op_flags & OPf_STACKED);
    bbv_opnd r, l;
    bool isiv, known;
    U8 want;
    U32 ex;
    int dreg;

    S_opnd(aTHX_ cc, 0, &r);
    S_opnd(aTHX_ cc, 1, &l);
    if (l.cls == C_DEFER || r.cls == C_DEFER)
        return SP_DEFER;
    if (IS_IV(l.cls) && IS_IV(r.cls))
        isiv = TRUE;
    else if (IS_NV(l.cls) && IS_NV(r.cls))
        isiv = FALSE;
    else
        return SP_NO;
    want = isiv ? T_IVB : T_NVB;
    if (stacked) {
        /* the left operand is the target */
        if (l.cls != want || l.kind == VS_CONST)
            return SP_NO;
    }
    else if (!S_targ_ok(cc, o->op_targ, want, &l, &r))
        return SP_NO;

    ex = S_exit(cc, o);
    if (!l.imm) {
        S_load(aTHX_ cc, RSI, &l);
        S_guard(aTHX_ cc, RSI, &l, l.cls, ex);
    }
    if (!r.imm) {
        S_load(aTHX_ cc, RDI, &r);
        S_guard(aTHX_ cc, RDI, &r, r.cls, ex);
    }
    if (stacked) {
        dreg = RSI;
        known = TRUE;           /* guarded as operand */
    }
    else {
        dreg = R8;
        mov_rm(a, R8, R_PAD, 8 * (I32)o->op_targ);
        known = S_ctx_get(&cc->ctx, o->op_targ) == want;
        S_guard_targ(cc, R8, o->op_targ, want, ex);
    }
    if (isiv) {
        S_iv(cc, RAX, RSI, &l);
        S_iv(cc, RCX, RDI, &r);
        switch (o->op_type) {
        case OP_ADD:      alu_rr(a, ALU_ADD, RAX, RCX); break;
        case OP_SUBTRACT: alu_rr(a, ALU_SUB, RAX, RCX); break;
        default:          imul_rr(a, RAX, RCX);
        }
        /* the result is no IV */
        jcc_lab(a, CC_O, ex);
        S_set_iv(cc, dreg, RAX, known);
    }
    else {
        const U32 nv = a_label(a);
        mov_rm(a, RAX, RSI, 0);
        movsd_xm(a, 0, RAX, OFF_XNV);
        mov_rm(a, RCX, RDI, 0);
        movsd_xm(a, 1, RCX, OFF_XNV);
        /* lossless_NV_to_IV of both: the integer op */
        cvttsd2si(a, RAX, 0);
        cvtsi2sd(a, 2, RAX);
        ucomisd(a, 2, 0);
        jcc_lab(a, CC_NE, nv);
        jcc_lab(a, CC_P, nv);
        cvttsd2si(a, RAX, 1);
        cvtsi2sd(a, 2, RAX);
        ucomisd(a, 2, 1);
        jcc_lab(a, CC_NE, nv);
        jcc_lab(a, CC_P, nv);
        jmp_lab(a, ex);
        a_bind(a, nv);
        sse_rr(a, o->op_type == OP_ADD ? SSE_ADD
                : o->op_type == OP_SUBTRACT ? SSE_SUB : SSE_MUL, 0, 1);
        S_set_nv(cc, dreg, known);
    }
    if (stacked) {
        S_pop(cc, 1);
    }
    else {
        S_pop(cc, 2);
        S_push(aTHX_ cc, VS_PAD, o->op_targ, NULL);
        S_ctx_set(&cc->ctx, o->op_targ, want);
    }
    return SP_DONE;
}

static int
S_cmp_cc(const OP *o)
{
    switch (o->op_type) {
    case OP_LT: return CC_L;
    case OP_GT: return CC_G;
    case OP_LE: return CC_LE;
    case OP_GE: return CC_GE;
    case OP_EQ: return CC_E;
    default:    return CC_NE;
    }
}

static void S_seen(bbv_cc *cc, OP *o);

/* pp_lt, ... for two IVs. With a following and, or, cond_expr the
   branch of both ops. */
static int
S_compare(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    OP * const next = o->op_next;
    const bool fuse = next && (next->op_type == OP_AND
        || next->op_type == OP_OR || next->op_type == OP_COND_EXPR)
        && cLOGOPx(next)->op_other && next->op_next;
    const int ccode = S_cmp_cc(o);
    bbv_opnd r, l;
    U32 ex;

    S_opnd(aTHX_ cc, 0, &r);
    S_opnd(aTHX_ cc, 1, &l);
    if (l.cls == C_DEFER || r.cls == C_DEFER)
        return SP_DEFER;
    if (!IS_IV(l.cls) || !IS_IV(r.cls))
        return SP_NO;

    /* the values below the operands are needed on the perl stack */
    S_flush(cc, 2);
    /* for the result */
    if (!fuse)
        S_extend(cc, cc->st.sp + 1);
    ex = S_exit(cc, o);
    if (fuse)
        S_async(aTHX_ cc, ex);
    /* the operands were moved by the flush */
    S_opnd(aTHX_ cc, 0, &r);
    S_opnd(aTHX_ cc, 1, &l);
    if (!l.imm) {
        S_load(aTHX_ cc, RSI, &l);
        S_guard(aTHX_ cc, RSI, &l, l.cls, ex);
    }
    if (!r.imm) {
        S_load(aTHX_ cc, RDI, &r);
        S_guard(aTHX_ cc, RDI, &r, r.cls, ex);
    }
    S_iv(cc, RAX, RSI, &l);
    S_iv(cc, RCX, RDI, &r);
    if (!fuse) {
        S_lea_sv(aTHX_ a, RDX, &PL_sv_no);
        S_lea_sv(aTHX_ a, R8, &PL_sv_yes);
        alu_rr(a, ALU_CMP, RAX, RCX);
        cmov(a, ccode, RDX, R8);
        S_pop(cc, 2);
        S_push_reg(aTHX_ cc, RDX, VS_BOOL);
        return SP_DONE;
    }
    alu_rr(a, ALU_CMP, RAX, RCX);
    S_pop(cc, 2);
    cc->nops++;                 /* the logop */
    S_seen(cc, next);
    switch (next->op_type) {
    case OP_AND:
        /* true: the block of the if or loop, false: stays on the stack,
           for another statement in vain */
        S_branch_jcc(cc, ccode, cLOGOPx(next)->op_other);
        if (!S_is_stmt(next->op_next)) {
            S_extend(cc, cc->st.sp + 1);
            S_lea_sv(aTHX_ a, RDX, &PL_sv_no);
            S_push_reg(aTHX_ cc, RDX, VS_BOOL);
        }
        break;
    case OP_OR:
        S_branch_jcc(cc, ccode ^ 1, cLOGOPx(next)->op_other);
        if (!S_is_stmt(next->op_next)) {
            S_extend(cc, cc->st.sp + 1);
            S_lea_sv(aTHX_ a, RDX, &PL_sv_yes);
            S_push_reg(aTHX_ cc, RDX, VS_BOOL);
        }
        break;
    default:
        S_branch_jcc(cc, ccode, cLOGOPx(next)->op_other);
    }
    S_branch_jmp(cc, next->op_next);
    return SP_END;
}

/* pp_and, pp_or, pp_cond_expr for a bodyless IV */
static int
S_logop(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    bbv_opnd t;
    bbv_stk save;
    U32 ex;

    if (!cLOGOPo->op_other || !o->op_next)
        return SP_NO;
    S_opnd(aTHX_ cc, 0, &t);
    if (t.cls == C_DEFER)
        return SP_DEFER;
    if (t.cls != T_IVB)
        return SP_NO;
    S_flush(cc, 1);
    ex = S_exit(cc, o);
    S_async(aTHX_ cc, ex);
    S_opnd(aTHX_ cc, 0, &t);
    S_load(aTHX_ cc, RSI, &t);
    S_guard(aTHX_ cc, RSI, &t, T_IVB, ex);
    alu_mi(a, ALU_CMP, 8, RSI, OFF_SVU, 0);
    save = cc->st;
    S_pop(cc, 1);
    switch (o->op_type) {
    case OP_AND:
        S_branch_jcc(cc, CC_NE, cLOGOPo->op_other);
        cc->st = save;
        break;
    case OP_OR:
        S_branch_jcc(cc, CC_E, cLOGOPo->op_other);
        cc->st = save;
        break;
    default:
        S_branch_jcc(cc, CC_NE, cLOGOPo->op_other);
    }
    S_flush(cc, 0);
    S_branch_jmp(cc, o->op_next);
    return SP_END;
}

/* pp_preinc, pp_predec, pp_postinc, pp_postdec for a bodyless IV */
static int
S_incdec(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const bool post = o->op_type == OP_POSTINC || o->op_type == OP_POSTDEC;
    const bool inc  = o->op_type == OP_PREINC  || o->op_type == OP_POSTINC;
    bbv_opnd t;
    U32 ex;

    S_opnd(aTHX_ cc, 0, &t);
    if (t.cls == C_DEFER)
        return SP_DEFER;
    if (t.cls != T_IVB)
        return SP_NO;
    if (post && !S_targ_ok(cc, o->op_targ, T_IVB, &t, NULL))
        return SP_NO;
    ex = S_exit(cc, o);
    S_load(aTHX_ cc, RSI, &t);
    S_guard(aTHX_ cc, RSI, &t, T_IVB, ex);
    if (post) {
        const bool known = S_ctx_get(&cc->ctx, o->op_targ) == T_IVB;
        mov_rm(a, R8, R_PAD, 8 * (I32)o->op_targ);
        S_guard_targ(cc, R8, o->op_targ, T_IVB, ex);
        mov_rm(a, RAX, RSI, OFF_SVU);
        mov_rr(a, RCX, RAX);
        alu_ri(a, inc ? ALU_ADD : ALU_SUB, RCX, 1);
        jcc_lab(a, CC_O, ex);
        mov_mr(a, RSI, OFF_SVU, RCX);
        S_set_iv(cc, R8, RAX, known);
        S_pop(cc, 1);
        S_push(aTHX_ cc, VS_PAD, o->op_targ, NULL);
        S_ctx_set(&cc->ctx, o->op_targ, T_IVB);
    }
    else {
        mov_rm(a, RAX, RSI, OFF_SVU);
        alu_ri(a, inc ? ALU_ADD : ALU_SUB, RAX, 1);
        jcc_lab(a, CC_O, ex);
        mov_mr(a, RSI, OFF_SVU, RAX);
    }
    return SP_DONE;
}

/* pp_sassign of a bodyless IV or NV to a scalar of the same type, or an
   IV to a new one */
static int
S_sassign(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    bbv_opnd d, s;
    bool isiv, known;
    U32 ex, same;

    if (o->op_private & (OPpASSIGN_BACKWARDS|OPpASSIGN_CV_TO_GV))
        return SP_NO;
    S_opnd(aTHX_ cc, 0, &d);
    S_opnd(aTHX_ cc, 1, &s);
    if (s.cls == C_DEFER)
        return SP_DEFER;
    if (s.cls == T_IVB)
        isiv = TRUE;
    else if (s.cls == T_NVB)
        isiv = FALSE;
    else
        return SP_NO;
    if (d.kind == VS_CONST || d.kind == VS_BOOL)
        return SP_NO;
    if (d.kind == VS_PAD) {
        const U8 t = S_ctx_get(&cc->ctx, d.slot);
        if (s.kind == VS_PAD && s.slot == d.slot)
            return SP_NO;
        if (t && t != (isiv ? T_IVB : T_NVB))
            return SP_NO;
        known = t != T_UNK;
        if (!known && cc->peek_pad) {
            const SV * const sv = cc->pad0[d.slot];
            if (isiv ? SvTYPE(sv) > SVt_IV : SvTYPE(sv) != SVt_NV)
                return SP_NO;
        }
    }
    else {
        known = FALSE;
        /* the scalar is put below the value */
        S_flush(cc, 0);
    }
    ex = S_exit(cc, o);
    S_opnd(aTHX_ cc, 0, &d);
    S_opnd(aTHX_ cc, 1, &s);
    S_load(aTHX_ cc, RSI, &s);
    S_guard(aTHX_ cc, RSI, &s, s.cls, ex);
    S_load(aTHX_ cc, RDI, &d);
    if (!known) {
        /* sv_setsv_flags: an undef or IV without body gets the flags of
           the IV, an NV is set. Not a readonly scalar or a reference,
           nor the temporary with a warning. */
        mov32_rm(a, RDX, RDI, OFF_FLAGS);
        if (isiv) {
            alu32_ri(a, ALU_AND, RDX, (SVTYPEMASK & ~1U)|SVf_READONLY
                                      |SVf_PROTECT|SVf_ROK|SVs_TEMP);
            jcc_lab(a, CC_NE, ex);
        }
        else {
            alu32_ri(a, ALU_AND, RDX, WNV_MASK|SVs_TEMP);
            alu32_ri(a, ALU_CMP, RDX, WNV_VAL);
            jcc_lab(a, CC_NE, ex);
        }
    }
    /* the same SV, also by an alias, is left as it is */
    same = a_label(a);
    alu_rr(a, ALU_CMP, RSI, RDI);
    jcc_lab(a, CC_E, same);
    if (isiv) {
        mov_rm(a, RAX, RSI, OFF_SVU);
        if (!known) {
            /* SET_SVANY_FOR_BODYLESS_IV */
            lea(a, RCX, RDI, OFF_SVU - OFF_XIV);
            mov_mr(a, RDI, 0, RCX);
        }
        mov_mi32(a, RDI, OFF_FLAGS, SVt_IV|SVf_IOK|SVp_IOK);
        mov_mr(a, RDI, OFF_SVU, RAX);
    }
    else {
        mov_rm(a, RAX, RSI, 0);
        movsd_xm(a, 0, RAX, OFF_XNV);
        S_set_nv(cc, RDI, known);
    }
    a_bind(a, same);
    S_pop(cc, 2);
    if (d.kind == VS_PAD) {
        S_push(aTHX_ cc, VS_PAD, d.slot, NULL);
        S_ctx_set(&cc->ctx, d.slot, isiv ? T_IVB : T_NVB);
    }
    else
        S_push_reg(aTHX_ cc, RDI, VS_REAL);
    return SP_DONE;
}

/* The ops which are compiled without their pp function */
static int
S_special(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    switch (o->op_type) {
    case OP_NEXTSTATE:
        return S_nextstate(aTHX_ cc, o);
    case OP_SETSTATE:
    case OP_KEEPSTATE: {
        bbv_mem m;
        mov_ri(a, RAX, PTR2UV(o));
        m = VAR(curcop, RCX);
        mov_mr(a, m.base, m.disp, RAX);
        return SP_DONE;
    }
    case OP_UNSTACK:
        return S_unstack(aTHX_ cc, o);
    case OP_CONST:
        if (cSVOPo->op_sv)
            S_push(aTHX_ cc, VS_CONST, 0, cSVOPo->op_sv);
        else
            S_push(aTHX_ cc, VS_PAD, o->op_targ, NULL);
        return SP_DONE;
    case OP_PADSV:
        if ((o->op_flags & OPf_MOD)
            && (o->op_private & (OPpLVAL_INTRO|OPpDEREF))) {
            if ((o->op_private & (OPpLVAL_INTRO|OPpDEREF|OPpPAD_STATE))
                != OPpLVAL_INTRO)
                return SP_NO;
            /* my $x: save_clearsv(&PL_curpad[targ]) */
            EMIT_aTHX(a);
            lea(a, ARG1, R_PAD, 8 * (I32)o->op_targ);
            mov_ri(a, RAX, PTR2UV(Perl_save_clearsv));
            call_r(a, RAX);
        }
        S_push(aTHX_ cc, VS_PAD, o->op_targ, NULL);
        return SP_DONE;
    case OP_ADD: case OP_SUBTRACT: case OP_MULTIPLY:
        return S_arith(aTHX_ cc, o);
    case OP_LT: case OP_GT: case OP_LE: case OP_GE: case OP_EQ: case OP_NE:
        return S_compare(aTHX_ cc, o);
    case OP_AND: case OP_OR: case OP_COND_EXPR:
        return S_logop(aTHX_ cc, o);
    case OP_PREINC: case OP_PREDEC: case OP_POSTINC: case OP_POSTDEC:
        return S_incdec(aTHX_ cc, o);
    case OP_SASSIGN:
        return S_sassign(aTHX_ cc, o);
    }
    return SP_NO;
}

/* ------------------------------------------------------------------ */
/* The compiler of a version */

static bbv_block *
S_version_find(const bbv_opinfo *info, const bbv_ctx *ctx)
{
    bbv_block *b;
    for (b = info ? info->versions : NULL; b; b = b->next_ver)
        if (memEQ(&b->ctx, ctx, sizeof(bbv_ctx)))
            return b;
    return NULL;
}

static void
S_seen(bbv_cc *cc, OP *o)
{
    if (cc->nseen == cc->seenalloc) {
        cc->seenalloc = cc->seenalloc ? cc->seenalloc * 2 : 32;
        Renew(cc->ops, cc->seenalloc, OP*);
    }
    cc->ops[cc->nseen++] = o;
}

static void
S_cc_free(bbv_cc *cc)
{
    a_free(&cc->a);
    Safefree(cc->exits);
    Safefree(cc->br);
    Safefree(cc->ops);
}

/* The stub of a branch: calls S_bbv_hit via the trampoline */
static U8 *
S_stub(bbv_branch *br)
{
    U8 * const p = S_code_alloc(16);
    U8 *q = p;
    const U64 v = PTR2UV(br);
    I32 rel;
    int i;
    if (!p)
        return NULL;
    *q++ = 0x48; *q++ = 0xBF;           /* mov rdi, br */
    for (i = 0; i < 8; i++)
        *q++ = (U8)(v >> (8 * i));
    *q++ = 0xE9;                        /* jmp tramp */
    rel = (I32)(bbv_tramp - (q + 4));
    memcpy(q, &rel, 4);
    bbv_stats.stubs++;
    return p;
}

/* Sets the rel32 of the branch to the code */
static void
S_patch(bbv_branch *br, const U8 *code)
{
    const I32 rel = (I32)(code - (br->jmp + 4));
    /* aligned, so atomic for the threads running it */
    *(I32*)br->jmp = rel;
}

/* Places the code of the version blk of the op info: copies it, binds
   its branches to the versions, also to itself, or to new stubs. FALSE
   without memory. */
static bool
S_place(pTHX_ bbv_cc *cc, bbv_region *region, bbv_opinfo *info,
        bbv_block *blk)
{
    bbv_asm * const a = &cc->a;
    U8 *code;
    U32 i;
    bbv_branch *first = NULL, *br;

    for (i = 0; i < a->nfix; i++) {
        const U32 pos = a->fix[i].pos;
        const I32 rel = (I32)(a->lab[a->fix[i].lab] - (pos + 4));
        assert(a->lab[a->fix[i].lab] != BBV_NOLAB);
        memcpy(a->buf + pos, &rel, 4);
    }
    code = S_code_alloc(a->len);
    if (!code)
        return FALSE;
    Copy(a->buf, code, a->len, U8);
    blk->code = code;
    blk->size = a->len;
    blk->next_ver = info->versions;
    info->versions = blk;
    for (i = 0; i < cc->nbr; i++) {
        const bbv_pend * const p = &cc->br[i];
        const bbv_block * const dst = S_version_find(S_op_find(p->op),
                                                     &p->ctx);
        Newxz(br, 1, bbv_branch);
        br->op  = p->op;
        br->ctx = p->ctx;
        br->jmp = code + p->pos;
        br->region = region;
        br->next = first;
        first = br;
        if (dst)
            S_patch(br, dst->code);
        else if ((br->stub = S_stub(br)))
            S_patch(br, br->stub);
        else {
            while ((br = first)) {
                first = br->next;
                S_code_free(br->stub, 16);
                Safefree(br);
            }
            info->versions = blk->next_ver;
            S_code_free(code, a->len);
            return FALSE;
        }
    }
    /* now it cannot fail anymore */
    while ((br = first)) {
        first = br->next;
        br->next = region->branches;
        region->branches = br;
    }
    info->nversions++;
    blk->next = region->blocks;
    region->blocks = blk;
    bbv_stats.bytes += (a->len + 15) & ~(UV)15;
    PERL_UNUSED_CONTEXT;
    return TRUE;
}

#ifdef DEBUGGING
static void
S_dump_ctx(pTHX_ const bbv_ctx *ctx)
{
    static const char * const names[] = { "?", "IVB", "IV", "NVB", "NV" };
    int i;
    for (i = 0; i < BBV_CTX_MAX && ctx->ent[i]; i++)
        PerlIO_printf(Perl_debug_log, " %u:%s", (unsigned)(ctx->ent[i] >> 4),
                      names[ctx->ent[i] & 15]);
    if (ctx->flags & BBV_CTX_GENFIRST)
        PerlIO_printf(Perl_debug_log, " generic");
    if (ctx->flags & BBV_CTX_ATBASE)
        PerlIO_printf(Perl_debug_log, " base");
}
#endif

/* Compiles the version of the block at op for ctx, with the lexicals
   and the stack of this interpreter as it is run now. Locked. Returns
   NULL without memory. */
static bbv_block *
S_compile(pTHX_ bbv_region *region, OP *op, const bbv_ctx *ctx)
{
    bbv_cc cc;
    bbv_asm * const a = &cc.a;
    bbv_block *blk = NULL;
    bbv_opinfo *info;
    OP *o = op;
    bool genfirst = cBOOL(ctx->flags & BBV_CTX_GENFIRST);
    bool ended = FALSE;
    /* TARGi and TARGn check the taint flag: with taint checks all ops
       are called */
    const bool nospecial = cBOOL(TAINTING_get);
    struct {
        OP *op;
        U32 len, nops, nspecial, nseen;
        bbv_stk st;
    } mark;
    U32 i;

    Zero(&cc, 1, bbv_cc);
    cc.region = region;
    cc.start = op;
    cc.ctx = *ctx;
    cc.ctx.flags = 0;
    cc.peek_pad = cc.peek_stack = TRUE;
    cc.low = I32_MAX;
    cc.pad0 = PL_curpad;
    cc.sp0 = PL_stack_sp;
    cc.cxb_valid = cBOOL(ctx->flags & BBV_CTX_ATBASE);
    cc.lab_ret = a_label(a);

    while (!ended) {
        int sp = SP_NO;
        U32 j;
        if (!o) {
            /* the end of a nested run loop */
            S_flush(&cc, 0);
            mov_ri(a, RAX, 0);
            jmp_lab(a, cc.lab_ret);
            break;
        }
        /* the last op with all values on the perl stack */
        for (j = 0; j < (U32)cc.st.nvs; j++)
            if (!cc.st.vs[j].real)
                break;
        if (j == (U32)cc.st.nvs) {
            mark.op = o;
            mark.len = a->len;
            mark.st = cc.st;
            mark.nops = cc.nops;
            mark.nspecial = cc.nspecial;
            mark.nseen = cc.nseen;
        }
        if (cc.nops) {
            /* an op with a version or an entry starts another block, so
               the loops are not unrolled */
            const bbv_opinfo * const oi = S_op_find(o);
            if (o == op || cc.nops >= BBV_MAX_OPS
                || (oi && (oi->versions || oi->thunk))) {
                S_goto(aTHX_ &cc, o);
                break;
            }
        }
        S_seen(&cc, o);
        if (!genfirst && !nospecial)
            sp = S_special(aTHX_ &cc, o);
        genfirst = FALSE;
        switch (sp) {
        case SP_DEFER:
            if (mark.nops && mark.len == a->len) {
                /* Its types are seen when it is run. With the padsv
                   and const ops of its operands, which had no code, so
                   that their values need not be on the perl stack. */
                cc.st = mark.st;
                cc.nops = mark.nops;
                cc.nspecial = mark.nspecial;
                cc.nseen = mark.nseen;
                S_goto(aTHX_ &cc, mark.op);
                ended = TRUE;
                break;
            }
            if (cc.nops) {
                cc.nseen--;
                S_goto(aTHX_ &cc, o);
                ended = TRUE;
                break;
            }
            /* FALLTHROUGH */
        case SP_NO:
            ended = S_generic(aTHX_ &cc, o);
            break;
        case SP_END:
            cc.nspecial++;
            ended = TRUE;
            break;
        default:
            cc.nspecial++;
        }
        cc.nops++;
        o = o->op_next;
    }

    /* the side exits */
    for (i = 0; i < cc.nexits; i++) {
        bbv_exit * const e = &cc.exits[i];
        a_bind(a, e->lab);
        S_flush_stk(aTHX_ &cc, &e->st, 0);
        S_pend(&cc, jmp_patch(a), e->op, &e->ctx, FALSE);
    }
    a_bind(a, cc.lab_ret);
    S_emit_leave(a);
    a_byte(a, 0xC3);

    /* the ops are freed with the region */
    for (i = 0; i < cc.nseen; i++)
        (void)S_op_add(region, cc.ops[i]);
    info = S_op_add(region, op);
    Newxz(blk, 1, bbv_block);
    blk->op = op;
    blk->ctx = *ctx;
    if (!S_place(aTHX_ &cc, region, info, blk)) {
        Safefree(blk);
        S_cc_free(&cc);
        return NULL;
    }
    bbv_stats.versions++;
    bbv_stats.special += cc.nspecial;
    bbv_stats.exits += cc.nexits;

    DEBUG_k({
        Perl_deb(aTHX_ "bbv: compile %s %p with %u ops, %u inline, "
                 "%u exits, %u bytes:", OP_NAME(op), (void*)op,
                 (unsigned)cc.nops, (unsigned)cc.nspecial,
                 (unsigned)cc.nexits, (unsigned)a->len);
        S_dump_ctx(aTHX_ ctx);
        PerlIO_printf(Perl_debug_log, "\n");
    });
    DEBUG_kv({
        PerlIO_printf(Perl_debug_log, "bbv: code at %p:", (void*)blk->code);
        for (i = 0; i < a->len; i++)
            PerlIO_printf(Perl_debug_log, " %02x", blk->code[i]);
        PerlIO_printf(Perl_debug_log, "\n");
    });
    S_cc_free(&cc);
    return blk;
}

/* The op is run interpreted again */
static void
S_unenter(bbv_opinfo *info)
{
    if (info && info->thunk && info->op->op_ppaddr
                               == DPTR2FPTR(Perl_ppaddr_t, info->thunk))
        info->op->op_ppaddr = info->orig;
}

/* Called by the stub of a branch: compiles its version and patches the
   branch to it. Returns the code, or NULL to return br->op to the run
   loop. */
static U8 *
S_bbv_hit(bbv_branch *br, void *interp)
{
#ifdef PERL_IMPLICIT_CONTEXT
    PerlInterpreter * const my_perl = (PerlInterpreter*)interp;
#endif
    bbv_opinfo *info;
    bbv_block *blk;
    U8 *code = NULL;

    BBV_LOCK;
    bbv_stats.hits++;
    info = S_op_find(br->op);
    blk = S_version_find(info, &br->ctx);
    if (!blk) {
        bbv_ctx ctx = br->ctx;
        if (info && info->nversions >= BBV_MAX_VERSIONS) {
            /* too many types seen here: the version for all of them */
            const U32 flags = ctx.flags;
            Zero(&ctx, 1, bbv_ctx);
            ctx.flags = flags;
            blk = S_version_find(info, &ctx);
        }
        if (!blk)
            blk = S_compile(aTHX_ br->region, br->op, &ctx);
    }
    if (blk) {
        /* a version for less known types runs it too */
        code = blk->code;
        S_patch(br, code);
    }
    else
        S_unenter(S_op_find(br->op));
    BBV_UNLOCK;
#ifndef PERL_IMPLICIT_CONTEXT
    PERL_UNUSED_ARG(interp);
#endif
    return code;
}

/* Maps the executable memory with the trampoline of the stubs. Locked. */
static bool
S_init(pTHX)
{
    bbv_asm a;
    const char *env;
    Size_t mb = BBV_ARENA_MB;
    U32 fail;
    UV uv;

    if (bbv_arena)
        return TRUE;
    if (bbv_failed)
        return FALSE;
    env = PerlEnv_getenv("PERL_JIT_MEM");
    if (env && Perl_grok_atoUV(env, &uv, NULL) && uv > 0 && uv <= 1024)
        mb = (Size_t)uv;
    bbv_arena_size = mb << 20;
    bbv_arena = (U8*)mmap(NULL, bbv_arena_size,
                          PROT_READ|PROT_WRITE|PROT_EXEC,
                          MAP_PRIVATE|MAP_ANONYMOUS
#ifdef MAP_NORESERVE
                          |MAP_NORESERVE
#endif
                          , -1, 0);
    if (bbv_arena == (U8*)MAP_FAILED) {
        bbv_arena = NULL;
        bbv_failed = TRUE;
        return FALSE;
    }
    bbv_arena_top = 0;

    /* rdi = the branch. The frame is aligned as in a version. */
    Zero(&a, 1, bbv_asm);
    push_r(&a, RDI);
    push_r(&a, RDI);
    mov_rr(&a, RSI, R_INTERP);
    mov_ri(&a, RAX, PTR2UV(S_bbv_hit));
    call_r(&a, RAX);
    pop_r(&a, RDI);
    pop_r(&a, RDI);
    a_rex(&a, 1, RAX, RAX); a_byte(&a, 0x85); a_rr(&a, RAX, RAX);
    fail = jcc_short(&a, CC_E);
    jmp_r(&a, RAX);
    a_short_bind(&a, fail);
    /* no memory: the op is interpreted */
    mov_rm(&a, RAX, RDI, (I32)offsetof(bbv_branch, op));
    S_emit_leave(&a);
    a_byte(&a, 0xC3);
    bbv_tramp = S_code_alloc(a.len);
    Copy(a.buf, bbv_tramp, a.len, U8);
    a_free(&a);
    PERL_UNUSED_CONTEXT;
    return TRUE;
}

/* Makes o an entry of the jitted code: its op_ppaddr sets up the frame
   and jumps to its version with the empty context. Locked. */
static bool
S_entry(pTHX_ bbv_region *region, OP *o)
{
    bbv_asm a;
    bbv_opinfo *info;
    bbv_branch *br;
    bbv_mem m;
    U32 pos;
    U8 *thunk;

    if (!o || S_is_dynamic(o))
        return TRUE;
    info = S_op_find(o);
    if (info && (info->thunk || info->region != region))
        return TRUE;
    Zero(&a, 1, bbv_asm);
    push_r(&a, R_INTERP);
    push_r(&a, R_PAD);
    push_r(&a, R15);
#ifdef PERL_IMPLICIT_CONTEXT
    mov_rr(&a, R_INTERP, RDI);
#else
    mov_ri(&a, R_INTERP, PTR2UV(BBV_ANCHOR));
#endif
    m = S_var(aTHX_ &a, &PL_curpad, RAX);
    mov_rm(&a, R_PAD, m.base, m.disp);
    pos = jmp_patch(&a);
    thunk = S_code_alloc(a.len);
    Newxz(br, 1, bbv_branch);
    br->op = o;
    br->region = region;
    if (thunk)
        br->stub = S_stub(br);
    if (!thunk || !br->stub) {
        S_code_free(thunk, a.len);
        Safefree(br);
        a_free(&a);
        return FALSE;
    }
    Copy(a.buf, thunk, a.len, U8);
    br->jmp = thunk + pos;
    S_patch(br, br->stub);
    br->next = region->branches;
    region->branches = br;
    info = S_op_add(region, o);
    info->thunk = thunk;
    info->thunksize = a.len;
    info->orig = o->op_ppaddr;
    o->op_ppaddr = DPTR2FPTR(Perl_ppaddr_t, thunk);
    bbv_stats.entries++;
    bbv_stats.bytes += (a.len + 15) & ~(UV)15;
    a_free(&a);
    return TRUE;
}

/* Frees the code of a region. With restore the entries, but not the
   freed op, are interpreted again. Locked. */
static void
S_region_free(pTHX_ bbv_region *region, const OP *freed, const bool restore)
{
    bbv_opinfo *info;
    bbv_block *blk;
    bbv_branch *br;
    DEBUG_k(Perl_deb(aTHX_ "bbv: free the code of the optree at %p\n",
                     (void*)region->root));
    while ((info = region->ops)) {
        region->ops = info->next;
        if (restore && info->op != freed)
            S_unenter(info);
        S_code_free(info->thunk, info->thunksize);
        S_op_delete(info->op);
        Safefree(info);
    }
    while ((blk = region->blocks)) {
        region->blocks = blk->next;
        S_code_free(blk->code, blk->size);
        Safefree(blk);
    }
    while ((br = region->branches)) {
        region->branches = br->next;
        S_code_free(br->stub, 16);
        Safefree(br);
    }
    *region->prevp = region->next;
    if (region->next)
        region->next->prevp = region->prevp;
    Safefree(region);
    PERL_UNUSED_CONTEXT;
}

/* The backend of jit_compile: prepares the optree at root for the jit,
   with the entries at start, after the calls and at the loops. The
   code is compiled when it is run. */
static bool
S_bbv_compile(pTHX_ OP *root, OP *start)
{
    bbv_region *region;
    OP **stack;
    Size_t sp = 0, salloc = 64;
    bool ok;

    BBV_LOCK;
    if (!S_init(aTHX)) {
        BBV_UNLOCK;
        Perl_ck_warner_d(aTHX_ packWARN(WARN_INTERNAL),
                         "Cannot map executable memory for the bbv jit");
        return FALSE;
    }
    if (S_op_find(start)) {
        BBV_UNLOCK;
        return TRUE;
    }
    Newxz(region, 1, bbv_region);
    region->root = root;
    region->next = bbv_regions;
    region->prevp = &bbv_regions;
    if (bbv_regions)
        bbv_regions->prevp = &region->next;
    bbv_regions = region;
    bbv_stats.regions++;

    ok = S_entry(aTHX_ region, start);
    Newx(stack, salloc, OP*);
    stack[sp++] = root;
    while (sp && ok) {
        OP * const o = stack[--sp];
        OP *kid;
        switch (o->op_type) {
        case OP_UNSTACK:
            /* a hot loop continues here */
            ok = S_entry(aTHX_ region, o);
            break;
        case OP_ENTERSUB: case OP_ENTERXSSUB: case OP_ENTERFFI:
        case OP_ENTEREVAL: case OP_REQUIRE: case OP_DOFILE:
        case OP_LEAVETRY:
            /* the run loop continues here after the call or a die */
            ok = S_entry(aTHX_ region, o->op_next);
            break;
        case OP_SORT:
            if ((o->op_flags & (OPf_STACKED|OPf_SPECIAL))
                            == (OPf_STACKED|OPf_SPECIAL)) {
                /* the sort block, as PL_sortcop in pp_sort */
                OP * const nullop = OpSIBLING(cLISTOPo->op_first);
                if (nullop)
                    ok = S_entry(aTHX_ region, nullop->op_next);
            }
            break;
        default:
            if (OP_CLASS(o) == OA_LOOP) {
                /* the targets of next, redo and last */
                ok = S_entry(aTHX_ region, cLOOPo->op_nextop)
                  && S_entry(aTHX_ region, cLOOPo->op_redoop)
                  && (!cLOOPo->op_lastop
                      || S_entry(aTHX_ region, cLOOPo->op_lastop->op_next));
            }
        }
        if (!(o->op_flags & OPf_KIDS))
            continue;
        for (kid = cUNOPo->op_first; kid; kid = OpSIBLING(kid)) {
            /* the last kid of an unrolled loop is the original loop,
               never executed, see S_unroll_loop in op.c */
            if (!OpHAS_SIBLING(kid) && o->op_type == OP_NULL
                && o->op_targ == OP_LEAVELOOP && (o->op_flags & OPf_SPECIAL))
                break;
            if (sp == salloc) {
                salloc *= 2;
                Renew(stack, salloc, OP*);
            }
            stack[sp++] = kid;
        }
    }
    Safefree(stack);
    DEBUG_k(Perl_deb(aTHX_ "bbv: optree at %p from %s %p%s\n", (void*)root,
                     OP_NAME(start), (void*)start,
                     ok ? "" : ": no memory"));
    if (!ok)
        S_region_free(aTHX_ region, NULL, TRUE);
    BBV_UNLOCK;
    return ok;
}

/* Frees the code of a freed optree, called for every freed op */
static void
S_bbv_freeop(pTHX_ OP *o)
{
    bbv_opinfo *info;
    if (!bbv_tbl_used)
        return;
    BBV_LOCK;
    info = S_op_find(o);
    if (info)
        S_region_free(aTHX_ info->region, o, TRUE);
    BBV_UNLOCK;
}

/* Frees all jitted code, at the end of perl_destruct. The ops may be
   freed already. */
static void
S_bbv_destroy(pTHX)
{
    BBV_LOCK;
    while (bbv_regions)
        S_region_free(aTHX_ bbv_regions, NULL, FALSE);
    while (bbv_holes) {
        bbv_hole * const h = bbv_holes;
        bbv_holes = h->next;
        Safefree(h);
    }
    Safefree(bbv_tbl);
    bbv_tbl = NULL;
    bbv_tbl_used = 0;
    if (bbv_arena)
        munmap(bbv_arena, bbv_arena_size);
    bbv_arena = NULL;
    bbv_tramp = NULL;
    BBV_UNLOCK;
}

#endif /* USE_BBVJIT */

MODULE = jit::bbv		PACKAGE = jit::bbv

PROTOTYPES: DISABLE

BOOT:
#if defined(USE_BBVJIT) && !defined(PERL_IS_MINIPERL)
#  ifdef USE_ITHREADS
    MUTEX_INIT(&bbv_mutex);
#  endif
    jit_register(S_bbv_compile, S_bbv_freeop, S_bbv_destroy);
#endif

bool
supported()
    CODE:
#if defined(USE_BBVJIT) && !defined(PERL_IS_MINIPERL)
        RETVAL = TRUE;
#else
        RETVAL = FALSE;
#endif
    OUTPUT:
        RETVAL

void
stats()
    PPCODE:
    {
        HV * const hv = newHV();
#if defined(USE_BBVJIT) && !defined(PERL_IS_MINIPERL)
        BBV_LOCK;
        (void)hv_stores(hv, "regions",  newSVuv(bbv_stats.regions));
        (void)hv_stores(hv, "entries",  newSVuv(bbv_stats.entries));
        (void)hv_stores(hv, "versions", newSVuv(bbv_stats.versions));
        (void)hv_stores(hv, "stubs",    newSVuv(bbv_stats.stubs));
        (void)hv_stores(hv, "hits",     newSVuv(bbv_stats.hits));
        (void)hv_stores(hv, "exits",    newSVuv(bbv_stats.exits));
        (void)hv_stores(hv, "inline",   newSVuv(bbv_stats.special));
        (void)hv_stores(hv, "calls",    newSVuv(bbv_stats.generic));
        (void)hv_stores(hv, "bytes",    newSVuv(bbv_stats.bytes));
        (void)hv_stores(hv, "freed",    newSVuv(bbv_stats.freed));
        (void)hv_stores(hv, "used",     newSVuv(bbv_arena_top));
        BBV_UNLOCK;
#endif
        mXPUSHs(newRV_noinc(MUTABLE_SV(hv)));
        XSRETURN(1);
    }
