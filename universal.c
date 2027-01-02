/*    universal.c
 *
 *    Copyright (C) 1996, 1997, 1998, 1999, 2000, 2001, 2002, 2003, 2004,
 *    2005, 2006, 2007, 2008 by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/*
 * '"The roots of those mountains must be roots indeed; there must be
 *   great secrets buried there which have not been discovered since the
 *   beginning."'                   --Gandalf, relating Gollum's history
 *
 *     [p.54 of _The Lord of the Rings_, I/ii: "The Shadow of the Past"]
 */

/* This file contains the code that implements the functions in Perl's
 * UNIVERSAL package, such as UNIVERSAL->can().
 *
 * It is also used to store XS functions that need to be present in
 * miniperl for a lack of a better place to put them. It might be
 * clever to move them to separate XS files which would then be pulled
 * in by some to-be-written build process.
 */

#include "EXTERN.h"
#define PERL_IN_UNIVERSAL_C
#include "perl.h"

#if defined(USE_PERLIO)
#include "perliol.h" /* For the PERLIO_F_XXX */
#endif

/*
 * Contributed by Graham Barr  <Graham.Barr@tiuk.ti.com>
 * The main guts of traverse_isa was actually copied from gv_fetchmeth
 */

#define PERL_ARGS_ASSERT_ISA_LOOKUP \
    assert(stash); \
    assert(namesv || name)


STATIC bool
S_isa_lookup(pTHX_ HV *stash, SV *namesv, const char * name, STRLEN len, U32 flags)
{
    const struct mro_meta *const meta = HvMROMETA(stash);
    HV *isa = meta->isa;
    const HV *our_stash;

    PERL_ARGS_ASSERT_ISA_LOOKUP;

    if (!isa) {
	(void)mro_get_linear_isa(stash);
	isa = meta->isa;
    }

    if (hv_common(isa, namesv, name, len, ( flags & SVf_UTF8 ? HVhek_UTF8 : 0),
		  HV_FETCH_ISEXISTS, NULL, 0)) {
	/* Direct name lookup worked.  */
	return TRUE;
    }

    /* A stash/class can go by many names (ie. User == main::User), so 
       we use the HvENAME in the stash itself, which is canonical, falling
       back to HvNAME if necessary.  */
    our_stash = gv_stashsvpvn_cached(namesv, name, len, flags);

    if (our_stash) {
	HEK *canon_name = HvENAME_HEK(our_stash);
	if (!canon_name) canon_name = HvNAME_HEK(our_stash);
	assert(canon_name);
	if (hv_common(isa, NULL, HEK_KEY(canon_name), HEK_LEN(canon_name),
		      HEK_FLAGS(canon_name),
		      HV_FETCH_ISEXISTS, NULL, HEK_HASH(canon_name))) {
	    return TRUE;
	}
    }

    return FALSE;
}

#define PERL_ARGS_ASSERT_SV_DERIVED_FROM_SVPVN \
    assert(sv); \
    assert(namesv || name)

STATIC bool
S_sv_derived_from_svpvn(pTHX_ SV *sv, SV *namesv, const char * name, const STRLEN len, U32 flags)
{
    HV* stash;

    PERL_ARGS_ASSERT_SV_DERIVED_FROM_SVPVN;
    SvGETMAGIC(sv);

    if (SvROK(sv)) {
        const char *type;
        sv = SvRV(sv);
        type = sv_reftype(sv,0);
        if (type) {
            if (namesv)
                name = SvPV_nolen(namesv);
            if (strEQ(name, type))
                return TRUE;
        }
        if (!SvOBJECT(sv))
            return FALSE;
        stash = SvSTASH(sv);
    }
    else {
        stash = gv_stashsv(sv, 0);
    }

    if (stash && isa_lookup(stash, namesv, name, len, flags))
        return TRUE;

    stash = gv_stashpvs("UNIVERSAL", 0);
    return stash && isa_lookup(stash, namesv, name, len, flags);
}

/*
=head1 SV Manipulation Functions

=for apidoc sv_derived_from_pvn

Returns a boolean indicating whether the SV is derived from the specified class
I<at the C level>.  To check derivation at the Perl level, call C<isa()> as a
normal Perl method.

Currently, the only significant value for C<flags> is SVf_UTF8.

=cut

=for apidoc sv_derived_from_sv

Exactly like L</sv_derived_from_pvn>, but takes the name string in the form
of an SV instead of a string/length pair. This is the advised form.

=cut

*/

bool
Perl_sv_derived_from_sv(pTHX_ SV *sv, SV *namesv, U32 flags)
{
    PERL_ARGS_ASSERT_SV_DERIVED_FROM_SV;
    return sv_derived_from_svpvn(sv, namesv, NULL, 0, flags);
}

/*
=for apidoc sv_derived_from

Exactly like L</sv_derived_from_pv>, but doesn't take a C<flags> parameter.

=cut
*/

bool
Perl_sv_derived_from(pTHX_ SV *sv, const char *const name)
{
    PERL_ARGS_ASSERT_SV_DERIVED_FROM;
    return sv_derived_from_svpvn(sv, NULL, name, strlen(name), 0);
}

/*
=for apidoc sv_derived_from_pv

Exactly like L</sv_derived_from_pvn>, but takes a nul-terminated string 
instead of a string/length pair.

=cut
*/


bool
Perl_sv_derived_from_pv(pTHX_ SV *sv, const char *const name, U32 flags)
{
    PERL_ARGS_ASSERT_SV_DERIVED_FROM_PV;
    return sv_derived_from_svpvn(sv, NULL, name, strlen(name), flags);
}

bool
Perl_sv_derived_from_pvn(pTHX_ SV *sv, const char *const name, const STRLEN len, U32 flags)
{
    PERL_ARGS_ASSERT_SV_DERIVED_FROM_PVN;
    return sv_derived_from_svpvn(sv, NULL, name, len, flags);
}

/*
=for apidoc sv_isa_sv

Returns a boolean indicating whether the SV is an object reference and is
derived from the specified class, respecting any C<isa()> method overloading
it may have. Returns false if C<sv> is not a reference to an object, or is
not derived from the specified class.

This is the function used to implement the behaviour of the C<isa> operator.

Does not invoke magic on C<sv>.

Not to be confused with the older C<sv_isa> function, which does not use an
overloaded C<isa()> method, nor will check subclassing.

=cut

*/

bool
Perl_sv_isa_sv(pTHX_ SV *sv, SV *namesv)
{
    GV *isagv;

    PERL_ARGS_ASSERT_SV_ISA_SV;

    if(!SvROK(sv) || !SvOBJECT(SvRV(sv)))
        return FALSE;

    /* This abuse of gv_fetchmeth_pv() with level = 1 skips the UNIVERSAL
     * lookup
     * TODO: Consider if we want a NOUNIVERSAL flag for requesting this in a
     * more obvious way
     */
    isagv = gv_fetchmeth_pvn(SvSTASH(SvRV(sv)), "isa", 3, 1, 0);
    if(isagv) {
        dSP;
        CV *isacv = isGV(isagv) ? GvCV(isagv) : (CV *)isagv;
        SV *retsv;
        bool ret;

        PUTBACK;

        ENTER;
        SAVETMPS;

        EXTEND(SP, 2);
        PUSHMARK(SP);
        PUSHs(sv);
        PUSHs(namesv);
        PUTBACK;

        call_sv((SV *)isacv, G_SCALAR);

        SPAGAIN;
        retsv = POPs;
        ret = SvTRUE(retsv);
        PUTBACK;

        FREETMPS;
        LEAVE;

        return ret;
    }

    /* TODO: Support namesv being an HV ref to the stash directly? */

    return sv_derived_from_sv(sv, namesv, 0);
}

/*
=for apidoc sv_does_sv

Returns a boolean indicating whether the SV performs a specific, named role.
The SV can be a Perl object or the name of a Perl class.

=cut
*/

#include "XSUB.h"

bool
Perl_sv_does_sv(pTHX_ SV *sv, SV *namesv, U32 flags)
{
    SV *classname;
    bool does_it;
    SV *methodname;
    dSP;

    PERL_ARGS_ASSERT_SV_DOES_SV;
    PERL_UNUSED_ARG(flags);

    ENTER;
    SAVETMPS;

    SvGETMAGIC(sv);

    if (!SvOK(sv) || !(SvROK(sv) || (SvPOK(sv) && SvCUR(sv)))) {
	LEAVE;
	return FALSE;
    }

    if (SvROK(sv) && SvOBJECT(SvRV(sv))) {
	classname = sv_ref(NULL,SvRV(sv),TRUE);
    } else {
	classname = sv;
    }

    if (sv_eq(classname, namesv)) {
	LEAVE;
	return TRUE;
    }

    PUSHMARK(SP);
    EXTEND(SP, 2);
    PUSHs(sv);
    PUSHs(namesv);
    PUTBACK;

    /* create a PV with value "isa", but with a special address
     * so that perl knows we're really doing "DOES" instead */
    methodname = newSV_type(SVt_PV);
    SvLEN_set(methodname, 0);
    SvCUR_set(methodname, strlen(PL_isa_DOES));
    SvPVX(methodname) = (char *)PL_isa_DOES; /* discard 'const' qualifier */
    SvPOK_on(methodname);
    sv_2mortal(methodname);
    call_sv(methodname, G_SCALAR | G_METHOD);
    SPAGAIN;

    does_it = SvTRUE_NN( TOPs );
    /* or a role of the class or of its parent classes */
    if (!does_it && SvPOK(namesv)) {
        const HV * const role = gv_stashsv(namesv, 0);
        if (role && SvOOK(role) && HvROLE(role)) {
            const HV * const stash = SvROK(sv) && SvOBJECT(SvRV(sv))
                ? SvSTASH(SvRV(sv)) : gv_stashsv(classname, 0);
            does_it = stash && class_does_role(stash, role);
        }
    }
    FREETMPS;
    LEAVE;

    return does_it;
}

