/*    hv.h
 *
 *    Copyright (C) 1991, 1992, 1993, 1996, 1997, 1998, 1999,
 *    2000, 2001, 2002, 2003, 2005, 2006, 2007, 2008, by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/* These control hash traversal randomization and the environment variable PERL_PERTURB_KEYS.
 * Currently disabling this functionality will break a few tests, but should otherwise work fine.
 * See perlrun for more details. */

#if defined(USE_CPERL)
/* Performance. We have good enough security measures to fight DoS hash floods. */
/*# define PERL_PERTURB_KEYS_DISABLED*/
# define PERL_PERTURB_KEYS_TOP
#endif

#if defined(PERL_PERTURB_KEYS_DISABLED) || defined(PERL_PERTURB_KEYS_TOP)
#   undef PERL_HASH_RANDOMIZE_KEYS
#   define PL_HASH_RAND_BITS_ENABLED        0
#   define PERL_HASH_ITER_BUCKET(iter)      ((iter)->xhv_riter)
#else
#   define PERL_HASH_RANDOMIZE_KEYS         1
#   if defined(PERL_PERTURB_KEYS_RANDOM)
#       define PL_HASH_RAND_BITS_ENABLED    1
#   elif defined(PERL_PERTURB_KEYS_DETERMINISTIC)
#       define PL_HASH_RAND_BITS_ENABLED    2
#   else
#       define USE_PERL_PERTURB_KEYS        1
#       define PL_HASH_RAND_BITS_ENABLED    PL_hash_rand_bits_enabled
#   endif
#   define PERL_HASH_ITER_BUCKET(iter)      (((iter)->xhv_riter) ^ ((iter)->xhv_rand))
#endif

/* entry in hash value chain */
struct he {
    /* Keep hent_next first in this structure, because sv_free_arenas take
       advantage of this to share code between the he arenas and the SV
       body arenas  */
    HE		*hent_next;	/* next entry in chain */
    HEK		*hent_hek;	/* hash key */
    union {
	SV	*hent_val;	/* scalar value that was hashed */
	Size_t	hent_refcount;	/* references for this shared hash key */
    } he_valu;
};

/* hash key -- defined separately for use as shared pointer */
struct hek {
    U32		hek_hash;	/* hash of key */
    I32		hek_len;	/* length of hash key */
#if defined(PERL_GCC_BRACE_GROUPS_FORBIDDEN) || defined(__SUNPRO_C)
    char	hek_key[1];	/* variable-length hash key */
#else
    char	hek_key[];      /* for easier debugging */
#endif
    /* the hash-key is \0-terminated */
    /* after the \0 there is a byte for flags, such as whether the key
       is UTF-8 */
};

struct shared_he {
    struct he shared_he_he;
    struct hek shared_he_hek;
};

#ifdef PERL_HASH_SWISS_INLINE
/* SwissTable hashes with inline slots, see "SwissTable hashes" in
 * perlguts. Implies PERL_HASH_SWISS.
 *
 * A slot of an inline hash holds the value, the hash and a short key
 * of up to HV_INLINE_KEYMAX bytes (the pointer size) directly, a
 * longer key as HEK* (shared or unshared as the HEKs of the HE
 * slots). The bytes of a short key after klen are zero. 24 bytes on
 * 64-bit, 16 on 32-bit. */
#  define HV_INLINE_KEYMAX  PTRSIZE
#  define HV_ISLOT_HEK      0xff    /* klen of a slot with a HEK* key */
struct hv_islot {
    SV *        val;
    union {
        HEK *   hek;                    /* klen == HV_ISLOT_HEK */
        char    key[HV_INLINE_KEYMAX];  /* not NUL terminated */
        PTRV    w;                      /* key as word, for the compare */
    } k;
    U32         hash;
    U8          klen;           /* length of the short key, or HV_ISLOT_HEK */
    U8          kflags;         /* HVhek_MASK flags of the key */
    U16         xpad;
};

/* A temporary HE "view" of an inline slot, as returned by
 * hv_iternext, hv_fetch_ent, hv_store_ent and hv_common. hent_next
 * points to the val field of the slot, so HeVAL() reads and writes the
 * slot, hent_hek points to the long key's HEK, or to the HEK copy of
 * the short key in hek_buf, which is not shared (HVhek_UNSHARED). */
struct hv_view {
    HE          he;
    union {
        U32     align;
        char    buf[STRUCT_OFFSET(HEK, hek_key) + HV_INLINE_KEYMAX + 2];
    } hek_buf;
};
/* number of the rotating global views for hv_fetch_ent and friends */
#  define HV_VIEWS 4
#endif

/* Subject to change.
   Don't access this directly.
   Use the funcs in mro_core.c
*/

struct mro_alg {
    AV *(*resolve)(pTHX_ HV* stash, U32 level);
    const char *name;
    U16 length;
    U16	kflags;	/* For the hash API - set HVhek_UTF8 if name is UTF-8 */
    U32 hash; /* or 0 */
};

struct mro_meta {
    /* a hash holding the different MROs private data.  */
    HV      *mro_linear_all;
    /* a pointer directly to the current MROs private data.  If mro_linear_all
       is NULL, this owns the SV reference, else it is just a pointer to a
       value stored in and owned by mro_linear_all.  */
    SV      *mro_linear_current;
    HV      *mro_nextmethod; /* next::method caching */
    U32     cache_gen;       /* Bumping this invalidates our method cache */
    U32     pkg_gen;         /* Bumps when local methods/@ISA change */
    const struct mro_alg *mro_which; /* which mro alg is in use? */
    HV      *isa;            /* Everything this class @ISA */
    HV      *super;          /* SUPER method cache */
    CV      *destroy;        /* DESTROY method if destroy_gen non-zero */
    U32     destroy_gen;     /* Generation number of DESTROY cache */
};

#define MRO_GET_PRIVATE_DATA(smeta, which)		   \
    (((smeta)->mro_which && (which) == (smeta)->mro_which) \
     ? (smeta)->mro_linear_current			   \
     : Perl_mro_get_private_data(aTHX_ (smeta), (which)))

/* Subject to change.
   Don't access this directly.
*/

union _xhvnameu {
    HEK *xhvnameu_name;		/* When xhv_name_count is 0 */
    HEK **xhvnameu_names;	/* When xhv_name_count is non-0 */
};

struct xpvhv_aux {
    union _xhvnameu xhv_name_u;	/* name, if a symbol table */
    AV		*xhv_backreferences; /* back references for weak references */
    HE		*xhv_eiter;	/* current entry of iterator: todo: move to loop context */
    U32		xhv_riter;	/* current root of iterator: todo: move to loop context */

/* Concerning xhv_name_count: When non-zero, xhv_name_u contains a pointer 
 * to an array of HEK pointers, this being the length. The first element is
 * the name of the stash, which may be NULL. If xhv_name_count is positive,
 * then *xhv_name is one of the effective names. If xhv_name_count is nega-
 * tive, then xhv_name_u.xhvnameu_names[1] is the first effective name.
 */
    I32		xhv_name_count;
    struct mro_meta *xhv_mro_meta;
#ifdef PERL_HASH_RANDOMIZE_KEYS
    U32         xhv_rand;       /* random value for hash traversal */
    U32         xhv_last_rand;  /* last random value for hash traversal,
                                   used to detect each() after insert for warnings */
#endif
#ifdef USE_SAFE_HASHITER
    U32         xhv_timestamp;  /* inc on every hv key change: store, delete */
    U32         xhv_savedstamp; /* timestamp state at hv_iterinit */
#endif
    U32         xhv_aux_flags;  /* assorted extra flags */
    char *      xhv_aux_fields; /* buffer of class field "name\0"pad entries */
    struct native_layout *xhv_aux_native; /* C layout of a :native class */
    struct class_field *xhv_aux_fieldinfo; /* class field names and defaults */
#ifdef PERL_HASH_SWISS_INLINE
    struct hv_view xhv_view;    /* xhv_eiter of an inline hash */
#endif
#ifdef PERL_FLAT_SYMTAB
    struct symtab_stash *xhv_symtab; /* a virtual stash, see below */
#endif
};

#ifdef PERL_FLAT_SYMTAB
/* The flat symbol table, cperl #127, see "The flat symbol table" in
   perlguts. PL_symtab is one SwissTable with all the entries of all
   stashes, the "virtual stashes", keyed by the prefix of the stash and
   the key in it: "Foo::Bar::" . "baz". A virtual stash has no hash
   table of its own, its HvARRAY only keeps the list of its entries in
   slot 0, for the iterators. */
