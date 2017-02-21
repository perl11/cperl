/*    pp_type.c
 *
 *    Copyright (C) 2015 by cPanel Inc
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 *  This file contains optimized type variants of general pp functions,
 *  see also regen/opcodes.  The types starting with an uppercase
 *  letter are "boxed", a SV typed as Int, UInt, Str or Num.
 *
 *
 *  The native unboxed types int, uint and num starting with lowercase
 *  are only created by the native compiler pass in op.c,
 *  S_native_upgrade.  A native lexical is a normal IV, UV or NV pad
 *  SV, which all other ops can use as before. Only the values on the
 *  stack between native ops are raw unboxed values, not SVs: the native
 *  ops take them from the int_padsv, int_const or other native ops,
 *  and pass them to the next native op. The native op which passes its
 *  value to a non-native op gets the OPpBOXRET flag, and pushes a
 *  boxed value, its TARG or a boolean. With OPpTARGET_MY it sets the
 *  lexical in op_targ and pushes it, as the boxed ops.
 *  The int and uint ops wrap around on overflow, see perltypes.
 */

#include "EXTERN.h"
#define PERL_IN_PP_TYPE_C
#include "perl.h"

/* raw native values on the stack */
#define RAW_IV(sv)	PTR2IV(sv)
#define RAW_UV(sv)	PTR2UV(sv)
#define RAWi(iv)	INT2PTR(SV*, (IV)(iv))
#define RAWu(uv)	INT2PTR(SV*, (UV)(uv))

#ifdef PERL_NATIVE_NUM
typedef union { SV *sv; NV nv; } native_num_t;
PERL_STATIC_INLINE NV
S_raw_nv(SV *sv) { native_num_t u; u.sv = sv; return u.nv; }
PERL_STATIC_INLINE SV *
S_rawn(NV nv) { native_num_t u; u.sv = NULL; u.nv = nv; return u.sv; }
#  define RAW_NV(sv)	S_raw_nv(sv)
#  define RAWn(nv)	S_rawn(nv)
#else
/* the compiler creates no num ops */
#  define RAW_NV(sv)	(Perl_croak(aTHX_ "panic: no native num"), 0.0)
#  define RAWn(nv)	(Perl_croak(aTHX_ "panic: no native num"), (SV*)NULL)
#endif

STATIC
const char * S_typename(pTHX_ const HV* stash)
{
    if (!(UNLIKELY(stash)))
        return NULL;
    {
        const char *const name = HvNAME(stash);
        const int l = HvNAMELEN(stash);
        if (!name)
            return NULL;
        if (l > 6 && *name == 'm' && memEQc(name, "main::"))
            return name+6;
        else
            return name; /* custom blessed type or auto-created coretype */
    }
}

/* The declared type of a &cv or lexical scalar/array/hash.
   Not the inferred type.
   For a lexical we get the targ, for a &cv the cvref from the stack.
 */
PPt(pp_typeof, "(:Ref):Str")
{
    dSP;
    PADNAME * const pn = PAD_COMPNAME(PL_op->op_targ);
    EXTEND(SP, 1);
    if (PL_op->op_targ && pn) {
        HV *stash = PadnameTYPE(pn);
        const char* name = S_typename(aTHX_ stash);
        if (name) {
            STRLEN len = strlen(name);
            SETs(newSVpvn_share(name, HvNAMEUTF8(stash) ? -len : len, 0));
            RETURN;
        }
    } else if (SvROK(TOPs) && SvTYPE(SvRV(TOPs)) == SVt_PVCV) {
        SV *cv = SvRV(TOPs);
        SV* sv = newSVpvs("(");
        if (CvSIGOP(cv))
            sv_catsv(sv, signature_stringify((OP*)CvSIGOP(cv), (CV*)cv));
        sv_catpvs(sv, ")");
        if (CvTYPED(cv)) {
            PADLIST * const padl = CvPADLIST(cv);
            HV *stash = PadnameTYPE(PadnamelistARRAY(PadlistNAMES(padl))[0]);
            const char* name = S_typename(aTHX_ stash);
            if (name) {
                sv_catpvs(sv, ":");
                sv_catsv(sv, newSVpvn_flags(name, HvNAMELEN(stash), HvNAMEUTF8(stash)));
            }
        }
        SETs(sv);
        RETURN;
    }
    SETs(UNDEF);
    RETURN;
}