/*
=for apidoc sv_does

Like L</sv_does_pv>, but doesn't take a C<flags> parameter.

=cut
*/

bool
Perl_sv_does(pTHX_ SV *sv, const char *const name)
{
    PERL_ARGS_ASSERT_SV_DOES;
    return sv_does_sv(sv, newSVpvn_flags(name, strlen(name), SVs_TEMP), 0);
}

/*
=for apidoc sv_does_pv

Like L</sv_does_sv>, but takes a nul-terminated string instead of an SV.

=cut
*/


bool
Perl_sv_does_pv(pTHX_ SV *sv, const char *const name, U32 flags)
{
    PERL_ARGS_ASSERT_SV_DOES_PV;
    return sv_does_sv(sv, newSVpvn_flags(name, strlen(name), SVs_TEMP | flags), flags);
}

/*
=for apidoc sv_does_pvn

Like L</sv_does_sv>, but takes a string/length pair instead of an SV.

=cut
*/

bool
Perl_sv_does_pvn(pTHX_ SV *sv, const char *const name, const STRLEN len, U32 flags)
{
    PERL_ARGS_ASSERT_SV_DOES_PVN;

    return sv_does_sv(sv, newSVpvn_flags(name, len, flags | SVs_TEMP), flags);
}

/*
=for apidoc croak_xs_usage

A specialised variant of C<croak()> for emitting the usage message for xsubs

    croak_xs_usage(cv, "eee_yow");

works out the package name and subroutine name from C<cv>, and then calls
C<croak()>.  Hence if C<cv> is C<&ouch::awk>, it would call C<croak> as:

 Perl_croak(aTHX_ "Usage: %" SVf "::%" SVf "(%s)", "ouch" "awk",
                                                     "eee_yow");

=cut
*/

void
Perl_croak_xs_usage(const CV *const cv, const char *const params)
{
    /* Avoid CvGV as it requires aTHX.  */
    const GV *gv = CvNAMED(cv) ? NULL : SvANY(cv)->xcv_gv_u.xcv_gv;

    PERL_ARGS_ASSERT_CROAK_XS_USAGE;

    if (gv) got_gv: {
	const HV *const stash = GvSTASH(gv);

	if (HvNAME_get(stash))
	    /* diag_listed_as: SKIPME */
	    Perl_croak_nocontext("Usage: %" HEKf "::%" HEKf "(%s)",
                                HEKfARG(HvNAME_HEK(stash)),
                                HEKfARG(GvNAME_HEK(gv)),
                                params);
	else
	    /* diag_listed_as: SKIPME */
	    Perl_croak_nocontext("Usage: %" HEKf "(%s)",
                                HEKfARG(GvNAME_HEK(gv)), params);
    } else {
        dTHX;
        if ((gv = CvGV(cv))) goto got_gv;

	/* Pants. I don't think that it should be possible to get here. */
	/* diag_listed_as: SKIPME */
	Perl_croak(aTHX_ "Usage: CODE(0x%" UVxf ")(%s)", PTR2UV(cv), params);
    }
}

XS(XS_UNIVERSAL_isa); /* prototype to pass -Wmissing-prototypes */
XS(XS_UNIVERSAL_isa)
{
    dXSARGS;

    if (items != 2)
	croak_xs_usage(cv, "reference, kind");
    else {
	SV * const sv = ST(0);

	SvGETMAGIC(sv);

	if (!SvOK(sv) || !(SvROK(sv) || (SvPOK(sv) && SvCUR(sv))))
	    XSRETURN_UNDEF;

	ST(0) = boolSV(sv_derived_from_sv(sv, ST(1), 0));
	XSRETURN(1);
    }
}

XS(XS_UNIVERSAL_can); /* prototype to pass -Wmissing-prototypes */
XS(XS_UNIVERSAL_can)
{
    dXSARGS;
    SV   *sv;
    SV   *rv;
    HV   *pkg = NULL;
    GV   *iogv;

    if (items != 2)
	croak_xs_usage(cv, "object-ref, method");

    sv = ST(0);

    SvGETMAGIC(sv);

    /* Reject undef and empty string.  Note that the string form takes
       precedence here over the numeric form, as (!1)->foo treats the
       invocant as the empty string, though it is a dualvar. */
    if (!SvOK(sv) || (SvPOK(sv) && !SvCUR(sv)))
	XSRETURN_UNDEF;

    rv = UNDEF;

    if (SvROK(sv)) {
        sv = MUTABLE_SV(SvRV(sv));
        if (SvOBJECT(sv))
            pkg = SvSTASH(sv);
        else if (isGV_with_GP(sv) && GvIO(sv))
	    pkg = SvSTASH(GvIO(sv));
    }
    else if (isGV_with_GP(sv) && GvIO(sv))
        pkg = SvSTASH(GvIO(sv));
    /* A cached package name is no filehandle, as in S_opmethod_stash.
       The lookup by sv calls get magic. */
    else if (!SvGMAGICAL(sv) && (pkg = gv_stashsv(sv, GV_CACHE_ONLY)))
        NOOP;
    else if ((iogv = gv_fetchsv_nomg(sv, 0, SVt_PVIO)) && GvIO(iogv))
        pkg = SvSTASH(GvIO(iogv));
    else {
        pkg = gv_stashsv(sv, 0);
        if (!pkg)
            pkg = gv_stashpvs("UNIVERSAL", 0);
    }

    if (pkg) {
	GV * const gv = gv_fetchmethod_sv_flags(pkg, ST(1), 0);
        if (gv && isGV(gv))
	    rv = sv_2mortal(newRV(MUTABLE_SV(GvCV(gv))));
    }

    ST(0) = rv;
    XSRETURN(1);
}

XS(XS_UNIVERSAL_DOES); /* prototype to pass -Wmissing-prototypes */
XS(XS_UNIVERSAL_DOES)
{
    dXSARGS;
    PERL_UNUSED_ARG(cv);

    if (items != 2)
	Perl_croak(aTHX_ "Usage: invocant->DOES(kind)");
    else {
	SV * const sv = ST(0);
	if (sv_does_sv( sv, ST(1), 0 ))
	    XSRETURN_YES;

	XSRETURN_NO;
    }
}

XS(XS_utf8_is_utf8); /* prototype to pass -Wmissing-prototypes */
XS(XS_utf8_is_utf8)
{
     dXSARGS;
     if (items != 1)
	 croak_xs_usage(cv, "sv");
     else {
	SV * const sv = ST(0);
	SvGETMAGIC(sv);
	    if (SvUTF8(sv))
		XSRETURN_YES;
	    else
		XSRETURN_NO;
     }
     XSRETURN_EMPTY;
}

XS(XS_utf8_valid); /* prototype to pass -Wmissing-prototypes */
XS(XS_utf8_valid)
{
     dXSARGS;
     if (items != 1)
	 croak_xs_usage(cv, "sv");
    else {
	SV * const sv = ST(0);
	STRLEN len;
	const char * const s = SvPV_const(sv,len);
	if (!SvUTF8(sv) || is_utf8_string((const U8*)s,len))
	    XSRETURN_YES;
	else
	    XSRETURN_NO;
    }
     XSRETURN_EMPTY;
}

XS(XS_utf8_encode); /* prototype to pass -Wmissing-prototypes */
XS(XS_utf8_encode)
{
    dXSARGS;
    if (items != 1)
	croak_xs_usage(cv, "sv");
    sv_utf8_encode(ST(0));
    SvSETMAGIC(ST(0));
    XSRETURN_EMPTY;
}

XS(XS_utf8_decode); /* prototype to pass -Wmissing-prototypes */
XS(XS_utf8_decode)
{
    dXSARGS;
    if (items != 1)
	croak_xs_usage(cv, "sv");
    else {
	SV * const sv = ST(0);
	bool RETVAL;
	SvPV_force_nolen(sv);
	RETVAL = sv_utf8_decode(sv);
	SvSETMAGIC(sv);
	ST(0) = boolSV(RETVAL);
    }
    XSRETURN(1);
}

XS(XS_utf8_upgrade); /* prototype to pass -Wmissing-prototypes */
XS(XS_utf8_upgrade)
{
    dXSARGS;
    if (items != 1)
	croak_xs_usage(cv, "sv");
    else {
	SV * const sv = ST(0);
	STRLEN	RETVAL;
	dXSTARG;

	RETVAL = sv_utf8_upgrade(sv);
	XSprePUSH; PUSHi((IV)RETVAL);
    }
    XSRETURN(1);
}

XS(XS_utf8_downgrade); /* prototype to pass -Wmissing-prototypes */
XS(XS_utf8_downgrade)
{
    dXSARGS;
    if (items < 1 || items > 2)
	croak_xs_usage(cv, "sv, failok=0");
    else {
	SV * const sv0 = ST(0);
	SV * const sv1 = ST(1);
        const bool failok = (items < 2) ? 0 : SvTRUE_NN(sv1) ? 1 : 0;
        const bool RETVAL = sv_utf8_downgrade(sv0, failok);

	ST(0) = boolSV(RETVAL);
    }
    XSRETURN(1);
}

XS(XS_utf8_native_to_unicode); /* prototype to pass -Wmissing-prototypes */
XS(XS_utf8_native_to_unicode)
{
 dXSARGS;
 const UV uv = SvUV(ST(0));

 if (items > 1)
     croak_xs_usage(cv, "sv");

 ST(0) = sv_2mortal(newSVuv(NATIVE_TO_UNI(uv)));
 XSRETURN(1);
}