struct symtab_slot {
    HE *	he;	/* the entry, also in the list of its stash */
    HV *	stash;	/* the virtual stash of the entry */
    U32		hash;	/* symtab_hash of prefix . key */
};
struct symtab {
    struct symtab_slot *slots;
    U8 *	ctrl;	/* max+1 control bytes, and HV_SWISS_GROUP mirrored */
    U32		max;	/* the number of slots - 1 */
    U32		keys;	/* used slots */
    U32		deleted; /* tombstones */
};
/* The symtab part of a virtual stash, its prefix. The prefix is set
   once, from its first name. It is canonical if looking it up from
   PL_defstash leads to this stash, as checked lazily once per
   PL_symtab_gen and PL_defstash. Only then a fully qualified name
   with this prefix can be found directly in PL_symtab. */
struct symtab_stash {
    U32		phash;		/* PERL_HASH of the prefix */
    U32		len;		/* prefix length, with the "::" */
    U32		canon_gen;	/* PL_symtab_gen of the last check */
    bool	canon;		/* the result of the last check */
    bool	utf8;		/* the prefix is UTF-8 */
    HV *	canon_root;	/* PL_defstash of the last check, or NULL */
    char	prefix[1];	/* "Foo::Bar::", \0 terminated */
};
#  define HvSYMTAB(hv)	(SvOOK(hv) && HvAUX(hv)->xhv_symtab)
/* The symtab hash of a key in a stash: no hash function of its own, the
   PERL_HASH of the key (the hash of its HEK) mixed with the PERL_HASH of
   the prefix of the stash (murmur3 fmix32 of their golden ratio
   combination). So every key is hashed once with PERL_HASH, and the
   precomputed hash of a shared key or a HEK is used as is. */
#  define SYMTAB_MIX(phash, khash)					\
    Perl_symtab_mix((U32)(phash) * 0x9E3779B1U + (U32)(khash))
PERL_STATIC_INLINE U32
Perl_symtab_mix(U32 h)
{
    h ^= h >> 16; h *= 0x85EBCA6BU;
    h ^= h >> 13; h *= 0xC2B2AE35U;
    h ^= h >> 16;
    return h;
}
/* A stash may have been detached from or attached to a glob on the
   path of a prefix: the canonical prefixes must be checked again */
#  define SYMTAB_INVALIDATE						\
    STMT_START { if (UNLIKELY(++PL_symtab_gen == 0)) symtab_rewind(); } STMT_END
#  define SYMTAB_INVALIDATE_HV(hv)					\
    STMT_START {							\
        if ((hv) && SvTYPE(hv) == SVt_PVHV && HvSYMTAB(hv))		\
            SYMTAB_INVALIDATE;						\
    } STMT_END
#else
#  define HvSYMTAB(hv)		0
#  define SYMTAB_INVALIDATE		NOOP
#  define SYMTAB_INVALIDATE_HV(hv)	NOOP
#endif

/* The padname with the type, and the SV with the default value of a class
   field, by field index. The padname is recorded when the field is
   declared, the default value of a has field when the class is closed,
   as the pad of the class block is not available at run-time.
   A perl5 field has no default value, but an optional initializer, a
   method called by the constructor for each object, and an optional name
   of its constructor parameter.
   Ends with a NULL pn, and there the sv is the AV of the ADJUST blocks
   of the class or NULL, and while a class nested in a class block is
   compiled the param is its enclosing class. */
struct class_field {
    struct padname *pn;
    SV      *sv;
    CV      *init;      /* field NAME = EXPR */
    SV      *param;     /* field NAME :param(name) */
    U32     flags;
};

#define CLASS_FIELD_P5         1 /* field, not has: private, no accessors */
#define CLASS_FIELD_INHERITED  2 /* a leading field of the parent class */
#define CLASS_FIELD_DOR        4 /* field NAME :param //= EXPR */
#define CLASS_FIELD_OR         8 /* field NAME :param ||= EXPR */

/* The flags of a class declaration, from the lexer to class_role */
#define CLASS_DECL_P5          1 /* use feature 'class' */
#define CLASS_DECL_UNIT        2 /* class NAME; without a block */
#define CLASS_DECL_OPEN        4 /* class NAME :open */
#define CLASS_DECL_NESTED      8 /* declared in the block of a class */

#define HvAUXf_SCAN_STASH   0x1   /* stash is being scanned by gv_check */
#define HvAUXf_NO_DEREF     0x2   /* @{}, %{} etc (and nomethod) not present */
#define HvAUXf_NO_REORDER   0x4   /* the buckets are walked, see HvNO_REORDER */
#define HvAUXf_STATIC       0x8   /* HvARRAY and xpvhv_aux is statically allocated (embedders) */
#define HvAUXf_SMALL       0x10   /* Small hash, linear scan */
#define HvAUXf_ROLE        0x20   /* The class is a role */
#define HvAUXf_CSTRUCT     0x40   /* class :native or is repr(CStruct) */
#define HvAUXf_CUNION      0x80   /* class is repr(CUnion) */
#define HvAUXf_CPOINTER   0x100   /* class is repr(CPointer) */
#define HvAUXf_NATIVE     (HvAUXf_CSTRUCT|HvAUXf_CUNION|HvAUXf_CPOINTER)
#define HvAUXf_P5CLASS    0x200   /* class declared with use feature 'class' */
#define HvAUXf_SEALED     0x400   /* the class is complete */
#define HvAUXf_OPEN      0x1000   /* class :open, the stash is not read-only */
#define HvAUXf_SUBCLASSED 0x2000  /* a class nested in the block of this class
                                     inherited or composed its fields so far */
#define HvAUXf_NONLINEAR  0x800   /* the fields of a parent class or role are
                                     not at its indices: not the first parent */

/* The native C types of the fields of a :native class.
   See L<perlclass/:native> */
typedef enum {
    NATIVE_T_NONE = 0,
    NATIVE_T_INT,       /* int Int */
    NATIVE_T_UINT,      /* uint UInt */
    NATIVE_T_SCHAR,     /* char int8 bool */
    NATIVE_T_UCHAR,     /* byte uint8 */
    NATIVE_T_SHORT,     /* int16 */
    NATIVE_T_USHORT,    /* uint16 */
    NATIVE_T_INT32,     /* int32 */
    NATIVE_T_UINT32,    /* uint32 */
    NATIVE_T_INT64,     /* int64 longlong */
    NATIVE_T_UINT64,    /* uint64 */
    NATIVE_T_LONG,      /* long */
    NATIVE_T_ULONG,     /* ulong */
    NATIVE_T_SIZE,      /* size_t */
    NATIVE_T_FLOAT,     /* float num32 */
    NATIVE_T_DOUBLE,    /* num Num double num64 */
    NATIVE_T_LONGDOUBLE,/* longdouble */
    NATIVE_T_STR,       /* str Str: char*, shared with the perl string */
    NATIVE_T_PTR,       /* ptr Pointer OpaquePointer: void* as integer address */
    NATIVE_T_CPOINTER   /* a repr(CPointer) class: void* as object */
} native_type_t;

struct native_field {
    U32   offset;
    U16   size;
    U8    type;         /* native_type_t */
    HV*   klass;        /* the repr(CPointer) class of a NATIVE_T_CPOINTER field */
};

typedef struct native_layout {
    U32   size;         /* sizeof the C struct or union, with trailing padding */
    U16   align;
    U16   nfields;
    struct native_field fields[1];
} NATIVE_LAYOUT;

/* hash structure: */
/* This structure must match the beginning of struct xpvmg in sv.h. */
struct xpvhv {
    HV*		xmg_stash;	/* class package */
    union _xmgu	xmg_u;
    U32     	xhv_keys;       /* total keys, including placeholders */
    U32     	xhv_max;        /* subscript of last element of xhv_array */
};

#define HV_NO_RITER (U32)U32_MAX

