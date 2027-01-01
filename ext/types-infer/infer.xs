/*    infer.xs
 *
 *    types::infer: type inference by a flow analysis of the optree, as
 *    in the Stalin Scheme compiler and in B::CC -O2.  [cperl #488]
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 * The core calls S_infer_hook() with the pristine optree of each sub
 * and of the main program, see infer_register() in op.c.  It assigns
 * each op and each lexical a type set, the set of the abstract types
 * its values may have, a bitset with the range of the integers.  The
 * sets only grow: the rule of each op (S_rule) is run from a worklist,
 * a changed set pushes the parent of the op, or all ops of the
 * lexical, until nothing changes anymore.
 *
 * A lexical whose set is a single type gets this type as inferred type
 * of its pad name.  The native type optimizer in op.c only converts
 * the ops with such a lexical which are marked as proven here
 * (S_prove): the ops for which the native op computes exactly what the
 * generic op does, with all side effects.  See perltypes, "Type
 * inference", for the rules.
 *
 * With the option subs all subs of a compilation unit, a file or a
 * string eval, are analyzed again together at its end, when the
 * hook is called with its main optree (S_subs_unit): the types of the
 * args of a sub are the union over its calls, the types of the return
 * values of a closed lexical sub, which can neither be redefined nor
 * be called by other code, are the types of its call.  The subs which
 * gain from it are optimized again from a copy of their pristine
 * optree.  The args of the other subs are checked by a guard op at
 * their start, which runs the generic optree for other args.
 */

#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

#define HINT_KEY "types::infer"
/* the options in $^H{"types::infer"} */
#define OPT_ON		1
#define OPT_ARRAYS	2
#define OPT_FLOAT	4
#define OPT_SUBS	8
#define OPT_ALL		15

/* The abstract types, the members of a type set */
#define T_UNDEF	0x0001
#define T_BOOL	0x0002	/* PL_sv_yes, PL_sv_no */
#define T_INT	0x0004	/* an IV */
#define T_NUM	0x0008	/* a NV, without a cached integer */
#define T_STR	0x0010	/* a string, without a cached number */
#define T_NUMI	0x0020	/* a NV, which may have its integer cached (IOK) */
#define T_STRN	0x0040	/* a string, which may have its number cached */
#define T_AREF	0x0080
#define T_HREF	0x0100
#define T_CODE	0x0200
#define T_REF	0x0400
#define T_ANY	0x8000	/* unknown, or changed behind our back */

#define T_NUMS	(T_NUM|T_NUMI)
#define T_STRS	(T_STR|T_STRN)
/* numbers, used without warning and overloading */
#define T_NUMBER (T_BOOL|T_INT|T_NUM|T_NUMI)
/* no reference: not overloaded, and not magical as no lexical with a
   known type set is */
#define T_PLAIN	(T_UNDEF|T_BOOL|T_INT|T_NUM|T_NUMI|T_STR|T_STRN)

/* The integers of a set are within -(2**neg - 1) .. 2**pos - 1.
   neg IVBITS+1: down to IV_MIN. */
#define IVBITS	((U8)(IVSIZE * 8 - 1))
#define NEGMAX	((U8)(IVBITS + 1))
/* The integers a NV holds exactly, and prints as integer */
#define NVBITS	((U8)(NV_PRESERVES_UV_BITS < IVBITS ? NV_PRESERVES_UV_BITS : IVBITS))
/* A string or an array is shorter than the address space. With 64-bit
   pointers no machine has more than 2**57 bytes. */
#define LENBITS	((U8)(PTRSIZE >= 8 ? 62 : PTRSIZE * 8 - 1))
#define AVBITS	((U8)(PTRSIZE >= 8 ? 60 : PTRSIZE * 8 - 3))

typedef struct {
    U16 t;		/* T_* */
    U8 neg, pos;	/* the range of its integers */
} tset;

/* an op of the optree, in preorder */
typedef struct {
    OP *o;
    I32 parent;		/* index of the parent, -1 for the root */
    I32 next;		/* index of the next sibling, or -1 */
    tset ts;		/* type set of its scalar value */
    U16 opts;		/* the pragma options of its statement */
    U8 nt;		/* native type of its value, if it is proven */
    U8 param;		/* subs: the arg number + 1 of a shift param */
    U8 arg;		/* subs: the arg number + 1 of a read of $_[N] */
    U16 flags;
} iop;

#define OF_QUEUED	0x01
#define OF_UNSAFE	0x02	/* in a sort block or a regex code block */
#define OF_CLAIMED	0x04	/* lexical of my (...) = (...) */
#define OF_GUARDED	0x08	/* ++ or += which cannot overflow, by its loop */
#define OF_STMTDECL	0x10	/* declaration which is always run first */
#define OF_UNREAD	0x20	/* my $x; whose undef is never read */
#define OF_LISTASSIGN	0x40	/* my (...) = (...) with one value per lexical */
#define OF_BOUND	0x80	/* other side of the condition of a guarded op */
#define OF_ELEMSRC	0x100	/* its value is stored into an array */
#define OF_BADINDEX	0x200	/* element op, its index is not proven */
#define OF_PARAMS	0x400	/* subs: my (...) = @_; of the params */

/* a named lexical, by its pad offset */
typedef struct {
    tset ts;		/* of a scalar, or of the elements of an array */
    I32 *users;		/* the ops with it as op_targ */
    I32 nusers, ausers;
    U32 flags;
    const char *why;	/* why it is any */
    const char *whyop;
    I32 minsize;	/* an array always has at least so many elements */
    U8 type;		/* its inferred native type */
} ivar;

#define VF_NAMED	0x0001	/* a my $scalar or my @array */
#define VF_ARRAY	0x0002
#define VF_INTRO	0x0004	/* declared in this optree */
#define VF_PRAGMA	0x0008	/* declared with the pragma on */
#define VF_FLOAT	0x0010	/* declared with the option float */
#define VF_ITER		0x0020	/* the variable of a foreach */
#define VF_PLEASED	0x0040	/* an op may cache the integer of its NV */
#define VF_SENS		0x0080	/* an op depends on the cached integer */
#define VF_NUMUSE	0x0100	/* an op may cache the number of its string */
#define VF_STORED	0x0200	/* assigned to in a loop, besides its guarded ++ */
#define VF_NATIVE	0x0400	/* has a proven op */
#define VF_REASSIGNED	0x0800	/* array assigned to again: it may shrink */
#define VF_GAPS		0x1000	/* a store may leave elements without value */
#define VF_ELEMS	0x2000	/* array with element ops */
#define VF_PUSHED	0x4000	/* array with a push */
#define VF_SIZED	0x8000	/* minsize is the size of its declaration */

/* subs: the most args of a sub which are known */
#define MAXPARAMS	16
#define MAXROUNDS	16

struct dunit;

typedef struct {
    CV *cv;
    PADNAMELIST *names;
    PADOFFSET maxname;
    iop *ops;
    I32 nops, aops;
    ivar *vars;
    I32 *work;
    I32 nwork, awork;
    I32 *deps;		/* pairs: the op, and the op whose rule reads it */
    I32 ndeps, adeps;
    I32 *srcs;		/* pairs: the op, and the array its value is stored
			   into */
    I32 nsrcs, asrcs;
    U16 opts;		/* of the current statement, while walking */
    const COPHH *last_hh;	/* cache for S_cop_opts */
    U16 last_opts;
    const char *unknown;	/* why nothing is typed */
    bool has_redo;
    I32 depth;
    /* the option subs */
    struct dunit *du;	/* the unit of the calls, or NULL */
    I32 self;		/* its sub in du, or -1 */
    bool spec;		/* speculative: all known subs only read their args */
    bool dual;		/* the optree runs behind a guard, with the generic
			   one: no new native arrays */
    bool inner_eval;	/* with swhy: a string eval in an inner sub */
    const char **swhy;	/* the compile-time verdicts of the lexicals */
    const tset *seeds;	/* the types of the params */
    U8 nparams;		/* the params found at the start of the body */
    U8 pkind;		/* how: PK_* */
    bool readonly;	/* @_ is only copied to the params */
    bool known_calls;	/* calls a closed sub */
    bool dry;		/* S_apply only counts the lexicals typed anew */
    int gain;
    PADOFFSET pix[MAXPARAMS];	/* the lexicals of the params */
    tset ret;		/* the types of its return values */
    /* the reads of $_[N], which is an alias of the arg, not a copy */
    U8 nargs;		/* the args known: the params and the $_[N] read */
    U8 aread[MAXPARAMS];	/* how they are read: RC_*, 0 if not */
    U8 areads;		/* of all args */
    bool atyped;	/* they have the types of the args: in a closed sub,
			   or in a quiet one behind its guard */
    const char *loud;	/* why the sub is not quiet */
    const OP *loudop;
} ictx;

#define PK_NONE		0
#define PK_LIST		1	/* my (...) = @_; */
#define PK_SHIFT	2	/* my $x = shift; ... */
#define PK_SIG		3	/* a signature */

/* subs: a sub of a compilation unit, analyzed again at its end */
typedef struct {
    CV *cv;		/* refcounted */
    CV *unit;		/* the CV of its compilation unit, refcounted */
    OP *root, *start;	/* the copy of its pristine optree */
    const char **swhy;	/* the compile-time verdicts of its lexicals */
    AV *trace;		/* its messages of the generic analysis */
    bool has_eval, inner_eval;
    bool lexical;	/* a my sub or state sub */
    const PADNAME *pn;	/* the pad name of a lexical sub */
    bool escaped;	/* called or referenced by unknown code */
    bool unknown;	/* not analyzed */
    U8 nparams;		/* the args known: the params and the $_[N] read */
    bool readonly;	/* @_ is only copied to the params, or read */
    U8 aread;		/* how the $_[N] are read: RC_* */
    U16 amask;		/* the args which are read as $_[N] */
    U8 abase;		/* the args shifted before */
    bool atyped;	/* $_[N] has the type of the arg */
    const char *loud;	/* why not, in a sub which is not closed */
    const char *loudop;
    tset P[MAXPARAMS], nP[MAXPARAMS];	/* the args, and the next round */
    bool seen;		/* a call was seen in the round */
    bool known_calls;	/* calls a closed sub */
    tset R, nR;		/* its return values */
} dsub;

typedef struct dunit {
    I32 *subs;		/* the entries in MY_CXT.subs */
    I32 n;
    HV *byc;		/* CV address => its entry */
} dunit;

#define OPI(i)	(c->ops[i])
#define MAX_DEPTH 5000

#define MY_CXT_KEY "types::infer::_guts" XS_VERSION

typedef struct {
    HV *captured;	/* outer CV => bitmap of its captured pad offsets */
    AV *trace;		/* the messages, with types::infer::trace(1) */
    IV enabled;		/* the pragma was used */
    U16 force;		/* PERL_TYPES_INFER_ALL: these options everywhere */
    HV *stash[5];	/* the type stashes, by core_types_t */
    dsub *subs;		/* subs: those of the units being compiled */
    I32 nsubs, asubs;
    AV *tbuf;		/* the trace goes here, instead of out */
    HV *escaped;	/* subs: the pad names of the lexical subs used by
			   code which is not analyzed with its unit */
    HV *evals;		/* subs: the units with a string eval in such code */
    U32 seq0;		/* PL_cop_seqmax when the module was loaded */
} my_cxt_t;

START_MY_CXT

/* How an op uses a scalar argument, by op type */
#define RC_READ	0x01	/* only reads it */
#define RC_NUM	0x02	/* as number: caches the integer of a NV, the number of
			   a string */
#define RC_NV	0x04	/* as NV: caches only the number of a string */
#define RC_STR	0x08	/* as string: depends on its cached integer */
#define RC_COPY	0x10	/* copies it, with its flags */
#define RC_BOOL	0x20	/* only tests it */
#define RC_NEG	0x40	/* negate: an integer if its integer is cached */

static U8 reader[MAXO];

/* u_add, u_subtract and u_multiply are add, subtract and multiply,
   promoted for two integer arguments. They overflow the same. */
static OPCODE
S_base(OPCODE type)
{
    return type == OP_U_ADD ? OP_ADD
        : type == OP_U_SUBTRACT ? OP_SUBTRACT
        : type == OP_U_MULTIPLY ? OP_MULTIPLY : type;
}

static void
S_init_readers(void)
{
    static const struct { U16 type; U8 how; } init[] = {
        { OP_ADD, RC_NUM }, { OP_SUBTRACT, RC_NUM }, { OP_MULTIPLY, RC_NUM },
        { OP_DIVIDE, RC_NUM }, { OP_MODULO, RC_NUM }, { OP_POW, RC_NUM },
        { OP_I_ADD, RC_NUM }, { OP_I_SUBTRACT, RC_NUM },
        { OP_I_MULTIPLY, RC_NUM }, { OP_I_DIVIDE, RC_NUM },
        { OP_I_MODULO, RC_NUM }, { OP_I_POW, RC_NUM },
        { OP_U_ADD, RC_NUM }, { OP_U_SUBTRACT, RC_NUM },
        { OP_U_MULTIPLY, RC_NUM },
        { OP_LT, RC_NUM }, { OP_GT, RC_NUM }, { OP_LE, RC_NUM },
        { OP_GE, RC_NUM }, { OP_EQ, RC_NUM }, { OP_NE, RC_NUM },
        { OP_CMP, RC_NUM },
        { OP_I_LT, RC_NUM }, { OP_I_GT, RC_NUM }, { OP_I_LE, RC_NUM },
        { OP_I_GE, RC_NUM }, { OP_I_EQ, RC_NUM }, { OP_I_NE, RC_NUM },
        { OP_I_CMP, RC_NUM },
        { OP_NEGATE, RC_NEG }, { OP_I_NEGATE, RC_NUM },
        { OP_ABS, RC_NUM }, { OP_INT, RC_NUM },
        { OP_SQRT, RC_NV }, { OP_SIN, RC_NV }, { OP_COS, RC_NV },
        { OP_EXP, RC_NV }, { OP_LOG, RC_NV }, { OP_ATAN2, RC_NV },
        { OP_NOT, RC_BOOL }, { OP_DEFINED, RC_BOOL }, { OP_REF, RC_BOOL },
        { OP_COND_EXPR, RC_BOOL },
        { OP_BIT_AND, RC_NUM|RC_STR }, { OP_BIT_OR, RC_NUM|RC_STR },
        { OP_BIT_XOR, RC_NUM|RC_STR }, { OP_COMPLEMENT, RC_NUM|RC_STR },
        { OP_LEFT_SHIFT, RC_NUM }, { OP_RIGHT_SHIFT, RC_NUM },
        { OP_S_LT, RC_STR }, { OP_S_GT, RC_STR }, { OP_S_LE, RC_STR },
        { OP_S_GE, RC_STR }, { OP_S_EQ, RC_STR }, { OP_S_NE, RC_STR },
        { OP_S_CMP, RC_STR },
        { OP_CONCAT, RC_STR }, { OP_STRINGIFY, RC_STR },
        { OP_LENGTH, RC_STR }, { OP_ORD, RC_STR }, { OP_CHR, RC_NUM },
        { OP_UC, RC_STR }, { OP_LC, RC_STR }, { OP_UCFIRST, RC_STR },
        { OP_LCFIRST, RC_STR }, { OP_QUOTEMETA, RC_STR },
        { OP_HEX, RC_STR }, { OP_OCT, RC_STR },
        { OP_SUBSTR, RC_NUM|RC_STR }, { OP_INDEX, RC_NUM|RC_STR },
        { OP_RINDEX, RC_NUM|RC_STR }, { OP_SPRINTF, RC_NUM|RC_STR },
        { OP_JOIN, RC_STR }, { OP_REPEAT, RC_NUM|RC_STR|RC_COPY },
        { OP_PRINT, RC_STR }, { OP_SAY, RC_STR }, { OP_PRTF, RC_NUM|RC_STR },
        { OP_DIE, RC_STR|RC_COPY }, { OP_WARN, RC_STR|RC_COPY },
        { OP_RETURN, RC_COPY }, { OP_SASSIGN, RC_COPY },
        { OP_AASSIGN, RC_COPY }, { OP_PUSH, RC_COPY },
        { OP_UNSHIFT, RC_COPY }, { OP_ANONLIST, RC_COPY },
        { OP_ANONHASH, RC_STR|RC_COPY },
        { OP_AELEM, RC_NUM }, { OP_HELEM, RC_STR },
        { OP_RANGE, RC_NUM|RC_STR }, { OP_FLIP, RC_NUM|RC_STR },
        { OP_FLOP, RC_NUM|RC_STR }, { OP_ENTERITER, RC_NUM|RC_STR },
        { OP_EXIT, RC_NUM }
    };
    unsigned i;
    for (i = 0; i < C_ARRAY_LENGTH(init); i++)
        reader[init[i].type] = (U8)(init[i].how | RC_READ);
}

/* ---- type sets ---- */

static U8
S_bits(UV v)
{
    U8 n = 0;
    while (v) {
        n++;
        v >>= 1;
    }
    return n;
}

static bool
S_ts_add(tset *d, U16 t, U8 neg, U8 pos)
{
    bool changed = FALSE;
    if (d->t & T_ANY)
        return FALSE;
    if (t & T_ANY) {
        d->t = T_ANY;
        d->neg = d->pos = 0;
        return TRUE;
    }
    if (t & ~d->t) {
        d->t |= t;
        changed = TRUE;
    }
    if (t & T_INT) {
        if (neg > d->neg) {
            d->neg = neg;
            changed = TRUE;
        }
        if (pos > d->pos) {
            d->pos = pos;
            changed = TRUE;
        }
    }
    return changed;
}

/* The range of the values of a set with only integers and booleans */
static bool
S_irange(const tset *s, U8 *neg, U8 *pos)
{
    if (!s->t || (s->t & ~(T_INT|T_BOOL)))
        return FALSE;
    *neg = s->t & T_INT ? s->neg : 0;
    *pos = s->t & T_INT ? s->pos : 0;
    if ((s->t & T_BOOL) && !*pos)
        *pos = 1;
    return TRUE;
}

/* The range of a + b, FALSE if it may overflow */
static bool
S_range_add(U8 an, U8 ap, U8 bn, U8 bp, U8 *rn, U8 *rp)
{
    U8 n, p;
    if (an && bn) {
        n = (U8)((an > bn ? an : bn) + 1);
        if (n > IVBITS)
            return FALSE;
    }
    else
        n = an | bn;
    if (ap && bp) {
        p = (U8)((ap > bp ? ap : bp) + 1);
        if (p > IVBITS)
            return FALSE;
    }
    else
        p = ap | bp;
    *rn = n;
    *rp = p;
    return TRUE;
}

static bool
S_range_sub(U8 an, U8 ap, U8 bn, U8 bp, U8 *rn, U8 *rp)
{
    if (bn > IVBITS)
        return FALSE;
    return S_range_add(an, ap, bp, bn, rn, rp);
}

static bool
S_range_mul(U8 an, U8 ap, U8 bn, U8 bp, U8 *rn, U8 *rp)
{
    const U8 ma = an > ap ? an : ap;
    const U8 mb = bn > bp ? bn : bp;
    U8 m;
    if (!ma || !mb) {
        *rn = *rp = 0;
        return TRUE;
    }
    m = (U8)(ma + mb);
    if (ma > IVBITS || mb > IVBITS || m > IVBITS)
        return FALSE;
    if ((!an && !bn) || (!ap && !bp)) {
        *rn = 0;
        *rp = m;
    }
    else if ((!an && !bp) || (!ap && !bn)) {
        *rn = m;
        *rp = 0;
    }
    else
        *rn = *rp = m;
    return TRUE;
}

static const char *
S_ts_name(pTHX_ const tset *s)
{
    static const char * const names[] = {
        "undef", "bool", "int", "num", "str", "num+", "str+", "aref",
        "href", "code", "ref"
    };
    SV * const sv = sv_2mortal(newSVpvs("{"));
    int i;
    bool first = TRUE;
    if (s->t & T_ANY)
        sv_catpvs(sv, "any");
    else
        for (i = 0; i < (int)C_ARRAY_LENGTH(names); i++)
            if (s->t & (1 << i)) {
                if (!first)
                    sv_catpvs(sv, ",");
                sv_catpv(sv, names[i]);
                first = FALSE;
            }
    sv_catpvs(sv, "}");
    return SvPVX_const(sv);
}

/* ---- the trace ---- */

static void
S_trace(pTHX_ const char *pat, ...)
{
    dMY_CXT;
    va_list args;
    SV *sv;
#ifdef DEBUGGING
    if (!MY_CXT.trace && !DEBUG_k_TEST)
        return;
#else
    if (!MY_CXT.trace)
        return;
#endif
    va_start(args, pat);
    sv = vnewSVpvf(pat, &args);
    va_end(args);
    if (MY_CXT.tbuf) {
        /* subs: the messages of a sub are written at the end of its
           unit, when it is known which analysis counts */
        av_push(MY_CXT.tbuf, sv);
        return;
    }
    DEBUG_k(Perl_deb(aTHX_ "infer: %" SVf "\n", SVfARG(sv)));
    if (MY_CXT.trace)
        av_push(MY_CXT.trace, sv);
    else
        SvREFCNT_dec_NN(sv);
}

/* The buffered messages */
static void
S_trace_av(pTHX_ AV *av)
{
    dMY_CXT;
    SSize_t i;
    if (!av)
        return;
    for (i = 0; i <= AvFILLp(av); i++) {
        SV * const sv = AvARRAY(av)[i];
        DEBUG_k(Perl_deb(aTHX_ "infer: %" SVf "\n", SVfARG(sv)));
        if (MY_CXT.trace)
            av_push(MY_CXT.trace, SvREFCNT_inc_simple_NN(sv));
    }
}

/* ---- the lexicals captured by the inner subs ---- */

static void
S_capture_set(pTHX_ const CV *outer, PADOFFSET ix)
{
    dMY_CXT;
    SV ** const svp = hv_fetch(MY_CXT.captured, (const char *)&outer,
                               sizeof(outer), 1);
    SV * const sv = *svp;
    const STRLEN byte = ix >> 3;
    if (!SvPOK(sv))
        sv_setpvs(sv, "");
    if (SvCUR(sv) <= byte) {
        const STRLEN old = SvCUR(sv);
        SvGROW(sv, byte + 2);
        Zero(SvPVX(sv) + old, byte + 1 - old, char);
        SvCUR_set(sv, byte + 1);
    }
    SvPVX(sv)[byte] |= (char)(1 << (ix & 7));
}

static bool
S_captured(pTHX_ SV *map, PADOFFSET ix)
{
    const STRLEN byte = ix >> 3;
    if (!map || !SvPOK(map) || SvCUR(map) <= byte)
        return FALSE;
    return cBOOL(SvPVX(map)[byte] & (1 << (ix & 7)));
}

/* The lexicals which the CV captures from its outer sub may be changed
   by it at any time.  Pad offset 0 is set for an outer sub with a
   string eval in an inner sub, which sees all its lexicals by name. */
static void
S_record_captures(pTHX_ const CV *cv, bool has_eval)
{
    const CV * const outer = CvOUTSIDE(cv);
    const PADLIST * const padlist = CvPADLIST(cv);
    if (!outer || CvISXSUB(cv) || !padlist)
        return;
    {
        const PADNAMELIST * const names = PadlistNAMES(padlist);
        SSize_t ix;
        for (ix = 1; ix <= PadnamelistMAX(names); ix++) {
            const PADNAME * const pn = PadnamelistARRAY(names)[ix];
            /* PARENT_PAD_INDEX. Not an our variable, which is no lexical
               of the outer sub, with the index 0. */
            if (pn && PadnamePV(pn) && PadnameOUTER(pn) && pn->xpadn_low)
                S_capture_set(aTHX_ outer, (PADOFFSET)pn->xpadn_low);
        }
    }
    if (has_eval) {
        const CV *o;
        for (o = outer; o; o = CvOUTSIDE(o))
            S_capture_set(aTHX_ o, 0);
    }
}

/* ---- the annotated optree ---- */

static U16
S_cop_opts(pTHX_ ictx *c, const COP *cop)
{
    dMY_CXT;
    const COPHH * const hh = CopHINTHASH_get(cop);
    SV *sv;
    U16 opts;
    if (c && hh == c->last_hh)
        return c->last_opts;
    /* the pragma, also no types::infer, else the options for all code */
    sv = cop_hints_fetch_pvs(cop, HINT_KEY, 0);
    opts = sv && sv != &PL_sv_placeholder && SvOK(sv)
        ? (U16)SvIV(sv) : MY_CXT.force;
    if (c) {
        c->last_hh = hh;
        c->last_opts = opts;
    }
    return opts;
}

/* The start value of last for S_has_pragma: no hints hash, as NULL is
   the one of the statements without any hint */
static const char no_cophh;
#define NO_COPHH ((const COPHH *)&no_cophh)

/* If the pragma is on in any statement */
static bool
S_has_pragma(pTHX_ const OP *o, const COPHH **last, int depth, U16 opt)
{
    for (; o; o = OpSIBLING(o)) {
        if (o->op_type == OP_NEXTSTATE || o->op_type == OP_DBSTATE) {
            const COPHH * const hh = CopHINTHASH_get((const COP *)o);
            if (hh != *last) {
                *last = hh;
                if (S_cop_opts(aTHX_ NULL, (const COP *)o) & opt)
                    return TRUE;
            }
        }
        if ((o->op_flags & OPf_KIDS) && depth < MAX_DEPTH
            && S_has_pragma(aTHX_ cUNOPo->op_first, last, depth + 1, opt))
            return TRUE;
    }
    return FALSE;
}

/* a my $scalar or my @array */
static bool
S_named(const PADNAME *pn)
{
    return pn && PadnamePV(pn) && PadnameLEN(pn) > 1
        && (*PadnamePV(pn) == '$' || *PadnamePV(pn) == '@')
        && !PadnameIsOUR(pn);
}