XS(XS_utf8_unicode_to_native); /* prototype to pass -Wmissing-prototypes */
XS(XS_utf8_unicode_to_native)
{
 dXSARGS;
 const UV uv = SvUV(ST(0));

 if (items > 1)
     croak_xs_usage(cv, "sv");

 ST(0) = sv_2mortal(newSVuv(UNI_TO_NATIVE(uv)));
 XSRETURN(1);
}

XS(XS_Internals_SvREADONLY); /* prototype to pass -Wmissing-prototypes */
XS(XS_Internals_SvREADONLY)	/* This is dangerous stuff. */
{
    dXSARGS;
    SV * const svz = ST(0);
    SV * sv;

    /* [perl #77776] - called as &foo() not foo() */
    if (!SvROK(svz))
        croak_xs_usage(cv, "SCALAR[, ON]");

    sv = SvRV(svz);

    if (items == 1) {
	 if (SvREADONLY(sv))
	     XSRETURN_YES;
	 else
	     XSRETURN_NO;
    }
    else if (items == 2) {
        SV *sv1 = ST(1);
	if (SvTRUE_NN(sv1)) {
	    SvFLAGS(sv) |= SVf_READONLY;
	    XSRETURN_YES;
	}
	else {
	    /* I hope you really know what you are doing. */
#ifdef USE_CPERL
            dVAR;
            /*static GV* S_main_stash = gv_fetchpvs("main::", GV_NOTQUAL, SVt_PVHV); */
            /* fail on some protected values: yes, no, undef, ... */
            if (   sv == PLACEHOLDER
                || sv == UNDEF
                || sv == SV_YES
                || sv == SV_NO
              /*|| sv == (SV*)S_main_stash*/
                || sv == (SV*)&PL_defstash) /* only %main:: or also *main:: ? */
                croak_no_modify_sv(sv);
#endif
	    SvFLAGS(sv) &=~ SVf_READONLY;
	    XSRETURN_NO;
	}
    }
    XSRETURN_UNDEF; /* Can't happen. */
}

/* The names of the errors of the named parameters: the first 5,
   quoted */
static void
S_signamed_error_name(pTHX_ SV **namesp, UV *np, SV *name)
{
    if (!*namesp)
        *namesp = newSVpvs_flags("", SVs_TEMP);
    if (++(*np) <= 5) {
        if (*np > 1)
            sv_catpvs(*namesp, ", ");
        Perl_sv_catpvf(aTHX_ *namesp, "'%" SVf "'", SVfARG(name));
    }
}

/* Dies in the context of the caller of the sub with the signature */
static void
S_signamed_croak(pTHX_ const bool missing, SV *names, const UV n)
{
    const PERL_CONTEXT * const cx = caller_cx(0, NULL);
    SV * const subname = cx && CxTYPE(cx) == CXt_SUB && cx->blk_sub.cv
        ? cv_name(cx->blk_sub.cv, NULL, 0)
        : newSVpvs_flags("__ANON__", SVs_TEMP);
    if (n > 5)
        sv_catpvs(names, ", ...");
    if (cx)
        PL_curcop = cx->blk_oldcop;
    if (missing)
        /* diag_listed_as: Missing required named parameter '%s' to subroutine '%s' */
        Perl_croak(aTHX_ "Missing required named parameter%s %" SVf
                   " to subroutine '%" SVf "'",
                   n > 1 ? "s" : "", SVfARG(names), SVfARG(subname));
    /* diag_listed_as: Unrecognized named parameter '%s' to subroutine '%s' */
    Perl_croak(aTHX_ "Unrecognized named parameter%s %" SVf
               " to subroutine '%" SVf "'",
               n > 1 ? "s" : "", SVfARG(names), SVfARG(subname));
}

/* Internals::signamed(\@pairs, KIND, \%rest, REQUIRED, NAME, \$var, ...)
   The named parameters of a signature, called by the ops of
   sig_named_ops() in toke.c, as in pp_multiparam of perl5 5.44:
   assigns the values of the name/value pairs to the variables of their
   names, the last one of a name. A name without a variable is an error
   (KIND 0), stays in @pairs, the slurpy array (1), goes to %rest (2),
   or is ignored (3, 4). REQUIRED are the bits of the variables without
   a default value. Returns the bits of the passed variables. */
XS(XS_Internals_signamed); /* prototype to pass -Wmissing-prototypes */
XS(XS_Internals_signamed)
{
    dXSARGS;
    AV *pairs, *keep = NULL;
    HV *rest = NULL;
    IV kind;
    UV required, passed = 0, nerr = 0;
    SV *errnames = NULL;
    SSize_t i, n;
    const I32 nvars = (items - 4) / 2;
    I32 k;

    if (items < 4 || (items % 2) || !SvROK(ST(0))
        || SvTYPE(SvRV(ST(0))) != SVt_PVAV)
        croak_xs_usage(cv, "\\@pairs, kind, \\%rest, required, "
                           "name, \\$var, ...");
    pairs = MUTABLE_AV(SvRV(ST(0)));
    kind = SvIV(ST(1));
    if (SvROK(ST(2)) && SvTYPE(SvRV(ST(2))) == SVt_PVHV)
        rest = MUTABLE_HV(SvRV(ST(2)));
    required = SvUV(ST(3));
    n = AvFILL(pairs) + 1;

    if ((n % 2) && kind != 1 && kind != 3) {
        const PERL_CONTEXT * const cx = caller_cx(0, NULL);
        const CV * const sub = cx && CxTYPE(cx) == CXt_SUB
            ? cx->blk_sub.cv : NULL;
        if (cx)
            PL_curcop = cx->blk_oldcop;
        /* diag_listed_as: Odd name/value argument for subroutine */
        Perl_croak(aTHX_ "Odd name/value argument for %s%s%s %" SVf,
                   CvDESC3(sub ? sub : cv),
                   SVfARG(cv_name((CV*)(sub ? sub : cv), NULL,
                                  CV_NAME_NOMAIN)));
    }
    if (kind == 1)
        keep = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    for (i = 0; i < n; i += 2) {
        SV ** const namep = av_fetch(pairs, i, FALSE);
        SV ** const valp = i + 1 < n ? av_fetch(pairs, i + 1, FALSE) : NULL;
        SV * const name = namep ? *namep : UNDEF;
        for (k = 0; k < nvars; k++) {
            if (sv_eq(name, ST(4 + 2 * k)))
                break;
        }
        if (k < nvars) {
            SV * const ref = ST(5 + 2 * k);
            if (SvROK(ref))
                sv_setsv_mg(SvRV(ref), valp ? *valp : UNDEF);
            passed |= (UV)1 << k;
        }
        else if (kind == 1) {
            av_push(keep, SvREFCNT_inc_simple_NN(name));
            if (valp)
                av_push(keep, SvREFCNT_inc_simple_NN(*valp));
        }
        else if (kind == 2 && rest)
            (void)hv_store_ent(rest, name, newSVsv(valp ? *valp : UNDEF), 0);
        else if (kind == 0)
            S_signamed_error_name(aTHX_ &errnames, &nerr, name);
    }
    if (nerr)
        S_signamed_croak(aTHX_ FALSE, errnames, nerr);
    for (k = 0; k < nvars; k++) {
        if ((required & ~passed) & ((UV)1 << k))
            S_signamed_error_name(aTHX_ &errnames, &nerr, ST(4 + 2 * k));
    }
    if (nerr)
        S_signamed_croak(aTHX_ TRUE, errnames, nerr);
    av_clear(pairs);
    if (keep) {
        const SSize_t nkeep = AvFILLp(keep) + 1;
        av_extend(pairs, nkeep);
        for (i = 0; i < nkeep; i++)
            av_push(pairs, SvREFCNT_inc_simple_NN(AvARRAY(keep)[i]));
    }
    XSRETURN_UV(passed);
}

XS(XS_Internals_HvCLASS); /* prototype to pass -Wmissing-prototypes */
XS(XS_Internals_HvCLASS)	/* Needed for base to fake cperl classes */
{
    dXSARGS;
    SV * const svz = ST(0);
    SV * stash;

    if (!SvROK(svz))
        croak_xs_usage(cv, "STASH[, ON] (RV)");
    else
        stash = SvRV(svz);
    if (SvPOK(stash)) {
        stash = (SV*)gv_stashsv(stash, SvUTF8(stash));
        if (!stash)
            Perl_croak(aTHX_ "Internals::HvCLASS: Unknown classname %s",
                       SvPVX(SvRV(svz)));
    }
    if (SvTYPE(stash) != SVt_PVHV)
        croak_xs_usage(cv, "STASH[, ON] (HV)");

    if (items == 1) {
	 if (HvCLASS(stash))
	     XSRETURN_YES;
	 else
	     XSRETURN_NO;
    }
    else if (items == 2) {
	if (SvTRUE(ST(1))) {
            if (!HvCLASS(stash)) {
                /* make it an almost closed class.
                   prefer damians' perl5i policy over larry's use oo :closed,
                   which is still not here. */
                GV* isa;
                SV *name = newSVpvn_flags(HvNAME(stash), HvNAMELEN(stash),
                               SVs_TEMP | (HvNAMEUTF8(stash) ? SVf_UTF8 : 0));
                sv_catpvs(name, "::ISA");
                isa = gv_fetchsv(name, GV_ADD, SVt_PVAV);
                HvCLASS_on(stash);
                SvREADONLY_on(GvAVn(isa));
                XSRETURN_YES;
            }
	}
	else {
            croak_xs_usage(cv, "STASH[, ON]");
	}
    }
    XSRETURN_UNDEF; /* Can't happen. */
}

