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
 *  The native unboxed types int, uint, num and str starting with lowercase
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
 *  A native str lexical is a string SV, and a raw str a plain string
 *  SV, see the str ops below.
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

/* str

   A raw native str is a plain string SV, POK without get magic: the
   lexical itself, a string constant or the TARG of the str op which
   created it, borrowed until the next run of that op. So a raw str is
   also its boxed value, OPpBOXRET only matters for the ops with
   another result type. A value of another type, written into a str
   lexical by other ops or the boxed value of an assignment, is
   stringified when it is read, with get magic, overloading and the
   uninitialized warning. The PV of a number is cached in it, as
   SvPV does. */

#define NATIVE_STR_OK(sv) ((SvFLAGS(sv) & (SVf_POK|SVs_GMG)) == SVf_POK)

static SV *
S_native_str_slow(pTHX_ SV *sv)
{
    SV *tmp;
    SvGETMAGIC(sv);
    if (SvOK(sv) && !SvROK(sv) && !SvGMAGICAL(sv) && !isGV_with_GP(sv)
        && SvTYPE(sv) < SVt_PVAV) {
        /* a number: cache its PV, as SvPV */
        (void)SvPV_nomg_nolen(sv);
        if (NATIVE_STR_OK(sv))
            return sv;
    }
    /* undef with the uninitialized warning, references, overloaded
       objects, globs and tied values: a new string. Only an object
       with a "" overload is a string. */
    if (SvROK(sv) && !SvSTRING_OVERLOAD(sv))
        Perl_ck_warner(aTHX_ packWARN(WARN_TYPES),
                       "Use of reference \"%" SVf "\" as native str",
                       SVfARG(sv));
    tmp = sv_newmortal();
    sv_copypv_nomg(tmp, sv);
    return tmp;
}

PERL_STATIC_INLINE SV *
S_native_str(pTHX_ SV *sv)
{
    return LIKELY(NATIVE_STR_OK(sv)) ? sv : S_native_str_slow(aTHX_ sv);
}

/* Only as rvalue, as int_padsv */
PPt(pp_str_padsv, "():str")
{
    dSP;
    XPUSHs(S_native_str(aTHX_ PAD_SVl(PL_op->op_targ)));
    RETURN;
}

/* $lexical = value: a raw str, or a boxed value which is stringified.
   The lexical keeps only the string, no cached number. */
PPt(pp_str_sassign, "(:str,:Scalar):str")
{
    dSP;
    SV * const targ = POPs;
    SV * const value = S_native_str(aTHX_ TOPs);
    if (LIKELY(value != targ)) {
        sv_setsv_flags(targ, value, SV_DO_COW_SVSETSV);
        if (UNLIKELY(SvFLAGS(targ) & (SVf_IOK|SVf_NOK|SVp_IOK|SVp_NOK)))
            SvPOK_only_UTF8(targ);
        SvSETMAGIC(targ);
    }
    SETs(targ);
    RETURN;
}

/* the number of characters, of bytes under use bytes */
PPt(pp_str_length, "(:str):int")
{
    dSP;
    SV * const sv = TOPs;
    NATIVE_SETi((IV)(DO_UTF8(sv) ? sv_len_utf8_nomg(sv) : SvCUR(sv)));
    RETURN;
}

PPt(pp_str_ord, "(:str):int")
{
    dSP;
    SV *sv = TOPs;
    STRLEN len = SvCUR(sv);
    const U8 *s = (const U8 *)SvPVX_const(sv);
    if (UNLIKELY(IN_ENCODING) && !DO_UTF8(sv)) {
        SV * const tmpsv = sv_2mortal(newSVsv(sv));
        s = (U8*)sv_recode_to_utf8(tmpsv, _get_encoding());
        len = UTF8SKIP(s);
        sv = tmpsv;
    }
    NATIVE_SETi(DO_UTF8(sv)
                ? (len ? (IV)utf8n_to_uvchr(s, len, 0, UTF8_ALLOW_ANYUV) : 0)
                : (IV)*s);
    RETURN;
}

/* eq and ne: memEQ of the same representation, else sv_eq_flags, which
   upgrades the bytes, besides under use bytes. */
PERL_STATIC_INLINE bool
S_native_str_eq(pTHX_ SV *left, SV *right)
{
    if (LIKELY(!((SvFLAGS(left) ^ SvFLAGS(right)) & SVf_UTF8))) {
        const STRLEN len = SvCUR(left);
        return len == SvCUR(right)
            && memEQ(SvPVX_const(left), SvPVX_const(right), len);
    }
    return cBOOL(sv_eq_flags(left, right, 0));
}

