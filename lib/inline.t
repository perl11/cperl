#!./perl

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
}
use strict;
use warnings;

plan(tests => 82);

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

# subs with die or warn are not inlined: the exception handlers and Carp
# see their frame
{
    my $sl = __LINE__ + 1;
    sub dies { die "oops" } sub warns { my $w = shift; warn $w }
    my $f = __FILE__;
    my (@w, @subs);
    local $SIG{__WARN__} = sub { push @w, $_[0] };
    {
        local $SIG{__DIE__} = sub {
            my $i = 1;
            while (my @c = caller($i++)) { push @subs, $c[3] }
        };
        eval { dies(42) };
    }
    like($@, qr/^oops at \Q$f\E line $sl\.$/, 'die in a sub: its line');
    is($subs[0], 'main::dies', 'die in a sub: its frame in $SIG{__DIE__}');
    warns("w");
    like($w[0], qr/^w at \Q$f\E line $sl\.$/, 'warn in a sub: its line');
}

# run-time errors and warnings in an inlined sub report the file and line
# of the sub, later warnings in the statement the line of the caller
{
    my $sl = __LINE__ + 1;
    sub plus1 { $_[0] + 1 } sub divide { $_[0] / $_[1] }
    BEGIN { eval qq{sub divline {\n#line 1000 "inlined.pl"\n\$_[0] / \$_[1] }\n1} or die $@ }
    my $f = __FILE__;
    my (@w, $u, $x, $l, %h);
    my $zero = 0;
    local $SIG{__WARN__} = sub { push @w, $_[0] };

    eval { divide(1, $zero) };
    like($@, qr/^Illegal division by zero at \Q$f\E line $sl\.$/,
                          'error in an inlined sub: its line');
    eval { $x = divide($v * 2, $zero) . "x" };
    like($@, qr/^Illegal division by zero at \Q$f\E line $sl\.$/,
                          'error in an inlined sub with a temp arg');
    eval { divline(1, $zero) };
    like($@, qr/^Illegal division by zero at inlined\.pl line 1000\.$/,
                          'error in an inlined sub: its #line');

    $x = plus1($u) + $u; $l = __LINE__;
    is(scalar @w, 2,      'warnings in an inlined sub and after it');
    like($w[0], qr/^Use of uninitialized value.* at \Q$f\E line $sl\.$/,
                          'warning in an inlined sub: its line');
    like($w[1], qr/^Use of uninitialized value.* at \Q$f\E line $l\.$/,
                          'warning after the inlined sub: the line of the caller');
    @w = (); $x = plus1($h{x}) + $u; $l = __LINE__;
    like($w[0], qr/ at \Q$f\E line $sl\.$/, 'warning in an inlined sub with a temp arg');
    like($w[1], qr/ at \Q$f\E line $l\.$/,  'warning after it: the line of the caller');
}

# A sub called from inlined code, a __DIE__ or __WARN__ handler, tie or
# overload method, sees the frame of the inlined sub in caller, as
# without inlining [cperl #459]
{
    my $sl = __LINE__ + 1;
    sub f459 { my $x; my @a = @$x } sub acc459 { my $s = shift; $s->{x} }
    sub g459 { f459() }
    my $f = __FILE__;
    # the frames above the handler: sub|line|wantarray|@DB::args
    my $frames = sub {
        my (@f, @c);
        my $i = 2;
        while (@c = caller($i++)) {
            my @args;
            { package DB; () = caller($i - 1); @args = @DB::args }
            push @f, join "|", $c[3], $c[2], $c[5] // 'v',
              join(",", map { $_ // 'u' } @args);
        }
        \@f;
    };
    my $fr;
    {
        local $SIG{__DIE__} = sub { $fr = $frames->() };
        eval { g459() }; my $l = __LINE__;
        is("@$fr[0,1]", "main::f459|@{[$sl+1]}|v| main::g459|$l|v|",
                          'die in an inlined sub: its frame');
        my $h = 5;
        sub a459 { my $v = shift; my $r = acc459($v); $r } my $al = __LINE__;
        eval { a459($h) }; $l = __LINE__;
        is("@$fr[0,1]", "main::acc459|$al||5 main::a459|$l|v|5",
                          'inlined accessor: frame with a lexical arg');
        sub b459 { acc459($_[0] . "") } $l = __LINE__;
        eval { my @r = b459(6) };
        is($fr->[0], "main::acc459|$l|1|6",
                          'inlined accessor: frame with a temp arg, the context of the caller');
        sub one459 { my $s = shift; $s->{y} } sub c459 { one459(7) } $l = __LINE__;
        eval { c459() };
        is($fr->[0], "main::one459|$l|v|7",
                          'inlined sub on the line of the call: frame with a constant arg');
    }
    {
        my @w;
        local $SIG{__WARN__} = sub { push @w, $frames->() };
        sub w459 { my $x = shift; $x + 1 } sub cw459 { my $u; w459($u) } my $l = __LINE__;
        cw459();
        is($w[0][0], "main::w459|$l|v|u", 'warning in an inlined sub: its frame');
    }
    {
        package Tie459 { sub TIEHASH { bless {} } sub FETCH { $fr = $frames->(); 1 } }
        tie my %t, 'Tie459';
        sub t459 { acc459(\%t) } my $l = __LINE__;
        t459();
        like($fr->[0], qr/^main::acc459\|$l\|v\|HASH/, 'FETCH from an inlined sub: its frame');
    }
    {
        # the statement of the caller is restored after the inlined code
        sub s459 { $fr = $frames->(); 1 }
        sub p459 { my $x = shift; $x + 1 }
        sub q459 { my $x = shift; my $y = $x; $y + 1 }
        sub r459 { my $r = p459(1) + s459(); $r }
        sub u459 { my $r = q459(1) + s459(); $r }
        r459();
        like($fr->[0], qr/^main::r459\|/, 'no inlined frame after an inlined expression');
        u459();
        like($fr->[0], qr/^main::u459\|/, 'no inlined frame after an inlined block');
    }
    {
        # a DESTROY while unwinding the die of an inlined sub
        package Destroy459 { sub new { bless {}, $_[0] } sub DESTROY { $fr = $frames->() } }
        sub fb459 { my $x = shift; my @a = @$x; 1 }
        sub fa459 { my $g = Destroy459->new; my $y = shift; fb459($y); 2 }
        eval { fa459(undef) };
        like($fr->[0], qr/^\(eval\)\|/, 'no inlined frame in DESTROY while unwinding');
    }
    {
        require Carp;
        my $msg;
        local $SIG{__DIE__} = sub { $msg = Carp::longmess("trace") };
        eval { a459(3) }; my $l = __LINE__;
        like($msg, qr/^trace at \Q$f\E line $sl\.\n\tmain::acc459\(3\) called at \Q$f\E line \d+\n\tmain::a459\(3\) called at \Q$f\E line $l\n/,
                          'Carp::longmess sees the inlined frame');
    }
}

# a returned constant is a mutable copy, as from a sub
sub cret { return 42 }
eval { ${\cret()}++ };
is($@, "",                'inlined constant: \f() is a mutable copy');
my @cr;
for (cret(), cret()) { $_++; push @cr, $_ }
is("@cr " . cret(), "43 43 42", 'inlined constant: foreach aliases a copy');

# no compile-time warnings for the context of the call, e.g. useless
# values of a returned list in scalar context
{
    my @w;
    local $SIG{__WARN__} = sub { push @w, $_[0] };
    my ($r, $s) = eval q{
        use warnings;
        sub lgood { my ($x, $y) = @_; return ($x + 1, $y + 2) }
        sub lisp ($$) { 0 }
        lisp(lgood(1, 2), 42);
        (scalar(lgood(1, 2)), join(",", lgood(1, 2)));
    };
    is($r, 4,             'return LIST inlined in scalar context');
    is($s, "2,4",         'return LIST inlined in list context');
    is("@w", "",          'no useless use warnings for the inlined context');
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