XS(XS_constant__make_const); /* prototype to pass -Wmissing-prototypes */
XS(XS_constant__make_const)	/* This is dangerous stuff. */
{
    dXSARGS;
    SV * const svz = ST(0);
    SV * sv;

    /* [perl #77776] - called as &foo() not foo() */
    if (!SvROK(svz) || items != 1)
        croak_xs_usage(cv, "SCALAR");

    sv = SvRV(svz);

    SvREADONLY_on(sv);
    if (SvTYPE(sv) == SVt_PVAV && AvFILLp(sv) != -1 && !AvNATIVE(sv)) {
	/* for constant.pm; nobody else should be calling this
	   on arrays anyway. */
	SV **svp;
	for (svp = AvARRAY(sv) + AvFILLp(sv)
	   ; svp >= AvARRAY(sv)
	   ; --svp)
	    if (*svp) SvPADTMP_on(*svp);
    }
    XSRETURN(0);
}

XS(XS_Internals_SvREFCNT); /* prototype to pass -Wmissing-prototypes */
XS(XS_Internals_SvREFCNT)	/* This is dangerous stuff. */
{
    dXSARGS;
    SV * const svz = ST(0);
    SV * sv;
    U32 refcnt;

    /* [perl #77776] - called as &foo() not foo() */
    if ((items != 1 && items != 2) || !SvROK(svz))
        croak_xs_usage(cv, "SCALAR[, REFCOUNT]");

    sv = SvRV(svz);

         /* I hope you really know what you are doing. */
    /* idea is for SvREFCNT(sv) to be accessed only once */
    refcnt = items == 2 ?
                /* we free one ref on exit */
                (SvREFCNT(sv) = SvUV(ST(1)) + 1)
                : SvREFCNT(sv);
    XSRETURN_UV(refcnt - 1); /* Minus the ref created for us. */        

}

XS(XS_Internals_hv_clear_placehold); /* prototype to pass -Wmissing-prototypes */
XS(XS_Internals_hv_clear_placehold)
{
    dXSARGS;

    if (items != 1 || !SvROK(ST(0)))
	croak_xs_usage(cv, "hv");
    else {
	HV * const hv = MUTABLE_HV(SvRV(ST(0)));
	hv_clear_placeholders(hv);
	XSRETURN(0);
    }
}

XS(XS_PerlIO_get_layers); /* prototype to pass -Wmissing-prototypes */
XS(XS_PerlIO_get_layers)
{
    dXSARGS;
    if (items < 1 || items % 2 == 0)
	croak_xs_usage(cv, "filehandle[,args]");
#if defined(USE_PERLIO)
    {
	SV *	sv;
	GV *	gv;
	IO *	io;
	bool	input = TRUE;
	bool	detailed = FALSE;

	if (items > 1) {
	     SV * const *svp;
	     for (svp = MARK + 2; svp <= SP; svp += 2) {
		  SV * const * const varp = svp;
		  SV * const * const valp = svp + 1;
		  STRLEN klen;
		  const char * const key = SvPV_const(*varp, klen);

		  switch (*key) {
		  case 'i':
                       if (memEQs(key, klen, "input")) {
			    input = SvTRUE(*valp);
			    break;
		       }
		       goto fail;
		  case 'o': 
                       if (memEQs(key, klen, "output")) {
			    input = !SvTRUE(*valp);
			    break;
		       }
		       goto fail;
		  case 'd':
                       if (memEQs(key, klen, "details")) {
			    detailed = SvTRUE(*valp);
			    break;
		       }
		       goto fail;
		  default:
		  fail:
		       Perl_croak(aTHX_
				  "get_layers: unknown argument '%s'",
				  key);
		  }
	     }

	     SP -= (items - 1);
	}

	sv = POPs;
	gv = MAYBE_DEREF_GV(sv);

	if (!gv && !SvROK(sv))
	    gv = gv_fetchsv_nomg(sv, 0, SVt_PVIO);

	if (gv && (io = GvIO(gv))) {
	     AV* const av = PerlIO_get_layers(aTHX_ input ?
					IoIFP(io) : IoOFP(io));
	     SSize_t i;
	     const SSize_t last = av_tindex(av);
	     SSize_t nitem = 0;
	     
	     for (i = last; i >= 0; i -= 3) {
		  SV * const * const namsvp = av_fetch(av, i - 2, FALSE);
		  SV * const * const argsvp = av_fetch(av, i - 1, FALSE);
		  SV * const * const flgsvp = av_fetch(av, i,     FALSE);

		  const bool namok = namsvp && *namsvp && SvPOK(*namsvp);
		  const bool argok = argsvp && *argsvp && SvPOK(*argsvp);
		  const bool flgok = flgsvp && *flgsvp && SvIOK(*flgsvp);

		  EXTEND(SP, 3); /* Three is the max in all branches: better check just once */
		  if (detailed) {
		      /* Indents of 5? Yuck.  */
		      /* We know that PerlIO_get_layers creates a new SV for
			 the name and flags, so we can just take a reference
			 and "steal" it when we free the AV below.  */
		       PUSHs(namok
			      ? sv_2mortal(SvREFCNT_inc_simple_NN(*namsvp))
			      : UNDEF);
		       PUSHs(argok
			      ? newSVpvn_flags(SvPVX_const(*argsvp),
					       SvCUR(*argsvp),
					       (SvUTF8(*argsvp) ? SVf_UTF8 : 0)
					       | SVs_TEMP)
			      : UNDEF);
		       PUSHs(flgok
			      ? sv_2mortal(SvREFCNT_inc_simple_NN(*flgsvp))
			      : UNDEF);
		       nitem += 3;
		  }
		  else {
		       if (namok && argok)
			    PUSHs(sv_2mortal(Perl_newSVpvf(aTHX_ "%" SVf "(%" SVf ")",
						 SVfARG(*namsvp),
						 SVfARG(*argsvp))));
		       else if (namok)
			    PUSHs(sv_2mortal(SvREFCNT_inc_simple_NN(*namsvp)));
		       else
			    PUSHs(UNDEF);
		       nitem++;
		       if (flgok) {
			    const IV flags = SvIVX(*flgsvp);

			    if (flags & PERLIO_F_UTF8) {
				 PUSHs(newSVpvs_flags("utf8", SVs_TEMP));
				 nitem++;
			    }
		       }
		  }
	     }

	     SvREFCNT_dec(av);

	     XSRETURN(nitem);
	}
    }
#endif

    XSRETURN(0);
}

XS(XS_re_is_regexp); /* prototype to pass -Wmissing-prototypes */
XS(XS_re_is_regexp)
{
    dXSARGS;

    if (items != 1)
	croak_xs_usage(cv, "sv");

    if (SvRXOK(ST(0))) {
        XSRETURN_YES;
    } else {
        XSRETURN_NO;
    }
}

XS(XS_re_regnames_count); /* prototype to pass -Wmissing-prototypes */
XS(XS_re_regnames_count)
{
    REGEXP *rx = PL_curpm ? PM_GETRE(PL_curpm) : NULL;
    SV * ret;
    dXSARGS;

    if (items != 0)
	croak_xs_usage(cv, "");

    if (!rx)
        XSRETURN_UNDEF;

    ret = CALLREG_NAMED_BUFF_COUNT(rx);

    SPAGAIN;
    PUSHs(ret ? sv_2mortal(ret) : UNDEF);
    XSRETURN(1);
}

XS(XS_re_regname); /* prototype to pass -Wmissing-prototypes */
XS(XS_re_regname)
{
    dXSARGS;
    REGEXP * rx;
    U32 flags;
    SV * ret;

    if (items < 1 || items > 2)
	croak_xs_usage(cv, "name[, all ]");

    SP -= items;
    PUTBACK;

    rx = PL_curpm ? PM_GETRE(PL_curpm) : NULL;

    if (!rx)
        XSRETURN_UNDEF;

    if (items == 2 && SvTRUE_NN(ST(1))) {
        flags = RXapif_ALL;
    } else {
        flags = RXapif_ONE;
    }
    ret = CALLREG_NAMED_BUFF_FETCH(rx, ST(0), (flags | RXapif_REGNAME));

    SPAGAIN;
    PUSHs(ret ? sv_2mortal(ret) : UNDEF);
    XSRETURN(1);
}


XS(XS_re_regnames); /* prototype to pass -Wmissing-prototypes */
XS(XS_re_regnames)
{
    dXSARGS;
    REGEXP * rx;
    U32 flags;
    SV *ret;
    AV *av;
    SSize_t length;
    SSize_t i;
    SV **entry;

    if (items > 1)
	croak_xs_usage(cv, "[all]");

    rx = PL_curpm ? PM_GETRE(PL_curpm) : NULL;

    if (!rx)
        XSRETURN_UNDEF;

    if (items == 1 && SvTRUE_NN(ST(0))) {
        flags = RXapif_ALL;
    } else {
        flags = RXapif_ONE;
    }

    SP -= items;
    PUTBACK;

    ret = CALLREG_NAMED_BUFF_ALL(rx, (flags | RXapif_REGNAMES));

    SPAGAIN;

    if (!ret)
        XSRETURN_UNDEF;

    av = MUTABLE_AV(SvRV(ret));
    length = av_tindex(av);

    EXTEND(SP, length+1); /* better extend stack just once */
    for (i = 0; i <= length; i++) {
        entry = av_fetch(av, i, FALSE);
        
        if (!entry)
            Perl_croak(aTHX_ "NULL array element in re::regnames()");

        mPUSHs(SvREFCNT_inc_simple_NN(*entry));
    }

    SvREFCNT_dec(ret);

    PUTBACK;
    return;
}