/* The values of native lexicals. They are IV, UV or NV SVs, besides
   writes by other ops, e.g. via a reference. These are coerced. */
PERL_STATIC_INLINE IV
S_native_iv(pTHX_ SV *sv)
{
    return LIKELY((SvFLAGS(sv) & (SVf_IOK|SVs_GMG)) == SVf_IOK)
        ? SvIVX(sv) : SvIV(sv);
}
PERL_STATIC_INLINE UV
S_native_uv(pTHX_ SV *sv)
{
    return LIKELY((SvFLAGS(sv) & (SVf_IOK|SVs_GMG)) == SVf_IOK)
        ? SvUVX(sv) : SvUV(sv);
}
PERL_STATIC_INLINE NV
S_native_nv(pTHX_ SV *sv)
{
    return LIKELY((SvFLAGS(sv) & (SVf_NOK|SVs_GMG)) == SVf_NOK)
        ? SvNVX(sv) : SvNV(sv);
}

/* Set the result of the op on the stack top: raw, or boxed with
   OPpBOXRET into the TARG, or into the lexical with OPpTARGET_MY. */
#define NATIVE_SETi(iv) STMT_START {                            \
        if (UNLIKELY(PL_op->op_private & (OPpBOXRET|OPpTARGET_MY))) { \
            dTARGET; TARGi((iv), 0); SETs(TARG);                \
        } else                                                  \
            SETs(RAWi(iv));                                     \
    } STMT_END
#define NATIVE_SETu(uv) STMT_START {                            \
        if (UNLIKELY(PL_op->op_private & (OPpBOXRET|OPpTARGET_MY))) { \
            dTARGET; TARGu((uv), 0); SETs(TARG);                \
        } else                                                  \
            SETs(RAWu(uv));                                     \
    } STMT_END
#define NATIVE_SETn(nv) STMT_START {                            \
        if (UNLIKELY(PL_op->op_private & (OPpBOXRET|OPpTARGET_MY))) { \
            dTARGET; TARGn((nv), 0); SETs(TARG);                \
        } else                                                  \
            SETs(RAWn(nv));                                     \
    } STMT_END
/* the comparisons and not have no TARG */
#define NATIVE_SETbool(b) STMT_START {                          \
        if (UNLIKELY(PL_op->op_private & OPpBOXRET))            \
            SETs(boolSV(b));                                    \
        else                                                    \
            SETs(RAWi((b) ? 1 : 0));                            \
    } STMT_END

/* constants and lexicals */

/* The const SV is an IV, converted by the compiler */
PPt(pp_int_const, "():int")
{
    dSP;
    XPUSHs(RAWi(SvIVX(cSVOP_sv)));
    RETURN;
}

PPt(pp_uint_const, "():uint")
{
    dSP;
    XPUSHs(RAWu(SvUVX(cSVOP_sv)));
    RETURN;
}

/* The const SV is an NV, converted by the compiler */
PPt(pp_num_const, "():num")
{
    dSP;
    XPUSHs(RAWn(SvNVX(cSVOP_sv)));
    RETURN;
}

/* Only as rvalue. lvalues, my declarations and the lhs of
   assignments stay padsv. */
PPt(pp_int_padsv, "():int")
{
    dSP;
    XPUSHs(RAWi(S_native_iv(aTHX_ PAD_SVl(PL_op->op_targ))));
    RETURN;
}