/*
=head1 Handy Values

=for apidoc ADmnU||Nullhv
Null HV pointer.

(deprecated - use C<(HV *)NULL> instead)

=head1 Hash Accessor Macros

=for apidoc Am|char*|HvNAME|HV* stash
Returns the package name of a stash, or C<NULL> if C<stash> isn't a stash.
See C<L</SvSTASH>>, C<L</CvSTASH>>.

=for apidoc Am|I32|HvNAMELEN|HV *stash
Returns the length of the stash's name.

=for apidoc Am|unsigned char|HvNAMEUTF8|HV *stash
Returns true if the name is in UTF-8 encoding.

=for apidoc Am|char*|HvENAME|HV* stash
Returns the effective name of a stash, or NULL if there is none.  The
effective name represents a location in the symbol table where this stash
resides.  It is updated automatically when packages are aliased or deleted.
A stash that is no longer in the symbol table has no effective name.  This
name is preferable to C<HvNAME> for use in MRO linearisations and isa
caches.

=for apidoc Am|I32|HvENAMELEN|HV *stash
Returns the length of the stash's effective name.

=for apidoc Am|unsigned char|HvENAMEUTF8|HV *stash
Returns true if the effective name is in UTF-8 encoding.

=for apidoc Am|U32|HvFLAGS|HV *hv
Returns the hash specific flags from HvAUX.

=for apidoc Am|HE**|HvARRAY|HV *hv
Array accessor.
With C<PERL_HASH_SWISS> each slot holds at most one entry, see
L<perlguts/SwissTable hashes>.
With C<PERL_HASH_SWISS_INLINE> not available outside of the core, as the
slots of the most hashes hold no C<HE*>. Use C<hv_iterinit> and
C<hv_iternext> to walk a hash, or L</HvHEARRAY> for the hashes with
C<HE*> slots, the stashes.

=for apidoc Am|HE**|HvHEARRAY|HV *hv
The C<HE*> slots of a hash which is not L</HvINLINE>, as the stashes and
C<PL_strtab>. The same as L</HvARRAY> without C<PERL_HASH_SWISS_INLINE>.

=for apidoc Am|void*|HvTABLE|HV *hv
The raw pointer to the table of a hash, C<NULL> when it was not
allocated yet.

=for apidoc Am|bool|HvINLINE|HV *hv
True if the hash has inline slots (C<struct hv_islot>), with
C<PERL_HASH_SWISS_INLINE> all hashes besides the stashes, C<PL_strtab>
and the hashes of C<refcounted_he_chain_2hv>. Always false without
C<PERL_HASH_SWISS_INLINE>.

=for apidoc Am|U32|HvMAX|HV *hv
Size of L</HvARRAY> minus 1

=for apidoc Am|struct xpvhv_aux*|HvAUX|HV *hv
An extra hash struct available if L</SvOOK> is true.
This quite intentionally does no C<SvOOK> flag checking. That's your
responsibility.

=for apidoc Am|U32|HvRITER|HV *hv
Writable access to the riter field in HvAUX.

=for apidoc Am|U32*|HvEITER|HV *hv
Writable access to the eiter field in HvAUX.

=for apidoc Am|void|HvRITER_set|HV *hv|U32 riter
Access to L</hv_riter_set>

=for apidoc Am|void|HvEITER_set|HV *hv|U32 eiter
Access to L</hv_eiter_set>

=for apidoc Am|U32|HvRITER_get|HV *hv
Returns the L</HvRITER> or the C<HV_NO_RITER> value if HvAUX does not exist.

=for apidoc Am|U32*|HvEITER_get|HV *hv
Returns the L</HvEITER> or C<NULL>

=for apidoc Am|U32|HvRAND_get|HV *hv
Returns the value of xhv_rand or 0

With PERL_HASH_RANDOMIZE_KEYS (i.e. not in cperl) the random value for
hash traversal.

=for apidoc Am|U32|HvLASTRAND_get|HV *hv
Returns the value of xhv_last_rand or 0.

With PERL_HASH_RANDOMIZE_KEYS (i.e. not in cperl) the last random
value for hash traversal, used to detect each() after insert for
warnings.

=for apidoc Am|bool|HvSTATIC|HV *hv
Returns !0 if the HvAUXf_STATIC flag is set, when the hash buffer are
statically allocated (only with embedder or in the compiler). Is
usually combined with SvREADONLY.

=for apidoc Am|const char*|HvPKGTYPE|HV *stash
Returns either "package", "role" or "class"

=for apidoc Am|const char*|HvPKGTYPE_NN|HV *stash
Returns L</HvPKGTYPE> for an existing stash.

=for apidoc Am|char*|HvFIELDS_get|HV *klass
Returns the fields buffer for a class or NULL.

=for apidoc Am|char*|HvFIELDS|HV *klass
Returns the writable fields buffer for a class, which needs to exist.

=for apidoc Am|bool|HvCLASS|HV *stash
If the stash is a class.

=for apidoc Am|void|HvCLASS_on|HV *stash
Turns the stash into a class.

=for apidoc Am|bool|HvROLE|HV *stash
If the stash is a role.

=for apidoc Am|void|HvROLE_on|HV *stash
Turns the stash into a role.

=for apidoc Am|U32|HvNATIVE|HV *stash
If the class is native, returns its C representation flag:
C<HvAUXf_CSTRUCT> for C<:native> or C<is repr(CStruct)>,
C<HvAUXf_CUNION> or C<HvAUXf_CPOINTER>. Else 0.

=for apidoc Am|void|HvNATIVE_on|HV *stash|U32 repr
Turns the class into a native class with the given C representation flag.

=for apidoc Am|bool|HvP5CLASS|HV *stash
If the class was declared with C<use feature 'class'>, compatible to
perl5: the constructor takes named parameters, its objects are opaque,
and it does not inherit from C<Mu>.

=for apidoc Am|bool|HvCLASS_SEALED|HV *stash
If the class is complete, i.e. the end of its declaration was seen.

=for apidoc Am|struct class_field*|HvFIELDINFO|HV *stash
Returns the array of the padnames, default values, initializers and
parameter names of the class fields, by field index, ending with a NULL
padname, or NULL if the class has no fields and no C<ADJUST> blocks.

=for apidoc Am|NATIVE_LAYOUT*|HvNATIVE_LAYOUT|HV *stash
Returns the C layout of the fields of a native class, or NULL.
Created by L<perlapi/class_native_layout> when the class is closed.

=head1 Hash Entries

=for apidoc AmnU||HEf_SVKEY
This flag, used in the length slot of hash entries and magic structures,
specifies the structure contains an C<SV*> pointer where a C<char*> pointer
is to be expected.  (For information only--not to be used).

=for apidoc Am|void*|HeKEY|HE* he
Returns the actual pointer stored in the key slot of the hash entry.  The
pointer may be either C<char*> or C<SV*>, depending on the value of
C<HeKLEN()>.  Can be assigned to.  The C<HePV()> or C<HeSVKEY()> macros are
usually preferable for finding the value of a key.

=for apidoc Am|I32|HeKLEN|HE* he
If this is negative, and amounts to C<HEf_SVKEY>, it indicates the entry
holds an C<SV*> key.  Otherwise, holds the actual length of the key.  Can
be assigned to.  The C<HePV()> macro is usually preferable for finding key
lengths.

=for apidoc Am|SV*|HeVAL|HE* he
Returns the value slot (type C<SV*>)
stored in the hash entry.  Can be assigned
to.

  SV *foo = HeVAL(he);
  HeVAL(he) = sv;


=for apidoc Am|U32|HeHASH|HE* he
Returns the computed hash stored in the hash entry.

=for apidoc Am|char*|HePV|HE* he|STRLEN len

Returns the key slot of the hash entry as a C<char*> value, doing any
necessary dereferencing of possibly C<SV*> keys.  The length of the
string is placed in C<len> (this is a macro, so do I<not> use
C<&len>).  If you do not care about what the length of the key is, you
may use the global variable C<PL_na>, though this is rather less
efficient than using a local variable.  Remember though, that hash
keys in perl are free to contain embedded nulls, so using C<strlen()>
or similar is not a good way to find the length of hash keys.  This is
very similar to the C<SvPV()> macro described elsewhere in this
document.  See also C<L</HeUTF8>>.  Note also that the hash key
length cannot be longer than 31bit, even if it is a C<HEf_SVKEY>.

If you are using C<HePV> to get values to pass to C<newSVpvn()> to create a
new SV, you should consider using C<newSVhek(HeKEY_hek(he))> as it is more
efficient.

=for apidoc Am|U32|HeUTF8|HE* he
Returns whether the C<char *> value returned by C<HePV> is encoded in UTF-8,
doing any necessary dereferencing of possibly C<SV*> keys.  The value returned
will be 0 or non-0, not necessarily 1 (or even a value with any low bits set),
so B<do not> blindly assign this to a C<bool> variable, as C<bool> may be a
typedef for C<char>.

=for apidoc Am|SV*|HeSVKEY|HE* he
Returns the key as an C<SV*>, or C<NULL> if the hash entry does not
contain an C<SV*> key.

=for apidoc Am|SV*|HeSVKEY_force|HE* he
Returns the key as an C<SV*>.  Will create and return a temporary mortal
C<SV*> if the hash entry contains only a C<char*> key.

=for apidoc Am|SV*|HeSVKEY_set|HE* he|SV* sv
Sets the key to a given C<SV*>, taking care to set the appropriate flags to
indicate the presence of an C<SV*> key, and returns the same
C<SV*>.

=cut
*/

