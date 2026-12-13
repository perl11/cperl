#!./perl
# Check that the public headers are -Wconversion clean with gcc, so that
# XS modules can be compiled with -Wconversion -Wsign-conversion
# -Wfloat-conversion. [cperl #203]
# The C source below uses many common API macros, so that their expansions
# are checked too, not just the static inline functions.

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require "./test.pl";
}

use strict;
use Config;

skip_all("not with gcc") if !$Config{gccversion}
                            or $Config{gccversion} =~ /clang|Intel/i
                            or $Config{cc} =~ /clang|g\+\+|c\+\+/;
# older gcc's warn on compound assignments to narrow types (gcc PR 40752)
skip_all("gcc $Config{gccversion} too old")
    if $Config{gccversion} =~ /^(\d+)/ and $1 < 10;
skip_all("cross-compiling") if $Config{usecrosscompile};
skip_all("$^O") if $^O eq 'MSWin32' or $^O eq 'VMS';
skip_all("no config.h") unless -f '../config.h';

my $src = do { local $/; <DATA> };
my $file = tempfile() . ".c";
open my $fh, '>', $file or die "writing $file: $!";
print $fh $src;
close $fh;

my $warn = '-Wconversion -Wsign-conversion -Wfloat-conversion -Wsign-compare';
plan(2);
for my $def ('', '-DPERL_EXT') {
    my $cmd = "$Config{cc} $Config{ccflags} $def -I.. $warn -Werror -fsyntax-only $file 2>&1";
    my $out = `$cmd`;
    is($out, '', "headers are -Wconversion clean $def")
        or diag $cmd;
}
unlink $file;

__END__
#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

