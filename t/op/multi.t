#!./perl
# multi dispatch [cperl #16]  See perlclass MULTI.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}
use strict;
plan(tests => 74);

# --- multi subs, coretypes, static and dynamic dispatch

multi sub mf (Int $x) { "Int" }
multi sub mf (Str $x) { "Str" }
multi mf (Num $x)     { "Num" }
multi mf ($x, $y)     { "AnyAny" }

is mf(42),    "Int", 'static Int';
is mf("x"),   "Str", 'static Str';
is mf(1.5),   "Num", 'static Num';
is mf(1, 2),  "AnyAny", 'static arity 2';
{
    my $u = 42;      is mf($u),  "Int", 'dynamic Int';
    my $s = "x";     is mf($s),  "Str", 'dynamic Str';
    my $n = 2.25;    is mf($n),  "Num", 'dynamic Num';
    my Int $ti = 7;  is mf($ti), "Int", 'static typed lexical Int';
    my Str $ts = "y";is mf($ts), "Str", 'static typed lexical Str';
}

# candidates under the long name, the dispatcher under the short one
ok defined &mf, 'proto defined';
ok defined &{"mf(Int)"}, 'candidate long name';
is do { no strict "refs"; &{"mf(Int)"}(0) }, "Int", 'candidate directly callable';

# a code ref to the proto dispatches dynamically
my $r = \&mf;
is $r->(5),   "Int", 'code ref Int';
is $r->("z"), "Str", 'code ref Str';

# coretype distances
multi num1 (Num $x)  { "Num" }
multi num1 (Str $x)  { "Str" }
{
    my $i = 3;
    is num1($i), "Num", 'Int arg prefers Num over Str';
}
multi uin1 (UInt $x) { "UInt" }
multi uin1 (Int $x)  { "Int" }
{
    my $i = 3;
    my $j = -3;
    is uin1($j), "Int", 'negative Int';
}

# optional and slurpy params, ties
multi opt1 (Int $x)           { "one" }
multi opt1 (Int $x, Int $y?)  { "two" }
multi slu1 (Int $x, @rest)    { "slurpy" }
{
    my $i = 1;
    is opt1($i),      "one",    'fewer unfilled optionals wins';
    is opt1($i, $i),  "two",    'optional filled';
    is slu1($i, 2, 3), "slurpy", 'slurpy array';
}

# no-match errors
eval { mf([]) };
like $@, qr/^No matching multi subroutine for main::mf\(ARRAY\)/,
    'no match: ref';
eval { my @a = (1,2,3); mf(@a) };
like $@, qr/^No matching multi subroutine for main::mf\(Int, Int, Int\)/,
    'no match: arity';

# ambiguity and redefinition errors
eval 'multi mf (Int $z) { "dup" }';
like $@, qr/^Duplicate multi candidate mf\(Int\)/, 'duplicate candidate';
eval 'sub mf { "plain" }';
like $@, qr/^Cannot redefine the multi subroutine main::mf as non-multi/,
    'redefine as non-multi';
eval 'sub plain1 { 1 } multi plain1 (Int $x) { 2 }';
like $@, qr/^Cannot add multi candidate plain1\(Int\) to the non-multi subroutine (main::)?plain1/,
    'multi after plain sub';
eval 'multi nobody (Int $x);';
like $@, qr/syntax error|Missing body/, 'multi needs a body';

# goto &multi re-dispatches
multi gt1 (Int $x) { "goto-Int" }
multi gt1 (Str $x) { "goto-Str" }
sub relay { goto &gt1 }
is relay(42),  "goto-Int", 'goto Int';
is relay("s"), "goto-Str", 'goto Str';

# --- multi methods, classes, inheritance, roles

class MA {
  has $va = 1;
  multi method m (Int $a) { "MA::m(Int)" }
  multi method m (Str $a) { "MA::m(Str)" }
  method plain { "MA::plain" }
}
class MB is MA {
  multi method m (Int $a) { "MB::m(Int)" }
  multi method m (Num $a) { "MB::m(Num)" }
}

