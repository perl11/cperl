/*    xsutils.c
 *
 *    Copyright (C) 1999, 2000, 2001, 2002, 2003, 2004, 2005, 2006, 2007, 2008
 *    by Larry Wall and others
 *    Copyright (C) 2015 cPanel Inc
 *    Copyright (C) 2017-2018 Reini Urban
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/*
 * 'Perilous to us all are the devices of an art deeper than we possess
 *  ourselves.'                                            --Gandalf
 *
 *     [p.597 of _The Lord of the Rings_, III/xi: "The Palantír"]
 */

#define PERL_NO_GET_CONTEXT

#include "EXTERN.h"
#define PERL_IN_XSUTILS_C
#include "perl.h"
#include "XSUB.h"

#if defined(USE_FFI) && !defined(PERL_IS_MINIPERL)
# include <ffi.h>
#endif
#if defined(I_DLFCN)
#  include <dlfcn.h> /* for RTLD_DEFAULT: -2 on bsd */
#endif
#ifndef RTLD_DEFAULT
# if defined(PERL_DARWIN) || defined(__APPLE__)   || defined(BSD) || \
     defined(__OpenBSD__) || defined(__FreeBSD__) || defined(__NetBSD__) || \
     defined(__bsdi__)    || defined(__DragonFly__)
#  define RTLD_DEFAULT -2
# else /* linux, qnx, aix, windows, cygwin */
#  define RTLD_DEFAULT 0
# endif
#endif

/* public XS package methods */
/* -- converted to XS */
XS_EXTERNAL(XS_strict_bits);
XS_EXTERNAL(XS_strict_import);
XS_EXTERNAL(XS_strict_unimport);
XS_EXTERNAL(XS_attributes_reftype);
XS_EXTERNAL(XS_attributes__fetch_attrs);
XS_EXTERNAL(XS_attributes__modify_attrs);
XS_EXTERNAL(XS_attributes__modify_rettype);
XS_EXTERNAL(XS_attributes__guess_stash);
XS_EXTERNAL(XS_attributes_bootstrap);
/* converted to XS */
XS_EXTERNAL(XS_attributes_import);
XS_EXTERNAL(XS_attributes_get);
XS_EXTERNAL(XS_ffi_sizeof);
XS_EXTERNAL(XS_ffi_offsetof);

/* internal only */
static HV*  S_guess_stash(pTHX_ SV*);
static void S_attributes__push_fetch(pTHX_ SV *sv);
#define _guess_stash(sv) S_guess_stash(aTHX_ sv)
#define _attributes__push_fetch(sv) S_attributes__push_fetch(aTHX_ sv)

/*
 * Note that only ${pkg}::bootstrap definitions should go here.
 * This helps keep down the start-up time, which is especially
 * relevant for users who don't invoke any features which are
 * (partially) implemented here.
 *
 * The various bootstrap definitions can take care of doing
 * package-specific newXS() calls.  Since the layout of the
 * bundled *.pm files is in a version-specific directory,
 * version checks in these bootstrap calls are optional.
 */

static const char file[] = __FILE__;

/* Boot the cperl builtins */

PERL_STATIC_INLINE void
xs_incset(pTHX_ const char *const unixname, const STRLEN unixlen, SV* xsfile)
{
    HV *inchv = GvHVn(PL_incgv);
#if 0
    SV** const svp = hv_fetch(inchv, unixname, unixlen, 0);
    if (!svp)
#endif
    (void)hv_store(inchv, unixname, unixlen, SvREFCNT_inc_simple_NN(xsfile), 0);
}

/*

=head1 Miscellaneous Functions

=for apidoc set_version

Sets a VERSION dualvar to its string and NV parts.

Synopsis:

    set_version(SvPV(version), SvCUR(version), "0.01_01", sizeof("0.01_01")-1, 0.0101);
    Perl_set_version(aTHX_ STR_WITH_LEN("Module::VERSION"), STR_WITH_LEN("0.01_01"), 0.0101);

=cut
*/

void
Perl_set_version(pTHX_ const char *name, STRLEN nlen, const char *strval, STRLEN plen, NV nvval)
{
    SV* ver = GvSV(gv_add_by_type(gv_fetchpvn(name, nlen, GV_ADD, SVt_PVNV),
                                  SVt_PVNV));
    PERL_ARGS_ASSERT_SET_VERSION;
    SvREADONLY_off(ver);
    SvUPGRADE(ver, SVt_PVNV);
    SvPVX(ver) = SvGROW(ver, plen+1);
    Move(strval, SvPVX(ver), plen, char);
    SvCUR_set(ver, plen);
    SvNVX(ver) = nvval;
    /* not the PROTECT bit */
    SvFLAGS(ver) |= (SVf_NOK|SVp_NOK|SVf_POK|SVp_POK|SVf_READONLY);
}

#ifdef USE_CPERL
#include "feature.h"

/* internal only */

/*
 * Set non-experimental/stable features for the compiler cop, to
 * be able to skip the use feature 'lexical_subs', 'signatures';
 * no warnings 'experimental'; nonsense on non-conflicting code.
 * Note that currently run-time still needs these features and no warnings.
 *
 * Initialize coretypes, the type inferencer and checker.
 * Well, type checks probably only with use types;
 * but the inferencer, yes.
 */

static void boot_core_cperl(pTHX) {
    const char he_name1[] = "feature_signatures";
    const char he_name2[] = "feature_lexsubs";
    SV* on = newSViv(1);

    /* use feature "signatures";
       i.e. $^H{$feature{signatures}} = 1; */
    /* This broke CM-364 by nasty side-effect. HINT_LOCALIZE_HH was added to fix
       strtable global destruction issues with wrong refcounts.
       So we get now only signatures and lexsubs for free.
    PL_hints |= HINT_LOCALIZE_HH | (FEATURE_BUNDLE_515 << HINT_FEATURE_SHIFT);
    */
    CopHINTHASH_set(&PL_compiling,
        cophh_store_pvn(CopHINTHASH_get(&PL_compiling), he_name1, sizeof(he_name1)-1, 0,
            on, 0));
    CopHINTHASH_set(&PL_compiling,
        cophh_store_pvn(CopHINTHASH_get(&PL_compiling), he_name2, sizeof(he_name2)-1, 0,
            on, 0));
    SvREFCNT(on) = 2;
}

#define DEF_CORETYPE(s) \
    stash = GvHV(gv_HVadd(gv_fetchpvs("main::" s "::", GV_ADD, SVt_PVHV))); \
    Perl_set_version(aTHX_ STR_WITH_LEN(s "::VERSION"), STR_WITH_LEN("0.03c"), 0.03);  \
    isa = GvAV(gv_AVadd(gv_fetchpvs(s "::ISA", GV_ADD, SVt_PVAV)));     \
    mg_set(MUTABLE_SV(isa));                                            \
    HvCLASS_on(stash)

#define TYPE_EXTENDS_1(t, t1)            \
    av_push(isa, newSVpvs(t1));          \
    mg_set(MUTABLE_SV(isa));             \
    SvREADONLY_on(MUTABLE_SV(isa));      \
    SvREADONLY_on(MUTABLE_SV(stash))

#define TYPE_EXTENDS_2(t, t1, t2)        \
    av_push(isa, newSVpvs(t1));          \
    av_push(isa, newSVpvs(t2));          \
    mg_set(MUTABLE_SV(isa));             \
    SvREADONLY_on(MUTABLE_SV(isa));      \
    SvREADONLY_on(MUTABLE_SV(stash))

#define DEF_CORETYPE_1(s)                \
    DEF_CORETYPE(s);                     \
    SvREADONLY_on(MUTABLE_SV(isa));      \
    SvREADONLY_on(MUTABLE_SV(stash))

/* initialize our core types */
static void
boot_coretypes(pTHX_ SV *xsfile)
{
 /* AV *isa; HV *stash;
    DEF_CORETYPE_1("Int");
    DEF_CORETYPE_1("Num");
    DEF_CORETYPE_1("Str");
    DEF_CORETYPE("UInt");
    TYPE_EXTENDS_1("UInt", "Int"); */
    /* native types */
 /* DEF_CORETYPE_1("int");
    DEF_CORETYPE_1("num");
    DEF_CORETYPE_1("str");
    DEF_CORETYPE("uint");
    TYPE_EXTENDS_1("uint", "int");

    DEF_CORETYPE("Scalar");
    DEF_CORETYPE("Numeric");
    TYPE_EXTENDS_1("Numeric", "Scalar"); */
#if 0
    /* Extended versions, needed only for user types, not core types */
    DEF_CORETYPE_1("Undef");
    /* Note: (:Int?) is taken for an optional argument (:Int|:Void),
       and :?Int for (:Int|:Undef) */
    DEF_CORETYPE("?Int"); /* type alias for (:Int|:Undef) */
    TYPE_EXTENDS_2("?Int", "Int", "Undef");
    DEF_CORETYPE("?Num");
    TYPE_EXTENDS_2("?Num", "Num", "Undef");
    DEF_CORETYPE("?Str");
    TYPE_EXTENDS_2("?Str", "Str", "Undef");
    DEF_CORETYPE_1("Bool");
    DEF_CORETYPE_1("Ref");
    DEF_CORETYPE_1("Sub"); /* Callable */
    DEF_CORETYPE_1("Array");
    DEF_CORETYPE_1("Hash");
    DEF_CORETYPE_1("List");
    DEF_CORETYPE_1("Any");
    DEF_CORETYPE_1("Void"); /* needed */
#endif
    Perl_set_version(aTHX_ STR_WITH_LEN("coretypes::VERSION"), STR_WITH_LEN("0.03c"), 0.03);
    xs_incset(aTHX_ STR_WITH_LEN("coretypes.pm"), xsfile);
}
#undef DEF_CORETYPE
#undef TYPE_EXTENDS

#endif

static void
boot_strict(pTHX_ SV *xsfile)
{
    Perl_set_version(aTHX_ STR_WITH_LEN("strict::VERSION"), STR_WITH_LEN("1.12c"), 1.12);

    newXS("strict::bits",	XS_strict_bits,		file);
    newXS("strict::import",	XS_strict_import,	file);
    newXS("strict::unimport",	XS_strict_unimport,	file);
    xs_incset(aTHX_ STR_WITH_LEN("strict.pm"), xsfile);
}

static void
boot_attributes(pTHX_ SV *xsfile)
{
    PERL_UNUSED_ARG(xsfile);
    /* The version needs to be still on disc, as we still have the .pm
       around for a while */
    /*Perl_set_version(aTHX_ STR_WITH_LEN("attributes::VERSION"), STR_WITH_LEN("1.13c"), 1.13);*/

    newXS("attributes::bootstrap",     	   XS_attributes_bootstrap,file);
    newXS("attributes::_modify_attrs",     XS_attributes__modify_attrs, file);
    newXS("attributes::_modify_rettype",   XS_attributes__modify_rettype, file);
    newXSproto("attributes::_guess_stash", XS_attributes__guess_stash,  file, "$");
    newXSproto("attributes::_fetch_attrs", XS_attributes__fetch_attrs,  file, "$");
    newXSproto("attributes::reftype",      XS_attributes_reftype,       file, "$");
  /*newXS("attributes::import",            XS_attributes_import,        file);*/
    newXSproto("attributes::get",          XS_attributes_get,           file, "$");
  /*xs_incset(aTHX_ STR_WITH_LEN("attributes.pm"), xsfile); not yet fully converted */
}

void
Perl_boot_core_xsutils(pTHX)
{
#if 0
    SV* xsfile = newSVpv_share(__FILE__, 0);
#else
    SV* xsfile = newSVpvs(__FILE__);
#endif

    /* static internal builtins */
    boot_strict(aTHX_ xsfile);
    boot_attributes(aTHX_ xsfile);
    newXSproto("ffi::sizeof",   XS_ffi_sizeof,   file, "$");
    newXSproto("ffi::offsetof", XS_ffi_offsetof, file, "$$");

#if 0
    boot_Carp(aTHX_ xsfile);

    /* static_xs: not with miniperl */
    newXS("Exporter::boot_Exporter",	boot_Exporter,	file);
    newXS("XSLoader::boot_XSLoader",	boot_XSLoader,	file);
    boot_Exporter(aTHX_ xsfile);
    boot_XSLoader(aTHX_ xsfile);

    /* shared xs: if as generated external modules only, without .pm */
    newXS("warnings::bootstrap",	XS_warnings_bootstrap,	file);
    newXS("Config::bootstrap",		XS_Config_bootstrap,	file);
    newXS("unicode::bootstrap",		XS_unicode_bootstrap,	file);
    xs_incset(aTHX_ STR_WITH_LEN("warnings.pm"),   xsfile);
    xs_incset(aTHX_ STR_WITH_LEN("Config.pm"),     xsfile);
    xs_incset(aTHX_ STR_WITH_LEN("utf8_heavy.pl"), xsfile);
#endif

#ifdef USE_CPERL
    boot_coretypes(aTHX_ xsfile);
    boot_core_cperl(aTHX);
#endif
}