static I32
S_walk(pTHX_ ictx *c, OP *o, I32 parent, U16 flags)
{
    const I32 i = c->nops;
    const OPCODE type = o->op_type;
    if (c->nops == c->aops) {
        c->aops = c->aops ? c->aops * 2 : 256;
        Renew(c->ops, c->aops, iop);
    }
    c->nops++;
    if (type == OP_NEXTSTATE || type == OP_DBSTATE) {
        c->opts = S_cop_opts(aTHX_ c, (const COP *)o);
        /* a run-time regex with code blocks sees all lexicals */
        if (CopHINTS_get((const COP *)o) & HINT_RE_EVAL)
            c->unknown = "use re 'eval'";
    }
    Zero(&OPI(i), 1, iop);
    OPI(i).o = o;
    OPI(i).parent = parent;
    OPI(i).next = -1;
    OPI(i).opts = c->opts;
    OPI(i).flags = flags;

    /* the op_targ of the root is its refcount */
    if (type != OP_NULL && parent >= 0 && o->op_targ
        && o->op_targ <= c->maxname
        && (c->vars[o->op_targ].flags & VF_NAMED)) {
        ivar * const v = &c->vars[o->op_targ];
        if (v->nusers == v->ausers) {
            v->ausers = v->ausers ? v->ausers * 2 : 8;
            Renew(v->users, v->ausers, I32);
        }
        v->users[v->nusers++] = i;
    }
    switch (type) {
    case OP_GOTO:
    case OP_DUMP:
        /* may jump over a declaration or an assignment */
        c->unknown = "goto";
        break;
    case OP_ENTEREVAL:
        c->unknown = "string eval";
        break;
    case OP_REDO:
        c->has_redo = TRUE;
        break;
    case OP_SORT:
        flags |= OF_UNSAFE;
        break;
    default:
        break;
    }
    if (++c->depth > MAX_DEPTH)
        c->unknown = "too deep";
    else if (o->op_flags & OPf_KIDS) {
        const U16 opts = c->opts;
        I32 prev = -1;
        OP *kid;
        for (kid = cUNOPo->op_first; kid; kid = OpSIBLING(kid)) {
            const I32 k = S_walk(aTHX_ c, kid, i, flags);
            if (prev >= 0)
                OPI(prev).next = k;
            prev = k;
        }
        c->opts = opts;
    }
    if (type == OP_SUBST || type == OP_MATCH || type == OP_QR) {
        /* the replacement code of s///, and the (?{ }) blocks, which
           the regex engine runs */
        if (type == OP_SUBST && cPMOPo->op_pmreplrootu.op_pmreplroot)
            (void)S_walk(aTHX_ c, cPMOPo->op_pmreplrootu.op_pmreplroot, i,
                         flags);
        if (cPMOPo->op_code_list)
            (void)S_walk(aTHX_ c, cPMOPo->op_code_list, i,
                         flags | OF_UNSAFE);
    }
    c->depth--;
    return i;
}

static I32
S_first(const ictx *c, I32 i)
{
    return (OPI(i).o->op_flags & OPf_KIDS) && cUNOPx(OPI(i).o)->op_first
        ? i + 1 : -1;
}

/* not a pushmark or a former leaf op */
static bool
S_real(const OP *o)
{
    return o->op_type != OP_PUSHMARK
        && (o->op_type != OP_NULL || (o->op_flags & OPf_KIDS));
}

/* The n-th real kid, from 0 */
static I32
S_kid(const ictx *c, I32 i, int n)
{
    I32 k;
    for (k = S_first(c, i); k >= 0; k = OPI(k).next)
        if (S_real(OPI(k).o) && !n--)
            return k;
    return -1;
}

static int
S_nkids(const ictx *c, I32 i)
{
    I32 k;
    int n = 0;
    for (k = S_first(c, i); k >= 0; k = OPI(k).next)
        if (S_real(OPI(k).o))
            n++;
    return n;
}

/* The op below the null ops with a single value */
static I32
S_leaf(const ictx *c, I32 i)
{
    while (i >= 0 && OPI(i).o->op_type == OP_NULL) {
        if (S_nkids(c, i) != 1)
            return -1;
        i = S_kid(c, i, 0);
    }
    return i;
}

/* The previous sibling is the start of a statement */
static bool
S_after_cop(const ictx *c, I32 i)
{
    const I32 p = OPI(i).parent;
    I32 k, prev = -1;
    if (p < 0)
        return FALSE;
    for (k = S_first(c, p); k >= 0 && k != i; k = OPI(k).next)
        prev = k;
    if (prev < 0)
        return FALSE;
    {
        const OP * const o = OPI(prev).o;
        return o->op_type == OP_NEXTSTATE || o->op_type == OP_DBSTATE
            || (o->op_type == OP_NULL
                && (o->op_targ == OP_NEXTSTATE || o->op_targ == OP_DBSTATE));
    }
}

/* A statement of a block, which is always run when the block is */
static bool
S_is_stmt(const ictx *c, I32 i)
{
    const I32 p = OPI(i).parent;
    if (p < 0)
        return FALSE;
    switch (OPI(p).o->op_type) {
    case OP_LINESEQ:
    case OP_LEAVE:
    case OP_SCOPE:
    case OP_LEAVESUB:
    case OP_LEAVEEVAL:
    case OP_LEAVETRY:
        return S_after_cop(c, i);
    default:
        return FALSE;
    }
}

/* If the tree of the op has an op of the lexical, or an op which may
   access it otherwise */
static bool
S_mentions(const ictx *c, I32 i, PADOFFSET ix)
{
    const OP * const o = OPI(i).o;
    I32 k;
    if (o->op_type != OP_NULL && o->op_targ == ix)
        return TRUE;
    switch (o->op_type) {
    case OP_MATCH: case OP_SUBST: case OP_QR: case OP_SPLIT:
        /* with code blocks */
        return TRUE;
    default:
        break;
    }
    if (PL_opargs[o->op_type] && (PL_opargs[o->op_type] & OA_CLASS_MASK)
        == OA_UNOP_AUX)
        return TRUE;
    for (k = S_first(c, i); k >= 0; k = OPI(k).next)
        if (S_mentions(c, k, ix))
            return TRUE;
    return FALSE;
}

/* ---- the worklist ---- */

static void
S_push(pTHX_ ictx *c, I32 i)
{
    if (i < 0 || (OPI(i).flags & OF_QUEUED))
        return;
    if (c->nwork == c->awork) {
        c->awork = c->awork ? c->awork * 2 : 256;
        Renew(c->work, c->awork, I32);
    }
    OPI(i).flags |= OF_QUEUED;
    c->work[c->nwork++] = i;
}

static I32 S_call_sub(pTHX_ const ictx *c, I32 i, bool *direct);
static U8 S_reads_args(pTHX_ const ictx *c, I32 e);
static bool S_is_defav(pTHX_ const ictx *c, I32 i);
static void S_var_add(pTHX_ ictx *c, PADOFFSET ix, U16 t, U8 neg, U8 pos);
static void S_var_any(pTHX_ ictx *c, PADOFFSET ix, const char *why,
                      const OP *o);
static bool S_is_incdec(OPCODE type);

/* the value of the op has these types */
static void
S_set(pTHX_ ictx *c, I32 i, U16 t, U8 neg, U8 pos)
{
    if (S_ts_add(&OPI(i).ts, t, neg, pos)) {
        /* also the op which takes the values of a list */
        I32 p = OPI(i).parent;
        if (OPI(i).flags & OF_ELEMSRC) {
            /* the elements of the array get the types of the value */
            I32 d;
            for (d = 0; d < c->nsrcs; d += 2)
                if (c->srcs[d] == i) {
                    if (t & T_ANY)
                        S_var_any(aTHX_ c, (PADOFFSET)c->srcs[d + 1],
                                  S_base(OPI(i).o->op_type) == OP_ADD
                                  || S_base(OPI(i).o->op_type) == OP_SUBTRACT
                                  || S_base(OPI(i).o->op_type) == OP_MULTIPLY
                                  || S_is_incdec(OPI(i).o->op_type)
                                  ? "may overflow in" : "assigned from",
                                  OPI(i).o);
                    else
                        S_var_add(aTHX_ c, (PADOFFSET)c->srcs[d + 1], t,
                                  neg, pos);
                }
        }
        if (OPI(i).flags & OF_BOUND) {
            I32 d;
            for (d = 0; d < c->ndeps; d += 2)
                if (c->deps[d] == i)
                    S_push(aTHX_ c, c->deps[d + 1]);
        }
        S_push(aTHX_ c, p);
        while (p >= 0 && (OPI(p).o->op_type == OP_NULL
                          || OPI(p).o->op_type == OP_LIST)) {
            p = OPI(p).parent;
            S_push(aTHX_ c, p);
        }
    }
}

static void
S_set_ts(pTHX_ ictx *c, I32 i, const tset *s)
{
    if (s->t)
        S_set(aTHX_ c, i, s->t, s->neg, s->pos);
}

/* the lexical is assigned these types */
static void
S_var_add(pTHX_ ictx *c, PADOFFSET ix, U16 t, U8 neg, U8 pos)
{
    ivar * const v = &c->vars[ix];
    if (S_ts_add(&v->ts, t, neg, pos)) {
        I32 u;
        for (u = 0; u < v->nusers; u++) {
            S_push(aTHX_ c, v->users[u]);
            /* the element ops of an array */
            if (v->flags & VF_ARRAY)
                S_push(aTHX_ c, OPI(v->users[u]).parent);
        }
    }
}

static void
S_var_any(pTHX_ ictx *c, PADOFFSET ix, const char *why, const OP *o)
{
    ivar * const v = &c->vars[ix];
    if (!(v->ts.t & T_ANY) && !v->why) {
        v->why = why;
        v->whyop = o ? OP_NAME(o) : NULL;
    }
    S_var_add(aTHX_ c, ix, T_ANY, 0, 0);
}

/* ---- how the lexicals are used ---- */

/* The op which uses the value of the op, with the position of the
   value as its real kid, from 0.  -1 if the value is not used, or
   only copied by the end of its block.  tested: also as a condition. */
static I32
S_consumer(const ictx *c, I32 i, int *pos, bool *tested)
{
    *tested = FALSE;
    for (;;) {
        const OP * const o = OPI(i).o;
        const I32 p = OPI(i).parent;
        const OP *po;
        if ((o->op_flags & OPf_WANT) == OPf_WANT_VOID || p < 0)
            return -1;
        po = OPI(p).o;
        switch (po->op_type) {
        case OP_LINESEQ:
        case OP_SCOPE: {
            /* only the value of the last statement */
            I32 k;
            for (k = OPI(i).next; k >= 0; k = OPI(k).next)
                if (S_real(OPI(k).o))
                    return -1;
            break;
        }
        case OP_NULL:
        case OP_LIST:
            break;
        case OP_LEAVE:
        case OP_LEAVESUB:
        case OP_LEAVETRY:
        case OP_LEAVEEVAL:
        case OP_LEAVELOOP:
        case OP_LEAVEWRITE:
        case OP_ITER:
        case OP_ITER_ARY:
        case OP_ITER_LAZYIV:
            /* copied, or the body of a loop */
            return -1;
        case OP_AND:
        case OP_OR:
        case OP_DOR:
            /* the condition may be the value */
            if (S_kid(c, p, 0) == i)
                *tested = TRUE;
            break;
        case OP_COND_EXPR:
            if (S_kid(c, p, 0) == i) {
                *pos = 0;
                return p;
            }
            break;
        default: {
            I32 k;
            int n = 0;
            for (k = S_first(c, p); k >= 0 && k != i; k = OPI(k).next)
                if (S_real(OPI(k).o))
                    n++;
            *pos = n;
            return p;
        }
        }
        i = p;
    }
}

/* a NV constant which is no integer */
static bool
S_is_fraction(const ictx *c, I32 i)
{
    const OP *o;
    SV *sv;
    if (i < 0)
        return FALSE;
    o = OPI(i).o;
    if (o->op_type != OP_CONST || !(sv = cSVOPo->op_sv))
        return FALSE;
    if (!SvNOK(sv) || SvIOK(sv) || SvPOK(sv) || SvROK(sv))
        return FALSE;
    {
        const NV nv = SvNVX(sv);
        return !Perl_isinfnan(nv) && nv != Perl_floor(nv);
    }
}

/* How the consumer of the value pushed by the op i uses it: RC_READ with
   the other RC_* if it only reads it, else 0 with the consumer in
   *failop, and *lvalue if it is the target of an op=. */
static U8
S_read_how(pTHX_ const ictx *c, I32 i, const OP **failop, bool *lvalue)
{
    int pos = 0;
    bool tested;
    const I32 p = S_consumer(c, i, &pos, &tested);
    const OP *po;
    U8 how;
    *failop = NULL;
    *lvalue = FALSE;
    if (p < 0)
        return RC_READ;
    po = OPI(p).o;
    *failop = po;
    how = reader[po->op_type];
    if (po->op_type == OP_ENTERSUB) {
        /* subs: an arg of a sub which only reads its args */
        bool direct;
        const I32 e = c->du ? S_call_sub(aTHX_ c, p, &direct) : -1;
        how = e >= 0 && direct ? S_reads_args(aTHX_ c, e) : 0;
    }
    if (!(how & RC_READ))
        return 0;
    switch (S_base(po->op_type)) {
    case OP_SASSIGN:
        /* the value, not the target */
        if (pos != 0 || (po->op_private & OPpASSIGN_BACKWARDS))
            how = 0;
        break;
    case OP_AASSIGN:
        if (pos != 0)
            how = 0;
        break;
    case OP_AELEM:
    case OP_HELEM:
        /* the index or key */
        if (pos != 1)
            how = 0;
        break;
    case OP_ENTERITER:
        /* the ends of a range */
        if (!(po->op_flags & OPf_STACKED))
            how = 0;
        break;
    case OP_PUSH:
    case OP_UNSHIFT:
        if (pos == 0)
            how = 0;
        break;
    case OP_COND_EXPR:
        break;
    case OP_ADD:
    case OP_SUBTRACT:
    case OP_MULTIPLY:
        /* with a fraction the result is a NV, no integer is cached */
        if (S_is_fraction(c, S_kid(c, p, pos ? 0 : 1)))
            how = RC_READ|RC_NV;
        break;
    case OP_DIVIDE:
    case OP_POW:
    case OP_LT: case OP_GT: case OP_LE: case OP_GE: case OP_EQ: case OP_NE:
    case OP_CMP:
        /* the right argument is looked at first */
        if (pos == 0 && S_is_fraction(c, S_kid(c, p, 1)))
            how = RC_READ|RC_NV;
        break;
    default:
        break;
    }
    if (!how)
        return 0;
    if ((po->op_flags & OPf_STACKED) && pos == 0
        && (PL_opargs[po->op_type] & OA_CLASS_MASK) == OA_BINOP
        && po->op_type != OP_SASSIGN && po->op_type != OP_AASSIGN) {
        /* the target of another op=, which pushes it as lvalue */
        if (OPI(i).o->op_type != OP_PADSV
            || !(OPI(i).o->op_flags & OPf_MOD)) {
            *lvalue = TRUE;
            return 0;
        }
    }
    PERL_UNUSED_VAR(tested);
    return how;
}

/* The value of the lexical ix, pushed by the op i, is used by its
   consumer: any, if that may change or keep the lexical. */
static void
S_used(pTHX_ ictx *c, PADOFFSET ix, I32 i)
{
    ivar * const v = &c->vars[ix];
    const OP *po;
    bool lvalue;
    const U8 how = S_read_how(aTHX_ c, i, &po, &lvalue);
    if (!how) {
        S_var_any(aTHX_ c, ix, lvalue ? "lvalue of" : "used by", po);
        return;
    }
    if (how & RC_NUM)
        v->flags |= VF_PLEASED|VF_NUMUSE;
    if (how & (RC_NV|RC_NEG))
        v->flags |= VF_NUMUSE;
    if (how & (RC_STR|RC_COPY|RC_NEG))
        v->flags |= VF_SENS;
}

/* ops which store their result into the first kid, with OPf_STACKED */
static bool
S_is_assignop(OPCODE type)
{
    switch (S_base(type)) {
    case OP_ADD: case OP_SUBTRACT: case OP_MULTIPLY: case OP_DIVIDE:
    case OP_MODULO: case OP_POW: case OP_CONCAT:
    case OP_I_ADD: case OP_I_SUBTRACT: case OP_I_MULTIPLY: case OP_I_DIVIDE:
    case OP_I_MODULO:
        return TRUE;
    default:
        return FALSE;
    }
}

static bool
S_is_incdec(OPCODE type)
{
    switch (type) {
    case OP_PREINC: case OP_PREDEC: case OP_POSTINC: case OP_POSTDEC:
    case OP_I_PREINC: case OP_I_PREDEC: case OP_I_POSTINC: case OP_I_POSTDEC:
        return TRUE;
    default:
        return FALSE;
    }
}

/* ops with a rule, which may store their result with OPpTARGET_MY */
static bool
S_has_rule(OPCODE type)
{
    switch (S_base(type)) {
    case OP_ADD: case OP_SUBTRACT: case OP_MULTIPLY: case OP_DIVIDE:
    case OP_MODULO: case OP_POW:
    case OP_I_ADD: case OP_I_SUBTRACT: case OP_I_MULTIPLY: case OP_I_DIVIDE:
    case OP_I_MODULO: case OP_NEGATE: case OP_I_NEGATE: case OP_ABS:
    case OP_INT: case OP_SQRT: case OP_SIN: case OP_COS: case OP_EXP:
    case OP_LOG: case OP_ATAN2: case OP_RAND:
    case OP_CMP: case OP_I_CMP: case OP_S_CMP:
    case OP_LENGTH: case OP_ORD: case OP_INDEX: case OP_RINDEX:
    case OP_CONCAT: case OP_STRINGIFY: case OP_JOIN: case OP_SPRINTF:
    case OP_CHR: case OP_UC: case OP_LC: case OP_UCFIRST: case OP_LCFIRST:
    case OP_QUOTEMETA: case OP_SUBSTR:
        return TRUE;
    default:
        return FALSE;
    }
}

/* exactly one scalar in list context */
static bool
S_one_scalar(const OP *o)
{
    return (PL_opargs[o->op_type] & OA_RETSCALAR)
        && !(o->op_type == OP_PADSV && (o->op_private & OPpLVAL_INTRO))
        && o->op_type != OP_NULL && o->op_type != OP_ENTERSUB;
}

/* The op k is an argument of sprintf or printf with a constant format
   without %n, which would assign to it. They are lvalues for this. */
static bool
S_format_arg(const ictx *c, I32 k)
{
    const I32 p = OPI(k).parent;
    const OP *po;
    I32 f;
    const SV *sv;
    const char *s, *e;
    if (p < 0)
        return FALSE;
    po = OPI(p).o;
    if (po->op_type != OP_SPRINTF && po->op_type != OP_PRTF)
        return FALSE;
    /* after the filehandle */
    f = S_kid(c, p, po->op_type == OP_PRTF && (po->op_flags & OPf_STACKED)
              ? 1 : 0);
    if (f < 0 || f == k || OPI(f).o->op_type != OP_CONST
        || !(sv = cSVOPx(OPI(f).o)->op_sv) || !SvPOK(sv))
        return FALSE;
    s = SvPVX_const(sv);
    e = s + SvCUR(sv);
    for (; s < e; s++) {
        if (*s != '%')
            continue;
        for (s++; s < e && strchr("#0- +*.$123456789vhlqLVzjt", *s); s++)
            ;
        if (s >= e || *s == 'n')
            return FALSE;
    }
    return TRUE;
}

/* The lexical padsv k is the lvalue of the op which assigns to it */
static bool
S_claimed(const ictx *c, I32 k)
{
    const I32 p = OPI(k).parent;
    const OP *po;
    if (OPI(k).flags & OF_CLAIMED)
        return TRUE;
    if (p < 0)
        return FALSE;
    po = OPI(p).o;
    if (po->op_type == OP_SASSIGN)
        return S_nkids(c, p) == 2 && S_kid(c, p, 1) == k
            && !(po->op_private & (OPpASSIGN_BACKWARDS|OPpASSIGN_CV_TO_GV));
    if (S_kid(c, p, 0) != k)
        return FALSE;
    if (S_is_incdec(po->op_type))
        return TRUE;
    return S_is_assignop(po->op_type) && (po->op_flags & OPf_STACKED);
}

/* The undef of the declaration my $x; or my ($x, $y); is never read, if
   the next statement of its block with the lexical only assigns to it,
   a value which does not depend on it: every path to a later use
   passes this assignment. */
static bool
S_undef_unread(const ictx *c, I32 k)
{
    const PADOFFSET ix = OPI(k).o->op_targ;
    I32 stmt = k, p = OPI(k).parent, s;
    if (p >= 0 && (OPI(p).o->op_type == OP_LIST
                   || OPI(p).o->op_type == OP_NULL)) {
        I32 kk;
        for (kk = S_first(c, p); kk >= 0; kk = OPI(kk).next) {
            const OP * const ko = OPI(kk).o;
            if (S_real(ko) && !(ko->op_type == OP_PADSV
                                && (ko->op_private & OPpLVAL_INTRO)))
                return FALSE;
        }
        stmt = p;
    }
    if (!S_is_stmt(c, stmt))
        return FALSE;
    for (s = OPI(stmt).next; s >= 0; s = OPI(s).next) {
        const OP * const so = OPI(s).o;
        if (!S_mentions(c, s, ix))
            continue;
        if (so->op_type == OP_SASSIGN) {
            const I32 src = S_kid(c, s, 0), dst = S_kid(c, s, 1);
            return S_nkids(c, s) == 2 && S_after_cop(c, s)
                && !(so->op_private & (OPpASSIGN_BACKWARDS|OPpASSIGN_CV_TO_GV))
                && OPI(dst).o->op_type == OP_PADSV
                && OPI(dst).o->op_targ == ix
                && !(OPI(dst).o->op_private & (OPpLVAL_INTRO|OPpDEREF))
                && !S_mentions(c, src, ix);
        }
        if (S_has_rule(so->op_type) && OP_HAS_TARGLEX(so->op_type)
            && (so->op_private & OPpTARGET_MY) && so->op_targ == ix
            && !(so->op_flags & OPf_STACKED) && S_after_cop(c, s)) {
            I32 kk;
            for (kk = S_first(c, s); kk >= 0; kk = OPI(kk).next)
                if (S_mentions(c, kk, ix))
                    return FALSE;
            return TRUE;
        }
        return FALSE;
    }
    return FALSE;
}

/* ++ and += of a lexical in a loop cannot overflow, if the condition
   of the loop is $i < $n with an integer, each iteration runs it at
   most once, after the condition, and nothing else in the loop assigns
   to the lexical.  bound is set to the other side of the condition. */
static bool
S_loop_guard(const ictx *c, I32 i, PADOFFSET ix, bool inc, I32 *bound,
             bool *strict, I32 *loop, I32 *cmpop)
{
    I32 k = i, p;
    if (c->has_redo)
        return FALSE;
    for (p = OPI(k).parent; p >= 0; k = p, p = OPI(p).parent) {
        const OP * const po = OPI(p).o;
        const U32 klass = PL_opargs[po->op_type] & OA_CLASS_MASK;
        switch (po->op_type) {
        case OP_COND_EXPR: case OP_ANDASSIGN: case OP_ORASSIGN:
        case OP_DORASSIGN:
            continue;
        case OP_OR: case OP_DOR: {
            /* not in an until loop */
            const I32 body = S_kid(c, p, 1);
            I32 last = -1, kk;
            if (body >= 0 && OPI(body).o->op_type == OP_LINESEQ)
                for (kk = S_first(c, body); kk >= 0; kk = OPI(kk).next)
                    last = kk;
            if (last >= 0 && OPI(last).o->op_type == OP_UNSTACK)
                return FALSE;
            continue;
        }
        case OP_SORT: case OP_LEAVELOOP:
            return FALSE;
        default:
            /* Not in any other op which runs its kids more than once:
               the other loops, map, grep, s///e. */
            if (klass == OA_LOGOP || klass == OA_LOOP || klass == OA_PMOP)
                return FALSE;
            continue;
        case OP_AND: {
            /* The condition of a loop: its body ends with an unstack.
               Also without loop context, as $i++ while $i < $n. */
            const I32 gp = OPI(p).parent;
            const I32 ggp = p;
            const I32 body = S_kid(c, p, 1);
            I32 cond = S_kid(c, p, 0), cmp, last = -1, kk;
            if (body >= 0 && OPI(body).o->op_type == OP_LINESEQ)
                for (kk = S_first(c, body); kk >= 0; kk = OPI(kk).next)
                    last = kk;
            if (last < 0 || OPI(last).o->op_type != OP_UNSTACK || gp < 0
                || OPI(gp).o->op_type != OP_NULL) {
                /* an if */
                continue;
            }
            /* not do { } while, which runs the body first: the block of
               a do is a special null op, as for newLOOPOP */
            kk = S_first(c, body);
            if (cond == k || (OPI(kk).o->op_type == OP_NULL
                              && (OPI(kk).o->op_flags & OPf_SPECIAL)))
                return FALSE;
            /* the comparison, also as $i < $n && ... */
            for (;;) {
                cmp = S_leaf(c, cond);
                if (cmp >= 0 && OPI(cmp).o->op_type == OP_AND)
                    cond = S_kid(c, cmp, 0);
                else
                    break;
            }
            if (cmp < 0)
                return FALSE;
            {
                const OP * const co = OPI(cmp).o;
                const I32 l = S_leaf(c, S_kid(c, cmp, 0));
                const I32 r = S_leaf(c, S_kid(c, cmp, 1));
                bool left;	/* the lexical is the left side */
                bool less;	/* lexical < bound */
                I32 u;
                if (l < 0 || r < 0)
                    return FALSE;
                if (OPI(l).o->op_type == OP_PADSV && OPI(l).o->op_targ == ix
                    && !(OPI(l).o->op_flags & (OPf_MOD|OPf_REF)))
                    left = TRUE;
                else if (OPI(r).o->op_type == OP_PADSV
                         && OPI(r).o->op_targ == ix
                         && !(OPI(r).o->op_flags & (OPf_MOD|OPf_REF)))
                    left = FALSE;
                else
                    return FALSE;
                switch (co->op_type) {
                case OP_LT: case OP_I_LT:
                    less = left; *strict = TRUE; break;
                case OP_GT: case OP_I_GT:
                    less = !left; *strict = TRUE; break;
                case OP_LE: case OP_I_LE:
                    less = left; *strict = FALSE; break;
                case OP_GE: case OP_I_GE:
                    less = !left; *strict = FALSE; break;
                default:
                    return FALSE;
                }
                if (less != inc)
                    return FALSE;
                *bound = left ? r : l;
                if (loop)
                    *loop = ggp;
                if (cmpop)
                    *cmpop = cmp;
                if (S_mentions(c, *bound, ix))
                    return FALSE;
                /* all other ops of the lexical in the loop read it */
                for (u = 0; u < c->vars[ix].nusers; u++) {
                    const I32 ui = c->vars[ix].users[u];
                    const OP * const uo = OPI(ui).o;
                    I32 a;
                    for (a = ui; a >= 0 && a != ggp; a = OPI(a).parent)
                        ;
                    if (a < 0)
                        continue;	/* outside of the loop */
                    if (uo->op_type != OP_PADSV)
                        return FALSE;
                    if (OPI(ui).parent == i && S_kid(c, i, 0) == ui)
                        continue;	/* this ++ */
                    if ((uo->op_flags & (OPf_MOD|OPf_REF))
                        || (uo->op_private & (OPpLVAL_INTRO|OPpDEREF)))
                        return FALSE;
                }
                return TRUE;
            }
        }
        }
    }
    return FALSE;
}

/* The lexicals of the statement my ($x, $y) = ($v, $w); get the types
   of their values, if each value is a single scalar. */
