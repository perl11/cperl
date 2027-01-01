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
 * It emits the code itself, without any library: for x86-64 with the
 * SysV ABI (x86_64.h) and for arm64 on linux (aarch64.h).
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

/* All data of the jit is process global, as the optrees: a block is
   compiled by the thread which runs it first, and freed by the one
   which frees its optree. So it is not in the memory pool of an
   interpreter (panic: free from wrong pool). */
#define BBV_NEW(p, n, t) \
    ((p) = (t *)PerlMemShared_malloc((n) * sizeof(t)))
#define BBV_NEWZ(p, n, t) \
    ((p) = (t *)PerlMemShared_calloc((n), sizeof(t)))
#define BBV_RENEW(p, n, t) \
    ((p) = (t *)((p) ? PerlMemShared_realloc((p), (n) * sizeof(t)) \
                     : PerlMemShared_malloc((n) * sizeof(t))))
#define BBV_FREE(p) \
    STMT_START { if (p) PerlMemShared_free(p); } STMT_END

#define BBV_VS_MAX        16    /* the virtual stack */
#define BBV_CTX_MAX       8     /* typed lexicals in a context */
#define BBV_MAX_OPS       128   /* per block */
#define BBV_MAX_VERSIONS  5     /* per op, then the empty context */
#define BBV_ARENA_MB      16    /* default of PERL_JIT_MEM */

/* ------------------------------------------------------------------ */
/* The assembler */

struct bbv_fix { U32 pos, lab; };

typedef struct {
    U8 *buf;
    U32 len, alloc;
    U32 *lab;                   /* the positions of the local labels */
    U32 nlab, laballoc;
    struct bbv_fix *fix;        /* the jumps to a local label */
    U32 nfix, fixalloc;
} bbv_asm;

#define BBV_NOLAB ((U32)-1)