/*
   F<strict.pm> converted to a builtin
*/

/* perl.h */
#define HINT_ALL_STRICTS     \
    (  HINT_STRICT_REFS      \
     | HINT_STRICT_SUBS      \
     | HINT_STRICT_VARS      \
     | HINT_STRICT_HASHPAIRS \
     | HINT_STRICT_NAMES     \
    )
/* 3 EXPLICIT bits used only once in use >= v5.11 (on) vs use <= v5.10 (off).
   To be turned on with no strict;
   TODO:
   This needs to be replaced by a single bit to denote argless import vs
   argful import. We need this to support strict "hashpairs" #280 and no magic.
*/
#define HINT_ALL_EXPLICIT_STRICTS   \
    (                               \
       HINT_EXPLICIT_STRICT_REFS    \
     | HINT_EXPLICIT_STRICT_SUBS    \
     | HINT_EXPLICIT_STRICT_VARS    \
    )

/* Needed by B::Deparse and vars. $^H bits */
XS_EXTERNAL(XS_strict_bits)
{
    dXSARGS;
    UV bits = 0;
    I32 i;

    for (i=0; i<items; i++) {
        SV *pv = ST(i);
        char *name;
        if (!SvPOK(pv)) {
            Perl_croak(aTHX_ "Unknown 'strict' tag(s) ");
        }
        name = SvPVX(pv);
        if (strEQc(name, "refs"))
            bits |= HINT_STRICT_REFS;
        else if (strEQc(name, "subs"))
            bits |= HINT_STRICT_SUBS;
        else if (strEQc(name, "vars"))
            bits |= HINT_STRICT_VARS;
        else if (strEQc(name, "hashpairs"))
            bits |= HINT_STRICT_HASHPAIRS;
        else if (strEQc(name, "names"))
#ifdef HINT_M_VMSISH_STATUS
        {
            HV* const hinthv = GvHV(PL_hintgv);
            SV ** const svp = hv_fetchs(hinthv, "strict", TRUE);
            PL_hints |= HINT_LOCALIZE_HH;
            if (!SvIOK(*svp)) {
                sv_upgrade(*svp, SVt_IV);
                SvIVX(*svp) = HINT_M_VMSISH_STATUS;
            }
            else
                SvIVX(*svp) |= HINT_M_VMSISH_STATUS;
        }
#else
            bits |= HINT_STRICT_NAMES;
#endif
        else /* Maybe join all the wrong names. or not */
            Perl_croak(aTHX_ "Unknown 'strict' tag(s) '%s'", name);
    }
    XSRETURN_UV(bits);
}

/*
  See L<strict>
*/
XS_EXTERNAL(XS_strict_import)
{
    dXSARGS;
    I32 i;

    if (items == 1) {
        PL_hints |= (HINT_ALL_STRICTS | HINT_ALL_EXPLICIT_STRICTS);
    } else {
        for (i=1; i<items; i++) {
            SV *pv = ST(i);
            char *name;
            if (!SvPOK(pv)) {
                Perl_croak(aTHX_ "Unknown 'strict' tag(s) ");
            }
            name = SvPVX(pv);
            if (strEQc(name, "refs"))
                PL_hints |= HINT_STRICT_REFS | HINT_EXPLICIT_STRICT_REFS;
            else if (strEQc(name, "subs"))
                PL_hints |= HINT_STRICT_SUBS | HINT_EXPLICIT_STRICT_SUBS;
            else if (strEQc(name, "vars"))
                PL_hints |= HINT_STRICT_VARS | HINT_EXPLICIT_STRICT_VARS;
            else if (strEQc(name, "hashpairs"))
                PL_hints |= HINT_STRICT_HASHPAIRS;
            else if (strEQc(name, "names"))
#ifdef HINT_M_VMSISH_STATUS
            {
                HV* const hinthv = GvHV(PL_hintgv);
                SV ** const svp = hv_fetchs(hinthv, "strict", TRUE);
                PL_hints |= HINT_LOCALIZE_HH;
                if (!SvIOK(*svp)) {
                    sv_upgrade(*svp, SVt_IV);
                    SvIVX(*svp) = HINT_M_VMSISH_STATUS;
                }
                else
                    SvIVX(*svp) |= HINT_M_VMSISH_STATUS;
            }
#else
                PL_hints |= HINT_STRICT_NAMES;
#endif
            else /* Maybe join all the wrong names. or not */
                Perl_croak(aTHX_ "Unknown 'strict' tag(s) '%s'", name);
        }
    }
    XSRETURN_EMPTY;
}

/*
  See L<strict>
*/
XS_EXTERNAL(XS_strict_unimport)
{
    dXSARGS;
    I32 i;

    if (items == 1) {
        PL_hints &= ~HINT_ALL_STRICTS;
        PL_hints |=  HINT_ALL_EXPLICIT_STRICTS;
    } else {
        for (i=1; i<items; i++) {
            SV *pv = ST(i);
            char *name;
            if (!SvPOK(pv)) {
                Perl_croak(aTHX_ "Unknown 'strict' tag(s) ");
            }
            name = SvPVX(pv);
            if (strEQc(name, "refs"))
                PL_hints &= ~(HINT_STRICT_REFS | HINT_EXPLICIT_STRICT_REFS);
            else if (strEQc(name, "subs"))
                PL_hints &= ~(HINT_STRICT_SUBS | HINT_EXPLICIT_STRICT_SUBS);
            else if (strEQc(name, "vars"))
                PL_hints &= ~(HINT_STRICT_VARS | HINT_EXPLICIT_STRICT_VARS);
            else if (strEQc(name, "hashpairs"))
                PL_hints &= ~HINT_STRICT_HASHPAIRS;
            else if (strEQc(name, "names"))
#ifdef HINT_M_VMSISH_STATUS
            {
                HV* const hinthv = GvHV(PL_hintgv);
                SV ** const svp = hv_fetchs(hinthv, "strict", TRUE);
                PL_hints |= HINT_LOCALIZE_HH;
                if (SvIOK(*svp))
                    SvIVX(*svp) &= ~HINT_M_VMSISH_STATUS;
            }
#else
                PL_hints &= ~HINT_STRICT_NAMES;
#endif
            else /* Maybe join all the wrong names. or not */
                Perl_croak(aTHX_ "Unknown 'strict' tag(s) '%s'", name);
        }
    }
    XSRETURN_EMPTY;
}

/* attributes */
/*
 * Contributed by Spider Boardman (spider.boardman@orb.nashua.nh.us).
 * Extended by cPanel and Reini Urban.
 */

/* native classes: C layout of the fields, and copying them from and to C */

static const struct {
    const char *name;
    native_type_t type;
} native_type_names[] = {
    { "int", NATIVE_T_INT },       { "Int", NATIVE_T_INT },
    { "uint", NATIVE_T_UINT },     { "UInt", NATIVE_T_UINT },
    { "num", NATIVE_T_DOUBLE },    { "Num", NATIVE_T_DOUBLE },
    { "str", NATIVE_T_STR },       { "Str", NATIVE_T_STR },
    { "ptr", NATIVE_T_PTR },       { "Pointer", NATIVE_T_PTR },
    { "OpaquePointer", NATIVE_T_PTR },
    { "char", NATIVE_T_SCHAR },    { "int8", NATIVE_T_SCHAR },
    { "bool", NATIVE_T_SCHAR },
    { "byte", NATIVE_T_UCHAR },    { "uint8", NATIVE_T_UCHAR },
    { "int16", NATIVE_T_SHORT },   { "uint16", NATIVE_T_USHORT },
    { "int32", NATIVE_T_INT32 },   { "uint32", NATIVE_T_UINT32 },
    { "int64", NATIVE_T_INT64 },   { "longlong", NATIVE_T_INT64 },
    { "uint64", NATIVE_T_UINT64 },
    { "long", NATIVE_T_LONG },     { "ulong", NATIVE_T_ULONG },
    { "size_t", NATIVE_T_SIZE },
    { "float", NATIVE_T_FLOAT },   { "num32", NATIVE_T_FLOAT },
    { "double", NATIVE_T_DOUBLE }, { "num64", NATIVE_T_DOUBLE },
    { "longdouble", NATIVE_T_LONGDOUBLE }
};

#ifdef HAS_LONG_DOUBLE
typedef long double native_longdouble_t;
#else
typedef double native_longdouble_t;
#endif
#ifdef HAS_QUAD
typedef I64 native_int64_t;
typedef U64 native_uint64_t;
#else
typedef IV native_int64_t;
typedef UV native_uint64_t;
#endif

/* The alignment of a C type, portable without C11 _Alignof */
#define NATIVE_ALIGN_T(name, t) struct native_align_##name { char c; t x; }
NATIVE_ALIGN_T(int, int);
NATIVE_ALIGN_T(schar, signed char);
NATIVE_ALIGN_T(short, short);
NATIVE_ALIGN_T(i32, I32);
NATIVE_ALIGN_T(i64, native_int64_t);
NATIVE_ALIGN_T(long, long);
NATIVE_ALIGN_T(size, size_t);
NATIVE_ALIGN_T(float, float);
NATIVE_ALIGN_T(double, double);
NATIVE_ALIGN_T(ld, native_longdouble_t);
NATIVE_ALIGN_T(ptr, void*);
#define NATIVE_ALIGNOF(name) STRUCT_OFFSET(struct native_align_##name, x)

static void
S_native_size(const native_type_t type, U16 *sizep, U16 *alignp)
{
#define NATIVE_SIZE(t, name) *sizep = sizeof(t); \
                             *alignp = NATIVE_ALIGNOF(name); break
    switch (type) {
    case NATIVE_T_INT:
    case NATIVE_T_UINT:       NATIVE_SIZE(int, int);
    case NATIVE_T_SCHAR:
    case NATIVE_T_UCHAR:      NATIVE_SIZE(signed char, schar);
    case NATIVE_T_SHORT:
    case NATIVE_T_USHORT:     NATIVE_SIZE(short, short);
    case NATIVE_T_INT32:
    case NATIVE_T_UINT32:     NATIVE_SIZE(I32, i32);
    case NATIVE_T_INT64:
    case NATIVE_T_UINT64:     NATIVE_SIZE(native_int64_t, i64);
    case NATIVE_T_LONG:
    case NATIVE_T_ULONG:      NATIVE_SIZE(long, long);
    case NATIVE_T_SIZE:       NATIVE_SIZE(size_t, size);
    case NATIVE_T_FLOAT:      NATIVE_SIZE(float, float);
    case NATIVE_T_DOUBLE:     NATIVE_SIZE(double, double);
    case NATIVE_T_LONGDOUBLE: NATIVE_SIZE(native_longdouble_t, ld);
    case NATIVE_T_STR:
    case NATIVE_T_PTR:
    case NATIVE_T_CPOINTER:   NATIVE_SIZE(void*, ptr);
    case NATIVE_T_NONE:
    default:
        *sizep = 0;
        *alignp = 1;
    }
#undef NATIVE_SIZE
}

/*
=for apidoc native_typecode

Returns the native C type of a type stash, as used for fields of a
native class, or C<NATIVE_T_NONE> if it is no native type.
The native types are the ffi types, see L<ffi>, and a class with
C<repr(CPointer)>.

=cut
*/
native_type_t
Perl_native_typecode(pTHX_ HV* type)
{
    const char *name;
    STRLEN len;
    unsigned int i;
    if (!type || !HvNAME(type))
        return NATIVE_T_NONE;
    if (HvNATIVE(type) == HvAUXf_CPOINTER)
        return NATIVE_T_CPOINTER;
    name = HvNAME(type);
    len  = HvNAMELEN(type);
    if (len > 6 && memBEGINs(name, len, "main::")) {
        name += 6;
        len  -= 6;
    }
    for (i=0; i < C_ARRAY_LENGTH(native_type_names); i++) {
        if (strlen(native_type_names[i].name) == len
            && memEQ(name, native_type_names[i].name, len))
            return native_type_names[i].type;
    }
    return NATIVE_T_NONE;
}