/* -1, 0 or 1. UTF-8 sorts as its code points. */
PERL_STATIC_INLINE int
S_native_str_cmp(pTHX_ SV *left, SV *right)
{
#ifdef USE_LOCALE_COLLATE
    if (UNLIKELY(IN_LC_RUNTIME(LC_COLLATE)))
        return sv_cmp_locale_flags(left, right, 0);
#endif
    if (LIKELY(!((SvFLAGS(left) ^ SvFLAGS(right)) & SVf_UTF8))) {
        const STRLEN llen = SvCUR(left);
        const STRLEN rlen = SvCUR(right);
        const int r = memcmp(SvPVX_const(left), SvPVX_const(right),
                             llen < rlen ? llen : rlen);
        return r ? (r < 0 ? -1 : 1) : llen < rlen ? -1 : llen > rlen;
    }
    return sv_cmp_flags(left, right, 0);
}

PPt(pp_str_eq, "(:str,:str):int")
{
    dSP;
    SV * const right = POPs;
    SV * const left = TOPs;
    NATIVE_SETbool(S_native_str_eq(aTHX_ left, right));
    RETURN;
}

PPt(pp_str_ne, "(:str,:str):int")
{
    dSP;
    SV * const right = POPs;
    SV * const left = TOPs;
    NATIVE_SETbool(!S_native_str_eq(aTHX_ left, right));
    RETURN;
}

