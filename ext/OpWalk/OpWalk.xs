/* OpWalk - measure op link distances and op sizes for the op-compress study */
#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

/* private copies of the PERL_CORE-only slab structs (op.h), the
   non-PERL_DEBUG_READONLY_OPS layout */
typedef struct myopslot {
    U16  opslot_size;        /* size of this slot (in pointers) */
    U16  opslot_offset;      /* offset from start of slab (in ptr units) */
    OP   opslot_op;
} MYOPSLOT;

typedef struct myopslab MYOPSLAB;
struct myopslab {
    MYOPSLAB *	opslab_next;
    MYOPSLAB *	opslab_head;
    OP **	opslab_freed;
    size_t	opslab_refcnt;
#ifdef PERL_OP_COMPRESS
    OP **	opslab_abs;
    U32		opslab_abs_fill;
    U32		opslab_abs_size;
#endif
    U16         opslab_freed_size;
    U16		opslab_size;
    U16         opslab_free_space;
    U16         opslab_padding;
    MYOPSLOT	opslab_slots;
};

/* field readers: the accessor macros with PERL_OP_COMPRESS (relative
   links), the raw fields otherwise */
#ifdef PERL_OP_COMPRESS
# define G_NEXT(o)      OpNEXT(o)
# define G_SIB(o)       OpSIBPARENT(o)
# define G_FIRST(o)     OpFIRST(o)
# define G_LAST(o)      OpLAST(o)
# define G_OTHER(o)     OpOTHER(o)
# define G_REDOOP(o)    OpREDOOP(o)
# define G_NEXTOP(o)    OpNEXTOP(o)
# define G_LASTOP(o)    OpLASTOP(o)
# define G_METHFIRST(o) OpMETHFIRST(o)
#else
# define G_NEXT(o)      ((o)->op_next)
# define G_SIB(o)       ((o)->op_sibparent)
# define G_FIRST(o)     (cUNOPx(o)->op_first)
# define G_LAST(o)      (cBINOPx(o)->op_last)
# define G_OTHER(o)     (cLOGOPx(o)->op_other)
# define G_REDOOP(o)    (cLOOPx(o)->op_redoop)
# define G_NEXTOP(o)    (cLOOPx(o)->op_nextop)
# define G_LASTOP(o)    (cLOOPx(o)->op_lastop)
# define G_METHFIRST(o) (cMETHOPx(o)->op_u.op_first)
#endif

#define MYOPSLOT_HEADER  STRUCT_OFFSET(MYOPSLOT, opslot_op)
#define MyOpSLOT(o)      ((MYOPSLOT*)(((char*)(o)) - MYOPSLOT_HEADER))
/* start of the physical slab this op sits in */
#define MyOpPHYSSLAB(o)  ((MYOPSLAB*)((I32**)MyOpSLOT(o) - MyOpSLOT(o)->opslot_offset))
/* head slab of the chain */
#define MyOpSLAB(o)      (MyOpPHYSSLAB(o)->opslab_head)

enum fld {
    F_NEXT, F_SIBPARENT, F_FIRST, F_LAST, F_OTHER,
    F_REDOOP, F_NEXTOP, F_LASTOP, F_PMREPLSTART, F_PMREPLROOT,
    F_NFIELDS
};
static const char * const fldnames[F_NFIELDS] = {
    "op_next", "op_sibparent", "op_first", "op_last", "op_other",
    "op_redoop", "op_nextop", "op_lastop", "op_pmreplstart", "op_pmreplroot"
};

typedef struct {
    UV total, is_null, src_unslab, tgt_unslab;
    UV same_phys, same_chain, cross_chain;
    UV fit8, fit16, fit32;          /* byte delta from src op */
    UV fit512, fit128k;             /* scaled I8 (d>>2) and I16 (d>>2) schemes */
    UV slotfit16;                   /* same phys slab, ptr-unit delta fits I16 */
    IV maxd, mind;                  /* byte delta extremes (slabbed-to-slabbed) */
    UV parent_link;                 /* sibparent: was a parent link (no moresib) */
} fldstat;

/* escape table demand per slab chain (key: head slab, "0" = the global
   table for unslabbed source ops), for the I8 and I16 schemes */