/*
=for apidoc class_native_layout

Computes the C layout of the fields of a native class, i.e. a class
with C<:native>, C<is repr(CStruct)>, C<is repr(CUnion)> or C<is
repr(CPointer)>, and stores it in the class. See L</HvNATIVE_LAYOUT>.

All fields must be scalars with a native type, which are laid out
in declaration order, with the alignment and padding as a C compiler does.
The fields of a C<repr(CUnion)> class all start at offset 0.
A C<repr(CPointer)> class has no fields, it is an opaque C pointer.

Called at compile-time when the class is closed, as the field types
are in the pad of the class block.

=cut
*/
void
Perl_class_native_layout(pTHX_ HV* klass)
{
    const U32 repr = HvNATIVE(klass);
    char *fields = HvFIELDS_get(klass);
    const U16 n = numfields(klass);
    NATIVE_LAYOUT *layout;
    U32 size = 0;
    U16 align = 1;
    PERL_ARGS_ASSERT_CLASS_NATIVE_LAYOUT;
    assert(repr);

    if (repr == HvAUXf_CPOINTER) {
        if (n)
            Perl_croak(aTHX_ "repr(CPointer) class %" HEKf " cannot have fields",
                       HEKfARG(HvNAME_HEK(klass)));
        layout = (NATIVE_LAYOUT*)PerlMemShared_malloc(sizeof(NATIVE_LAYOUT));
        layout->nfields = 0;
        S_native_size(NATIVE_T_CPOINTER, &layout->fields[0].size, &align);
        size = layout->fields[0].size;
    }
    else {
        char padsize;
        U16 i;
        if (!n)
            Perl_croak(aTHX_ "Native class %" HEKf " has no fields",
                       HEKfARG(HvNAME_HEK(klass)));
        layout = (NATIVE_LAYOUT*)PerlMemShared_malloc(
                     STRUCT_OFFSET(NATIVE_LAYOUT, fields)
                     + n * sizeof(struct native_field));
        layout->nfields = n;
        padsize = *fields++;
        for (i=0; *fields; i++) {
            const char * const fname = fields;
            const STRLEN l = strlen(fields);
            const PADOFFSET po = fields_padoffset(fields, l+1, padsize);
            const PADNAME * const pn = PAD_COMPNAME(po);
            struct native_field * const f = &layout->fields[i];
            HV * const type = pn ? PadnameTYPE(pn) : NULL;
            const native_type_t t = native_typecode(type);
            U16 falign;
            fields += l+padsize+1;
            if (!pn || *PadnamePV(pn) != '$' || !t) {
                PerlMemShared_free(layout);
                if (pn && *PadnamePV(pn) != '$')
                    Perl_croak(aTHX_ "Invalid native field %" PNf " in class %" HEKf
                               ", must be a scalar",
                               PNfARG(pn), HEKfARG(HvNAME_HEK(klass)));
                else if (type)
                    Perl_croak(aTHX_ "Invalid type %" HEKf " for native field $%s"
                               " in class %" HEKf,
                               HEKfARG(HvNAME_HEK(type)), fname,
                               HEKfARG(HvNAME_HEK(klass)));
                else
                    Perl_croak(aTHX_ "Missing type for native field $%s in class %"
                               HEKf, fname, HEKfARG(HvNAME_HEK(klass)));
            }
            f->type = (U8)t;
            f->klass = t == NATIVE_T_CPOINTER ? type : NULL;
            S_native_size(t, &f->size, &falign);
            if (falign > align)
                align = falign;
            if (repr == HvAUXf_CUNION) {
                f->offset = 0;
                if (f->size > size)
                    size = f->size;
            } else {
                f->offset = (size + falign - 1) & ~(U32)(falign - 1);
                size = f->offset + f->size;
            }
        }
    }
    /* trailing padding for arrays of structs */
    layout->size  = (size + align - 1) & ~(U32)(align - 1);
    layout->align = align;
    if (HvAUX(klass)->xhv_aux_native)
        PerlMemShared_free(HvAUX(klass)->xhv_aux_native);
    HvAUX(klass)->xhv_aux_native = layout;
}

/* The name of the i'th field of the class, for error messages */
static const char *
S_native_fieldname(pTHX_ const HV* klass, const U16 i)
{
    char *fields = HvFIELDS_get(klass);
    char padsize;
    U16 j;
    if (!fields)
        return "";
    padsize = *fields++;
    for (j=0; *fields && j < i; j++)
        fields += strlen(fields) + padsize + 1;
    return fields;
}

/* The C pointer of a repr(CPointer) object, or NULL for undef.
   Returns FALSE if the value is no such object. */
static bool
S_native_cpointer(pTHX_ const HV* klass, SV* sv, void **pp)
{
    SV *obj;
    if (!SvOK(sv)) {
        *pp = NULL;
        return TRUE;
    }
    if (!SvROK(sv) || !SvOBJECT(obj = SvRV(sv)) || SvSTASH(obj) != klass
        || SvTYPE(obj) != SVt_PVAV)
        return FALSE;
    *pp = AvFILLp((AV*)obj) >= 0 && AvARRAY((AV*)obj)[0]
        ? INT2PTR(void*, SvIV(AvARRAY((AV*)obj)[0]))
        : NULL;
    return TRUE;
}

static void
S_native_field_error(pTHX_ const HV* klass, const U16 i, SV *sv, const char *want)
    __attribute__noreturn__;

static void
S_native_field_error(pTHX_ const HV* klass, const U16 i, SV *sv, const char *want)
{
    Perl_croak(aTHX_ "Type of field $%s in %" HEKf " must be %s (not %s)",
               S_native_fieldname(aTHX_ klass, i),
               HEKfARG(HvNAME_HEK(klass)), want,
               SvROK(sv) ? SvOBJECT(SvRV(sv)) ? HvNAME(SvSTASH(SvRV(sv))) : "ref"
               : SvNIOK(sv) ? "num" : "str");
}

/*
=for apidoc native_pack

Copies the fields of the object C<obj> of the native class C<klass>
into the C struct or union at C<buf>, which must be at least
C<HvNATIVE_LAYOUT(klass)-E<gt>size> bytes large.
Undefined fields are left as 0.

The numbers are converted to the C types, C<str> fields point to the
string buffer of the perl value, which is shared, not copied.
C<ptr> fields take an integer address, and fields with a C<repr(CPointer)>
class take an object of this class.

=cut
*/
void
Perl_native_pack(pTHX_ HV* klass, AV* obj, char* buf)
{
    const NATIVE_LAYOUT * const layout = HvNATIVE_LAYOUT(klass);
    U16 i;
    PERL_ARGS_ASSERT_NATIVE_PACK;
    assert(layout);
    Zero(buf, layout->size, char);
    for (i=0; i < layout->nfields; i++) {
        const struct native_field * const f = &layout->fields[i];
        SV * const sv = (SSize_t)i <= AvFILLp(obj) ? AvARRAY(obj)[i] : NULL;
        char * const p = buf + f->offset;
        if (!sv)
            continue;
        SvGETMAGIC(sv);
        if (!SvOK(sv))
            continue;
        if (f->type < NATIVE_T_STR
            && !SvNIOK(sv) && !(SvPOK(sv) && looks_like_number(sv)))
            S_native_field_error(aTHX_ klass, i, sv, "a number");
#define NATIVE_ST(t, val) STMT_START { const t v_ = (t)(val); \
                                       Copy(&v_, p, 1, t); } STMT_END
        switch ((native_type_t)f->type) {
        case NATIVE_T_INT:    NATIVE_ST(int, SvIV_nomg(sv)); break;
        case NATIVE_T_UINT:   NATIVE_ST(unsigned int, SvUV_nomg(sv)); break;
        case NATIVE_T_SCHAR:  NATIVE_ST(signed char, SvIV_nomg(sv)); break;
        case NATIVE_T_UCHAR:  NATIVE_ST(unsigned char, SvUV_nomg(sv)); break;
        case NATIVE_T_SHORT:  NATIVE_ST(short, SvIV_nomg(sv)); break;
        case NATIVE_T_USHORT: NATIVE_ST(unsigned short, SvUV_nomg(sv)); break;
        case NATIVE_T_INT32:  NATIVE_ST(I32, SvIV_nomg(sv)); break;
        case NATIVE_T_UINT32: NATIVE_ST(U32, SvUV_nomg(sv)); break;
        case NATIVE_T_INT64:  NATIVE_ST(native_int64_t, SvIV_nomg(sv)); break;
        case NATIVE_T_UINT64: NATIVE_ST(native_uint64_t, SvUV_nomg(sv)); break;
        case NATIVE_T_LONG:   NATIVE_ST(long, SvIV_nomg(sv)); break;
        case NATIVE_T_ULONG:  NATIVE_ST(unsigned long, SvUV_nomg(sv)); break;
        case NATIVE_T_SIZE:   NATIVE_ST(size_t, SvUV_nomg(sv)); break;
        case NATIVE_T_FLOAT:  NATIVE_ST(float, SvNV_nomg(sv)); break;
        case NATIVE_T_DOUBLE: NATIVE_ST(double, SvNV_nomg(sv)); break;
        case NATIVE_T_LONGDOUBLE:
            NATIVE_ST(native_longdouble_t, SvNV_nomg(sv)); break;
        case NATIVE_T_STR:
            if (SvROK(sv))
                S_native_field_error(aTHX_ klass, i, sv, "str");
            NATIVE_ST(char*, SvPV_nomg_nolen(sv));
            break;
        case NATIVE_T_PTR:
            if (SvROK(sv) || !(SvIOK(sv) || looks_like_number(sv)))
                S_native_field_error(aTHX_ klass, i, sv, "an address");
            NATIVE_ST(void*, INT2PTR(void*, SvIV_nomg(sv)));
            break;
        case NATIVE_T_CPOINTER: {
            void *ptr;
            if (!S_native_cpointer(aTHX_ f->klass, sv, &ptr))
                S_native_field_error(aTHX_ klass, i, sv, HvNAME(f->klass));
            NATIVE_ST(void*, ptr);
            break;
        }
        case NATIVE_T_NONE:
        default:
            NOT_REACHED; /* NOTREACHED */
        }
#undef NATIVE_ST
    }
}

