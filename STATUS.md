# cperl status

[![testsuite](https://github.com/perl11/cperl/actions/workflows/testsuite.yml/badge.svg?branch=master)](https://github.com/perl11/cperl/actions/workflows/testsuite.yml) [![verify-lockfile](https://github.com/perl11/cperl/actions/workflows/verify-lockfile.yml/badge.svg?branch=master)](https://github.com/perl11/cperl/actions/workflows/verify-lockfile.yml) [![Coverity Status](https://scan.coverity.com/projects/6933/badge.svg)](https://scan.coverity.com/projects/perl11-cperl) [perl11.github.io/cperl/STATUS.html](perl11.github.io/cperl/STATUS.html) [Sponsor](https://github.com/users/rurban/sponsorship) [![Average time to resolve an issue](http://isitmaintained.com/badge/resolution/perl11/cperl.svg)](http://isitmaintained.com/project/perl11/cperl "Average time to resolve an issue") [![Percentage of issues still open](http://isitmaintained.com/badge/open/perl11/cperl.svg)](http://isitmaintained.com/project/perl11/cperl "Percentage of issues still open")

The name **cperl** stands for **a perl with classes, types, compiler
support, continuation of perl5 development** or just a **company-friendly
perl**.

cperl started Feb. 2015 when `:const` was added, parrot was killed and
it became clear that optimizing for fun is better than waiting for
someone else to allow it, and the ongoing destruction has to be
stopped, even if it will cause a massive blame game.

Currently it is about 20% faster than perl5 overall, >2x faster then
5.14 and uses the least amount of memory measured since 5.6, i.e. less
than 5.10 and 5.6.2, which were the previous leaders. While perl5.22
uses the most memory yet measured. cperl 5.24-5.28 are about 2x
faster than 5.22 in bigger real-world applications. Esp. function
calls with signatures are 2x faster, normal functions with a `my(..) =
@_;` prolog are automatically promoted to signatures.

But only a minor number of needed features are yet merged.  The plan
was to support most perl5-compatible perl6 features (*"do not break
CPAN"*), improve performance and memory usage, re-establish compiler
(`B::C`) support, re-establish perl5 core development which
essentially stopped 2002, use perl6-like development policies, better
security fixes and maintenance than the upstream p5p perl5, and stop
the ongoing destruction going on in p5p. See [README.cperl](perlcperl.html).

Almost perl6-like classes, roles, methods, fields. classes are
user-facing types, and support for types, restricted stashes and fast
fields is builtin.

Tested and developed on linux and darwin 64bit. Every push is tested
with [GitHub Actions](https://github.com/perl11/cperl/actions/workflows/testsuite.yml):
linux default, DEBUGGING, threads, quadmath/long double, asan, the LLVM jit,
miniperl, macOS, Windows MSVC and mingw64. The actions are pinned in
`.github/workflows/actions.lock`.
The BSD's and Solaris are only tested before a release.

The current stable releases are

* [5.30.0c](https://github.com/perl11/cperl/releases/tag/cperl-5.30.0) - [perl5300cdelta](perl5300cdelta.html).
* [5.28.2c](https://github.com/perl11/cperl/releases/tag/cperl-5.28.2) - [perl5282cdelta](perl5282cdelta.html).
* [5.26.5c](https://github.com/perl11/cperl/releases/tag/cperl-5.26.5) - [perl5265cdelta](perl5265cdelta.html).
  
We also have:

* [5.24.4c](https://github.com/perl11/cperl/releases/tag/cperl-5.24.4) - [perl5244cdelta](perl5244cdelta.html),
* [5.22.5c](https://github.com/perl11/cperl/releases/tag/cperl-5.22.5) - [perl5225cdelta](perl5225cdelta.html).

All tests pass. CPAN works.
Some fixes in my [rurban/distroprefs](https://github.com/rurban/distroprefs/) repo for certain CPAN modules are needed.

v5.24.0c, v5.24.1c and v5.24.3c have
[about 24 fixes](perldelta.html#Known-Problems-fixed-elsewhere),
for problems which are not fixed in perl-5.24.1.  Ditto with 5.26,
cperl-5.22.4c had about 20 fixes which were not in perl-5.22.3.
Similar numbers for v5.30.0c, as p5p is continuously
adding more API, security and performance problems than fixing.
Since cperl development is about 10x faster than p5p
development, and damage done within p5p increases, these numbers do
increase over time.

![Memory usage: perl -e0](cperl-m0.png)

![Memory usage: with Config_heavy](cperl-p0.png)

![Memory usage with unicode s///i](cperl-p1.png)

[![Benchmarks](cperl-bench30.png)](bench-all/index.html)
For all versions see [bench-all/](bench-all/index.html)

# In the upcoming 5.32.0c (master)

* merged perl5 5.32.0
* experimental [macros](https://github.com/perl11/cperl/issues/261)
* chained comparisons, like `0 < $x <= $y < 256` [#401](https://github.com/perl11/cperl/issues/401)
* [inlined functions](https://github.com/perl11/cperl/issues/23)
* [native unboxed types](https://github.com/perl11/cperl/issues/14) `int`, `uint`, `num`
* [class :native](https://github.com/perl11/cperl/issues/314): C struct, union and pointer classes for the ffi
* [classes use the C3 mro](https://github.com/perl11/cperl/issues/312)
* [the LLVM jit](https://github.com/perl11/cperl/issues/220), `perl -j`, with a code cache
* lexical extern subs, better ffi argument and return conversions
* static, read-only COW strings: `SVppv_STATIC` [#8](https://github.com/perl11/cperl/issues/8)
* exact IV/UV arithmetic with the overflow builtins, also on 32bit [#2](https://github.com/perl11/cperl/issues/2)
* cperl versions with the `c` suffix everywhere: `use v5.32.0c`, `package Foo 1.0c` [#211](https://github.com/perl11/cperl/issues/211)
* user-type checks on assignment under `use types` [#247](https://github.com/perl11/cperl/issues/247)
* `getcwd` with paths longer than `PATH_MAX` [#270](https://github.com/perl11/cperl/issues/270)
* `-Wconversion` clean public headers [#203](https://github.com/perl11/cperl/issues/203)
* `make install-base`, `make install-nobase` [#328](https://github.com/perl11/cperl/issues/328)
* static perls and `perlcc --staticxs` work again [#423](https://github.com/perl11/cperl/issues/423)
* many `perl -d` debugger fixes [#360](https://github.com/perl11/cperl/issues/360)
* security: CVE-2020-10543, CVE-2020-12723, CVE-2018-25032 (zlib),
  CVE-2023-31484 (CPAN.pm), CVE-2023-31486 (HTTP::Tiny verifies TLS),
  CVE-2020-11022/11023 (jQuery in Devel::NYTProf)

Fixed issues:
[#2](https://github.com/perl11/cperl/issues/2),
[#8](https://github.com/perl11/cperl/issues/8),
[#14](https://github.com/perl11/cperl/issues/14),
[#22](https://github.com/perl11/cperl/issues/22),
[#23](https://github.com/perl11/cperl/issues/23),
[#59](https://github.com/perl11/cperl/issues/59),
[#172](https://github.com/perl11/cperl/issues/172),
[#185](https://github.com/perl11/cperl/issues/185),
[#203](https://github.com/perl11/cperl/issues/203),
[#211](https://github.com/perl11/cperl/issues/211),
[#221](https://github.com/perl11/cperl/issues/221),
[#247](https://github.com/perl11/cperl/issues/247),
[#261](https://github.com/perl11/cperl/issues/261),
[#270](https://github.com/perl11/cperl/issues/270),
[#312](https://github.com/perl11/cperl/issues/312),
[#314](https://github.com/perl11/cperl/issues/314),
[#328](https://github.com/perl11/cperl/issues/328),
[#357](https://github.com/perl11/cperl/issues/357),
[#360](https://github.com/perl11/cperl/issues/360),
[#367](https://github.com/perl11/cperl/issues/367),
[#401](https://github.com/perl11/cperl/issues/401),
[#404](https://github.com/perl11/cperl/issues/404),
[#405](https://github.com/perl11/cperl/issues/405),
[#408](https://github.com/perl11/cperl/issues/408),
[#409](https://github.com/perl11/cperl/issues/409),
[#416](https://github.com/perl11/cperl/issues/416),
[#420](https://github.com/perl11/cperl/issues/420),
[#421](https://github.com/perl11/cperl/issues/421),
[#423](https://github.com/perl11/cperl/issues/423),
[#424](https://github.com/perl11/cperl/issues/424),
[#425](https://github.com/perl11/cperl/issues/425),
[#426](https://github.com/perl11/cperl/issues/426),
[#427](https://github.com/perl11/cperl/issues/427),
[#429](https://github.com/perl11/cperl/issues/429),
[#430](https://github.com/perl11/cperl/issues/430),
[#432](https://github.com/perl11/cperl/issues/432),
[#433](https://github.com/perl11/cperl/issues/433),
[#435](https://github.com/perl11/cperl/issues/435),
perl #123878, #129027, #101640, #49594, B-C #394.
See [perlcdelta](perlcdelta.html).

# In the latest stable releases are the following major features:

* coretypes (Int, UInt, Num, Str. lowercase native types accepted)
* types in signatures as designed and also as attribute.
* signatures are 2x faster, not 2x slower as with 5.24 or almost as slow
  as without as with 5.26.
* function return types declarations as attribute
* type-check assignments, since 5.26 also for user-types
* many more builtin function attributes
* shaped arrays with compile-time checks and optims
* static loop optims, eliminated run-time bounds checks, faster loops
* fast arithmetic overflow
* convert static method to subs
* Config as XS
* strict, attributes, DynaLoader, XSLoader as builtin packages, rewritten in C.
  Security fixes for DynaLoader.
* changed default hash function to the fastest FNV1A *(as in the stableperl fork)*
* changed the hash collision strategy from randomize to the usual move-to-front
* changed the default hash fill rate from 100% to 90%. It's tunable via ccflags and
  still fast.
* cperl has besides java the only secure hash table implementation of all popular
  dynamic scripting languages or static languages with internal hash table support.
  Other secure hash tables are only found in glibc, bsd or unix kernels or various
  public services. It's still the slowest and worst written though.
* seperate XS and PP XS calls dynamically with a new enterxssub op
* -DI and -Dk
* added many unicode ops
* improved build system (make -s, faster, CC vs LD confusion)
* hash keys keep the tainted info. see [perlsec](http://perldoc.perl.org/perlsec.html#Taint-mode)
  There are no known taint loopholes anymore.
* fixes ops and modules using lexical `$_`. The lexical topic feature is supported.
* fixed the encoding pragma, it is undeprecated.
* readonly packages can be cloned with threads.
* security and overlarge data fixes for Storable and YAML.
* include B::C (the compiler), Cpanel::JSON::XS, YAML::Safe, Devel::NYTProf, Term::ReadKey
* improved redefined warnings.
* cperl specific toolchain modules, with support for cperl-only module.
  versions with a 'c' suffix, and 10x faster JSON and YAML usage. (esp. with cpan).
* many typed and modernized core modules, where signatures and types make
  sense and cause not much trouble.
* many security fixes for Unicode symbols. no mixed scripts, normalized, no \0.
* handle method calls on protected stashes.
* disallow silent overflows of hash and array indices or string/name lengths.
  New "Too many elements" error and many new "overlarge" or "too large" panics.
* harmonize overlarge (>2GB) data, max. I64/I32 string and array lengths,
  and U32 hash keys. You can properly access all elements, unlike with perl5.
  Do not silently wrap around indices or counts, do not silently truncate
  overlarge data as in perl5 upstream.
* special handling for security warnings: protect against hash flood DoS. Warn on
  all known public attacks, as metasploit bind/reverse shells or the Storable attack
  with the new `warn_security` API.
  Since v5.25.1c such security warnings are logged at STDERR/syslog with the
  remote user/IP.
* Support clang LTO "link time optimizations", using proper linkage attributes.
  -fsanitize=cfi instead of -fstack-protector not yet.
* Reproducible builds are default since v5.25.2c
* Unicode *Moderately Restrictive Level* security profile for identifiers.
  cperl is the only known unicode-enabled language following any
  recommended security practice. python 3 does normalization but not any
  restriction level. perl5+6, ruby, php, javascript, java, c#, python, julia,
  haskell, lua, swift ... allow all insecure confusable characters and arbitrary
  mixed scripts in identifiers.
* undeprecate qw-as-parens with for. 'for qw(a b c) { print }' works again.
* constant fold unpack in scalar context
* UNITCHECK global phase introspection
* base/fields classes behave now like closed cperl classes: The ISA is readonly,
  inheritance checks are performed at compile-time already.
* Support restricted stashes, i.e. closed classes, esp. method lookup, destruction
  and readonly ISA.
* study with HASH, ARRAY, CODE
* enhanced dtrace probes
* support for long path names, > 4096
* support for unicode BOMs, setting the unicode hints
* Fast and proper object orientation. User facing classes. class, role, method,
  multi, has, is, does keywords, proper fields, Mu superclass.
* thread-safety on darwin for uselocale
* hash slice consistency, no autovivification as sub args
* no perl4 `'` package seperator, `'` was illegal with 5.26c, and later not
  expanded to `::` anymore
* warn when hash keys are changed during iteration, use hashiter;
* Less m/{}/ Unescaped left brace in regex is deprecated here warnings
* keep utf8 flag for method names
* ffi - a builtin foreign function interface
* defaults to -flto compilation "Link Time Optimization"
* many more and much better dump functions.

Most of them only would have a chance to be merged upstream if a p5p
committer would have written it.

But some features revert decisions p5p already made. See
[README.cperl](perlcperl.html).  When in doubt I went with the
decisions and policies perl6 decided on and perl5 made before 2001,
before p5p went downwards. It is very unlikely that p5p will revert
their own design mistakes. It never happened so far.

# Installation

## From source

Download the latest .tar.gz or .tar.bz2 from [github.com/perl11/cperl/releases/](https://github.com/perl11/cperl/releases/)

    tar xfz cperl-5.VER
    cd cperl-5.VER
    ./Configure -sde
    make -s -j4 test
    sudo make install

## Binary packages

Note: The rpm and debian repositories below were last updated with
cperl-5.30.0 in July 2019, and their signing keys have expired
(debian 2020-01-08, rpm 2021-06-29). The debian repository has no
`Release.gpg` or `InRelease` signature, so `apt update` rejects it as
not signed [cperl #403]. Until they are republished, build from
source, or install an unverified package from the pool, e.g.
[cperl_5.30.0-1_amd64.deb](http://perl11.github.io/deb/pool/main/c/cperl/cperl_5.30.0-1_amd64.deb)
with `apt install ./cperl_5.30.0-1_amd64.deb`.

## rpm

add this file to `/etc/yum.repos.d/perl11.repo`, with either `el6` or `el7`.
`el6` for Centos6 and older Fedora and RHEL, `el7` for Centos7 and newer variants.

    [perl11]
    name=perl11
    baseurl=http://perl11.github.io/rpm/el7/$basearch
    enabled=1
    gpgkey=http://perl11.github.io/rpm/RPM-GPG-KEY-rurban
    gpgcheck=1

run as root: `yum update; yum install cperl`

## debian

add this file to `/etc/apt/sources.list.d/perl11.list`

    deb http://perl11.github.io/deb/ sid main

run as root:

    apt update
    wget http://perl11.github.io/deb/rurban.gpg.key
    apt-key add rurban.gpg.key
    apt install cperl

## osx

download the pkg installer from [http://perl11.github.io/osx/](http://perl11.github.io/osx/)

## windows

download the self-extracting zip from [http://perl11.github.io/win/](http://perl11.github.io/win/)
and install it into `C:\cperl` via the `cperl-5.26.1.3407-win32.exe -InstallPath="C:\\cperl"`
cmdline option, or install the latest msvc `.zip` or mingw `.tar.xz` files.
Preferred is now mingw, which works fine parallel to the current strawberry perl
installation.

# Known bugs

The -d debugger works, but does not check signature arguments (signature subs are rewritten to plain shift code under -d).

See the github issues: [github.com/perl11/cperl/issues](https://github.com/perl11/cperl/issues?q=is%3Aissue+is%3Aopen+label%3Abug)

The following CPAN modules have no patches for 5.28.0c yet:

* autovivification (mderef rpeep changes)
* TryCatch
* Catalyst::Runtime

Time::Tiny, Date::Tiny, DateTime::Tiny feature DateTime::locale broken
since 5.22.  Unrelated to cperl, -f force install.

Many other packages clash with an unneeded mix of Test::More in inc/
or t/.  Some other use wrong undocumented Test-Simple calls, which the
modernized improvement complains about, or use Test2, which is
unsupported and not recommended to use in its current state.
In a Test2 branch is a fixed version which is still 20% slower.

# Known problems

Since 5.24.1c with some modernized core modules some signatures are
pretty strictly typed to catch wrong usages and enforce better code.
See the `Test::More::skip()` [FAQ](https://github.com/perl11/cperl/issues/153#issuecomment-224515895) or below.
Patches are needed for `Module::Build`, `IO::Socket::SSL` and `Net::SSLeay`.

* -d debugging does not check signature arguments.
* Stricter Test::More::skip
* Stricter Test::More types and API
* Readonly Config (XSConfig), use Mock::Config instead.
  (*also affects perl5 with the XSConfig module*)
* Readonly use base @ISA (*since 5.26.0c*)
* %hash = map under [use strict](/blog/strict-hashpairs.html) (hashpairs since 5.27.0)
* subroutine names with `'` where illegal with 5.26c.
* Incomplete OO: native classes, eval, mop. inlining not yet fully implemented.

Breakage is much less than with a typical major perl5 release, and the
patches for most common CPAN modules are provided in
my [rurban/distroprefs](https://github.com/rurban/distroprefs/), so
the upgrade is seemless. 
E.g. Test2 (the new Test::Simple) broke >15 modules without any
patches. Test2 is not yet supported, as it is still 20% slower, and
has no significant benefit over the old Test-Simple. And they chose to break
the API and performance, instead of letting users select the new Test2 module.

Beware of modules with `inc/Test`. This is broken. Remove this dir and try
to reinstall again.

# FAQ

## Test::More::skip errors

**skip** has the historical problem of mixed up arguments of `$why`
and `$count`, so those arguments are now stricter typed to catch all
wrong arguments. At compile-time.

When you use one or two args for `Test::More::skip()`, they need to
properly typed.

I.e.

**Mandatory:**

    skip $why, 1               => skip "$why", 1

    plan tests => 1;
    SKIP: { skip }             => SKIP: { skip "", 1; }

**Recommended:**

    skip "why", scalar(@skips) => skip "why", int(@skips)

    skip "why", 2*$skips       => skip "why", int(2*$skips)

**Rationale**:

`skip()` is a special case that the two args are very often mixed
up. This error had previously to be detected at run-time with a
fragile \d regex check. And in most cases this problem was never
fixed, e.g. in `Module::Build`.

Only with checking for strict types I could detect and fix all of the
wrong usages, get rid of the unneeded run-time check, the code is
better, all errors are detected at compile time, and not covered at
run-time and with the new strict types the code is much more readable,
what is the `str $why` and what the `UInt $count` argument.

**When the `$count` can be optional**

The Test::More docs state the following:
*It's important that $how_many accurately reflects the number of tests
in the SKIP block so the # of tests run will match up with your plan.
If your plan is no_plan $how_many is optional and will default to 1.*

I.e. Only with plan tests => 'no_plan' a bare skip is allowed.

`$count` can never be a NV, thus `:Numeric` (which would allow
`2*$skip`) is wrong. It needs to be `:UInt`. The used range op
(`pp_flip`) would die at run-time with a overflowed number. `die
"Range iterator outside integer range"`. `$count := -1` will lead to
test timeouts.

Note that cperl doesn't yet check `UInt` types at run-time for
negative values. This might change in later versions with the `use
types` pragma.  For now the `$count` type is relaxed to `:Numeric` to
permit simple arithmetic.

`scalar(@array)` for array or hash length is also bad code, it needs
to be replaced with `int(@array)`.  Such a length can never be a NV or
PV, it is always a UInt. Using `int()` is clearer and better, at least
for cperl.

This is also the answer to the question why `scalar(@array)` is
considered bad, and why counts and lengths cannot overflow.

# Branch overview

## Older bugfixes for perl5 upstream

* [merge-upstream](http://github.com/perl11/cperl/commits/merge-upstream)

This could have been easily taken up upstream, was already perlbug'ed and
published, and did not violate any of the p5p commit policies and
previous decisions.  From those 47 patches 2 were taken, some
were rejected and 2 were butchered, i.e. rewritten in a worse way.

## Almost ready branches, only minor tests are failing

Those branches could have theoretically been merged upstream, but the chances
are limited. So they are based on master.

* feature/unroll-loops

  [code](http://github.com/perl11/cperl/commits/feature/unroll-loops)
  
  needs the merged sub inliner

* [feature/CM-367-cperl-warnings-xs-carp](http://github.com/perl11/cperl/commits/feature/CM-367-cperl-warnings-xs-carp)
* [feature/CM-367-cperl-carp-builtin](http://github.com/perl11/cperl/commits/feature/CM-367-cperl-carp-builtin)
* [feature/gh9-warnings-xs](https://github.com/perl11/cperl/issues/9)
  
  [code](http://github.com/perl11/cperl/commits/feature/gh9-warnings-xs)
  
  much faster and much less memory, but 3 minor scope tests fails.

* [feature/gh21-exact_arith_num](https://github.com/perl11/cperl/issues/21)
  
  [code](http://github.com/perl11/cperl/commits/feature/gh21-exact_arith_num)
q

* [feature/gh6-no-miniperl](https://github.com/perl11/cperl/issues/6)
  
  [code](http://github.com/perl11/cperl/commits/feature/gh6-no-miniperl)
  
  Need to fix some Makefile deps and break cross-references.

* [feature/CM-626-cperl-use-dots](http://github.com/perl11/cperl/commits/feature/CM-626-cperl-use-dots)
  
  works, but unsure if good enough. `.` instead of `->` works only for
  a few method calls and clashes with string concat. A disruptive
  design decision, which probably cannot be backported. Chip has a
  perl6-like patch which changes `.` to `~` for string concat also,
  but this doesn't accept valid perl5 syntax then. A blocker.

* [feature/gh102-smallhash](https://github.com/perl11/cperl/issues/102)
  
  [code](http://github.com/perl11/cperl/commits/feature/gh102-smallhash)
  
  optimize the speed for small hashes, less keys, inline 3-7 as array.
  esp. needed for the new objects. redis has a limit of 256 (zipmap)
  favoring linear search over hash lookups. with those we could think
  of using hashes again more often. now they are way too slow for everything.

* [feature/gh176-unexec](https://github.com/perl11/cperl/issues/176)
  
  [code](http://github.com/perl11/cperl/commits/feature/gh176-unexec)
  
  compile/dump to native code via emacs unexec, on most platforms.
  Questionable if to keep our private malloc soon.

* [feature/gh141-smallstring](https://github.com/perl11/cperl/issues/141)
  
  [code](http://github.com/perl11/cperl/commits/feature/gh141-smallstring)
  
  optimize space for small strings.

and various [hash tables refactorings](https://github.com/perl11/cperl/issues/24).
See below.

* [feature/gh205-Test2](https://github.com/perl11/cperl/issues/205)
  
  [code](http://github.com/perl11/cperl/commits/feature/gh205-Test2)
  
* [feature/gh21-locale-hints](https://github.com/perl11/cperl/issues/21)
  
  [code](http://github.com/perl11/cperl/commits/feature/gh21-locale-hints)
  
* feature/iassign - iassign superop
  
  [code](http://github.com/perl11/cperl/commits/feature/iassign)
  
## A bit more work is needed for

These are major new features, and have no chance to be merged upstream.
They also revert some wrong decisions p5p already made.

* [gh16-multi-master](https://github.com/perl11/cperl/issues/16)
  
  (use mro on classes and class :native are merged)
  array and hash field syntax ($obj->array[0], $obj->hash{key}),
  :before, :after, :around method composition,
  multiple dispatch (fast for binary, slow for mega),
  tiny MOP (Metamodel::ClassHOW).

* native `str` and natively typed arrays (int, uint, num are merged, [#14](https://github.com/perl11/cperl/issues/14))

* [featurex/gh24-new-hash-table](https://github.com/perl11/cperl/issues/24)

  [code](http://github.com/perl11/cperl/commits/featurex/gh24-new-hash-table)

  lots of small attempts, but still too hairy. might need a complete hash table rewrite.
  getting there, but not yet finished for 5.28. The goal is 5.30c.

* various more hash tables:

  [featurex/gh24-one-word-ahe](http://github.com/perl11/cperl/commits/featurex/gh24-one-word-ahe), 
  [featurex/gh24-open-hash](http://github.com/perl11/cperl/commits/featurex/gh24-open-hash), 
  [feature/gh378-swisstable](https://github.com/perl11/cperl/issues/378):
  [code](http://github.com/perl11/cperl/commits/feature/gh378-swisstable),
  SwissTable hashes with `-Dusehashswiss`.
  Not faster yet: optimized x86_64 builds, chained hashes vs SwissTable
  (SSE2, and the portable SWAR 8-byte groups), CPU ns per operation,
  medians of 7 runs with `Porting/bench-hash.pl`:

  | case | keys | chained | swiss | swar |
  |---|---:|---:|---:|---:|
  | insert | 1e6 | 570 | 1051 | 1069 |
  | hit | 1e5 | 121 | 105 | 104 |
  | hit | 1e6 | 153 | 193 | 199 |
  | miss | 1e6 | 142 | 100 | 95 |
  | delete | 1e6 | 244 | 394 | 399 |
  | iterate | 1e6 | 261 | 401 | 405 |
  | wordcount | - | 109 | 119 | 119 |

  Misses are 13-33% faster in mid-sized and large hashes, but every
  operation needs 5-17% more instructions, inserts, deletes, iteration
  and large-hash hits are slower, and it uses about 4% more memory per key.
  The slots still point to separate `HE` and `HEK` allocations, so the
  control bytes add one more cache line instead of replacing one. It
  needs inline hashes and short keys in the slots to pay off, which
  breaks the `HE`/`HvARRAY` compatibility for XS.

* SwissTable hashes [cperl #378](https://github.com/perl11/cperl/issues/378):
  [feature/gh378-swisstable](http://github.com/perl11/cperl/commits/feature/gh378-swisstable)
  (-Dusehashswiss) and
  [feature/gh378-swisstable-inline](http://github.com/perl11/cperl/commits/feature/gh378-swisstable-inline)
  (-Accflags=-DPERL_HASH_SWISS_INLINE: inline slots without HE, HvARRAY
  unavailable to XS). Works, but slower than the chained hashes for hits
  and deletes, see perlcdelta. Porting/bench-hash.pl, ns/op and instr/op:

    | case | keys | off ns/op | on ns/op | inline ns/op | off instr/op | on instr/op | inline instr/op |
    |---|---:|---:|---:|---:|---:|---:|---:|
    | insert | 1000 | 153.5 | 190.8 (+24%) | 108.7 (-29%) | 1232 | 1438 (+17%) | 882 (-28%) |
    | insert | 100000 | 391.0 | 512.7 (+31%) | 184.5 (-53%) | 1243 | 1450 (+17%) | 888 (-29%) |
    | insert | 1000000 | 568.0 | 1058.7 (+86%) | 768.0 (+35%) | 1357 | 1592 (+17%) | 1547 (+14%) |
    | hit | 1000 | 63.6 | 70.2 (+10%) | 68.0 (+7%) | 535 | 563 (+5%) | 573 (+7%) |
    | hit | 100000 | 123.1 | 101.7 (-17%) | 109.1 (-11%) | 551 | 576 (+5%) | 583 (+6%) |
    | hit | 1000000 | 151.9 | 215.8 (+42%) | 225.4 (+48%) | 552 | 582 (+5%) | 592 (+7%) |
    | miss | 1000 | 43.8 | 52.7 (+20%) | 59.2 (+35%) | 377 | 414 (+10%) | 466 (+23%) |
    | miss | 100000 | 106.3 | 91.4 (-14%) | 84.5 (-21%) | 394 | 436 (+11%) | 455 (+15%) |
    | miss | 1000000 | 144.0 | 116.2 (-19%) | 96.5 (-33%) | 396 | 436 (+10%) | 448 (+13%) |
    | delete | 1000 | 85.6 | 100.4 (+17%) | 96.9 (+13%) | 441 | 511 (+16%) | 509 (+15%) |
    | delete | 100000 | 120.4 | 140.2 (+17%) | 124.9 (+4%) | 462 | 533 (+15%) | 530 (+15%) |
    | delete | 1000000 | 244.5 | 396.2 (+62%) | 361.8 (+48%) | 456 | 525 (+15%) | 540 (+19%) |
    | iterate | 1000 | 164.2 | 159.7 (-3%) | 184.1 (+12%) | 1267 | 1294 (+2%) | 1348 (+6%) |
    | iterate | 100000 | 248.7 | 312.6 (+26%) | 198.7 (-20%) | 1258 | 1286 (+2%) | 1345 (+7%) |
    | iterate | 1000000 | 261.8 | 401.1 (+53%) | 319.9 (+22%) | 1267 | 1296 (+2%) | 1307 (+3%) |
    | wordcount | - | 112.2 | 121.8 (+9%) | 103.5 (-8%) | 649 | 686 (+6%) | 691 (+6%) |
    | rss | 1000 | 86 B | 86 B (+0%) | 94 B (+10%) | - | - | - |
    | rss | 100000 | 93 B | 96 B (+3%) | 34 B (-63%) | - | - | - |
    | rss | 1000000 | 106 B | 110 B (+4%) | 53 B (-50%) | - | - | - |
    | startup | - | 2.43 ms | 2.44 ms (+0%) | 2.43 ms (+0%) | 1.43M | 1.49M (+5%) | 1.52M (+6%) |

## Soon

* a tracing [jit](https://github.com/perl11/cperl/issues/220) (the LLVM method jit is merged)

* [feature/gh274-lazyparse](https://github.com/perl11/cperl/issues/274)

* [feature/gh333-oplines](https://github.com/perl11/cperl/issues/333)

* [linear symbol table](https://github.com/perl11/cperl/issues/127) (not nested stashes)
  [feature/gh127-gvflat](http://github.com/perl11/cperl/commits/feature/gh127-gvflat)

* optree linearization
  [feature/oplinear](http://github.com/perl11/cperl/commits/feature/oplinear)

--

2026-12-14 rurban