static HV *esc8_hv, *esc16_hv;

static void
S_esc_bump(pTHX_ HV *hv, const void *owner)
{
    char key[24];
    const I32 klen = (I32)my_snprintf(key, sizeof(key), "%p", owner);
    SV **svp = hv_fetch(hv, key, klen, 1);
    sv_setuv(*svp, (SvOK(*svp) ? SvUV(*svp) : 0) + 1);
}

static fldstat fstat_[F_NFIELDS];
static UV classcnt[14], classbytes[14], classslot[14]; /* indexed by OPclass */
static UV typecnt[MAXO+1];
static UV nops, nops_unslab, nslabs_seen;
static HV *seen_roots;

static const char * const classnames[14] = {
    "NULL", "BASEOP", "UNOP", "BINOP", "LOGOP", "LISTOP", "PMOP",
    "SVOP", "PADOP", "PVOP", "LOOP", "COP", "METHOP", "UNOP_AUX"
};

static size_t
classsize(OPclass cl)
{
    switch (cl) {
    case OPclass_BASEOP:  return sizeof(OP);
    case OPclass_UNOP:    return sizeof(UNOP);
    case OPclass_BINOP:   return sizeof(BINOP);
    case OPclass_LOGOP:   return sizeof(LOGOP);
    case OPclass_LISTOP:  return sizeof(LISTOP);
    case OPclass_PMOP:    return sizeof(PMOP);
    case OPclass_SVOP:    return sizeof(SVOP);
    case OPclass_PADOP:   return sizeof(PADOP);
    case OPclass_PVOP:    return sizeof(PVOP);
    case OPclass_LOOP:    return sizeof(LOOP);
    case OPclass_COP:     return sizeof(COP);
    case OPclass_METHOP:  return sizeof(METHOP);
    case OPclass_UNOP_AUX:return sizeof(UNOP_AUX);
    default:              return sizeof(OP);
    }
}

static void
rec_link(pTHX_ const OP *src, const OP *tgt, enum fld f)
{
    fldstat *s = &fstat_[f];
    const void *owner;
    s->total++;
    if (!tgt) { s->is_null++; return; }
    if (!src->op_slabbed) s->src_unslab++;
    if (!tgt->op_slabbed) s->tgt_unslab++;
    {
        const IV d = (IV)((char*)tgt - (char*)src);
        const IV dp = d / (IV)sizeof(I32*);
        if (!esc8_hv)  esc8_hv  = newHV();
        if (!esc16_hv) esc16_hv = newHV();
        owner = src->op_slabbed ? (const void*)MyOpSLAB(src) : NULL;
        if (d > s->maxd) s->maxd = d;
        if (d < s->mind) s->mind = d;
        if (d >= -128 && d <= 127) s->fit8++;
        if (d >= -32768 && d <= 32767) s->fit16++;
        if (d >= (IV)(-2147483647-1) && d <= (IV)2147483647) s->fit32++;
        if (d != 0 && d >= -512 && d <= 508) s->fit512++;
        else S_esc_bump(aTHX_ esc8_hv, owner);
        if (d != 0 && d >= -131072 && d <= 131068) s->fit128k++;
        else S_esc_bump(aTHX_ esc16_hv, owner);
        if (!src->op_slabbed || !tgt->op_slabbed)
            return;
        if (MyOpPHYSSLAB(src) == MyOpPHYSSLAB(tgt)) {
            s->same_phys++;
            s->same_chain++;
            if (dp >= -32768 && dp <= 32767) s->slotfit16++;
        }
        else if (MyOpSLAB(src) == MyOpSLAB(tgt))
            s->same_chain++;
        else
            s->cross_chain++;
    }
}

static void walk_root(pTHX_ OP *root);

