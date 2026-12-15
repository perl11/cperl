#!./perl

# The native arrays my int @a, my uint @a and my num @a, which store the
# raw unboxed values. See pod/perltypes.pod "Native arrays".

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
}
use Config;
use strict;
use warnings;

my $native_num = $Config{nvsize} <= $Config{ptrsize};
my $ivmax = $Config{ivsize} == 8 ? 9223372036854775807 : 2147483647;
my $ivmin = -$ivmax - 1;
my $uvmax = $Config{ivsize} == 8 ? 18446744073709551615 : 4294967295;

# the names of the ops of a sub, without B in miniperl
sub ops {
    my $cv = shift;
    require B;
    my @ops;
    my $walk;
    $walk = sub {
        my $op = shift;
        while ($op && $$op) {
            push @ops, $op->name;
            $walk->($op->first) if $op->can('first') && $op->flags & B::OPf_KIDS();
            $op = $op->sibling;
        }
    };
    $walk->(B::svref_2object($cv)->ROOT);
    return @ops;
}
sub has_op { my ($cv, $name) = @_; scalar grep { $_ eq $name } ops($cv) }
# the native array flags of the AV
sub native_type {
    require B;
    my $flags = B::svref_2object(shift)->FLAGS;
    return $flags & 0x1000 ? 'int' : $flags & 0x4000 ? 'uint'
         : $flags & 0x2000 ? 'num' : '';
}

