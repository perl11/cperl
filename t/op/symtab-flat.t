#!./perl

# The flat symbol table PL_symtab with virtual stashes, cperl #127.
# See "The flat symbol table" in perlguts.

BEGIN {
    chdir 't' if -d 't';
    require "./test.pl";
    set_up_inc( qw(../lib) );
    skip_all("needs -DPERL_FLAT_SYMTAB")
        unless (Internals::V())[0] =~ /\bPERL_FLAT_SYMTAB\b/;
}
use strict;
no strict 'refs';
use warnings;
no warnings 'once';

# fully qualified names, deep packages
{
    $A::B::C::D::x = 4;
    sub A::B::C::D::f { "f" . $A::B::C::D::x }
    is(${"A::B::C::D::x"}, 4, 'symbolic deep scalar');
    is(&{"A::B::C::D::f"}(), "f4", 'symbolic deep sub');
    is(*{"A::B::C::D::f"}{CODE}, \&A::B::C::D::f, 'symbolic deep glob');
    is(${"main::A::B::C::D::x"}, 4, 'main:: prefix');
    is(${"::A::B::C::D::x"}, 4, ':: prefix');
    is(${"A::B::C::D::"}{x}, *A::B::C::D::x, 'stash of a deep package');
    ok(exists $A::B::C::{"D::"}, 'package glob in its parent');
    ok(!defined ${"A::B::C::D::nonesuch"}, 'missing symbol');
    ok(!exists $A::B::C::D::{nonesuch}, 'missing symbol not created');
    is(A::B::C::D->can('f'), \&A::B::C::D::f, 'can');
    my $i = 0;
    $i += ${"A::B::C::D::x"} for 1..100;
    is($i, 400, 'repeated symbolic lookups');
}

# utf8 package names
{
    use utf8;
    no strict 'refs';
    ${"Ünicöde::Päck::x"} = 1;
    is(${"Ünicöde::Päck::x"}, 1, 'latin1 range utf8 package');
    is(${"Ünicöde::Päck::"}{x}, *{"Ünicöde::Päck::x"}, 'latin1 range stash');
    *{"日本::語::f"} = sub { "日本" };
    is(&{"日本::語::f"}(), "日本", 'non-latin1 utf8 package');
    is(日本::語->f, "日本", 'non-latin1 utf8 method');
    ok(exists ${"日本::"}{"語::"}, 'non-latin1 utf8 package glob');
    ${"Ascii::日本"} = 3;
    is(${"Ascii::日本"}, 3, 'utf8 name in an ascii package');
    is(join(",", keys %Ascii::), "日本", 'utf8 key in an ascii stash');
    my $latin1 = "Caf\xe9::x";
    my $utf8 = "Caf\x{e9}::x"; utf8::upgrade($utf8);
    ${$latin1} = 5;
    is(${$utf8}, 5, 'latin1 and utf8 names are the same symbol');
}

# stash aliasing and renaming
{
    $Orig::x = 1;
    sub Orig::f { "orig" }
    $Other::x = 2;
    sub Other::f { "other" }
    $Orig::Sub::y = 3;
    is(${"Orig::x"}, 1, 'before aliasing');
    *Alias:: = *Orig::;
    is(${"Alias::x"}, 1, 'aliased stash, scalar');
    is(&{"Alias::f"}(), "orig", 'aliased stash, sub');
    is(${"Alias::Sub::y"}, 3, 'aliased stash, nested package');
    *Orig:: = *Other::;
    is(${"Orig::x"}, 2, 'stash glob assignment');
    is(&{"Orig::f"}(), "other", 'stash glob assignment, sub');
    { my $c = "Orig"; is($c->f, "other", "stash glob assignment, method"); }
    is(${"Alias::x"}, 1, 'the old stash still under its alias');
    ok(!defined ${"Orig::Sub::y"}, 'nested package of the old stash is gone');
    is(${"Alias::Sub::y"}, 3, 'nested package under the alias');

    sub Old::f { "old" }
    $Old::Deep::z = 7;
    *New:: = delete $::{"Old::"};
    is(&{"New::f"}(), "old", 'renamed package');
    is(${"New::Deep::z"}, 7, 'renamed nested package');
    ok(!defined &{"Old::f"}, 'deleted package');
    eval 'package Old; sub f { "new old" } 1' or die $@;
    is(&{"Old::f"}(), "new old", 'recreated package');
    is(&{"New::f"}(), "old", 'renamed package unchanged');

    my %h = (x => \"plain");
    *Hashed:: = \%h;
    is(ref $Hashed::{x}, "SCALAR", 'plain hash as stash');
    ${"Hashed::y"} = 8;
    is($h{y}, *{"Hashed::y"}, 'symbol in a plain hash as stash');
    is(${"Hashed::y"}, 8, 'symbolic lookup in a plain hash as stash');
}