static void
S_listassign(pTHX_ ictx *c, I32 i)
{
    const OP * const o = OPI(i).o;
    const I32 rhs = S_kid(c, i, 0), lhs = S_kid(c, i, 1);
    I32 k;
    int nl = 0, nr = 0;
    if ((o->op_flags & OPf_WANT) != OPf_WANT_VOID || S_nkids(c, i) != 2
        || OPI(rhs).o->op_type != OP_NULL || OPI(lhs).o->op_type != OP_NULL
        || !S_is_stmt(c, i))
        return;
    for (k = S_first(c, lhs); k >= 0; k = OPI(k).next) {
        const OP * const ko = OPI(k).o;
        if (!S_real(ko))
            continue;
        if (ko->op_type != OP_PADSV || !(ko->op_private & OPpLVAL_INTRO)
            || (ko->op_private & OPpPAD_STATE))
            return;
        nl++;
    }
    for (k = S_first(c, rhs); k >= 0; k = OPI(k).next) {
        const OP * const ko = OPI(k).o;
        if (!S_real(ko))
            continue;
        /* exactly one scalar in list context */
        if (!(PL_opargs[ko->op_type] & OA_RETSCALAR)
            || (ko->op_type == OP_PADSV && (ko->op_private & OPpLVAL_INTRO))
            || ko->op_type == OP_NULL || ko->op_type == OP_ENTERSUB)
            return;
        nr++;
    }
    if (!nl || !nr)
        return;
    OPI(i).flags |= OF_LISTASSIGN;
    for (k = S_first(c, lhs); k >= 0; k = OPI(k).next)
        if (S_real(OPI(k).o))
            OPI(k).flags |= OF_CLAIMED|OF_STMTDECL;
}

/* ---- arrays ---- */

/* the elements of the array get the types of the value of the op */
static void
S_add_src(pTHX_ ictx *c, I32 i, PADOFFSET ix)
{
    if (c->nsrcs == c->asrcs) {
        c->asrcs = c->asrcs ? c->asrcs * 2 : 16;
        Renew(c->srcs, c->asrcs, I32);
    }
    OPI(i).flags |= OF_ELEMSRC;
    c->srcs[c->nsrcs++] = i;
    c->srcs[c->nsrcs++] = (I32)ix;
}

/* The element op $a[...] of the lexical array ix: read, assigned to,
   or changed by op= or ++ */
static void
S_elem_use(pTHX_ ictx *c, PADOFFSET ix, I32 ai)
{
    ivar * const v = &c->vars[ix];
    const OP * const ao = OPI(ai).o;
    const I32 p = OPI(ai).parent;
    const OP * const po = p >= 0 ? OPI(p).o : NULL;

    /* an argument of sprintf with a constant format is only read */
    const bool fmt = (ao->op_flags & (OPf_MOD|OPf_REF)) == OPf_MOD
        && S_format_arg(c, ai);

    v->flags |= VF_ELEMS;
    if (S_nkids(c, ai) != 2
        || (ao->op_private & (OPpLVAL_INTRO|OPpDEREF|OPpMAYBE_LVSUB))
        || ((ao->op_private & OPpLVAL_DEFER) && !fmt)) {
        S_var_any(aTHX_ c, ix, "element used as lvalue", NULL);
        return;
    }
    if (!(ao->op_flags & OPf_MOD) || fmt) {
        if (ao->op_flags & OPf_REF)
            S_var_any(aTHX_ c, ix, "element used by", po);
        else
            S_used(aTHX_ c, ix, ai);
        return;
    }
    if (!po) {
        S_var_any(aTHX_ c, ix, "element used as lvalue", NULL);
        return;
    }
    if (po->op_type == OP_SASSIGN && S_nkids(c, p) == 2
        && S_kid(c, p, 1) == ai
        && !(po->op_private & (OPpASSIGN_BACKWARDS|OPpASSIGN_CV_TO_GV))) {
        S_add_src(aTHX_ c, S_kid(c, p, 0), ix);
        S_used(aTHX_ c, ix, p);
    }
    else if (S_is_assignop(po->op_type) && po->op_type != OP_CONCAT
             && (po->op_flags & OPf_STACKED) && S_kid(c, p, 0) == ai) {
        S_add_src(aTHX_ c, p, ix);
        S_used(aTHX_ c, ix, p);
        /* op= reads it */
        if (!((S_base(po->op_type) == OP_ADD
               || S_base(po->op_type) == OP_SUBTRACT
               || S_base(po->op_type) == OP_MULTIPLY
               || po->op_type == OP_DIVIDE || po->op_type == OP_POW)
              && S_is_fraction(c, S_kid(c, p, 1))))
            v->flags |= VF_PLEASED;
        v->flags |= VF_NUMUSE;
    }
    else if (S_is_incdec(po->op_type) && S_kid(c, p, 0) == ai) {
        if (po->op_type == OP_PREINC || po->op_type == OP_PREDEC
            || po->op_type == OP_I_PREINC || po->op_type == OP_I_PREDEC)
            S_used(aTHX_ c, ix, p);
        v->flags |= VF_SENS|VF_NUMUSE;
    }
    else
        S_var_any(aTHX_ c, ix, "element used as lvalue of", po);
}

static bool S_small_const(const OP *o, IV *iv);

/* my @a = (...); or @a = (...); with one value per element */
static void
S_array_assign(pTHX_ ictx *c, PADOFFSET ix, I32 assign, I32 av)
{
    ivar * const v = &c->vars[ix];
    const OP * const o = OPI(assign).o;
    const bool intro = cBOOL(OPI(av).o->op_private & OPpLVAL_INTRO);
    const I32 rhs = S_kid(c, assign, 0);
    I32 k;
    I32 n = 0;
    bool counted = TRUE;

    if ((o->op_flags & OPf_WANT) != OPf_WANT_VOID
        || OPI(rhs).o->op_type != OP_NULL || !S_is_stmt(c, assign)) {
        S_var_any(aTHX_ c, ix, "assigned in", o);
        return;
    }
    for (k = S_first(c, rhs); k >= 0; k = OPI(k).next) {
        const OP * const ko = OPI(k).o;
        if (!S_real(ko))
            continue;
        if (S_one_scalar(ko)) {
            S_add_src(aTHX_ c, k, ix);
            n++;
        }
        else if (ko->op_type == OP_REPEAT
                 && (ko->op_private & OPpREPEAT_DOLIST)
                 && S_nkids(c, k) == 2
                 && OPI(S_kid(c, k, 0)).o->op_type == OP_NULL) {
            /* (list) x count */
            const I32 cnt = S_leaf(c, S_kid(c, k, 1));
            I32 kk;
            I32 len = 0;
            IV times;
            for (kk = S_first(c, S_kid(c, k, 0)); kk >= 0;
                 kk = OPI(kk).next) {
                const OP * const kko = OPI(kk).o;
                if (!S_real(kko))
                    continue;
                if (!S_one_scalar(kko)) {
                    S_var_any(aTHX_ c, ix, "assigned from", kko);
                    return;
                }
                S_add_src(aTHX_ c, kk, ix);
                len++;
            }
            if (cnt >= 0 && S_small_const(OPI(cnt).o, &times) && times >= 0
                && len <= 1024 && times <= 1024 * 1024)
                n += len * (I32)times;
            else
                counted = FALSE;
        }
        else {
            S_var_any(aTHX_ c, ix, "assigned from", ko);
            return;
        }
    }
    if (intro) {
        if (counted) {
            v->minsize = n;
            v->flags |= VF_SIZED;
        }
    }
    else
        v->flags |= VF_REASSIGNED;
}

/* The ops of the lexical array ix. All of them must be known, for a
   native array. */
static void
S_array_uses(pTHX_ ictx *c, PADOFFSET ix)
{
    ivar * const v = &c->vars[ix];
    I32 u;
    for (u = 0; u < v->nusers && !(v->ts.t & T_ANY); u++) {
        const I32 ui = v->users[u];
        const OP * const o = OPI(ui).o;
        const I32 p = OPI(ui).parent;
        const OP * const po = p >= 0 ? OPI(p).o : NULL;
        if (o->op_type != OP_PADAV || !po) {
            S_var_any(aTHX_ c, ix, "used by", o);
            break;
        }
        if (o->op_private & OPpLVAL_INTRO) {
            v->flags |= VF_INTRO;
            if ((OPI(ui).opts & (OPT_ON|OPT_ARRAYS)) == (OPT_ON|OPT_ARRAYS))
                v->flags |= VF_PRAGMA;
            if (OPI(ui).opts & OPT_FLOAT)
                v->flags |= VF_FLOAT;
        }
        if (po->op_type == OP_AELEM && S_kid(c, p, 0) == ui
            && !(o->op_private & OPpLVAL_INTRO)) {
            S_elem_use(aTHX_ c, ix, p);
            continue;
        }
        if (po->op_type == OP_AV2ARYLEN && !(o->op_private & OPpLVAL_INTRO)) {
            /* $#a as rvalue */
            if (po->op_flags & OPf_MOD)
                S_var_any(aTHX_ c, ix, "lvalue of", po);
            continue;
        }
        if (po->op_type == OP_PUSH && S_kid(c, p, 0) == ui
            && !(o->op_private & OPpLVAL_INTRO)) {
            I32 k;
            v->flags |= VF_PUSHED;
            for (k = OPI(ui).next; k >= 0; k = OPI(k).next) {
                if (!S_real(OPI(k).o))
                    continue;
                if (!S_one_scalar(OPI(k).o)) {
                    S_var_any(aTHX_ c, ix, "pushed", OPI(k).o);
                    break;
                }
                S_add_src(aTHX_ c, k, ix);
            }
            continue;
        }
        if ((o->op_flags & OPf_MOD)
            && ((o->op_flags & OPf_REF) || (o->op_private & OPpLVAL_INTRO)
                || !S_format_arg(c, ui))) {
            const I32 gp = OPI(p).parent;
            if ((po->op_type == OP_NULL || po->op_type == OP_LIST)
                && S_nkids(c, p) == 1 && gp >= 0
                && OPI(gp).o->op_type == OP_AASSIGN
                && S_nkids(c, gp) == 2 && S_kid(c, gp, 1) == p)
                S_array_assign(aTHX_ c, ix, gp, ui);
            else if ((o->op_private & OPpLVAL_INTRO)
                     && (o->op_flags & OPf_WANT) == OPf_WANT_VOID
                     && (S_is_stmt(c, ui)
                         || ((po->op_type == OP_NULL
                              || po->op_type == OP_LIST)
                             && S_is_stmt(c, p))))
                /* my @a; or my ($x, @a); */
                ;
            else {
                int pos;
                bool tested;
                const I32 cons = S_consumer(c, ui, &pos, &tested);
                S_var_any(aTHX_ c, ix, "lvalue of",
                          cons >= 0 ? OPI(cons).o : po);
            }
            continue;
        }
        if (o->op_flags & OPf_REF) {
            S_var_any(aTHX_ c, ix, "used by", po);
            continue;
        }
        if ((o->op_flags & OPf_WANT) == OPf_WANT_SCALAR
            || (o->op_flags & OPf_WANT) == OPf_WANT_VOID)
            /* its size */
            continue;
        {
            /* the list of its values, which is copied */
            int pos = 0;
            bool tested;
            const I32 cons = S_consumer(c, ui, &pos, &tested);
            if (cons < 0)
                continue;
            switch (OPI(cons).o->op_type) {
            case OP_JOIN: case OP_PRINT: case OP_SAY: case OP_PRTF:
            case OP_SPRINTF: case OP_ANONLIST: case OP_RETURN:
                break;
            case OP_AASSIGN:
                if (pos != 0)
                    S_var_any(aTHX_ c, ix, "lvalue of", OPI(cons).o);
                break;
            case OP_PUSH: case OP_UNSHIFT:
                if (pos == 0)
                    S_var_any(aTHX_ c, ix, "lvalue of", OPI(cons).o);
                break;
            default:
                S_var_any(aTHX_ c, ix, "used by", OPI(cons).o);
                break;
            }
            if (!(v->ts.t & T_ANY))
                S_used(aTHX_ c, ix, ui);
        }
    }
    if (!(v->flags & VF_INTRO))
        S_var_any(aTHX_ c, ix, "not declared here", NULL);
    else if (CvCLONE(c->cv))
        /* each closure has a new, normal array */
        S_var_any(aTHX_ c, ix, "in a closure", NULL);
}

#define BOUND_MAX	((IV)1 << 30)
#define BOUND_DEPTH	4

/* a small integer constant */
static bool
S_small_const(const OP *o, IV *iv)
{
    const SV * const sv = o->op_type == OP_CONST ? cSVOPx(o)->op_sv : NULL;
    if (!sv || !SvIOK(sv) || SvIsUV(sv) || SvNOKp(sv) || SvPOKp(sv)
        || SvIVX(sv) < -BOUND_MAX || SvIVX(sv) > BOUND_MAX)
        return FALSE;
    *iv = SvIVX(sv);
    return TRUE;
}

/* The size of the array yx is at most the size of the array ax plus
   *off: the array itself, or another one which always has the size of
   its declaration. */
static bool
S_size_bound(const ictx *c, PADOFFSET yx, PADOFFSET ax, IV *off)
{
    const ivar * const y = &c->vars[yx];
    if (yx == ax) {
        *off = 0;
        return TRUE;
    }
    if ((y->flags & (VF_NAMED|VF_ARRAY|VF_INTRO|VF_SIZED|VF_PUSHED
                     |VF_REASSIGNED|VF_GAPS))
        != (VF_NAMED|VF_ARRAY|VF_INTRO|VF_SIZED) || (y->ts.t & T_ANY))
        return FALSE;
    *off = (IV)y->minsize - c->vars[ax].minsize;
    return TRUE;
}

/* The value of the op is at most the size of the array ax plus *off,
   also later on, as the array is never made shorter: @a is 0, $#a -1,
   a constant, these plus or minus a constant, and a lexical which is
   only assigned such values. */
static bool
S_bound(const ictx *c, I32 i, PADOFFSET ax, IV *off, int depth)
{
    const OP *o;
    i = S_leaf(c, i);
    if (i < 0 || depth > BOUND_DEPTH)
        return FALSE;
    o = OPI(i).o;
    switch (S_base(o->op_type)) {
    case OP_PADAV:
        if ((o->op_flags & (OPf_MOD|OPf_REF))
            || (o->op_private & OPpLVAL_INTRO)
            || (o->op_flags & OPf_WANT) != OPf_WANT_SCALAR)
            return FALSE;
        return S_size_bound(c, o->op_targ, ax, off);
    case OP_AV2ARYLEN: {
        const I32 av = S_kid(c, i, 0);
        if ((o->op_flags & OPf_MOD) || av < 0
            || OPI(av).o->op_type != OP_PADAV
            || !S_size_bound(c, OPI(av).o->op_targ, ax, off))
            return FALSE;
        *off -= 1;
        return TRUE;
    }
    case OP_CONST:
        if (!S_small_const(o, off))
            return FALSE;
        *off -= c->vars[ax].minsize;
        return TRUE;
    case OP_SCALAR:
        return S_bound(c, S_kid(c, i, 0), ax, off, depth + 1);
    case OP_ADD: case OP_I_ADD: case OP_SUBTRACT: case OP_I_SUBTRACT: {
        const bool add = S_base(o->op_type) == OP_ADD
            || o->op_type == OP_I_ADD;
        I32 l, r;
        IV k;
        if ((o->op_flags & OPf_STACKED) || S_nkids(c, i) != 2)
            return FALSE;
        l = S_leaf(c, S_kid(c, i, 0));
        r = S_leaf(c, S_kid(c, i, 1));
        if (l < 0 || r < 0)
            return FALSE;
        if (!S_small_const(OPI(r).o, &k)) {
            /* 1 + $#a */
            if (!add || !S_small_const(OPI(l).o, &k))
                return FALSE;
            l = r;
        }
        if (!S_bound(c, l, ax, off, depth + 1))
            return FALSE;
        *off += add ? k : -k;
        return TRUE;
    }
    case OP_PADSV: {
        const PADOFFSET vx = o->op_targ;
        const ivar * const v = &c->vars[vx];
        const PADNAME * const vn = PadnamelistARRAY(c->names)[vx];
        const PADNAME * const an = PadnamelistARRAY(c->names)[ax];
        I32 u;
        bool any = FALSE;
        if ((o->op_flags & (OPf_MOD|OPf_REF))
            || (o->op_private & (OPpLVAL_INTRO|OPpDEREF|OPpPAD_STATE))
            || !(v->flags & VF_NAMED) || (v->flags & VF_ARRAY)
            || v->ts.t != T_INT)
            return FALSE;
        /* Declared in the scope of the array: it has no value of the
           array of the previous run of a loop. */
        if (COP_SEQ_RANGE_LOW(vn) < COP_SEQ_RANGE_LOW(an)
            || COP_SEQ_RANGE_HIGH(vn) > COP_SEQ_RANGE_HIGH(an))
            return FALSE;
        for (u = 0; u < v->nusers; u++) {
            const I32 ui = v->users[u];
            const OP * const uo = OPI(ui).o;
            I32 src = ui;
            IV e;
            if (uo->op_type == OP_PADSV) {
                const I32 p = OPI(ui).parent;
                if (!(uo->op_flags & (OPf_MOD|OPf_REF))
                    && !(uo->op_private & (OPpLVAL_INTRO|OPpDEREF)))
                    /* read */
                    continue;
                if ((OPI(ui).flags & OF_STMTDECL)
                    && (uo->op_flags & OPf_WANT) == OPf_WANT_VOID)
                    /* my $n; */
                    continue;
                if (p < 0 || OPI(p).o->op_type != OP_SASSIGN
                    || S_nkids(c, p) != 2 || S_kid(c, p, 1) != ui
                    || (OPI(p).o->op_private
                        & (OPpASSIGN_BACKWARDS|OPpASSIGN_CV_TO_GV)))
                    return FALSE;
                src = S_kid(c, p, 0);
            }
            else if (!OP_HAS_TARGLEX(uo->op_type)
                     || !(uo->op_private & OPpTARGET_MY))
                return FALSE;
            if (!S_bound(c, src, ax, &e, depth + 1))
                return FALSE;
            if (!any || e > *off)
                *off = e;
            any = TRUE;
        }
        return any;
    }
    default:
        return FALSE;
    }
}

/* The index of the element op ai is always the one of an existing
   element: a constant below the size of the declaration, the variable
   of for my $i (0 .. $#a), or of a loop while ($i < @a), which only
   reads it before its $i++, or a lexical which is not negative and
   below the size. The array is never made shorter. */
static bool
S_index_ok(const ictx *c, I32 ai)
{
    const I32 av = S_kid(c, ai, 0);
    const PADOFFSET ax = OPI(av).o->op_targ;
    const ivar * const a = &c->vars[ax];
    const I32 xi = S_leaf(c, S_kid(c, ai, 1));
    const OP *xo;
    if (xi < 0 || (a->flags & (VF_REASSIGNED|VF_GAPS)))
        return FALSE;
    xo = OPI(xi).o;
    if (xo->op_type == OP_CONST) {
        const SV * const sv = cSVOPx(xo)->op_sv;
        IV iv;
        if (!sv || !SvIOK(sv) || SvIsUV(sv) || SvNOKp(sv) || SvPOKp(sv))
            return FALSE;
        iv = SvIVX(sv);
        return iv >= 0 ? iv < a->minsize : iv >= -(IV)a->minsize;
    }
    if (xo->op_type != OP_PADSV || (xo->op_flags & (OPf_MOD|OPf_REF))
        || (xo->op_private & (OPpLVAL_INTRO|OPpDEREF|OPpPAD_STATE)))
        return FALSE;
    {
        const PADOFFSET vx = xo->op_targ;
        const ivar * const v = &c->vars[vx];
        U8 n, p;
        I32 u;
        IV off;
        bool readonly = TRUE;
        /* an integer which is not negative */
        if (!(v->flags & VF_NAMED) || (v->flags & VF_ARRAY)
            || !S_irange(&v->ts, &n, &p) || n)
            return FALSE;
        if (S_bound(c, xi, ax, &off, 0) && off <= -1)
            return TRUE;
        for (u = 0; u < v->nusers; u++) {
            const OP * const uo = OPI(v->users[u]).o;
            if (uo->op_type != OP_ENTERITER
                && (uo->op_type != OP_PADSV
                    || (uo->op_flags & (OPf_MOD|OPf_REF))
                    || (uo->op_private & (OPpLVAL_INTRO|OPpDEREF))))
                readonly = FALSE;
        }
        for (u = 0; u < v->nusers; u++) {
            const I32 ui = v->users[u];
            const OP * const uo = OPI(ui).o;
            if (uo->op_type == OP_ENTERITER) {
                /* for my $i ($from .. $#a) */
                const I32 list = S_kid(c, ui, 0);
                if (readonly && (uo->op_flags & OPf_STACKED)
                    && (uo->op_private & OPpLVAL_INTRO) && list >= 0
                    && OPI(list).o->op_type == OP_NULL
                    && S_nkids(c, list) == 2
                    && S_bound(c, S_kid(c, list, 1), ax, &off, 0)
                    && off <= -1)
                    return TRUE;
            }
            else if (uo->op_type == OP_PADSV && OPI(ui).parent >= 0
                     && (OPI(OPI(ui).parent).flags & OF_GUARDED)
                     && S_kid(c, OPI(ui).parent, 0) == ui) {
                /* while ($i < @a) { ... $i++ } */
                const I32 g = OPI(ui).parent;
                const OPCODE gt = OPI(g).o->op_type;
                I32 bound = -1, loop = -1, cmp = -1, anc;
                bool strict = TRUE;
                if (gt != OP_PREINC && gt != OP_POSTINC && gt != OP_I_PREINC
                    && gt != OP_I_POSTINC && gt != OP_ADD)
                    continue;
                if (!S_loop_guard(c, g, vx, TRUE, &bound, &strict, &loop,
                                  &cmp))
                    continue;
                /* $i < @a or $i <= $#a */
                if (!S_bound(c, bound, ax, &off, 0)
                    || off > (strict ? 0 : -1))
                    continue;
                /* in the loop, after the comparison and before the ++ */
                for (anc = ai; anc >= 0 && anc != loop;
                     anc = OPI(anc).parent)
                    ;
                if (anc == loop && ai > cmp && ai < g)
                    return TRUE;
            }
        }
    }
    return FALSE;
}

/* The captures of the inner subs of the CV */
static SV *
S_capture_map(pTHX_ const CV *cv)
{
    dMY_CXT;
    SV ** const mapp = hv_fetch(MY_CXT.captured, (const char *)&cv,
                                sizeof(cv), 0);
    return mapp ? *mapp : NULL;
}

/* Why the lexical may be changed by other code, from its pad name and
   its value at compile-time, or NULL */
static const char *
S_static_why(pTHX_ const ictx *c, SV *map, PADOFFSET ix)
{
    const ivar * const v = &c->vars[ix];
    const PADNAME * const pn = PadnamelistARRAY(c->names)[ix];
    SV * const sv = PL_curpad[ix];
    if (PadnameOUTER(pn))
        return "outer lexical";
    if (PadnameTYPE(pn))
        return "declared type";
    if (S_captured(aTHX_ map, ix))
        return "captured by an inner sub";
    if (!sv || SvREFCNT(sv) != 1)
        /* a named sub or a BEGIN block holds it */
        return "referenced at compile-time";
    if (SvMAGICAL(sv) || SvREADONLY(sv)
        || (v->flags & VF_ARRAY
            ? (SvTYPE(sv) != SVt_PVAV || AvFILLp((AV *)sv) >= 0
               || AvNATIVE((AV *)sv))
            : (SvOK(sv) || SvTYPE(sv) >= SVt_PVAV)))
        return "set at compile-time";
    return NULL;
}

/* subs: the lexical padsv k is an arg of a sub which only copies it */
static bool
S_read_arg(pTHX_ const ictx *c, I32 k)
{
    int pos;
    bool tested, direct;
    const I32 p = S_consumer(c, k, &pos, &tested);
    I32 e;
    if (!c->du || p < 0 || OPI(p).o->op_type != OP_ENTERSUB)
        return FALSE;
    e = S_call_sub(aTHX_ c, p, &direct);
    return e >= 0 && direct && S_reads_args(aTHX_ c, e);
}