my $ma = MA->new;
my $mb = MB->new;
is $ma->m(1),    "MA::m(Int)", 'method Int';
is $ma->m("x"),  "MA::m(Str)", 'method Str';
eval { $ma->m(2.5) };
like $@, qr/^No matching multi method for MA::m\(MA, Num\)/,
    'method no match';

# candidates merge along the mro
is $mb->m(1),    "MB::m(Int)", 'subclass closer candidate wins';
is $mb->m(2.5),  "MB::m(Num)", 'subclass new candidate';
is $mb->m("x"),  "MA::m(Str)", 'inherited candidate';

# static CLASS->m calls
is(MB->m(1),     "MB::m(Int)", 'static class call');
is(MA->m("y"),   "MA::m(Str)", 'static class call inherited');

# explicit invocant, redirected and can
is $mb->MA::m(1), "MA::m(Int)", 'redirected class call';
my $can = $mb->can('m');
ok $can, 'can finds the proto';
is $mb->$can("s"), "MA::m(Str)", 'can dispatches';

# dispatch on the invocant type, the class hierarchy of an argument
class MC {
  multi method t (MA $x) { "t(MA)" }
  multi method t (MB $x) { "t(MB)" }
  multi method t (Mu $x) { "t(Mu)" }
}
my $mc = MC->new;
is $mc->t($mb), "t(MB)", 'exact class arg';
is $mc->t($ma), "t(MA)", 'parent class arg';
{
    my $mba = $mb;
    is $mc->t($mba), "t(MB)", 'subclass arg prefers exact';
}
is $mc->t(42),  "t(Mu)", 'Mu accepts non-objects';

# next::method inside a multi candidate
SKIP: {
    skip "no XS mro with miniperl", 1 if is_miniperl();
    ok eval q{
        use mro;
        class NA {
          multi method n (Int $a) { "NA" }
        }
        class NB is NA {
          multi method n (Int $a) { "NB+" . $self->next::method($a) }
        }
        NB->new->n(1) eq "NB+NA";
    }, 'next::method' or diag $@;
}

# roles composing multis
role MR {
  multi method r (Int $a) { "MR::r(Int)" }
  multi method r (Str $a) { "MR::r(Str)" }
}
class MD does MR {
  multi method r (Num $a) { "MD::r(Num)" }
}
my $md = MD->new;
is $md->r(1),   "MR::r(Int)", 'role candidate Int';
is $md->r("x"), "MR::r(Str)", 'role candidate Str';
is $md->r(2.5), "MD::r(Num)", 'class candidate besides role';

# an object with a "" overload counts as Str [cperl #439]
{
    package Stringy;
    use overload '""' => sub { "stringy" }, fallback => 1;
    sub new { bless {}, shift }
}
multi ov1 (Str $x) { "Str:$x" }
multi ov1 (Int $x) { "Int" }
{
    my $o = Stringy->new;
    is ov1($o), "Str:stringy", '"" overload dispatches to Str';
}

# multi in another package, no leakage
{
    package MP;
    multi pf (Int $x) { "MP-Int" }
}
is(MP::pf(1), "MP-Int", 'multi in another package');
ok !defined &{"main::pf"}, 'no leakage into main';

# undef of the proto frees the dispatch entry
multi un1 (Int $x) { "un1" }
is un1(1), "un1", 'before undef';
undef &un1;
{
    my $i = 1;
    eval { un1($i) };
    like $@, qr/^Undefined subroutine &main::un1 called/, 'undef proto';
}

# interactions: sort, map with dispatching calls
multi cmp1 (Int $x) { $x * 2 }
multi cmp1 (Str $x) { length $x }
is join(',', map { cmp1($_) } 1, "abc", 3), '2,3,6', 'map dispatches';

# magic arguments call FETCH once per dispatch+call
{
    package TiedScalar;
    my $fetches = 0;
    sub TIESCALAR { bless \my $x, shift }
    sub FETCH { $fetches++; 42 }
    sub fetches { $fetches }
}
{
    tie my $t, 'TiedScalar';
    is mf($t), "Int", 'tied arg dispatches on FETCH value';
}