# delete and recreate
{
    $Del::x = 1;
    sub Del::f { 1 }
    is(${"Del::x"}, 1, 'before delete');
    delete $Del::{x};
    ok(!exists $Del::{x}, 'deleted symbol');
    ok(!defined ${"Del::x"}, 'deleted symbol by name');
    ${"Del::x"} = 2;
    is($Del::{x}, *Del::x, 'recreated symbol');
    is(${"Del::x"}, 2, 'recreated symbol value');
    delete $Del::{f};
    ok(!Del->can('f'), 'deleted method');
    %Del:: = ();
    ok(!keys %Del::, 'cleared stash');
    ok(!defined ${"Del::x"}, 'cleared stash symbol');
    ${"Del::z"} = 3;
    is(join(",", keys %Del::), "z", 'symbol in the cleared stash');
    undef %Del::;
    ok(!keys %Del::, 'undefined stash');
    ${"Del::w"} = 4;
    is(${"Del::w"}, 4, 'symbol in the undefined stash');

    # iterate, then delete
    ${"Iter::v$_"} = $_ for 1..50;
    my $n = 0;
    while (my ($k, $v) = each %Iter::) {
        $n++ if $v eq *{"Iter::$k"};
    }
    is($n, 50, "each over a stash");
    delete $Iter::{$_} for keys %Iter::;
    ok(!keys %Iter::, "all deleted");
}

# Symbol::delete_package
{
    require Symbol;
    $DelPkg::Inner::x = 1;
    sub DelPkg::f { 1 }
    Symbol::delete_package("DelPkg");
    ok(!exists $::{"DelPkg::"}, 'delete_package');
    ok(!defined &{"DelPkg::f"}, 'delete_package sub');
    ok(!defined ${"DelPkg::Inner::x"}, 'delete_package nested');
    eval 'package DelPkg; sub f { 2 } 1' or die $@;
    { my $c = "DelPkg"; is($c->f, 2, "reloaded package"); }
    is(&{"DelPkg::f"}(), 2, 'reloaded package by name');
}

# local
{
    $Loc::x = 1;
    sub Loc::f { "f" }
    {
        local *Loc::x;
        ok(!defined ${"Loc::x"}, 'local *name');
        ${"Loc::x"} = 2;
        is($Loc::x, 2, 'assignment to local *name');
    }
    is(${"Loc::x"}, 1, 'restored *name');
    {
        local $Loc::{x};
        ok(!defined ${"Loc::x"}, 'local $Foo::{x}');
    }
    is(${"Loc::x"}, 1, 'restored $Foo::{x}');
    $Loc::Pkg::y = 3;
    {
        local *Loc::Pkg::;
        ok(!defined ${"Loc::Pkg::y"}, 'local *Foo::');
        ${"Loc::Pkg::y"} = 4;
        is(${"Loc::Pkg::y"}, 4, 'symbol in a local package');
    }
    is(${"Loc::Pkg::y"}, 3, 'restored *Foo::');
    {
        local %Loc::Pkg::;
        ok(!defined ${"Loc::Pkg::y"}, 'local %Foo::');
    }
    is(${"Loc::Pkg::y"}, 3, 'restored %Foo::');
    {
        no warnings 'redefine';
        local *Loc::f = sub { "local f" };
        is(Loc->f, "local f", 'local sub');
    }
    is(Loc->f, "f", 'restored sub');
}