/* The roles of the ops of each lexical, before the rules are run */
static void
S_classify(pTHX_ ictx *c)
{
    SV * const map = c->swhy ? NULL : S_capture_map(aTHX_ c->cv);
    PADOFFSET ix;
    I32 i;

    if (c->swhy ? c->inner_eval : S_captured(aTHX_ map, 0))
        c->unknown = "string eval in an inner sub";
    for (i = 0; i < c->nops; i++)
        if (OPI(i).o->op_type == OP_AASSIGN
            && !(OPI(i).flags & OF_PARAMS))
            S_listassign(aTHX_ c, i);

    for (ix = 1; ix <= c->maxname; ix++) {
        ivar * const v = &c->vars[ix];
        const char *why;
        I32 u;
        if (!(v->flags & VF_NAMED))
            continue;
        why = c->swhy ? c->swhy[ix] : S_static_why(aTHX_ c, map, ix);
        if (why)
            S_var_any(aTHX_ c, ix, why, NULL);

        for (u = 0; u < v->nusers; u++)
            if (OPI(v->users[u]).flags & OF_UNSAFE)
                S_var_any(aTHX_ c, ix, "used in a sort or regex block", NULL);
        if (v->flags & VF_ARRAY) {
            S_array_uses(aTHX_ c, ix);
            continue;
        }
        for (u = 0; u < v->nusers; u++) {
            const I32 ui = v->users[u];
            const OP * const o = OPI(ui).o;
            switch (o->op_type) {
            case OP_PADSV: {
                const I32 p = OPI(ui).parent;
                if (o->op_private & OPpPAD_STATE) {
                    S_var_any(aTHX_ c, ix, "state", NULL);
                    break;
                }
                if (o->op_private & OPpLVAL_INTRO) {
                    I32 decl = ui;
                    v->flags |= VF_INTRO;
                    if (OPI(ui).opts & OPT_ON)
                        v->flags |= VF_PRAGMA;
                    if (OPI(ui).opts & OPT_FLOAT)
                        v->flags |= VF_FLOAT;
                    /* my $x = ...; or my $x; or my ($x, $y); as statement */
                    if (S_claimed(c, ui) && !(OPI(ui).flags & OF_CLAIMED))
                        decl = p;
                    else if (p >= 0 && (OPI(p).o->op_type == OP_LIST
                                        || OPI(p).o->op_type == OP_NULL)
                             && !(OPI(ui).flags & OF_CLAIMED))
                        decl = p;
                    if ((OPI(ui).flags & OF_CLAIMED) || S_is_stmt(c, decl))
                        OPI(ui).flags |= OF_STMTDECL;
                }
                if (o->op_private & OPpDEREF) {
                    S_var_any(aTHX_ c, ix, "dereferenced", NULL);
                    break;
                }
                if ((o->op_flags & (OPf_MOD|OPf_REF)) == OPf_MOD
                    && !(o->op_private & OPpLVAL_INTRO)
                    && (S_format_arg(c, ui) || S_read_arg(aTHX_ c, ui)))
                    /* only read */
                    S_used(aTHX_ c, ix, ui);
                else if (o->op_flags & (OPf_MOD|OPf_REF)) {
                    if (S_claimed(c, ui)) {
                        const OP * const po = OPI(p).o;
                        /* the assignment pushes the lexical as lvalue,
                           but $x++ a copy */
                        if (!(OPI(ui).flags & OF_CLAIMED)
                            && po->op_type != OP_POSTINC
                            && po->op_type != OP_POSTDEC
                            && po->op_type != OP_I_POSTINC
                            && po->op_type != OP_I_POSTDEC)
                            S_used(aTHX_ c, ix, p);
                        if (S_is_incdec(po->op_type))
                            /* an integer if its integer is cached */
                            v->flags |= VF_SENS|VF_NUMUSE;
                        else if (po->op_type != OP_SASSIGN
                                 && !(OPI(ui).flags & OF_CLAIMED)) {
                            /* op= reads it */
                            if (po->op_type == OP_CONCAT)
                                v->flags |= VF_SENS;
                            else if (!((S_base(po->op_type) == OP_ADD
                                        || S_base(po->op_type) == OP_SUBTRACT
                                        || S_base(po->op_type) == OP_MULTIPLY
                                        || po->op_type == OP_DIVIDE
                                        || po->op_type == OP_POW)
                                       && S_is_fraction(c, S_kid(c, p, 1))))
                                v->flags |= VF_PLEASED|VF_NUMUSE;
                            else
                                v->flags |= VF_NUMUSE;
                        }
                    }
                    else if (o->op_private & OPpLVAL_INTRO) {
                        /* my $x; as statement is undef, until it is
                           assigned to */
                        const I32 pp = OPI(ui).parent;
                        const bool list = pp >= 0
                            && (OPI(pp).o->op_type == OP_LIST
                                || OPI(pp).o->op_type == OP_NULL);
                        if ((o->op_flags & OPf_WANT) == OPf_WANT_VOID
                            && S_is_stmt(c, list ? pp : ui)) {
                            if (S_undef_unread(c, ui))
                                OPI(ui).flags |= OF_UNREAD;
                        }
                        else {
                            int pos;
                            bool tested;
                            const I32 cons = S_consumer(c, ui, &pos, &tested);
                            S_var_any(aTHX_ c, ix, "declared in",
                                      cons >= 0 ? OPI(cons).o : NULL);
                        }
                    }
                    else {
                        int pos;
                        bool tested;
                        const I32 cons = S_consumer(c, ui, &pos, &tested);
                        S_var_any(aTHX_ c, ix, "lvalue of",
                                  cons >= 0 ? OPI(cons).o
                                  : p >= 0 ? OPI(p).o : NULL);
                    }
                }
                else
                    S_used(aTHX_ c, ix, ui);
                break;
            }
            case OP_ENTERITER:
                v->flags |= VF_ITER;
                if (o->op_private & OPpLVAL_INTRO) {
                    v->flags |= VF_INTRO;
                    if (OPI(ui).opts & OPT_ON)
                        v->flags |= VF_PRAGMA;
                }
                else
                    S_var_any(aTHX_ c, ix, "foreach alias", NULL);
                break;
            default:
                if (S_has_rule(o->op_type) && OP_HAS_TARGLEX(o->op_type)
                    && (o->op_private & OPpTARGET_MY)) {
                    /* $x = $a + $b, which pushes $x */
                    S_used(aTHX_ c, ix, ui);
                    break;
                }
                S_var_any(aTHX_ c, ix, "used by", o);
                break;
            }
        }
        if (!(v->flags & VF_INTRO))
            S_var_any(aTHX_ c, ix, "not declared here", NULL);
    }
    /* ++ and += in loops */
    for (i = 0; i < c->nops; i++) {
        const OP * const o = OPI(i).o;
        const bool incdec = S_is_incdec(o->op_type);
        if (incdec || ((S_base(o->op_type) == OP_ADD
                        || S_base(o->op_type) == OP_SUBTRACT)
                       && (o->op_flags & OPf_STACKED))) {
            const I32 k = S_kid(c, i, 0);
            I32 bound;
            bool strict;
            const bool inc = o->op_type == OP_PREINC
                || o->op_type == OP_POSTINC || o->op_type == OP_I_PREINC
                || o->op_type == OP_I_POSTINC
                || S_base(o->op_type) == OP_ADD;
            if (k >= 0 && OPI(k).o->op_type == OP_PADSV
                && (c->vars[OPI(k).o->op_targ].flags & VF_NAMED)
                && S_loop_guard(c, i, OPI(k).o->op_targ, inc, &bound,
                                &strict, NULL, NULL)) {
                /* its rule depends on the types of the other side */
                OPI(i).flags |= OF_GUARDED;
                OPI(bound).flags |= OF_BOUND;
                if (c->ndeps == c->adeps) {
                    c->adeps = c->adeps ? c->adeps * 2 : 16;
                    Renew(c->deps, c->adeps, I32);
                }
                c->deps[c->ndeps++] = bound;
                c->deps[c->ndeps++] = i;
            }
        }
    }
}

/* The lexical array of the element op, if all its ops are known */
static PADOFFSET
S_elem_array(const ictx *c, I32 i)
{
    const OP * const o = OPI(i).o;
    const I32 av = S_first(c, i);
    if (o->op_type != OP_AELEM || av < 0 || OPI(av).o->op_type != OP_PADAV
        || S_nkids(c, i) != 2 || OPI(av).o->op_targ > c->maxname)
        return 0;
    {
        const ivar * const v = &c->vars[OPI(av).o->op_targ];
        return (v->flags & (VF_NAMED|VF_ARRAY)) == (VF_NAMED|VF_ARRAY)
            && !(v->ts.t & T_ANY) ? OPI(av).o->op_targ : 0;
    }
}

/* ---- the rules ---- */

/* The types of a constant */
static void
S_const_ts(pTHX_ const OP *o, tset *s)
{
    SV * const sv = cSVOPx(o)->op_sv;
    s->t = T_ANY;
    s->neg = s->pos = 0;
    if (!sv || SvROK(sv) || SvMAGICAL(sv) || SvTYPE(sv) >= SVt_PVAV
        || isGV_with_GP(sv))
        return;
    if (sv == &PL_sv_yes || sv == &PL_sv_no)
        s->t = T_BOOL;
    else if (!SvOK(sv))
        s->t = T_UNDEF;
    else if (SvPOK(sv))
        /* the constant of a constant sub is shared by all its ops, which
           may cache its number */
        s->t = SvNIOKp(sv) ? T_ANY : SvREFCNT(sv) > 1 ? T_STRN : T_STR;
    else if (SvIOK(sv)) {
        if (SvIsUV(sv) || SvNOKp(sv))
            return;
        s->t = T_INT;
        if (SvIVX(sv) >= 0)
            s->pos = S_bits((UV)SvIVX(sv));
        else if (SvIVX(sv) == IV_MIN)
            s->neg = NEGMAX;
        else
            s->neg = S_bits((UV)-SvIVX(sv));
    }
    else if (SvNOK(sv) && !SvIOKp(sv))
        s->t = SvREFCNT(sv) > 1 && SvNVX(sv) == Perl_floor(SvNVX(sv))
            ? T_NUMI : T_NUM;
}

/* The types a read of the lexical has */
static void
S_var_read(const ictx *c, PADOFFSET ix, tset *s)
{
    const ivar * const v = &c->vars[ix];
    *s = v->ts;
    if (s->t & T_ANY)
        return;
    if ((s->t & T_NUM) && (v->flags & VF_PLEASED))
        s->t = (U16)((s->t & ~T_NUM) | T_NUMI);
    if ((s->t & T_STR) && (v->flags & VF_NUMUSE))
        s->t = (U16)((s->t & ~T_STR) | T_STRN);
}

/* The op i computes integers, so it is any when it may overflow */
static bool
S_int_op(const ictx *c, I32 i)
{
    I32 k;
    switch (S_base(OPI(i).o->op_type)) {
    case OP_ADD: case OP_SUBTRACT: case OP_MULTIPLY: case OP_NEGATE:
    case OP_ABS:
        break;
    default:
        return FALSE;
    }
    for (k = S_first(c, i); k >= 0; k = OPI(k).next)
        if (S_real(OPI(k).o) && (!OPI(k).ts.t
                                 || (OPI(k).ts.t & ~(T_INT|T_BOOL))))
            return FALSE;
    return TRUE;
}

/* The value of the op i is stored into the lexical */
static void
S_store(pTHX_ ictx *c, PADOFFSET ix, const tset *s, I32 i)
{
    if (!s->t || !(c->vars[ix].flags & VF_NAMED))
        return;
    if (s->t & T_ANY)
        S_var_any(aTHX_ c, ix, S_int_op(c, i) ? "may overflow in"
                  : "assigned from", OPI(i).o);
    else
        S_var_add(aTHX_ c, ix, s->t, s->neg, s->pos);
}

/* + - * of two numbers */
static void
S_arith(pTHX_ ictx *c, I32 i, const tset *a, const tset *b, tset *r)
{
    const OPCODE type = S_base(OPI(i).o->op_type);
    const I32 ka = S_kid(c, i, 0), kb = S_kid(c, i, 1);
    U8 an, ap, bn, bp;
    r->t = 0;
    r->neg = r->pos = 0;
    if (!a->t || !b->t)
        return;
    if ((a->t | b->t) & ~T_NUMBER) {
        r->t = T_ANY;
        return;
    }
    if (S_irange(a, &an, &ap) && S_irange(b, &bn, &bp)) {
        /* integers, which overflow to an UV or NV */
        const bool ok = type == OP_ADD ? S_range_add(an, ap, bn, bp,
                                                     &r->neg, &r->pos)
            : type == OP_SUBTRACT ? S_range_sub(an, ap, bn, bp,
                                                &r->neg, &r->pos)
            : S_range_mul(an, ap, bn, bp, &r->neg, &r->pos);
        r->t = ok ? T_INT : T_ANY;
        return;
    }
    /* A NV with a fraction: the result is a NV. Else integers are
       added as integers. */
    if (S_is_fraction(c, ka) || S_is_fraction(c, kb)) {
        r->t = T_NUM;
        return;
    }
    if (OPI(i).opts & OPT_FLOAT) {
        /* as declared num: NV arithmetic, with integers a NV holds */
        if (!((a->t & T_INT) && (a->neg > NVBITS || a->pos > NVBITS))
            && !((b->t & T_INT) && (b->neg > NVBITS || b->pos > NVBITS))) {
            r->t = T_NUM;
            return;
        }
    }
    if ((a->t | b->t) & T_INT) {
        /* may also overflow to an UV */
        r->t = T_ANY;
        return;
    }
    r->t = T_INT|T_NUM;
    r->neg = NVBITS;
    r->pos = NVBITS;
}

/* The values of the kids are plain scalars, so the op is not overloaded.
   FALSE if a kid has no types yet. */
static bool
S_kids_ts(const ictx *c, I32 i, U16 *all)
{
    I32 k;
    *all = 0;
    for (k = S_first(c, i); k >= 0; k = OPI(k).next) {
        if (!S_real(OPI(k).o))
            continue;
        if (!OPI(k).ts.t)
            return FALSE;
        *all |= OPI(k).ts.t;
    }
    return TRUE;
}

static void
S_rule(pTHX_ ictx *c, I32 i)
{
    const OP * const o = OPI(i).o;
    const OPCODE type = S_base(o->op_type);
    const I32 k0 = S_kid(c, i, 0), k1 = S_kid(c, i, 1);
    const tset * const a = k0 >= 0 ? &OPI(k0).ts : NULL;
    const tset * const b = k1 >= 0 ? &OPI(k1).ts : NULL;
    tset r;
    PADOFFSET target = 0;	/* the lexical the result is stored into */
    U16 all;

    r.t = 0;
    r.neg = r.pos = 0;
    /* the lexical of $x op= or $x = op */
    if (S_is_assignop(type) && (o->op_flags & OPf_STACKED)) {
        if (k0 >= 0 && OPI(k0).o->op_type == OP_PADSV)
            target = OPI(k0).o->op_targ;
    }
    else if (S_has_rule(type) && OP_HAS_TARGLEX(type)
             && (o->op_private & OPpTARGET_MY))
        target = o->op_targ;

    switch (type) {
    case OP_CONST:
        S_const_ts(aTHX_ o, &r);
        break;

    case OP_UNDEF:
        r.t = k0 >= 0 ? T_ANY : T_UNDEF;
        break;

    case OP_NULL:
        /* passes its only value */
        if (S_nkids(c, i) == 1)
            r = *a;
        else
            r.t = T_ANY;
        break;

    case OP_PADSV: {
        const PADOFFSET ix = o->op_targ;
        if (!(c->vars[ix].flags & VF_NAMED)) {
            r.t = T_ANY;
            break;
        }
        if ((o->op_private & OPpLVAL_INTRO)
            && !(OPI(i).flags & (OF_STMTDECL|OF_UNREAD)))
            /* not always declared before it is used */
            S_var_add(aTHX_ c, ix, T_UNDEF, 0, 0);
        if ((o->op_private & OPpLVAL_INTRO) && (o->op_flags & OPf_MOD)
            && !S_claimed(c, i) && !(OPI(i).flags & OF_UNREAD))
            S_var_add(aTHX_ c, ix, T_UNDEF, 0, 0);
        S_var_read(c, ix, &r);
        break;
    }

    case OP_SASSIGN:
        if (k1 < 0 || (o->op_private
                       & (OPpASSIGN_BACKWARDS|OPpASSIGN_CV_TO_GV))) {
            r.t = T_ANY;
            break;
        }
        r = *a;
        if (OPI(k1).o->op_type == OP_PADSV
            && !(OPI(k1).o->op_private & (OPpDEREF|OPpPAD_STATE)))
            S_store(aTHX_ c, OPI(k1).o->op_targ, &r, k0);
        break;

    case OP_AASSIGN:
        if (OPI(i).flags & OF_PARAMS) {
            /* subs: my ($x, $y) = @_; the args of the calls */
            I32 l;
            U8 n = 0;
            for (l = S_first(c, k1); l >= 0; l = OPI(l).next)
                if (S_real(OPI(l).o))
                    S_store(aTHX_ c, OPI(l).o->op_targ, &c->seeds[n++], l);
        }
        else if (OPI(i).flags & OF_LISTASSIGN) {
            /* my ($x, $y) = ($v, $w) */
            I32 l = S_first(c, k1), v = S_first(c, k0);
            for (; l >= 0; l = OPI(l).next) {
                if (!S_real(OPI(l).o))
                    continue;
                while (v >= 0 && !S_real(OPI(v).o))
                    v = OPI(v).next;
                if (v >= 0) {
                    S_store(aTHX_ c, OPI(l).o->op_targ, &OPI(v).ts, v);
                    v = OPI(v).next;
                }
                else
                    S_var_add(aTHX_ c, OPI(l).o->op_targ, T_UNDEF, 0, 0);
            }
        }
        r.t = T_ANY;
        break;

    case OP_ADD:
    case OP_SUBTRACT:
    case OP_MULTIPLY:
        if (!a || !b) {
            r.t = T_ANY;
            break;
        }
        if (OPI(i).flags & OF_GUARDED) {
            /* $i += $n in a loop while $i < $max */
            const I32 p = OPI(i).parent;
            I32 bound = -1;
            bool strict = TRUE;
            U8 xn, xp, sn, sp, vn, vp;
            PERL_UNUSED_VAR(p);
            (void)S_loop_guard(c, i, target, type == OP_ADD, &bound, &strict,
                               NULL, NULL);
            if (!a->t || !b->t || bound < 0 || !OPI(bound).ts.t)
                break;
            if (S_irange(a, &vn, &vp) && S_irange(b, &sn, &sp)
                && S_irange(&OPI(bound).ts, &xn, &xp)
                && type == OP_ADD && !sn && xp < IVBITS && sp < IVBITS) {
                /* $i < $max, so $i + $n <= $max + $n */
                r.t = T_INT;
                r.neg = vn;
                r.pos = (U8)((xp > sp ? xp : sp) + 1);
                if (vp > r.pos)
                    r.pos = vp;
                break;
            }
            if (S_irange(a, &vn, &vp) && S_irange(b, &sn, &sp)
                && S_irange(&OPI(bound).ts, &xn, &xp)
                && type == OP_SUBTRACT && !sn && xn < IVBITS
                && sp < IVBITS) {
                r.t = T_INT;
                r.pos = vp;
                r.neg = (U8)((xn > sp ? xn : sp) + 1);
                if (vn > r.neg)
                    r.neg = vn;
                break;
            }
        }
        S_arith(aTHX_ c, i, a, b, &r);
        break;

    case OP_I_ADD:
    case OP_I_SUBTRACT:
    case OP_I_MULTIPLY:
        /* wrap around */
        if (!S_kids_ts(c, i, &all) || !a || !b)
            break;
        if (all & ~T_PLAIN)
            r.t = T_ANY;
        else {
            U8 an, ap, bn, bp;
            r.t = T_INT;
            if (!(S_irange(a, &an, &ap) && S_irange(b, &bn, &bp)
                  && (type == OP_I_ADD ? S_range_add(an, ap, bn, bp,
                                                     &r.neg, &r.pos)
                      : type == OP_I_SUBTRACT ? S_range_sub(an, ap, bn, bp,
                                                           &r.neg, &r.pos)
                      : S_range_mul(an, ap, bn, bp, &r.neg, &r.pos)))) {
                r.neg = NEGMAX;
                r.pos = IVBITS;
            }
        }
        break;

    case OP_I_DIVIDE:
    case OP_I_MODULO:
    case OP_I_NEGATE:
        if (!S_kids_ts(c, i, &all))
            break;
        if (all & ~T_PLAIN)
            r.t = T_ANY;
        else {
            r.t = T_INT;
            r.neg = NEGMAX;
            r.pos = IVBITS;
        }
        break;

    case OP_DIVIDE:
        if (!S_kids_ts(c, i, &all) || !a || !b)
            break;
        /* A NV, but for integers a NV does not hold */
        if ((all & ~T_NUMBER)
            || ((a->t & T_INT) && (a->neg > NVBITS || a->pos > NVBITS)))
            r.t = T_ANY;
        else
            r.t = T_NUM;
        break;

    case OP_MODULO: {
        U8 an, ap, bn, bp;
        if (!a || !b || !a->t || !b->t)
            break;
        if (S_irange(a, &an, &ap) && S_irange(b, &bn, &bp)) {
            /* the sign of the right side */
            r.t = T_INT;
            r.neg = bn > IVBITS ? IVBITS : bn;
            r.pos = bp;
        }
        else
            r.t = T_ANY;
        break;
    }

    case OP_POW:
        if (!S_kids_ts(c, i, &all))
            break;
        /* an integer power is an integer */
        if (!(all & ~T_NUMBER)
            && (S_is_fraction(c, k1)
                || ((OPI(i).opts & OPT_FLOAT) && a && b
                    && (a->t & T_NUMS) && !(a->t & ~T_NUMS)
                    && (!(b->t & T_INT)
                        || (b->neg <= NVBITS && b->pos <= NVBITS)))))
            r.t = T_NUM;
        else
            r.t = T_ANY;
        break;

    case OP_NEGATE:
        if (!a || !a->t)
            break;
        if (!(a->t & ~(T_INT|T_BOOL))) {
            U8 n, p;
            (void)S_irange(a, &n, &p);
            if (n > IVBITS)
                r.t = T_ANY;	/* -IV_MIN */
            else {
                r.t = T_INT;
                r.neg = p;
                r.pos = n;
            }
        }
        else if (a->t == T_NUM
                 || (!(a->t & ~T_NUMS) && (OPI(i).opts & OPT_FLOAT)))
            r.t = T_NUM;
        else if (!(a->t & ~T_NUMS)) {
            /* the cached integer is negated */
            r.t = T_INT|T_NUM;
            r.neg = r.pos = NVBITS;
        }
        else
            r.t = T_ANY;
        break;

    case OP_ABS:
        if (!a || !a->t)
            break;
        if (!(a->t & ~(T_INT|T_BOOL))) {
            U8 n, p;
            (void)S_irange(a, &n, &p);
            if (n > IVBITS)
                r.t = T_ANY;
            else {
                r.t = T_INT;
                r.pos = n > p ? n : p;
            }
        }
        else if (!(a->t & ~T_NUMS)) {
            r.t = T_INT|T_NUM;
            r.pos = NVBITS;
        }
        else
            r.t = T_ANY;
        break;

    case OP_INT:
        if (!a || !a->t)
            break;
        if (!(a->t & ~(T_INT|T_BOOL))) {
            r.t = T_INT;
            (void)S_irange(a, &r.neg, &r.pos);
        }
        else
            r.t = T_ANY;	/* also an UV, or a NV */
        break;

    case OP_SQRT: case OP_SIN: case OP_COS: case OP_EXP: case OP_LOG:
    case OP_ATAN2:
        if (!S_kids_ts(c, i, &all))
            break;
        r.t = k0 >= 0 && !(all & ~T_PLAIN) ? T_NUM : T_ANY;
        break;

    case OP_RAND:
        if (!S_kids_ts(c, i, &all))
            break;
        r.t = !(all & ~T_PLAIN) ? T_NUM : T_ANY;
        break;

    case OP_NOT:
        if (!S_kids_ts(c, i, &all))
            break;
        r.t = !(all & ~T_PLAIN) ? T_BOOL : T_ANY;
        break;

    case OP_DEFINED:
        r.t = T_BOOL;
        break;

    case OP_LT: case OP_GT: case OP_LE: case OP_GE: case OP_EQ: case OP_NE:
    case OP_I_LT: case OP_I_GT: case OP_I_LE: case OP_I_GE: case OP_I_EQ:
    case OP_I_NE:
    case OP_S_LT: case OP_S_GT: case OP_S_LE: case OP_S_GE: case OP_S_EQ:
    case OP_S_NE:
        if (!S_kids_ts(c, i, &all))
            break;
        r.t = !(all & ~T_PLAIN) ? T_BOOL : T_ANY;
        break;

    case OP_CMP:
    case OP_I_CMP:
    case OP_S_CMP:
        if (!S_kids_ts(c, i, &all))
            break;
        if (all & ~T_PLAIN)
            r.t = T_ANY;
        else {
            /* undef with a NaN */
            r.t = (U16)(type == OP_CMP && (all & ~(T_INT|T_BOOL))
                        ? T_INT|T_UNDEF : T_INT);
            r.neg = r.pos = 1;
        }
        break;

    case OP_LENGTH:
        if (!S_kids_ts(c, i, &all))
            break;
        /* undef of undef */
        r.t = (U16)((all & (T_UNDEF|T_ANY|T_AREF|T_HREF|T_CODE|T_REF))
                    || k0 < 0 ? T_INT|T_UNDEF : T_INT);
        r.pos = LENBITS;
        break;

    case OP_ORD:
        r.t = T_INT;
        r.pos = IVBITS;
        break;

    case OP_INDEX:
    case OP_RINDEX:
        r.t = T_INT;
        r.neg = 1;
        r.pos = LENBITS;
        break;

    case OP_CONCAT:
        if (!S_kids_ts(c, i, &all))
            break;
        r.t = !(all & ~T_PLAIN) ? T_STR : T_ANY;
        break;

    case OP_STRINGIFY: case OP_JOIN: case OP_SPRINTF: case OP_CHR:
    case OP_UC: case OP_LC: case OP_UCFIRST: case OP_LCFIRST:
    case OP_QUOTEMETA:
        r.t = T_STR;
        break;

    case OP_SUBSTR:
        /* undef outside of the string, or a lvalue */
        r.t = (o->op_flags & OPf_MOD)
            || (o->op_private & OPpMAYBE_LVSUB) || S_nkids(c, i) > 3
            ? T_ANY : T_STR|T_UNDEF;
        break;

    case OP_PREINC: case OP_PREDEC: case OP_POSTINC: case OP_POSTDEC:
    case OP_I_PREINC: case OP_I_PREDEC: case OP_I_POSTINC:
    case OP_I_POSTDEC: {
        const bool inc = type == OP_PREINC || type == OP_POSTINC
            || type == OP_I_PREINC || type == OP_I_POSTINC;
        const bool post = type == OP_POSTINC || type == OP_POSTDEC
            || type == OP_I_POSTINC || type == OP_I_POSTDEC;
        tset old, new_;
        PADOFFSET ix;	/* the lexical, or the array of the element */
        bool elem = FALSE;
        if (k0 >= 0 && OPI(k0).o->op_type == OP_PADSV
            && (c->vars[OPI(k0).o->op_targ].flags & VF_NAMED)) {
            ix = OPI(k0).o->op_targ;
            old = c->vars[ix].ts;
        }
        else if (k0 >= 0 && (ix = S_elem_array(c, k0))) {
            /* undef for a new element */
            elem = TRUE;
            old = OPI(k0).ts;
        }
        else {
            r.t = T_ANY;
            break;
        }
        if (!old.t)
            break;
        new_.t = 0;
        new_.neg = new_.pos = 0;
        if (old.t & (T_ANY|T_STRS|T_AREF|T_HREF|T_CODE|T_REF))
            /* also the magic string increment */
            new_.t = T_ANY;
        else {
            if (old.t & (T_INT|T_BOOL|T_UNDEF)) {
                U8 n = old.t & T_INT ? old.neg : 0;
                U8 p = old.t & T_INT ? old.pos : 0;
                if ((old.t & T_BOOL) && !p)
                    p = 1;
                if (!elem && (OPI(i).flags & OF_GUARDED)) {
                    I32 bound = -1;
                    bool strict = TRUE;
                    U8 xn, xp;
                    (void)S_loop_guard(c, i, ix, inc, &bound, &strict,
                                       NULL, NULL);
                    if (bound < 0 || !OPI(bound).ts.t)
                        break;
                    if (S_irange(&OPI(bound).ts, &xn, &xp)
                        && (strict || (inc ? xp < IVBITS : xn <= IVBITS))) {
                        /* up to the other side of the condition, or one
                           more with <= */
                        if (!strict) {
                            if (inc)
                                xp++;
                            else
                                xn++;
                        }
                        new_.t = T_INT;
                        new_.neg = inc ? n : (xn > n ? xn : n);
                        new_.pos = inc ? (xp > p ? xp : p) : p;
                    }
                }
                if (!new_.t) {
                    U8 rn, rp;
                    if (inc ? S_range_add(n, p, 0, 1, &rn, &rp)
                            : S_range_sub(n, p, 0, 1, &rn, &rp)) {
                        new_.t = T_INT;
                        new_.neg = rn;
                        new_.pos = rp;
                    }
                    else
                        new_.t = T_ANY;	/* an UV or NV */
                }
            }
            if (old.t & T_NUMS) {
                /* an integer if its integer is cached */
                if ((c->vars[ix].flags & VF_PLEASED)
                    && !(OPI(i).opts & OPT_FLOAT))
                    new_.t = T_ANY;
                else if (!(new_.t & T_ANY))
                    new_.t |= T_NUM;
            }
        }
        if ((new_.t & T_ANY) && !(old.t & ~(T_INT|T_BOOL|T_UNDEF)))
            S_var_any(aTHX_ c, ix, "may overflow in", o);
        S_var_add(aTHX_ c, ix, new_.t, new_.neg, new_.pos);
        if (post) {
            /* a copy of the old value, 0 for undef */
            r = old;
            if (r.t & T_UNDEF)
                r.t = (U16)((r.t & ~T_UNDEF) | T_INT);
        }
        else
            r = new_;
        break;
    }

    case OP_RV2AV:
        /* subs: the number of args, of an @_ which is only read */
        if (c->du && c->self >= 0 && c->readonly && S_is_defav(aTHX_ c, i)
            && (o->op_flags & OPf_WANT) == OPf_WANT_SCALAR
            && !(o->op_flags & (OPf_MOD|OPf_REF))
            && !(o->op_private & OPpLVAL_INTRO)) {
            r.t = T_INT;
            r.pos = AVBITS;
        }
        else
            r.t = T_ANY;
        break;

    case OP_AELEM: {
        /* an element of a lexical array with all its ops known */
        const PADOFFSET ax = S_elem_array(c, i);
        r.t = T_ANY;
        if (OPI(i).arg) {
            /* subs: $_[N], the arg itself.  It has the types of the arg
               whenever it is read, if nothing can change it while the
               sub runs.  The reads of the sub may cache its integer or
               number. */
            const U8 n = (U8)(OPI(i).arg - 1);
            if (c->atyped && c->seeds[n].t) {
                r = c->seeds[n];
                if ((r.t & T_NUM) && (c->aread[n] & RC_NUM))
                    r.t = (U16)((r.t & ~T_NUM) | T_NUMI);
                if ((r.t & T_STR) && (c->aread[n] & (RC_NUM|RC_NV|RC_NEG)))
                    r.t = (U16)((r.t & ~T_STR) | T_STRN);
            }
            break;
        }
        if (ax) {
            ivar * const av = &c->vars[ax];
            /* The index is checked with the final types: with a proven
               index until then. */
            const bool ok = !(OPI(i).flags & OF_BADINDEX);
            if ((o->op_flags & OPf_MOD) && !ok && !(av->flags & VF_GAPS)) {
                /* The store may extend the array by more than one
                   element: the elements between have no value. */
                I32 u;
                av->flags |= VF_GAPS;
                for (u = 0; u < av->nusers; u++)
                    S_push(aTHX_ c, OPI(av->users[u]).parent);
            }
            r = av->ts;
            if ((r.t & T_NUM) && (av->flags & VF_PLEASED))
                r.t = (U16)((r.t & ~T_NUM) | T_NUMI);
            if ((r.t & T_STR) && (av->flags & VF_NUMUSE))
                r.t = (U16)((r.t & ~T_STR) | T_STRN);
            /* outside of the array, and between its elements, undef */
            if (!ok || (av->flags & VF_GAPS))
                r.t |= T_UNDEF;
        }
        break;
    }

    case OP_PUSH:
    case OP_UNSHIFT:
        /* the new size */
        r.t = T_INT;
        r.pos = AVBITS;
        break;

    case OP_AND:
    case OP_OR:
    case OP_DOR:
        if (a)
            S_set_ts(aTHX_ c, i, a);
        if (b)
            S_set_ts(aTHX_ c, i, b);
        return;

    case OP_COND_EXPR: {
        const I32 k2 = S_kid(c, i, 2);
        if (b)
            S_set_ts(aTHX_ c, i, b);
        if (k2 >= 0)
            S_set_ts(aTHX_ c, i, &OPI(k2).ts);
        return;
    }

    case OP_ENTERITER: {
        /* for my $i ($from .. $to): the integers of the range, if one
           end is a number */
        const PADOFFSET ix = o->op_targ;
        r.t = T_ANY;
        if (ix && ix <= c->maxname && (c->vars[ix].flags & VF_NAMED)) {
            I32 list, from, to;
            tset v;
            v.t = T_ANY;
            v.neg = v.pos = 0;
            if ((o->op_flags & OPf_STACKED)
                && (list = S_kid(c, i, 0)) >= 0
                && OPI(list).o->op_type == OP_NULL
                && S_nkids(c, list) == 2
                && (from = S_kid(c, list, 0)) >= 0
                && (to = S_kid(c, list, 1)) >= 0) {
                const tset * const f = &OPI(from).ts, * const t = &OPI(to).ts;
                if (!f->t || !t->t)
                    return;
                if ((f->t && !(f->t & ~T_NUMBER))
                    || (t->t && !(t->t & ~T_NUMBER))) {
                    U8 n, p;
                    v.t = T_INT;
                    v.neg = S_irange(f, &n, &p) ? n : NEGMAX;
                    v.pos = S_irange(t, &n, &p) ? p : IVBITS;
                }
            }
            if (v.t & T_ANY)
                S_var_any(aTHX_ c, ix, "foreach alias", NULL);
            else
                S_var_add(aTHX_ c, ix, v.t, v.neg, v.pos);
        }
        break;
    }

    case OP_AV2ARYLEN:
        /* $#a as rvalue */
        if (o->op_flags & OPf_MOD)
            r.t = T_ANY;
        else {
            r.t = T_INT;
            r.neg = 1;
            r.pos = AVBITS;
        }
        break;

    case OP_PADAV:
        /* the size of the array */
        if ((o->op_flags & (OPf_MOD|OPf_REF))
            || (o->op_flags & OPf_WANT) != OPf_WANT_SCALAR
            || (o->op_private & OPpLVAL_INTRO))
            r.t = T_ANY;
        else {
            r.t = T_INT;
            r.pos = AVBITS;
        }
        break;

    case OP_SHIFT:
        /* subs: my $x = shift; of a param */
        if (OPI(i).param)
            r = c->seeds[OPI(i).param - 1];
        else
            r.t = T_ANY;
        break;

    case OP_ENTERSUB: {
        /* subs: in scalar context, the return values of a closed sub */
        bool direct;
        const I32 e = c->du && (o->op_flags & OPf_WANT) == OPf_WANT_SCALAR
            ? S_call_sub(aTHX_ c, i, &direct) : -1;
        r.t = T_ANY;
        if (e >= 0 && direct) {
            dMY_CXT;
            const dsub * const s = &MY_CXT.subs[e];
            if (s->lexical && !s->escaped && !(s->R.t & T_ANY) && s->R.t)
                r = s->R;
        }
        break;
    }

    case OP_ANONLIST:
        r.t = T_AREF;
        break;
    case OP_ANONHASH:
        r.t = T_HREF;
        break;
    case OP_ANONCODE:
        r.t = T_CODE;
        break;
    case OP_SREFGEN:
    case OP_REFGEN: {
        /* sub { } */
        const I32 l = k0 >= 0 ? S_leaf(c, k0) : -1;
        r.t = l >= 0 && OPI(l).o->op_type == OP_ANONCODE ? T_CODE : T_REF;
        break;
    }

    default:
        r.t = T_ANY;
        break;
    }

    if (r.t) {
        S_set(aTHX_ c, i, r.t, r.neg, r.pos);
        if (target)
            S_store(aTHX_ c, target, &r, i);
    }
}