/* exercise common public API macros, so their expansions are checked too */
XS(XS_t_api);
XS(XS_t_api)
{
    dXSARGS;
    dXSTARG;
    SV *sv = ST(0);
    STRLEN len;
    const char *pv;
    char *buf;
    IV iv;
    UV uv;
    NV nv;
    AV *av;
    HV *hv;
    SV **svp;
    HE *he;
    U8 ubuf[UTF8_MAXBYTES + 1];
    U8 *e;
    STRLEN rlen;
    I32 klen;
    U32 hash;
    SSize_t top;
    MAGIC *mg;
    REGEXP *rx;

    if (items < 1)
        croak_xs_usage(cv, "sv");
    SvGETMAGIC(sv);
    iv = SvIV(sv);
    uv = SvUV(sv);
    nv = SvNV(sv);
    iv += SvIV_nomg(sv);
    uv += SvUV_nomg(sv);
    nv += SvNV_nomg(sv);
    pv = SvPV(sv, len);
    pv = SvPV_const(sv, len);
    pv = SvPV_nolen(sv);
    pv = SvPV_nomg(sv, len);
    pv = SvPVutf8(sv, len);
    pv = SvPVbyte(sv, len);
    pv = SvPV_nolen_const(sv);
    if (SvTRUE(sv) && SvOK(sv) && SvPOK(sv) && SvIOK(sv) && SvNOK(sv)
        && SvUTF8(sv) && SvIsUV(sv) && SvREADONLY(sv) && SvIsCOW(sv)
        && SvTAINTED(sv) && SvTEMP(sv) && SvPADTMP(sv) && SvMAGICAL(sv)
        && SvSMAGICAL(sv) && SvGMAGICAL(sv) && SvRMAGICAL(sv)
        && SvAMAGIC(sv) && SvOBJECT(sv) && SvWEAKREF(sv)
        && SvTRUE_nomg(sv) && SvNIOK(sv) && SvPOKp(sv) && SvIOKp(sv))
        warn("all %" UVuf " %" IVdf " %" NVgf " %s", uv, iv, nv, pv);
    if (SvROK(sv) && SvTYPE(SvRV(sv)) == SVt_PVAV) {
        av = (AV*)SvRV(sv);
        top = av_top_index(av);
        top += av_len(av);
        top += AvFILLp(av);
        top += AvFILL(av);
        
        svp = av_fetch(av, 0, 0);
        if (svp)
            av_store(av, 1, newSVsv(*svp));
        av_push(av, newSViv(top));
        av_unshift(av, 1);
        av_extend(av, 10);
        if (AvREAL(av) && AvREIFY(av) && AvARRAY(av))
            AvREAL_off(av);
        AvREIFY_on(av);
        AvREAL_only(av);
        AvREIFY_only(av);
        av_clear(av);
    }
    if (SvROK(sv) && SvTYPE(SvRV(sv)) == SVt_PVHV) {
        hv = (HV*)SvRV(sv);
        svp = hv_fetchs(hv, "key", 0);
        (void)hv_stores(hv, "key", newSVpvs("val"));
        svp = hv_fetch(hv, "k", 1, 0);
        (void)hv_store(hv, "k", 1, newSVuv(uv), 0);
        (void)hv_exists(hv, "k", 1);
        (void)hv_delete(hv, "k", 1, G_DISCARD);
        (void)hv_existss(hv, "k");
        (void)hv_deletes(hv, "k", G_DISCARD);
        (void)hv_iterinit(hv);
        while ((he = hv_iternext(hv))) {
            pv = HePV(he, len);
            pv = hv_iterkey(he, &klen);
            sv_setsv(TARG, HeVAL(he));
            hash = HeHASH(he);
            if (HeUTF8(he) && HeKLEN(he) > 0 && HeSVKEY(he))
                PERL_HASH(hash, pv, len);
        }
        if (HvNAME(hv) && HvNAMELEN(hv) && HvNAMEUTF8(hv)
            && HvSHAREKEYS(hv) && HvUSEDKEYS(hv) && HvTOTALKEYS(hv)
            && HvKEYS(hv) && HvMAX(hv) && HvAMAGIC(hv))
            HvSHAREKEYS_off(hv);
        HvAMAGIC_off(hv);
        HvAMAGIC_on(hv);
        HvSHAREKEYS_on(hv);
    }
    sv = sv_2mortal(newSViv(iv));
    sv = sv_2mortal(newSVuv(uv));
    sv = sv_2mortal(newSVnv(nv));
    sv = sv_2mortal(newSVpvn(pv, len));
    sv = sv_2mortal(newSVpvn_utf8(pv, len, 1));
    sv = sv_2mortal(newSVpvs("abc"));
    sv = sv_2mortal(newSVpvf("%" IVdf, iv));
    sv = sv_newmortal();
    sv_setiv(sv, iv);
    sv_setuv(sv, uv);
    sv_setnv(sv, nv);
    sv_setpvn(sv, pv, len);
    sv_setpvs(sv, "abc");
    sv_catpvn(sv, pv, len);
    sv_catpvs(sv, "def");
    sv_catpvf(sv, "%d", 1);
    sv_setiv_mg(sv, iv);
    SvSETMAGIC(sv);
    buf = SvGROW(sv, len + 10);
    buf[0] = 'a';
    SvCUR_set(sv, SvCUR(sv) - 1);
    len += SvLEN(sv);
    *SvEND(sv) = '\0';
    SvPOK_only(sv);
    SvPOK_only_UTF8(sv);
    SvUTF8_on(sv);
    SvUTF8_off(sv);
    SvIOK_only(sv);
    SvIOK_only_UV(sv);
    SvNOK_only(sv);
    SvIsUV_on(sv);
    SvIsUV_off(sv);
    SvOK_off(sv);
    SvREADONLY_on(sv);
    SvREADONLY_off(sv);
    SvTEMP_off(sv);
    SvPADTMP_off(sv);
    SvTAINTED_off(sv);
    SvTAINT(sv);
    SvIV_set(sv, iv);
    SvUV_set(sv, uv);
    SvNV_set(sv, nv);
    SvIV_please_nomg(sv);
    (void)SvPV_force(sv, len);
    (void)SvPVbyte_force(sv, len);
    (void)SvPVutf8_force(sv, len);
    (void)SvREFCNT_inc(sv);
    (void)SvREFCNT_inc_simple(sv);
    SvREFCNT_inc_void_NN(sv);
    SvREFCNT_dec(sv);
    SvREFCNT_dec_NN(sv);
    if (SvREFCNT(sv) > 1 && looks_like_number(sv))
        sv_setsv_mg(sv, &PL_sv_undef);
    if ((mg = mg_find(sv, PERL_MAGIC_ext)))
        mg->mg_len = (SSize_t)len;
    if ((rx = SvRX(sv)))
        pv = RX_PRECOMP(rx);
    (void)sv_bless(newRV_noinc(newSV(0)), gv_stashpvs("main", GV_ADD));
    if (sv_derived_from(sv, "main")) len++;
    (void)sv_isobject(sv);
    (void)sv_cmp(sv, sv);
    (void)sv_eq(sv, sv);

    /* utf8 */
    e = uvchr_to_utf8(ubuf, uv);
    *e = 0;
    uv = utf8_to_uvchr_buf(ubuf, e, &rlen);
    uv += UTF8SKIP(ubuf);
    uv += (UV)isUTF8_CHAR(ubuf, e);
    if (UTF8_IS_INVARIANT(ubuf[0]) && UVCHR_IS_INVARIANT(uv)
        && UTF8_IS_START(ubuf[0]) && UTF8_IS_CONTINUATION(ubuf[1])
        && is_utf8_string(ubuf, rlen) && is_utf8_invariant_string(ubuf, rlen)
        && UVCHR_SKIP(uv) && OFFUNISKIP(uv) && UTF8_IS_DOWNGRADEABLE_START(ubuf[0])
        && is_utf8_string_flags(ubuf, rlen, UTF8_DISALLOW_SURROGATE))
        uv = NATIVE_TO_UNI(uv) + UNI_TO_NATIVE(uv) + NATIVE_UTF8_TO_I8(ubuf[0])
           + I8_TO_NATIVE_UTF8(ubuf[0]);
    uv += (UV)isWORDCHAR_utf8_safe(ubuf, e) + (UV)isALPHA_utf8_safe(ubuf, e)
       + (UV)isSPACE_utf8_safe(ubuf, e) + (UV)isDIGIT_utf8_safe(ubuf, e);
    uv += toLOWER_utf8_safe(ubuf, e, ubuf, &rlen);
    uv += toUPPER_utf8_safe(ubuf, e, ubuf, &rlen);
    uv += toFOLD_utf8_safe(ubuf, e, ubuf, &rlen);
    uv += (UV)utf8_distance(e, ubuf);
    e = utf8_hop(e, -1);
    e = utf8_hop_safe(e, 1, ubuf, e);
    uv += (UV)(isDIGIT(*pv) + isALPHA(*pv) + isSPACE(*pv) + isWORDCHAR(*pv)
              + isUPPER(*pv) + isLOWER(*pv) + isXDIGIT(*pv) + isPRINT(*pv)
              + isALPHANUMERIC(*pv) + isIDFIRST(*pv) + isCNTRL(*pv)
              + isPUNCT(*pv) + isGRAPH(*pv) + isBLANK(*pv) + isASCII(*pv)
              + isOCTAL(*pv) + isPSXSPC(*pv));
    uv += (UV)(isDIGIT_L1(uv) + isALPHA_L1(uv) + isSPACE_L1(uv) + isWORDCHAR_L1(uv)
              + isDIGIT_uvchr(uv) + isALPHA_uvchr(uv) + isSPACE_uvchr(uv)
              + isWORDCHAR_uvchr(uv) + isIDFIRST_uvchr(uv) + isUPPER_uvchr(uv));
    uv += (UV)(toLOWER(*pv) + toUPPER(*pv) + toFOLD(*pv) + toLOWER_L1(*pv)
              + toUPPER_LC(*pv) + toLOWER_LC(*pv) + READ_XDIGIT(pv));
    uv += toLOWER_uvchr(uv, ubuf, &rlen) + toUPPER_uvchr(uv, ubuf, &rlen)
        + toFOLD_uvchr(uv, ubuf, &rlen) + toTITLE_uvchr(uv, ubuf, &rlen);
    uv += (UV)(isDIGIT_LC(*pv) + isALPHA_LC(*pv) + isSPACE_LC(*pv));
    uv += (UV)(isALPHA_LC_uvchr(uv) + isDIGIT_LC_uvchr(uv));

    /* memory */
    Newx(buf, 10, char);
    Newxz(buf, 10, char);
    Renew(buf, 20, char);
    Zero(buf, 20, char);
    Copy(pv, buf, 1, char);
    Move(buf, buf + 1, 1, char);
    Safefree(buf);
    buf = savepvn(pv, len);
    Safefree(buf);
    if (strEQ(pv, "a") && strnEQ(pv, "a", 1) && memEQs(pv, len, "ab")
        && strNE(pv, "b") && memEQ(pv, "a", 1))
        len++;

    /* stack */
    {
        dSP;
        ENTER;
        SAVETMPS;
        PUSHMARK(SP);
        EXTEND(SP, 2);
        PUSHs(sv);
        mPUSHi(iv);
        mXPUSHu(uv);
        mXPUSHn(nv);
        XPUSHs(sv);
        PUTBACK;
        (void)call_pv("main::f", G_SCALAR);
        SPAGAIN;
        iv = POPi;
        nv = POPn;
        uv = POPu;
        sv = POPs;
        PUTBACK;
        FREETMPS;
        LEAVE;
    }
    PERL_UNUSED_VAR(klen); PERL_UNUSED_VAR(hash);
    if (GIMME_V == G_ARRAY && CopLINE(PL_curcop) > 1 && CopFILE(PL_curcop))
        XSRETURN_EMPTY;
    XSprePUSH;
    PUSHi(iv);
    PUSHu(uv);
    PUSHn(nv);
    PUSHp(pv, len);
    ST(0) = sv_2mortal(newSViv(iv));
    XST_mIV(0, iv);
    XST_mUV(0, uv);
    XST_mPV(0, pv);
    XSRETURN_UV(uv);
}