static void
walk_op(pTHX_ OP *o)
{
    while (o) {
        OPclass cl = op_class(o);
        nops++;
        typecnt[o->op_type > MAXO ? MAXO : o->op_type]++;
        classcnt[cl]++;
        classbytes[cl] += classsize(cl);
        if (o->op_slabbed)
            classslot[cl] += (UV)MyOpSLOT(o)->opslot_size * sizeof(I32*);
        else {
            nops_unslab++;
            classslot[cl] += classsize(cl);
        }

        rec_link(aTHX_ o, G_NEXT(o), F_NEXT);
        if (o->op_moresib)
            rec_link(aTHX_ o, G_SIB(o), F_SIBPARENT);
        else {
            fstat_[F_SIBPARENT].parent_link++;
            rec_link(aTHX_ o, G_SIB(o), F_SIBPARENT);
        }

        switch (cl) {
        case OPclass_UNOP: case OPclass_UNOP_AUX:
            rec_link(aTHX_ o, G_FIRST(o), F_FIRST);
            break;
        case OPclass_BINOP: case OPclass_LISTOP:
            rec_link(aTHX_ o, G_FIRST(o), F_FIRST);
            rec_link(aTHX_ o, G_LAST(o), F_LAST);
            break;
        case OPclass_LOGOP:
            rec_link(aTHX_ o, G_FIRST(o), F_FIRST);
            rec_link(aTHX_ o, G_OTHER(o), F_OTHER);
            break;
        case OPclass_LOOP:
            rec_link(aTHX_ o, G_FIRST(o), F_FIRST);
            rec_link(aTHX_ o, G_LAST(o), F_LAST);
            rec_link(aTHX_ o, G_REDOOP(o), F_REDOOP);
            rec_link(aTHX_ o, G_NEXTOP(o), F_NEXTOP);
            rec_link(aTHX_ o, G_LASTOP(o), F_LASTOP);
            break;
        case OPclass_PMOP:
            rec_link(aTHX_ o, G_FIRST(o), F_FIRST);
            rec_link(aTHX_ o, G_LAST(o), F_LAST);
            if (o->op_type == OP_SUBST) {
                rec_link(aTHX_ o, cPMOPo->op_pmreplrootu.op_pmreplroot, F_PMREPLROOT);
                rec_link(aTHX_ o, cPMOPo->op_pmstashstartu.op_pmreplstart, F_PMREPLSTART);
                if (cPMOPo->op_pmreplrootu.op_pmreplroot)
                    walk_root(aTHX_ cPMOPo->op_pmreplrootu.op_pmreplroot);
            }
            if (cPMOPo->op_code_list && !(cPMOPo->op_pmflags & PMf_CODELIST_PRIVATE))
                walk_root(aTHX_ cPMOPo->op_code_list);
            break;
        case OPclass_METHOP:
            if (o->op_type == OP_METHOD)
                rec_link(aTHX_ o, G_METHFIRST(o), F_FIRST);
            break;
        default:
            break;
        }

        if (o->op_flags & OPf_KIDS && cl != OPclass_BASEOP
            && !(cl == OPclass_METHOP && o->op_type != OP_METHOD))
        {
            OP *kid = (cl == OPclass_METHOP) ? G_METHFIRST(o) : G_FIRST(o);
            if (kid)
                walk_op(aTHX_ kid);
        }
        o = OpSIBLING(o);
    }
}

static void
walk_root(pTHX_ OP *root)
{
    char key[32];
    I32 klen;
    if (!root) return;
    if (!seen_roots) seen_roots = newHV();
    klen = (I32)my_snprintf(key, sizeof(key), "%p", (void*)root);
    if (hv_exists(seen_roots, key, klen)) return;
    (void)hv_store(seen_roots, key, klen, &PL_sv_yes, 0);
    walk_op(aTHX_ root);
}

MODULE = OpWalk  PACKAGE = OpWalk

PROTOTYPES: DISABLE

void
reset_stats()
CODE:
    Zero(fstat_, F_NFIELDS, fldstat);
    Zero(classcnt, 14, UV); Zero(classbytes, 14, UV); Zero(classslot, 14, UV);
    Zero(typecnt, MAXO+1, UV);
    nops = nops_unslab = 0;
    if (seen_roots) { SvREFCNT_dec((SV*)seen_roots); seen_roots = NULL; }
    if (esc8_hv)  { SvREFCNT_dec((SV*)esc8_hv);  esc8_hv  = NULL; }
    if (esc16_hv) { SvREFCNT_dec((SV*)esc16_hv); esc16_hv = NULL; }