#define PERL_HASH_DEFAULT_HvMAX 7

/* Small hash optimization. https://github.com/perl11/cperl/issues/102
   If max 7 keys set the HvAUX_SMALL flag and just do a linear scan */

#define PERL_HV_SMALL_MAX     7

/* During hsplit(), if HvMAX(hv)+1 (the new bucket count) is >= this value,
 * we preallocate the HvAUX() struct.
 * The assumption being that we are using so much space anyway we might
 * as well allocate the extra bytes and speed up later keys()
 * or each() operations. We don't do this to small hashes as we assume
 * that a) it will be easy/fast to resize them to add the iterator, and b) that
 * many of them will be objects which won't be traversed. Larger hashes however
 * will take longer to extend, and the size of the aux struct is swamped by the
 * overall length of the bucket array.
 * */
#define PERL_HV_ALLOC_AUX_SIZE (1 << 9)

/* 64bit arith is faster, even with the added mask */
#if LONGSIZE >= 8
#define HvHASH_INDEX(hash, max) \
    ((UINT64_C(0x7fffffff00000000) | hash) & (max))
#else
#define HvHASH_INDEX(hash, max) (hash & (max))
#endif

#if defined(PERL_HASH_SWISS) || defined(PERL_FLAT_SYMTAB)
/* SwissTable hashes, see "SwissTable hashes" in perlguts.
 * The control bytes and the probing are also used by the flat symbol
 * table PL_symtab, with -DPERL_FLAT_SYMTAB.
 * With -DPERL_HASH_SWISS (-Dusehashswiss, cperl #378) the hash
 * tables use open addressing with SwissTable control bytes, instead of
 * chained buckets. Default off.
 *
 * Layout:
 * HvARRAY is still an array of HvMAX+1 (a power of 2, at least 8)
 * HE* slots, one entry per slot, NULL for an empty or deleted
 * slot. HeNEXT of every entry in a table is always NULL, so XS code
 * walking HvARRAY(hv)[i] via HeNEXT still works. Directly after the
 * slots, in the same allocation, follows struct xpvhv_swiss (the
 * number of tombstones) and the control bytes, one per slot plus
 * HV_SWISS_GROUP mirrored bytes (the first HV_SWISS_GROUP-1 control
 * bytes repeated, so a group can be loaded at any slot without
 * wrapping), rounded up to 8 bytes. The optional struct xpvhv_aux
 * (SvOOK) follows after that, see HvAUX. Use
 * PERL_HV_ARRAY_ALLOC_BYTES(HvMAX+1) for the size of the slots and
 * the control bytes; a zeroed array is an empty table.
 *
 * Control bytes:
 * HV_SWISS_EMPTY (0x00), HV_SWISS_DELETED (0x01, a tombstone), or
 * for a used slot 0x80 with the top 7 bits of the hash (H2). A probe
 * starts at the slot H1 = (hash * 0x9E3779B1) ror 7 (masked by
 * HvMAX) and compares
 * a whole group of control bytes at once with H2: 16 bytes with SSE2 on
 * x86_64 (_mm_movemask_epi8), else 8 bytes with portable SWAR on a
 * U64 (also on 32-bit), -DPERL_HASH_SWISS_SWAR forces it. Only on a
 * H2 match the hash and the key are compared. A group with an empty
 * slot ends the search; else the next group is probed quadratically
 * (triangular numbers of groups). The 32-bit hash value is kept in the
 * HEK, so a resize does not need to rehash the keys.
 *
 * Inline slots:
 * With -DPERL_HASH_SWISS_INLINE the slots of the hashes without
 * SVphv_HEARRAY (all besides the stashes, PL_strtab and the
 * refcounted_he_chain_2hv hashes) are struct hv_islot, with the value,
 * the hash and the short key or the HEK, see above. The functions
 * returning an HE* return an HE view of the slot, struct hv_view.
 * HvSLOTSIZE is the size of a slot, HvAUX and HvSWISS depend on it.
 *
 * Load and tombstones:
 * Deleting an entry marks its slot as deleted, or as empty when no full
 * group was ever probed through it. The table grows to the double size
 * when the used slots (keys including placeholders plus tombstones)
 * would exceed 7/8 of the slots, or the tombstones are dropped in
 * place when they dominate (less than 25/32 of the slots are keys).
 */
#  if ((defined(__x86_64__) && defined(__SSE2__)) || defined(_M_X64)) \
     && !defined(PERL_HASH_SWISS_SWAR)
#    define HV_SWISS_SSE2
#    define HV_SWISS_GROUP 16
#  else
#    define HV_SWISS_GROUP 8
#  endif
#  define HV_SWISS_EMPTY     0x00
#  define HV_SWISS_DELETED   0x01
#  define HV_SWISS_FULL      0x80
/* H2: the top 7 bits of the hash, the best mixed with FNV1A */
#  define HV_SWISS_H2(hash)  ((U8)(HV_SWISS_FULL | ((U32)(hash) >> 25)))
/* H1, the probe start: the slot index of the same PERL_HASH value,
   multiplied by the golden ratio and rotated right by 7. Not a second
   hash function, only a mix of the one hash. Without the
   multiplication the default FNV1A hash of similar keys (as "1" ..
   "1000000") clusters too much. H1 and H2 are also used by PL_symtab. */
#  define HV_SWISS_H1(hash)  HV_SWISS_ROR7((U32)(hash) * 0x9E3779B1U)
#  define HV_SWISS_ROR7(x)   (((x) >> 7) | ((x) << 25))
/* max. number of used slots (keys + tombstones) of a table of size slots */
#  define HV_SWISS_MAXLOAD(size) ((size) - ((size) >> 3))
#endif

#ifdef PERL_HASH_SWISS
/* The header of the control bytes */
struct xpvhv_swiss {
    U32 xhv_deleted;    /* number of tombstones */
    U32 xhv_pad;
};

/* bytes of the header and the control bytes after the slots */
#  define HV_SWISS_CTRL_BYTES(max) \
    ((sizeof(struct xpvhv_swiss) + (Size_t)(max) + 1 + HV_SWISS_GROUP + 7) & ~(Size_t)7)
#  ifdef PERL_HASH_SWISS_INLINE
#    define HvINLINE(hv)    (!(SvFLAGS(hv) & SVphv_HEARRAY))
#    define HvHEARRAY_on(hv) (SvFLAGS(hv) |= SVphv_HEARRAY)
#    define HvSLOTSIZE(hv)  (HvINLINE(hv) ? sizeof(struct hv_islot) : sizeof(HE*))
#    define HvISLOTS(hv)    ((struct hv_islot*)HvTABLE(hv))
#  else
#    define HvSLOTSIZE(hv)  sizeof(HE*)
#  endif
#  define HvSWISS(hv)   ((struct xpvhv_swiss*)((char*)HvTABLE(hv) \
                                + (Size_t)(HvMAX(hv)+1) * HvSLOTSIZE(hv)))
#  define HvCTRL(hv)    ((U8*)(HvSWISS(hv) + 1))
#  define HvDELETED(hv) (HvSWISS(hv)->xhv_deleted)
#  define HvAUX(hv)	((struct xpvhv_aux*)((char*)HvSWISS(hv) + HV_SWISS_CTRL_BYTES(HvMAX(hv))))
#endif

/* these hash entry flags ride on hent_klen (for use only in magic/tied HVs) */
#define HEf_SVKEY	-2	/* hent_key is an SV* */

#ifndef PERL_CORE
#  define Nullhv Null(HV*)
#endif
#define HvTABLE(hv)	((hv)->sv_u.svu_hash)
#if defined(PERL_HASH_SWISS_INLINE) && !defined(PERL_CORE)
/* most hashes have no HE* slots, see "SwissTable hashes" in perlguts */
#  define HvARRAY(hv)	HvARRAY_is_not_available_with_PERL_HASH_SWISS_INLINE_use_hv_iternext_or_HvHEARRAY
#else
#  define HvARRAY(hv)	HvTABLE(hv)
#endif
#ifndef HvINLINE
#  define HvINLINE(hv)	0
#endif
#define HvHEARRAY(hv)	(assert_(!HvINLINE(hv)) HvTABLE(hv))
#if defined(PERL_CORE) || defined(PERL_EXT)
/* Walking all slots i <= HvMAX of a hash in the core: HvSLOT_USED, or
   the entries in the slot with HvSLOT_HE and HvSLOT_HENEXT. For an
   inline slot HvSLOT_HE returns a view in hv_view_buf, which needs
   dHV_VIEW. */