XS(XS_re_regexp_pattern); /* prototype to pass -Wmissing-prototypes */
XS(XS_re_regexp_pattern)
{
    dXSARGS;
    REGEXP *re;
    U8 const gimme = GIMME_V;

    EXTEND(SP, 2);
    SP -= items;
    if (items != 1)
	croak_xs_usage(cv, "sv");

    /*
       Checks if a reference is a regex or not. If the parameter is
       not a ref, or is not the result of a qr// then returns false
       in scalar context and an empty list in list context.
       Otherwise in list context it returns the pattern and the
       modifiers, in scalar context it returns the pattern just as it
       would if the qr// was stringified normally, regardless as
       to the class of the variable and any stringification overloads
       on the object.
    */

    if ((re = SvRX(ST(0)))) /* assign deliberate */
    {
        /* Houston, we have a regex! */
        SV *pattern;

        if ( gimme == G_ARRAY ) {
	    STRLEN left = 0;
	    char reflags[sizeof(INT_PAT_MODS) + MAX_CHARSET_NAME_LENGTH];
            const char *fptr;
            char ch;
            U16 match_flags;

            /*
               we are in list context so stringify
               the modifiers that apply. We ignore "negative
               modifiers" in this scenario, and the default character set
            */

	    if (get_regex_charset(RX_EXTFLAGS(re)) != REGEX_DEPENDS_CHARSET) {
		STRLEN len;
		const char* const name = get_regex_charset_name(RX_EXTFLAGS(re),
								&len);
		Copy(name, reflags + left, len, char);
		left += len;
	    }
            fptr = INT_PAT_MODS;
            match_flags = (U16)((RX_EXTFLAGS(re) & RXf_PMf_COMPILETIME)
                                    >> RXf_PMf_STD_PMMOD_SHIFT);

            while((ch = *fptr++)) {
                if(match_flags & 1) {
                    reflags[left++] = ch;
                }
                match_flags >>= 1;
            }

            pattern = newSVpvn_flags(RX_PRECOMP(re),RX_PRELEN(re),
				     (RX_UTF8(re) ? SVf_UTF8 : 0) | SVs_TEMP);

            /* return the pattern and the modifiers */
            PUSHs(pattern);
            PUSHs(newSVpvn_flags(reflags, left, SVs_TEMP));
            XSRETURN(2);
        } else {
            /* Scalar, so use the string that Perl would return */
            /* return the pattern in (?msixn:..) format */
#if PERL_VERSION >= 11
            pattern = sv_2mortal(newSVsv(MUTABLE_SV(re)));
#else
            pattern = newSVpvn_flags(RX_WRAPPED(re), RX_WRAPLEN(re),
				     (RX_UTF8(re) ? SVf_UTF8 : 0) | SVs_TEMP);
#endif
            PUSHs(pattern);
            XSRETURN(1);
        }
    } else {
        /* It ain't a regexp folks */
        if ( gimme == G_ARRAY ) {
            /* return the empty list */
            XSRETURN_EMPTY;
        } else {
            /* Because of the (?:..) wrapping involved in a
               stringified pattern it is impossible to get a
               result for a real regexp that would evaluate to
               false. Therefore we can return PL_sv_no to signify
               that the object is not a regex, this means that one
               can say

                 if (regex($might_be_a_regex) eq '(?:foo)') { }

               and not worry about undefined values.
            */
            XSRETURN_NO;
        }
    }
    NOT_REACHED; /* NOTREACHED */
}

/* TODO: put these into oo.c */
/* Copies over has field :const.
   Allows new [array] being assigned to an @array,
   and {href} being assigned to an %hash.
 */

/* A new copy of a field value: scalar, array or hash */
static SV *
S_field_copy(pTHX_ SV *sv)
{
    if (SvTYPE(sv) == SVt_PVAV)
        return AvFILL((AV*)sv) < 0
            ? MUTABLE_SV(newAV())
            : MUTABLE_SV(av_make(AvFILL((AV*)sv)+1, AvARRAY((AV*)sv)));
    if (SvTYPE(sv) == SVt_PVHV)
        return MUTABLE_SV(newHVhv((HV*)sv));
    return newSVsv(sv);
}

/* The value of a perl5 field of the object self from its initializer:
   a new scalar, array or hash. */
static SV *
S_field_init(pTHX_ SV *self, CV *init, const char sigil)
{
    dSP;
    SV *val;
    I32 count;

    ENTER;
    SAVETMPS;
    PUSHMARK(SP);
    XPUSHs(self);
    PUTBACK;
    count = call_sv(MUTABLE_SV(init), sigil == '$' ? G_SCALAR : G_ARRAY);
    SPAGAIN;
    if (sigil == '$') {
        val = newSVsv(count ? TOPs : &PL_sv_undef);
    }
    else if (sigil == '@') {
        AV * const av = newAV();
        SV **svp = SP - count + 1;
        if (count)
            av_extend(av, count - 1);
        for (; svp <= SP; svp++)
            av_push(av, newSVsv(*svp));
        val = MUTABLE_SV(av);
    }
    else {
        HV * const hv = newHV();
        SV **svp = SP - count + 1;
        if (count % 2) {
            /* at the line of the initializer, with its warnings */
            const COP * const cop = PL_curcop;
            const OP *o = CvSTART(init);
            while (o && o->op_type != OP_NEXTSTATE && o->op_type != OP_DBSTATE)
                o = o->op_next;
            if (o)
                PL_curcop = (const COP*)o;
            Perl_ck_warner(aTHX_ packWARN(WARN_MISC),
                "Odd number of elements in hash field initialization");
            PL_curcop = cop;
        }
        for (; svp <= SP; svp += 2)
            (void)hv_store_ent(hv, *svp,
                      newSVsv(svp < SP ? svp[1] : &PL_sv_undef), 0);
        val = MUTABLE_SV(hv);
    }
    SP -= count;
    PUTBACK;
    FREETMPS;
    LEAVE;
    return val;
}

/* The constructor of all classes, inherited from Mu.

   The has fields are initialized from the positional args, else with a
   copy of their default value.

   A perl5 field is initialized from the named arg of its :param, else
   by its initializer, a method called for each object, else it is empty.
   Then the ADJUST blocks are called. A perl5 compatible class, or a class
   with a :param field takes only named args: there the has fields get
   their default values, and unknown args are fatal. */