# --- B::Deparse

SKIP: {
    skip "no B::Deparse with miniperl", 8 if is_miniperl();
    require B::Deparse;
    my $d = B::Deparse->new();
    my $sig = do { no strict 'refs'; $d->coderef2text(\&{"mf(Int)"}) };
    like $sig, qr/\(Int \$x\)/, 'deparse candidate signature type';
    my $prog = runperl(
        switches => [ '-MO=Deparse', '-Ilib' ],
        prog => 'multi zz (Int $x) { 1 } multi zz (Str $x) { 2 } print zz(1)',
        stderr => 1,
    );
    like $prog, qr/multi sub zz \(Int \$x\)/, 'deparse multi sub Int';
    like $prog, qr/multi sub zz \(Str \$x\)/, 'deparse multi sub Str';
    unlike $prog, qr/^sub zz\b/m, 'no proto stub deparsed';
    like $prog, qr/print zz\(1\)/, 'deparse static bound call as short name';

    my $meth = runperl(
        switches => [ '-MO=Deparse', '-Ilib' ],
        prog => 'class DZ { multi method dm (Int $a) { 1 } } print DZ->new->dm(2)',
        stderr => 1,
    );
    like $meth, qr/multi method dm \(\$self, Int \$a\)/, 'deparse multi method';
    unlike $meth, qr/^sub dm\b/m, 'no method proto stub';
    like $meth, qr/print 'DZ'->new->dm\(2\)/, 'deparse method call';
}

# --- threads

SKIP: {
    require Config;
    skip "no threads", 2
        unless $Config::Config{useithreads} && !is_miniperl();
    my $out = runperl(
        switches => [ '-Ilib' ],
        prog => 'use threads; multi tf (Int $x) { q(I) } multi tf (Str $x) { q(S) }'
              . ' my $t = threads->create(sub { tf(1) . tf(q(a)) }); print $t->join',
        stderr => 1,
    );
    is $out, "IS", 'dispatch in a thread';
    my $out2 = runperl(
        switches => [ '-Ilib' ],
        prog => 'use threads; class TA { multi method m (Int $a) { q(I) } }'
              . ' my $t = threads->create(sub { TA->new->m(1) }); print $t->join',
        stderr => 1,
    );
    # class+threads warns 'Attempt to free temp prematurely' during global
    # destruction also without any multi; match only the output
    like $out2, qr/I\z/, 'method dispatch in a thread';
}

# dispatch again after all that, caches intact
is mf(42),  "Int", 'cache Int';
is mf("x"), "Str", 'cache Str';
is $mb->m(1), "MB::m(Int)", 'cache method';

# arity errors with only mandatory params
multi ar1 (Int $x, Int $y) { "two" }
eval { my $i = 1; ar1($i) };
like $@, qr/^No matching multi subroutine for main::ar1\(Int\)/,
    'too few args';
eval { my $i = 1; ar1($i, $i, $i) };
like $@, qr/^No matching multi subroutine for main::ar1\(Int, Int, Int\)/,
    'too many args';

# left-to-right, no backtracking: first arg decides first
multi lr1 (Int $x, Str $y) { "IS" }
multi lr1 (Num $x, Int $y) { "NI" }
{
    my ($i, $s) = (1, "s");
    is lr1($i, $s), "IS", 'left-to-right: exact first arg wins';
    eval { lr1($i, $i) };
    is $@, "", 'Int,Int falls to Num,Int';
    is lr1($i, $i), "NI", 'no backtracking but applicable';
}

# a candidate added at run-time is found (no stale cache)
multi rt1 (Int $x) { "Int" }
{
    my $s = "x";
    eval { rt1($s) };
    like $@, qr/^No matching multi/, 'not yet';
    eval 'multi rt1 (Str $x) { "Str" }';
    is $@, "", 'added at run-time';
    is rt1($s), "Str", 'new candidate found';
}