void
walk_main()
CODE:
    walk_root(aTHX_ PL_main_root);

void
walk_cv(SV *cvref)
CODE:
{
    CV *cv;
    if (!SvROK(cvref) || SvTYPE(SvRV(cvref)) != SVt_PVCV)
        XSRETURN_EMPTY;
    cv = (CV*)SvRV(cvref);
    if (CvISXSUB(cv) || !CvROOT(cv))
        XSRETURN_EMPTY;
    walk_root(aTHX_ CvROOT(cv));
}

void
report()
CODE:
{
    int i;
    PerlIO *f = PerlIO_stderr();
    PerlIO_printf(f, "OPWALK sizeof OP=%u UNOP=%u BINOP=%u LOGOP=%u LISTOP=%u PMOP=%u SVOP=%u PADOP=%u PVOP=%u LOOP=%u COP=%u METHOP=%u UNOP_AUX=%u ptrsize=%u\n",
        (unsigned)sizeof(OP), (unsigned)sizeof(UNOP), (unsigned)sizeof(BINOP),
        (unsigned)sizeof(LOGOP), (unsigned)sizeof(LISTOP), (unsigned)sizeof(PMOP),
        (unsigned)sizeof(SVOP), (unsigned)sizeof(PADOP), (unsigned)sizeof(PVOP),
        (unsigned)sizeof(LOOP), (unsigned)sizeof(COP), (unsigned)sizeof(METHOP),
        (unsigned)sizeof(UNOP_AUX), (unsigned)sizeof(I32*));
    PerlIO_printf(f, "OPWALK nops=%" UVuf " unslabbed=%" UVuf "\n", nops, nops_unslab);
    for (i = 1; i < 14; i++)
        if (classcnt[i])
            PerlIO_printf(f, "OPWALK CLASS %s n=%" UVuf " bytes=%" UVuf " slotbytes=%" UVuf "\n",
                classnames[i], classcnt[i], classbytes[i], classslot[i]);
    for (i = 0; i < F_NFIELDS; i++) {
        fldstat *s = &fstat_[i];
        if (!s->total) continue;
        PerlIO_printf(f, "OPWALK FIELD %s total=%" UVuf " null=%" UVuf
            " src_unslab=%" UVuf " tgt_unslab=%" UVuf
            " same_phys=%" UVuf " same_chain=%" UVuf " cross=%" UVuf
            " fit8=%" UVuf " fit16=%" UVuf " fit32=%" UVuf
            " fit512=%" UVuf " fit128k=%" UVuf
            " slotfit16=%" UVuf " min=%" IVdf " max=%" IVdf "\n",
            fldnames[i], s->total, s->is_null, s->src_unslab, s->tgt_unslab,
            s->same_phys, s->same_chain, s->cross_chain,
            s->fit8, s->fit16, s->fit32, s->fit512, s->fit128k,
            s->slotfit16, s->mind, s->maxd);
    }
    {
        /* escape table demand per owner (slab chain or global) */
        static const char *names[2] = { "I8", "I16" };
        HV *hvs[2];
        hvs[0] = esc8_hv; hvs[1] = esc16_hv;
        for (i = 0; i < 2; i++) {
            HV *hv = hvs[i];
            UV nchains = 0, maxesc = 0, sum = 0, over126 = 0, over32766 = 0, globesc = 0;
            HE *he;
            if (!hv) continue;
            hv_iterinit(hv);
            while ((he = hv_iternext(hv))) {
                const UV n = SvUV(HeVAL(he));
                STRLEN klen;
                const char *k = HePV(he, klen);
                if (strEQ(k, "0") || strstr(k, "(nil)") || strEQ(k, "0x0")) {
                    globesc = n;
                    continue;
                }
                nchains++;
                sum += n;
                if (n > maxesc) maxesc = n;
                if (n > 126) over126++;
                if (n > 32766) over32766++;
            }
            PerlIO_printf(f, "OPWALK ESC %s chains=%" UVuf " sum=%" UVuf
                " max=%" UVuf " over126=%" UVuf " over32766=%" UVuf
                " global=%" UVuf "\n",
                names[i], nchains, sum, maxesc, over126, over32766, globesc);
        }
    }
}