/*
=for apidoc native_unpack

Copies the C struct or union at C<buf> into the fields of the object
C<obj> of the native class C<klass>. The reverse of L</native_pack>.

C<str> fields are copied, unless they still point to the string buffer
of the field. A C<NULL> C<str> or C<repr(CPointer)> field is set to undef.
Readonly fields are not changed.

=cut
*/
void
Perl_native_unpack(pTHX_ HV* klass, AV* obj, const char* buf)
{
    const NATIVE_LAYOUT * const layout = HvNATIVE_LAYOUT(klass);
    U16 i;
    PERL_ARGS_ASSERT_NATIVE_UNPACK;
    assert(layout);
    if (AvFILLp(obj) < (SSize_t)layout->nfields - 1) {
        av_extend(obj, layout->nfields - 1);
        AvFILLp(obj) = layout->nfields - 1;
    }
    for (i=0; i < layout->nfields; i++) {
        const struct native_field * const f = &layout->fields[i];
        const char * const p = buf + f->offset;
        SV *sv = AvARRAY(obj)[i];
        if (!sv)
            sv = AvARRAY(obj)[i] = newSV(0);
        else if (SvREADONLY(sv))
            continue;
#define NATIVE_LD(t, set) STMT_START { t v_; Copy(p, &v_, 1, t); \
                                       set(sv, v_); } STMT_END
        switch ((native_type_t)f->type) {
        case NATIVE_T_INT:    NATIVE_LD(int, sv_setiv); break;
        case NATIVE_T_UINT:   NATIVE_LD(unsigned int, sv_setuv); break;
        case NATIVE_T_SCHAR:  NATIVE_LD(signed char, sv_setiv); break;
        case NATIVE_T_UCHAR:  NATIVE_LD(unsigned char, sv_setuv); break;
        case NATIVE_T_SHORT:  NATIVE_LD(short, sv_setiv); break;
        case NATIVE_T_USHORT: NATIVE_LD(unsigned short, sv_setuv); break;
        case NATIVE_T_INT32:  NATIVE_LD(I32, sv_setiv); break;
        case NATIVE_T_UINT32: NATIVE_LD(U32, sv_setuv); break;
        case NATIVE_T_INT64:  NATIVE_LD(native_int64_t, sv_setiv); break;
        case NATIVE_T_UINT64: NATIVE_LD(native_uint64_t, sv_setuv); break;
        case NATIVE_T_LONG:   NATIVE_LD(long, sv_setiv); break;
        case NATIVE_T_ULONG:  NATIVE_LD(unsigned long, sv_setuv); break;
        case NATIVE_T_SIZE:   NATIVE_LD(size_t, sv_setuv); break;
        case NATIVE_T_FLOAT:  NATIVE_LD(float, sv_setnv); break;
        case NATIVE_T_DOUBLE: NATIVE_LD(double, sv_setnv); break;
        case NATIVE_T_LONGDOUBLE: NATIVE_LD(native_longdouble_t, sv_setnv); break;
        case NATIVE_T_STR: {
            const char *s;
            Copy(p, &s, 1, const char*);
            if (SvPOK(sv) && SvPVX_const(sv) == s)
                break; /* unchanged */
            if (s)
                sv_setpv(sv, s);
            else
                sv_setsv(sv, &PL_sv_undef);
            break;
        }
        case NATIVE_T_PTR: {
            void *ptr;
            Copy(p, &ptr, 1, void*);
            sv_setiv(sv, PTR2IV(ptr));
            break;
        }
        case NATIVE_T_CPOINTER: {
            void *ptr, *old;
            Copy(p, &ptr, 1, void*);
            if (S_native_cpointer(aTHX_ f->klass, sv, &old) && SvOK(sv) && old == ptr)
                break; /* unchanged */
            if (ptr) {
                SV * const rv = sv_2mortal(native_new(f->klass));
                sv_setiv(AvARRAY((AV*)SvRV(rv))[0], PTR2IV(ptr));
                sv_setsv(sv, rv);
            }
            else
                sv_setsv(sv, &PL_sv_undef);
            break;
        }
        case NATIVE_T_NONE:
        default:
            NOT_REACHED; /* NOTREACHED */
        }
#undef NATIVE_LD
        SvSETMAGIC(sv);
    }
}

/*
=for apidoc native_new

Returns a new object of the native class C<klass>, with all fields undef.
A C<repr(CPointer)> object has one field with the C pointer as integer.

=cut
*/
SV*
Perl_native_new(pTHX_ HV* klass)
{
    const NATIVE_LAYOUT * const layout = HvNATIVE_LAYOUT(klass);
    AV * const av = newAV();
    const SSize_t n = layout && layout->nfields ? layout->nfields : 1;
    SSize_t i;
    PERL_ARGS_ASSERT_NATIVE_NEW;
    av_extend(av, n-1);
    for (i=0; i < n; i++)
        AvARRAY(av)[i] = newSV(0);
    AvFILLp(av) = n-1;
    AvSHAPED_on(av);
    return sv_bless(newRV_noinc((SV*)av), klass);
}

/* The native class of a class name argument, or croak */
static HV*
S_native_class_arg(pTHX_ CV* cv, SV* sv)
{
    HV *klass = NULL;
    if (SvROK(sv) && SvOBJECT(SvRV(sv)))
        klass = SvSTASH(SvRV(sv));
    else if (SvPOK(sv))
        klass = gv_stashsv(sv, 0);
    if (!klass || !HvNATIVE(klass) || !HvNATIVE_LAYOUT(klass))
        croak_xs_usage(cv, "native class");
    return klass;
}

/*
  ffi::sizeof(CLASS)
  Returns the size of the C struct or union of a native class, or the
  size of a pointer for a repr(CPointer) class.
*/
XS_EXTERNAL(XS_ffi_sizeof)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "native class");
    ST(0) = sv_2mortal(newSVuv(
                HvNATIVE_LAYOUT(S_native_class_arg(aTHX_ cv, ST(0)))->size));
    XSRETURN(1);
}

/*
  ffi::offsetof(CLASS, FIELDNAME)
  Returns the offset of the field in the C struct or union of a native
  class, or undef if the class has no such field.
*/
XS_EXTERNAL(XS_ffi_offsetof)
{
    dXSARGS;
    HV *klass;
    STRLEN len;
    const char *name;
    int ix;
    if (items != 2)
        croak_xs_usage(cv, "native class, fieldname");
    klass = S_native_class_arg(aTHX_ cv, ST(0));
    name = SvPV_const(ST(1), len);
    if (len && *name == '$') {
        name++;
        len--;
    }
    ix = field_search(klass, name, SvUTF8(ST(1)) ? -(I32)len : (I32)len, NULL);
    if (ix < 0 || ix >= HvNATIVE_LAYOUT(klass)->nfields)
        XSRETURN_UNDEF;
    ST(0) = sv_2mortal(newSVuv(HvNATIVE_LAYOUT(klass)->fields[ix].offset));
    XSRETURN(1);
}

/* ffi helpers */

/* compile-time */

#if defined(USE_FFI) && !defined(PERL_IS_MINIPERL)
static ffi_type*
S_prep_sig(pTHX_ const char *name, int l)
{
    if (l>6 && memEQc(name, "main::")) {
        name += 6;
        l -= 6;
    }
    if (l == 3) {
        if (memEQc(name, "int") ||
            memEQc(name, "Int")) {
            return &ffi_type_sint;
        }
        else if (memEQc(name, "str") ||
                 memEQc(name, "Str") ||
               /*memEQc(name, "uni") ||
                 memEQc(name, "Uni") || */
                 memEQc(name, "ptr")) {
            return &ffi_type_pointer;
        }
        else if (memEQc(name, "num") ||
                 memEQc(name, "Num")) {
            return &ffi_type_double;
        }
    }
    else if (l == 4) {
        if (memEQc(name, "void")) {
            return &ffi_type_void;
        }
        else if (memEQc(name, "long")) {
            return &ffi_type_slong;
        }
        else if (memEQc(name, "uint") ||
                 memEQc(name, "UInt")) {
            return &ffi_type_uint;
        }
        else if (memEQc(name, "char") ||
                 memEQc(name, "int8")) {
            return &ffi_type_schar;
        }
        else if (memEQc(name, "bool")) {
            return &ffi_type_schar;
        }
        else if (memEQc(name, "byte")) {
            return &ffi_type_uchar;
        }
        /*
        else if (memEQc(name, "wchar")) {
            return &ffi_type_pointer;
        }
        */
    } else if (l == 5) {
        if (memEQc(name, "int32")) {
            return &ffi_type_sint32;
        }
        else if (memEQc(name, "int16")) {
            return &ffi_type_sint16;
        }
        else if (memEQc(name, "int64")) {
            return &ffi_type_sint64;
        }
        else if (memEQc(name, "uint8")) {
            return &ffi_type_uint8;
        }
        else if (memEQc(name, "ulong")) {
            return &ffi_type_ulong;
        }
        else if (memEQc(name, "float") ||
                 memEQc(name, "num32")) {
            return &ffi_type_float;
        }
        else if (memEQc(name, "num64")) {
            return &ffi_type_double;
        }
    } else if (l == 6) {
        if (memEQc(name, "uint32")) {
            return &ffi_type_uint32;
        }
        else if (memEQc(name, "uint16")) {
            return &ffi_type_uint16;
        }
        else if (memEQc(name, "uint64")) {
            /* TODO: on 32bit check overflow => Math::BigInt */
            return &ffi_type_uint64;
        }
        else if (memEQc(name, "size_t")) {
            return sizeof(size_t) == 8 ? &ffi_type_uint64 : &ffi_type_uint32;
        }
        else if (memEQc(name, "double")) {
            return &ffi_type_double;
        }
    } else {
        if (memEQs(name, l, "longlong")) {
            return &ffi_type_sint64;
        }
        if (memEQs(name, l, "longdouble")) {
#ifdef ffi_type_longdouble
            return &ffi_type_longdouble;
#else
            return &ffi_type_double;
#endif
        }
        else if (memEQs(name, l, "OpaquePointer") ||
                 memEQs(name, l, "Pointer")) {
            return &ffi_type_pointer;
        }
    }
    {   /* native classes are passed and returned as pointer */
        HV * const klass = gv_stashpvn(name, l, 0);
        if (klass && HvNATIVE(klass))
            return &ffi_type_pointer;
    }
    Perl_ck_warner_d(aTHX_ packWARN(WARN_FFI),
                     "Unknown ffi return type :%s, assume :void", name);
    return &ffi_type_void;
}
#endif