static void
a_byte(bbv_asm *a, const U8 b)
{
    if (a->len == a->alloc) {
        a->alloc = a->alloc ? a->alloc * 2 : 256;
        BBV_RENEW(a->buf, a->alloc, U8);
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

/* Local labels: a_label is a new one, a_bind binds it to the current
   position. a_fixup records the offset to it, which follows, to be set
   by a_resolve of the backend. */
static U32
a_label(bbv_asm *a)
{
    if (a->nlab == a->laballoc) {
        a->laballoc = a->laballoc ? a->laballoc * 2 : 16;
        BBV_RENEW(a->lab, a->laballoc, U32);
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
        BBV_RENEW(a->fix, a->fixalloc, struct bbv_fix);
    }
    a->fix[a->nfix].pos = a->len;
    a->fix[a->nfix].lab = lab;
    a->nfix++;
}

static void
a_free(bbv_asm *a)
{
    BBV_FREE(a->buf);
    BBV_FREE(a->lab);
    BBV_FREE(a->fix);
}

/* The backend: the registers and the instructions e_* of the compiler.

   R_INTERP and R_PAD are callee-saved, set by e_enter in the entry
   thunk, restored by e_leave. R_T0 to R_T5, R_SV0 and R_SV1 are scratch
   registers, clobbered by a call. R_ARG0 to R_ARG3 are the arguments of
   a C function, R_RET its result, and the result of the jitted code.
   They may overlap with the scratch registers, so the arguments are
   set last, in their order. F0 to F2 are floating point registers.

   A memory operand is base + disp, with any I32 as disp. The
   instructions with a 32 are 32-bit, the others 64-bit:
     e_li(r, imm)  e_mov(d, s)  e_ld(r, base, disp)  e_st(base, disp, r)
     e_ld32, e_ld32s: zero and sign extended
     e_st32i(base, disp, imm)  e_st8i(base, disp, imm)
     e_lea(r, base, disp)  e_lea8(r, base, index): base + index * 8
     e_add_m(r, base, disp)  e_mul_ri(d, s, imm)
     e_or32i_m(base, disp, imm)
     e_arith(optype, d, s, lab): d = d op s as OP_ADD, OP_SUBTRACT or
       OP_MULTIPLY, jumps to lab with an overflow
     e_incdec(r, inc, lab): r += 1 or -1, jumps to lab with an overflow
     e_arith_w(optype, d, s): d = d op s, which wraps around
     e_divrem(rem, s): R_T0 = R_T0 / s, or R_T0 % s with rem, signed as
       in C. s is not 0, nor -1 with IV_MIN. Clobbers R_T2.
     e_neg(r)  e_not(r)  e_xor(d, s)
     e_shl_i(r, n)  e_shr_i(r, n): logical shifts with 0 < n < 64
   The comparisons, followed by e_jcc, e_jcc_patch, e_jcc_fwd or e_cmov
   with a condition BC_*, inverted by BC_NOT:
     e_cmp(r1, r2)  e_cmp_m(r, base, disp)  e_cmp32_m(r, base, disp)
     e_cmp32i(r, imm)  e_cmpz_m(size, base, disp): with 0
     e_and32i(r, imm): r &= imm, BC_EQ if 0
   Floating point:
     e_fld(f, base, disp)  e_fst(base, disp, f)
     e_farith(optype, f1, f2): f1 = f1 op f2
     e_fnotint(f, lab): jumps to lab if f is no integer in an IV.
       Clobbers R_T0 and F2.
     e_farith also with OP_DIVIDE  e_fsqrt(f)
     e_fmov_g(f, r)  e_gmov_f(r, f): the bits of a double
     e_fcmp_set(optype, r, f1, f2): r = f1 op f2 ? 1 : 0 as OP_LT to
       OP_NE, false with a NaN but for OP_NE. Clobbers F2.
   Jumps and calls:
     e_jmp(lab)  e_jcc(cc, lab): to a local label
     e_jcc_fwd(cc), e_bind_fwd(from): a short forward jump
     e_jmp_patch()  e_jcc_patch(cc): to another version, return the
       position for a_patch, which is atomic for the threads running it
     e_call(addr)  e_call_m(base, disp)
     e_jmp_abs(addr)  e_jmp_m(base, disp): tail calls, after e_leave
     e_enter()  e_leave()  e_ret()
   And:
     a_resolve(a): binds the jumps to the local labels
     a_patch(jmp, code): sets the target of a patched jump
     a_stub(p, br, tramp): the BBV_STUB_SIZE bytes of a stub at p, which
       calls the trampoline with the branch br
     a_tramp(a, hit, off_op): the trampoline, calls hit(br, R_INTERP) and
       jumps to its result, or returns the OP* at off_op of br if NULL
     a_flush(p, len): after the code at p was written */
#if defined(__x86_64__)
#  include "x86_64.h"
#elif defined(__aarch64__)
#  include "aarch64.h"
#else
#  error "no bbv jit backend for this CPU"
#endif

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
    U8 *jmp;                    /* the jump to patch, see a_patch */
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
        BBV_NEWZ(bbv_tbl, bbv_tbl_max + 1, bbv_opinfo*);
    }
    else if (bbv_tbl_used * 2 > bbv_tbl_max) {
        bbv_opinfo ** const old = bbv_tbl;
        const Size_t oldmax = bbv_tbl_max;
        Size_t j;
        bbv_tbl_max = bbv_tbl_max * 2 + 1;
        BBV_NEWZ(bbv_tbl, bbv_tbl_max + 1, bbv_opinfo*);
        for (j = 0; j <= oldmax; j++) {
            if (old[j]) {
                i = BBV_HASH(old[j]->op) & bbv_tbl_max;
                while (bbv_tbl[i])
                    i = (i + 1) & bbv_tbl_max;
                bbv_tbl[i] = old[j];
            }
        }
        BBV_FREE(old);
    }
    BBV_NEWZ(info, 1, bbv_opinfo);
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
                BBV_FREE(h);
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
    BBV_NEW(n, 1, bbv_hole);
    n->off = off;
    n->size = size;
    n->next = h;
    *hp = n;
    /* merge with the next and the previous hole */
    if (h && n->off + n->size == h->off) {
        n->size += h->size;
        n->next = h->next;
        BBV_FREE(h);
    }
    if (hp != &bbv_holes) {
        bbv_hole * const prev = (bbv_hole*)((char*)hp
                                            - offsetof(bbv_hole, next));
        if (prev->off + prev->size == n->off) {
            prev->size += n->size;
            prev->next = n->next;
            BBV_FREE(n);
            n = prev;
        }
    }
    /* and with the unused end */
    if (n->off + n->size == bbv_arena_top) {
        bbv_arena_top = n->off;
        for (hp = &bbv_holes; *hp != n; hp = &(*hp)->next)
            ;
        *hp = NULL;
        BBV_FREE(n);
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
        e_li(a, tmp, PTR2UV(p));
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
        e_lea(a, reg, m.base, m.disp);
}

/* The arguments of a perl function: aTHX first, then R_PARG0 to
   R_PARG2 */
#ifdef PERL_IMPLICIT_CONTEXT
#  define EMIT_aTHX(a) e_mov(a, R_ARG0, R_INTERP)
#  define R_PARG0 R_ARG1
#  define R_PARG1 R_ARG2
#  define R_PARG2 R_ARG3
#else
#  define EMIT_aTHX(a) NOOP
#  define R_PARG0 R_ARG0
#  define R_PARG1 R_ARG1
#  define R_PARG2 R_ARG2
#endif

/* ------------------------------------------------------------------ */
/* The state of the compiler */

/* An entry of the virtual stack. The native ops of pp_type.c pass raw
   values on the stack, no SVs: VS_NPAD is the raw IV or NV of the
   lexical in slot, which is of the class cls, read when it is needed.
   VS_NCONST is the raw IV or NV (with the cls T_NV) of the constant.
   On the perl stack they are VS_REAL. */
enum { VS_PAD, VS_CONST, VS_BOOL, VS_REAL, VS_NPAD, VS_NCONST };
typedef struct {
    U8 kind;
    bool real;          /* it is on the perl stack */
    U8 cls;             /* VS_NPAD, VS_NCONST */
    PADOFFSET slot;     /* VS_PAD, VS_NPAD */
    SV *sv;             /* VS_CONST, VS_NCONST */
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
    U32 lab_ret;        /* returns R_RET to the run loop */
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
    case VS_NPAD:
    case VS_NCONST:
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
    e_li(a, R_PARG0, (U64)(off - st->sp));
    e_call(a, PTR2UV(S_bbv_hwm));
#endif
    m = VAR(stack_sp, R_T0);
    e_ld(a, R_T0, m.base, m.disp);
#ifndef STRESS_REALLOC
    e_lea(a, R_T1, R_T0, 8 * (off - st->sp));
    m = VAR(stack_max, R_T2);
    e_cmp_m(a, R_T1, m.base, m.disp);
    ok = e_jcc_fwd(a, BC_LS);
#endif
    /* stack_grow(sp, sp, n) */
    EMIT_aTHX(a);
    e_mov(a, R_PARG0, R_T0);
    e_mov(a, R_PARG1, R_T0);
    e_li(a, R_PARG2, (U64)(off - st->sp));
    e_call(a, PTR2UV(Perl_stack_grow));
#ifndef STRESS_REALLOC
    e_bind_fwd(a, ok);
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
        e_ld(a, reg, R_PAD, 8 * (I32)p->slot);
    else if (p->kind == VS_CONST)
        e_li(a, reg, PTR2UV(p->sv));
    else {
        const bbv_mem m = VAR(stack_sp, reg);
        e_ld(a, reg, m.base, m.disp);
        e_ld(a, reg, reg, 8 * (p->off - cc->st.sp));
    }
}

/* reg = the raw IV, or the bits of the NV, of the SV in sv of the class
   cls */
static void
S_raw(bbv_asm *a, const int reg, const int sv, const U8 cls)
{
    if (cls == T_IVB)
        e_ld(a, reg, sv, OFF_SVU);
    else {
        e_ld(a, reg, sv, 0);
        e_ld(a, reg, reg, IS_NV(cls) ? OFF_XNV : OFF_XIV);
    }
}

/* The raw value of a constant, which the compiler converted */
static U64
S_nconst(const bbv_vs *v)
{
    if (v->cls == T_NV) {
        union { NV nv; U64 u; } u;
        u.nv = SvNVX(v->sv);
        return u.u;
    }
    return (U64)SvIVX(v->sv);
}

/* reg = the value of the entry, which is not on the perl stack */
static void
S_load_vs(bbv_asm *a, const int reg, const bbv_vs *v)
{
    switch (v->kind) {
    case VS_PAD:
        e_ld(a, reg, R_PAD, 8 * (I32)v->slot);
        break;
    case VS_NPAD:
        e_ld(a, reg, R_PAD, 8 * (I32)v->slot);
        S_raw(a, reg, reg, v->cls);
        break;
    case VS_NCONST:
        e_li(a, reg, S_nconst(v));
        break;
    default:
        e_li(a, reg, PTR2UV(v->sv));
    }
}

/* Puts the entries of the virtual stack, but the keep top ones, on the
   perl stack, and sets PL_stack_sp to the top of them. Clobbers R_T0,
   R_T1, and all scratch registers when the stack grows. */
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
    m = VAR(stack_sp, R_T0);
    for (j = 0; j < n; j++) {
        bbv_vs * const v = &st->vs[j];
        const I32 off = st->base + j + 1;
        if (v->real)
            continue;
        if (!loaded) {
            e_ld(a, R_T0, m.base, m.disp);
            loaded = TRUE;
        }
        S_load_vs(a, R_T1, v);
        e_st(a, R_T0, 8 * (off - st->sp), R_T1);
        v->real = TRUE;
        if (v->kind >= VS_NPAD)
            v->kind = VS_REAL;
        if (off < cc->low)
            cc->low = off;
    }
    if (top != st->sp) {
        if (!loaded)
            e_ld(a, R_T0, m.base, m.disp);
        e_lea(a, R_T0, R_T0, 8 * (top - st->sp));
        m = VAR(stack_sp, R_T1);
        e_st(a, m.base, m.disp, R_T0);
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
    v->cls  = 0;
    v->slot = slot;
    v->sv   = sv;
}

/* a raw value, see VS_NPAD */
static void
S_push_n(pTHX_ bbv_cc *cc, const U8 kind, const PADOFFSET slot, SV *sv,
         const U8 cls)
{
    S_push(aTHX_ cc, kind, slot, sv);
    cc->st.vs[cc->st.nvs - 1].cls = cls;
}

/* Pushes the raw value in reg on the perl stack, which is allocated up
   to it, without setting PL_stack_sp. Clobbers R_T5. */
static void
S_push_raw(pTHX_ bbv_cc *cc, const int reg)
{
    bbv_asm * const a = &cc->a;
    const I32 off = cc->st.base + cc->st.nvs + 1;
    const bbv_mem m = VAR(stack_sp, R_T5);
    bbv_vs *v;
    assert(cc->st.nvs < BBV_VS_MAX);
    assert(off <= cc->st.ext);
    e_ld(a, R_T5, m.base, m.disp);
    e_st(a, R_T5, 8 * (off - cc->st.sp), reg);
    if (off < cc->low)
        cc->low = off;
    v = &cc->st.vs[cc->st.nvs++];
    Zero(v, 1, bbv_vs);
    v->kind = VS_REAL;
    v->real = TRUE;
}

/* Pushes the SV in reg on the perl stack. All entries are on it, and
   it is allocated, see S_extend. Clobbers R_T4 and R_T5. */
static void
S_push_reg(pTHX_ bbv_cc *cc, const int reg, const U8 kind)
{
    bbv_asm * const a = &cc->a;
    const I32 off = cc->st.base + cc->st.nvs + 1;
    bbv_mem m = VAR(stack_sp, R_T5);
    bbv_vs *v;
    assert(cc->st.nvs < BBV_VS_MAX);
    assert(off <= cc->st.ext);
    e_ld(a, R_T5, m.base, m.disp);
    e_st(a, R_T5, 8 * (off - cc->st.sp), reg);
    if (off != cc->st.sp) {
        e_lea(a, R_T5, R_T5, 8 * (off - cc->st.sp));
        m = VAR(stack_sp, R_T4);
        e_st(a, m.base, m.disp, R_T5);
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
        BBV_RENEW(cc->exits, cc->exitalloc, bbv_exit);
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
        BBV_RENEW(cc->br, cc->bralloc, bbv_pend);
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
    S_pend(cc, e_jmp_patch(&(cc)->a), o, &(cc)->ctx, TRUE)
#define S_branch_jcc(cc, ccode, o) \
    S_pend(cc, e_jcc_patch(&(cc)->a, ccode), o, &(cc)->ctx, TRUE)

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
   R_T2. */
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
    e_ld32(a, R_T2, reg, OFF_FLAGS);
    e_and32i(a, R_T2, mask);
    e_cmp32i(a, R_T2, val);
    e_jcc(a, BC_NE, ex);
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
        e_li(a, reg, (U64)SvIVX(p->sv));
    else if (p->cls == T_IVB)
        e_ld(a, reg, sv, OFF_SVU);
    else {
        e_ld(a, reg, sv, 0);
        e_ld(a, reg, reg, OFF_XIV);
    }
}

/* PERL_ASYNC_CHECK: exits with a pending signal */
static void
S_async(pTHX_ bbv_cc *cc, const U32 ex)
{
    bbv_asm * const a = &cc->a;
    const bbv_mem m = VAR(sig_pending, R_T2);
    e_cmpz_m(a, 4, m.base, m.disp);
    e_jcc(a, BC_NE, ex);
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
    e_li(a, R_T0, PTR2UV(o));
    m = VAR(op, R_T1);
    e_st(a, m.base, m.disp, R_T0);
    EMIT_aTHX(a);
    if (S_is_tail(o)) {
        /* nothing of this code runs after it */
        e_leave(a);
        if (dyn)
            e_jmp_m(a, R_T0, (I32)offsetof(OP, op_ppaddr));
        else
            e_jmp_abs(a, PTR2UV(pp));
        return TRUE;
    }
    if (dyn)
        e_call_m(a, R_T0, (I32)offsetof(OP, op_ppaddr));
    else
        e_call(a, PTR2UV(pp));
    m = VAR(curpad, R_T1);
    e_ld(a, R_PAD, m.base, m.disp);
    S_reset(cc, S_is_pure(o));

    /* the next op is in R_RET */
    e_li(a, R_T1, PTR2UV(o->op_next));
    e_cmp(a, R_RET, R_T1);
    if (OP_CLASS(o) == OA_LOGOP && cLOGOPo->op_other
        && cLOGOPo->op_other != o->op_next) {
        S_branch_jcc(cc, BC_EQ, o->op_next);
        e_li(a, R_T1, PTR2UV(cLOGOPo->op_other));
        e_cmp(a, R_RET, R_T1);
        S_branch_jcc(cc, BC_EQ, cLOGOPo->op_other);
        e_jmp(a, cc->lab_ret);
        return TRUE;
    }
    /* another op, e.g. the first of a called sub: back to the run loop */
    e_jcc(a, BC_NE, cc->lab_ret);
    return FALSE;
}

/* R_T1 = CX_CUR(). Clobbers R_T0. */
static void
S_emit_cx(pTHX_ bbv_cc *cc)
{
    bbv_asm * const a = &cc->a;
    const bbv_mem m = VAR(curstackinfo, R_T0);
    e_ld(a, R_T0, m.base, m.disp);
    e_ld32s(a, R_T1, R_T0, (I32)offsetof(PERL_SI, si_cxix));
    e_mul_ri(a, R_T1, R_T1, (I32)sizeof(PERL_CONTEXT));
    e_add_m(a, R_T1, R_T0, (I32)offsetof(PERL_SI, si_cxstack));
}

/* TAINT_NOT; PL_stack_sp = PL_stack_base + cx->blk_oldsp. cx: it is in
   R_T1. */
static void
S_emit_stmt(pTHX_ bbv_cc *cc, const bool cx)
{
    bbv_asm * const a = &cc->a;
    bbv_mem m;
#ifndef NO_TAINT_SUPPORT
    m = VAR(tainted, R_T0);
    e_st8i(a, m.base, m.disp, 0);
#endif
    if (cc->cxb_valid) {
        /* the base is known since the last statement */
        if (cc->st.sp != cc->cxb) {
            m = VAR(stack_sp, R_T2);
            e_ld(a, R_T0, m.base, m.disp);
            e_lea(a, R_T0, R_T0, 8 * (cc->cxb - cc->st.sp));
            e_st(a, m.base, m.disp, R_T0);
        }
    }
    else {
        if (!cx)
            S_emit_cx(aTHX_ cc);
        e_ld32s(a, R_T1, R_T1, (I32)offsetof(PERL_CONTEXT, blk_oldsp));
        m = VAR(stack_base, R_T2);
        e_ld(a, R_T2, m.base, m.disp);
        e_lea8(a, R_T2, R_T2, R_T1);
        m = VAR(stack_sp, R_T0);
        e_st(a, m.base, m.disp, R_T2);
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
    bbv_mem m = VAR(tmps_ix, R_T0);
    e_ld(a, R_T0, m.base, m.disp);
    m = VAR(tmps_floor, R_T2);
    e_cmp_m(a, R_T0, m.base, m.disp);
    e_jcc(a, BC_GT, ex);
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
    e_li(a, R_T0, PTR2UV(o));
    m = VAR(curcop, R_T1);
    e_st(a, m.base, m.disp, R_T0);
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
        m = VAR(savestack_ix, R_T0);
        e_ld32(a, R_T0, m.base, m.disp);
        e_cmp32_m(a, R_T0, R_T1,
                 (I32)offsetof(PERL_CONTEXT, blk_oldsaveix));
        e_jcc(a, BC_GT, ex);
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
    e_ld32(a, R_T2, reg, OFF_FLAGS);
    e_and32i(a, R_T2, want == T_IVB ? WIV_MASK : WNV_MASK);
    e_cmp32i(a, R_T2, want == T_IVB ? WIV_VAL : WNV_VAL);
    e_jcc(a, BC_NE, ex);
}

/* Sets the SV in reg, a target as checked by S_guard_targ, to the IV in
   val. known: it has IOK already. */
static void
S_set_iv(bbv_cc *cc, const int reg, const int val, const bool known)
{
    bbv_asm * const a = &cc->a;
    if (!known)
        e_or32i_m(a, reg, OFF_FLAGS, SVf_IOK|SVp_IOK);
    e_st(a, reg, OFF_SVU, val);
}

/* and to the NV in F0. Clobbers R_T0. */
static void
S_set_nv(bbv_cc *cc, const int reg, const bool known)
{
    bbv_asm * const a = &cc->a;
    if (!known)
        e_or32i_m(a, reg, OFF_FLAGS, SVf_NOK|SVp_NOK);
    e_ld(a, R_T0, reg, 0);
    e_fst(a, R_T0, OFF_XNV, F0);
}

/* Before a lexical is set: the raw values of the lexicals below the
   keep top entries are read, on the perl stack. Clobbers R_T0, R_T1,
   and all scratch registers when the stack grows. */
static void
S_nspill(pTHX_ bbv_cc *cc, const int keep)
{
    bbv_asm * const a = &cc->a;
    const I32 n = cc->st.nvs - keep;
    bool loaded = FALSE;
    I32 j;
    bbv_mem m;
    for (j = 0; j < n; j++)
        if (cc->st.vs[j].kind == VS_NPAD && !cc->st.vs[j].real)
            break;
    if (j >= n)
        return;
    S_extend(cc, cc->st.base + n);
    m = VAR(stack_sp, R_T0);
    for (; j < n; j++) {
        bbv_vs * const v = &cc->st.vs[j];
        const I32 off = cc->st.base + j + 1;
        if (v->kind != VS_NPAD || v->real)
            continue;
        if (!loaded) {
            e_ld(a, R_T0, m.base, m.disp);
            loaded = TRUE;
        }
        S_load_vs(a, R_T1, v);
        e_st(a, R_T0, 8 * (off - cc->st.sp), R_T1);
        v->real = TRUE;
        v->kind = VS_REAL;
        if (off < cc->low)
            cc->low = off;
    }
}

/* pp_add, pp_subtract and pp_multiply for two IVs without overflow, or
   two NVs which are not both integers. pp_modulo for an IV which is not
   negative and a positive one. */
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
    if (o->op_type == OP_MODULO && !isiv)
        return SP_NO;
    want = isiv ? T_IVB : T_NVB;
    if (stacked) {
        /* the left operand is the target */
        if (l.cls != want || l.kind == VS_CONST)
            return SP_NO;
    }
    else if (!S_targ_ok(cc, o->op_targ, want, &l, &r))
        return SP_NO;

    S_nspill(aTHX_ cc, 2);
    ex = S_exit(cc, o);
    if (!l.imm) {
        S_load(aTHX_ cc, R_SV0, &l);
        S_guard(aTHX_ cc, R_SV0, &l, l.cls, ex);
    }
    if (!r.imm) {
        S_load(aTHX_ cc, R_SV1, &r);
        S_guard(aTHX_ cc, R_SV1, &r, r.cls, ex);
    }
    if (stacked) {
        dreg = R_SV0;
        known = TRUE;           /* guarded as operand */
    }
    else {
        dreg = R_T3;
        e_ld(a, R_T3, R_PAD, 8 * (I32)o->op_targ);
        known = S_ctx_get(&cc->ctx, o->op_targ) == want;
        S_guard_targ(cc, R_T3, o->op_targ, want, ex);
    }
    if (isiv) {
        S_iv(cc, R_T0, R_SV0, &l);
        S_iv(cc, R_T1, R_SV1, &r);
        if (o->op_type == OP_MODULO) {
            /* the other signs and the error are left to pp_modulo */
            e_li(a, R_T2, 0);
            e_cmp(a, R_T0, R_T2);
            e_jcc(a, BC_LT, ex);
            e_cmp(a, R_T1, R_T2);
            e_jcc(a, BC_LE, ex);
            e_divrem(a, TRUE, R_T1);
        }
        else
            /* exits if the result is no IV */
            e_arith(a, o->op_type, R_T0, R_T1, ex);
        S_set_iv(cc, dreg, R_T0, known);
    }
    else {
        const U32 nv = a_label(a);
        e_ld(a, R_T0, R_SV0, 0);
        e_fld(a, F0, R_T0, OFF_XNV);
        e_ld(a, R_T1, R_SV1, 0);
        e_fld(a, F1, R_T1, OFF_XNV);
        /* lossless_NV_to_IV of both: the integer op */
        e_fnotint(a, F0, nv);
        e_fnotint(a, F1, nv);
        e_jmp(a, ex);
        a_bind(a, nv);
        e_farith(a, o->op_type, F0, F1);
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
    case OP_LT: return BC_LT;
    case OP_GT: return BC_GT;
    case OP_LE: return BC_LE;
    case OP_GE: return BC_GE;
    case OP_EQ: return BC_EQ;
    default:    return BC_NE;
    }
}

static void S_seen(bbv_cc *cc, OP *o);
static int S_cmp_end(pTHX_ bbv_cc *cc, OP *o, const int ccode,
                     const bool fuse, const bool raw, const int npop);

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
        S_load(aTHX_ cc, R_SV0, &l);
        S_guard(aTHX_ cc, R_SV0, &l, l.cls, ex);
    }
    if (!r.imm) {
        S_load(aTHX_ cc, R_SV1, &r);
        S_guard(aTHX_ cc, R_SV1, &r, r.cls, ex);
    }
    S_iv(cc, R_T0, R_SV0, &l);
    S_iv(cc, R_T1, R_SV1, &r);
    e_cmp(a, R_T0, R_T1);
    return S_cmp_end(aTHX_ cc, o, ccode, fuse, FALSE, 2);
}