PPt(pp_uint_padsv, "():uint")
{
    dSP;
    XPUSHs(RAWu(S_native_uv(aTHX_ PAD_SVl(PL_op->op_targ))));
    RETURN;
}

PPt(pp_num_padsv, "():num")
{
    dSP;
    XPUSHs(RAWn(S_native_nv(aTHX_ PAD_SVl(PL_op->op_targ))));
    RETURN;
}

/* Convert a boxed value to native, for an assignment to a native
   lexical from a non-native expression. With get magic. */
PPt(pp_unbox_int, "(:Scalar):int")
{
    dSP;
    SETs(RAWi(SvIV(TOPs)));
    RETURN;
}

PPt(pp_unbox_uint, "(:Scalar):uint")
{
    dSP;
    SETs(RAWu(SvUV(TOPs)));
    RETURN;
}

PPt(pp_unbox_num, "(:Scalar):num")
{
    dSP;
    SETs(RAWn(SvNV(TOPs)));
    RETURN;
}

/* $lexical = native value. The lhs is the lexical SV, on the top. */
PPt(pp_int_sassign, "(:int,:Scalar):int")
{
    dSP;
    SV * const targ = POPs;
    TARGi(RAW_IV(TOPs), 0);
    SETs(targ);
    RETURN;
}

PPt(pp_uint_sassign, "(:uint,:Scalar):uint")
{
    dSP;
    SV * const targ = POPs;
    TARGu(RAW_UV(TOPs), 0);
    SETs(targ);
    RETURN;
}

PPt(pp_num_sassign, "(:num,:Scalar):num")
{
    dSP;
    SV * const targ = POPs;
    TARGn(RAW_NV(TOPs), 0);
    SETs(targ);
    RETURN;
}

/* ++ and -- on a native int lexical, the SV on the stack top */

PPt(pp_int_preinc, "(:int):int")
{
    dSP;
    SV * const targ = TOPs;
    TARGi((IV)((UV)S_native_iv(aTHX_ targ) + 1), 0);
    RETURN;
}

PPt(pp_int_predec, "(:int):int")
{
    dSP;
    SV * const targ = TOPs;
    TARGi((IV)((UV)S_native_iv(aTHX_ targ) - 1), 0);
    RETURN;
}

/* returns the old value in the TARG */
PPt(pp_int_postinc, "(:int):int")
{
    dSP;
    SV * const sv = TOPs;
    const IV iv = S_native_iv(aTHX_ sv);
    {
        SV * const targ = sv;
        TARGi((IV)((UV)iv + 1), 0);
    }
    {
        dTARGET;
        TARGi(iv, 0);
        SETs(TARG);
    }
    RETURN;
}

PPt(pp_int_postdec, "(:int):int")
{
    dSP;
    SV * const sv = TOPs;
    const IV iv = S_native_iv(aTHX_ sv);
    {
        SV * const targ = sv;
        TARGi((IV)((UV)iv - 1), 0);
    }
    {
        dTARGET;
        TARGi(iv, 0);
        SETs(TARG);
    }
    RETURN;
}

/* Binary ops. The compiler converts $lexical op= native value to
   $lexical = $lexical op native value, with OPpTARGET_MY. */