#define NATIVE_STR_CMP(name, op)                                \
PPt(pp_str_##name, "(:str,:str):int")                           \
{                                                               \
    dSP;                                                        \
    SV * const right = POPs;                                    \
    SV * const left = TOPs;                                     \
    NATIVE_SETbool(S_native_str_cmp(aTHX_ left, right) op 0);   \
    RETURN;                                                     \
}

NATIVE_STR_CMP(lt, <)
NATIVE_STR_CMP(gt, >)
NATIVE_STR_CMP(le, <=)
NATIVE_STR_CMP(ge, >=)

PPt(pp_str_cmp, "(:str,:str):int")
{
    dSP;
    SV * const right = POPs;
    SV * const left = TOPs;
    NATIVE_SETi(S_native_str_cmp(aTHX_ left, right));
    RETURN;
}

/* rvalue substr(str, int[, int]) into the TARG. Outside of the string
   it warns and returns undef boxed, and an empty string raw. */
PPt(pp_str_substr, "(:str,:int,:int):str")
{
    dSP; dTARGET;
    IV len_iv = 0;
    bool len_is_uv = FALSE;
    IV pos_iv;
    SV *sv;
    const char *tmps;
    STRLEN curlen, utf8_curlen = 0, pos, len, byte_pos, byte_len;

    if ((PL_op->op_private & OPpARG2_MASK) > 2) {
        len_iv = RAW_IV(POPs);
        /* an explicit 0 */
        len_is_uv = !len_iv;
    }
    pos_iv = RAW_IV(POPs);
    sv = TOPs;
    tmps = SvPVX_const(sv);
    curlen = SvCUR(sv);
    if (DO_UTF8(sv)) {
        utf8_curlen = sv_or_pv_len_utf8(sv, tmps, curlen);
        if (utf8_curlen == curlen)
            utf8_curlen = 0;
        else
            curlen = utf8_curlen;
    }
    if (UNLIKELY(!translate_substr_offsets(curlen, pos_iv, FALSE, len_iv,
                                           len_is_uv, &pos, &len))) {
        Perl_ck_warner(aTHX_ packWARN(WARN_SUBSTR), "substr outside of string");
        if (PL_op->op_private & OPpBOXRET) {
            SETs(UNDEF);
            RETURN;
        }
        pos = len = 0;
        tmps = "";
        utf8_curlen = 0;
    }
    byte_len = len;
    byte_pos = utf8_curlen ? sv_or_pv_pos_u2b(sv, tmps, pos, &byte_len) : pos;
    SvUTF8_off(TARG);
    sv_setpvn(TARG, tmps + byte_pos, byte_len);
#ifdef USE_LOCALE_COLLATE
    sv_unmagic(TARG, PERL_MAGIC_collxfrm);
#endif
    if (utf8_curlen)
        SvUTF8_on(TARG);
    /* clears the utf8 length cache */
    SvSETMAGIC(TARG);
    SETs(TARG);
    RETURN;
}

/* index and rindex of two raw strs, with a native int position. As
   pp_index, without the magic and overloading. */
PPt(pp_str_index, "(:str,:str,:int):int")
{
    dSP;
    SV *big, *little, *temp = NULL;
    STRLEN biglen, llen;
    SSize_t offset = 0;
    SSize_t retval;
    const char *big_p, *little_p;
    bool big_utf8, little_utf8;
    const bool is_index = PL_op->op_type == OP_STR_INDEX;
    const bool threeargs = (PL_op->op_private & OPpARG2_MASK) > 2;

    if (threeargs)
        offset = RAW_IV(POPs);
    little = POPs;
    big = TOPs;
    big_p = SvPVX_const(big);
    biglen = SvCUR(big);
    little_p = SvPVX_const(little);
    llen = SvCUR(little);

    big_utf8 = DO_UTF8(big);
    little_utf8 = DO_UTF8(little);
    if (UNLIKELY(big_utf8 ^ little_utf8)) {
        /* One needs to be upgraded, as in pp_index */
        if (little_utf8 && !IN_ENCODING) {
            char * const pv = (char*)bytes_from_utf8((U8 *)little_p, &llen,
                                                     &little_utf8);
            if (little_utf8) {
                retval = -1;
                goto push_result;
            }
            little = temp = newSV(0);
            sv_usepvn(temp, pv, llen);
            little_p = SvPVX(little);
        } else {
            temp = little_utf8
                ? newSVpvn(big_p, biglen) : newSVpvn(little_p, llen);
            if (IN_ENCODING)
                sv_recode_to_utf8(temp, _get_encoding());
            else
                sv_utf8_upgrade(temp);
            if (little_utf8) {
                big = temp;
                big_utf8 = TRUE;
                big_p = SvPV_const(big, biglen);
            } else {
                little = temp;
                little_p = SvPV_const(little, llen);
            }
        }
    }
    if (!threeargs)
        offset = is_index ? 0 : biglen;
    else {
        if (big_utf8 && offset > 0)
            offset = sv_pos_u2b_flags(big, offset, 0, SV_CONST_RETURN);
        if (!is_index)
            offset += llen;
    }
    if (offset < 0)
        offset = 0;
    else if (offset > (SSize_t)biglen)
        offset = biglen;
    if (!(little_p = is_index
          ? fbm_instr((unsigned char*)big_p + offset,
                      (unsigned char*)big_p + biglen, little, 0)
          : rninstr(big_p,  big_p  + offset,
                    little_p, little_p + llen)))
        retval = -1;
    else {
        retval = little_p - big_p;
        if (retval > 1 && big_utf8)
            retval = sv_pos_b2u_flags(big, retval, SV_CONST_RETURN);
    }
    SvREFCNT_dec(temp);

  push_result:
    NATIVE_SETi(retval);
    RETURN;
}

/* Native arrays, my int @a. The AV holds the raw values, see av.h.
   The AV is pushed by padav, the index is a native int. The AV is
   checked for the native type, a lexical array may be replaced by a
   plain one, as with \my int @a = \@b. Then the av_ API is used. */

/* A missing element is undef boxed, and 0 raw, as an undef value
   converted to a native value. */
#define NATIVE_NONELEM(RAWx) STMT_START {                       \
        if (PL_op->op_private & OPpBOXRET)                      \
            SETs(UNDEF);                                        \
        else {                                                  \
            if (ckWARN(WARN_UNINITIALIZED))                     \
                report_uninit(NULL);                            \
            SETs(RAWx(0));                                      \
        }                                                       \
        RETURN;                                                 \
    } STMT_END