/* The result of a comparison of npop operands, which is true with the
   condition ccode: a boolean, or 0 or 1 with raw, or with fuse the
   branch of the following and, or, cond_expr. The values below the
   operands are on the perl stack, which is allocated for the result. */
static int
S_cmp_end(pTHX_ bbv_cc *cc, OP *o, const int ccode, const bool fuse,
          const bool raw, const int npop)
{
    bbv_asm * const a = &cc->a;
    OP * const next = o->op_next;

    if (!fuse) {
        /* these keep the flags */
        if (raw) {
            e_li(a, R_T2, 0);
            e_li(a, R_T3, 1);
        }
        else {
            S_lea_sv(aTHX_ a, R_T2, &PL_sv_no);
            S_lea_sv(aTHX_ a, R_T3, &PL_sv_yes);
        }
        e_cmov(a, ccode, R_T2, R_T3);
        S_pop(cc, npop);
        if (raw)
            S_push_raw(aTHX_ cc, R_T2);
        else
            S_push_reg(aTHX_ cc, R_T2, VS_BOOL);
        return SP_DONE;
    }
    S_pop(cc, npop);
    cc->nops++;                 /* the logop */
    S_seen(cc, next);
    switch (next->op_type) {
    case OP_AND:
        /* true: the block of the if or loop, false: stays on the stack,
           for another statement in vain */
        S_branch_jcc(cc, ccode, cLOGOPx(next)->op_other);
        if (!S_is_stmt(next->op_next)) {
            S_extend(cc, cc->st.sp + 1);
            S_lea_sv(aTHX_ a, R_T2, &PL_sv_no);
            S_push_reg(aTHX_ cc, R_T2, VS_BOOL);
        }
        break;
    case OP_OR:
        S_branch_jcc(cc, ccode ^ 1, cLOGOPx(next)->op_other);
        if (!S_is_stmt(next->op_next)) {
            S_extend(cc, cc->st.sp + 1);
            S_lea_sv(aTHX_ a, R_T2, &PL_sv_yes);
            S_push_reg(aTHX_ cc, R_T2, VS_BOOL);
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
    S_load(aTHX_ cc, R_SV0, &t);
    S_guard(aTHX_ cc, R_SV0, &t, T_IVB, ex);
    e_cmpz_m(a, 8, R_SV0, OFF_SVU);
    save = cc->st;
    S_pop(cc, 1);
    switch (o->op_type) {
    case OP_AND:
        S_branch_jcc(cc, BC_NE, cLOGOPo->op_other);
        cc->st = save;
        break;
    case OP_OR:
        S_branch_jcc(cc, BC_EQ, cLOGOPo->op_other);
        cc->st = save;
        break;
    default:
        S_branch_jcc(cc, BC_NE, cLOGOPo->op_other);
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
    S_nspill(aTHX_ cc, 1);
    ex = S_exit(cc, o);
    S_load(aTHX_ cc, R_SV0, &t);
    S_guard(aTHX_ cc, R_SV0, &t, T_IVB, ex);
    if (post) {
        const bool known = S_ctx_get(&cc->ctx, o->op_targ) == T_IVB;
        e_ld(a, R_T3, R_PAD, 8 * (I32)o->op_targ);
        S_guard_targ(cc, R_T3, o->op_targ, T_IVB, ex);
        e_ld(a, R_T0, R_SV0, OFF_SVU);
        e_mov(a, R_T1, R_T0);
        e_incdec(a, R_T1, inc, ex);
        e_st(a, R_SV0, OFF_SVU, R_T1);
        S_set_iv(cc, R_T3, R_T0, known);
        S_pop(cc, 1);
        S_push(aTHX_ cc, VS_PAD, o->op_targ, NULL);
        S_ctx_set(&cc->ctx, o->op_targ, T_IVB);
    }
    else {
        e_ld(a, R_T0, R_SV0, OFF_SVU);
        e_incdec(a, R_T0, inc, ex);
        e_st(a, R_SV0, OFF_SVU, R_T0);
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
    S_nspill(aTHX_ cc, 2);
    ex = S_exit(cc, o);
    S_opnd(aTHX_ cc, 0, &d);
    S_opnd(aTHX_ cc, 1, &s);
    S_load(aTHX_ cc, R_SV0, &s);
    S_guard(aTHX_ cc, R_SV0, &s, s.cls, ex);
    S_load(aTHX_ cc, R_SV1, &d);
    if (!known) {
        /* sv_setsv_flags: an undef or IV without body gets the flags of
           the IV, an NV is set. Not a readonly scalar or a reference,
           nor the temporary with a warning. */
        e_ld32(a, R_T2, R_SV1, OFF_FLAGS);
        if (isiv) {
            e_and32i(a, R_T2, (SVTYPEMASK & ~1U)|SVf_READONLY
                                      |SVf_PROTECT|SVf_ROK|SVs_TEMP);
            e_jcc(a, BC_NE, ex);
        }
        else {
            e_and32i(a, R_T2, WNV_MASK|SVs_TEMP);
            e_cmp32i(a, R_T2, WNV_VAL);
            e_jcc(a, BC_NE, ex);
        }
    }
    /* the same SV, also by an alias, is left as it is */
    same = a_label(a);
    e_cmp(a, R_SV0, R_SV1);
    e_jcc(a, BC_EQ, same);
    if (isiv) {
        e_ld(a, R_T0, R_SV0, OFF_SVU);
        if (!known) {
            /* SET_SVANY_FOR_BODYLESS_IV */
            e_lea(a, R_T1, R_SV1, OFF_SVU - OFF_XIV);
            e_st(a, R_SV1, 0, R_T1);
        }
        e_st32i(a, R_SV1, OFF_FLAGS, SVt_IV|SVf_IOK|SVp_IOK);
        e_st(a, R_SV1, OFF_SVU, R_T0);
    }
    else {
        e_ld(a, R_T0, R_SV0, 0);
        e_fld(a, 0, R_T0, OFF_XNV);
        S_set_nv(cc, R_SV1, known);
    }
    a_bind(a, same);
    S_pop(cc, 2);
    if (d.kind == VS_PAD) {
        S_push(aTHX_ cc, VS_PAD, d.slot, NULL);
        S_ctx_set(&cc->ctx, d.slot, isiv ? T_IVB : T_NVB);
    }
    else
        S_push_reg(aTHX_ cc, R_SV1, VS_REAL);
    return SP_DONE;
}

/* ------------------------------------------------------------------ */
/* The native ops of pp_type.c, selected by types::infer and for the
   declared native types. Their operands are raw, so they need no
   guards, besides int_padsv and the others which read a lexical. */

/* The class of the lexical in slot, known: by the context */
static U8
S_slot_cls(const bbv_cc *cc, const PADOFFSET slot, bool *known)
{
    const U8 c = S_ctx_get(&cc->ctx, slot);
    *known = c != T_UNK;
    if (c)
        return c;
    return cc->peek_pad ? S_sv_class(cc->pad0[slot]) : C_DEFER;
}

/* reg = the raw value of the kth entry from the top */
static void
S_nload(pTHX_ bbv_cc *cc, const int reg, const int k)
{
    bbv_asm * const a = &cc->a;
    const I32 j = cc->st.nvs - 1 - k;
    if (j >= 0 && !cc->st.vs[j].real)
        S_load_vs(a, reg, &cc->st.vs[j]);
    else {
        const bbv_mem m = VAR(stack_sp, reg);
        e_ld(a, reg, m.base, m.disp);
        e_ld(a, reg, reg, 8 * (cc->st.base + j + 1 - cc->st.sp));
    }
}

/* f = the raw NV of the kth entry from the top. Clobbers tmp. */
static void
S_nloadf(pTHX_ bbv_cc *cc, const int f, const int k, const int tmp)
{
    bbv_asm * const a = &cc->a;
    const I32 j = cc->st.nvs - 1 - k;
    if (j >= 0 && !cc->st.vs[j].real) {
        const bbv_vs * const v = &cc->st.vs[j];
        if (v->kind == VS_NPAD) {
            e_ld(a, tmp, R_PAD, 8 * (I32)v->slot);
            e_ld(a, tmp, tmp, 0);
            e_fld(a, f, tmp, OFF_XNV);
        }
        else {
            e_li(a, tmp, S_nconst(v));
            e_fmov_g(a, f, tmp);
        }
    }
    else {
        const bbv_mem m = VAR(stack_sp, tmp);
        e_ld(a, tmp, m.base, m.disp);
        e_fld(a, f, tmp, 8 * (cc->st.base + j + 1 - cc->st.sp));
    }
}

/* Room for one more entry. Clobbers all scratch registers. */
static void
S_room(pTHX_ bbv_cc *cc)
{
    if (cc->st.nvs == BBV_VS_MAX) {
        S_flush(cc, 0);
        Move(cc->st.vs + 1, cc->st.vs, BBV_VS_MAX - 1, bbv_vs);
        cc->st.nvs--;
        cc->st.base++;
    }
}

/* Can the native op set its target in the slot without a call? An int
   as TARGi does, or as sv_setiv sets a scalar without body. A num as
   TARGn does. */
static bool
S_ntarg_ok(const bbv_cc *cc, const PADOFFSET slot, const bool isiv)
{
    const U8 t = S_ctx_get(&cc->ctx, slot);
    if (t)
        return t == (isiv ? T_IVB : T_NVB);
    if (cc->peek_pad) {
        const SV * const sv = cc->pad0[slot];
        if (isiv ? SvTYPE(sv) > SVt_IV
                 : (SvTYPE(sv) != SVt_NULL && SvTYPE(sv) != SVt_NV))
            return FALSE;
        if (SvFLAGS(sv) & (SVf_THINKFIRST|SVf_IVisUV))
            return FALSE;
    }
    return TRUE;
}

#define NIV_MASK ((SVTYPEMASK & ~1U)|SVf_THINKFIRST|SVf_IVisUV)

/* Sets the target in reg, of the slot (or 0), to the raw value: the IV
   in val, or the NV in F0. Checked before, with the exit ex. With uv
   an IV which is no UV. Clobbers R_T0 with an NV, R_T2. */
static void
S_nset(pTHX_ bbv_cc *cc, const int reg, const PADOFFSET slot,
       const bool isiv, const bool uv, const int val, const U32 ex)
{
    bbv_asm * const a = &cc->a;
    const bool known = S_ctx_get(&cc->ctx, slot) == (isiv ? T_IVB : T_NVB);
    if (uv) {
        /* TARGu with a UV above IV_MAX */
        e_li(a, R_T2, 0);
        e_cmp(a, val, R_T2);
        e_jcc(a, BC_LT, ex);
    }
    if (!isiv) {
        S_guard_targ(cc, reg, slot, T_NVB, ex);
        S_set_nv(cc, reg, known);
    }
    else {
        if (!known) {
            e_ld32(a, R_T2, reg, OFF_FLAGS);
            e_and32i(a, R_T2, NIV_MASK);
            e_jcc(a, BC_NE, ex);
            /* SET_SVANY_FOR_BODYLESS_IV, of a new scalar */
            e_lea(a, R_T2, reg, OFF_SVU - OFF_XIV);
            e_st(a, reg, 0, R_T2);
            e_or32i_m(a, reg, OFF_FLAGS, SVt_IV|SVf_IOK|SVp_IOK);
        }
        e_st(a, reg, OFF_SVU, val);
    }
    S_ctx_set(&cc->ctx, slot, isiv ? T_IVB : T_NVB);
    PERL_UNUSED_CONTEXT;
}

/* int_const, uint_const, num_const */
static int
S_nconstop(pTHX_ bbv_cc *cc, OP *o)
{
    const U8 cls = o->op_type == OP_NUM_CONST ? T_NV : T_IV;
    if (cSVOPo->op_sv)
        S_push_n(aTHX_ cc, VS_NCONST, 0, cSVOPo->op_sv, cls);
    else
        /* with ithreads in the pad, never changed */
        S_push_n(aTHX_ cc, VS_NPAD, o->op_targ, NULL, cls);
    return SP_DONE;
}

/* int_padsv, uint_padsv, num_padsv of an IV or NV */
static int
S_npadsv(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const bool isiv = o->op_type != OP_NUM_PADSV;
    bbv_opnd p;

    Zero(&p, 1, bbv_opnd);
    p.kind = VS_PAD;
    p.slot = o->op_targ;
    p.cls  = S_slot_cls(cc, p.slot, &p.known);
    if (p.cls == C_DEFER)
        return SP_DEFER;
    if (isiv ? !IS_IV(p.cls) : !IS_NV(p.cls))
        return SP_NO;
    if (!p.known) {
        const U32 ex = S_exit(cc, o);
        e_ld(a, R_SV0, R_PAD, 8 * (I32)p.slot);
        S_guard(aTHX_ cc, R_SV0, &p, p.cls, ex);
    }
    S_push_n(aTHX_ cc, VS_NPAD, p.slot, NULL, p.cls);
    return SP_DONE;
}

/* unbox_int, unbox_uint of an IV, unbox_num of an NV */
static int
S_unbox(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const bool isiv = o->op_type != OP_UNBOX_NUM;
    bbv_opnd t;
    bbv_mem m;
    U32 ex;

    S_opnd(aTHX_ cc, 0, &t);
    if (t.cls == C_DEFER)
        return SP_DEFER;
    if (isiv ? !IS_IV(t.cls) : !IS_NV(t.cls))
        return SP_NO;
    if (t.kind == VS_CONST) {
        if (!SvREADONLY(t.sv))
            return SP_NO;
        S_pop(cc, 1);
        S_push_n(aTHX_ cc, VS_NCONST, 0, t.sv, isiv ? T_IV : T_NV);
        return SP_DONE;
    }
    ex = S_exit(cc, o);
    S_load(aTHX_ cc, R_SV0, &t);
    S_guard(aTHX_ cc, R_SV0, &t, t.cls, ex);
    if (t.kind == VS_PAD) {
        S_pop(cc, 1);
        S_push_n(aTHX_ cc, VS_NPAD, t.slot, NULL, t.cls);
        return SP_DONE;
    }
    /* in its place on the perl stack */
    S_raw(a, R_T0, R_SV0, t.cls);
    m = VAR(stack_sp, R_T1);
    e_ld(a, R_T1, m.base, m.disp);
    e_st(a, R_T1, 8 * (t.off - cc->st.sp), R_T0);
    if (t.off < cc->low)
        cc->low = t.off;
    return SP_DONE;
}

/* The op of S_arith, e_farith and e_fcmp_set for a native op */
static int
S_nbase(const OP *o)
{
    switch (o->op_type) {
    case OP_INT_ADD: case OP_NUM_ADD:           return OP_ADD;
    case OP_INT_SUBTRACT: case OP_NUM_SUBTRACT: return OP_SUBTRACT;
    case OP_INT_MULTIPLY: case OP_NUM_MULTIPLY: return OP_MULTIPLY;
    case OP_INT_DIVIDE: case OP_NUM_DIVIDE:     return OP_DIVIDE;
    case OP_INT_MODULO:                         return OP_MODULO;
    case OP_INT_LT: case OP_NUM_LT:             return OP_LT;
    case OP_INT_GT: case OP_NUM_GT:             return OP_GT;
    case OP_INT_LE: case OP_NUM_LE:             return OP_LE;
    case OP_INT_GE: case OP_NUM_GE:             return OP_GE;
    case OP_INT_EQ: case OP_NUM_EQ:             return OP_EQ;
    case OP_INT_NE: case OP_NUM_NE:             return OP_NE;
    }
    return o->op_type;
}

/* The result of a native op with npop operands: the raw IV in val or
   the NV in F0, or with OPpBOXRET or OPpTARGET_MY its target. */
static void
S_nresult(pTHX_ bbv_cc *cc, OP *o, const int npop, const bool isiv,
          const bool uv, const int val, const U32 ex)
{
    bbv_asm * const a = &cc->a;
    if (o->op_private & (OPpBOXRET|OPpTARGET_MY)) {
        e_ld(a, R_T3, R_PAD, 8 * (I32)o->op_targ);
        S_nset(aTHX_ cc, R_T3, o->op_targ, isiv, uv, val, ex);
        S_pop(cc, npop);
        S_push(aTHX_ cc, VS_PAD, o->op_targ, NULL);
    }
    else {
        S_pop(cc, npop);
        if (!isiv)
            e_gmov_f(a, val, F0);
        S_push_raw(aTHX_ cc, val);
    }
}

/* The start of a native op with npop operands and a result as in
   S_nresult: FALSE if its target cannot be set. Sets the exit, without
   box only if needed. */
static bool
S_nstart(pTHX_ bbv_cc *cc, OP *o, const int npop, const bool isiv,
         const bool needex, U32 *ex)
{
    const bool box = cBOOL(o->op_private & (OPpBOXRET|OPpTARGET_MY));
    if (box) {
        if (!S_ntarg_ok(cc, o->op_targ, isiv))
            return FALSE;
        S_nspill(aTHX_ cc, npop);
    }
    else {
        if (!npop)
            S_room(aTHX_ cc);
        S_extend(cc, cc->st.base + cc->st.nvs - npop + 1);
    }
    *ex = box || needex ? S_exit(cc, o) : BBV_NOLAB;
    return TRUE;
}

/* int_add, int_subtract, int_multiply, which wrap around. int_divide
   and int_modulo, but by 0 and -1. uint_left_shift and uint_right_shift
   by a constant. num_add, num_subtract, num_multiply, and num_divide
   but by 0. */
static int
S_nbinop(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const int base = S_nbase(o);
    const bool shift = o->op_type == OP_UINT_LEFT_SHIFT
                    || o->op_type == OP_UINT_RIGHT_SHIFT;
    const bool isiv = shift || (o->op_type >= OP_INT_ADD
                                && o->op_type <= OP_INT_MODULO);
    const bool div = base == OP_DIVIDE || base == OP_MODULO;
    IV n = 0;
    U32 ex;

    if (shift) {
        const bbv_vs * const v = &cc->st.vs[cc->st.nvs - 1];
        if (!cc->st.nvs || v->real || v->kind != VS_NCONST)
            return SP_NO;
        n = SvIVX(v->sv);
        if (n < 0 || n > 63)
            return SP_NO;
    }
    if (!S_nstart(aTHX_ cc, o, 2, isiv, div, &ex))
        return SP_NO;
    if (!isiv) {
        S_nloadf(aTHX_ cc, F0, 1, R_T0);
        S_nloadf(aTHX_ cc, F1, 0, R_T1);
        if (div) {
            /* 0.0 or -0.0: the error of the pp function */
            e_gmov_f(a, R_T1, F1);
            e_shl_i(a, R_T1, 1);
            e_li(a, R_T2, 0);
            e_cmp(a, R_T1, R_T2);
            e_jcc(a, BC_EQ, ex);
        }
        e_farith(a, base, F0, F1);
    }
    else if (shift) {
        S_nload(aTHX_ cc, R_T0, 1);
        if (n) {
            if (o->op_type == OP_UINT_LEFT_SHIFT)
                e_shl_i(a, R_T0, (int)n);
            else
                e_shr_i(a, R_T0, (int)n);
        }
    }
    else {
        S_nload(aTHX_ cc, R_T0, 1);
        S_nload(aTHX_ cc, R_T1, 0);
        if (div) {
            /* the error, and IV_MIN / -1 traps */
            e_li(a, R_T2, 0);
            e_cmp(a, R_T1, R_T2);
            e_jcc(a, BC_EQ, ex);
            e_li(a, R_T2, (U64)(I64)-1);
            e_cmp(a, R_T1, R_T2);
            e_jcc(a, BC_EQ, ex);
            e_divrem(a, base == OP_MODULO, R_T1);
        }
        else
            e_arith_w(a, base, R_T0, R_T1);
    }
    S_nresult(aTHX_ cc, o, 2, isiv, shift, R_T0, ex);
    return SP_DONE;
}

/* int_negate, int_abs, uint_complement, num_negate, and num_sqrt but
   of a negative number */
static int
S_nunop(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const bool isiv = o->op_type != OP_NUM_NEGATE
                   && o->op_type != OP_NUM_SQRT;
    U32 ex;

    if (!S_nstart(aTHX_ cc, o, 1, isiv, o->op_type == OP_NUM_SQRT, &ex))
        return SP_NO;
    switch (o->op_type) {
    case OP_INT_NEGATE:
        S_nload(aTHX_ cc, R_T0, 0);
        e_neg(a, R_T0);
        break;
    case OP_INT_ABS:
        S_nload(aTHX_ cc, R_T0, 0);
        e_mov(a, R_T1, R_T0);
        e_neg(a, R_T1);
        e_li(a, R_T2, 0);
        e_cmp(a, R_T0, R_T2);
        e_cmov(a, BC_LT, R_T0, R_T1);
        break;
    case OP_UINT_COMPLEMENT:
        S_nload(aTHX_ cc, R_T0, 0);
        e_not(a, R_T0);
        break;
    case OP_NUM_NEGATE:
        /* the sign bit */
        S_nload(aTHX_ cc, R_T0, 0);
        e_li(a, R_T1, (U64)1 << 63);
        e_xor(a, R_T0, R_T1);
        e_fmov_g(a, F0, R_T0);
        break;
    default:
        S_nloadf(aTHX_ cc, F0, 0, R_T0);
        /* the error of the pp function */
        e_li(a, R_T1, 0);
        e_fmov_g(a, F1, R_T1);
        e_fcmp_set(a, OP_LT, R_T1, F0, F1);
        e_cmp32i(a, R_T1, 0);
        e_jcc(a, BC_NE, ex);
        e_fsqrt(a, F0);
    }
    S_nresult(aTHX_ cc, o, 1, isiv, o->op_type == OP_UINT_COMPLEMENT, R_T0,
              ex);
    return SP_DONE;
}

/* int_lt, ... num_lt, ... and int_not: a boolean with OPpBOXRET, then
   with a following and, or, cond_expr the branch of both ops. Else 0
   or 1. */
static int
S_ncompare(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    OP * const next = o->op_next;
    const bool box = cBOOL(o->op_private & OPpBOXRET);
    const bool fuse = box && next && (next->op_type == OP_AND
        || next->op_type == OP_OR || next->op_type == OP_COND_EXPR)
        && cLOGOPx(next)->op_other && next->op_next;
    const int npop = o->op_type == OP_INT_NOT ? 1 : 2;
    const int base = S_nbase(o);
    int ccode;

    /* the values below the operands are needed on the perl stack */
    S_flush(cc, npop);
    if (fuse)
        S_async(aTHX_ cc, S_exit(cc, o));
    else
        S_extend(cc, cc->st.sp + 1);
    if (o->op_type == OP_INT_NOT) {
        S_nload(aTHX_ cc, R_T0, 0);
        e_li(a, R_T1, 0);
        e_cmp(a, R_T0, R_T1);
        ccode = BC_EQ;
    }
    else if (o->op_type >= OP_NUM_LT && o->op_type <= OP_NUM_NE) {
        S_nloadf(aTHX_ cc, F0, 1, R_T0);
        S_nloadf(aTHX_ cc, F1, 0, R_T1);
        e_fcmp_set(a, base, R_T0, F0, F1);
        e_cmp32i(a, R_T0, 0);
        ccode = BC_NE;
    }
    else {
        S_nload(aTHX_ cc, R_T0, 1);
        S_nload(aTHX_ cc, R_T1, 0);
        e_cmp(a, R_T0, R_T1);
        ccode = base == OP_LT ? BC_LT : base == OP_GT ? BC_GT
              : base == OP_LE ? BC_LE : base == OP_GE ? BC_GE
              : base == OP_EQ ? BC_EQ : BC_NE;
    }
    return S_cmp_end(aTHX_ cc, o, ccode, fuse, !box, npop);
}

/* int_sassign, uint_sassign, num_sassign to a lexical */
static int
S_nsassign(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const bool isiv = o->op_type != OP_NUM_SASSIGN;
    const bbv_vs * const d = &cc->st.vs[cc->st.nvs - 1];
    PADOFFSET slot;
    U32 ex;

    if (!cc->st.nvs || d->kind != VS_PAD)
        return SP_NO;
    slot = d->slot;
    if (!S_ntarg_ok(cc, slot, isiv))
        return SP_NO;
    S_nspill(aTHX_ cc, 2);
    ex = S_exit(cc, o);
    if (isiv)
        S_nload(aTHX_ cc, R_T1, 1);
    else
        S_nloadf(aTHX_ cc, F0, 1, R_T0);
    e_ld(a, R_SV1, R_PAD, 8 * (I32)slot);
    S_nset(aTHX_ cc, R_SV1, slot, isiv, o->op_type == OP_UINT_SASSIGN,
           R_T1, ex);
    S_pop(cc, 2);
    S_push(aTHX_ cc, VS_PAD, slot, NULL);
    return SP_DONE;
}

/* int_preinc, int_predec, int_postinc, int_postdec of a bodyless IV,
   which wrap around */
static int
S_nincdec(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const bool post = o->op_type == OP_INT_POSTINC
                   || o->op_type == OP_INT_POSTDEC;
    const bool inc  = o->op_type == OP_INT_PREINC
                   || o->op_type == OP_INT_POSTINC;
    bbv_opnd t;
    U32 ex;

    S_opnd(aTHX_ cc, 0, &t);
    if (t.cls == C_DEFER)
        return SP_DEFER;
    if (t.cls != T_IVB || t.kind == VS_CONST)
        return SP_NO;
    if (post && !S_ntarg_ok(cc, o->op_targ, TRUE))
        return SP_NO;
    S_nspill(aTHX_ cc, 1);
    ex = S_exit(cc, o);
    S_load(aTHX_ cc, R_SV0, &t);
    S_guard(aTHX_ cc, R_SV0, &t, T_IVB, ex);
    e_ld(a, R_T0, R_SV0, OFF_SVU);
    e_mov(a, R_T1, R_T0);
    e_li(a, R_T3, 1);
    e_arith_w(a, inc ? OP_ADD : OP_SUBTRACT, R_T1, R_T3);
    if (post) {
        /* the old value in the target, checked before the store */
        e_ld(a, R_T3, R_PAD, 8 * (I32)o->op_targ);
        S_nset(aTHX_ cc, R_T3, o->op_targ, TRUE, FALSE, R_T0, ex);
        e_st(a, R_SV0, OFF_SVU, R_T1);
        S_pop(cc, 1);
        S_push(aTHX_ cc, VS_PAD, o->op_targ, NULL);
    }
    else
        e_st(a, R_SV0, OFF_SVU, R_T1);
    return SP_DONE;
}

#define OFF_AVFILL ((I32)offsetof(XPVAV, xav_fill))

/* The flag of the native array of the op */
static U32
S_nav_flag(const OP *o)
{
    switch (o->op_type) {
    case OP_INT_AELEM: case OP_INT_AELEM_U: case OP_INT_AELEMSTORE:
        return SVpav_NATIVE_INT;
    case OP_UINT_AELEM: case OP_UINT_AELEM_U: case OP_UINT_AELEMSTORE:
        return SVpav_NATIVE_UINT;
    }
    return SVpav_NATIVE_NUM;
}

/* int_aelem, uint_aelem, num_aelem and the unchecked ones: an element
   of a native array of this type, with an index which is in it */
static int
S_naelem(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const U32 flag = S_nav_flag(o);
    const bool isiv = flag != SVpav_NATIVE_NUM;
    const bool check = o->op_type == OP_INT_AELEM
        || o->op_type == OP_UINT_AELEM || o->op_type == OP_NUM_AELEM;
    const bool box = cBOOL(o->op_private & (OPpBOXRET|OPpTARGET_MY));
    bbv_opnd av;
    U32 ex;

    if (!S_nstart(aTHX_ cc, o, 2, isiv, TRUE, &ex))
        return SP_NO;
    S_opnd(aTHX_ cc, 1, &av);
    S_load(aTHX_ cc, R_SV0, &av);
    S_nload(aTHX_ cc, R_T1, 0);
    e_ld32(a, R_T2, R_SV0, OFF_FLAGS);
    e_and32i(a, R_T2, SVpav_NATIVE);
    e_cmp32i(a, R_T2, flag);
    e_jcc(a, BC_NE, ex);
    if (check) {
        /* a negative index and a missing element are left to the pp
           function */
        e_li(a, R_T2, 0);
        e_cmp(a, R_T1, R_T2);
        e_jcc(a, BC_LT, ex);
        e_ld(a, R_T2, R_SV0, 0);
        e_ld(a, R_T2, R_T2, OFF_AVFILL);
        e_cmp(a, R_T1, R_T2);
        e_jcc(a, BC_GT, ex);
    }
    e_ld(a, R_T0, R_SV0, OFF_SVU);
    e_lea8(a, R_T0, R_T0, R_T1);
    if (isiv || !box)
        e_ld(a, R_T0, R_T0, 0);
    else
        e_fld(a, F0, R_T0, 0);
    if (!box) {
        S_pop(cc, 2);
        S_push_raw(aTHX_ cc, R_T0);
    }
    else
        S_nresult(aTHX_ cc, o, 2, isiv, flag == SVpav_NATIVE_UINT, R_T0, ex);
    return SP_DONE;
}

/* int_aelemstore, uint_aelemstore, num_aelemstore: sets an element of
   a native array of this type, with an index which is in it */
static int
S_naelemstore(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const U32 flag = S_nav_flag(o);
    const bool isiv = flag != SVpav_NATIVE_NUM;
    const bool box = cBOOL(o->op_private & (OPpBOXRET|OPpTARGET_MY));
    bbv_opnd av;
    U32 ex;

    if (box) {
        if (!S_ntarg_ok(cc, o->op_targ, isiv))
            return SP_NO;
        S_nspill(aTHX_ cc, 3);
    }
    ex = S_exit(cc, o);
    S_opnd(aTHX_ cc, 1, &av);
    S_load(aTHX_ cc, R_SV0, &av);
    S_nload(aTHX_ cc, R_T1, 0);
    S_nload(aTHX_ cc, R_T0, 2);
    e_ld32(a, R_T2, R_SV0, OFF_FLAGS);
    e_and32i(a, R_T2, SVpav_NATIVE|SVf_READONLY|SVf_PROTECT);
    e_cmp32i(a, R_T2, flag);
    e_jcc(a, BC_NE, ex);
    /* a negative index and a new element are left to the pp function */
    e_li(a, R_T2, 0);
    e_cmp(a, R_T1, R_T2);
    e_jcc(a, BC_LT, ex);
    e_ld(a, R_T2, R_SV0, 0);
    e_ld(a, R_T2, R_T2, OFF_AVFILL);
    e_cmp(a, R_T1, R_T2);
    e_jcc(a, BC_GT, ex);
    e_ld(a, R_T3, R_SV0, OFF_SVU);
    e_lea8(a, R_T3, R_T3, R_T1);
    if (box) {
        /* the target is checked before the store */
        if (!isiv)
            e_fmov_g(a, F0, R_T0);
        e_mov(a, R_T4, R_T0);
        e_ld(a, R_SV1, R_PAD, 8 * (I32)o->op_targ);
        S_nset(aTHX_ cc, R_SV1, o->op_targ, isiv,
               flag == SVpav_NATIVE_UINT, R_T4, ex);
        e_st(a, R_T3, 0, R_T4);
        S_pop(cc, 3);
        S_push(aTHX_ cc, VS_PAD, o->op_targ, NULL);
    }
    else {
        /* the value stays */
        e_st(a, R_T3, 0, R_T0);
        S_pop(cc, 2);
    }
    return SP_DONE;
}

/* int_alen and int_alast of an array without magic */
static int
S_nalen(pTHX_ bbv_cc *cc, OP *o)
{
    bbv_asm * const a = &cc->a;
    const bool len = o->op_type == OP_INT_ALEN;
    U32 ex;

    if (len)
        S_room(aTHX_ cc);
    S_extend(cc, cc->st.base + cc->st.nvs + (len ? 1 : 0));
    ex = S_exit(cc, o);
    if (len)
        e_ld(a, R_SV0, R_PAD, 8 * (I32)o->op_targ);
    else {
        bbv_opnd av;
        S_opnd(aTHX_ cc, 0, &av);
        S_load(aTHX_ cc, R_SV0, &av);
    }
    e_ld32(a, R_T2, R_SV0, OFF_FLAGS);
    e_and32i(a, R_T2, SVs_RMG);
    e_jcc(a, BC_NE, ex);
    e_ld(a, R_T0, R_SV0, 0);
    e_ld(a, R_T0, R_T0, OFF_AVFILL);
    if (len)
        e_lea(a, R_T0, R_T0, 1);
    else
        S_pop(cc, 1);
    S_push_raw(aTHX_ cc, R_T0);
    return SP_DONE;
}

/* The native ops */
static int
S_native(pTHX_ bbv_cc *cc, OP *o)
{
    switch (o->op_type) {
    case OP_INT_CONST: case OP_UINT_CONST: case OP_NUM_CONST:
        return S_nconstop(aTHX_ cc, o);
    case OP_INT_PADSV: case OP_UINT_PADSV: case OP_NUM_PADSV:
        return S_npadsv(aTHX_ cc, o);
    case OP_UNBOX_INT: case OP_UNBOX_UINT: case OP_UNBOX_NUM:
        return S_unbox(aTHX_ cc, o);
    case OP_INT_SASSIGN: case OP_UINT_SASSIGN: case OP_NUM_SASSIGN:
        return S_nsassign(aTHX_ cc, o);
    case OP_INT_PREINC: case OP_INT_PREDEC:
    case OP_INT_POSTINC: case OP_INT_POSTDEC:
        return S_nincdec(aTHX_ cc, o);
    case OP_INT_ADD: case OP_INT_SUBTRACT: case OP_INT_MULTIPLY:
    case OP_INT_DIVIDE: case OP_INT_MODULO:
    case OP_UINT_LEFT_SHIFT: case OP_UINT_RIGHT_SHIFT:
    case OP_NUM_ADD: case OP_NUM_SUBTRACT: case OP_NUM_MULTIPLY:
    case OP_NUM_DIVIDE:
        return S_nbinop(aTHX_ cc, o);
    case OP_INT_NEGATE: case OP_INT_ABS: case OP_UINT_COMPLEMENT:
    case OP_NUM_NEGATE: case OP_NUM_SQRT:
        return S_nunop(aTHX_ cc, o);
    case OP_INT_LT: case OP_INT_GT: case OP_INT_LE: case OP_INT_GE:
    case OP_INT_EQ: case OP_INT_NE: case OP_INT_NOT:
    case OP_NUM_LT: case OP_NUM_GT: case OP_NUM_LE: case OP_NUM_GE:
    case OP_NUM_EQ: case OP_NUM_NE:
        return S_ncompare(aTHX_ cc, o);
    case OP_INT_AELEM: case OP_UINT_AELEM: case OP_NUM_AELEM:
    case OP_INT_AELEM_U: case OP_UINT_AELEM_U: case OP_NUM_AELEM_U:
        return S_naelem(aTHX_ cc, o);
    case OP_INT_AELEMSTORE: case OP_UINT_AELEMSTORE: case OP_NUM_AELEMSTORE:
        return S_naelemstore(aTHX_ cc, o);
    case OP_INT_ALEN: case OP_INT_ALAST:
        return S_nalen(aTHX_ cc, o);
    }
    return SP_NO;
}

/* If the op has the pp function of its type: not another one, set by
   an extension, which is to be called */
static bool
S_is_core_pp(const OP *o)
{
    const bbv_opinfo * const info = S_op_find(o);
    return (info && info->thunk ? info->orig : o->op_ppaddr)
        == PL_ppaddr[o->op_type];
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
        e_li(a, R_T0, PTR2UV(o));
        m = VAR(curcop, R_T1);
        e_st(a, m.base, m.disp, R_T0);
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
            e_lea(a, R_PARG0, R_PAD, 8 * (I32)o->op_targ);
            e_call(a, PTR2UV(Perl_save_clearsv));
        }
        S_push(aTHX_ cc, VS_PAD, o->op_targ, NULL);
        return SP_DONE;
    case OP_PADAV:
    case OP_PADHV:
        /* the array or hash itself, e.g. for an element */
        if (!(o->op_flags & OPf_REF) || (o->op_private & OPpLVAL_INTRO))
            return SP_NO;
        S_push(aTHX_ cc, VS_PAD, o->op_targ, NULL);
        return SP_DONE;
    case OP_ADD: case OP_SUBTRACT: case OP_MULTIPLY: case OP_MODULO:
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
    return S_native(aTHX_ cc, o);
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
        BBV_RENEW(cc->ops, cc->seenalloc, OP*);
    }
    cc->ops[cc->nseen++] = o;
}

static void
S_cc_free(bbv_cc *cc)
{
    a_free(&cc->a);
    BBV_FREE(cc->exits);
    BBV_FREE(cc->br);
    BBV_FREE(cc->ops);
}

/* The stub of a branch: calls S_bbv_hit via the trampoline */
static U8 *
S_stub(bbv_branch *br)
{
    U8 * const p = S_code_alloc(BBV_STUB_SIZE);
    if (!p)
        return NULL;
    a_stub(p, br, bbv_tramp);
    a_flush(p, BBV_STUB_SIZE);
    bbv_stats.stubs++;
    return p;
}

/* Sets the jump of the branch to the code, atomic for the threads
   running it */
static void
S_patch(bbv_branch *br, const U8 *code)
{
    a_patch(br->jmp, code);
    a_flush(br->jmp, 4);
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

    a_resolve(a);
    code = S_code_alloc(a->len);
    if (!code)
        return FALSE;
    Copy(a->buf, code, a->len, U8);
    a_flush(code, a->len);
    blk->code = code;
    blk->size = a->len;
    blk->next_ver = info->versions;
    info->versions = blk;
    for (i = 0; i < cc->nbr; i++) {
        const bbv_pend * const p = &cc->br[i];
        const bbv_block * const dst = S_version_find(S_op_find(p->op),
                                                     &p->ctx);
        BBV_NEWZ(br, 1, bbv_branch);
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
                S_code_free(br->stub, BBV_STUB_SIZE);
                BBV_FREE(br);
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
            e_li(a, R_RET, 0);
            e_jmp(a, cc.lab_ret);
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
        if (!genfirst && !nospecial && S_is_core_pp(o))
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
        S_pend(&cc, e_jmp_patch(a), e->op, &e->ctx, FALSE);
    }
    a_bind(a, cc.lab_ret);
    e_leave(a);
    e_ret(a);

    /* the ops are freed with the region */
    for (i = 0; i < cc.nseen; i++)
        (void)S_op_add(region, cc.ops[i]);
    info = S_op_add(region, op);
    BBV_NEWZ(blk, 1, bbv_block);
    blk->op = op;
    blk->ctx = *ctx;
    if (!S_place(aTHX_ &cc, region, info, blk)) {
        BBV_FREE(blk);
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
    UV uv;

    if (bbv_arena)
        return TRUE;
    if (bbv_failed)
        return FALSE;
    env = PerlEnv_getenv("PERL_JIT_MEM");
    if (env && Perl_grok_atoUV(env, &uv, NULL) && uv > 0 && uv <= 1024)
        mb = (Size_t)uv;
    /* all jumps must reach all code */
    if (mb > BBV_ARENA_MAX_MB)
        mb = BBV_ARENA_MAX_MB;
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

    Zero(&a, 1, bbv_asm);
    a_tramp(&a, PTR2UV(S_bbv_hit), (I32)offsetof(bbv_branch, op));
    bbv_tramp = S_code_alloc(a.len);
    Copy(a.buf, bbv_tramp, a.len, U8);
    a_flush(bbv_tramp, a.len);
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
    e_enter(&a);
#ifdef PERL_IMPLICIT_CONTEXT
    e_mov(&a, R_INTERP, R_ARG0);
#else
    e_li(&a, R_INTERP, PTR2UV(BBV_ANCHOR));
#endif
    m = S_var(aTHX_ &a, &PL_curpad, R_T0);
    e_ld(&a, R_PAD, m.base, m.disp);
    pos = e_jmp_patch(&a);
    thunk = S_code_alloc(a.len);
    BBV_NEWZ(br, 1, bbv_branch);
    br->op = o;
    br->region = region;
    if (thunk)
        br->stub = S_stub(br);
    if (!thunk || !br->stub) {
        S_code_free(thunk, a.len);
        BBV_FREE(br);
        a_free(&a);
        return FALSE;
    }
    Copy(a.buf, thunk, a.len, U8);
    br->jmp = thunk + pos;
    S_patch(br, br->stub);
    a_flush(thunk, a.len);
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
        BBV_FREE(info);
    }
    while ((blk = region->blocks)) {
        region->blocks = blk->next;
        S_code_free(blk->code, blk->size);
        BBV_FREE(blk);
    }
    while ((br = region->branches)) {
        region->branches = br->next;
        S_code_free(br->stub, BBV_STUB_SIZE);
        BBV_FREE(br);
    }
    *region->prevp = region->next;
    if (region->next)
        region->next->prevp = region->prevp;
    BBV_FREE(region);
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
    BBV_NEWZ(region, 1, bbv_region);
    region->root = root;
    region->next = bbv_regions;
    region->prevp = &bbv_regions;
    if (bbv_regions)
        bbv_regions->prevp = &region->next;
    bbv_regions = region;
    bbv_stats.regions++;

    ok = S_entry(aTHX_ region, start);
    BBV_NEW(stack, salloc, OP*);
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
                BBV_RENEW(stack, salloc, OP*);
            }
            stack[sp++] = kid;
        }
    }
    BBV_FREE(stack);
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

/* The op_ppaddr of an op before it became an entry of the jitted code,
   for jit_op_ppaddr */
static Perl_ppaddr_t
S_bbv_ppaddr(pTHX_ const OP *o)
{
    Perl_ppaddr_t pp = o->op_ppaddr;
    const bbv_opinfo *info;
    PERL_UNUSED_CONTEXT;
    if (!bbv_tbl_used)
        return pp;
    BBV_LOCK;
    info = S_op_find(o);
    if (info && info->thunk && pp == DPTR2FPTR(Perl_ppaddr_t, info->thunk))
        pp = info->orig;
    BBV_UNLOCK;
    return pp;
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
        BBV_FREE(h);
    }
    BBV_FREE(bbv_tbl);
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
    jit_register(S_bbv_compile, S_bbv_freeop, S_bbv_destroy, S_bbv_ppaddr);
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