# eval-created packages, many symbols
{
    for my $i (1..200) {
        eval "package Ev$i; sub f { $i } our \$x = $i; 1" or die $@;
    }
    my ($ok, $sum) = (0, 0);
    for my $i (1..200) {
        $ok++ if &{"Ev${i}::f"}() == $i && ${"Ev${i}::x"} == $i;
        $sum += "Ev$i"->f;
    }
    is($ok, 200, 'eval-created packages');
    is($sum, 20100, 'eval-created packages, methods');

    ${"Many::v$_"} = $_ for 1..10000;
    is(scalar(keys %Many::), 10000, 'many symbols');
    my $bad = grep { ${"Many::v$_"} != $_ } 1..10000;
    is($bad, 0, 'many symbols by name');
    delete $Many::{"v$_"} for grep { $_ % 2 } 1..10000;
    is(scalar(keys %Many::), 5000, 'many symbols, half deleted');
    $bad = grep { ($_ % 2) ? exists $Many::{"v$_"} : ${"Many::v$_"} != $_ }
                1..10000;
    is($bad, 0, 'many symbols, half deleted, by name');
}

# glob assignment
{
    sub Src::g { "g" }
    $Src::s = "s";
    *Dst::f = \&Src::g;
    is(&{"Dst::f"}(), "g", 'code ref assignment');
    *Dst::h = *Src::g;
    is(&{"Dst::h"}(), "g", 'glob assignment');
    *Dst::s = *Src::s;
    is(${"Dst::s"}, "s", 'glob assignment, scalar');
    $Src::s = "t";
    is(${"Dst::s"}, "t", 'glob assignment aliases');
    $Dst::{k} = *Src::g;
    is(&{"Dst::k"}(), "g", 'glob copy into a stash');
    undef *Dst::h;
    ok(!defined &{"Dst::h"}, 'undef *glob');
}

# method resolution and its caches
{
    @Kid::ISA = ('Mom');
    sub Mom::m { "mom" }
    is(Kid->m, "mom", 'inherited method');
    is(Kid->can('m'), \&Mom::m, 'inherited can');
    *{"Kid::m"} = sub { "kid" };
    is(Kid->m, "kid", 'overriding method');
    delete $Kid::{m};
    is(Kid->m, "mom", 'deleted overriding method');
    @Kid::ISA = ('Dad');
    sub Dad::m { "dad" }
    is(Kid->m, "dad", '@ISA change');
    *Dad:: = *Mom::;
    is(Kid->m, "mom", 'parent stash aliased');
    my $m = "Kid::m";
    is(Kid->$m, "mom", 'fully qualified method name');
}

# threads
SKIP: {
    require Config;
    skip("no threads", 4) unless $Config::Config{useithreads};
    require threads;
    $Thr::Deep::x = 10;
    sub Thr::Deep::f { 20 }
    my $r = threads->create(sub {
        my $v = ${"Thr::Deep::x"} + &{"Thr::Deep::f"}();
        ${"Thr::New::y"} = 5;
        *Thr::Alias:: = *Thr::Deep::;
        $v += ${"Thr::Alias::x"} + ${"Thr::New::y"};
        delete $Thr::Deep::{x};
        $v .= defined ${"Thr::Deep::x"} ? "bad" : "";
        $v;
    })->join;
    is($r, 45, 'lookups in a thread');
    is(${"Thr::Deep::x"}, 10, 'parent unchanged');
    ok(!defined ${"Thr::New::y"}, 'thread symbol not in the parent');
    is(scalar(threads->create(sub { scalar grep /^v/, keys %Many:: })->join), 5000,
       'cloned stash keys');
}

# Safe changes PL_defstash
SKIP: {
    skip_if_miniperl("no Opcode", 2);
    require Safe;
    $main::outer = "outer";
    my $c = Safe->new;
    my $r = $c->reval(q{$main::inner = 1; }
        . q{join ",", ${"main::inner"}, defined(${"main::outer"}) ? 1 : 0});
    is($r, "1,0", "Safe compartment root");
    is(${"main::outer"}, "outer", 'outside the compartment');
}

done_testing();