#  ifdef PERL_HASH_SWISS_INLINE
#    define dHV_VIEW	struct hv_view hv_view_buf
#    define HvSLOT_HE(hv, i) (HvINLINE(hv)                               \
	? (HvSLOT_USED(hv, i)                                           \
	   ? Perl_hv_view_set(&hv_view_buf, &HvISLOTS(hv)[i]) : NULL)       \
	: HvTABLE(hv)[i])
#  else
#    define dHV_VIEW	dNOOP
#    define HvSLOT_HE(hv, i) (HvTABLE(hv)[i])
#  endif
#  ifdef PERL_HASH_SWISS
#    define HvSLOT_USED(hv, i)	(HvCTRL(hv)[i] & HV_SWISS_FULL)
#    ifdef PERL_FLAT_SYMTAB
/* the list of the entries of a virtual stash is in slot 0 */
#      define HvSLOT_HENEXT(he)	HeNEXT(he)
#    else
#      define HvSLOT_HENEXT(he)	NULL
#    endif
#  else
#    define HvSLOT_USED(hv, i)	(HvTABLE(hv)[i] != NULL)
#    define HvSLOT_HENEXT(he)	HeNEXT(he)
#  endif
/* a stash to be walked via its HE* slots */
#  ifdef PERL_HASH_SWISS_INLINE
#    define HvHEARRAY_ensure(hv) \
	STMT_START { if (HvINLINE(hv)) hv_to_hearray(hv); } STMT_END
#  else
#    define HvHEARRAY_ensure(hv) NOOP
#  endif
#endif

/*

=for apidoc Am|STRLEN|HvFILL|HV *const hv

See L</hv_fill>.

=cut

*/
#define HvFILL(hv)	Perl_hv_fill(aTHX_ MUTABLE_HV(hv))
#define HvMAX(hv)	((XPVHV*)SvANY(hv))->xhv_max
/* This quite intentionally does no flag checking first. That's your
   responsibility.  */
#ifndef PERL_HASH_SWISS
#define HvAUX(hv)	((struct xpvhv_aux*)&(HvTABLE(hv)[HvMAX(hv)+1]))
#endif
#define HvRITER(hv)	(*Perl_hv_riter_p(aTHX_ MUTABLE_HV(hv)))
#define HvEITER(hv)	(*Perl_hv_eiter_p(aTHX_ MUTABLE_HV(hv)))
#define HvRITER_set(hv,r)	Perl_hv_riter_set(aTHX_ MUTABLE_HV(hv), r)
#define HvEITER_set(hv,e)	Perl_hv_eiter_set(aTHX_ MUTABLE_HV(hv), e)
#define HvRITER_get(hv)	(SvOOK(hv) ? HvAUX(hv)->xhv_riter : HV_NO_RITER)
#define HvEITER_get(hv)	(SvOOK(hv) ? HvAUX(hv)->xhv_eiter : NULL)
/* cperl: a fetch must not move the found entry to the front of its
   bucket (PERL_PERTURB_KEYS_TOP) while the buckets are iterated: by the
   hash iterator, or by a walk over HvARRAY which reads the hash in
   between (gv_check, mro_gather_and_rename). Else the walk skips or
   repeats entries, endlessly with two moved entries [cperl #462]. */
#define HvNO_REORDER(hv) (SvOOK(hv) && (HvAUX(hv)->xhv_eiter             \
        || (HvAUX(hv)->xhv_aux_flags & (HvAUXf_SCAN_STASH|HvAUXf_NO_REORDER))))
#define HvRAND_get(hv)	(SvOOK(hv) ? HvAUX(hv)->xhv_rand : 0)
#define HvLASTRAND_get(hv)	(SvOOK(hv) ? HvAUX(hv)->xhv_last_rand : 0)
/* HvSTATIC must be combined with SvREADONLY! */
#define HvFLAGS(hv)      (SvOOK(hv) ? HvAUX(hv)->xhv_aux_flags : 0)
#define HvSTATIC_get(hv) (SvOOK(hv) ? HvAUX(hv)->xhv_aux_flags & HvAUXf_STATIC : 0)
#define HvSTATIC(hv)     HvSTATIC_get(hv)

#define HvNAME(hv)	HvNAME_get(hv)
#define HvNAMELEN(hv)   HvNAMELEN_get(hv)
#define HvENAME(hv)	HvENAME_get(hv)
#define HvENAMELEN(hv)  HvENAMELEN_get(hv)

#define HvPKGTYPE(hv) (hv && HvCLASS(hv) \
                        ? HvROLE(hv) ? "role" : "class" \
                       : "package")
#define HvPKGTYPE_NN(hv) HvCLASS(hv) \
                           ? HvROLE(hv) ? "role" : "class" \
                           : "package"
#define HvFIELDS_get(hv)  (SvOOK(hv) && HvCLASS(hv) \
                           ? HvAUX(hv)->xhv_aux_fields : NULL)
#define HvFIELDS(hv)      HvAUX(hv)->xhv_aux_fields

/* Checking that hv is a valid package stash is the
   caller's responsibility */
#define HvMROMETA(hv) (HvAUX(hv)->xhv_mro_meta \
                       ? HvAUX(hv)->xhv_mro_meta \
                       : Perl_mro_meta_init(aTHX_ hv))

#define HvNAME_HEK_NN(hv)			  \
 (						  \
  HvAUX(hv)->xhv_name_count			  \
  ? *HvAUX(hv)->xhv_name_u.xhvnameu_names	  \
  : HvAUX(hv)->xhv_name_u.xhvnameu_name		  \
 )
/* This macro may go away without notice.  */
#define HvNAME_HEK(hv) \
	(SvOOK(hv) && HvAUX(hv)->xhv_name_u.xhvnameu_name ? HvNAME_HEK_NN(hv) : NULL)
#define HvNAME_get(hv) \
	((SvOOK(hv) && HvAUX(hv)->xhv_name_u.xhvnameu_name && HvNAME_HEK_NN(hv)) \
			 ? HEK_KEY(HvNAME_HEK_NN(hv)) : NULL)
#define HvNAME_NN(hv) HEK_KEY(HvNAME_HEK_NN(hv))
#define HvNAMELEN_get(hv) \
	((SvOOK(hv) && HvAUX(hv)->xhv_name_u.xhvnameu_name && HvNAME_HEK_NN(hv)) \
				 ? HEK_LEN(HvNAME_HEK_NN(hv)) : 0)
#define HvNAMEUTF8(hv) \
	((SvOOK(hv) && HvAUX(hv)->xhv_name_u.xhvnameu_name && HvNAME_HEK_NN(hv)) \
				 ? HEK_UTF8(HvNAME_HEK_NN(hv)) : 0)
#define HvENAME_HEK_NN(hv)                                             \
 (                                                                      \
  HvAUX(hv)->xhv_name_count > 0   ? HvAUX(hv)->xhv_name_u.xhvnameu_names[0] : \
  HvAUX(hv)->xhv_name_count < -1  ? HvAUX(hv)->xhv_name_u.xhvnameu_names[1] : \
  HvAUX(hv)->xhv_name_count == -1 ? NULL                              : \
                                    HvAUX(hv)->xhv_name_u.xhvnameu_name \
 )
#define HvENAME_HEK(hv) \
	(SvOOK(hv) && HvAUX(hv)->xhv_name_u.xhvnameu_name ? HvENAME_HEK_NN(hv) : NULL)
#define HvENAME_get(hv) \
   ((SvOOK(hv) && HvAUX(hv)->xhv_name_u.xhvnameu_name && HvAUX(hv)->xhv_name_count != -1) \
			 ? HEK_KEY(HvENAME_HEK_NN(hv)) : NULL)
#define HvENAMELEN_get(hv) \
   ((SvOOK(hv) && HvAUX(hv)->xhv_name_u.xhvnameu_name && HvAUX(hv)->xhv_name_count != -1) \
				 ? HEK_LEN(HvENAME_HEK_NN(hv)) : 0)