XS(XS_Mu_new); /* prototype to pass -Wmissing-prototypes */
XS(XS_Mu_new)
{
    dXSARGS;
    if (items < 1 || !SvPOK(ST(0)))
	croak_xs_usage(cv, "classname");
    else {
        SV *name = ST(0);
        SV ** const args = &ST(1);
        HV * const stash = gv_stashsv(name, SvUTF8(name));
        const struct class_field *info, *f;
        const char *fields;
        AV *av;
        AV *adjust = NULL;
        HV *params = NULL;
        SV *self;
        SSize_t nfields, ninfo = 0, nhas = 0, pos = 0, i;
        bool named;

        if (UNLIKELY(!stash))
            Perl_croak(aTHX_ "No such class %" SVf, SVfARG(name));
        named = cBOOL(HvP5CLASS(stash));
        if (named && !HvCLASS_SEALED(stash))
            Perl_croak(aTHX_ "Cannot create an object of incomplete class \"%"
                       HEKf "\"", HEKfARG(HvNAME_HEK(stash)));
        info = HvFIELDINFO(stash);
        fields = HvFIELDS_get(stash);
        nfields = fields ? numfields(stash) : 0;
        if (info) {
            for (f = info; f->pn; f++) {
                if (f->param)
                    named = TRUE;
                if (!(f->flags & CLASS_FIELD_P5))
                    nhas++;
            }
            adjust = MUTABLE_AV(f->sv);
            ninfo = f - info;
            if (ninfo < nfields) /* fields without info */
                nhas += nfields - ninfo;
        }
        else
            nhas = nfields;
        items--; /* skip the class */
        if (named) {
            if (items % 2)
                Perl_warn(aTHX_ "Odd number of arguments passed to \"%" HEKf
                          "\" constructor", HEKfARG(HvNAME_HEK(stash)));
            params = MUTABLE_HV(sv_2mortal(MUTABLE_SV(newHV())));
            for (i = 0; i < items; i += 2)
                (void)hv_store_ent(params, args[i],
                    SvREFCNT_inc(i+1 < items ? args[i+1] : &PL_sv_undef), 0);
        }
        else if (UNLIKELY(nfields && items > nhas)) { /* check arity */
            Perl_croak(aTHX_ "Too many arguments for %s%s%s %s. Want: %" UVuf
                       ", but got: %" UVuf,
                       "", "", "method", "new", (UV)nhas, (UV)items);
        }
        if (SvREADONLY(name))
            name = newSVpvn_flags(SvPVX(name), SvCUR(name), SvUTF8(name)|SVs_TEMP);

        av = newAV();
        if (nfields) {
            /* The object of a cperl class has one more element. All are
               NULL until initialized. */
            const SSize_t fill = named ? nfields - 1 : nfields;
            av_extend(av, fill);
            AvFILLp(av) = fill;
        }
        AvSHAPED_on(av);
        /* A method called for the object under construction, or DESTROY
           after a failure, finds the initialized fields. */
        self = sv_2mortal(sv_bless(newRV_noinc(MUTABLE_SV(av)), stash));

        PUSHSTACKi(PERLSI_CONSTRUCTOR);
        if (fields) {
            const char padsize = *fields++;
            for (i = 0; *fields; i++) {
                const int l = strlen(fields);
                const PADOFFSET po = fields_padoffset(fields, l+1, padsize);
                const PADNAME *pn;
                SV *val = NULL;
                f = i < ninfo ? &info[i] : NULL;
                pn = f ? f->pn : PAD_COMPNAME(po);
                fields += l+padsize+1;
                if (f && (f->flags & CLASS_FIELD_P5)) {
                    const char sigil = *PadnamePV(pn);
                    HE *he;
                    if (f->param && params
                        && (he = hv_fetch_ent(params, f->param, 0, 0))) {
                        SV * const arg = HeVAL(he);
                        /* //= or ||=: also the initializer if the arg is
                           undefined or false */
                        if (f->flags & CLASS_FIELD_DOR  ? SvOK(arg)
                            : f->flags & CLASS_FIELD_OR ? SvTRUE(arg) : TRUE)
                            val = newSVsv(arg);
                        (void)hv_delete_ent(params, f->param, G_DISCARD, 0);
                    }
                    if (!val) {
                        if (f->init)
                            val = S_field_init(aTHX_ self, f->init, sigil);
                        else if (f->param)
                            Perl_croak(aTHX_ "Required parameter '%" SVf
                                "' is missing for \"%" HEKf "\" constructor",
                                SVfARG(f->param),
                                HEKfARG(HvNAME_HEK(stash)));
                        else
                            val = sigil == '$' ? newSV(0)
                                : sigil == '@' ? MUTABLE_SV(newAV())
                                               : MUTABLE_SV(newHV());
                    }
                }
                /* use a pseudohash or string with all the names as first element?
                   no, this is just an optional new method. */
                else if (!named && items > pos) {
                    /* new CLASS(field1, field2); copy fields from args */
                    /* deref [ah]vrefs to lists? */
                    SV* arg = args[pos++];
                    if (UNLIKELY(*PadnamePV(pn) != '$') && SvROK(arg)) {
                        arg = SvRV(arg);
                        if ( (*PadnamePV(pn) == '@' && SvTYPE(arg) != SVt_PVAV)
                          || (*PadnamePV(pn) == '%' && SvTYPE(arg) != SVt_PVHV) )
                            Perl_croak(aTHX_ "Invalid object field type");
                    }
                    /* see pp_signature */
                    if (PadnameTYPE(pn))
                        arg = arg_check_type_sv(pn, arg, (GV*)name);
                    /* copy the value, do not alias the argument */
                    val = S_field_copy(aTHX_ arg);
                }
                else { /* new CLASS; copy fields from decl */
                    /* the pad of the class block, not the current pad,
                       but for an object of a class not yet closed */
                    SV * const sv = f && f->sv ? f->sv : PAD_SVl(po);
                    /* each object gets its own copy of the default */
                    val = S_field_copy(aTHX_ sv);
                    DEBUG_kv(Perl_deb(aTHX_ "  Mu->new: %s[%d] use default %s [%d]\n",
                                      SvPVX(name), (int)i, SvPEEK(sv),
                                      (int)po));
                }
                if (PadnameCONST(pn)) {
                    /* also the elements of a const array or hash */
                    if (SvTYPE(val) == SVt_PVAV) {
                        SSize_t j;
                        for (j = 0; j <= AvFILLp((AV*)val); j++)
                            if (AvARRAY((AV*)val)[j])
                                SvREADONLY_on(AvARRAY((AV*)val)[j]);
                    }
                    else if (SvTYPE(val) == SVt_PVHV) {
                        HE *he;
                        hv_iterinit((HV*)val);
                        while ((he = hv_iternext((HV*)val)))
                            SvREADONLY_on(HeVAL(he));
                    }
                    SvREADONLY_on(val);
                }
                AvARRAY(av)[i] = val;
            }
        }
        if (adjust) {
            for (i = 0; i <= AvFILLp(adjust); i++) {
                dSP;
                ENTER;
                SAVETMPS;
                PUSHMARK(SP);
                XPUSHs(self);
                PUTBACK;
                call_sv(AvARRAY(adjust)[i], G_VOID|G_DISCARD);
                FREETMPS;
                LEAVE;
            }
        }
        POPSTACK;
        SPAGAIN;

        if (params && HvUSEDKEYS(params)) {
            /* in a stable order */
            AV * const keys = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
            SV * const names = newSVpvs_flags("", SVs_TEMP);
            HE *he;
            (void)hv_iterinit(params);
            while ((he = hv_iternext(params)))
                av_push(keys, newSVsv(hv_iterkeysv(he)));
            sortsv(AvARRAY(keys), AvFILLp(keys) + 1, Perl_sv_cmp);
            for (i = 0; i <= AvFILLp(keys); i++)
                Perl_sv_catpvf(aTHX_ names, "%s%" SVf, i ? ", " : "",
                               SVfARG(AvARRAY(keys)[i]));
            Perl_croak(aTHX_ "Unrecognized parameters for \"%" HEKf
                       "\" constructor: %" SVf,
                       HEKfARG(HvNAME_HEK(stash)), SVfARG(names));
        }
        ST(0) = self;
        XSRETURN(1);
    }
}

/* The perl5 compatible class does not inherit from Mu, it gets its own
   constructor. */
void
Perl_class_inject_new(pTHX_ HV *stash)
{
    SV * const name = sv_2mortal(newSVhek(HvNAME_HEK(stash)));
    PERL_ARGS_ASSERT_CLASS_INJECT_NEW;
    sv_catpvs(name, "::new");
    (void)newXS_len_flags(SvPVX(name), SvCUR(name), XS_Mu_new, __FILE__,
                          NULL, NULL, SvUTF8(name));
}

XS(XS_Mu_CREATE); /* prototype to pass -Wmissing-prototypes */
XS(XS_Mu_CREATE)
{
    dXSARGS;
    SP -= items;
    if (items != 1 || !SvPOK(ST(0)))
	croak_xs_usage(cv, "classname");
    else {
        SV *name = ST(0);
        AV *av = newAV();
        HV *stash = gv_stashsv(name, SvUTF8(name));
        SSize_t fill;
        if (HvFIELDS_get(stash)) { /* has fields? */
            fill = numfields(stash);
            av_extend(av, fill);
        }

        AvSHAPED_on(av);
        ST(0) = sv_bless(newRV((SV*)av), stash);
        XSRETURN(1);
    }
}

/* Returns a list of all fields, as fields objects.
   Of a class or an object. */

#define FIELDS_INDEX_PO    0
#define FIELDS_INDEX_IX    1
#define FIELDS_INDEX_CLASS 2
#define FIELDS_INDEX_OBJ   3

XS(XS_Mu_fields); /* prototype to pass -Wmissing-prototypes */
XS(XS_Mu_fields)
{
    dXSARGS;
    SV *name = NULL;
    SV *obj  = NULL;
    HV *klass;
    if (items != 1)
	croak_xs_usage(cv, "classname or classobject");
    if (SvPOK(ST(0))) {
        name = ST(0);
        if (!(klass = gv_stashsv(name,0)) || !HvCLASS(klass))
            croak_xs_usage(cv, "not a class");
    } else {
        obj = ST(0);
        if ( !SvROK(obj) ||
             !(SvFLAGS(SvRV(obj)) & SVs_OBJECT) ||
             !HvCLASS(SvSTASH(SvRV(obj))) )
            croak_xs_usage(cv, "not an object");
        klass = SvSTASH(SvRV(obj));
    }
    assert(klass);
    SP--;
    {
        U16 i;
        U16 num = numfields(klass);
        HV* fields = gv_stashpvs("fields", GV_ADD);
        EXTEND_NNEG(SP, num);
        for (i=0; i<num; i++) {
            PADOFFSET po = field_index(klass, i);
            AV* field;
            assert(po != NOT_IN_PAD);
            field = newAV();
            AvFILLp(field) = obj ? FIELDS_INDEX_OBJ : FIELDS_INDEX_CLASS;
            av_extend(field, AvFILLp(field));
            AvARRAY(field)[FIELDS_INDEX_PO] = newSVuv(po); /* [0] */
            AvARRAY(field)[FIELDS_INDEX_IX] = newSVuv(i);  /* [1] */
            AvARRAY(field)[FIELDS_INDEX_CLASS] = SvREFCNT_inc_NN(klass); /* [2] */
            if (obj)
                AvARRAY(field)[FIELDS_INDEX_OBJ] = SvREFCNT_inc_NN(obj); /* [3] */
            PUSHs(sv_bless(newRV((SV*)field), fields));
        }
        XSRETURN(num);
    }
}

#define FIELDS_OBJ_ASSERT \
    assert(SvTYPE(obj) == SVt_PVAV); \
    assert(AvFILLp((AV*)obj) >= FIELDS_INDEX_CLASS)

PERL_STATIC_INLINE PADOFFSET
S_fields_po(SV* obj) {
    PERL_ARGS_ASSERT_FIELDS_PO;
    FIELDS_OBJ_ASSERT;
    return SvUVX(AvARRAY(obj)[FIELDS_INDEX_PO]);
}
PERL_STATIC_INLINE U16
S_fields_ix(SV* obj) {
    PERL_ARGS_ASSERT_FIELDS_IX;
    FIELDS_OBJ_ASSERT;
    return (U16)SvUVX(AvARRAY(obj)[FIELDS_INDEX_IX]);
}
PERL_STATIC_INLINE HV*
S_fields_class(SV* obj) {
    PERL_ARGS_ASSERT_FIELDS_CLASS;
    FIELDS_OBJ_ASSERT;
    return (HV*)(AvARRAY(obj)[FIELDS_INDEX_CLASS]);
}
PERL_STATIC_INLINE SV*
S_fields_obj(SV* obj) {
    PERL_ARGS_ASSERT_FIELDS_OBJ;
    FIELDS_OBJ_ASSERT;
    return AvARRAY(obj)[FIELDS_INDEX_OBJ];
}
/* Methods for a fields object, representing a class fields
   definition via has, and a runtime object SV value. */