/* ---- the proven ops ---- */

/* The native type of the value of a kid, as the native type optimizer
   sees it: a constant, a typed lexical or a proven op */
static U8
S_kid_nt(const ictx *c, I32 k, bool *is_const)
{
    const OP *o;
    *is_const = FALSE;
    if (k < 0)
        return type_none;
    o = OPI(k).o;
    if (o->op_type == OP_CONST) {
        const SV * const sv = cSVOPo->op_sv;
        *is_const = TRUE;
        if (!sv || (o->op_private & (OPpCONST_BARE|OPpCONST_STRICT))
            || SvROK(sv) || SvMAGICAL(sv))
            return type_none;
        if (SvPOK(sv))
            return type_str;
        if (SvNOK(sv))
            return type_num;
        if (SvIOK(sv))
            return SvIsUV(sv) ? type_uint : type_int;
        return type_none;
    }
    return OPI(k).nt;
}

/* as S_native_unify in op.c */
static U8
S_unify(const ictx *c, I32 ka, U8 ta, bool ca, I32 kb, U8 tb, bool cb)
{
    if (ta == tb || ta == type_none || tb == type_none)
        return ta == tb ? ta : type_none;
    if (ta == type_str && cb)
        return type_str;
    if (tb == type_str && ca)
        return type_str;
    if (ta == type_int && ca && tb == type_num) {
        /* an integer constant as NV, which holds it */
        const IV iv = SvIVX(cSVOPx(OPI(ka).o)->op_sv);
        return iv >= -((IV)1 << NVBITS) && iv <= ((IV)1 << NVBITS)
            ? type_num : type_none;
    }
    if (tb == type_int && cb && ta == type_num) {
        const IV iv = SvIVX(cSVOPx(OPI(kb).o)->op_sv);
        return iv >= -((IV)1 << NVBITS) && iv <= ((IV)1 << NVBITS)
            ? type_num : type_none;
    }
    return type_none;
}

/* The kid reads a lexical, an element or a shared constant, whose
   cached integer some op depends on */
static bool
S_loud(const ictx *c, I32 k)
{
    const OP *o;
    if (k < 0)
        return FALSE;
    o = OPI(k).o;
    if (o->op_type == OP_CONST) {
        const SV * const sv = cSVOPo->op_sv;
        return sv && SvREFCNT(sv) > 1 && SvNOK(sv)
            && SvNVX(sv) == Perl_floor(SvNVX(sv));
    }
    /* subs: $_[N] is the SV of a caller, who may depend on it */
    if (OPI(k).arg)
        return TRUE;
    if (o->op_type == OP_AELEM) {
        const I32 av = S_first(c, k);
        return av >= 0 && OPI(av).o->op_type == OP_PADAV
            && (c->vars[OPI(av).o->op_targ].flags & VF_SENS);
    }
    return o->op_type == OP_PADSV
        && (c->vars[o->op_targ].flags & VF_SENS);
}

/* The kid reads a lexical or an element, whose integer another op may
   have cached */
static bool
S_pleased(const ictx *c, I32 k)
{
    const OP * const o = OPI(k).o;
    if (OPI(k).arg)
        return TRUE;
    if (o->op_type == OP_AELEM) {
        const I32 av = S_first(c, k);
        return av >= 0 && OPI(av).o->op_type == OP_PADAV
            && (c->vars[OPI(av).o->op_targ].flags & VF_PLEASED);
    }
    return o->op_type == OP_PADSV
        && (c->vars[o->op_targ].flags & VF_PLEASED);
}

/* The native type of the lexical or of the array of the element op k,
   as lvalue, with its flags */
static U8
S_target_type(const ictx *c, I32 k, U32 *flags)
{
    const OP *o;
    *flags = 0;
    if (k < 0)
        return type_none;
    o = OPI(k).o;
    if (o->op_type == OP_PADSV) {
        if (o->op_private & (OPpDEREF|OPpPAD_STATE))
            return type_none;
        *flags = c->vars[o->op_targ].flags;
        return c->vars[o->op_targ].type;
    }
    if (o->op_type == OP_AELEM) {
        const I32 av = S_first(c, k);
        if (av < 0 || OPI(av).o->op_type != OP_PADAV || S_nkids(c, k) != 2
            || (OPI(av).o->op_private & OPpLVAL_INTRO)
            || (o->op_private & (OPpLVAL_INTRO|OPpLVAL_DEFER|OPpDEREF
                                 |OPpMAYBE_LVSUB)))
            return type_none;
        *flags = c->vars[OPI(av).o->op_targ].flags;
        return c->vars[OPI(av).o->op_targ].type;
    }
    return type_none;
}

/* The native type of the op, if the native type optimizer may convert
   it: the native op has the same result and the same side effects. */
static U8
S_prove(pTHX_ ictx *c, I32 i)
{
    const OP * const o = OPI(i).o;
    const OPCODE type = S_base(o->op_type);
    const I32 k0 = S_kid(c, i, 0), k1 = S_kid(c, i, 1);
    const tset * const ts = &OPI(i).ts;
    const bool floaty = cBOOL(OPI(i).opts & OPT_FLOAT);
    bool c0, c1;
    U8 t0, t1, t;
    U32 tf;

    if (!(OPI(i).opts & OPT_ON))
        return type_none;
    switch (type) {
    case OP_PADSV:
        if ((o->op_flags & (OPf_MOD|OPf_REF))
            || (o->op_private & (OPpLVAL_INTRO|OPpDEREF|OPpPAD_STATE)))
            return type_none;
        return c->vars[o->op_targ].type;

    case OP_PADAV:
        /* the size of a native array */
        if ((o->op_flags & (OPf_MOD|OPf_REF))
            || (o->op_flags & OPf_WANT) != OPf_WANT_SCALAR
            || (o->op_private & OPpLVAL_INTRO))
            return type_none;
        return c->vars[o->op_targ].type ? type_int : type_none;

    case OP_AV2ARYLEN:
        if ((o->op_flags & OPf_MOD) || k0 < 0
            || OPI(k0).o->op_type != OP_PADAV
            || (OPI(k0).o->op_private & OPpLVAL_INTRO))
            return type_none;
        return c->vars[OPI(k0).o->op_targ].type ? type_int : type_none;

    case OP_AELEM:
        /* an element of a native array */
        if (o->op_flags & (OPf_MOD|OPf_REF))
            return type_none;
        if (OPI(i).arg) {
            /* subs: $_[N] is boxed, and unboxed as arg of a native op.
               An int has no other flags, which a read could change. */
            const tset * const s = &c->seeds[OPI(i).arg - 1];
            if (!c->atyped)
                return type_none;
            if (s->t == T_INT)
                return type_int;
#ifdef PERL_NATIVE_NUM
            if (s->t == T_NUM)
                return type_num;
#endif
            return type_none;
        }
        return S_target_type(c, i, &tf);

    case OP_SASSIGN: {
        if (k1 < 0 || (o->op_private
                       & (OPpASSIGN_BACKWARDS|OPpASSIGN_CV_TO_GV)))
            return type_none;
        t = S_target_type(c, k1, &tf);
        t0 = S_kid_nt(c, k0, &c0);
        switch (t) {
        case type_int:
            return OPI(k0).ts.t == T_INT
                && (t0 == type_int || t0 == type_none) ? type_int : type_none;
        case type_num:
            if (OPI(k0).ts.t == T_NUM && (t0 == type_num || t0 == type_none))
                return type_num;
            /* with the integers a NV holds */
            if (floaty && OPI(k0).ts.t && !(OPI(k0).ts.t & ~(T_INT|T_NUMS))
                && (!(OPI(k0).ts.t & T_INT)
                    || (OPI(k0).ts.neg <= NVBITS && OPI(k0).ts.pos <= NVBITS))
                && t0 != type_str && t0 != type_uint)
                return type_num;
            return type_none;
        case type_str:
            return OPI(k0).ts.t == T_STR
                && (t0 == type_str || t0 == type_none) ? type_str : type_none;
        default:
            return type_none;
        }
    }

    case OP_PREINC: case OP_PREDEC: case OP_POSTINC: case OP_POSTDEC:
    case OP_I_PREINC: case OP_I_PREDEC: case OP_I_POSTINC:
    case OP_I_POSTDEC:
        /* the lexical or array is an int: it never overflows */
        return S_target_type(c, k0, &tf) == type_int ? type_int : type_none;

    case OP_NEGATE:
    case OP_I_NEGATE:
    case OP_ABS:
    case OP_NOT:
    case OP_SQRT: case OP_SIN: case OP_COS: case OP_EXP: case OP_LOG:
        if (k0 < 0 || S_nkids(c, i) != 1)
            return type_none;
        t = S_kid_nt(c, k0, &c0);
        if (c0)
            return type_none;
        if (t == type_int) {
            if (type == OP_NOT)
                return type_int;
            if (type == OP_I_NEGATE)
                return type_int;
            /* not of IV_MIN */
            return (type == OP_NEGATE || type == OP_ABS) && ts->t == T_INT
                ? type_int : type_none;
        }
        if (t == type_num) {
            if (type == OP_NEGATE)
                /* an integer if its integer is cached */
                return floaty || !S_pleased(c, k0) ? type_num : type_none;
            return type != OP_I_NEGATE && type != OP_ABS && type != OP_NOT
                ? type_num : type_none;
        }
        return type_none;

    case OP_ADD: case OP_SUBTRACT: case OP_MULTIPLY: case OP_DIVIDE:
    case OP_POW:
    case OP_I_ADD: case OP_I_SUBTRACT: case OP_I_MULTIPLY: case OP_I_DIVIDE:
    case OP_I_MODULO:
    case OP_LT: case OP_GT: case OP_LE: case OP_GE: case OP_EQ: case OP_NE:
    case OP_I_LT: case OP_I_GT: case OP_I_LE: case OP_I_GE: case OP_I_EQ:
    case OP_I_NE: {
        const bool cmp = type == OP_LT || type == OP_GT || type == OP_LE
            || type == OP_GE || type == OP_EQ || type == OP_NE
            || type == OP_I_LT || type == OP_I_GT || type == OP_I_LE
            || type == OP_I_GE || type == OP_I_EQ || type == OP_I_NE;
        const bool iop = type == OP_I_ADD || type == OP_I_SUBTRACT
            || type == OP_I_MULTIPLY || type == OP_I_DIVIDE
            || type == OP_I_MODULO || type == OP_I_LT || type == OP_I_GT
            || type == OP_I_LE || type == OP_I_GE || type == OP_I_EQ
            || type == OP_I_NE;
        if (k0 < 0 || k1 < 0 || S_nkids(c, i) != 2)
            return type_none;
        t1 = S_kid_nt(c, k1, &c1);
        if (o->op_flags & OPf_STACKED) {
            /* $x op= value: $x = $x op value, with the value converted */
            const OP * const lo = OPI(k0).o;
            const tset * const vs = &OPI(k1).ts;
            if (cmp || (lo->op_private & OPpLVAL_INTRO))
                return type_none;
            t = S_target_type(c, k0, &tf);
            if (t == type_int) {
                if (type == OP_DIVIDE || type == OP_POW || !vs->t
                    || (vs->t & ~(T_INT|T_BOOL))
                    || (t1 != type_int && t1 != type_none))
                    return type_none;
                return type_int;
            }
            if (t == type_num) {
                if (iop || !vs->t || (vs->t & ~(T_INT|T_BOOL|T_NUMS))
                    || t1 == type_str || t1 == type_uint
                    || (t1 == type_int && !c1))
                    return type_none;
                if ((vs->t & T_INT) && (vs->neg > NVBITS || vs->pos > NVBITS))
                    return type_none;
                if (floaty)
                    return type_num;
                /* a NV with a fraction, no integer is cached. And a
                   division, when nothing depends on the cache. */
                if (S_is_fraction(c, k1))
                    return type_num;
                if (type == OP_DIVIDE && !(tf & VF_SENS) && !S_loud(c, k1))
                    return type_num;
                return type_none;
            }
            return type_none;
        }
        t0 = S_kid_nt(c, k0, &c0);
        if (c0 && c1)
            return type_none;
        t = S_unify(c, k0, t0, c0, k1, t1, c1);
        if (t == type_int) {
            if (type == OP_DIVIDE || type == OP_POW)
                return type_none;
            if (cmp || iop)
                return type_int;
            /* without overflow */
            return ts->t == T_INT ? type_int : type_none;
        }
        if (t == type_num) {
            if (iop)
                return type_none;
            if (floaty)
                return cmp ? type_int : type_num;
            if (cmp) {
                /* The comparison caches the integer of its right side,
                   and of the left one if the right one is an integer. */
                if (S_is_fraction(c, k1))
                    return type_int;
                return !S_loud(c, k0) && !S_loud(c, k1)
                    ? type_int : type_none;
            }
            if (type == OP_DIVIDE) {
                if (S_is_fraction(c, k1))
                    return type_num;
                return !S_loud(c, k0) && !S_loud(c, k1)
                    ? type_num : type_none;
            }
            if (type == OP_POW)
                return S_is_fraction(c, k1) ? type_num : type_none;
            /* + - *: integers are added as integers */
            return S_is_fraction(c, k0) || S_is_fraction(c, k1)
                ? type_num : type_none;
        }
        return type_none;
    }

    case OP_S_LT: case OP_S_GT: case OP_S_LE: case OP_S_GE: case OP_S_EQ:
    case OP_S_NE: case OP_S_CMP:
        if (k0 < 0 || k1 < 0 || S_nkids(c, i) != 2)
            return type_none;
        t0 = S_kid_nt(c, k0, &c0);
        t1 = S_kid_nt(c, k1, &c1);
        if (t0 != type_str || t1 != type_str || (c0 && c1))
            return type_none;
        return type_int;

    case OP_LENGTH:
    case OP_ORD:
        if (k0 < 0 || S_nkids(c, i) != 1)
            return type_none;
        t0 = S_kid_nt(c, k0, &c0);
        return t0 == type_str && !c0 ? type_int : type_none;

    default:
        return type_none;
    }
}

/* ---- one optree ---- */

static const char *
S_cv_desc(pTHX_ const CV *cv, const OP *root)
{
    if (!cv)
        return PL_in_eval ? "eval" : "main program";
    if (root->op_type == OP_LEAVEWRITE)
        return "format";
    {
        SV * const sv = sv_2mortal(newSVpvs("sub "));
        if (CvANON(cv) || (!CvNAMED(cv) && !CvGV(cv)))
            sv_catpvs(sv, "__ANON__");
        else
            sv_catsv(sv, cv_name((CV *)cv, NULL, 0));
        return SvPVX_const(sv);
    }
}

/* The lexicals of the CV, before the walk */
static void
S_ictx_init(pTHX_ ictx *c, CV *compcv)
{
    dMY_CXT;
    PADOFFSET ix;
    Zero(c, 1, ictx);
    c->cv = compcv;
    c->self = -1;
    c->opts = c->last_opts = MY_CXT.force;
    c->names = PadlistNAMES(CvPADLIST(compcv));
    c->maxname = PadnamelistMAX(c->names);
    Newxz(c->vars, c->maxname + 1, ivar);
    for (ix = 1; ix <= c->maxname; ix++) {
        const PADNAME * const pn = PadnamelistARRAY(c->names)[ix];
        if (S_named(pn))
            c->vars[ix].flags = VF_NAMED
                | (*PadnamePV(pn) == '@' ? VF_ARRAY : 0);
    }
}

static void
S_ictx_free(ictx *c)
{
    PADOFFSET ix;
    for (ix = 1; ix <= c->maxname; ix++)
        Safefree(c->vars[ix].users);
    Safefree(c->vars);
    Safefree(c->ops);
    Safefree(c->work);
    Safefree(c->deps);
    Safefree(c->srcs);
}

static void S_find_params(pTHX_ ictx *c);
static void S_ret_types(pTHX_ ictx *c);
static const char *S_not_quiet(pTHX_ const ictx *c, const OP **op);
static bool S_closed(const dsub *s);

/* The type sets of the ops and the lexicals, without changing anything:
   the fixpoint of the rules */
static void
S_analyze(pTHX_ ictx *c, OP *root, bool has_eval)
{
    I32 i;
    (void)S_walk(aTHX_ c, root, -1, 0);
    if (has_eval)
        c->unknown = "string eval";
    if (!c->unknown && c->du)
        S_find_params(aTHX_ c);
    if (!c->unknown)
        S_classify(aTHX_ c);
    c->atyped = FALSE;
    if (!c->unknown && c->du && c->self >= 0 && c->readonly && c->areads) {
        /* $_[N] is the SV of the caller.  For a closed sub its type set
           holds whenever it is read: no other code can assign to such a
           lexical or temp of a caller.  Any other sub may be called
           with any SV, which other code can change while the sub runs,
           unless it is quiet. */
        dMY_CXT;
        if (S_closed(&MY_CXT.subs[c->self]))
            c->atyped = TRUE;
        else {
            c->loud = S_not_quiet(aTHX_ c, &c->loudop);
            c->atyped = !c->loud;
        }
    }

    if (!c->unknown) {
        if (c->pkind == PK_SIG) {
            /* the params of a signature are assigned before the body */
            U8 n;
            for (n = 0; n < c->nparams; n++)
                if (c->pix[n])
                    S_store(aTHX_ c, c->pix[n], &c->seeds[n], 0);
        }
        /* the kids first */
        for (i = 0; i < c->nops; i++)
            S_push(aTHX_ c, i);
        for (;;) {
            bool again = FALSE;
            while (c->nwork) {
                const I32 w = c->work[--c->nwork];
                OPI(w).flags &= ~OF_QUEUED;
                S_rule(aTHX_ c, w);
            }
            /* An op without types waits for a value which is never
               assigned, as in a cycle: any. */
            for (i = 0; i < c->nops; i++)
                if (!OPI(i).ts.t) {
                    S_set(aTHX_ c, i, T_ANY, 0, 0);
                    again = TRUE;
                }
            if (again)
                continue;
            /* The elements with an index which is not proven may be
               undef, and extend their array. The types only grow: an
               index which is not proven now, is not later. */
            for (i = 0; i < c->nops; i++)
                if (OPI(i).o->op_type == OP_AELEM
                    && !(OPI(i).flags & OF_BADINDEX)
                    && S_elem_array(c, i) && !S_index_ok(c, i)) {
                    OPI(i).flags |= OF_BADINDEX;
                    S_push(aTHX_ c, i);
                    again = TRUE;
                }
            if (!again)
                break;
        }
        if (c->du && c->self >= 0)
            S_ret_types(aTHX_ c);
    }
}

static bool S_closed(const dsub *s);
static bool S_guardable(const tset *s);

/* subs: the types of the args and of the return value of a sub */
static void
S_subs_line(pTHX_ const dsub *s, const tset *seeds, U8 n, const tset *ret,
             bool guarded, const char *desc)
{
    SV * const sv = sv_2mortal(newSVpvs(""));
    const bool closed = S_closed(s);
    U8 k;
    if (!n && !closed)
        return;
    for (k = 0; k < n; k++)
        Perl_sv_catpvf(aTHX_ sv, "%s %s", k ? "," : "args",
                       S_ts_name(aTHX_ &seeds[k]));
    if (closed && ret->t)
        Perl_sv_catpvf(aTHX_ sv, "%sreturns %s", n ? ", " : "",
                       S_ts_name(aTHX_ ret));
    S_trace(aTHX_ "%s: %" SVf "%s", desc, SVfARG(sv),
            closed ? ", closed" : guarded ? ", guarded" : "");
}

/* subs: the args which are read as $_[N], with their types, or why
   they have none */
static void
S_args_trace(pTHX_ U16 amask, U8 abase, const tset *seeds, bool atyped,
             const char *loud, const char *loudop)
{
    U8 n;
    for (n = 0; n < MAXPARAMS; n++) {
        if (!(amask & (1 << n)))
            continue;
        if (atyped)
            S_trace(aTHX_ "flow type $_[%d]: %s", (int)(n - abase),
                    S_ts_name(aTHX_ &seeds[n]));
        else
            S_trace(aTHX_ "flow type $_[%d]: {any} (%s%s%s)",
                    (int)(n - abase), loud ? loud : "an arg is no number",
                    loudop ? " " : "", loudop ? loudop : "");
    }
}