#define HvENAMEUTF8(hv) \
   ((SvOOK(hv) && HvAUX(hv)->xhv_name_u.xhvnameu_name && HvAUX(hv)->xhv_name_count != -1) \
				 ? HEK_UTF8(HvENAME_HEK_NN(hv)) : 0)

/* the number of keys (including any placeholders) - NOT PART OF THE API */
#define XHvTOTALKEYS(xhv)	((xhv)->xhv_keys)

/*
 * HvKEYS gets the number of keys that actually exist(), and is provided
 * for backwards compatibility with old XS code. The core uses HvUSEDKEYS
 * (keys, excluding placeholders) and HvTOTALKEYS (including placeholders)
 */
#define HvKEYS(hv)		HvUSEDKEYS(hv)
#define HvUSEDKEYS(hv)		(HvTOTALKEYS(hv) - HvPLACEHOLDERS_get(hv))
#define HvTOTALKEYS(hv)		XHvTOTALKEYS((XPVHV*) SvANY(hv))
#define HvPLACEHOLDERS(hv)	(*Perl_hv_placeholders_p(aTHX_ MUTABLE_HV(hv)))
#define HvPLACEHOLDERS_get(hv)	(SvMAGIC(hv) ? Perl_hv_placeholders_get(aTHX_ (const HV *)hv) : 0)
#define HvPLACEHOLDERS_set(hv,p)	Perl_hv_placeholders_set(aTHX_ MUTABLE_HV(hv), p)

/* cperl only*/
#define HvSMALL(hv)		(HvTOTALKEYS(hv) <= PERL_HV_SMALL_MAX)
#define XHvSMALL(xhv)		(XHvTOTALKEYS(xhv) <= PERL_HV_SMALL_MAX)

#define HvSHAREKEYS(hv)		(SvFLAGS(hv) & SVphv_SHAREKEYS)
#define HvSHAREKEYS_on(hv)	(SvFLAGS(hv) |= SVphv_SHAREKEYS)
#define HvSHAREKEYS_off(hv)	(SvFLAGS(hv) &= ~SVphv_SHAREKEYS)

/* cperl only. basically if the class has a closed compile-time @ISA,
   and it's objects are copies of [@class::FIELDS]. */
#define HvCLASS(stash)          (SvFLAGS(stash) & SVphv_CLASS)
#define HvCLASS_on(stash)       (SvFLAGS(stash) |= SVphv_CLASS)
#define HvROLE(stash)           (HvFLAGS(stash) & HvAUXf_ROLE)
#define HvROLE_on(stash)        STMT_START {                            \
        if (!SvOOK(stash)) { hv_iterinit(stash); SvOOK_on(stash); }     \
        HvAUX(stash)->xhv_aux_flags |= HvAUXf_ROLE; } STMT_END
#define HvNATIVE(stash)         (HvFLAGS(stash) & HvAUXf_NATIVE)
#define HvNATIVE_on(stash,repr) STMT_START {                            \
        if (!SvOOK(stash)) { hv_iterinit(stash); SvOOK_on(stash); }     \
        HvAUX(stash)->xhv_aux_flags |= (repr); } STMT_END
#define HvNATIVE_LAYOUT(stash)  (SvOOK(stash) ? HvAUX(stash)->xhv_aux_native : NULL)
#define HvFIELDINFO(stash)      (SvOOK(stash) ? HvAUX(stash)->xhv_aux_fieldinfo : NULL)
#define HvP5CLASS(stash)        (HvFLAGS(stash) & HvAUXf_P5CLASS)
#define HvCLASS_SEALED(stash)   (HvFLAGS(stash) & HvAUXf_SEALED)
#define HvCLASS_OPEN(stash)     (HvFLAGS(stash) & HvAUXf_OPEN)
#define HvCLASS_NONLINEAR(stash) (HvFLAGS(stash) & HvAUXf_NONLINEAR)
/* The padname of the field ix at pad offset po, also at run-time */
#define HvFIELD_PADNAME(stash, ix, po) \
    (HvFIELDINFO(stash) && HvFIELDINFO(stash)[ix].pn \
     ? HvFIELDINFO(stash)[ix].pn : PAD_COMPNAME(po))

/* This is an optimisation flag. It won't be set if all hash keys have a 0
 * flag. Currently the only flags relate to utf8.
 * Hence it won't be set if all keys are 8 bit only. It will be set if any key
 * is utf8 (including 8 bit keys that were entered as utf8, and need upgrading
 * when retrieved during iteration. It may still be set when there are no longer
 * any utf8 keys.
 * See HVhek_ENABLEHVKFLAGS for the trigger.
 */
#define HvHASKFLAGS(hv)		(SvFLAGS(hv) & SVphv_HASKFLAGS)
#define HvHASKFLAGS_on(hv)	(SvFLAGS(hv) |= SVphv_HASKFLAGS)
#define HvHASKFLAGS_off(hv)	(SvFLAGS(hv) &= ~SVphv_HASKFLAGS)

#define HvLAZYDEL(hv)		(SvFLAGS(hv) & SVphv_LAZYDEL)
#define HvLAZYDEL_on(hv)	(SvFLAGS(hv) |= SVphv_LAZYDEL)
#define HvLAZYDEL_off(hv)	(SvFLAGS(hv) &= ~SVphv_LAZYDEL)

#ifndef PERL_CORE
#  define Nullhe Null(HE*)
#endif
#define HeNEXT(he)		(he)->hent_next
#define HeKEY_hek(he)		(he)->hent_hek
#define HeKEY(he)		HEK_KEY(HeKEY_hek(he))
#define HeKEY_sv(he)		(*(SV**)HeKEY(he))
#define HeKLEN(he)		HEK_LEN(HeKEY_hek(he))
#define HeKUTF8(he)  		HEK_UTF8(HeKEY_hek(he))
#define HeKWASUTF8(he)  	HEK_WASUTF8(HeKEY_hek(he))
#define HeKLEN_UTF8(he)  	(HeKUTF8(he) ? -HeKLEN(he) : HeKLEN(he))
#define HeKFLAGS(he)  		HEK_FLAGS(HeKEY_hek(he))
#ifdef PERL_HASH_SWISS_INLINE
/* HeNEXT of an HE view of an inline slot points to the value in the
   slot, else it is NULL in the SwissTable hashes */
#  define HeVALp(he)		((he)->hent_next ? (SV**)(he)->hent_next \
                                 : &(he)->he_valu.hent_val)
#  define HeVAL(he)		(*HeVALp(he))
#else
#  define HeVAL(he)		(he)->he_valu.hent_val
#endif
#define HeHASH(he)		HEK_HASH(HeKEY_hek(he))
/* Here we require a STRLEN lp */
#define HePV(he,lp)		((HeKLEN(he) == HEf_SVKEY) ?		\
				 SvPV(HeKEY_sv(he),lp) :                \
				 ((lp = (STRLEN)HeKLEN(he)), HeKEY(he)))
#define HeUTF8(he)		((HeKLEN(he) == HEf_SVKEY) ?		\
				 SvUTF8(HeKEY_sv(he)) :			\
				 (U32)HeKUTF8(he))
#define HeSTATIC(he)		(HEK_FLAGS(HeKEY_hek(he)) & HVhek_STATIC)

#define HeSVKEY(he)		((HeKLEN(he) == HEf_SVKEY) ? HeKEY_sv(he) : NULL)

#define HeSVKEY_force(he)	((HeKLEN(he) == HEf_SVKEY) ?		\
				  HeKEY_sv(he) :			\
				  newSVpvn_flags(HeKEY(he),		\
                                                 (STRLEN)HeKLEN(he),    \
                                                 SVs_TEMP |             \
                                      ( HeKUTF8(he) ? SVf_UTF8 : 0 )))
#define HeSVKEY_set(he,sv)	((HeKLEN(he) = HEf_SVKEY), (HeKEY_sv(he) = sv))

#ifndef PERL_CORE
#  define Nullhek Null(HEK*)
#endif
#define HEK_BASESIZE		STRUCT_OFFSET(HEK, hek_key[0])
#define HEK_HASH(hek)		(hek)->hek_hash
#define HEK_LEN(hek)		(hek)->hek_len
#define HEK_KEY(hek)		(hek)->hek_key
#define HEK_FLAGS(hek)	(*((unsigned char *)(HEK_KEY(hek))+HEK_LEN(hek)+1))
#define HEK_IS_SVKEY(hek) 	HEK_LEN(hek) == HEf_SVKEY