#define NATIVE_AELEM(name, sig, flag, T, ARR, SETx, RAWx, SVx, check) \
PPt(pp_##name, sig)                                             \
{                                                               \
    dSP;                                                        \
    IV ix = RAW_IV(POPs);                                       \
    AV * const av = MUTABLE_AV(TOPs);                           \
    if (LIKELY(AvNATIVE(av) == flag)) {                         \
        if (check) {                                            \
            if (ix < 0)                                         \
                ix += AvFILLp(av) + 1;                          \
            if (UNLIKELY((UV)ix >= (UV)(AvFILLp(av) + 1)))      \
                NATIVE_NONELEM(RAWx);                           \
        }                                                       \
        {                                                       \
            const T value = ARR(av)[ix];                        \
            SETx(value);                                        \
        }                                                       \
        RETURN;                                                 \
    }                                                           \
    {                                                           \
        SV ** const svp = av_fetch(av, ix, 0);                  \
        if (svp && *svp) {                                      \
            const T value = SVx(*svp);                          \
            SETx(value);                                        \
            RETURN;                                             \
        }                                                       \
    }                                                           \
    NATIVE_NONELEM(RAWx);                                       \
}

NATIVE_AELEM(int_aelem, "(:Array(:int),:int):int", SVpav_NATIVE_INT, IV,
             AvIVARRAY, NATIVE_SETi, RAWi, SvIV, 1)
NATIVE_AELEM(uint_aelem, "(:Array(:uint),:int):uint", SVpav_NATIVE_UINT, UV,
             AvUVARRAY, NATIVE_SETu, RAWu, SvUV, 1)
NATIVE_AELEM(num_aelem, "(:Array(:num),:int):num", SVpav_NATIVE_NUM, NV,
             AvNVARRAY, NATIVE_SETn, RAWn, SvNV, 1)
/* shaped arrays with an index checked at compile-time */
NATIVE_AELEM(int_aelem_u, "(:Array(:int),:int):int", SVpav_NATIVE_INT, IV,
             AvIVARRAY, NATIVE_SETi, RAWi, SvIV, 0)
NATIVE_AELEM(uint_aelem_u, "(:Array(:uint),:int):uint", SVpav_NATIVE_UINT, UV,
             AvUVARRAY, NATIVE_SETu, RAWu, SvUV, 0)
NATIVE_AELEM(num_aelem_u, "(:Array(:num),:int):num", SVpav_NATIVE_NUM, NV,
             AvNVARRAY, NATIVE_SETn, RAWn, SvNV, 0)

/* $a[i] = value: the native value, the AV and the native int index.
   Pushes the value. */
#define NATIVE_AELEMSTORE(name, sig, flag, T, ARR, SETx, RAWX, NEWSVx)   \
PPt(pp_##name, sig)                                             \
{                                                               \
    dSP;                                                        \
    IV ix = RAW_IV(POPs);                                       \
    AV * const av = MUTABLE_AV(POPs);                           \
    const T value = RAWX(TOPs);                                 \
    if (LIKELY(AvNATIVE(av) == flag && !SvREADONLY(av))) {      \
        if (ix < 0)                                             \
            ix += AvFILLp(av) + 1;                              \
        if (LIKELY((UV)ix < (UV)(AvFILLp(av) + 1)))             \
            ARR(av)[ix] = value;                                \
        else if (ix == AvFILLp(av) + 1 && ix <= AvMAX(av)) {    \
            /* append, shaped arrays are always full */         \
            ARR(av)[ix] = value;                                \
            AvFILLp(av) = ix;                                   \
        }                                                       \
        else                                                    \
            *(T *)av_native_slot(av, ix) = value;               \
    }                                                           \
    else {                                                      \
        /* readonly, or a replaced plain array */               \
        SV * const sv = sv_2mortal(NEWSVx(value));              \
        SV ** const svp = av_fetch(av, ix, 1);                  \
        if (!svp || !*svp)                                      \
            DIE(aTHX_ PL_no_aelem, (int)ix);                    \
        sv_setsv_mg(*svp, sv);                                  \
    }                                                           \
    SETx(value);                                                \
    RETURN;                                                     \
}

NATIVE_AELEMSTORE(int_aelemstore, "(:int,:Array(:int),:int):int",
                  SVpav_NATIVE_INT, IV, AvIVARRAY, NATIVE_SETi, RAW_IV, newSViv)
NATIVE_AELEMSTORE(uint_aelemstore, "(:uint,:Array(:uint),:int):uint",
                  SVpav_NATIVE_UINT, UV, AvUVARRAY, NATIVE_SETu, RAW_UV, newSVuv)
NATIVE_AELEMSTORE(num_aelemstore, "(:num,:Array(:num),:int):num",
                  SVpav_NATIVE_NUM, NV, AvNVARRAY, NATIVE_SETn, RAW_NV, newSVnv)

/* scalar(@a) of a lexical array, the targ, for a native op */
PPt(pp_int_alen, "():int")
{
    dSP;
    AV * const av = MUTABLE_AV(PAD_SVl(PL_op->op_targ));
    XPUSHs(RAWi((LIKELY(AvNATIVE(av) || !SvRMAGICAL(av))
                 ? AvFILLp(av) : mg_size(MUTABLE_SV(av))) + 1));
    RETURN;
}

/* $#a of a lexical array, for a native op */
PPt(pp_int_alast, "(:Array):int")
{
    dSP;
    AV * const av = MUTABLE_AV(TOPs);
    SETs(RAWi(LIKELY(AvNATIVE(av) || !SvRMAGICAL(av))
              ? AvFILLp(av) : mg_size(MUTABLE_SV(av))));
    RETURN;
}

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

    svp = av_fetch(av, elem, NATIVE_FETCH_LVAL(av, elem, lval, defer));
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