#define NATIVE_INT_BINOP(name, type, expr)                      \
PPt(pp_int_##name, type)                                        \
{                                                               \
    dSP;                                                        \
    const IV right = RAW_IV(POPs);                              \
    const IV left = RAW_IV(TOPs);                               \
    IV result;                                                  \
    expr;                                                       \
    NATIVE_SETi(result);                                        \
    RETURN;                                                     \
}

/* wrap around, without undefined signed overflow */
NATIVE_INT_BINOP(add, "(:int,:int):int",
                 result = (IV)((UV)left + (UV)right))
NATIVE_INT_BINOP(subtract, "(:int,:int):int",
                 result = (IV)((UV)left - (UV)right))
NATIVE_INT_BINOP(multiply, "(:int,:int):int",
                 result = (IV)((UV)left * (UV)right))
/* integer division, only with use integer */
NATIVE_INT_BINOP(divide, "(:int,:int):int",
                 if (UNLIKELY(!right))
                     DIE(aTHX_ "Illegal division by zero");
                 /* IV_MIN / -1 traps */
                 result = right == -1 ? (IV)(0 - (UV)left) : left / right)
/* the C modulus of i_modulo: the sign of the result is the sign of the
   left operand */
NATIVE_INT_BINOP(modulo, "(:int,:int):int",
                 if (UNLIKELY(!right))
                     DIE(aTHX_ "Illegal modulus zero");
                 /* IV_MIN % -1 traps */
                 result = right == -1 ? 0 : left % right)

#define NATIVE_INT_CMP(name, op)                                \
PPt(pp_int_##name, "(:int,:int):int")                           \
{                                                               \
    dSP;                                                        \
    const IV right = RAW_IV(POPs);                              \
    const IV left = RAW_IV(TOPs);                               \
    NATIVE_SETbool(left op right);                              \
    RETURN;                                                     \
}

NATIVE_INT_CMP(lt, <)
NATIVE_INT_CMP(gt, >)
NATIVE_INT_CMP(le, <=)
NATIVE_INT_CMP(ge, >=)
NATIVE_INT_CMP(eq, ==)
NATIVE_INT_CMP(ne, !=)

PPt(pp_int_negate, "(:int):int")
{
    dSP;
    const IV iv = RAW_IV(TOPs);
    NATIVE_SETi((IV)(0 - (UV)iv));
    RETURN;
}

PPt(pp_int_abs, "(:int):int")
{
    dSP;
    const IV iv = RAW_IV(TOPs);
    NATIVE_SETi(iv < 0 ? (IV)(0 - (UV)iv) : iv);
    RETURN;
}

PPt(pp_int_not, "(:int):int")
{
    dSP;
    NATIVE_SETbool(!RAW_IV(TOPs));
    RETURN;
}

/* uint */

#define NATIVE_UV_BITS (UVSIZE * 8)

/* as the shift ops on UVs: a negative shift shifts the other
   direction, too large shifts give 0 */
PERL_STATIC_INLINE UV
S_native_uv_shift(UV uv, IV shift, bool left)
{
    if (shift < 0) {
        shift = shift == IV_MIN ? IV_MAX : -shift;
        left = !left;
    }
    if (UNLIKELY(shift >= NATIVE_UV_BITS))
        return 0;
    return left ? uv << shift : uv >> shift;
}

/* uint ** int, wraps around. A negative exponent gives 0, as the
   integer of 1/(base ** -exp), besides 1 ** exp */
PERL_STATIC_INLINE UV
S_native_uv_pow(UV base, IV exp)
{
    UV result = 1;
    if (exp < 0)
        return base == 1 ? 1 : 0;
    while (exp) {
        if (exp & 1)
            result *= base;
        exp >>= 1;
        base *= base;
    }
    return result;
}

#define NATIVE_UINT_BINOP(name, expr)                           \
PPt(pp_uint_##name, "(:uint,:int):uint")                        \
{                                                               \
    dSP;                                                        \
    const IV right = RAW_IV(POPs);                              \
    const UV left = RAW_UV(TOPs);                               \
    NATIVE_SETu(expr);                                          \
    RETURN;                                                     \
}

NATIVE_UINT_BINOP(left_shift,  S_native_uv_shift(left, right, TRUE))
NATIVE_UINT_BINOP(right_shift, S_native_uv_shift(left, right, FALSE))
NATIVE_UINT_BINOP(pow,         S_native_uv_pow(left, right))

PPt(pp_uint_complement, "(:uint):uint")
{
    dSP;
    NATIVE_SETu(~RAW_UV(TOPs));
    RETURN;
}

/* num */

#define NATIVE_NUM_BINOP(name, expr)                            \
PPt(pp_num_##name, "(:num,:num):num")                           \
{                                                               \
    dSP;                                                        \
    const NV right = RAW_NV(POPs);                              \
    const NV left = RAW_NV(TOPs);                               \
    NV result;                                                  \
    expr;                                                       \
    NATIVE_SETn(result);                                        \
    RETURN;                                                     \
}

NATIVE_NUM_BINOP(add,      result = left + right)
NATIVE_NUM_BINOP(subtract, result = left - right)
NATIVE_NUM_BINOP(multiply, result = left * right)
NATIVE_NUM_BINOP(divide,
                 if (UNLIKELY(right == 0.0))
                     DIE(aTHX_ "Illegal division by zero");
                 result = left / right)
NATIVE_NUM_BINOP(pow,      result = Perl_pow(left, right))

#define NATIVE_NUM_CMP(name, op)                                \
PPt(pp_num_##name, "(:num,:num):int")                           \
{                                                               \
    dSP;                                                        \
    const NV right = RAW_NV(POPs);                              \
    const NV left = RAW_NV(TOPs);                               \
    NATIVE_SETbool(left op right);                              \
    RETURN;                                                     \
}

NATIVE_NUM_CMP(lt, <)
NATIVE_NUM_CMP(gt, >)
NATIVE_NUM_CMP(le, <=)
NATIVE_NUM_CMP(ge, >=)
NATIVE_NUM_CMP(eq, ==)
NATIVE_NUM_CMP(ne, !=)

#define NATIVE_NUM_UNOP(name, expr)                             \
PPt(pp_num_##name, "(:num):num")                                \
{                                                               \
    dSP;                                                        \
    const NV value = RAW_NV(TOPs);                              \
    NV result;                                                  \
    expr;                                                       \
    NATIVE_SETn(result);                                        \
    RETURN;                                                     \
}

NATIVE_NUM_UNOP(negate, result = -value)
NATIVE_NUM_UNOP(sin,    result = Perl_sin(value))
NATIVE_NUM_UNOP(cos,    result = Perl_cos(value))
NATIVE_NUM_UNOP(exp,    result = Perl_exp(value))
/* the errors of pp_sin */
NATIVE_NUM_UNOP(log,
                if (UNLIKELY(value <= 0.0))
                    /* diag_listed_as: Can't take log of %g */
                    DIE(aTHX_ "Can't take log of %" NVgf, value);
                result = Perl_log(value))
NATIVE_NUM_UNOP(sqrt,
                if (UNLIKELY(value < 0.0))
                    /* diag_listed_as: Can't take sqrt of %g */
                    DIE(aTHX_ "Can't take sqrt of %" NVgf, value);
                result = Perl_sqrt(value))

#ifdef PERL_NATIVE_ARRAYS
/* the native arrays are not done yet, the ops are disabled */

#include "keywords.h"
#include "reentr.h"
#include "regcharclass.h"

/* same as pp_num_aelem_u and pp_str_aelem_u.
   without bounds check */
PPt(pp_int_aelem_u, "(:Array(:int),:int):int")
{
    dSP;
    SV *sv = AvARRAY((AV*)TOPs)[(IV)TOPm1s];
    sp--;
    TOPs = sv;
    RETURN;
}

/* same as pp_num_aelem and pp_str_aelem.
   with bounds check */
PPt(pp_int_aelem, "(:Array(:int),:int):int")
{
    dVAR; dSP;
    SV** svp = NULL;

    AV * const av = MUTABLE_AV(POPs);
    IV index = (IV)TOPm1s;
    if (index >= 0 && index < AvFILLp(av))
        svp = &AvARRAY(av)[index];
    else if (index < 0 && index > -AvFILLp(av) ) { /* @a[20] just declares the len not the size */
        svp = &AvARRAY(av)[AvFILL(av) + index];
    }

    if (UNLIKELY(!svp)) /* unassigned elem or fall through for > AvFILL */
        DIE(aTHX_ PL_no_aelem, index);

    TOPs = *svp;
    RETURN;
}

#endif /* PERL_NATIVE_ARRAYS */

/* No magic allowed, but with bounds check,
   negative i, lval, defer allowed */
PPt(pp_i_aelem, "(:Array(:Int),:Int):Int")
{
    dSP;
    SV** svp;
    SV* const elemsv = POPs;
    IV elem = SvIV(elemsv);
    AV *const av = MUTABLE_AV(POPs);
    const U32 lval = PL_op->op_flags & OPf_MOD || LVRET;
    const U32 defer = PL_op->op_private & OPpLVAL_DEFER;
    SV *sv;

    if (UNLIKELY(SvROK(elemsv) && ckWARN(WARN_MISC)))
	Perl_warner(aTHX_ packWARN(WARN_MISC),
		    "Use of reference \"%" SVf "\" as array index",
		    SVfARG(elemsv));
    if (UNLIKELY(SvTYPE(av) != SVt_PVAV))
	RETPUSHUNDEF;

    svp = av_fetch(av, elem, lval && !defer);
    if (lval) {
#ifdef PERL_MALLOC_WRAP
	 if (SvUOK(elemsv)) {
	      const UV uv = SvUV(elemsv);
	      elem = uv > IV_MAX ? IV_MAX : uv;
	 }
	 if (elem > 0) {
	      static const char oom_array_extend[] =
		"Out of memory during array extend"; /* Duplicated in av.c */
	      MEM_WRAP_CHECK_1(elem,SV*,oom_array_extend);
	 }
#endif
	if (!svp || !*svp) {
	    IV len;
	    if (!defer)
		DIE(aTHX_ PL_no_aelem, elem);
	    len = av_tindex(av);
	    mPUSHs(newSVavdefelem(av,
	    /* Resolve a negative index now, unless it points before the
	       beginning of the array, in which case record it for error
	       reporting in magic_setdefelem. */
		elem < 0 && len + elem >= 0 ? len + elem : elem,
		1));
	    RETURN;
	}
        if (PL_op->op_private & OPpDEREF) {
	    PUSHs(vivify_ref(*svp, PL_op->op_private & OPpDEREF));
	    RETURN;
	}
    }
    sv = (svp ? *svp : UNDEF);
    PUSHs(sv);
    RETURN;
}

/* pp_i_aelem_u, "(:Array(:Int),:Int):Int")
   same as pp_aelem_u */

/* n_aelem		num array element  ck_null	s2	A S */
/* same as pp_i_aelem */
/* this version below is different than i_aelem, for bounds checked indices already.
   no negative index, lvalue, no out of bounds, no defer
PPt(pp_n_aelem, "(:Array(:Num),:Int):Num")
{
    dSP;
    SV *sv = AvARRAY((AV*)TOPs)[SvIVX(TOPm1s)];
    sp--;
    TOPs = sv;
    RETURN;
}
*/
/* unboxed	num array element ck_null	s2	A I */
/* same as int_aelem
PPt(pp_num_aelem, "(:Array(:num),:int):num")
{
    dSP;
    SV *sv = AvARRAY((AV*)TOPs)[(IV)TOPm1s];
    sp--;
    TOPs = sv;
    RETURN;
}
*/
/* str array element  ck_null	s2	A S */
/* same as pp_i_aelem
PPt(pp_s_aelem, "(:Array(:Str),:Int):Str")
{
    dSP;
    SV *sv = AvARRAY((AV*)TOPs)[SvIVX(TOPm1s)];
    sp--;
    TOPs = sv;
    RETURN;
}
*/
/* unboxed	str array element ck_null	z2	A Z */
/* same as int_aelem
PPt(pp_str_aelem, "(:Array(:str),:int):str")
{
    dSP;
    SV *sv = AvARRAY((AV*)TOPs)[(IV)TOPm1s];
    sp--;
    TOPs = sv;
    RETURN;
}
*/

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