#define HVhek_UTF8	0x01 /* Key is utf8 encoded. */
#define HVhek_WASUTF8	0x02 /* Key is bytes here, but was supplied as utf8. */
#define HVhek_MASK	0x03

/* unmasked HEK_FLAGS, not relevant in hash-table comparisons */
#define HVhek_UNSHARED	0x08 /* This key isn't a shared hash key. */
#define HVhek_TAINTED	0x10 /* This key is tainted */
#define HVhek_STATIC	0x80 /* This key was statically allocated */

/* the following flags are options for functions, they are not stored in heks */
#define HVhek_FREEKEY	0x100 /* Internal flag to say key is Newx()ed.  */
#define HVhek_PLACEHOLD	0x200 /* Internal flag to create placeholder.
                               * (may change, but Storable is a core module) */
#define HVhek_KEYCANONICAL 0x400 /* Internal flag - key is in canonical form.
				    If the string is UTF-8, it cannot be
				    converted to bytes. */
/* not needed anymore: */
#define HVhek_ENABLEHVKFLAGS        (HVhek_MASK & ~(HVhek_UNSHARED))

#define HEK_UTF8(hek)		(HEK_FLAGS(hek) & HVhek_UTF8)
#define HEK_UTF8_on(hek)	(HEK_FLAGS(hek) |= HVhek_UTF8)
#define HEK_UTF8_off(hek)	(HEK_FLAGS(hek) &= ~HVhek_UTF8)
#define HEK_WASUTF8(hek)	(HEK_FLAGS(hek) & HVhek_WASUTF8)
#define HEK_WASUTF8_on(hek)	(HEK_FLAGS(hek) |= HVhek_WASUTF8)
#define HEK_WASUTF8_off(hek)	(HEK_FLAGS(hek) &= ~HVhek_WASUTF8)
#define HEK_UNSHARED(hek)	(HEK_FLAGS(hek) & HVhek_UNSHARED)
#define HEK_TAINTED(hek)	(HEK_FLAGS(hek) & HVhek_TAINTED)
#define HEK_TAINTED_on(hek)	(HEK_FLAGS(hek) |= HVhek_TAINTED)
#define HEK_STATIC(hek)		(HEK_FLAGS(hek) & HVhek_STATIC)

/* calculate HV array allocation */
#if defined(PERL_HASH_SWISS)
/* the HE* slots and the control bytes, see "SwissTable hashes" above */
#  define PERL_HV_ARRAY_ALLOC_BYTES(size) \
			((size) * sizeof(HE*) + HV_SWISS_CTRL_BYTES((size)-1))
/* the slots of the hv's layout and the control bytes */
#  define HV_ARRAY_ALLOC_BYTES(hv, size) \
			((size) * HvSLOTSIZE(hv) + HV_SWISS_CTRL_BYTES((size)-1))
#elif !defined(PERL_USE_LARGE_HV_ALLOC)
/* Default to allocating the correct size - default to assuming that malloc()
   is not broken and is efficient at allocating blocks sized at powers-of-two.
*/   
#  define PERL_HV_ARRAY_ALLOC_BYTES(size) ((size) * sizeof(HE*))
#else
#  define MALLOC_OVERHEAD 16
#  define PERL_HV_ARRAY_ALLOC_BYTES(size) \
			(((size) < 64)					\
			 ? (size) * sizeof(HE*)				\
			 : (size) * sizeof(HE*) * 2 - MALLOC_OVERHEAD)
#endif
#ifndef HV_ARRAY_ALLOC_BYTES
#  define HV_ARRAY_ALLOC_BYTES(hv, size) PERL_HV_ARRAY_ALLOC_BYTES(size)
#endif

/* Flags for hv_iternext_flags.  */
#define HV_ITERNEXT_WANTPLACEHOLDERS	0x01	/* Don't skip placeholders.  */

#define hv_iternext(hv)	hv_iternext_flags(hv, 0)
#define hv_magic(hv, gv, how) sv_magic(MUTABLE_SV(hv), MUTABLE_SV(gv), how, NULL, 0)
#define hv_undef(hv) Perl_hv_undef_flags(aTHX_ hv, 0)

#define Perl_sharepvn(pv, len, hash) HEK_KEY(share_hek(pv, len, hash))
#define sharepvn(pv, len, hash)	     Perl_sharepvn(pv, len, hash)

#define share_hek_he(hek)						\
    ((struct shared_he *)(((char *)hek)                                 \
     - STRUCT_OFFSET(struct shared_he, shared_he_hek)))
#define share_hek_hek(hek)						\
    (UNLIKELY(HEK_STATIC(hek)) ? (hek) :                                \
     (++(share_hek_he(hek)->shared_he_he.he_valu.hent_refcount),        \
     hek))

#define hv_store_ent(hv, keysv, val, hash)				\
    ((HE *) hv_common((hv), (keysv), NULL, 0, 0, HV_FETCH_ISSTORE,	\
		      (val), (hash)))
#ifdef PERL_CORE
#define hv_store_ent_void(hv, keysv, val, hash)				\
    ((void)hv_common((hv), (keysv), NULL, 0, 0, HV_FETCH_ISSTORE|HV_FETCH_JUST_SV,	\
		      (val), (hash)))
#endif

#ifdef PERL_HASH_SWISS_INLINE
/* no HE view of an inline slot, the SV** of the value is enough */
#  define HV_FETCH_EXISTS_FLAGS (HV_FETCH_ISEXISTS|HV_FETCH_JUST_SV)
#else
#  define HV_FETCH_EXISTS_FLAGS HV_FETCH_ISEXISTS
#endif
#define hv_exists_ent(hv, keysv, hash)					\
    cBOOL(hv_common((hv), (keysv), NULL, 0, 0, HV_FETCH_EXISTS_FLAGS, 0, (hash)))
#define hv_fetch_ent(hv, keysv, lval, hash)				\
    ((HE *) hv_common((hv), (keysv), NULL, 0, 0,			\
		      ((lval) ? HV_FETCH_LVALUE : 0), NULL, (hash)))
#define hv_delete_ent(hv, key, discard, hash)				\
    (MUTABLE_SV(hv_common((hv), (key), NULL, 0, 0, (discard)|HV_DELETE, \
			  NULL, (hash))))

#define hv_store_flags(hv, key, klen, val, hash, flags)			\
    ((SV**) hv_common((hv), NULL, (key), (klen), (flags),		\
		      (HV_FETCH_ISSTORE|HV_FETCH_JUST_SV), (val),	\
		      (hash)))

#define hv_store(hv, key, klen, val, hash)				\
    ((SV**) hv_common_key_len((hv), (key), (klen),			\
			      (HV_FETCH_ISSTORE|HV_FETCH_JUST_SV),	\
			      (val), (hash)))



#define hv_exists(hv, key, klen)					\
    cBOOL(hv_common_key_len((hv), (key), (klen), HV_FETCH_EXISTS_FLAGS, NULL, 0))

#define hv_fetch(hv, key, klen, lval)					\
    ((SV**) hv_common_key_len((hv), (key), (klen), (lval)		\
			      ? (HV_FETCH_JUST_SV | HV_FETCH_LVALUE)	\
			      : HV_FETCH_JUST_SV, NULL, 0))

#define hv_delete(hv, key, klen, discard)				\
    (MUTABLE_SV(hv_common_key_len((hv), (key), (klen),			\
				  (discard) | HV_DELETE, NULL, 0)))

/* Provide 's' suffix subs for constant strings (and avoid needing to count
 * chars). See STR_WITH_LEN in handy.h - because these are macros we cant use
 * STR_WITH_LEN to do the work, we have to unroll it. */
#define hv_existss(hv, key) \
    hv_exists((hv), ("" key ""), (sizeof(key)-1))

#define hv_fetchs(hv, key, lval) \
    hv_fetch((hv), ("" key ""), (sizeof(key)-1), (lval))

#define hv_deletes(hv, key, flags) \
    hv_delete((hv), ("" key ""), (sizeof(key)-1), (flags))

#define hv_name_sets(hv, name, flags) \
    hv_name_set((hv),("" name ""),(sizeof(name)-1), flags)

#define hv_stores(hv, key, val) \
    hv_store((hv), ("" key ""), (sizeof(key)-1), (val), 0)

/* Internal class fetchers which bypass not existing names */
#define hv_fetch_ifexists(hv, key, klen, lval) \
    ((SV**) hv_common_key_len((hv), (key), (klen), (lval)                \
              ? (HV_FETCH_ISEXISTS | HV_FETCH_JUST_SV | HV_FETCH_LVALUE) \
              : (HV_FETCH_ISEXISTS | HV_FETCH_JUST_SV), NULL, 0))