/* The messages of the generic analysis of a sub, which is not optimized
   again, with its calls line */
static void
S_generic_trace(pTHX_ const dsub *s)
{
    dMY_CXT;
    AV * const av = s->trace;
    tset seeds[MAXPARAMS];
    U8 k;
    AV *buf;
    if (!av || AvFILLp(av) < 0)
        return;
    for (k = 0; k < s->nparams; k++) {
        seeds[k] = s->P[k];
        if (!S_closed(s) && !S_guardable(&s->P[k])) {
            seeds[k].t = T_ANY;
            seeds[k].neg = seeds[k].pos = 0;
        }
    }
    /* after the first line, the name of the sub */
    buf = newAV();
    av_push(buf, SvREFCNT_inc_simple_NN(AvARRAY(av)[0]));
    S_trace_av(aTHX_ buf);
    av_clear(buf);
    if (!s->unknown) {
        AV * const old = MY_CXT.tbuf;
        MY_CXT.tbuf = buf;
        S_subs_line(aTHX_ s, seeds, s->nparams, &s->R, FALSE,
                     SvPVX(AvARRAY(av)[0]));
        S_args_trace(aTHX_ s->amask, s->abase, seeds, s->atyped, s->loud,
                     s->loudop);
        MY_CXT.tbuf = old;
        S_trace_av(aTHX_ buf);
    }
    SvREFCNT_dec_NN(buf);
    {
        SSize_t i;
        buf = newAV();
        for (i = 1; i <= AvFILLp(av); i++)
            av_push(buf, SvREFCNT_inc_simple_NN(AvARRAY(av)[i]));
        S_trace_av(aTHX_ buf);
        SvREFCNT_dec_NN(buf);
    }
}

/* Sets the inferred types of the lexicals and marks the proven ops */
static void
S_apply(pTHX_ ictx *c, CV *cv, OP *root)
{
    dMY_CXT;
    PADOFFSET ix;
    I32 i;
    static const char * const tnames[] = { "", "int", "uint", "num", "str" };

    if (!c->dry)
        S_trace(aTHX_ "%s%s%s", S_cv_desc(aTHX_ cv, root),
                c->unknown ? ": not inferred: " : "",
                c->unknown ? c->unknown : "");
    if (!c->unknown && !c->dry && c->du && c->self >= 0) {
        const dsub * const s = &MY_CXT.subs[c->self];
        S_subs_line(aTHX_ s, c->seeds, c->nargs, &c->ret, c->dual,
                    S_cv_desc(aTHX_ cv, root));
        S_args_trace(aTHX_ s->amask, s->abase, c->seeds, c->atyped, c->loud,
                     c->loudop ? OP_NAME(c->loudop) : NULL);
    }
    if (!c->unknown) {
        /* the types of the lexicals */
        for (ix = 1; ix <= c->maxname; ix++) {
            ivar * const v = &c->vars[ix];
            if ((v->flags & (VF_NAMED|VF_ARRAY|VF_INTRO|VF_PRAGMA))
                != (VF_NAMED|VF_INTRO|VF_PRAGMA) || (v->ts.t & T_ANY))
                continue;
            if (v->ts.t == T_INT)
                v->type = type_int;
#ifdef PERL_NATIVE_NUM
            else if (v->ts.t == T_NUM)
                v->type = type_num;
            else if ((v->flags & VF_FLOAT) && (v->ts.t & T_NUMS)
                     && !(v->ts.t & ~(T_INT|T_NUMS))
                     && (!(v->ts.t & T_INT)
                         || (v->ts.neg <= NVBITS && v->ts.pos <= NVBITS)))
                v->type = type_num;
#endif
            else if (v->ts.t == T_STR)
                v->type = type_str;
            /* the variable of a foreach is only read */
            if (v->type && (v->flags & VF_ITER)) {
                I32 u;
                for (u = 0; u < v->nusers; u++) {
                    const OP * const uo = OPI(v->users[u]).o;
                    if (uo->op_type != OP_ENTERITER
                        && (uo->op_type != OP_PADSV
                            || ((uo->op_flags & (OPf_MOD|OPf_REF))
                                && !((uo->op_flags & (OPf_MOD|OPf_REF))
                                         == OPf_MOD
                                     && S_read_arg(aTHX_ c, v->users[u])))))
                    {
                        v->type = type_none;
                        v->why = "foreach variable assigned to";
                    }
                }
            }
        }
        /* The native arrays: all values are int, or num, and all its
           elements are accessed with a proven index. */
        for (ix = 1; ix <= c->maxname; ix++) {
            ivar * const v = &c->vars[ix];
            I32 u;
            if ((v->flags & (VF_NAMED|VF_ARRAY|VF_INTRO|VF_PRAGMA))
                != (VF_NAMED|VF_ARRAY|VF_INTRO|VF_PRAGMA)
                || (v->ts.t & T_ANY))
                continue;
            if (!(v->flags & VF_ELEMS)) {
                v->why = "no element op";
                continue;
            }
            if (!PL_curpad[ix] || SvTYPE(PL_curpad[ix]) != SVt_PVAV) {
                /* subs: the proto of a closure, which creates its
                   arrays */
                v->why = "array of a closure";
                continue;
            }
            if (c->dual && !AvNATIVE(MUTABLE_AV(PL_curpad[ix]))) {
                /* subs: the generic optree uses it as well */
                v->why = "array of a sub with an arg guard";
                continue;
            }
            for (u = 0; u < v->nusers; u++) {
                const I32 p = OPI(v->users[u]).parent;
                if (p >= 0 && OPI(p).o->op_type == OP_AELEM
                    && S_first(c, p) == v->users[u] && !S_index_ok(c, p))
                    v->why = "index not proven";
            }
            if (v->why)
                continue;
            if (v->ts.t == T_INT)
                v->type = type_int;
#ifdef PERL_NATIVE_NUM
            /* A read is a new NV: no op may depend on the integer
               which another op cached in the element. */
            else if (v->ts.t == T_NUM
                     && !((v->flags & VF_PLEASED) && (v->flags & VF_SENS)))
                v->type = type_num;
            else if ((v->flags & VF_FLOAT) && (v->ts.t & T_NUMS)
                     && !(v->ts.t & ~(T_INT|T_NUMS))
                     && (!(v->ts.t & T_INT)
                         || (v->ts.neg <= NVBITS && v->ts.pos <= NVBITS)))
                v->type = type_num;
            else if (v->ts.t == T_NUM)
                v->why = "the cached integer of an element is used";
#endif
        }
        /* the proven ops, the kids first */
        for (i = c->nops - 1; i >= 0; i--)
            OPI(i).nt = S_prove(aTHX_ c, i);
        /* subs: a proven op with $_[N] is a native op now */
        for (i = 0; i < c->nops && c->dry; i++) {
            const I32 p = OPI(i).parent;
            if (OPI(i).arg && OPI(i).nt && p >= 0 && OPI(p).nt)
                c->gain++;
        }
        for (i = 0; i < c->nops; i++) {
            const OP * const o = OPI(i).o;
            I32 k;
            if (!OPI(i).nt || o->op_type == OP_PADSV)
                continue;
            /* an op with a typed lexical, also as its target */
            for (k = S_first(c, i); k >= 0; k = OPI(k).next) {
                const OP * const ko = OPI(k).o;
                if (ko->op_type == OP_PADSV
                    && c->vars[ko->op_targ].type)
                    c->vars[ko->op_targ].flags |= VF_NATIVE;
            }
            if (OP_HAS_TARGLEX(o->op_type) && (o->op_private & OPpTARGET_MY)
                && o->op_targ <= c->maxname && c->vars[o->op_targ].type)
                c->vars[o->op_targ].flags |= VF_NATIVE;
        }
        for (ix = 1; ix <= c->maxname; ix++) {
            ivar * const v = &c->vars[ix];
            PADNAME * const pn = PadnamelistARRAY(c->names)[ix];
            if ((v->flags & (VF_NAMED|VF_INTRO)) != (VF_NAMED|VF_INTRO))
                continue;
            if (v->flags & VF_ARRAY) {
                if (v->type && PadnameTYPE(pn)
                    && PadnameTYPE(pn) != MY_CXT.stash[v->type]) {
                    /* subs: typed otherwise by the generic analysis */
                    v->type = type_none;
                    v->why = "typed by the generic analysis";
                }
                if (c->dry) {
                    if (v->type && !AvNATIVE(MUTABLE_AV(PL_curpad[ix])))
                        c->gain++;
                    continue;
                }
                if (v->type) {
                    HV * const stash = MY_CXT.stash[v->type];
                    if (!AvNATIVE(MUTABLE_AV(PL_curpad[ix])))
                        av_make_native(MUTABLE_AV(PL_curpad[ix]),
                                       v->type == type_int ? SVpav_NATIVE_INT
                                       : SVpav_NATIVE_NUM);
                    if (!PadnameTYPE(pn))
                        PadnameTYPE_set(pn, MUTABLE_HV(SvREFCNT_inc_simple_NN(
                                            MUTABLE_SV(stash))));
                    PadnameFLAGS(pn) |= PADNAMEt_INFERRED;
                    S_trace(aTHX_ "native array %s: %s => %s", PadnamePV(pn),
                            S_ts_name(aTHX_ &v->ts), tnames[v->type]);
                }
                else {
                    const char * const why = v->why ? v->why
                        : !(v->flags & VF_PRAGMA)
                            ? "declared without the pragma" : NULL;
                    if (why)
                        S_trace(aTHX_ "native array %s: %s (%s%s%s)",
                                PadnamePV(pn), S_ts_name(aTHX_ &v->ts), why,
                                v->whyop ? " " : "",
                                v->whyop ? v->whyop : "");
                    else
                        S_trace(aTHX_ "native array %s: %s", PadnamePV(pn),
                                S_ts_name(aTHX_ &v->ts));
                }
                continue;
            }
            if (v->type && (v->flags & VF_NATIVE) && PadnameTYPE(pn)
                && PadnameTYPE(pn) != MY_CXT.stash[v->type]) {
                /* subs: typed otherwise by the generic analysis */
                v->type = type_none;
                v->why = "typed by the generic analysis";
            }
            if (c->dry) {
                if (v->type && (v->flags & VF_NATIVE)
                    && !(PadnameFLAGS(pn) & PADNAMEt_INFERRED))
                    c->gain++;
                continue;
            }
            if (v->type && (v->flags & VF_NATIVE)) {
                HV * const stash = MY_CXT.stash[v->type];
                if (!PadnameTYPE(pn))
                    PadnameTYPE_set(pn, MUTABLE_HV(SvREFCNT_inc_simple_NN(
                                        MUTABLE_SV(stash))));
                PadnameFLAGS(pn) |= PADNAMEt_INFERRED;
                S_trace(aTHX_ "flow type %s: %s => %s", PadnamePV(pn),
                        S_ts_name(aTHX_ &v->ts), tnames[v->type]);
            }
            else {
                const char * const why = v->type ? "no native op"
                    : (v->ts.t & T_ANY) || v->why ? v->why
                    : !(v->flags & VF_PRAGMA) ? "declared without the pragma"
                    : NULL;
                v->type = type_none;
                if (why)
                    S_trace(aTHX_ "flow type %s: %s (%s%s%s)", PadnamePV(pn),
                            S_ts_name(aTHX_ &v->ts), why,
                            v->whyop ? " " : "", v->whyop ? v->whyop : "");
                else
                    S_trace(aTHX_ "flow type %s: %s", PadnamePV(pn),
                            S_ts_name(aTHX_ &v->ts));
            }
        }
        /* mark the proven ops for the native type optimizer */
        for (i = 0; i < c->nops && !c->dry; i++) {
            OP * const o = OPI(i).o;
            if (!OPI(i).nt)
                continue;
            if (o->op_type == OP_PADSV && !c->vars[o->op_targ].type)
                continue;
            OpRETTYPE_set(o, OPI(i).nt);
        }
    }
}

/* One optree, without the option subs */
static void
S_infer_optree(pTHX_ CV *cv, OP *root)
{
    CV * const compcv = cv ? cv : PL_compcv;
    ictx ctx;
    S_ictx_init(aTHX_ &ctx, compcv);
    S_analyze(aTHX_ &ctx, root, cBOOL(PL_cv_has_eval || CvHASEVAL(compcv)));
    S_apply(aTHX_ &ctx, cv, root);
    S_ictx_free(&ctx);
}

/* ---- the option subs: all subs of a compilation unit ---- */

/* The pad name of the declaration of a lexical sub, by its pad offset in
   the CV compcv, which may be outer */
static PADNAME *
S_lexname(pTHX_ CV *compcv, PADOFFSET off, CV **declcv, PADOFFSET *declix)
{
    PADNAME *name;
    if (!CvPADLIST(compcv)
        || off > (PADOFFSET)PadlistNAMESMAX(CvPADLIST(compcv)))
        return NULL;
    name = PadlistNAMESARRAY(CvPADLIST(compcv))[off];
    while (name && PadnameOUTER(name)) {
        off = (PADOFFSET)name->xpadn_low;	/* PARENT_PAD_INDEX */
        compcv = CvOUTSIDE(compcv);
        if (!compcv || !CvPADLIST(compcv))
            return NULL;
        name = PadlistNAMESARRAY(CvPADLIST(compcv))[off];
    }
    if (!name || !PadnamePV(name) || *PadnamePV(name) != '&')
        return NULL;
    *declcv = compcv;
    *declix = off;
    return name;
}

/* The CV of a lexical sub, by its pad offset in the CV compcv */
static CV *
S_lexcv(pTHX_ CV *compcv, PADOFFSET off)
{
    CV *dcv;
    PADOFFSET ix;
    PADNAME * const name = S_lexname(aTHX_ compcv, off, &dcv, &ix);
    if (!name)
        return NULL;
    if (!PadnameIsSTATE(name) && PadnamePROTOCV(name))
        return PadnamePROTOCV(name);
    {
        SV * const sv = AvARRAY(PadlistARRAY(CvPADLIST(dcv))[1])[ix];
        return sv && SvTYPE(sv) == SVt_PVCV ? MUTABLE_CV(sv) : NULL;
    }
}

/* The pad name of the lexical sub cv, in the pad of its outer sub */
static const PADNAME *
S_cv_padname(pTHX_ CV *cv)
{
    CV * const outer = CvOUTSIDE(cv);
    const PADNAMELIST *names;
    SSize_t ix;
    if (!outer || !CvPADLIST(outer))
        return NULL;
    names = PadlistNAMES(CvPADLIST(outer));
    for (ix = 1; ix <= PadnamelistMAX(names); ix++) {
        const PADNAME * const pn = PadnamelistARRAY(names)[ix];
        if (!pn || !PadnamePV(pn) || *PadnamePV(pn) != '&'
            || PadnameOUTER(pn))
            continue;
        if ((!PadnameIsSTATE(pn) && PadnamePROTOCV(pn) == cv)
            || AvARRAY(PadlistARRAY(CvPADLIST(outer))[1])[ix]
                == MUTABLE_SV(cv))
            return pn;
    }
    return NULL;
}

/* The lexical sub of the pad name is used by code which is not
   analyzed with its unit: it is not closed */
static void
S_escape_name(pTHX_ const PADNAME *pn)
{
    dMY_CXT;
    (void)hv_store(MY_CXT.escaped, (const char *)&pn, sizeof(pn),
                   &PL_sv_yes, 0);
}

/* The CV of the compilation unit of a sub: the main program, a string
   eval or a required file */
static CV *
S_unit_of(pTHX_ CV *cv)
{
    CV *o;
    for (o = CvOUTSIDE(cv); o; o = CvOUTSIDE(o))
        if (o == PL_main_cv || CvEVAL(o))
            return o;
    return NULL;
}

/* The entry of the CV in the unit, or -1 */
static I32
S_sub_find(pTHX_ const dunit *du, const CV *cv)
{
    dMY_CXT;
    I32 i;
    if (du) {
        SV ** const svp = hv_fetch(du->byc, (const char *)&cv, sizeof(cv),
                                   0);
        return svp ? (I32)SvIVX(*svp) : -1;
    }
    for (i = 0; i < MY_CXT.nsubs; i++)
        if (MY_CXT.subs[i].cv == cv)
            return i;
    return -1;
}

/* The sub called by the entersub op i, from the unit, or -1.  direct:
   with parens, not as &f; which passes the @_ of the caller. */
static I32
S_call_sub(pTHX_ const ictx *c, I32 i, bool *direct)
{
    const OP * const o = OPI(i).o;
    const OP *co;
    I32 k, cvk = -1;
    CV *cv = NULL;
    *direct = cBOOL(o->op_flags & OPf_STACKED);
    if (!c->du || o->op_type != OP_ENTERSUB)
        return -1;
    k = S_first(c, i);
    if (k >= 0 && OPI(k).next < 0 && OPI(k).o->op_type == OP_NULL)
        k = S_first(c, k);	/* the ex-list */
    for (; k >= 0; k = OPI(k).next)
        cvk = k;
    if (cvk < 0)
        return -1;
    co = OPI(cvk).o;
    if (!(co->op_type == OP_RV2CV
          || (co->op_type == OP_NULL && co->op_targ == OP_RV2CV))
        || (k = S_first(c, cvk)) < 0)
        return -1;
    co = OPI(k).o;
    if (co->op_type == OP_GV) {
        SV * const gv = MUTABLE_SV(cGVOPx_gv(co));
        if (isGV_with_GP(gv))
            cv = GvCVu((GV *)gv);
        else if (SvROK(gv) && SvTYPE(SvRV(gv)) == SVt_PVCV)
            cv = MUTABLE_CV(SvRV(gv));
    }
    else if (co->op_type == OP_PADCV)
        cv = S_lexcv(aTHX_ c->cv, co->op_targ);
    return cv ? S_sub_find(aTHX_ c->du, cv) : -1;
}

static bool
S_closed(const dsub *s)
{
    return s->lexical && !s->escaped;
}

/* The sub e only copies its args, or reads them as $_[N]: they are only
   read by the call, also for a sub which may be redefined, when
   speculating.  Returns how, RC_READ with the other RC_*, or 0.  The
   reads of $_[N] are reads of the SV of the caller: they may cache its
   number or integer. */
static U8
S_reads_args(pTHX_ const ictx *c, I32 e)
{
    dMY_CXT;
    const dsub * const s = &MY_CXT.subs[e];
    if (!s->readonly || !(c->spec || S_closed(s)))
        return 0;
    return (U8)(RC_READ | RC_COPY
                | (s->aread & (RC_NUM|RC_NV|RC_STR|RC_NEG)));
}

/* The value of the args the guard can check */
static bool
S_guardable(const tset *s)
{
    return s->t && !(s->t & ~(T_UNDEF|T_INT|T_NUM|T_NUMI|T_STR|T_STRN));
}

/* op i is @_ */
static bool
S_is_defav(pTHX_ const ictx *c, I32 i)
{
    I32 k;
    if (i < 0 || OPI(i).o->op_type != OP_RV2AV)
        return FALSE;
    k = S_first(c, i);
    return k >= 0 && OPI(k).o->op_type == OP_GV
        && cGVOPx_gv(OPI(k).o) == PL_defgv;
}

/* op i is shift of @_ */
static bool
S_is_argshift(pTHX_ const ictx *c, I32 i)
{
    const OP * const o = OPI(i).o;
    if (o->op_type != OP_SHIFT)
        return FALSE;
    if (!(o->op_flags & OPf_KIDS))
        return TRUE;
    return S_nkids(c, i) == 1 && S_is_defav(aTHX_ c, S_kid(c, i, 0));
}

/* my ($x, $y) = @_; as statement */
static bool
S_list_params(pTHX_ ictx *c, I32 i)
{
    const I32 rhs = S_kid(c, i, 0), lhs = S_kid(c, i, 1);
    I32 k;
    U8 n = 0;
    if (S_nkids(c, i) != 2 || !S_is_stmt(c, i)
        || (OPI(i).o->op_flags & OPf_WANT) != OPf_WANT_VOID
        || OPI(rhs).o->op_type != OP_NULL || OPI(lhs).o->op_type != OP_NULL
        || S_nkids(c, rhs) != 1 || !S_is_defav(aTHX_ c, S_kid(c, rhs, 0)))
        return FALSE;
    for (k = S_first(c, lhs); k >= 0; k = OPI(k).next) {
        const OP * const ko = OPI(k).o;
        if (!S_real(ko))
            continue;
        if (ko->op_type != OP_PADSV || !(ko->op_private & OPpLVAL_INTRO)
            || (ko->op_private & OPpPAD_STATE) || n == MAXPARAMS
            || ko->op_targ > c->maxname
            || !(c->vars[ko->op_targ].flags & VF_NAMED))
            return FALSE;
        c->pix[n++] = ko->op_targ;
    }
    if (!n)
        return FALSE;
    OPI(i).flags |= OF_PARAMS;
    for (k = S_first(c, lhs); k >= 0; k = OPI(k).next)
        if (S_real(OPI(k).o))
            OPI(k).flags |= OF_CLAIMED|OF_STMTDECL;
    c->nparams = n;
    c->pkind = PK_LIST;
    return TRUE;
}

/* my $x = shift; as statement */
static bool
S_shift_param(pTHX_ ictx *c, I32 i)
{
    const OP * const o = OPI(i).o;
    const I32 src = S_kid(c, i, 0), dst = S_kid(c, i, 1);
    const OP *d;
    if (S_nkids(c, i) != 2 || !S_is_stmt(c, i) || c->nparams == MAXPARAMS
        || (o->op_private & (OPpASSIGN_BACKWARDS|OPpASSIGN_CV_TO_GV))
        || !S_is_argshift(aTHX_ c, src))
        return FALSE;
    d = OPI(dst).o;
    if (d->op_type != OP_PADSV || !(d->op_private & OPpLVAL_INTRO)
        || (d->op_private & OPpPAD_STATE) || d->op_targ > c->maxname
        || !(c->vars[d->op_targ].flags & VF_NAMED))
        return FALSE;
    OPI(src).param = (U8)(c->nparams + 1);
    c->pix[c->nparams++] = d->op_targ;
    c->pkind = PK_SHIFT;
    return TRUE;
}

/* The positional params at the start of a signature */
static bool
S_sig_params(pTHX_ ictx *c, I32 i)
{
    const UNOP_AUX_item *items = cUNOP_AUXx(OPI(i).o)->op_aux;
    PADOFFSET pad = 0;
    UV actions;
    U16 opts = OPI(i).next >= 0 ? OPI(OPI(i).next).opts : OPI(i).opts;
    bool copies = TRUE;
    c->pkind = PK_SIG;
    if (!items[0].uv)
        return TRUE;
    actions = (++items)->uv;
    while (c->nparams < MAXPARAMS) {
        const UV action = actions & SIGNATURE_ACTION_MASK;
        if (actions & SIGNATURE_FLAG_ref) {
            copies = FALSE;	/* an alias */
            break;
        }
        if (action == SIGNATURE_reload) {
            actions = (++items)->uv;
            continue;
        }
        if (action == SIGNATURE_padintro)
            pad = (PADOFFSET)((++items)->uv >> OPpPADRANGE_COUNTSHIFT);
        else if (action == SIGNATURE_arg && (actions & SIGNATURE_FLAG_skip))
            c->pix[c->nparams++] = 0;	/* a placeholder */
        else if (action == SIGNATURE_arg && pad && pad <= c->maxname
                 && (c->vars[pad].flags & (VF_NAMED|VF_ARRAY)) == VF_NAMED) {
            ivar * const v = &c->vars[pad];
            v->flags |= VF_INTRO;
            if (opts & OPT_ON)
                v->flags |= VF_PRAGMA;
            if (opts & OPT_FLOAT)
                v->flags |= VF_FLOAT;
            c->pix[c->nparams++] = pad++;
        }
        else
            break;	/* defaults, the end, slurpy */
        actions >>= SIGNATURE_SHIFT;
    }
    /* the other actions copy as well, besides a ref param */
    for (;;) {
        const UV action = actions & SIGNATURE_ACTION_MASK;
        if (actions & SIGNATURE_FLAG_ref)
            copies = FALSE;
        if (action == SIGNATURE_end || !copies)
            break;
        if (action == SIGNATURE_reload) {
            actions = (++items)->uv;
            continue;
        }
        if (action == SIGNATURE_padintro
            || (action >= SIGNATURE_arg_default_iv
                && action <= SIGNATURE_arg_default_gvsv))
            items++;
        actions >>= SIGNATURE_SHIFT;
    }
    return copies;
}

/* The op i is $_[N] with a constant N, which is only read: the arg
   number + 1, with *how its consumer uses it, else 0.  base: the args
   shifted before. */
static U8
S_arg_read(pTHX_ const ictx *c, I32 i, U8 base, U8 *how)
{
    const OP * const o = OPI(i).o;
    const I32 av = S_kid(c, i, 0), ix = S_kid(c, i, 1);
    const SV *sv;
    const OP *failop;
    bool lvalue;
    if (o->op_type != OP_AELEM || S_nkids(c, i) != 2
        || !S_is_defav(aTHX_ c, av) || OPI(ix).o->op_type != OP_CONST
        || (o->op_flags & (OPf_MOD|OPf_REF))
        || (o->op_private & (OPpLVAL_INTRO|OPpLVAL_DEFER|OPpDEREF
                             |OPpMAYBE_LVSUB)))
        return 0;
    sv = cSVOPx(OPI(ix).o)->op_sv;
    if (!sv || !SvIOK(sv) || SvIsUV(sv) || SvIVX(sv) < 0
        || SvIVX(sv) >= MAXPARAMS - base)
        return 0;
    {
        /* Passed on to a sub: only to a closed one which only reads
           it, not to one which may be redefined, also when speculating.
           So this does not depend on the round. */
        dMY_CXT;
        int pos = 0;
        bool tested, direct;
        const I32 p = S_consumer(c, i, &pos, &tested);
        if (p >= 0 && OPI(p).o->op_type == OP_ENTERSUB) {
            const I32 e = S_call_sub(aTHX_ c, p, &direct);
            if (e < 0 || !direct || !S_closed(&MY_CXT.subs[e])
                || !MY_CXT.subs[e].readonly)
                return 0;
        }
    }
    *how = S_read_how(aTHX_ c, i, &failop, &lvalue);
    return *how ? (U8)(SvIVX(sv) + base + 1) : 0;
}

/* The params at the start of the body of the sub, the reads of $_[N],
   and if @_ is only copied to the params, or read by them */