/*
=for apidoc prep_cif

Prepare the compile-time argument and return types and arity for an
extern sub for C<ffi_prep_cif()>.

See C<man ffi_prep_cif>.
=cut
*/
static void
S_prep_cif(pTHX_ CV* cv, const char *nativeconv, const char *encoded)
{
#define PAD_NAME(pad_ix) padnamelist_fetch(namepad, pad_ix)
#if defined(USE_FFI) && !defined(PERL_IS_MINIPERL)
    UNOP_AUX *sigop = CvSIGOP(cv);
    ffi_cif* cif;
    unsigned int i;
    PADNAMELIST *namepad = PadlistNAMES(CvPADLIST(cv));
    PADNAME *argname;
    UV  actions;
    PADOFFSET pad_ix = 0;
    unsigned int num_args = 0;
   
    /* sub func() :native has no sigop */
    UNOP_AUX_item *items = sigop ? sigop->op_aux : NULL;
    /* alloca? ffi_prep_cif does not copy the ret and argtypes,
       so we need it on the heap. */
    ffi_type **argtypes;
    ffi_type *rtype;
    ffi_status status;
    ffi_abi abi = FFI_DEFAULT_ABI;
    PERL_ARGS_ASSERT_PREP_CIF;

    PERL_UNUSED_ARG(encoded);
    if (!CvXFFI(cv)) { /* miniperl */
        return;
    }
    if (LIKELY(sigop)) {
        const UV   params      = items[0].uv;
        const UV   mand_params = params >> 16;
        const UV   opt_params  = params & ((1<<15)-1);
        /*const bool slurpy      = cBOOL((params >> 15) & 1);*/
        num_args = mand_params + opt_params;
    }

#define CHK_ABI(conv)                    \
        if (strEQc(nativeconv, #conv)) { \
            abi = FFI_ ## conv;          \
        } else
    
    if (nativeconv && *nativeconv) {
#ifdef HAVE_FFI_SYSV
        CHK_ABI(SYSV)
#endif
#ifdef HAVE_FFI_UNIX64
        CHK_ABI(UNIX64)
#endif
#ifdef HAVE_FFI_WIN64
        CHK_ABI(WIN64)
#endif
#ifdef HAVE_FFI_STDCALL
        CHK_ABI(STDCALL)
#endif
#ifdef HAVE_FFI_THISCALL
        CHK_ABI(THISCALL)
#endif
#ifdef HAVE_FFI_FASTCALL
        CHK_ABI(FASTCALL)
#endif
#ifdef HAVE_FFI_MS_CDECL
        CHK_ABI(MS_CDECL)
#endif
#ifdef HAVE_FFI_PASCAL
        CHK_ABI(PASCAL)
#endif
#ifdef HAVE_FFI_REGISTER
        CHK_ABI(REGISTER)
#endif
#ifdef HAVE_FFI_VFP
        CHK_ABI(VFP)
#endif
#ifdef HAVE_FFI_O32
        CHK_ABI(O32)
#endif
#ifdef HAVE_FFI_N32
        CHK_ABI(N32)
#endif
#ifdef HAVE_FFI_N64
        CHK_ABI(N64)
#endif
#ifdef HAVE_FFI_O32_SOFT_FLOAT
        CHK_ABI(O32_SOFT_FLOAT)
#endif
#ifdef HAVE_FFI_N32_SOFT_FLOAT
        CHK_ABI(N32_SOFT_FLOAT)
#endif
#ifdef HAVE_FFI_N64_SOFT_FLOAT
        CHK_ABI(N64_SOFT_FLOAT)
#endif
#ifdef HAVE_FFI_AIX
        CHK_ABI(AIX)
#endif
#ifdef HAVE_FFI_DARWIN
        CHK_ABI(DARWIN)
#endif
#ifdef HAVE_FFI_COMPAT_SYSV
        CHK_ABI(COMPAT_SYSV)
#endif
#ifdef HAVE_FFI_COMPAT_GCC_SYSV
        CHK_ABI(COMPAT_GCC_SYSV)
#endif
#ifdef HAVE_FFI_COMPAT_LINUX64
        CHK_ABI(COMPAT_LINUX64)
#endif
#ifdef HAVE_FFI_COMPAT_LINUX
        CHK_ABI(COMPAT_LINUX)
#endif
#ifdef HAVE_FFI_COMPAT_LINUX_SOFT_FLOAT
        CHK_ABI(COMPAT_LINUX_SOFT_FLOAT)
#endif
#ifdef HAVE_FFI_V9
        CHK_ABI(V9)
#endif
#ifdef HAVE_FFI_V8
        CHK_ABI(V8)
#endif
        if (strEQc(nativeconv, "DEFAULT"))
            abi = FFI_DEFAULT_ABI;
        else
            Perl_croak(aTHX_ "Illegal :nativeconv(%s) argument", nativeconv);
    }

    cif = (ffi_cif*)safemalloc(sizeof(ffi_cif));
    argtypes = (ffi_type**)safemalloc((num_args ? num_args : 1)
                                      * sizeof(ffi_type*));

    /* walk sigs to perform compile-time type checks: sample long labs(long) */
    argname = PAD_NAME(0);
    if (argname && PadnameTYPE(argname)) {
        HV *type = PadnameTYPE(argname);
        rtype = S_prep_sig(aTHX_ HvNAME(type), HvNAMELEN(type));
    } else {
        rtype = &ffi_type_void;
    }
    if (!num_args) {
        status = ffi_prep_cif(cif, abi, 0, rtype, NULL);
        if (status != FFI_OK) {
            Safefree(cif);
            Safefree(argtypes);
            CvFFILIB(cv) = 0;
            Perl_croak(aTHX_ "ffi_prep_cif error %d: %s at %s, line %d",
                   status,
                   status == 1 ? "bad typedef"
                     : status == 2 ? "bad ABI"
                     : "", __FILE__, __LINE__);
        }
        Safefree(argtypes);
        CvFFILIB(cv) = PTR2IV(cif);
        CvFFILIB_HANDLE_off(cv);
        return;
    }

    actions = (++items)->uv;
    for (i=0; i<num_args; i++) {
        UV action = actions & SIGNATURE_ACTION_MASK;
        if (action == SIGNATURE_reload) {
            actions = (++items)->uv;
            action = actions & SIGNATURE_ACTION_MASK;
        } else if (action == SIGNATURE_padintro) {
            UV data = (++items)->uv;
            /*UV varcount = data & OPpPADRANGE_COUNTMASK;*/
            pad_ix = data >> OPpPADRANGE_COUNTSHIFT;
            /*padp = &(PAD_SVl(pad_ix));*/
            actions >>= SIGNATURE_SHIFT;
            action = actions & SIGNATURE_ACTION_MASK;
        }
        argname = PAD_NAME(pad_ix);
        switch (action) {
        case SIGNATURE_arg:
            if (UNLIKELY(actions & SIGNATURE_FLAG_ref)) {
                /* ffi(\$i :int) semantics: pointer to int? */
                argtypes[i] = &ffi_type_pointer;
                /* Perl_c roak(aTHX_ "Illegal ref argument for extern sub");*/
            }
            items--; /* fall thru */
        case SIGNATURE_arg_default_iv:
        case SIGNATURE_arg_default_const:
        case SIGNATURE_arg_default_padsv:
        case SIGNATURE_arg_default_gvsv:
            items++; /* the default sv/gv, fall thru */
        case SIGNATURE_arg_default_op:
        case SIGNATURE_arg_default_none:
        case SIGNATURE_arg_default_undef:
        case SIGNATURE_arg_default_0:
        case SIGNATURE_arg_default_1:
            /*arg++;*/
            if (argname && PadnameTYPE(argname)) {
                HV *type = PadnameTYPE(argname);
                /* ffi(\$i :int) semantics: pointer to int? */
                if (UNLIKELY(actions & SIGNATURE_FLAG_ref)) {
                    argtypes[i] = &ffi_type_pointer;
                } else {
                    argtypes[i] = S_prep_sig(aTHX_ HvNAME(type), HvNAMELEN(type));
                }
            } else {
                Safefree(cif);
                Safefree(argtypes);
                CvFFILIB(cv) = 0;
                Perl_croak(aTHX_ "Missing type for extern sub argument %s",
                           PadnamePV(argname));
                return;
            }
            if (UNLIKELY(actions & SIGNATURE_FLAG_skip)) {
                items--;
                break;
            }
            /*
            if (UNLIKELY(action != SIGNATURE_arg)) {
                DEBUG_kv(Perl_deb(aTHX_
                    "ck_sig: default action=%d (default ignored)\n", (int)action));
                optional = TRUE;
                if (actions & SIGNATURE_FLAG_ref) {
                    Perl_croak(aTHX_ "Reference parameter cannot take default value");
                }
            }*/
        }
        pad_ix++;
    }

    status = ffi_prep_cif(cif, abi, num_args, rtype, argtypes);
    if (status != FFI_OK) {
        Safefree(cif);
        Safefree(argtypes);
        CvFFILIB(cv) = 0;
        Perl_croak(aTHX_ "ffi_prep_cif error %d: %s at %s, line %d",
                   status,
                   status == 1 ? "bad typedef"
                     : status == 2 ? "bad ABI"
                     : "", __FILE__, __LINE__);
        return;
    }
    CvFFILIB(cv) = PTR2IV(cif);
    CvFFILIB_HANDLE_off(cv);

#else /* USE_FFI */
    PERL_UNUSED_ARG(cv);
    PERL_UNUSED_ARG(nativeconv);
    PERL_UNUSED_ARG(encoded);
    /*Perl_w arner(aTHX_ packWARN(WARN_SYNTAX),
                  "ffi not available");*/
#endif
}

#if defined(USE_FFI) && !defined(PERL_IS_MINIPERL)
/* The padname of the extern sub argument i, all args are named */
static PADNAME *
S_ffi_argname(pTHX_ CV* cv, const unsigned int i)
{
    UNOP_AUX_item *items = CvSIGOP(cv)->op_aux;
    if ((items[1].uv & SIGNATURE_ACTION_MASK) == SIGNATURE_padintro)
        return padnamelist_fetch(PadlistNAMES(CvPADLIST(cv)),
                   (items[2].uv >> OPpPADRANGE_COUNTSHIFT) + i);
    return NULL;
}

static bool
S_ffi_is_str(HV *type)
{
    const char *name = type ? HvNAME(type) : NULL;
    if (!name)
        return FALSE;
    if (memBEGINs(name, HvNAMELEN(type), "main::"))
        name += 6;
    return strEQc(name, "str") || strEQc(name, "Str");
}

static void
S_ffi_argtype_error(pTHX_ CV* cv, const unsigned int i, SV *sv)
    __attribute__noreturn__;

static void
S_ffi_argtype_error(pTHX_ CV* cv, const unsigned int i, SV *sv)
{
    PADNAME * const argname = S_ffi_argname(aTHX_ cv, i);
    HV * const type = argname ? PadnameTYPE(argname) : NULL;
    Perl_croak(aTHX_ "Type of arg %s to %" SVf " must be %s (not %s)",
               argname ? PadnamePV(argname) : "",
               SVfARG(cv_name(cv,NULL,CV_NAME_NOMAIN)),
               type ? HvNAME(type) : "declared",
               !SvOK(sv) ? "undef"
               : SvROK(sv) ? SvOBJECT(SvRV(sv)) ? HvNAME(SvSTASH(SvRV(sv))) : "ref"
               : SvNIOK(sv) ? "num" : "str");
}

/* The native class of the pointer argument i, or NULL */
static HV *
S_ffi_native_argclass(pTHX_ CV* cv, const unsigned int i)
{
    PADNAME * const argname = S_ffi_argname(aTHX_ cv, i);
    HV * const type = argname ? PadnameTYPE(argname) : NULL;
    return type && HvNATIVE(type) ? type : NULL;
}
#endif

/*
=for apidoc prep_ffi_sig

Check the given arguments for arity and type, convert them to the
declared C types into C<argstore>, and point the C<argvalues> array to them.
Both arrays need C<num_args> elements.
Similar to C<pp_signature>, just matching ffi types to libffi,
not coretypes to perl types.

The ffi_cif at CvFFLIB(cv) contains information describing the data
types, sizes and alignments of the arguments to and return value from
fn. See C<man ffi_call>.

Numeric args need a number, C<str> args a string, which is passed
shared, not copied. Other pointer args accept a string, an integer
address or undef as NULL.

=cut
*/
void
Perl_prep_ffi_sig(pTHX_ CV* cv, const unsigned int num_args, SV** argp,
                  void **argvalues, perl_ffi_value *argstore)
{
    UNOP_AUX *sigop = CvSIGOP(cv);
    UV   params      = sigop->op_aux[0].uv;
    UV   mand_params = params >> 16;
    UV   opt_params  = params & ((1<<15)-1);
    bool slurpy      = cBOOL((params >> 15) & 1);
#if defined(USE_FFI) && !defined(PERL_IS_MINIPERL)
    const ffi_cif *cif = INT2PTR(ffi_cif*, CvFFILIB(cv));
    unsigned int i;
#endif
    PERL_ARGS_ASSERT_PREP_FFI_SIG;

    if (UNLIKELY(num_args < mand_params)) {
	/* diag_listed_as: Not enough arguments for %s */
        Perl_croak(aTHX_ "Not enough arguments for %s%s%s %" SVf ". Want: %" UVuf
                   ", but got: %u",
                   CvDESC3(cv),
                   SVfARG(cv_name(cv,NULL,CV_NAME_NOMAIN)),
                   mand_params, num_args);
    }
    if (UNLIKELY(!slurpy && num_args > mand_params + opt_params)) {
        if (opt_params)
            /* diag_listed_as: Too many arguments for %s */
            Perl_croak(aTHX_ "Too many arguments for %s%s%s %" SVf ". Want: %" UVuf "-%" UVuf
                       ", but got: %u",
                       CvDESC3(cv),
                       SVfARG(cv_name(cv,NULL,CV_NAME_NOMAIN)),
                       mand_params, mand_params + opt_params, num_args);
        else
            /* diag_listed_as: Too many arguments for %s */
            Perl_croak(aTHX_ "Too many arguments for %s%s%s %" SVf ". Want: %" UVuf
                       ", but got: %u",
                       CvDESC3(cv),
                       SVfARG(cv_name(cv,NULL,CV_NAME_NOMAIN)),
                       mand_params, num_args);
    }
#if defined(USE_FFI) && !defined(PERL_IS_MINIPERL)
    /* The default values of optional args are not passed yet */
    if (UNLIKELY(num_args < cif->nargs)) {
	/* diag_listed_as: Not enough arguments for %s */
        Perl_croak(aTHX_ "Not enough arguments for %s%s%s %" SVf ". Want: %u"
                   ", but got: %u",
                   CvDESC3(cv),
                   SVfARG(cv_name(cv,NULL,CV_NAME_NOMAIN)),
                   cif->nargs, num_args);
    }
    for (i=0; i < cif->nargs; i++) {
        SV * const sv = argp[i];
        perl_ffi_value * const v = &argstore[i];
        const unsigned short type = cif->arg_types[i]->type;

        SvGETMAGIC(sv);
        if (type == FFI_TYPE_POINTER) {
            HV * const klass = SvROK(sv) || !SvOK(sv)
                ? S_ffi_native_argclass(aTHX_ cv, i) : NULL;
            if (klass) {
                /* a native class object is passed as pointer to its C struct */
                SV * const obj = SvOK(sv) ? SvRV(sv) : NULL;
                if (!obj)
                    v->p = NULL;
                else if (!SvOBJECT(obj) || SvSTASH(obj) != klass
                         || SvTYPE(obj) != SVt_PVAV)
                    S_ffi_argtype_error(aTHX_ cv, i, sv);
                else if (HvNATIVE(klass) == HvAUXf_CPOINTER) {
                    if (!S_native_cpointer(aTHX_ klass, sv, &v->p))
                        S_ffi_argtype_error(aTHX_ cv, i, sv);
                }
                else {
                    /* the C function may change it: copied back in post_ffi_sig */
                    SV * const buf = sv_2mortal(
                        newSV(HvNATIVE_LAYOUT(klass)->size + 1));
                    native_pack(klass, (AV*)obj, SvPVX(buf));
                    v->p = SvPVX(buf);
                }
            }
            else if (SvPOK(sv))
                v->p = SvPVX(sv);
            else if (SvSTRING_OVERLOAD(sv)) {
                /* an object with a "" overload is passed as its
                   stringification. [cperl #439] */
                SV * const str = sv_newmortal();
                sv_copypv_nomg(str, sv);
                v->p = SvPVX(str);
            }
            else {
                /* only other pointers than str accept NULL or an address */
                PADNAME * const argname = S_ffi_argname(aTHX_ cv, i);
                if (SvROK(sv) || !argname
                    || S_ffi_is_str(PadnameTYPE(argname)))
                    S_ffi_argtype_error(aTHX_ cv, i, sv);
                else if (!SvOK(sv))
                    v->p = NULL;
                else if (SvIOK(sv))
                    v->p = INT2PTR(void*, SvIVX(sv));
                else
                    S_ffi_argtype_error(aTHX_ cv, i, sv);
            }
        }
        else {
            if (!SvNIOK(sv) && !(SvPOK(sv) && looks_like_number(sv)))
                S_ffi_argtype_error(aTHX_ cv, i, sv);
            switch (type) {
            case FFI_TYPE_FLOAT:  v->f = (float)SvNV_nomg(sv); break;
            case FFI_TYPE_DOUBLE: v->d = (double)SvNV_nomg(sv); break;
#if FFI_TYPE_LONGDOUBLE != FFI_TYPE_DOUBLE && defined(HAS_LONG_DOUBLE)
            case FFI_TYPE_LONGDOUBLE: v->ld = (long double)SvNV_nomg(sv); break;
#endif
            case FFI_TYPE_INT:    v->i   = (int)SvIV_nomg(sv); break;
            case FFI_TYPE_SINT8:  v->i8  = (I8)SvIV_nomg(sv);  break;
            case FFI_TYPE_UINT8:  v->u8  = (U8)SvUV_nomg(sv);  break;
            case FFI_TYPE_SINT16: v->i16 = (I16)SvIV_nomg(sv); break;
            case FFI_TYPE_UINT16: v->u16 = (U16)SvUV_nomg(sv); break;
            case FFI_TYPE_SINT32: v->i32 = (I32)SvIV_nomg(sv); break;
            case FFI_TYPE_UINT32: v->u32 = (U32)SvUV_nomg(sv); break;
#ifdef HAS_QUAD
            case FFI_TYPE_SINT64: v->i64 = (I64)SvIV_nomg(sv); break;
            case FFI_TYPE_UINT64: v->u64 = (U64)SvUV_nomg(sv); break;
#endif
            default:
                S_ffi_argtype_error(aTHX_ cv, i, sv);
            }
        }
        argvalues[i] = v;
    }
#else
    PERL_UNUSED_ARG(argp);
    PERL_UNUSED_ARG(argvalues);
    PERL_UNUSED_ARG(argstore);
#endif
}

/*
=for apidoc post_ffi_sig

After the ffi call copy back the C structs of the native class object
arguments into the objects, as the C function may have changed them.

=cut
*/
void
Perl_post_ffi_sig(pTHX_ CV* cv, const unsigned int num_args, SV** argp,
                  const perl_ffi_value *argstore)
{
#if defined(USE_FFI) && !defined(PERL_IS_MINIPERL)
    const ffi_cif *cif = INT2PTR(ffi_cif*, CvFFILIB(cv));
    unsigned int i;
    PERL_ARGS_ASSERT_POST_FFI_SIG;
    for (i=0; i < cif->nargs && i < num_args; i++) {
        SV * const sv = argp[i];
        if (cif->arg_types[i]->type == FFI_TYPE_POINTER && SvROK(sv)
            && argstore[i].p) {
            HV * const klass = S_ffi_native_argclass(aTHX_ cv, i);
            if (klass && HvNATIVE(klass) != HvAUXf_CPOINTER)
                native_unpack(klass, (AV*)SvRV(sv), (const char*)argstore[i].p);
        }
    }
#else
    PERL_ARGS_ASSERT_POST_FFI_SIG;
    PERL_UNUSED_ARG(cv);
    PERL_UNUSED_ARG(num_args);
    PERL_UNUSED_ARG(argp);
    PERL_UNUSED_ARG(argstore);
#endif
}

/*
=for apidoc prep_ffi_ret

Translate the ffi_call return value at C<rvalue> to a new mortal perl
value at C<*sp>, or pop it for :void.
The types were declared as sub attribute, defaulting to :void,
same as perl6.

Via use ffi there are more types than coretypes supported:
void, ptr, float, double, long,
ulong, char, byte (U8), int8, int16, int64, uint8, uint16, uint32, uint64,
longlong, num32, num64, longdouble, bool, size_t, Pointer, OpaquePointer (deprecated),
but they need a declaration via C<use ffi>.

A :str return value is copied, NULL is returned as undef.
Other pointers are returned as integer address.

=cut
*/
void
Perl_prep_ffi_ret(pTHX_ CV* cv, SV** sp, const perl_ffi_value *rvalue)
{
#if defined(USE_FFI) && !defined(PERL_IS_MINIPERL)
    const ffi_cif *cif = INT2PTR(ffi_cif*, CvFFILIB(cv));
    /* libffi widens integral return values narrower than ffi_arg */
    const ffi_sarg sret = *(const ffi_sarg*)rvalue;
    const ffi_arg  uret = *(const ffi_arg*)rvalue;
    SV *ret;
    PERL_ARGS_ASSERT_PREP_FFI_RET;

    switch (cif->rtype->type) {
    case FFI_TYPE_INT:    ret = newSViv((IV)(int)sret); break;
    case FFI_TYPE_SINT8:  ret = newSViv((IV)(I8)sret);  break;
    case FFI_TYPE_UINT8:  ret = newSVuv((UV)(U8)uret);  break;
    case FFI_TYPE_SINT16: ret = newSViv((IV)(I16)sret); break;
    case FFI_TYPE_UINT16: ret = newSVuv((UV)(U16)uret); break;
    case FFI_TYPE_SINT32: ret = newSViv((IV)(I32)sret); break;
    case FFI_TYPE_UINT32: ret = newSVuv((UV)(U32)uret); break;
#ifdef HAS_QUAD
# if IVSIZE >= 8
    case FFI_TYPE_SINT64: ret = newSViv((IV)rvalue->i64); break;
    case FFI_TYPE_UINT64: ret = newSVuv((UV)rvalue->u64); break;
# else
    case FFI_TYPE_SINT64: ret = newSVnv((NV)rvalue->i64); break;
    case FFI_TYPE_UINT64: ret = newSVnv((NV)rvalue->u64); break;
# endif
#endif
    case FFI_TYPE_FLOAT:  ret = newSVnv((NV)rvalue->f); break;
    case FFI_TYPE_DOUBLE: ret = newSVnv((NV)rvalue->d); break;
#if FFI_TYPE_LONGDOUBLE != FFI_TYPE_DOUBLE && defined(HAS_LONG_DOUBLE)
    case FFI_TYPE_LONGDOUBLE: ret = newSVnv((NV)rvalue->ld); break;
#endif
    case FFI_TYPE_POINTER: {
        HV * const rtype = PadnameTYPE(padnamelist_fetch(
                                           PadlistNAMES(CvPADLIST(cv)), 0));
        if (rtype && HvNATIVE(rtype)) {
            /* A pointer to a C struct is copied into a new object.
               A repr(CPointer) object keeps the pointer. */
            if (!rvalue->p) {
                *sp = &PL_sv_undef;
                return;
            }
            ret = native_new(rtype);
            if (HvNATIVE(rtype) == HvAUXf_CPOINTER)
                sv_setiv(AvARRAY((AV*)SvRV(ret))[0], PTR2IV(rvalue->p));
            else
                native_unpack(rtype, (AV*)SvRV(ret), (const char*)rvalue->p);
        }
        else if (S_ffi_is_str(rtype)) {
            /* TODO encoded layer, as ffienc magic: utf8, ucs2 */
            const char * const s = (const char *)rvalue->p;
            if (!s) {
                *sp = &PL_sv_undef;
                return;
            }
            ret = newSVpvn(s, strlen(s));
        }
        else
            ret = newSViv(PTR2IV(rvalue->p));
        break;
    }
    default: /* :void. prep_cif knows no other types */
        PL_stack_sp--;
        return;
    }
    *sp = sv_2mortal(ret);
#else
    PERL_ARGS_ASSERT_PREP_FFI_RET;
    PERL_UNUSED_ARG(cv);
    PERL_UNUSED_ARG(sp);
    PERL_UNUSED_ARG(rvalue);
    PL_stack_sp--;
#endif
}

/* ffi helper to find the c symbol */
static void
S_find_symbol(pTHX_ CV* cv, char *name)
{
    dSP;
    SV *pv = name ? newSVpvn_flags(name,strlen(name),SVs_TEMP)
                  : cv_name(cv, NULL, CV_NAME_NOTQUAL);
    CV *dl_find_symbol = get_cvs("DynaLoader::dl_find_symbol", 0);
    int nret;
    /* can be NULL, searches all libs then */
    IV handle = (CvFFILIB(cv) && CvFFILIB_HANDLE(cv))
        ? INT2PTR(IV,CvFFILIB(cv)) : INT2PTR(IV,RTLD_DEFAULT);

    if (!dl_find_symbol) {
        if (CvFFILIB_HANDLE(cv)) CvFFILIB(cv) = 0;
        CvXFFI(cv) = NULL;
        /* Perl_ck_w arner(aTHX_ packWARN(WARN_FFI), "no ffi without DynaLoader"); */
        return; /* miniperl */
    }
    /* still slabbed PL_compcv? */
    if (CvSLABBED(cv) && cv == PL_compcv && CvFFILIB(cv))
        handle = INT2PTR(IV,RTLD_DEFAULT);
#ifdef WIN32
    /* GetProcAddress(NULL, "foo") will fail.
       if name dl_load_file already tried GetModuleHandle() and dl_find_symbol_anywhere,
       unless we came from find_native(cv, NULL) */
    if (!handle) {
        /* Try GetModuleHandle() for some loaded DLL's. dl_find_symbol_anywhere only tries all dynaloaded
           dl_librefs, but not cperl.dll nor libc */
        if (CvFFILIB_HANDLE(cv)) CvFFILIB(cv) = 0;
        return;
    }
#endif

    SPAGAIN;
    PUSHMARK(SP);
    mXPUSHs(newSViv(handle));
    XPUSHs(pv);
    mXPUSHs(newSViv(1)); /* ignore error. supported by cperl and newer perl5's */
    PUTBACK;
    nret = call_sv((SV*)dl_find_symbol, G_SCALAR);
    SPAGAIN;
    if (nret == 1 && SvIOK(TOPs)) {
#ifdef __cplusplus
        XSUBADDR_t ptr = INT2PTR(XSUBADDR_t, POPi);
        memcpy(&CvXFFI(cv), &ptr, sizeof(XSUBADDR_t));
#else
        CvXFFI(cv) = INT2PTR(void (*)(void), POPi);
#endif
        DEBUG_v(PerlIO_printf(Perl_debug_log, "CvXFFI(%s)=0x%" UVxf "\n", SvPVX(pv), INT2PTR(UV, CvXFFI(cv))));
        CvSLABBED_off(cv);
    }
}

/* ffi helper to find a shared library handle */
static void
S_find_native(pTHX_ CV* cv, char *libname)
{
    dSP;
    int nret;
    CvEXTERN_on(cv);
    if (libname) { /* void *libref = dl_load_file(SvPVX(pv)); */
        CV *dl_load_file = get_cvs("DynaLoader::dl_load_file", 0);
        SV *pv = newSVpvn_flags(libname,strlen(libname),SVs_TEMP);
        if (!dl_load_file) {
            /* Perl_ck_w arner(aTHX_ packWARN(WARN_FFI), "no ffi without DynaLoader"); */
            return; /* miniperl */
        }

        SPAGAIN;
        PUSHMARK(SP);
        XPUSHs(pv);
        PUTBACK;
        nret = call_sv((SV*)dl_load_file, G_SCALAR);
        SPAGAIN;
        if (nret == 1 && SvIOK(TOPs)) {
            CvFFILIB(cv) = POPi;
            CvFFILIB_HANDLE_on(cv);
        }
        else
            CvFFILIB(cv) = 0;

        /* On some platforms an empty library handle works.
           Searches all loaded shared libs, not just the our XS dynaloaded libs */
        S_find_symbol(aTHX_ cv, NULL);
    } else {
        CvFFILIB(cv) = 0;
    }

    if (!libname && !CvFFILIB(cv)) {
        /* Desperation: lib not found,
           or no libname provided, and not found by dlopen(0) */
        CV *dl_find_symbol_anywhere = get_cvs("DynaLoader::dl_find_symbol_anywhere", 0);
        SV *symname;
        if (!dl_find_symbol_anywhere) {
            /* Perl_ck_w arner(aTHX_ packWARN(WARN_FFI), "no ffi without DynaLoader"); */
            return; /* miniperl */
        }

        if (!libname) {
            S_find_symbol(aTHX_ cv, NULL);
            if (CvXFFI(cv))
                return;
        }
        assert(dl_find_symbol_anywhere);
        symname = cv_name(cv, NULL, CV_NAME_NOTQUAL);

        SPAGAIN;
        PUSHMARK(SP);
        XPUSHs(symname);
        PUTBACK;
        nret = call_sv((SV*)dl_find_symbol_anywhere, G_SCALAR);
        SPAGAIN;
        if (nret == 1 && SvIOK(TOPs)) {
#ifdef __cplusplus
            XSUBADDR_t ptr = INT2PTR(XSUBADDR_t, POPi);
            memcpy(&CvXFFI(cv), &ptr, sizeof(XSUBADDR_t));
#else
            CvXFFI(cv) = INT2PTR(void (*)(void), POPi);
#endif
            DEBUG_v(PerlIO_printf(Perl_debug_log, "CvXFFI(%s)=0x%" UVxf "\n", SvPVX(symname), INT2PTR(UV, CvXFFI(cv))));
            CvSLABBED_off(cv);
        }
    }
}

/* sets the return type of the sub from an attribute naming an existing
   package, as sub f :MyClass */
static bool
S_modify_rettype(pTHX_ CV *cv, const char *name, STRLEN len, U32 utf8)
{
    HV * const typestash = gv_stashpvn(name, len, utf8);
    if (!typestash)
        return FALSE;
    CvTYPED_on(cv);
    CvTYPE_set(cv, typestash);
    return TRUE;
}

/* helper for the default modify handler for builtin attributes */
static int
modify_SV_attributes(pTHX_ SV *sv, SV **retlist, SV **attrlist, int numattrs)
{
    SV *attr;
    int nret;
    bool is_native = FALSE;
    char nativeconv[14];
    char encoded[14];

    nativeconv[0] = '\0';
    encoded[0]    = '\0';
    for (nret = 0 ; numattrs && (attr = *attrlist++); numattrs--) {
	STRLEN len;
	char *name = SvPV(attr, len);
	const bool negated = (*name == '-');

	if (negated) {
	    name++;
	    len--;
	}
	switch (SvTYPE(sv)) {
	case SVt_PVCV:
            /* pure,const,lvalue,method,native,native(,symbol(,prototype(),
               nativeconv(,encoded( */
	    switch ((int)len) {
	    case 4:
		if (memEQc(name, "pure")) {
		    if (negated)
			Perl_croak(aTHX_ "Illegal :-pure attribute");
                    CvPURE_on(sv);
		    goto next_attr;
                }
		break;
	    case 5:
		if (memEQc(name, "const")) {
		    if (negated)
			CvCONST_off(sv);
		    else {
#ifndef USE_CPERL
                        const bool warn = (!CvANON(sv) || CvCLONED(sv))
                                        && !CvCONST(sv);
                        CvCONST_on(sv);
                        if (warn)
                            break;
#else
                        CvCONST_on(sv);
#endif
		    }
		    goto next_attr;
		}
		break;
	    case 6:
		switch (name[3]) {
		case 'l':
		    if (memEQc(name, "lvalue")) {
			bool warn =
			    !CvISXSUB(MUTABLE_CV(sv))
			 && CvROOT(MUTABLE_CV(sv))
			 && !CvLVALUE(MUTABLE_CV(sv)) != negated;
			if (negated)
			    CvFLAGS(MUTABLE_CV(sv)) &= ~CVf_LVALUE;
			else
			    CvFLAGS(MUTABLE_CV(sv)) |= CVf_LVALUE;
			if (warn) break;
                        goto next_attr;
		    }
		    break;
		case 'h':
		    if (memEQc(name, "method")) {
			if (negated)
			    CvFLAGS(MUTABLE_CV(sv)) &= ~CVf_METHOD;
			else {
                            /* cv_method_on(MUTABLE_CV(sv)); */
			    CvFLAGS(MUTABLE_CV(sv)) |= CVf_METHOD;
                        }
                        goto next_attr;
		    }
		    break;
		case 'i':
		    if (memEQc(name, "native")) {
                        CV *cv = MUTABLE_CV(sv);
			if (negated) {
			    CvFLAGS(cv) &= ~CVf_EXTERN;
                            CvFFILIB(cv) = 0;
                            CvXFFI(cv) = NULL;
                        }
			else {
                            is_native = TRUE;
                            S_find_native(aTHX_ cv, NULL);
                        }
                        goto next_attr;
		    }
		    break;
		case 'b':
		    if (memEQc(name, "symbol")) {
			if (negated) {
			    CvFLAGS(MUTABLE_CV(sv)) &= ~CVf_EXTERN;
                            CvXFFI(MUTABLE_CV(sv)) = NULL;
                        }
			else {
                            Perl_croak(aTHX_ ":%s() attribute argument missing", name);
                        }
                        goto next_attr;
		    }
		    break;
		}
		break;
	    default:
		if (len > 10 && memEQc(name, "prototype(")) {
		    SV *proto = newSVpvn(name+10, len-11);
		    HEK *hek = CvNAME_HEK(MUTABLE_CV(sv));
		    SV *subname;
		    if (name[len-1] != ')')
			Perl_croak(aTHX_
                            "Unterminated attribute parameter in attribute list");
                    if (UNLIKELY(CvEXTERN(sv)))
			Perl_croak(aTHX_ "An extern sub may not have a prototype");
		    if (hek)
			subname = sv_2mortal(newSVhek(hek));
		    else
			subname = (SV*)CvGV((const CV *)sv);
		    if (ckWARN(WARN_ILLEGALPROTO)) {
			if (!validate_proto(subname, proto, TRUE, FALSE, FALSE))
                            goto next_attr;
                    }
		    cv_ckproto_len_flags((const CV *)sv, (const GV *)subname,
                                         name+10, len-11, SvUTF8(attr));
		    sv_setpvn(MUTABLE_SV(sv), name+10, len-11);
		    if (SvUTF8(attr)) SvUTF8_on(MUTABLE_SV(sv));
		    goto next_attr;
		}
		else if (len >= 7 && memEQc(name, "native(") && !negated) {
                    /* TODO: sig: libname, version */
                    CV *cv = MUTABLE_CV(sv);
                    is_native = TRUE;
                    if (len == 7 && numattrs>1) {
                        attr = *attrlist++;
                        numattrs--;
                        if (SvPOK(attr))
                            S_find_native(aTHX_ cv, SvPVX(attr));
                        else
                            /* diag_listed_as: Invalid :%s(%s) attribute argument type */
                            Perl_croak(aTHX_
                                    "Invalid :%s%" SVf ") attribute argument type",
                                    name, SVfARG(attr));
                        goto next_attr;
                    }
                    else if (len > 7) {
                        name[len-1] = '\0';
                        S_find_native(aTHX_ cv, name+7);
                        goto next_attr;
                    }
                }
		else if (len >= 7 && memEQc(name, "symbol(") && !negated) {
                    CV *cv = MUTABLE_CV(sv);
                    if (!CvEXTERN(cv))
                        Perl_warn(aTHX_ ":%s is only valid for :native or extern sub",
                                  "symbol");
                    /* sub EXISTING_SYM () :native :symbol(OTHERSYM);
                     but works fine with extern sub EXISTING_SYM () :symbol(OTHERSYM);*/
                    else {
#ifdef __cplusplus
                        char *old;
                        Copy(&CvXFFI(cv), &old, 1, char*);
#else
                        char *old = INT2PTR(char*,CvXFFI(cv));
#endif
                        /* extern sub NAME () :symbol(SYM) has no
                           implicit :native, prep_cif below */
                        is_native = TRUE;
                        if (len == 7 && numattrs>1) {
                            attr = *attrlist++;
                            numattrs--;
                            if (SvPOK(attr)) {
                                S_find_symbol(aTHX_ cv, SvPVX(attr));
                                len  = SvCUR(attr);
                                name = SvPVX(attr);
                            } else
                                /* diag_listed_as: Invalid :%s(%s) attribute argument type */
                                Perl_croak(aTHX_
                                    "Invalid :%s%" SVf ") attribute argument type",
                                    name, SVfARG(attr));
                        } else {
                            name[len-1] = '\0';
                            name += 7;
                            S_find_symbol(aTHX_ cv, name);
                            len -= 7;
                        }
                        /* only warn on superfluous :symbol() redefinition */
                        if (old && old == INT2PTR(char*,CvXFFI(cv)))
                            Perl_ck_warner(aTHX_ packWARN(WARN_REDEFINE),
                                           ":symbol is already resolved");
                        else { /* abuse the prototype slot for the symbol name */
                            U32 hash;
                            dVAR;
                            /* Note: This could also happen with 2x :symbol() attrs */
                            if (UNLIKELY(SvCUR(cv)))
                                Perl_croak(aTHX_ "An extern sub may not have a prototype");
                            PERL_HASH(hash, name, len);
                            SvLEN_set(cv, 0);
                            SvIsCOW_on(cv);
                            SvCUR_set(cv, len);
                            SvPV_set(cv, sharepvn(name, len, hash));
                        }
                    }
                    goto next_attr;
                }
		else if (len >= 11 && memEQc(name, "nativeconv(") && !negated) {
                    CV *cv = MUTABLE_CV(sv);
                    if (!CvEXTERN(cv))
                        Perl_warn(aTHX_ ":%s is only valid for :native or extern sub",
                                  "nativeconv");
                    if (len >= 14+11) /* max space */
                        Perl_croak(aTHX_ "Illegal :nativeconv(%s) argument", name);
                    name[len-1] = '\0';
                    Copy(&name[11], nativeconv, len-11, char);
                    goto next_attr;
                }
		else if (len >= 8 && memEQc(name, "encoded(") && !negated) {
                    /* TODO: affects the previous argument or the return type if a string.
                       Need to find it and attach to the SVOP or rettype */
                    CV *cv = MUTABLE_CV(sv);
                    if (!CvEXTERN(cv))
                        Perl_warn(aTHX_ ":%s is only valid for :native or extern sub",
                                  "encoded");
                    name[len-1] = '\0';
                    if (len >= 14+8) /* max space */
                        Perl_croak(aTHX_ "Illegal :encoded(%s) argument", name);
                    Copy(&name[8], encoded, len-8, char);
                    goto next_attr;
                }
                else if (len == 7 && strEQc(name, "encoded")) {
                    if (negated) {
                        /* TODO: remove parameter encoding layer. see ffienc magic */
                        encoded[0] = '\0';
                    }
                    else {
                        Copy("utf-8", encoded, 6, char);
                    }
                    goto next_attr;
                }
                else if (len == 10 && strEQc(name, "nativeconv")) {
                    if (negated) {
                        /* update nativeconv ABI */
                        if (!is_native)
                            prep_cif((CV*)sv, NULL, encoded);
                        else /* handled below */
                            nativeconv[0] = '\0';
                    }
                    else {
                        Perl_croak(aTHX_ ":%s() attribute argument missing", name);
                    }
                    goto next_attr;
                }
		break;
	    }
            /* extern subs need their return type for prep_cif below,
               other subs pass it to a MODIFY_CODE_ATTRIBUTES handler
               first, see _modify_rettype. [cperl #452] */
            if (!negated && CvEXTERN(sv)
                && S_modify_rettype(aTHX_ MUTABLE_CV(sv), name, len, SvUTF8(attr)))
                continue;
	    break;
	case SVt_IV:
	case SVt_PVIV:
	case SVt_PVMG:
            if (memEQc(name, "unsigned")
                && (SvIOK(sv) || SvUOK(sv)))
            {
                if (negated) /* :-unsigned alias for :signed */
                    SvIsUV_off(sv);
                else
                    SvIsUV_on(sv);
                continue;
            }
            /* fallthru - all other data types */
	default:
            if (strEQc(name, "const")
#if SVf_PROTECT != SVf_READONLY
                && !(SvFLAGS(sv) & SVf_PROTECT)
#endif
                )
            {
                if (negated)
                    SvREADONLY_off(sv);
                else /* TODO: defer after assign statement */
                    SvREADONLY_on(sv);
                continue;
            }
	    if (strEQc(name, "shared")) {
                if (negated)
                    Perl_croak(aTHX_ "A variable may not be unshared");
                SvSHARE(sv);
                continue;
	    }
	    break;
	}
	/* anything recognized had a 'continue' above */
	*retlist++ = attr;
	nret++;
    next_attr:
        ;
    }

    if (is_native)
        prep_cif((CV*)sv, (const char*)nativeconv, encoded);
    return nret;
}


/* helper to return the stash for a svref, (Sv|Cv|Gv|GvE)STASH */
static HV*
S_guess_stash(pTHX_ SV* sv)
{
    if (SvOBJECT(sv)) {
	return SvSTASH(sv);
    }
    else {
	HV *stash = NULL;
	switch (SvTYPE(sv)) {
	case SVt_PVCV:
	    if (CvGV(sv) && isGV(CvGV(sv)) && GvSTASH(CvGV(sv)))
		return GvSTASH(CvGV(sv));
	    else if (/* !CvANON(sv) && */ CvSTASH(sv))
		return CvSTASH(sv);
	    break;
	case SVt_PVGV:
	    if (isGV_with_GP(sv) && GvGP(sv) && GvESTASH(MUTABLE_GV(sv)))
		return GvESTASH(MUTABLE_GV(sv));
	    break;
	default:
	    break;
	}
        return stash;
    }
}

XS_EXTERNAL(XS_attributes_bootstrap)
{
    dXSARGS;

    if( items > 1 )
	croak_xs_usage(cv, "$module");
    XSRETURN(0);
}

/*

    attributes::->import(__PACKAGE__, \$x, 'Bent');

=head2 What C<import> does

In the description it is mentioned that

  sub foo : method;

is equivalent to

  use attributes __PACKAGE__, \&foo, 'method';

As you might know this calls the C<import> function of C<attributes> at compile 
time with these parameters: 'attributes', the caller's package name, the reference 
to the code and 'method'.

  attributes->import( __PACKAGE__, \&foo, 'method' );

So you want to know what C<import> actually does?

First of all C<import> gets the type of the third parameter ('CODE' in this case).
C<attributes.pm> checks if there is a subroutine called C<< MODIFY_<reftype>_ATTRIBUTES >>
in the caller's namespace (here: 'main').  In this case a
subroutine C<MODIFY_CODE_ATTRIBUTES> is required.  Then this
method is called to check if you have used a "bad attribute".
The subroutine call in this example would look like

  MODIFY_CODE_ATTRIBUTES( 'main', \&foo, 'method' );

C<< MODIFY_<reftype>_ATTRIBUTES >> has to return a list of all "bad attributes".
If there are any bad attributes C<import> croaks.

*/

XS_EXTERNAL(XS_attributes_import)
{
    /*
      @_ > 2 && ref $_[2] or do {
     	require Exporter;
     	goto &Exporter::import;
         };
         my (undef,$home_stash,$svref,@attrs) = @_;
     
         my $svtype = uc reftype($svref);
         my $pkgmeth = UNIVERSAL::can($home_stash, "CHECK_${svtype}_ATTRIBUTES")
     	if defined $home_stash && $home_stash ne '';
         my (@pkgattrs, @badattrs);
         if ($pkgmeth) {
             @pkgattrs = _modify_attrs_and_deprecate($svtype, $svref, @attrs);
     	@badattrs = $pkgmeth->($home_stash, $svref, @pkgattrs);
             _check_reserved($svtype, @pkgattrs) if !@badattrs and @pkgattrs;
         }
         else {
           $pkgmeth = UNIVERSAL::can($home_stash, "MODIFY_${svtype}_ATTRIBUTES")
     	if defined $home_stash && $home_stash ne '';
           @pkgattrs = _modify_attrs_and_deprecate($svtype, $svref, @attrs);
           if ($pkgmeth) {
             @badattrs = $pkgmeth->($home_stash, $svref, @pkgattrs);
             _check_reserved($svtype, @pkgattrs) if !@badattrs and @pkgattrs;
           }
           else {
             @badattrs = @pkgattrs;
           }
         }
         @badattrs = _modify_rettype($svref, @badattrs)
           if @badattrs and $svtype eq 'CODE';
         if (@badattrs) {
     	croak "Invalid $svtype attribute" .
     	    (( @badattrs == 1 ) ? '' : 's') .
     	    ": " .
     	    join(' : ', @badattrs);
         }
     */
}

static void
S_attributes__push_fetch(pTHX_ SV *sv)
{
    dSP;

    switch (SvTYPE(sv)) {
    case SVt_PVCV:
    {
	cv_flags_t cvflags = CvFLAGS((const CV *)sv);
	if (cvflags & CVf_LVALUE) {
            XPUSHs(newSVpvs_flags("lvalue", SVs_TEMP));
        }
	if (cvflags & CVf_METHOD) {
            XPUSHs(newSVpvs_flags("method", SVs_TEMP));
        }
	if (cvflags & CVf_PURE) {
            XPUSHs(newSVpvs_flags("pure", SVs_TEMP));
        }
	if (cvflags & CVf_CONST) {
            XPUSHs(newSVpvs_flags("const", SVs_TEMP));
        }
	if (cvflags & CVf_EXTERN) {
            XPUSHs(newSVpvs_flags("native", SVs_TEMP));
            /* TODO: symbol, nativeconv, encoded */
        }
	if (cvflags & CVf_TYPED) {
            HV *typestash = CvTYPE((CV*)sv);
            if (typestash)
                XPUSHs(newSVpvn_flags(HvNAME(typestash), HvNAMELEN(typestash),
                                      SVs_TEMP|HvNAMEUTF8(typestash)));
        }
	break;
    }
    default:
	break;
    }
    PUTBACK;
}

/*
  This routine expects a single parameter--a reference to a subroutine
  or variable.  It returns a list of attributes, which may be empty.
  If passed invalid arguments, it raises a fatal exception.  If it can
  find an appropriate package name for a class method lookup, it will
  include the results from a C<FETCH_I<type>_ATTRIBUTES> call in its
  return list, as described in L<"Package-specific Attribute
  Handling"> below.  Otherwise, only L<built-in attributes|"Built-in
  Attributes"> will be returned.
 */
XS_EXTERNAL(XS_attributes_get)
{
    dXSARGS;
    dXSTARG;
    SV *rv, *sv, *cb;
    HV* stash;

    if (items != 1) {
usage:
	croak_xs_usage(cv, "$reference");
    }

    rv = ST(0);
    ST(0) = TARG;
    SvGETMAGIC(rv);
    if (!(SvOK(rv) && SvROK(rv)))
	goto usage;
    sv = SvRV(rv);

    stash = _guess_stash(sv);
    if (!stash)
        stash = CopSTASH(PL_curcop);
    SP--;
    PUTBACK;
    _attributes__push_fetch(sv);
    SPAGAIN;
    if (stash && HvNAMELEN(stash)) {
        const Size_t len = sizeof("FETCH_svtype_ATTRIBUTES");
        /* max of SCALAR,ARRAY,HASH,CODE */
        static char name[sizeof("FETCH_svtype_ATTRIBUTES")];
        const char *reftype = sv_reftype(sv, 0);

        my_strlcpy(name, PL_phase == PERL_PHASE_CHECK ? "CHECK_" : "FETCH_", 7);
        my_strlcat(name, reftype, len);
        my_strlcat(name, "_ATTRIBUTES", len);

    call_attr:
        {   /* fast variant of UNIVERSAL::can without autoload. */
            GV * const gv = gv_fetchmeth_pv(stash, name, -1, 0);
            if (gv && isGV(gv) && (cb = MUTABLE_SV(GvCV(gv)))) {
                SV *pkgname = newSVpvn_flags(HvNAME(stash), HvNAMELEN(stash),
                                             HvNAMEUTF8(stash)|SVs_TEMP);
                PUSHMARK(SP);
                XPUSHs(pkgname);
                XPUSHs(rv);
                PUTBACK;
                call_sv(cb, G_ARRAY);
                SPAGAIN;
            } else if (PL_phase == PERL_PHASE_CHECK && *name == 'C') {
                /* CHECK failed, try FETCH also. */
                memcpy(name, "FETCH", 5);
                goto call_attr;
            }
        }
        PUTBACK;
    }
}

/* default modify handler for builtin attributes */
XS_EXTERNAL(XS_attributes__modify_attrs)
{
    dXSARGS;
    SV *rv, *sv;

    if (items < 1) {
usage:
	croak_xs_usage(cv, "@attributes");
    }

    rv = ST(0);
    if (!(SvOK(rv) && SvROK(rv)))
	goto usage;
    sv = SvRV(rv);
    if (items > 1)
	XSRETURN(modify_SV_attributes(aTHX_ sv, &ST(0), &ST(1), items-1));

    XSRETURN(0);
}

/* Sets the return type of a sub from the remaining attributes naming
   an existing package, as C<sub f :MyClass>.  Called after the
   C<MODIFY_CODE_ATTRIBUTES> handler of the package, which sees them
   first, as in perl5. Returns the other attributes. [cperl #452] */
XS_EXTERNAL(XS_attributes__modify_rettype)
{
    dXSARGS;
    SV *rv, *sv;
    int i, nret = 0;

    if (items < 1) {
usage:
	croak_xs_usage(cv, "$reference, @attributes");
    }

    rv = ST(0);
    if (!(SvOK(rv) && SvROK(rv)))
	goto usage;
    sv = SvRV(rv);
    for (i = 1; i < items; i++) {
        SV * const attr = ST(i);
        STRLEN len;
        const char * const name = SvPV_const(attr, len);
        if (!(SvTYPE(sv) == SVt_PVCV && *name != '-'
              && S_modify_rettype(aTHX_ MUTABLE_CV(sv), name, len, SvUTF8(attr))))
            ST(nret++) = attr;
    }
    XSRETURN(nret);
}

/* default fetch handler for builtin attributes */
XS_EXTERNAL(XS_attributes__fetch_attrs)
{
    dXSARGS;
    SV *rv, *sv;

    if (items != 1) {
usage:
	croak_xs_usage(cv, "$reference");
    }

    rv = ST(0);
    SP--;
    if (!(SvOK(rv) && SvROK(rv)))
	goto usage;
    sv = SvRV(rv);
    PUTBACK;
    _attributes__push_fetch(sv);
}

/* helper function to return and set the stash of the svref */
XS_EXTERNAL(XS_attributes__guess_stash)
{
    dXSARGS;
    SV *rv, *sv;
    HV *stash;
    dXSTARG;

    if (items != 1) {
usage:
	croak_xs_usage(cv, "$reference");
    }

    rv = ST(0);
    ST(0) = TARG;
    if (!(SvOK(rv) && SvROK(rv)))
	goto usage;
    sv = SvRV(rv);

    stash = _guess_stash(sv);
    if (stash)
        Perl_sv_sethek(aTHX_ TARG, HvNAME_HEK(stash));

    SvSETMAGIC(TARG);
    XSRETURN(1);
}

/*
  This routine expects a single parameter--a reference to a subroutine or
  variable.  It returns the built-in type of the referenced variable,
  ignoring any package into which it might have been blessed.
  This can be useful for determining the I<type> value which forms part of
  the method names described in L<"Package-specific Attribute Handling"> below.
*/
XS_EXTERNAL(XS_attributes_reftype)
{
    dXSARGS;
    SV *rv, *sv;
    dXSTARG;

    if (items != 1) {
usage:
	croak_xs_usage(cv, "$reference");
    }

    rv = ST(0);
    ST(0) = TARG;
    SvGETMAGIC(rv);
    if (!(SvOK(rv) && SvROK(rv)))
	goto usage;
    sv = SvRV(rv);
    sv_setpv(TARG, sv_reftype(sv, 0));
    SvSETMAGIC(TARG);

    XSRETURN(1);
}

/*
 * Local variables:
 * c-indentation-style: bsd
 * c-basic-offset: 4
 * indent-tabs-mode: nil
 * End:
 *
 * ex: set ts=8 sts=4 sw=4 et:
 */