#define hv_fetchs_ifexists(hv, key, lval) \
    ((SV**) hv_common_key_len((hv), ("" key ""), (sizeof(key)-1), (lval) \
	      ? (HV_FETCH_ISEXISTS | HV_FETCH_JUST_SV | HV_FETCH_LVALUE) \
              : (HV_FETCH_ISEXISTS | HV_FETCH_JUST_SV), NULL, 0))
#define hv_fetch_ent_ifexists(hv, keysv, lval, hash)     \
    ((HE *) hv_common((hv), (keysv), NULL, 0, 0, (lval)  \
              ? (HV_FETCH_ISEXISTS | HV_FETCH_LVALUE)    \
              : HV_FETCH_ISEXISTS, NULL, (hash)))

#ifdef PERL_CORE

/* hv_fetch_ent returning &HeVAL(he), without the HE (view) */
#define hv_fetch_ent_svp(hv, keysv, lval, hash)			\
    ((SV **) hv_common((hv), (keysv), NULL, 0, 0,			\
		       ((lval) ? HV_FETCH_LVALUE : 0) | HV_FETCH_JUST_SV,	\
		       NULL, (hash)))

#define hv_fetchhek_ifexists(hv, hek, lval)     \
    ((SV **) hv_common((hv), NULL, HEK_KEY(hek), HEK_LEN(hek), HEK_UTF8(hek), \
                (lval) ? (HV_FETCH_ISEXISTS | HV_FETCH_JUST_SV | HV_FETCH_LVALUE) \
                       : (HV_FETCH_ISEXISTS | HV_FETCH_JUST_SV), \
                       NULL, HEK_HASH(hek)))

/* TODO: for HvSHAREKEYS(hv) use the SvIsCOW_shared_hash string
   after the hek as keysv, thus comparing ptrs not values.
   Maybe as new hv_{action}sharedhek() */

# define hv_storehek(hv, hek, val) \
    hv_common((hv), NULL, HEK_KEY(hek), HEK_LEN(hek), HEK_UTF8(hek),	\
	      HV_FETCH_ISSTORE|HV_FETCH_JUST_SV, (val), HEK_HASH(hek))
# define hv_fetchhek(hv, hek, lval) \
    ((SV **)								\
     hv_common((hv), NULL, HEK_KEY(hek), HEK_LEN(hek), HEK_UTF8(hek),	\
	       (lval)							\
		? (HV_FETCH_JUST_SV | HV_FETCH_LVALUE)			\
		: HV_FETCH_JUST_SV,					\
	       NULL, HEK_HASH(hek)))
# define hv_deletehek(hv, hek, discard) \
    hv_common((hv), NULL, HEK_KEY(hek), HEK_LEN(hek), HEK_UTF8(hek), \
	      (discard)|HV_DELETE, NULL, HEK_HASH(hek))
#endif

/* This refcounted he structure is used for storing the hints used for lexical
   pragmas. Without threads, it's basically struct he + refcount.
   With threads, life gets more complex as the structure needs to be shared
   between threads (because it hangs from OPs, which are shared), hence the
   alternate definition and mutex.  */

struct refcounted_he;

/* flags for the refcounted_he API */
#define REFCOUNTED_HE_KEY_UTF8		0x00000001
#ifdef PERL_CORE
# define REFCOUNTED_HE_EXISTS		0x00000002
#endif

#ifdef PERL_CORE

/* Gosh. This really isn't a good name any longer.  */
struct refcounted_he {
    struct refcounted_he *refcounted_he_next;	/* next entry in chain */
#ifdef USE_ITHREADS
    U32                   refcounted_he_hash;
    U32                   refcounted_he_keylen;
#else
    HEK                  *refcounted_he_hek;	/* hint key */
#endif
    union {
	IV                refcounted_he_u_iv;
	UV                refcounted_he_u_uv;
	STRLEN            refcounted_he_u_len;
	void		 *refcounted_he_u_ptr;	/* Might be useful in future */
    } refcounted_he_val;
    U32	                  refcounted_he_refcnt;	/* reference count */
    /* First byte is flags. Then NUL-terminated value. Then for ithreads,
       non-NUL terminated key.  */
    char                  refcounted_he_data[1];
};

/*
=for apidoc m|SV *|refcounted_he_fetch_pvs|const struct refcounted_he *chain|"key"|U32 flags

Like L</refcounted_he_fetch_pvn>, but takes a literal string
instead of a string/length pair, and no precomputed hash.

=cut
*/

#define refcounted_he_fetch_pvs(chain, key, flags) \
    Perl_refcounted_he_fetch_pvn(aTHX_ chain, STR_WITH_LEN(key), 0, flags)

/*
=for apidoc m|struct refcounted_he *|refcounted_he_new_pvs|struct refcounted_he *parent|"key"|SV *value|U32 flags

Like L</refcounted_he_new_pvn>, but takes a literal string
instead of a string/length pair, and no precomputed hash.

=cut
*/

#define refcounted_he_new_pvs(parent, key, value, flags) \
    Perl_refcounted_he_new_pvn(aTHX_ parent, STR_WITH_LEN(key), 0, value, flags)

/* Flag bits are HVhek_UTF8, HVhek_WASUTF8, then */
#define HVrhek_undef	0x00 /* Value is undef. */
#define HVrhek_delete	0x10 /* Value is placeholder - signifies delete. */
#define HVrhek_IV	0x20 /* Value is IV. */
#define HVrhek_UV	0x30 /* Value is UV. */
#define HVrhek_PV	0x40 /* Value is a (byte) string. */
#define HVrhek_PV_UTF8	0x50 /* Value is a (utf8) string. */
/* Two spare. As these have to live in the optree, you can't store anything
   interpreter specific, such as SVs. :-( */
#define HVrhek_typemask 0x70

#ifdef USE_ITHREADS
/* A big expression to find the key offset */
#define REF_HE_KEY(chain)						\
	((((chain->refcounted_he_data[0] & 0x60) == 0x40)		\
	    ? chain->refcounted_he_val.refcounted_he_u_len + 1 : 0)	\
	 + 1 + chain->refcounted_he_data)
#endif

#  ifdef USE_ITHREADS
#    define HINTS_REFCNT_LOCK		MUTEX_LOCK(&PL_hints_mutex)
#    define HINTS_REFCNT_UNLOCK		MUTEX_UNLOCK(&PL_hints_mutex)
#  else
#    define HINTS_REFCNT_LOCK		NOOP
#    define HINTS_REFCNT_UNLOCK		NOOP
#  endif
#endif

#ifdef USE_ITHREADS
#  define HINTS_REFCNT_INIT		MUTEX_INIT(&PL_hints_mutex)
#  define HINTS_REFCNT_TERM		MUTEX_DESTROY(&PL_hints_mutex)
#else
#  define HINTS_REFCNT_INIT		NOOP
#  define HINTS_REFCNT_TERM		NOOP
#endif

/* Hash actions
 * Passed in PERL_MAGIC_uvar calls
 */
#define HV_DISABLE_UVAR_XKEY	0x01
/* We need to ensure that these don't clash with G_DISCARD, which is 2, as it
   is documented as being passed to hv_delete().  */
#define HV_FETCH_ISSTORE	0x04
#define HV_FETCH_ISEXISTS	0x08
#define HV_FETCH_LVALUE		0x10
#define HV_FETCH_JUST_SV	0x20
#define HV_DELETE		0x40
#define HV_FETCH_EMPTY_HE	0x80 /* Leave HeVAL null. */
#define HV_FETCH_NO_SV         0x100 /* HeVAL is not a SV* */
/* TODO: combinations
   fetch || store (STORE IFEMPTY) (strtab, magic) "fetch-as-store"
   fetch && delete (strtab)
   exists || lvalue (LVALUE IFNOTEXIST) (tied mderef)
*/

/* Must not conflict with HVhek_UTF8 */
#define HV_NAME_SETALL		0x02

#ifdef PERL_CORE
/* return actions for internal hv_common_magical() */
#define HV_COMMON_MAGICAL_RETURNS         0
#define HV_COMMON_MAGICAL_IGNORE          1
#define HV_COMMON_MAGICAL_ENV_IS_CASELESS 2
#endif

/*
=for apidoc newHV

Creates a new HV.  The reference count is set to 1.

=cut
*/

#define newHV()	MUTABLE_HV(newSV_type(SVt_PVHV))

#include "hv_func.h"

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