static void
S_find_params(pTHX_ ictx *c)
{
    I32 seq, k;
    bool copies = TRUE;
    c->pkind = PK_NONE;
    c->nparams = 0;
    c->nargs = 0;
    c->areads = 0;
    Zero(c->aread, MAXPARAMS, U8);
    c->readonly = FALSE;
    if (c->self < 0 || (seq = S_first(c, 0)) < 0
        || OPI(seq).o->op_type != OP_LINESEQ)
        return;
    k = S_first(c, seq);
    if (k >= 0 && OPI(k).o->op_type == OP_SIGNATURE)
        copies = S_sig_params(aTHX_ c, k);
    else {
        for (; k >= 0; k = OPI(k).next) {
            const OPCODE type = OPI(k).o->op_type;
            if (type == OP_NEXTSTATE || type == OP_DBSTATE
                || !S_real(OPI(k).o))
                continue;
            if (type == OP_AASSIGN && c->pkind == PK_NONE
                && S_list_params(aTHX_ c, k))
                break;
            if (type == OP_SASSIGN && c->pkind != PK_LIST
                && S_shift_param(aTHX_ c, k))
                continue;
            break;
        }
    }
    c->nargs = c->nparams;
    /* The reads of $_[N], after the shifts.  Not with a signature, which
       leaves the args on the stack. */
    if (c->pkind != PK_SIG)
        for (k = 0; k < c->nops; k++) {
            U8 how = 0;
            const U8 n = OPI(k).o->op_type == OP_AELEM
                ? S_arg_read(aTHX_ c, k,
                             c->pkind == PK_SHIFT ? c->nparams : 0, &how)
                : 0;
            if (!n)
                continue;
            OPI(k).arg = n;
            c->aread[n - 1] |= how;
            c->areads |= how;
            if (n > c->nargs)
                c->nargs = n;
        }
    /* No other use of @_, which aliases the args */
    for (k = 0; k < c->nops && copies; k++) {
        const OP * const o = OPI(k).o;
        switch (o->op_type) {
        case OP_GV:
            if (cGVOPx_gv(o) == PL_defgv) {
                const I32 p = OPI(k).parent;
                const OPCODE pt = p >= 0 ? OPI(p).o->op_type : OP_NULL;
                if (pt == OP_RV2SV || pt == OP_RV2HV)
                    break;	/* $_ or %_ */
                if (pt == OP_RV2AV) {
                    const I32 pp = OPI(p).parent;
                    const OP * const po = OPI(p).o;
                    if (pp >= 0 && (OPI(pp).param || OPI(pp).arg))
                        break;
                    if (pp >= 0 && OPI(pp).parent >= 0
                        && (OPI(OPI(pp).parent).flags & OF_PARAMS))
                        break;
                    /* the number of args, or $#_ */
                    if ((po->op_flags & OPf_WANT) == OPf_WANT_SCALAR
                        && !(po->op_flags & (OPf_MOD|OPf_REF))
                        && !(po->op_private & OPpLVAL_INTRO))
                        break;
                    if (pp >= 0 && OPI(pp).o->op_type == OP_AV2ARYLEN
                        && !(OPI(pp).o->op_flags & OPf_MOD))
                        break;
                }
                copies = FALSE;
            }
            break;
        case OP_SHIFT:
        case OP_POP:
            if (!(o->op_flags & OPf_KIDS) && !OPI(k).param)
                copies = FALSE;
            break;
        case OP_ENTERSUB:
            if (!(o->op_flags & OPf_STACKED))
                copies = FALSE;	/* &f; */
            break;
        default:
            break;
        }
    }
    c->readonly = copies;
    if (!copies) {
        /* another op may change @_ or its elements: $_[N] is unknown */
        for (k = 0; k < c->nops; k++)
            OPI(k).arg = 0;
        Zero(c->aread, MAXPARAMS, U8);
        c->areads = 0;
        c->nargs = c->nparams;
    }
}

/* A scalar lexical of the sub, which no other code can reach */
static bool
S_own_scalar(pTHX_ const ictx *c, PADOFFSET ix)
{
    const PADNAME *pn;
    if (!ix || ix > c->maxname
        || (c->vars[ix].flags & (VF_NAMED|VF_ARRAY)) != VF_NAMED)
        return FALSE;
    pn = PadnamelistARRAY(c->names)[ix];
    return !PadnameOUTER(pn) && !PadnameIsSTATE(pn)
        && !(c->swhy && c->swhy[ix]);
}

/* Why the sub is not quiet, or NULL.  A quiet sub cannot change a SV
   of other code, and no other code can run while it does, when the
   guard defers the signals: it only computes numbers from its args,
   which the guard checked to be numbers without magic, numeric
   constants and its own lexicals, without loops, calls or an op which
   may warn or run other code.  So $_[N] has the type the guard checked
   for the whole call. */
static const char *
S_not_quiet(pTHX_ const ictx *c, const OP **op)
{
    I32 i;
    U8 k;
    *op = NULL;
    for (k = 0; k < c->nargs; k++) {
        const tset * const s = &c->seeds[k];
        if (!c->aread[k]
            && !(k < c->nparams && c->pkind != PK_SIG && c->pix[k]))
            continue;
        if (!s->t || (s->t & ~(T_INT|T_NUM|T_NUMI)))
            return "an arg is no number";
    }
    for (i = 0; i < c->nops; i++) {
        const OP * const o = OPI(i).o;
        const OPCODE type = S_base(o->op_type);
        *op = o;
        if (OP_HAS_TARGLEX(o->op_type) && (o->op_private & OPpTARGET_MY)
            && !S_own_scalar(aTHX_ c, o->op_targ))
            return "assigns to";
        switch (type) {
        case OP_LEAVESUB: case OP_LINESEQ: case OP_NEXTSTATE: case OP_SCOPE:
        case OP_ENTER: case OP_LEAVE: case OP_PUSHMARK: case OP_RETURN:
        case OP_NULL: case OP_LIST:
            break;
        case OP_CONST: {
            tset s;
            S_const_ts(aTHX_ o, &s);
            if (s.t & ~T_NUMBER)
                return "constant";
            break;
        }
        case OP_PADSV:
            if (!S_own_scalar(aTHX_ c, o->op_targ)
                || (o->op_private & (OPpDEREF|OPpPAD_STATE)))
                return "lexical";
            if ((o->op_private & OPpLVAL_INTRO)
                && !(OPI(i).flags & OF_CLAIMED)) {
                /* Never undef, which warns: declared by my $x = ...; as
                   a statement.  The params are numbers, as the args. */
                const I32 p = OPI(i).parent;
                if (p < 0 || OPI(p).o->op_type != OP_SASSIGN
                    || S_nkids(c, p) != 2 || S_kid(c, p, 1) != i
                    || !S_is_stmt(c, p))
                    return "undef";
            }
            break;
        case OP_GV:
            if (cGVOPx_gv(o) != PL_defgv || OPI(i).parent < 0
                || OPI(OPI(i).parent).o->op_type != OP_RV2AV)
                return "global";
            break;
        case OP_RV2AV:
            /* @_, as checked by find_params */
            if (!S_is_defav(aTHX_ c, i))
                return "array";
            break;
        case OP_AV2ARYLEN:
            if (S_first(c, i) < 0 || !S_is_defav(aTHX_ c, S_first(c, i)))
                return "array";
            break;
        case OP_AELEM:
            if (!OPI(i).arg)
                return "element";
            break;
        case OP_SHIFT:
            if (!OPI(i).param)
                return "shift";
            break;
        case OP_AASSIGN:
            if (!(OPI(i).flags & OF_PARAMS))
                return "list assignment";
            break;
        case OP_SASSIGN: {
            const I32 dst = S_kid(c, i, 1);
            if ((o->op_private & (OPpASSIGN_BACKWARDS|OPpASSIGN_CV_TO_GV))
                || S_nkids(c, i) != 2 || OPI(dst).o->op_type != OP_PADSV)
                return "assignment";
            break;
        }
        case OP_PREINC: case OP_PREDEC: case OP_POSTINC: case OP_POSTDEC:
        case OP_I_PREINC: case OP_I_PREDEC: case OP_I_POSTINC:
        case OP_I_POSTDEC: {
            const I32 k0 = S_kid(c, i, 0);
            if (k0 < 0 || OPI(k0).o->op_type != OP_PADSV)
                return "increment";
            break;
        }
        case OP_ADD: case OP_SUBTRACT: case OP_MULTIPLY: case OP_DIVIDE:
        case OP_MODULO: case OP_POW:
        case OP_I_ADD: case OP_I_SUBTRACT: case OP_I_MULTIPLY:
        case OP_I_DIVIDE: case OP_I_MODULO: case OP_I_POW:
            if (o->op_flags & OPf_STACKED) {
                /* op= */
                const I32 k0 = S_kid(c, i, 0);
                if (k0 < 0 || OPI(k0).o->op_type != OP_PADSV)
                    return "assignment";
            }
            break;
        case OP_NEGATE: case OP_I_NEGATE: case OP_ABS: case OP_INT:
        case OP_SQRT: case OP_SIN: case OP_COS: case OP_EXP: case OP_LOG:
        case OP_ATAN2:
        case OP_LT: case OP_GT: case OP_LE: case OP_GE: case OP_EQ:
        case OP_NE:
        case OP_I_LT: case OP_I_GT: case OP_I_LE: case OP_I_GE: case OP_I_EQ:
        case OP_I_NE: case OP_I_CMP:
        case OP_NOT: case OP_DEFINED:
        case OP_COND_EXPR: case OP_AND: case OP_OR: case OP_DOR:
            /* not <=>, which is undef with a NaN */
            break;
        default:
            return "op";
        }
    }
    *op = NULL;
    return NULL;
}

/* The value of the op i at the end of the body */
static void
S_tail_types(pTHX_ const ictx *c, I32 i, tset *r, int depth)
{
    const OP *o;
    I32 k, last = -1;
    if (i < 0 || depth > 100) {
        r->t |= T_ANY;
        return;
    }
    o = OPI(i).o;
    switch (o->op_type) {
    case OP_LINESEQ:
    case OP_SCOPE:
    case OP_LEAVE:
        for (k = S_first(c, i); k >= 0; k = OPI(k).next)
            if (S_real(OPI(k).o) && OPI(k).o->op_type != OP_NEXTSTATE
                && OPI(k).o->op_type != OP_DBSTATE
                && OPI(k).o->op_type != OP_ENTER)
                last = k;
        if (last < 0)
            (void)S_ts_add(r, T_UNDEF, 0, 0);	/* no values */
        else
            S_tail_types(aTHX_ c, last, r, depth + 1);
        return;
    case OP_NULL:
        if (S_nkids(c, i) == 1) {
            S_tail_types(aTHX_ c, S_kid(c, i, 0), r, depth + 1);
            return;
        }
        break;
    case OP_COND_EXPR:
        S_tail_types(aTHX_ c, S_kid(c, i, 1), r, depth + 1);
        S_tail_types(aTHX_ c, S_kid(c, i, 2), r, depth + 1);
        return;
    case OP_AND:
    case OP_OR:
    case OP_DOR:
        /* the condition, if it ends it */
        k = S_kid(c, i, 0);
        if (k >= 0)
            (void)S_ts_add(r, OPI(k).ts.t, OPI(k).ts.neg, OPI(k).ts.pos);
        S_tail_types(aTHX_ c, S_kid(c, i, 1), r, depth + 1);
        return;
    case OP_RETURN:
    case OP_DIE:
        return;		/* see S_ret_types */
    default:
        if ((PL_opargs[o->op_type] & OA_RETSCALAR)
            && !(o->op_type == OP_PADSV && (o->op_private & OPpLVAL_INTRO))) {
            (void)S_ts_add(r, OPI(i).ts.t, OPI(i).ts.neg, OPI(i).ts.pos);
            return;
        }
        break;
    }
    r->t |= T_ANY;
}

/* The types of the return values of the sub in scalar context */
static void
S_ret_types(pTHX_ ictx *c)
{
    tset * const r = &c->ret;
    I32 i;
    r->t = 0;
    r->neg = r->pos = 0;
    for (i = 0; i < c->nops; i++) {
        const OP * const o = OPI(i).o;
        if (o->op_type == OP_WANTARRAY) {
            r->t = T_ANY;	/* depends on the context */
            return;
        }
        if (o->op_type == OP_RETURN) {
            /* the last value */
            I32 k, last = -1;
            for (k = S_first(c, i); k >= 0; k = OPI(k).next)
                if (S_real(OPI(k).o))
                    last = k;
            if (last < 0)
                (void)S_ts_add(r, T_UNDEF, 0, 0);
            else if (S_one_scalar(OPI(last).o))
                (void)S_ts_add(r, OPI(last).ts.t, OPI(last).ts.neg,
                               OPI(last).ts.pos);
            else
                r->t |= T_ANY;
        }
    }
    S_tail_types(aTHX_ c, S_first(c, 0), r, 0);
    if (r->t & T_ANY)
        r->t = T_ANY;
}

/* The compile-time verdicts of the lexicals of the CV, which is compiled */
static const char **
S_verdicts(pTHX_ CV *cv, bool *inner_eval)
{
    ictx ctx;
    ictx * const c = &ctx;
    SV *map;
    const char **w;
    PADOFFSET ix;
    S_ictx_init(aTHX_ c, cv);
    map = S_capture_map(aTHX_ cv);
    *inner_eval = S_captured(aTHX_ map, 0);
    /* with an extra slot for the max. */
    Newxz(w, c->maxname + 2, const char *);
    w[0] = (const char *)(PTRV)c->maxname;
    for (ix = 1; ix <= c->maxname; ix++)
        if (c->vars[ix].flags & VF_NAMED)
            w[ix] = S_static_why(aTHX_ c, map, ix);
    S_ictx_free(c);
    return w;
}

static void
S_sub_free(pTHX_ dsub *s)
{
    if (s->root) {
        ENTER;
        PAD_SAVE_SETNULLPAD();
        op_free(s->root);
        LEAVE;
        s->root = NULL;
    }
    Safefree(s->swhy);
    s->swhy = NULL;
    SvREFCNT_dec(s->trace);
    s->trace = NULL;
    SvREFCNT_dec(s->cv);
    s->cv = NULL;
    SvREFCNT_dec(s->unit);
    s->unit = NULL;
}

#ifdef USE_ITHREADS
/* A new pad entry with the GV or constant of the entry po */
static PADOFFSET
S_pad_dup(pTHX_ PADOFFSET po)
{
    SV * const sv = PAD_SVl(po);
    PADOFFSET ix;
    if (!po || !sv)
        return po;
    /* as a constant, with &PL_padname_const: kept by pad_tidy in the
       proto of a closure, and copied by cv_clone */
    ix = pad_alloc(OP_GV, SVf_READONLY);
    SvREFCNT_dec(PAD_SVl(ix));
    PAD_SETSV(ix, SvREFCNT_inc_simple_NN(sv));
    return ix;
}

/* The copy of the optree gets its own pad entries for the GVs and the
   other values of the ops, which are not in their op with threads: the
   optimizers of the original optree null its ops, which frees them.  As
   op_clone_data in op.c. */
static void
S_clone_pad(pTHX_ OP *o, int depth)
{
    for (; o; o = OpSIBLING(o)) {
        switch (o->op_type) {
        case OP_GV:
        case OP_GVSV:
        case OP_AELEMFAST:
        case OP_CVCHECK:
            cPADOPo->op_padix = S_pad_dup(aTHX_ cPADOPo->op_padix);
            break;
        case OP_METHOD_REDIR:
        case OP_METHOD_REDIR_SUPER:
            cMETHOPx(o)->op_rclass_targ =
                S_pad_dup(aTHX_ cMETHOPx(o)->op_rclass_targ);
            break;
        case OP_TRANS:
        case OP_TRANSR:
            if (o->op_private & OPpTRANS_USE_SVOP)
                cPADOPo->op_padix = S_pad_dup(aTHX_ cPADOPo->op_padix);
            break;
        case OP_SPLIT:
            if ((o->op_private & OPpSPLIT_ASSIGN)
                && !(o->op_flags & OPf_STACKED)
                && !(o->op_private & OPpSPLIT_LEX))
                cPMOPo->op_pmreplrootu.op_pmtargetoff =
                    S_pad_dup(aTHX_ cPMOPo->op_pmreplrootu.op_pmtargetoff);
            break;
        default:
            if ((o->op_flags & OPf_REF) && OP_IS_STAT(o->op_type))
                cPADOPo->op_padix = S_pad_dup(aTHX_ cPADOPo->op_padix);
            break;
        }
        if (depth >= MAX_DEPTH)
            continue;
        if (o->op_flags & OPf_KIDS)
            S_clone_pad(aTHX_ cUNOPo->op_first, depth + 1);
        if (o->op_type == OP_SUBST && cPMOPo->op_pmreplrootu.op_pmreplroot)
            S_clone_pad(aTHX_ cPMOPo->op_pmreplrootu.op_pmreplroot,
                        depth + 1);
    }
}
#endif

/* A new sub of the unit, with the copy of its pristine optree */
static I32
S_sub_add(pTHX_ CV *cv, CV *unit, OP *root, OP *start)
{
    dMY_CXT;
    dsub *s;
    PTR_TBL_t * const map = ptr_table_new();
    I32 i, j;
    U8 k;
    if (MY_CXT.nsubs && MY_CXT.subs[MY_CXT.nsubs - 1].unit != unit) {
        /* A new unit: the subs of units whose compilation died.  Only
           they reference the CV of their unit, by the entries and by
           the CvOUTSIDE of their CVs. */
        HV * const refs = newHV();
        SAVEFREESV(MUTABLE_SV(refs));
        for (i = 0; i < MY_CXT.nsubs; i++) {
            const dsub * const o = &MY_CXT.subs[i];
            SV ** const svp = hv_fetch(refs, (const char *)&o->unit,
                                       sizeof(o->unit), 1);
            IV n = SvIOK(*svp) ? SvIVX(*svp) : 0;
            n++;
            if (CvOUTSIDE(o->cv) == o->unit && !CvWEAKOUTSIDE(o->cv)
                && SvREFCNT(o->cv) == 1)
                n++;
            sv_setiv(*svp, n);
        }
        for (i = 0; i < MY_CXT.nsubs; i++) {
            dsub * const o = &MY_CXT.subs[i];
            SV ** const svp = o->cv && o->unit != unit
                ? hv_fetch(refs, (const char *)&o->unit, sizeof(o->unit), 0)
                : NULL;
            if (svp && (IV)SvREFCNT(o->unit) <= SvIVX(*svp))
                S_sub_free(aTHX_ o);
        }
        for (i = j = 0; i < MY_CXT.nsubs; i++)
            if (MY_CXT.subs[i].cv) {
                if (i != j)
                    MY_CXT.subs[j] = MY_CXT.subs[i];
                j++;
            }
        MY_CXT.nsubs = j;
    }
    i = S_sub_find(aTHX_ NULL, cv);
    if (i >= 0)
        /* a redefined sub, with the same CV */
        S_sub_free(aTHX_ &MY_CXT.subs[i]);
    else {
        if (MY_CXT.nsubs == MY_CXT.asubs) {
            MY_CXT.asubs = MY_CXT.asubs ? MY_CXT.asubs * 2 : 16;
            Renew(MY_CXT.subs, MY_CXT.asubs, dsub);
        }
        i = MY_CXT.nsubs++;
    }
    s = &MY_CXT.subs[i];
    Zero(s, 1, dsub);
    s->cv = MUTABLE_CV(SvREFCNT_inc_simple_NN(cv));
    s->unit = MUTABLE_CV(SvREFCNT_inc_simple_NN(unit));
    s->root = op_clone_optree(root, map);
    s->start = (OP *)ptr_table_fetch(map, start);
    ptr_table_free(map);
#ifdef USE_ITHREADS
    S_clone_pad(aTHX_ s->root, 0);
#endif
    s->lexical = cBOOL(CvLEXICAL(cv));
    s->pn = s->lexical ? S_cv_padname(aTHX_ cv) : NULL;
    /* Not found, or declared before the module was loaded: then code
       which uses it may not be seen */
    if (s->lexical && (!s->pn || s->pn->xpadn_low < MY_CXT.seq0))
        s->escaped = TRUE;
    s->has_eval = cBOOL(PL_cv_has_eval || CvHASEVAL(cv));
    s->swhy = S_verdicts(aTHX_ cv, &s->inner_eval);
    s->trace = newAV();
    for (k = 0; k < MAXPARAMS; k++)
        s->P[k].t = T_ANY;
    s->R.t = T_ANY;
    return i;
}

/* All lexical subs of the unit, which a string eval or a run-time regex
   code block may call by name, are not closed, also those which are
   not compiled yet */
static void
S_escape_all(pTHX_ const CV *unit)
{
    dMY_CXT;
    I32 i;
    (void)hv_store(MY_CXT.evals, (const char *)&unit, sizeof(unit),
                   &PL_sv_yes, 0);
    for (i = 0; i < MY_CXT.nsubs; i++)
        if (MY_CXT.subs[i].unit == unit)
            MY_CXT.subs[i].escaped = TRUE;
}

/* A sub of the unit, which is not analyzed with the others: the lexical
   subs it references are not closed */
static void
S_escapes(pTHX_ CV *cv, const OP *o, int depth)
{
    for (; o; o = OpSIBLING(o)) {
        if ((o->op_type == OP_NEXTSTATE || o->op_type == OP_DBSTATE)
            && (CopHINTS_get((const COP *)o) & HINT_RE_EVAL)) {
            CV * const unit = S_unit_of(aTHX_ cv);
            if (unit)
                S_escape_all(aTHX_ unit);
        }
        if (o->op_type == OP_PADCV) {
            CV *dcv;
            PADOFFSET ix;
            const PADNAME * const pn = S_lexname(aTHX_ cv, o->op_targ, &dcv,
                                                 &ix);
            if (pn)
                S_escape_name(aTHX_ pn);
        }
        if (depth >= MAX_DEPTH)
            continue;
        if (o->op_flags & OPf_KIDS)
            S_escapes(aTHX_ cv, cUNOPo->op_first, depth + 1);
        /* as S_walk: the replacement of s///e and the (?{ }) blocks */
        if (o->op_type == OP_SUBST || o->op_type == OP_MATCH
            || o->op_type == OP_QR) {
            if (o->op_type == OP_SUBST && cPMOPo->op_pmreplrootu.op_pmreplroot)
                S_escapes(aTHX_ cv, cPMOPo->op_pmreplrootu.op_pmreplroot,
                          depth + 1);
            if (cPMOPo->op_code_list)
                S_escapes(aTHX_ cv, cPMOPo->op_code_list, depth + 1);
        }
    }
}

/* The optree of the unit: a sub, or the main optree with -1 */
static void
S_tree(pTHX_ dunit *du, I32 t, OP *root, CV **cvp, OP **rootp, bool *evalp)
{
    dMY_CXT;
    if (t >= 0) {
        const dsub * const s = &MY_CXT.subs[du->subs[t]];
        *cvp = s->cv;
        *rootp = s->root;
        *evalp = s->has_eval;
    }
    else {
        *cvp = PL_compcv;
        *rootp = root;
        *evalp = cBOOL(PL_cv_has_eval || CvHASEVAL(PL_compcv));
    }
}

/* Sets up the analysis of the optree t, in the pad of its CV.  spec:
   speculative, see S_reads_args.  specialized: the optree of a sub which
   is not closed is its specialized one, behind its guard, which has the
   types of its params.  Its generic optree makes the same calls with
   other args. */
static void
S_tree_init(pTHX_ dunit *du, I32 t, OP *root, ictx *c, tset *seeds,
            bool spec, bool specialized)
{
    dMY_CXT;
    CV *cv;
    OP *r;
    bool has_eval;
    U8 k;
    S_tree(aTHX_ du, t, root, &cv, &r, &has_eval);
    SAVECOMPPAD();
    PAD_SET_CUR_NOSAVE(CvPADLIST(cv), 1);
    SAVESPTR(PL_comppad_name);
    PL_comppad_name = PadlistNAMES(CvPADLIST(cv));
    S_ictx_init(aTHX_ c, cv);
    c->du = du;
    c->spec = spec;
    c->seeds = seeds;
    for (k = 0; k < MAXPARAMS; k++)
        seeds[k].t = T_ANY;
    if (t >= 0) {
        const dsub * const s = &MY_CXT.subs[du->subs[t]];
        c->self = du->subs[t];
        c->swhy = s->swhy;
        c->inner_eval = s->inner_eval;
        if (c->maxname > (PADOFFSET)(PTRV)s->swhy[0]) {
            /* named lexicals added by the optimizers, as the inliner */
            PADOFFSET ix;
            const char **w;
            Newxz(w, c->maxname + 2, const char *);
            Copy(s->swhy, w, (PADOFFSET)(PTRV)s->swhy[0] + 1, const char *);
            for (ix = (PADOFFSET)(PTRV)s->swhy[0] + 1; ix <= c->maxname; ix++)
                w[ix] = "added by the optimizer";
            SAVEFREEPV((char *)w);
            c->swhy = w;
        }
        for (k = 0; k < MAXPARAMS; k++)
            if (S_closed(s) || (specialized && S_guardable(&s->P[k])))
                seeds[k] = s->P[k];
    }
    S_analyze(aTHX_ c, r, has_eval);
}

/* Adds the args of the call i to the sub e */
static void
S_call_args(pTHX_ const ictx *c, I32 i, bool direct, dsub *s)
{
    tset a[MAXPARAMS];
    int n = 0, k;
    bool known = direct;
    I32 l = S_first(c, i), last = -1, kk;
    if (l >= 0 && OPI(l).next < 0 && OPI(l).o->op_type == OP_NULL)
        l = S_first(c, l);	/* the ex-list */
    for (kk = l; kk >= 0; kk = OPI(kk).next)
        last = kk;		/* the cv */
    for (kk = l; known && kk >= 0 && kk != last; kk = OPI(kk).next) {
        const OP * const ko = OPI(kk).o;
        if (!S_real(ko))
            continue;
        if (n == MAXPARAMS)
            break;
        if (!S_one_scalar(ko))
            known = FALSE;	/* a list of unknown size */
        else
            a[n++] = OPI(kk).ts;
    }
    for (k = 0; k < MAXPARAMS; k++) {
        if (!direct || (k >= n && !known) || (k < n && !a[k].t))
            s->nP[k].t |= T_ANY;
        else if (k < n)
            (void)S_ts_add(&s->nP[k], a[k].t, a[k].neg, a[k].pos);
        else
            (void)S_ts_add(&s->nP[k], T_UNDEF, 0, 0);	/* missing */
        if (s->nP[k].t & T_ANY)
            s->nP[k].t = T_ANY;
    }
    s->seen = TRUE;
}

/* The calls of the optree to the subs of the unit, the closed ones, or
   the others */
static void
S_collect(pTHX_ ictx *c, bool closed)
{
    dMY_CXT;
    I32 i;
    if (c->unknown)
        return;
    for (i = 0; i < c->nops; i++) {
        bool direct;
        const I32 e = OPI(i).o->op_type == OP_ENTERSUB
            ? S_call_sub(aTHX_ c, i, &direct) : -1;
        dsub *s;
        if (e < 0)
            continue;
        s = &MY_CXT.subs[e];
        if (S_closed(s))
            c->known_calls = TRUE;
        if (S_closed(s) == closed)
            S_call_args(aTHX_ c, i, direct, s);
    }
}