/* more public API macros from cop.h, op.h, pad.h, regexp.h, mg.h, gv.h, cv.h,
   scope.h, pp.h, XSUB.h, perl.h */
XS(XS_t_api2);
XS(XS_t_api2)
{
    dXSARGS;
    dXSI32;
    dXSTARG;
    SV *sv = ST(0);
    SV *rv;
    STRLEN len;
    char *p;
    const char *cp;
    IV iv = 0;
    UV uv = 0;
    NV nv = 0.0;
    I32 i32;
    U32 u32;
    I16 i16;
    U16 u16;
    U8 u8;
    int i;
    long l;
    GV *gv;
    CV *c;
    AV *av;
    HV *hv;
    HE *he;
    OP *o;
    MAGIC *mg;
    REGEXP *rx;
    PADLIST *pl;
    PADNAMELIST *pnl;
    PADNAME *pn;
    COP *cop = PL_curcop;
    U8 ubuf[UTF8_MAXBYTES + 1];
    STRLEN rlen;
    void *ptr;

    PERL_UNUSED_VAR(ix);
    PERL_UNUSED_VAR(items);
    /* sv.h */
    p = SvPVX(sv);
    cp = SvPVX_const(sv);
    iv = SvIVX(sv);
    uv = SvUVX(sv);
    nv = SvNVX(sv);
    len = SvCUR(sv);
    SvLEN_set(sv, len + 1);
    SvCUR_set(sv, len);
    SvPVCLEAR(sv);
    SvPV_set(sv, p);
    if (SvIOK_UV(sv) || SvUOK(sv) || SvIOK_notUV(sv) || SvVOK(sv))
        SvNIOK_off(sv);
    SvPOK_off(sv);
    SvNOK_off(sv);
    SvIOK_off(sv);
    SvIOK_on(sv);
    SvNOK_on(sv);
    SvPOK_on(sv);
    SvIsUV_on(sv);
    rv = newRV_inc(sv);
    SvROK_off(rv);
    SvROK_on(rv);
    SvRV_set(rv, sv);
    (void)sv_setref_pv(rv, "main", (void*)p);
    (void)sv_setref_iv(rv, "main", iv);
    (void)sv_setref_nv(rv, "main", nv);
    SvSetSV(rv, sv);
    SvSetMagicSV(rv, sv);
    SvSetSV_nosteal(rv, sv);
    SvPV_shrink_to_cur(sv);
    SvPV_renew(sv, 20);
    SvPV_free(sv);
    SvOOK_off(sv);
    SvGROW(sv, 30);
    SvSTASH_set(sv, NULL);
    if (SvSTASH(sv) && SvTRUE_NN(sv) && SvTRUEx(sv) && SvIsCOW_shared_hash(sv)
        && SvTAINTED(sv) && SvVSTRING_mg(sv) && SvTIED_obj(sv, mg_find(sv, 'P')))
        len++;
    SvSHARE(sv);
    SvLOCK(sv);
    SvUNLOCK(sv);
    SvREFCNT_inc_simple_void(sv);
    sv_setpvf(sv, "%" UVuf "%" IVdf "%" NVgf, uv, iv, nv);
    iv = SvIVx(sv);
    uv = SvUVx(sv);
    nv = SvNVx(sv);
    cp = SvPVx(sv, len);
    cp = SvPVx_nolen(sv);
    cp = SvPVutf8_nolen(sv);
    cp = SvPVbyte_nolen(sv);
    cp = SvPVx_const(sv, len);
    SvIV_please(sv);
    SvUTF8_on(sv);
    sv_usepvn(sv, savepvn(cp, len), len);
    sv_usepvn_flags(sv, savepvn(cp, len), len, SV_SMAGIC);
    sv_catsv(sv, rv);
    sv_catsv_nomg(sv, rv);
    sv_catpvn_nomg(sv, cp, len);
    sv_setsv_nomg(sv, rv);
    sv_utf8_upgrade(sv);
    sv_utf8_upgrade_nomg(sv);
    (void)sv_utf8_downgrade(sv, TRUE);
    (void)sv_2bool(sv);
    (void)sv_2iv(sv);
    (void)sv_2uv(sv);
    (void)sv_2nv(sv);
    (void)sv_2pv_flags(sv, &len, SV_GMAGIC);
    (void)sv_len(sv);
    (void)sv_len_utf8(sv);
    sv_setpv_mg(sv, "x");
    sv_setpvn_mg(sv, "x", 1);
    sv_setsv_flags(sv, rv, SV_GMAGIC|SV_NOSTEAL);
    sv_copypv(sv, rv);
    SvREFCNT_dec(rv);


    /* gv.h, cv.h */
    gv = gv_fetchpvs("main::x", GV_ADD, SVt_PV);
    gv = gv_fetchpvn_flags("x", 1, GV_ADD|SVf_UTF8, SVt_PV);
    gv = gv_fetchpv("x", GV_ADD, SVt_PV);
    sv = GvSV(gv);
    sv = GvSVn(gv);
    av = GvAV(gv);
    av = GvAVn(gv);
    hv = GvHV(gv);
    hv = GvHVn(gv);
    c = GvCV(gv);
    cp = GvNAME(gv);
    len = (STRLEN)GvNAMELEN(gv);
    if (GvNAMEUTF8(gv) && GvSTASH(gv) && GvIMPORTED(gv) && GvMULTI(gv) && GvCVGEN(gv))
        GvMULTI_on(gv);
    c = get_cv("main::f", 0);
    c = get_cvs("main::f", 0);
    if (c && CvSTASH(c) && CvGV(c) && CvROOT(c) && CvSTART(c) && CvXSUB(c)
        && CvDEPTH(c) && CvPADLIST(c) && CvCONST(c) && CvISXSUB(c)
        && CvANON(c) && CvCLONE(c) && CvLVALUE(c) && CvMETHOD(c)
        && CvFILE(c) && CvOUTSIDE(c) && CvFLAGS(c) && CvPROTO(c)
        && CvPROTOLEN(c) && CvNAMED(c) && CvXSUBANY(c).any_i32)
        CvXSUBANY(c).any_i32 = 1;
    sv = get_sv("main::x", GV_ADD);
    av = get_av("main::x", GV_ADD);
    hv = get_hv("main::x", GV_ADD);
    hv = gv_stashpv("main", GV_ADD);
    hv = gv_stashpvn("main", 4, GV_ADD);
    hv = gv_stashsv(sv, 0);
    if ((cp = HvNAME_get(hv)) && HvNAMELEN_get(hv) && HvENAME(hv)
        && HvENAMELEN(hv) && HvENAMEUTF8(hv) && HvNAME_HEK(hv))
        len++;
    he = hv_fetch_ent(hv, sv, 0, 0);
    if (he) {
        cp = HeKEY(he);
        i32 = HeKLEN(he);
        sv = HeSVKEY_force(he);
        sv = HeVAL(he);
        u32 = HeHASH(he);
        sv = hv_iterkeysv(he);
        sv = hv_iterval(hv, he);
        cp = HePV(he, len);
        if (HeUTF8(he) && HeKLEN_UTF8(he) && HeSVKEY_set(he, sv))
            len++;
    }
    (void)hv_store_ent(hv, sv, newSV(0), 0);
    (void)hv_exists_ent(hv, sv, 0);
    (void)hv_delete_ent(hv, sv, G_DISCARD, 0);
    hv_ksplit(hv, 100);
    u32 = HvRITER(hv);
    he = HvEITER(hv);
    HvRITER_set(hv, u32);
    HvEITER_set(hv, he);
    u32 = (U32)HvFILL(hv);
    if (hv_iternext_flags(hv, 0)) len++;
    if (hv_iternextsv(hv, &p, &i32)) len++;
    hv_clear(hv);
    hv_undef(hv);
    av = newAV();
    av_fill(av, 10);
    iv = av_tindex(av);
    iv = AvMAX(av);
    av = av_make(1, &sv);
    av_undef(av);
    if (av_shift(av)) len++;
    (void)av_pop(av);
    if (av_exists(av, 1)) len++;
    (void)av_delete(av, 1, G_DISCARD);
    hv = newHV();

    /* op.h, cop.h */
    o = PL_op;
    if (OpHAS_SIBLING(o) && OpSIBLING(o) && o->op_type == OP_ENTERSUB
        && (o->op_flags & OPf_KIDS) && (o->op_private & OPpENTERSUB_AMPER)
        && OP_TYPE_IS(o, OP_NULL) && OP_TYPE_IS_OR_WAS(o, OP_LIST)
        && OP_CLASS(o) == OA_UNOP && OP_NAME(o) && OP_DESC(o)
        && cUNOPx(o)->op_first && cLISTOPx(o)->op_last && OpLASTSIB_set(o, NULL), 1)
        len++;
    i32 = (I32)CopLINE(cop);
    cp = CopFILE(cop);
    hv = CopSTASH(cop);
    cp = CopSTASHPV(cop);
    cp = CopLABEL(cop);
    sv = cop_hints_fetch_pvs(cop, "k", 0);
    hv = cop_hints_2hv(cop, 0);
    if (CopHINTS_get(cop) & HINT_INTEGER)
        len++;
    if (CxTYPE(&cxstack[cxstack_ix]) == CXt_SUB && CxHASARGS(&cxstack[cxstack_ix])
        && CxMULTICALL(&cxstack[cxstack_ix]) && CxREALEVAL(&cxstack[cxstack_ix])
        && CxFOREACH(&cxstack[cxstack_ix]) && CxLVAL(&cxstack[cxstack_ix]))
        len++;
    i = GIMME_V;
    u8 = (U8)GIMME_V;
    PERL_UNUSED_VAR(u8);

    /* pad.h */
    if ((c = get_cv("main::f", 0)) && (pl = CvPADLIST(c))) {
        pnl = PadlistNAMES(pl);
        i = (int)PadlistMAX(pl);
        if (PadnamelistMAX(pnl) >= 0 && (pn = PadnamelistARRAY(pnl)[0])) {
            cp = PadnamePV(pn);
            len = PadnameLEN(pn);
            if (PadnameUTF8(pn) && PadnameOUTER(pn) && PadnameIsSTATE(pn)
                && PadnameIsOUR(pn) && PadnameTYPE(pn) && PadnameOURSTASH(pn))
                len++;
            sv = PadARRAY(PadlistARRAY(pl)[1])[1];
        }
    }

    /* regexp.h */
    if ((rx = SvRX(sv))) {
        cp = RX_PRECOMP(rx);
        len = RX_PRELEN(rx);
        cp = RX_WRAPPED(rx);
        len = RX_WRAPLEN(rx);
        u32 = RX_EXTFLAGS(rx);
        u32 = RX_NPARENS(rx);
        u32 = RX_LASTPAREN(rx);
        iv = RX_OFFS(rx)[0].start;
        iv = RX_OFFS(rx)[0].end;
        iv = RX_MINLEN(rx);
        len = RX_GOFS(rx);
        cp = RX_SUBBEG(rx);
        iv = RX_SUBLEN(rx);
        iv = RX_SUBOFFSET(rx);
        if (RX_MATCH_TAINTED(rx) && RX_MATCH_UTF8(rx) && RX_MATCH_COPIED(rx)
            && RX_UTF8(rx) && RX_ISTAINTED(rx) && RX_REFCNT(rx))
            RX_MATCH_TAINTED_off(rx);
        RX_MATCH_UTF8_on(rx);
        RX_MATCH_UTF8_off(rx);
        RX_MATCH_TAINTED_on(rx);

        RX_TAINT_on(rx);
        (void)ReREFCNT_inc(rx);
        ReREFCNT_dec(rx);
        (void)re_intuit_string(rx);

        (void)pregexec(rx, p, p + len, p, 0, sv, 0);
    }

    /* mg.h */
    mg = sv_magicext(sv, NULL, PERL_MAGIC_ext, NULL, (const char*)p, (I32)len);
    if (mg && mg->mg_ptr && mg->mg_len && mg->mg_obj && mg->mg_virtual && mg->mg_flags
        && mg->mg_type && mg->mg_private && SvTIED_mg(sv, PERL_MAGIC_tied))
        mg->mg_flags |= MGf_REFCOUNTED;
    mg = mg_findext(sv, PERL_MAGIC_ext, NULL);
    (void)mg_get(sv);
    (void)mg_set(sv);
    (void)mg_size(sv);
    (void)sv_unmagic(sv, PERL_MAGIC_ext);
    (void)sv_unmagicext(sv, PERL_MAGIC_ext, NULL);
    SvGETMAGIC(sv);
    SvSETMAGIC(sv);

    /* scope.h */
    ENTER_with_name("t");
    SAVETMPS;
    SAVEINT(i);
    SAVEIV(iv);
    SAVEI32(i32);
    SAVEI16(i16);
    SAVEI8(u8);


    SAVESPTR(sv);
    SAVEPPTR(p);
    SAVEVPTR(ptr);
    SAVEGENERICSV(sv);
    SAVEFREESV(newSV(0));
    SAVEMORTALIZESV(newSV(0));
    SAVEFREEPV(savepv("x"));
    SAVESTACK_POS();
    SAVEHINTS();
    SAVECOMPPAD();
    SAVEDESTRUCTOR_X(NULL, NULL);
    SAVEINT(i);
    save_item(sv);
    (void)save_scalar(gv);
    (void)save_ary(gv);
    (void)save_hash(gv);
    save_hptr(&hv);
    save_aptr(&av);
    SAVECOPLINE(cop);
    FREETMPS;
    LEAVE_with_name("t");

    /* perl.h, handy.h */
    ptr = INT2PTR(void*, iv);
    iv = PTR2IV(ptr);
    uv = PTR2UV(ptr);
    nv = PTR2NV(ptr);
    l = (long)PTR2ul(ptr);
    ptr = NUM2PTR(void*, uv);
    iv = I_V(nv);
    uv = U_V(nv);
    i32 = I_32(nv);
    u32 = U_32(nv);
    if (Perl_isnan(nv) || Perl_isinf(nv) || Perl_isfinite(nv) || Perl_signbit(nv))
        nv = Perl_floor(nv) + Perl_ceil(nv) + Perl_fmod(nv, 2.0) + Perl_pow(nv, 2.0)
           + Perl_sqrt(nv) + Perl_log(nv) + Perl_exp(nv) + Perl_frexp(nv, &i)
           + Perl_ldexp(nv, i) + Perl_modf(nv, &nv) + Perl_atan2(nv, nv)
           + Perl_sin(nv) + Perl_cos(nv);
    nv = Atof(cp);
    uv = grok_hex(cp, &len, &i32, NULL);
    uv = grok_oct(cp, &len, &i32, NULL);
    uv = grok_bin(cp, &len, &i32, NULL);
    i = grok_number(cp, len, &uv);
    if (uv)
        len++;
    u16 = (U16)len;
    i16 = (I16)u16;
    Newxc(p, 10, char, char);
    StructCopy(&u8, &u8, U8);
    Safefree(p);
    p = savepvs("abc");
    Safefree(p);
    p = savesharedpv("abc");
    PerlMemShared_free(p);
    cp = STR_WITH_LEN("abc") ? "a" : "b";
    u8 = (U8)toCTRL('a');
    MEM_WRAP_CHECK(10, char);
    Poison(&u8, 1, U8);
    PoisonNew(&u8, 1, U8);
    if (memNE(cp, "a", 1) && strLT(cp, "b") && strLE(cp, "b") && strGT(cp, "b")
        && strGE(cp, "b") && strnNE(cp, "b", 1)
        && memCHRs("abc", 'a') && ninstr(cp, cp + 1, "a", "a" + 1))
        len++;
    u8 = (U8)UTF8_SAFE_SKIP(ubuf, ubuf + 4);
    u8 = (U8)UTF8_CHK_SKIP(ubuf);
    if (UTF8_IS_ABOVE_LATIN1(ubuf[0]))
        uv = EIGHT_BIT_UTF8_TO_NATIVE(ubuf[0], ubuf[1]);
    ubuf[0] = UTF8_TWO_BYTE_HI(uv);
    ubuf[1] = UTF8_TWO_BYTE_LO(uv);
    uv = valid_utf8_to_uvchr(ubuf, &rlen);
    (void)uvchr_to_utf8_flags(ubuf, uv, UNICODE_DISALLOW_SURROGATE);
    len = utf8_length(ubuf, ubuf + 4);
    if (is_utf8_char_buf(ubuf, ubuf + 4) && isUTF8_CHAR_flags(ubuf, ubuf + 4, 0)
        && is_utf8_valid_partial_char(ubuf, ubuf + 4) && UTF8_IS_SUPER(ubuf, ubuf + 4)
        && UTF8_IS_SURROGATE(ubuf, ubuf + 4) && UTF8_IS_NONCHAR(ubuf, ubuf + 4)
        && UNICODE_IS_SURROGATE(uv) && UNICODE_IS_NONCHAR(uv) && UNICODE_IS_SUPER(uv)
        && UTF8_IS_REPLACEMENT(ubuf, ubuf + 4) && is_ascii_string(ubuf, 4)
        && is_utf8_fixed_width_buf_flags(ubuf, 4, 0) && is_utf8_string_loc(ubuf, 4, NULL)
        && is_strict_utf8_string(ubuf, 4) && is_c9strict_utf8_string(ubuf, 4))
        len++;
    p = (char*)bytes_to_utf8(ubuf, &len);
    Safefree(p);
    (void)sv_utf8_decode(sv);
    (void)sv_utf8_encode(sv), 0;
    uv = utf8_to_uvchr_buf(ubuf, ubuf + 4, &rlen);
    uv = utf8n_to_uvchr(ubuf, 4, &rlen, 0);
    uv += to_uni_lower(uv, ubuf, &rlen);
    {
        dSP;
        dMULTICALL;
        U8 gimme = G_SCALAR;
        c = get_cv("main::f", 0);
        PUSH_MULTICALL(c);
        MULTICALL;
        POP_MULTICALL;

        EXTEND_MORTAL(2);
        MEXTEND(SP, 2);
        XPUSHi(iv);
        XPUSHu(uv);
        XPUSHn(nv);
        XPUSHp(cp, len);
        mPUSHp(cp, len);
        mXPUSHp(cp, len);
        mPUSHs(newSV(0));
        mXPUSHs(newSV(0));
        SETs(sv);
        SETi(iv);
        SETu(uv);
        SETn(nv);
        SETp(cp, len);
        sv = TOPs;
        iv = TOPi;
        uv = TOPu;
        nv = TOPn;
        l = POPl;
        l = (long)POPul;
        sv = POPs;
        p = POPp;
        cp = POPpx;
        p = POPpbytex;
        PUTBACK;
        iv = (IV)call_method("m", G_SCALAR);
        iv = (IV)call_sv(sv, G_VOID|G_DISCARD|G_EVAL);
        iv = (IV)eval_sv(sv, G_SCALAR);
        sv = eval_pv("1", TRUE);
        (void)SvTRUE(ERRSV);
    }
    if (u32 || i16 || l || ptr || rlen || i || iv || uv || nv > 0 || cp || p)
        XSRETURN_IV(iv);
    if (len)
        XSRETURN_NV(nv);
    if (!len)
        XSRETURN_PV("x");
    if (len > 2)
        XSRETURN_YES;
    if (len > 3)
        XSRETURN_NO;
    XSRETURN_UNDEF;
}

XS_EXTERNAL(boot_t);
XS_EXTERNAL(boot_t)
{
    dXSBOOTARGSXSAPIVERCHK;
    newXS("t::api", XS_t_api, __FILE__);
    Perl_xs_boot_epilog(aTHX_ ax);
}
