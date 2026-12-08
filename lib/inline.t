#!./perl

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
}
use strict;
use warnings;

plan(tests => 56);

our $g = 0;
my $i = 1;

sub x1 { shift; 1 }    # inlined
sub x2 { $_[0] = 1; }  # call-by-ref, not
sub x3 { my $x=shift; x3(--$x) if $x; } # recursive, not
sub x4 { for (0..9){x1+x2}; 1 }  # loop, not

sub add1  { $_[0] + 1 }
sub sum2  { my ($a, $b) = @_; $a + $b }
sub mul   { my $x = shift; my $y = shift // 5; $x * $y }
sub last1 { pop }
sub id    { $_[0] }
sub ret   { return $_[0] . "x" }
sub retl  { return ($_[0], $_[1]) }
sub cnt   { scalar(@_) }
sub args  { join ",", @_ }
sub twice { $_[0] + $_[0] }
sub undef1 { defined $_[1] ? 1 : 0 }
sub loc   { local $g = $_[0]; $g * 2 }
sub lex   { my $c; $c++; $c }
sub cond  { $_[0] ? "y" : "n" }
sub pkg   { __PACKAGE__ }
sub one($) { $_[0] }
sub level { (caller(0))[3] }
sub outer { level() }  # calls a sub: not inlined, needs the caller frame
our $kk = 1;
sub k     { $kk }  # not constant folded

is(&x1, 1,                '&x1 not inlined');
is(x1(), 1,               'x1()');
is(main->x1(), 1,         'main->x1()');
is(main::x1([0..9]), 1,   'x1 with an anon array arg');
is(x1(0..9), 1,           'x1 with a list arg, not inlined');

my $a = 0;
is(x2($a), 1,             'x2 call-by-ref');
is($a, 1,                 'x2 modified the arg');
is(x3(2), 0,              'x3 recursive');
is(x4(), 1,               'x4 loop');

my $v = 41;
is(add1($v), 42,          'add1 lexical arg');
is(add1($v * 2), 83,      'add1 expression arg');
is(add1(1), 2,            'add1 constant arg');
is(sum2(2, $v), 43,       'sum2 with my (...) = @_');
is(mul(3), 15,            'shift // default');
is(mul(3, 4), 12,         'shift shift');
is(last1(1, 2, 3), 3,     'pop');
is(ret("a"), "ax",        'return EXPR');
my @l = retl(1, 2);
is("@l", "1 2",           'return LIST in list context');
is(scalar(retl(1, 2)), 2, 'return LIST in scalar context');
is(cnt(1, 2, 3), 3,       'scalar(@_)');
is(cnt(), 0,              'scalar(@_) without args');
is(args(1, $v, "x"), "1,41,x", '@_ in list context');
is(args(), "",            'empty @_');
is(undef1(1), 0,          'missing arg is undef');
is(cond(1), "y",          'conditional');
is(cond(0), "n",          'conditional false');
is(pkg(), "main",         '__PACKAGE__');
is(one(5), 5,             'scalar prototype');

# the arg is evaluated only once
my $n = 1;
is(twice($n++), 2,        'arg evaluated once');
is($n, 2,                 'arg side-effect once');

# aliasing: lexicals are passed as alias, but the result is a copy
my $r = \id($v);
$$r = 0;
is($v, 41,                'result is a copy, no alias');

# local is restored, lexicals are fresh per call
$g = 3;
is(loc(5), 10,            'local in body');
is($g, 3,                 'local restored');
is(lex() + lex(), 2,      'fresh lexicals per call');

# a sub call in the body needs its own caller frame
is(outer(), 'main::level', 'caller frame of a called sub');

# args are evaluated before the body, in order
my @order;
sub ord2 { my ($x, $y) = @_; $x . $y }
is(ord2(do { push @order, 1; "a" }, do { push @order, 2; "b" }), "ab",
                          'arg order');
is("@order", "1 2",       'args evaluated in order');

# list and void context
my @s = (add1(1), add1(2));
is("@s", "2 3",           'list context');
add1(1);
pass('void context');

# prototype errors are kept
eval 'one(1, 2); 1';
like($@, qr/Too many arguments/, 'prototype error kept');

# inlined call sites are guarded: a redefined sub is called
sub k_inlined { k() }
sub k_called  { no inline; k() }
{
    no warnings 'redefine';
    *k = sub { 2 };
}
is(&k(), 2,               'redefined sub at run-time');
is(k_called(), 2,         'no inline: calls the redefined sub');
is(k_inlined(), 2,        'inlined: guarded, calls the redefined sub');

# local *name, and the global sub again after the scope
sub l_inlined { add1($_[0]) }
{
    no warnings 'redefine';
    local *add1 = sub { "local $_[0]" };
    is(l_inlined(1), "local 1", 'inlined: local *name is called');
}
is(l_inlined(1), 2,       'inlined: the global sub again');

# the fallback call gets the value of a complex arg
sub m_inlined { my %h = (x => 7); one($h{x}) }
is(m_inlined(), 7,        'inlined with a complex arg');
{
    no warnings 'redefine';
    *one = sub ($) { "new $_[0]" };
}
is(m_inlined(), "new 7",  'fallback call with a complex arg');

# undef &name keeps the CV, a redefinition gives it a new body
sub u { 3 }
sub u_inlined { u() }
is(u_inlined(), 3,        'inlined');
undef &u;
ok(!eval { u_inlined(); 1 } && $@ =~ /Undefined subroutine/,
                          'inlined: undef &name dies as call');
eval 'sub u { 4 } 1' or die $@;
is(u_inlined(), 4,        'inlined: redefined after undef');

{
    package Ov { use overload '""' => sub { "ov" }; sub new { bless {}, shift } }
    # other hints than the caller: inlined as do { } with its nextstate
    sub addr { no overloading; "$_[0]" }
    my $o = Ov->new;
    my @a = (addr($o), addr($o));
    like($a[0], qr/^Ov=HASH/, 'inlined: keeps the hints of the sub');
    like($a[1], qr/^Ov=HASH/, 'inlined: also for a 2nd call in the statement');
}

SKIP: {
    skip "no B::Deparse with miniperl", 1
      unless eval { require B::Deparse; 1 };
    like(B::Deparse->new->coderef2text(\&k_inlined), qr/\bk\(\)/,
                          'Deparse shows the inlined call as call');
}

{
  no inline;

  is(&x1, 1,              'no inline: &x1');
  is(x1(), 1,             'no inline: x1()');
  is(add1($v), 42,        'no inline: add1');
}