PERL_STATIC_INLINE
SV * S_fields_objcheck(SV* obj) {
    SV *rv;
    if (UNLIKELY(!obj || !SvROK(obj) ||
                 !(SvFLAGS((rv = SvRV(obj))) & SVs_OBJECT) ||
                 !HvNAME(SvSTASH(rv)) ||
                 strNEc(HvNAME_NN(SvSTASH(rv)), "fields")))
	return NULL;
    else
        return rv;
}
XS(XS_fields_name);
XS(XS_fields_name)
{
    dXSARGS;
    SV *obj;
    if ( items != 1 || !(obj = S_fields_objcheck(ST(0))) ) {
	croak_xs_usage(cv, "fields object");
    }
    {
        PADNAME *pn  = HvFIELD_PADNAME(S_fields_class(obj), S_fields_ix(obj),
                                       S_fields_po(obj));
        ST(0) = sv_2mortal(newSVpvn_flags(PadnamePV(pn), PadnameLEN(pn),
                                          PadnameUTF8(pn) ? SVf_UTF8 : 0));
        XSRETURN(1);
    }
}
XS(XS_fields_package);
XS(XS_fields_package)
{
    dXSARGS;
    SV *obj;
    if ( items != 1 || !(obj = S_fields_objcheck(ST(0))) ) {
	croak_xs_usage(cv, "fields object");
    }
    {
        HV *klass = S_fields_class(obj);
        ST(0) = sv_2mortal(newSVhek(HvNAME_HEK(klass)));
        XSRETURN(1);
    }
}
XS(XS_fields_const);
XS(XS_fields_const)
{
    dXSARGS;
    SV *obj;
    if ( items != 1 || !(obj = S_fields_objcheck(ST(0))) ) {
	croak_xs_usage(cv, "fields object");
    }
    if (AvFILLp(obj) < FIELDS_INDEX_OBJ) {
        PADNAME *pn  = HvFIELD_PADNAME(S_fields_class(obj), S_fields_ix(obj),
                                       S_fields_po(obj));
        ST(0) = PadnameCONST(pn) ? SV_YES : SV_NO;
    } else {
        U16 ix    = S_fields_ix(obj);
        SV *avref = S_fields_obj(obj);
        SV *sv    = AvARRAY(SvRV(avref))[ix];
        ST(0)     = SvREADONLY(sv) ? SV_YES : SV_NO;
    }
}
XS(XS_fields_type);
XS(XS_fields_type)
{
    dXSARGS;
    SV *obj;
    if ( items != 1 || !(obj = S_fields_objcheck(ST(0))) ) {
	croak_xs_usage(cv, "fields object");
    }
    {
        PADNAME *pn  = HvFIELD_PADNAME(S_fields_class(obj), S_fields_ix(obj),
                                       S_fields_po(obj));
        HV *klass = PadnameTYPE(pn);
        ST(0) = klass ? sv_2mortal(newSVhek(HvNAME_HEK(klass))) : &PL_sv_undef;
        XSRETURN(1);
    }
}
/* Those only from $obj->fields, not class->fields */
XS(XS_fields_get_value);
XS(XS_fields_get_value)
{
    dXSARGS;
    SV *obj;
    if ( items != 1 || !(obj = S_fields_objcheck(ST(0))) )
	croak_xs_usage(cv, "fields object");
    if (AvFILLp(obj) < FIELDS_INDEX_OBJ) {
	croak_xs_usage(cv, "fields object of object");
    }
    {
        U16 ix     = S_fields_ix(obj);
        SV *avref  = S_fields_obj(obj);
        ST(0) = AvARRAY(SvRV(avref))[ix];
        XSRETURN(1);
    }
}
XS(XS_fields_set_value);
XS(XS_fields_set_value)
{
    dXSARGS;
    SV *obj;
    if ( items != 2 || !(obj = S_fields_objcheck(ST(0))) )
	croak_xs_usage(cv, "fields object");
    if (AvFILLp(obj) < FIELDS_INDEX_OBJ) {
	croak_xs_usage(cv, "fields object of object");
    }
    {
        U16 ix     = S_fields_ix(obj);
        SV *avref  = S_fields_obj(obj);
        AvARRAY(SvRV(avref))[ix] = ST(1);
        XSRETURN(1);
    }
}

#ifdef TEST_PERLIO_EXPORTFILE
XS(XS_PerlIO_exportFILE);
XS(XS_PerlIO_exportFILE)
{
    dVAR; dXSARGS;
    if (items != 2)
       croak_xs_usage(cv,  "f, mode");
    {
	FILE *	RETVAL;
	PerlIO *	f = IoIFP(sv_2io(ST(0)));
	const char *	mode = (const char *)SvPV_nolen(ST(1));

	RETVAL = PerlIO_exportFILE(f, mode);
	{
	    SV * RETVALSV;
	    RETVALSV = sv_newmortal();
	    {
		PerlIO *fp = PerlIO_importFILE(RETVAL,0);
#if 0
                SV* in = ST(0);
                /* TODO: If the 1st arg is a global GV or LV or string
                   just keep this symbol. */
                /* Only if it's a lexical (IO, RV) we need to gensym
                   it. A better name would be resuing the PADNAME as
                   GEN prefix though. Using this ANONIO is always
                   wrong, as there may be more than one XS IO handle
                   per package. */
                if (SvTYPE(in) == SVt_PVGV)
                    ;
		GV *gv = (GV *)sv_newmortal();
		gv_init_pvn(gv, gv_stashpvs("XS::APItest",1),"__ANONIO__",10,0);
#else
                /* This leaks a typeglob [perl #115814] */
                GV *gv = newGVgen("XS::APItest");
#endif
                /* TODO: If the file is already open, just bump its refcnt */
		if ( fp && do_openn(gv, "+<&", 3, FALSE, 0, 0, fp, NULL, 0) ) {
		    SV *rv = newRV_inc((SV*)gv);
		    rv = sv_bless(rv, GvSTASH(gv));
		    RETVALSV = sv_2mortal(rv);
		}
	    }
	    ST(0) = RETVALSV;
	}
    }
    XSRETURN(1);
}
#endif

#ifdef HAS_GETCWD

XS(XS_Internals_getcwd)
{
    dXSARGS;
    SV *sv = sv_newmortal();

    if (items != 0)
        croak_xs_usage(cv, "");

    (void)getcwd_sv(sv);

    SvTAINTED_on(sv);
    PUSHs(sv);
    XSRETURN(1);
}

#endif

XS(XS_NamedCapture_tie_it)
{
    dXSARGS;

    if (items != 1)
        croak_xs_usage(cv,  "sv");
    {
        SV *sv = ST(0);
        GV * const gv = (GV *)sv;
        HV * const hv = GvHVn(gv);
        SV *rv = newSV_type(SVt_IV);
        const char *gv_name = GvNAME(gv);

        SvRV_set(rv, newSVuv(
            strEQ(gv_name, "-") || strEQ(gv_name, "\003APTURE_ALL")
            ? RXapif_ALL : RXapif_ONE));
        SvROK_on(rv);
        sv_bless(rv, GvSTASH(CvGV(cv)));

        sv_unmagic((SV *)hv, PERL_MAGIC_tied);
        sv_magic((SV *)hv, rv, PERL_MAGIC_tied, NULL, 0);
        SvREFCNT_dec(rv); /* As sv_magic increased it by one.  */
    }
    XSRETURN_EMPTY;
}

XS(XS_NamedCapture_TIEHASH)
{
    dVAR; dXSARGS;
    if (items < 1)
       croak_xs_usage(cv,  "package, ...");
    {
	const char *	package = (const char *)SvPV_nolen(ST(0));
	UV flag = RXapif_ONE;
	mark += 2;
	while(mark < sp) {
	    STRLEN len;
	    const char *p = SvPV_const(*mark, len);
	    if(memEQs(p, len, "all"))
		flag = SvTRUE(mark[1]) ? RXapif_ALL : RXapif_ONE;
	    mark += 2;
	}
	ST(0) = sv_2mortal(newSV_type(SVt_IV));
	sv_setuv(newSVrv(ST(0), package), flag);
    }
    XSRETURN(1);
}

/* These are tightly coupled to the RXapif_* flags defined in regexp.h  */
#define UNDEF_FATAL  0x80000
#define DISCARD      0x40000
#define EXPECT_SHIFT 24
#define ACTION_MASK  0x000FF

#define FETCH_ALIAS  (RXapif_FETCH  | (2 << EXPECT_SHIFT))
#define STORE_ALIAS  (RXapif_STORE  | (3 << EXPECT_SHIFT) | UNDEF_FATAL | DISCARD)
#define DELETE_ALIAS (RXapif_DELETE | (2 << EXPECT_SHIFT) | UNDEF_FATAL)
#define CLEAR_ALIAS  (RXapif_CLEAR  | (1 << EXPECT_SHIFT) | UNDEF_FATAL | DISCARD)
#define EXISTS_ALIAS (RXapif_EXISTS | (2 << EXPECT_SHIFT))
#define SCALAR_ALIAS (RXapif_SCALAR | (1 << EXPECT_SHIFT))

XS(XS_NamedCapture_FETCH)
{
    dVAR; dXSARGS;
    dXSI32;
    PERL_UNUSED_VAR(cv); /* -W */
    PERL_UNUSED_VAR(ax); /* -Wall */
    SP -= items;
    {
	REGEXP *const rx = PL_curpm ? PM_GETRE(PL_curpm) : NULL;
	U32 flags;
	SV *ret;
	const U32 action = ix & ACTION_MASK;
	const int expect = ix >> EXPECT_SHIFT;
	if (items != expect)
	    croak_xs_usage(cv, expect == 2 ? "$key"
				           : (expect == 3 ? "$key, $value"
							  : ""));

	if (!rx || !SvROK(ST(0))) {
	    if (ix & UNDEF_FATAL)
		croak_no_modify_sv(ST(0));
	    else
		XSRETURN_UNDEF;
	}

	flags = (U32)SvUV(SvRV(MUTABLE_SV(ST(0))));

	PUTBACK;
	ret = RX_ENGINE(rx)->named_buff(aTHX_ (rx), expect >= 2 ? ST(1) : NULL,
				    expect >= 3 ? ST(2) : NULL, flags | action);
	SPAGAIN;

	if (ix & DISCARD) {
	    /* Called with G_DISCARD, so our return stack state is thrown away.
	       Hence if we were returned anything, free it immediately.  */
	    SvREFCNT_dec(ret);
	} else {
	    PUSHs(ret ? sv_2mortal(ret) : &PL_sv_undef);
	}
	PUTBACK;
	return;
    }
}