# declarations, fetch and store
{
    my int @a = (1, 2, 3);
    my uint @u = (1, 2);
    my num @n = (0.5);
    my Int @boxed = (1);
    SKIP: {
        skip "no B with miniperl", 4 if is_miniperl;
        is(native_type(\@a), 'int', 'my int @a is native');
        is(native_type(\@u), 'uint', 'my uint @a is native');
        is(native_type(\@n), $native_num ? 'num' : '', 'my num @a is native');
        is(native_type(\@boxed), '', 'my Int @a is boxed');
    }
    is("@a", "1 2 3", 'list assignment');
    is(scalar(@a), 3, 'scalar');
    is($#a, 2, '$#a');
    is($a[1], 2, 'fetch');
    is($a[-1], 3, 'negative index');
    $a[1] = 20;
    is($a[1], 20, 'store');
    $a[5] = 6;
    is("@a", "1 20 3 0 0 6", 'store extends with 0');
    is($a[10], undef, 'out of range fetch is undef');
    is(scalar(@a), 6, 'rvalue fetch does not extend');
    my $i = 2;
    is($a[$i], 3, 'variable index');
    is($a[$i - 3], 6, 'negative variable index');
}

# conversions
{
    my int @a;
    my uint @u;
    my $w = '';
    local $SIG{__WARN__} = sub { $w .= shift };
    @a = (4.7, -4.7, "12", "3abc", undef);
    is("@a", "4 -4 12 3 0", 'conversions to int');
    like($w, qr/isn't numeric/, 'non-numeric warning');
    like($w, qr/uninitialized/, 'undef warning');
    $w = '';
    $a[0] = "x";
    is($a[0], 0, 'string to 0');
    @u = (-1, 3.9);
    is("@u", "$uvmax 3", 'conversions to uint');
    SKIP: {
        skip "no native num", 1 unless $native_num;
        my num @n = ("2.25", 1, "1e3");
        is("@n", "2.25 1 1000", 'conversions to num');
    }
}

# overflow wraps around
{
    my int @a = ($ivmax);
    $a[0] += 1;
    is($a[0], $ivmin, 'int add wraps');
    $a[0]--;
    is($a[0], $ivmax, 'int decrement wraps');
    my int $i = 0;
    $a[$i] *= 2;
    is($a[0], -2, 'int multiply wraps');
    my uint @u = (0);
    $u[0] = $u[0] - 1;
    is($u[0], $uvmax, 'uint wraps');
}

# the native ops
SKIP: {
    skip "no B with miniperl", 9 if is_miniperl;
    my $sum = sub { my int @a = (1..10); my int $s = 0;
                    for my int $i (0..$#a) { $s += $a[$i] } $s };
    is($sum->(), 55, 'sum with index');
    ok(has_op($sum, 'int_aelem'), 'int_aelem');
    my $last = sub { my int @a = (1..10); my int $l = $#a; $l };
    is($last->(), 9, '$#a');
    ok(has_op($last, 'int_alast'), 'int_alast');
    my $store = sub { my int @a; my int $n = 0;
                      for my int $i (0..4) { $a[$i] = $i * 2; $a[$i] += 1; $a[$i]++ }
                      $n = @a; $n + $a[4] };
    is($store->(), 15, 'store, op= and ++');
    ok(has_op($store, 'int_aelemstore'), 'int_aelemstore');
    ok(has_op($store, 'int_alen'), 'int_alen');
    my $box = sub { my int @a = (7); "$a[0]" };
    is($box->(), "7", 'boxed fetch');
    my $shaped = sub { my int @a[4]; $a[2] = 5; $a[2] + 1 };
    is($shaped->(), 6, 'shaped native array');
    ok(has_op($shaped, 'int_aelem_u'), 'unchecked int_aelem_u with a const index');
}

# num ops
SKIP: {
    skip "no native num", 2 unless $native_num;
    my num @n = (0.5, 1.5, 2.5);
    my num $s = 0;
    for my num $x (@n) { $s += $x }
    is($s, 4.5, 'num loop');
    my int $i = 1;
    $n[$i] *= 2;
    is($n[1], 3, 'num op=');
}

# push, pop, shift, unshift, splice
{
    my int @a;
    is(push(@a, 1, 2.5, "3"), 3, 'push returns the count');
    is("@a", "1 2 3", 'push');
    is(pop(@a), 3, 'pop');
    is(shift(@a), 1, 'shift');
    is("@a", "2", 'after pop and shift');
    unshift @a, 7, 8;
    is("@a", "7 8 2", 'unshift');
    push @a, 9;
    is("@a", "7 8 2 9", 'push after unshift');
    is(pop(@{[]}), undef, 'pop empty');
    my int @e;
    is(pop(@e), undef, 'pop empty native');
    is(shift(@e), undef, 'shift empty native');
    @a = (1..10);
    my @r = splice(@a, 2, 3);
    is("@r", "3 4 5", 'splice returns the removed');
    is("@a", "1 2 6 7 8 9 10", 'splice removes');
    splice(@a, 1, 0, 20, 21);
    is("@a", "1 20 21 2 6 7 8 9 10", 'splice inserts');
    my $last = splice(@a, -2);
    is($last, 10, 'splice in scalar context');
    is("@a", "1 20 21 2 6 7 8", 'splice at the end');
    splice(@a, 1, 2, 5);
    is("@a", "1 5 2 6 7 8", 'splice replaces');
    shift @a for 1..3;
    unshift @a, 1, 2, 3, 4;
    is("@a", "1 2 3 4 6 7 8", 'unshift after shift');
}

# slices, list assignment and contexts
{
    my int @a = (10, 20, 30, 40);
    is(join(",", @a[1, 2]), "20,30", 'slice');
    { no warnings "numeric"; @a[0, 1] = (1, "2x"); }
    is("@a", "1 2 30 40", 'slice assignment');
    my ($x, $y) = @a;
    is("$x $y", "1 2", 'list assignment from');
    my @b = @a;
    $b[0] = 99;
    is($a[0], 1, 'copies are not aliases');
    @a = @b;
    is("@a", "99 2 30 40", 'list assignment to');
    @a = (@a, @a[0, 1]);
    is("@a", "99 2 30 40 99 2", 'list assignment with itself');
    my $n = () = @a;
    is($n, 6, 'count');
    is(scalar(my @c = @a), 6, 'list assignment in scalar context');
    my int @d;
    is(join(",", (@d = (1.5, 2.5))), "1,2", 'list assignment returns the converted values');
    $#a = 1;
    is("@a", "99 2", '$#a truncates');
    $#a = 3;
    is("@a", "99 2 0 0", '$#a extends with 0');
    is(join(",", keys @a), "0,1,2,3", 'keys');
    is(join(",", values @a), "99,2,0,0", 'values');
    @a = ();
    is(scalar(@a), 0, 'empty');
    undef @a;
    is(scalar(@a), 0, 'undef');
    push @a, 5;
    is("@a", "5", 'still native after undef');
}

# foreach aliases, map and grep
{
    my int @a = (1, 2, 3);
    $_ *= 2 for @a;
    is("@a", "2 4 6", 'foreach $_ writes through');
    for my $x (@a) { $x++ }
    is("@a", "3 5 7", 'foreach my $x writes through');
    my int $s = 0;
    for my int $x (@a) { $s += $x }
    is($s, 15, 'foreach copy of read-only loop variable');
    for my $x (reverse @a) { $x = 0 if $x == 7 }
    is("@a", "3 5 0", 'reverse foreach writes through');
    my @r;
    for my $x (@a) { push @r, \$x }
    ${$r[0]} = 42;
    is($a[0], 42, 'references to the loop variable');
    my @b = map { $_ * 2 } @a;
    is("@b", "84 10 0", 'map');
    map { $_ += 1 } @a;
    is("@a", "43 6 1", 'map aliases');
    my @g = grep { $_ > 5 } @a;
    is("@g", "43 6", 'grep');
    $_-- for grep { $_ > 5 } @a;
    is("@a", "42 5 1", 'grep aliases');
    sub inc { $_[0]++; $_[1] = 9 }
    inc($a[2], $a[1]);
    is("@a", "42 9 2", 'sub args alias elements');
    inc(@a);
    is("@a", "43 9 2", 'sub args alias the array');
}

# foreach copies of the raw values, pp_iter_ary_native
{
    my int @a = (1, -2, 3);
    my uint @u = (7, 8);
    my num @n = (0.5, 1.25);
    my @r;
    for my int $x (reverse @a) { push @r, $x }
    is("@r", "3 -2 1", 'reverse foreach copy');
    @r = ();
    for my $x (@a) { push @r, sub { $x } }
    is(join(" ", map { $_->() } @r), "1 -2 3", 'closures over the copies');
    @r = ();
    for my $x (@u) { for my $y (@a) { push @r, $x + $y } }
    is("@r", "8 5 10 9 6 11", 'nested foreach copies');
    my $s = 0;
    for my $x (@n) { $s += $x }
    is($s, 1.75, 'num foreach copy');
    @r = ();
    for my $x (@a) { push @r, $x; push @a, 0 if @a < 5 }
    is("@r", "1 -2 3 0 0", 'array grows in the loop');
    @r = ();
    for my $x (@a) { push @r, $x; pop @a }
    is("@r", "1 -2 3", 'array shrinks in the loop');
    my @b = (4, 5);
    @r = ();
    for my $x (@b) { push @r, $x }
    is("@r", "4 5", 'plain array after native loops');
}

# sort and reverse
{
    my int @a = (3, 10, 1, 2);
    @a = sort { $a <=> $b } @a;
    is("@a", "1 2 3 10", 'numeric in-place sort');
    @a = sort { $b <=> $a } @a;
    is("@a", "10 3 2 1", 'descending in-place sort');
    @a = reverse sort { $a <=> $b } @a;
    is("@a", "10 3 2 1", 'reverse in-place sort');
    @a = sort @a;
    is("@a", "1 10 2 3", 'string sort');
    my @b = sort { $a <=> $b } @a;
    is("@b", "1 2 3 10", 'sort into a new array');
    @a = reverse @a;
    is("@a", "3 2 10 1", 'in-place reverse');
    my uint @u = ($uvmax, 1);
    @u = sort { $a <=> $b } @u;
    is("@u", "1 $uvmax", 'uint sort');
}

# references, nested data
{
    my int @a = (1, 2);
    my $r = \@a;
    push @$r, 3;
    is($r->[2], 3, 'array ref');
    $r->[0] = "4";
    is($a[0], 4, 'store via ref');
    my %h = (a => \@a);
    $h{a}[1] = 7;
    is("@a", "4 7 3", 'nested store');
    my $e = \$a[1];
    $$e = 8;
    is($a[1], 8, 'element reference writes through');
    is(ref $e, 'SCALAR', 'element reference type');
    $$e .= "9";
    is($a[1], 89, 'element reference op=');
    @a = ();
    is($$e, undef, 'element reference to a removed element');
    $$e = 5;
    is("@a", "0 5", 'element reference store extends');
}

# local, delete and exists
{
    my int @a = (1, 2, 3);
    {
        local $a[1] = 20;
        is("@a", "1 20 3", 'local element');
    }
    is("@a", "1 2 3", 'local element restored');
    ok(exists $a[2], 'exists');
    ok(!exists $a[3], 'not exists');
    ok(exists $a[-3], 'exists negative');
    is(delete $a[1], 2, 'delete returns the value');
    is("@a", "1 0 3", 'delete sets 0');
    delete $a[-1];
    is("@a", "1 0", 'delete of the last element shrinks');
}

# scopes, closures and recursion keep the native type
{
    my @refs;
    for my $i (1..2) {
        my int @x;
        push @x, $i + 0.5;
        push @refs, \@x;
    }
    is(join(",", map { "@$_" } @refs), "1,2", 'native in each scope');
    SKIP: {
        skip "no B with miniperl", 2 if is_miniperl;
        is(native_type($refs[1]), 'int', 'new scope array is native');
        my @subs = map { my int @c = ($_ * 1.5); sub { \@c } } 1..2;
        is(native_type($subs[1]->()), 'int', 'closure array is native');
    }
    my $depth = 0;
    my $r;
    $r = sub {
        my int @x = ($_[0] + 0.5);
        $r->($_[0] - 1) if $_[0] > 0;
        $depth += $x[0];
        return \@x;
    };
    $r->(3);
    is($depth, 6, 'recursion');
}

# shaped native arrays
{
    my int @s[3];
    is("@s", "0 0 0", 'shaped native array is 0');
    $s[1] = 5;
    is("@s", "0 5 0", 'shaped store');
    eval 'my int @t[3]; $t[3] = 1;';
    like($@, qr/Array index out of bounds/, 'compile-time bounds check');
    eval 'my int @t[3]; push @t, 1;';
    like($@, qr/Invalid modification of shaped array/, 'push on shaped');
    my $i = 5;
    eval { $s[$i] = 1 };
    like($@, qr/Array index out of bounds/, 'run-time bounds check');
    @s = (1, 2);
    is("@s", "1 2 0", 'shaped list assignment');
}

# tie is not allowed
{
    my int @a;
    eval { tie @a, 'Tie::StdArray' };
    like($@, qr/^Cannot tie a native array/, 'tie croaks');
}

# a replaced lexical array
{
    no warnings;
    use feature 'refaliasing';
    my @plain = (1, 2);
    \my int @a = \@plain;
    $a[1] = 3.5;
    is("@plain", "1 3", "native ops convert on a plain array");
    my int $i = 0;
    is($a[$i] + 1, 2, 'native fetch from a plain array');
}

# modules
SKIP: {
    skip "no modules with miniperl", 5 if is_miniperl;
    require Data::Dumper;
    no warnings "once";
    my int @a = (1, -2, 3);
    local $Data::Dumper::Indent = 0;
    local $Data::Dumper::Useperl = 0;
    is(Data::Dumper::Dumper(\@a), '$VAR1 = [1,-2,3];', 'Data::Dumper XS');
    $Data::Dumper::Useperl = 1;
    is(Data::Dumper::Dumper(\@a), '$VAR1 = [1,-2,3];', 'Data::Dumper perl');
    require Storable;
    my $c = Storable::dclone(\@a);
    is("@$c", "1 -2 3", 'Storable dclone');
    is(native_type($c), '', 'Storable thaws plain arrays');
    my $t = Storable::thaw(Storable::freeze(\@a));
    is("@$t", "1 -2 3", 'Storable freeze/thaw');
}

# threads clone the raw values
SKIP: {
    skip "no threads", 2 unless $Config{useithreads} && !is_miniperl;
    require threads;
    my int @a = (1, 2, 3);
    my $r = threads->create(sub { $a[0] = 10; push @a, 4; "@a" })->join;
    is($r, "10 2 3 4", 'native array in a thread');
    is("@a", "1 2 3", 'thread clone');
}

done_testing();