static bool
S_ts_eq(const tset *a, const tset *b)
{
    return a->t == b->t && a->neg == b->neg && a->pos == b->pos;
}

/* The escapes of the lexical subs in the optree t, which is analyzed.
   Returns TRUE if it has a string eval or a run-time regex code block,
   which may call all lexical subs. */
static bool
S_unit_escapes(pTHX_ dunit *du, I32 t, OP *root, bool unit_eval)
{
    dMY_CXT;
    ictx ctx;
    ictx * const c = &ctx;
    CV *cv;
    OP *r;
    bool has_eval;
    I32 i;
    bool evals;
    S_tree(aTHX_ du, t, root, &cv, &r, &has_eval);
    ENTER;
    SAVECOMPPAD();
    PAD_SET_CUR_NOSAVE(CvPADLIST(cv), 1);
    S_ictx_init(aTHX_ c, cv);
    c->du = du;
    c->self = t >= 0 ? du->subs[t] : -1;
    (void)S_walk(aTHX_ c, r, -1, 0);
    evals = c->unknown && (strEQ(c->unknown, "use re 'eval'")
                           || strEQ(c->unknown, "string eval"));
    if (has_eval || (t >= 0 && MY_CXT.subs[c->self].inner_eval))
        c->unknown = "string eval";
    if (t >= 0) {
        dsub * const s = &MY_CXT.subs[c->self];
        s->unknown = cBOOL(c->unknown);
        if (!c->unknown) {
            U8 k;
            S_find_params(aTHX_ c);
            s->nparams = c->nargs;
            s->readonly = c->readonly;
            s->aread = c->areads;
            s->abase = c->pkind == PK_SHIFT ? c->nparams : 0;
            s->amask = 0;
            for (k = 0; k < MAXPARAMS; k++)
                if (c->aread[k])
                    s->amask |= (U16)(1 << k);
        }
    }
    for (i = 0; i < c->nops; i++) {
        const OP * const o = OPI(i).o;
        if (o->op_type == OP_RUNCV && t >= 0)
            /* __SUB__ */
            MY_CXT.subs[c->self].escaped = TRUE;
        else if (o->op_type == OP_PADCV) {
            CV * const lcv = S_lexcv(aTHX_ cv, o->op_targ);
            const I32 e = lcv ? S_sub_find(aTHX_ du, lcv) : -1;
            I32 p = OPI(i).parent, pp = p >= 0 ? OPI(p).parent : -1;
            bool call = FALSE;
            if (e < 0)
                continue;
            if (pp >= 0 && OPI(pp).o->op_type == OP_NULL
                && OPI(pp).next < 0)
                pp = OPI(pp).parent;	/* the ex-list */
            if (!c->unknown && !unit_eval && p >= 0 && pp >= 0
                && OPI(pp).o->op_type == OP_ENTERSUB
                && (OPI(pp).o->op_flags & OPf_STACKED)
                && OPI(p).next < 0) {
                bool direct;
                call = S_call_sub(aTHX_ c, pp, &direct) == e;
            }
            if (!call)
                MY_CXT.subs[e].escaped = TRUE;
        }
    }
    S_ictx_free(c);
    LEAVE;
    return evals;
}

/* A round of the analysis of all optrees of the unit.  closed: the
   calls of the closed subs and the return values, else speculative
   for the args of the other subs. */
static void
S_round(pTHX_ dunit *du, OP *root, bool closed)
{
    dMY_CXT;
    I32 t;
    for (t = -1; t < du->n; t++) {
        ictx ctx;
        tset seeds[MAXPARAMS];
        if (t >= 0 && MY_CXT.subs[du->subs[t]].unknown)
            continue;
        ENTER;
        /* the args of the closed subs from all optrees of the others */
        S_tree_init(aTHX_ du, t, root, &ctx, seeds, !closed, !closed);
        S_collect(aTHX_ &ctx, closed);
        if (t >= 0 && S_closed(&MY_CXT.subs[du->subs[t]]) == closed) {
            /* for the trace */
            dsub * const s = &MY_CXT.subs[du->subs[t]];
            s->atyped = ctx.atyped;
            s->loud = ctx.loud;
            s->loudop = ctx.loudop ? OP_NAME(ctx.loudop) : NULL;
        }
        if (closed && t >= 0) {
            dsub * const s = &MY_CXT.subs[du->subs[t]];
            if (ctx.unknown)
                s->nR.t = T_ANY;
            else
                s->nR = ctx.ret;
            s->known_calls = ctx.known_calls;
        }
        S_ictx_free(&ctx);
        LEAVE;
    }
}

/* The guard op of a sub with a generic and a specialized optree */
typedef struct {
    U16 arg;		/* the position in the args */
    U16 t;		/* the allowed T_* */
    U8 neg, pos;
} gspec;

typedef struct {
    LOGOP op;		/* op_other: the start of the generic optree,
			   its root is op_first */
    U16 n;
    bool defer;		/* quiet sub: no signal handler while it runs */
    gspec spec[1];
} guardop;

/* The signal hook while a quiet sub runs: its $_[N] are the SVs of the
   caller, which a signal handler may change.  The pending signals stay
   pending, they are handled after the sub. */
static void
S_signals_later(pTHX)
{
    PERL_UNUSED_CONTEXT;
}

static XOP xop_guard;

/* The value of an arg has a type of the spec, which is the same in the
   type sets, but stricter */
static bool
S_arg_ok(SV *sv, const gspec *s)
{
    U32 f;
    if (!sv)
        return cBOOL(s->t & T_UNDEF);
    f = SvFLAGS(sv);
    if (SvTYPE(sv) > SVt_PVMG || (f & (SVs_GMG|SVs_SMG|SVs_RMG|SVf_ROK)))
        return FALSE;
    switch (f & (SVf_IOK|SVf_NOK|SVf_POK|SVp_IOK|SVp_NOK|SVp_POK)) {
    case 0:
        return cBOOL(s->t & T_UNDEF);
    case SVf_IOK|SVp_IOK: {
        IV iv;
        if (!(s->t & T_INT) || (f & SVf_IVisUV))
            return FALSE;
        iv = SvIVX(sv);
        if (iv >= 0)
            return S_bits((UV)iv) <= s->pos;
        return iv != IV_MIN ? S_bits((UV)-iv) <= s->neg : s->neg >= NEGMAX;
    }
    case SVf_NOK|SVp_NOK:
        return cBOOL(s->t & (T_NUM|T_NUMI));
    case SVf_NOK|SVp_NOK|SVf_IOK|SVp_IOK:
    case SVf_NOK|SVp_NOK|SVp_IOK:
        return cBOOL(s->t & T_NUMI);
    case SVf_POK|SVp_POK:
        return cBOOL(s->t & (T_STR|T_STRN));
    default:
        /* a string with a cached number */
        return (f & SVf_POK) && (s->t & T_STRN);
    }
}

/* At the start of the sub: the specialized optree if all args have the
   types it was inferred for, else the generic one */
static OP *
S_pp_infer_guard(pTHX)
{
    const guardop * const g = (const guardop *)PL_op;
    const PERL_CONTEXT * const cx = CX_CUR();
    SV **argp;
    SSize_t argc;
    U16 i;
    if (CvHASSIG(cx->blk_sub.cv)) {
        /* the args are on the stack, as for pp_signature */
        SV ** const mark = (SV **)cx->blk_sub.argarray;
        argc = (SV **)cx->blk_sub.savearray - mark + 1;
        argp = mark;
    }
    else {
        AV * const av = GvAV(PL_defgv);
        if (!av || SvMAGICAL(av))
            return g->op.op_other;
        argc = AvFILLp(av) + 1;
        argp = AvARRAY(av);
    }
    for (i = 0; i < g->n; i++) {
        const gspec * const s = &g->spec[i];
        if (!S_arg_ok((SSize_t)s->arg < argc ? argp[s->arg] : NULL, s))
            return g->op.op_other;
    }
    if (g->defer) {
        /* not with unsafe signals, whose handlers run at any time */
        if (PL_signals & PERL_SIGNALS_UNSAFE_FLAG)
            return g->op.op_other;
        if (PL_signalhook != S_signals_later) {
            /* restored when the sub is left */
            SAVEVPTR(PL_signalhook);
            PL_signalhook = S_signals_later;
        }
    }
    return g->op.op_next;
}

/* The specialized optree of the cv runs if the guard holds, else the
   generic one, groot. */
static bool
S_add_guard(pTHX_ CV *cv, OP *groot, OP *gstart, const tset *seeds, U8 n,
            bool defer)
{
    OP * const root = CvROOT(cv);
    OP * const seq = root ? cUNOPx(root)->op_first : NULL;
    guardop *g;
    U8 k, ng = 0;
    if (!seq || !(seq->op_type == OP_LINESEQ
                  || (seq->op_type == OP_NULL && seq->op_targ == OP_LINESEQ))
        || !(seq->op_flags & OPf_KIDS))
        return FALSE;
    for (k = 0; k < n; k++)
        if (S_guardable(&seeds[k]))
            ng++;
    g = (guardop *)PerlMemShared_calloc(1, sizeof(guardop)
                                        + ng * sizeof(gspec));
    g->op.op_type = OP_CUSTOM;
    g->op.op_ppaddr = S_pp_infer_guard;
    g->op.op_flags = OPf_KIDS;
    g->op.op_next = CvSTART(cv);
    g->op.op_other = gstart;
    g->defer = defer;
    for (k = 0; k < n; k++)
        if (S_guardable(&seeds[k])) {
            gspec * const s = &g->spec[g->n++];
            s->arg = k;
            s->t = seeds[k].t;
            s->neg = seeds[k].neg;
            s->pos = seeds[k].pos;
        }
    /* the generic optree is its kid, freed with it */
    g->op.op_first = groot;
    OpLASTSIB_set(groot, (OP *)g);
    OpMORESIB_set((OP *)g, cLISTOPx(seq)->op_first);
    cLISTOPx(seq)->op_first = (OP *)g;
    CvSTART(cv) = (OP *)g;
    return TRUE;
}

/* The optree has FATAL warnings: the optimizers may give a warning the
   first time, as a call too early to check a prototype, and die */
static bool
S_fatal_warnings(const OP *o, int depth)
{
    for (; o; o = OpSIBLING(o)) {
        const OPCODE type = o->op_type == OP_NULL ? (OPCODE)o->op_targ
            : o->op_type;
        if (type == OP_NEXTSTATE || type == OP_DBSTATE) {
            const STRLEN * const w = ((const COP *)o)->cop_warnings;
            if (!specialWARN(w)) {
                const U8 * const bits = (const U8 *)(w + 1);
                STRLEN i;
                for (i = 0; i < *w; i++)
                    if (bits[i] & 0xAA)	/* the fatal bit of each pair */
                        return TRUE;
            }
        }
        if (depth >= MAX_DEPTH)
            continue;
        if ((o->op_flags & OPf_KIDS)
            && S_fatal_warnings(cUNOPo->op_first, depth + 1))
            return TRUE;
        /* as S_walk: the replacement of s///e and the (?{ }) blocks */
        if (o->op_type == OP_SUBST || o->op_type == OP_MATCH
            || o->op_type == OP_QR) {
            if (o->op_type == OP_SUBST && cPMOPo->op_pmreplrootu.op_pmreplroot
                && S_fatal_warnings(cPMOPo->op_pmreplrootu.op_pmreplroot,
                                    depth + 1))
                return TRUE;
            if (cPMOPo->op_code_list
                && S_fatal_warnings(cPMOPo->op_code_list, depth + 1))
                return TRUE;
        }
    }
    return FALSE;
}

/* Optimizes the sub again with the inferred types: closed subs and the
   subs whose args are guarded, and the callers of closed subs */
static void
S_respecialize(pTHX_ dunit *du, I32 t, OP *root)
{
    dMY_CXT;
    dsub * const s = &MY_CXT.subs[du->subs[t]];
    const bool closed = S_closed(s);
    ictx ctx;
    tset seeds[MAXPARAMS];
    U8 k, nguard = 0;
    bool narrowed = FALSE, dual, quiet;
    for (k = 0; k < s->nparams; k++) {
        if (!(s->P[k].t & T_ANY))
            narrowed = TRUE;
        if (!closed && S_guardable(&s->P[k]))
            nguard++;
    }
    /* Not running, and without the pads of recursive calls, which would
       miss the new pad entries */
    if (s->unknown || CvDEPTH(s->cv) || !CvROOT(s->cv) || CvISXSUB(s->cv)
        || PadlistMAX(CvPADLIST(s->cv)) > 1
        || S_fatal_warnings(s->root, 0)
        || !(closed ? narrowed || s->known_calls
             : nguard || s->known_calls)) {
        S_generic_trace(aTHX_ s);
        return;
    }
    dual = !closed && nguard;
    /* only when a lexical gets a type it does not have */
    ENTER;
    S_tree_init(aTHX_ du, t, root, &ctx, seeds, FALSE, TRUE);
    ctx.dual = dual;
    ctx.dry = TRUE;
    S_apply(aTHX_ &ctx, s->cv, s->root);
    S_ictx_free(&ctx);
    LEAVE;
    if (!ctx.gain) {
        S_generic_trace(aTHX_ s);
        return;
    }
    if (!dual) {
        /* The generic optree is replaced: free it first, its constants
           are not shared anymore */
        OP * const groot = CvROOT(s->cv);
        CvROOT(s->cv) = NULL;
        CvSTART(s->cv) = NULL;
        ENTER;
        PAD_SAVE_SETNULLPAD();
        op_free(groot);
        LEAVE;
    }
    ENTER;
    S_tree_init(aTHX_ du, t, root, &ctx, seeds, FALSE, TRUE);
    ctx.dual = dual;
    S_apply(aTHX_ &ctx, s->cv, s->root);
    /* a quiet sub with typed $_[N]: its guard defers the signals */
    quiet = dual && ctx.atyped;
    S_ictx_free(&ctx);
    LEAVE;
    {
        OP * const gstart = CvSTART(s->cv);
        OP * const groot = cv_reoptimize(s->cv, s->root, s->start);
        s->root = NULL;	/* the cv owns it */
        if (!groot)
            return;
        /* with a guard, the generic optree runs for the other args */
        if (dual && !S_add_guard(aTHX_ s->cv, groot, gstart, seeds,
                                 s->nparams, quiet)) {
            /* the specialized optree needs it: the generic one again */
            OP * const sroot = CvROOT(s->cv);
            CvROOT(s->cv) = groot;
            CvSTART(s->cv) = gstart;
            ENTER;
            PAD_SAVE_SETNULLPAD();
            op_free(sroot);
            LEAVE;
            return;
        }
        if (dual)
            return;
        ENTER;
        PAD_SAVE_SETNULLPAD();
        op_free(groot);
        LEAVE;
    }
}

/* subs: the end of a compilation unit, with its main optree.  Returns
   TRUE if it was analyzed. */
static bool
S_subs_unit(pTHX_ OP *root, bool skip, bool pragma)
{
    dMY_CXT;
    CV * const unit = PL_compcv;
    dunit du;
    I32 i, t, round;
    bool unit_eval = cBOOL(PL_cv_has_eval || CvHASEVAL(unit));
    bool has_open = FALSE;

    Zero(&du, 1, dunit);
    Newx(du.subs, MY_CXT.nsubs + 1, I32);
    SAVEFREEPV(du.subs);
    du.byc = newHV();
    SAVEFREESV(MUTABLE_SV(du.byc));
    for (i = 0; i < MY_CXT.nsubs; i++)
        if (MY_CXT.subs[i].unit == unit) {
            const CV * const cv = MY_CXT.subs[i].cv;
            (void)hv_store(du.byc, (const char *)&cv, sizeof(cv),
                           newSViv(i), 0);
            du.subs[du.n++] = i;
        }
    if (!du.n)
        return FALSE;
    if (!skip) {
        if (hv_exists(MY_CXT.evals, (const char *)&unit, sizeof(unit)))
            unit_eval = TRUE;
        for (t = 0; t < du.n; t++) {
            dsub * const s = &MY_CXT.subs[du.subs[t]];
            if (s->has_eval || s->inner_eval)
                unit_eval = TRUE;
            /* used by code which is not analyzed, maybe before the sub
               was compiled */
            if (s->pn && hv_exists(MY_CXT.escaped, (const char *)&s->pn,
                                   sizeof(s->pn)))
                s->escaped = TRUE;
        }
        /* the params, and the uses of the lexical subs */
        for (t = -1; t < du.n; t++)
            if (S_unit_escapes(aTHX_ &du, t, root, unit_eval))
                unit_eval = TRUE;
        if (unit_eval)
            S_escape_all(aTHX_ unit);
        for (t = 0; t < du.n; t++)
            if (!S_closed(&MY_CXT.subs[du.subs[t]]))
                has_open = TRUE;
        for (round = 0; round < MAXROUNDS; round++) {
            bool changed = FALSE;
            for (t = 0; t < du.n; t++) {
                dsub * const s = &MY_CXT.subs[du.subs[t]];
                Zero(s->nP, MAXPARAMS, tset);
                s->seen = FALSE;
                s->nR.t = T_ANY;
                s->nR.neg = s->nR.pos = 0;
            }
            S_round(aTHX_ &du, root, TRUE);
            if (has_open)
                S_round(aTHX_ &du, root, FALSE);
            for (t = 0; t < du.n; t++) {
                dsub * const s = &MY_CXT.subs[du.subs[t]];
                U8 k;
                for (k = 0; k < MAXPARAMS; k++) {
                    tset p = s->nP[k];
                    if (!s->seen || !p.t)
                        p.t = T_ANY;
                    if (p.t & T_ANY)
                        p.neg = p.pos = 0;
                    if (!S_ts_eq(&p, &s->P[k])) {
                        s->P[k] = p;
                        changed = TRUE;
                    }
                }
                if (!S_closed(s) || !s->nR.t)
                    s->nR.t = T_ANY;
                if (s->nR.t & T_ANY)
                    s->nR.neg = s->nR.pos = 0;
                if (!S_ts_eq(&s->nR, &s->R)) {
                    s->R = s->nR;
                    changed = TRUE;
                }
            }
            if (!changed)
                break;
        }
        if (round == MAXROUNDS)
            /* no fixpoint: nothing is known */
            for (t = 0; t < du.n; t++) {
                dsub * const s = &MY_CXT.subs[du.subs[t]];
                U8 k;
                for (k = 0; k < MAXPARAMS; k++) {
                    s->P[k].t = T_ANY;
                    s->P[k].neg = s->P[k].pos = 0;
                }
                s->R.t = T_ANY;
                s->R.neg = s->R.pos = 0;
            }
        for (t = 0; t < du.n; t++)
            S_respecialize(aTHX_ &du, t, root);
        if (pragma) {
            /* the main optree, with the types of the calls */
            ictx ctx;
            tset seeds[MAXPARAMS];
            ENTER;
            S_tree_init(aTHX_ &du, -1, root, &ctx, seeds, FALSE, FALSE);
            S_apply(aTHX_ &ctx, NULL, root);
            S_ictx_free(&ctx);
            LEAVE;
        }
    }
    else
        for (t = 0; t < du.n; t++)
            S_trace_av(aTHX_ MY_CXT.subs[du.subs[t]].trace);
    /* the subs of the unit are done */
    for (t = 0; t < du.n; t++)
        S_sub_free(aTHX_ &MY_CXT.subs[du.subs[t]]);
    for (i = t = 0; i < MY_CXT.nsubs; i++)
        if (MY_CXT.subs[i].cv) {
            if (i != t)
                MY_CXT.subs[t] = MY_CXT.subs[i];
            t++;
        }
    MY_CXT.nsubs = t;
    return !skip;
}

/* The hook of S_process_optree */
static void
S_infer_hook(pTHX_ CV *cv, OP *root, OP *start)
{
    dMY_CXT;
    CV * const compcv = cv ? cv : PL_compcv;
    const COPHH *last = NO_COPHH;
    bool skip, pragma;

    if (!compcv || !CvPADLIST(compcv) || CvISXSUB(compcv))
        return;
    /* also without the pragma: what the inner subs capture */
    if (CvOUTSIDE(compcv))
        S_record_captures(aTHX_ compcv,
                          cBOOL(PL_cv_has_eval || CvHASEVAL(compcv)));
    /* Not with errors, with the debugger, which evaluates code in any
       sub, with taint mode, which has no native ops, in the special
       blocks, which are run once, and in lvalue subs. */
    skip = (PL_parser && PL_parser->error_count) || PL_perldb
        || TAINTING_get || (cv && (CvSPECIAL(cv) || CvLVALUE(cv)))
        || root->op_type == OP_LEAVEWRITE || root->op_type == OP_LEAVESUBLV;
    pragma = !skip && (MY_CXT.enabled || MY_CXT.force)
        && S_has_pragma(aTHX_ root, &last, 0, OPT_ON);
    if (cv) {
        /* subs: a sub which is not analyzed with the other subs of its
           unit, also before the pragma is used, may call its lexical
           subs which are compiled later */
        const COPHH *l = NO_COPHH;
        if (!pragma || !S_has_pragma(aTHX_ root, &l, 0, OPT_SUBS)
            || !S_unit_of(aTHX_ cv)) {
            if (PL_cv_has_eval || CvHASEVAL(cv)) {
                CV * const unit = S_unit_of(aTHX_ cv);
                if (unit)
                    S_escape_all(aTHX_ unit);
            }
            S_escapes(aTHX_ cv, root, 0);
        }
    }
    if (!MY_CXT.enabled && !MY_CXT.force)
        goto done;
    if (!cv) {
        /* subs: the end of a compilation unit */
        if (MY_CXT.nsubs) {
            bool done;
            ENTER;
            done = S_subs_unit(aTHX_ root, skip, pragma);
            LEAVE;
            if (done)
                goto done;
        }
    }
    else if (pragma) {
        CV * const unit = S_unit_of(aTHX_ cv);
        last = NO_COPHH;
        if (unit && S_has_pragma(aTHX_ root, &last, 0, OPT_SUBS)) {
            /* subs: analyzed again at the end of its unit, from a copy
               of the pristine optree.  Copied after the analysis, which
               sees the constants it shares as shared by other ops. */
            ictx ctx;
            I32 e;
            ENTER;
            S_ictx_init(aTHX_ &ctx, cv);
            S_analyze(aTHX_ &ctx, root,
                      cBOOL(PL_cv_has_eval || CvHASEVAL(cv)));
            e = S_sub_add(aTHX_ cv, unit, root, start);
            SAVEVPTR(MY_CXT.tbuf);
            MY_CXT.tbuf = MY_CXT.subs[e].trace;
            S_apply(aTHX_ &ctx, cv, root);
            S_ictx_free(&ctx);
            LEAVE;
            goto done;
        }
    }
    if (!pragma)
        goto done;
    ENTER;
    S_infer_optree(aTHX_ cv, root);
    LEAVE;
  done:
    if (!cv && PL_parser && !PL_parser->old_parser) {
        /* subs: with the outermost unit also the subs of the units
           whose compilation died */
        I32 i;
        for (i = 0; i < MY_CXT.nsubs; i++)
            S_sub_free(aTHX_ &MY_CXT.subs[i]);
        MY_CXT.nsubs = 0;
        hv_clear(MY_CXT.escaped);
        hv_clear(MY_CXT.evals);
    }
    /* The captured lexicals of this CV were seen. With the outermost
       compilation unit also all others: it is not compiled anymore. */
    if (!cv && PL_parser && !PL_parser->old_parser)
        hv_clear(MY_CXT.captured);
    else
        (void)hv_delete(MY_CXT.captured, (const char *)&compcv,
                        sizeof(compcv), G_DISCARD);
}

MODULE = types::infer		PACKAGE = types::infer

PROTOTYPES: DISABLE

BOOT:
{
    MY_CXT_INIT;
    MY_CXT.captured = newHV();
    MY_CXT.trace = NULL;
    MY_CXT.enabled = 0;
    {
        /* for the tests: the options for all code, without the pragma */
        const char * const force = PerlEnv_getenv("PERL_TYPES_INFER_ALL");
        MY_CXT.force = force ? (U16)(atoi(force) & OPT_ALL) : 0;
    }
    MY_CXT.stash[type_int] = gv_stashpvs("int", GV_ADD);
    MY_CXT.stash[type_num] = gv_stashpvs("num", GV_ADD);
    MY_CXT.stash[type_str] = gv_stashpvs("str", GV_ADD);
    MY_CXT.subs = NULL;
    MY_CXT.nsubs = MY_CXT.asubs = 0;
    MY_CXT.tbuf = NULL;
    MY_CXT.escaped = newHV();
    MY_CXT.evals = newHV();
    MY_CXT.seq0 = PL_cop_seqmax;
    S_init_readers();
    XopENTRY_set(&xop_guard, xop_name, "infer_guard");
    XopENTRY_set(&xop_guard, xop_desc, "types::infer arg guard");
    XopENTRY_set(&xop_guard, xop_class, OA_LOGOP);
    Perl_custom_op_register(aTHX_ S_pp_infer_guard, &xop_guard);
    (void)infer_register(S_infer_hook);
}

#ifdef USE_ITHREADS

void
CLONE(...)
CODE:
{
    MY_CXT_CLONE;
    MY_CXT.captured = newHV();
    MY_CXT.trace = NULL;
    MY_CXT.stash[type_int] = gv_stashpvs("int", GV_ADD);
    MY_CXT.stash[type_num] = gv_stashpvs("num", GV_ADD);
    MY_CXT.stash[type_str] = gv_stashpvs("str", GV_ADD);
    MY_CXT.subs = NULL;
    MY_CXT.nsubs = MY_CXT.asubs = 0;
    MY_CXT.tbuf = NULL;
    MY_CXT.escaped = newHV();
    MY_CXT.evals = newHV();
    PERL_UNUSED_VAR(items);
}

#endif

void
_enable()
CODE:
{
    dMY_CXT;
    MY_CXT.enabled++;
}

IV
_all(bits = 0)
    IV bits
CODE:
{
    /* these options for all code compiled from now on, without the
       pragma, as with PERL_TYPES_INFER_ALL. By the jit. Returns the
       options for all code. */
    dMY_CXT;
    MY_CXT.force |= (U16)(bits & OPT_ALL);
    RETVAL = MY_CXT.force;
}
OUTPUT:
    RETVAL

void
trace(on = &PL_sv_undef)
    SV *on
PPCODE:
{
    dMY_CXT;
    /* returns the messages since the last call */
    if (MY_CXT.trace) {
        AV * const av = MY_CXT.trace;
        SSize_t i;
        EXTEND(SP, AvFILLp(av) + 1);
        for (i = 0; i <= AvFILLp(av); i++)
            PUSHs(sv_2mortal(SvREFCNT_inc(AvARRAY(av)[i])));
        av_clear(av);
    }
    if (items) {
        if (SvTRUE(on)) {
            if (!MY_CXT.trace)
                MY_CXT.trace = newAV();
        }
        else if (MY_CXT.trace) {
            SvREFCNT_dec(MY_CXT.trace);
            MY_CXT.trace = NULL;
        }
    }
}