XS(XS_NamedCapture_FIRSTKEY)
{
    dVAR; dXSARGS;
    dXSI32;
    PERL_UNUSED_VAR(cv); /* -W */
    PERL_UNUSED_VAR(ax); /* -Wall */
    SP -= items;
    {
	REGEXP *const rx = PL_curpm ? PM_GETRE(PL_curpm) : NULL;
	U32 flags;
	SV *ret;
	const int expect = ix ? 2 : 1;
	const U32 action = ix ? RXapif_NEXTKEY : RXapif_FIRSTKEY;
	if (items != expect)
	    croak_xs_usage(cv, expect == 2 ? "$lastkey" : "");

	if (!rx || !SvROK(ST(0)))
	    XSRETURN_UNDEF;

	flags = (U32)SvUV(SvRV(MUTABLE_SV(ST(0))));

	PUTBACK;
	ret = RX_ENGINE(rx)->named_buff_iter(aTHX_ (rx),
					     expect >= 2 ? ST(1) : NULL,
					     flags | action);
	SPAGAIN;

	PUSHs(ret ? sv_2mortal(ret) : &PL_sv_undef);
	PUTBACK;
	return;
    }
}

/* is this still needed? */
XS(XS_NamedCapture_flags)
{
    dVAR; dXSARGS;
    PERL_UNUSED_VAR(cv); /* -W */
    PERL_UNUSED_VAR(ax); /* -Wall */
    SP -= items;
    {
	EXTEND(SP, 2);
	mPUSHu(RXapif_ONE);
	mPUSHu(RXapif_ALL);
	PUTBACK;
	return;
    }
}

#include "vutil.h"
#include "vxs.inc"

struct xsub_details {
    const char *name;
    XSUBADDR_t xsub;
    const char *proto;
    int ix;
};

static const struct xsub_details these_details[] = {
    {"UNIVERSAL::isa", XS_UNIVERSAL_isa, NULL, 0 },
    {"UNIVERSAL::can", XS_UNIVERSAL_can, NULL, 0 },
    {"UNIVERSAL::DOES", XS_UNIVERSAL_DOES, NULL, 0 },
#define VXS_XSUB_DETAILS
#include "vxs.inc"
#undef VXS_XSUB_DETAILS
    {"utf8::is_utf8", XS_utf8_is_utf8, NULL, 0 },
    {"utf8::valid", XS_utf8_valid, NULL, 0 },
    {"utf8::encode", XS_utf8_encode, NULL, 0 },
    {"utf8::decode", XS_utf8_decode, NULL, 0 },
    {"utf8::upgrade", XS_utf8_upgrade, NULL, 0 },
    {"utf8::downgrade", XS_utf8_downgrade, NULL, 0 },
    {"utf8::native_to_unicode", XS_utf8_native_to_unicode, NULL, 0 },
    {"utf8::unicode_to_native", XS_utf8_unicode_to_native, NULL, 0 },
    {"Internals::SvREADONLY", XS_Internals_SvREADONLY, "\\[$%@];$", 0 },
    {"Internals::HvCLASS", XS_Internals_HvCLASS, "\\[$%];$", 0 },
    {"Internals::signamed", XS_Internals_signamed, NULL, 0 },
    {"Internals::SvREFCNT", XS_Internals_SvREFCNT, "\\[$%@];$", 0 },
    {"Internals::hv_clear_placeholders", XS_Internals_hv_clear_placehold, "\\%", 0 },
    {"constant::_make_const", XS_constant__make_const, "\\[$@]", 0 },
    {"PerlIO::get_layers", XS_PerlIO_get_layers, "*;@", 0 },
    {"re::is_regexp", XS_re_is_regexp, "$", 0 },
    {"re::regname", XS_re_regname, ";$$", 0 },
    {"re::regnames", XS_re_regnames, ";$", 0 },
    {"re::regnames_count", XS_re_regnames_count, "", 0 },
    {"re::regexp_pattern", XS_re_regexp_pattern, "$", 0 },
    {"Mu::new", XS_Mu_new, "$;@", 0 },
    {"Mu::CREATE", XS_Mu_CREATE, "$", 0 },
    {"Mu::fields", XS_Mu_fields, "$", 0 },
    {"fields::name", XS_fields_name, "$", 0 },
    {"fields::package", XS_fields_package, "$", 0 },
    {"fields::const", XS_fields_const, "$", 0 },
    {"fields::type", XS_fields_type, "$", 0 },
    {"fields::get_value", XS_fields_get_value, "$", 0 },
    {"fields::set_value", XS_fields_set_value, "$$", 0 },
#ifdef TEST_PERLIO_EXPORTFILE
    {"XS::APItest::PerlIO_exportFILE", XS_PerlIO_exportFILE, "$$", 0 },
#endif
#ifdef HAS_GETCWD
    {"Internals::getcwd", XS_Internals_getcwd, "", 0 },
#endif
    {"Tie::Hash::NamedCapture::_tie_it", XS_NamedCapture_tie_it, NULL, 0 },
    {"Tie::Hash::NamedCapture::TIEHASH", XS_NamedCapture_TIEHASH, NULL, 0 },
    {"Tie::Hash::NamedCapture::FETCH", XS_NamedCapture_FETCH, NULL, FETCH_ALIAS },
    {"Tie::Hash::NamedCapture::STORE", XS_NamedCapture_FETCH, NULL, STORE_ALIAS },
    {"Tie::Hash::NamedCapture::DELETE", XS_NamedCapture_FETCH, NULL, DELETE_ALIAS },
    {"Tie::Hash::NamedCapture::CLEAR", XS_NamedCapture_FETCH, NULL, CLEAR_ALIAS },
    {"Tie::Hash::NamedCapture::EXISTS", XS_NamedCapture_FETCH, NULL, EXISTS_ALIAS },
    {"Tie::Hash::NamedCapture::SCALAR", XS_NamedCapture_FETCH, NULL, SCALAR_ALIAS },
    {"Tie::Hash::NamedCapture::FIRSTKEY", XS_NamedCapture_FIRSTKEY, NULL, 0 },
    {"Tie::Hash::NamedCapture::NEXTKEY", XS_NamedCapture_FIRSTKEY, NULL, 1 },
    {"Tie::Hash::NamedCapture::flags", XS_NamedCapture_flags, NULL, 0 },
};

STATIC OP*
optimize_out_native_convert_function(pTHX_ OP* entersubop,
                                           GV* namegv,
                                           SV* protosv)
{
    /* Optimizes out an identity function, i.e., one that just returns its
     * argument.  The passed in function is assumed to be an identity function,
     * with no checking.  This is designed to be called for utf8_to_native()
     * and native_to_utf8() on ASCII platforms, as they just return their
     * arguments, but it could work on any such function.
     *
     * The code is mostly just cargo-culted from Memoize::Lift */

    OP *pushop, *argop;
    OP *parent;
    SV* prototype = newSVpvs("$");

    PERL_UNUSED_ARG(protosv);

    assert(entersubop->op_type == OP_ENTERSUB);

    entersubop = ck_entersub_args_proto(entersubop, namegv, prototype);
    parent = entersubop;

    SvREFCNT_dec(prototype);

    pushop = cUNOPx(entersubop)->op_first;
    if (! OpHAS_SIBLING(pushop)) {
        parent = pushop;
        pushop = cUNOPx(pushop)->op_first;
    }
    argop = OpSIBLING(pushop);

    /* Carry on without doing the optimization if it is not something we're
     * expecting, so continues to work */
    if (   ! argop
        || ! OpHAS_SIBLING(argop)
        ||   OpHAS_SIBLING(OpSIBLING(argop))
    ) {
        return entersubop;
    }

    /* cut argop from the subtree */
    (void)op_sibling_splice(parent, pushop, 1, NULL);

    op_free(entersubop);
    return argop;
}

void
Perl_boot_core_UNIVERSAL(pTHX)
{
    static const char file[] = __FILE__;
    const struct xsub_details *xsub = these_details;
    const struct xsub_details *end = C_ARRAY_END(these_details);
    /* pre-extend internals stashes to avoid splits from small */
    hv_ksplit(gv_stashpvs("version", GV_ADD), 64);
    hv_ksplit(gv_stashpvs("utf8", GV_ADD), 16);
    /*hv_ksplit(gv_stashpvs("Mu", GV_ADD), 32);*/

    do {
        CV *cv = newXS_flags(xsub->name, xsub->xsub, file, xsub->proto, 0);
        XSANY.any_i32 = xsub->ix;
    } while (++xsub < end);

#ifndef EBCDIC
    { /* On ASCII platforms these functions just return their argument, so can
         be optimized away */

        CV* to_native_cv = get_cvs("utf8::unicode_to_native", 0);
        CV* to_unicode_cv = get_cvs("utf8::native_to_unicode", 0);

        assert(to_native_cv); assert(to_unicode_cv);
        cv_set_call_checker_flags(to_native_cv,
                            optimize_out_native_convert_function,
                            (SV*) to_native_cv, 0);
        cv_set_call_checker_flags(to_unicode_cv,
                            optimize_out_native_convert_function,
                            (SV*) to_unicode_cv, 0);
    }
#endif

    /* Providing a Regexp::DESTROY fixes #21347. See test in t/op/ref.t  */
    {
	CV * const cv =
	    newCONSTSUB(get_hvs("Regexp::", GV_ADD), "DESTROY", NULL);
	char ** cvfile = &CvFILE(cv);
	char * oldfile = *cvfile;
	CvDYNFILE_off(cv);
	*cvfile = (char *)file;
	Safefree(oldfile);
    }
}

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
