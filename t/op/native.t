#!./perl

# The native types int, uint and num, compiled to the unboxed native ops.
# See pod/perltypes.pod "native types" and S_native_upgrade in op.c.

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
}
use Config;

plan(tests => 98);

# the names of the ops of a sub, without B in miniperl
sub ops {
    my $cv = shift;
    return () if is_miniperl();
    require B;
    my (@ops, @todo);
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

# int arithmetic
{
    my int $a = 13;
    my int $b = 4;
    is($a + $b, 17, 'int add');
    is($a - $b, 9, 'int subtract');
    is($a * $b, 52, 'int multiply');
    is(-$a, -13, 'int negate');
    is(abs(-$a), 13, 'int abs');
    is(!$a, '', 'int not');
    my int $r = $a * $b + $a - $b;
    is($r, 61, 'int expression');
    is($a + 0.5, 13.5, 'int with a num constant is not native');
}

# the C modulus of the typed ints, as i_modulo
{
    my int $a = -13;
    my int $b = 4;
    my int $r = $a % $b;
    is($r, -1, 'int modulo: negative positive');
    ($a, $b) = (13, -4);
    $r = $a % $b;
    is($r, 1, 'int modulo: positive negative');
    ($a, $b) = (13, 4);
    $r = $a % $b;
    is($r, 1, 'int modulo: positive positive');
    ($a, $b) = (-13, -4);
    $r = $a % $b;
    is($r, -1, 'int modulo: negative negative');
    my int $min = -9223372036854775807 - 1;
    my int $m1 = -1;
    if ($Config{ivsize} == 8) {
        is($min % $m1, 0, 'IV_MIN % -1');
    } else {
        pass('IV_MIN % -1 skipped on 32bit');
    }
    my int $zero = 0;
    my int $one = 1;
    ok(!eval { my int $x = $one % $zero; 1 }, 'int modulo by zero');
    like($@, qr/^Illegal modulus zero/, 'int modulo by zero error');
}

# int / int is a num, besides with use integer
{
    my int $a = 7;
    my int $b = 2;
    is($a / $b, 3.5, 'int divide is a num divide');
    {
        use integer;
        my int $c = -7;
        is($c / $b, -3, 'int divide with use integer');
        my int $zero = 0;
        ok(!eval { my int $x = $a / $zero; 1 }, 'int divide by zero');
        like($@, qr/^Illegal division by zero/, 'int divide by zero error');
    }
}

# native ints wrap around on overflow
SKIP: {
    skip 'no 64bit ints', 3 unless $Config{ivsize} == 8;
    my int $max = 9223372036854775807;
    my int $w = $max + 1;
    is($w, -9223372036854775808, 'int add wraps');
    my int $n = 1127;
    my int $int = ($n % 1000) * 720575940379279360;
    # 127 * 5 * 2**57 mod 2**64 = -5 * 2**57
    is($int, -720575940379279360, 'int multiply wraps');
    is(($n % 1000) * 720575940379279360, $int, 'the same with a boxed result');
}

# compares, also as conditions
{
    my int $a = 3;
    my int $b = 5;
    ok($a < $b, 'int lt');
    ok(!($a > $b), 'int gt');
    ok($a <= $b, 'int le');
    ok($b >= $a, 'int ge');
    ok($a == 3, 'int eq');
    ok($a != $b, 'int ne');
    is(($a < $b) + 0, 1, 'int lt is a boolean');
    my int $z = 1;
    while ($z < 1000) { $z *= 3 }
    is($z, 2187, 'int while condition');
    my int $s = 0;
    for (my int $i = 0; $i < 10; $i++) { $s += $i }
    is($s, 45, 'int C-style for');
}

# assignments to native lexicals convert the value
{
    my int $i = "42abc";
    is($i, 42, 'int from a string');
    my int $f = 2.9;
    is($f, 2, 'int from a num');
    my $x = 2.5;
    my int $t;
    $t = $x * 2;
    is($t, 5, 'int from a non-native expression, no targlex');
    SKIP: {
        skip 'no B in miniperl', 1 if is_miniperl();
        ok(has_op(sub { my int $t; my $x; $t = $x * 2 }, 'unbox_int'),
           'unbox_int for a non-native value');
    }
    my num $n = 3;
    is($n + 0.5, 3.5, 'num from an int constant');
    my num $m = $i;
    is($m / 4, 10.5, 'num from an int lexical');
    my int $u;
    is(defined $u ? 1 : 0, 0, 'int declared without a value is undef');
}

# op= and ++ --
{
    my int $s;
    $s -= 1;
    is($s, -1, '-= on undef');
    $s += 10;
    is($s, 9, '+=');
    $s *= 3;
    is($s, 27, '*=');
    { use integer; $s %= 5; }
    is($s, 2, '%=');
    $s += 2.75;
    is($s, 4, '+= with a num converts it');
    my int $c = 5;
    is($c++, 5, 'postinc value');
    is($c, 6, 'postinc');
    is(++$c, 7, 'preinc');
    is($c--, 7, 'postdec value');
    is(--$c, 5, 'predec');
    my int $n = 0;
    $n++ for 1..5;
    is($n, 5, 'postinc in void context');
    my num $f = 1.5;
    $f *= 2;
    is($f, 3, 'num *=');
}

# num
{
    my num $a = 2.5;
    my num $b = 0.5;
    is($a + $b, 3, 'num add');
    is($a - $b, 2, 'num subtract');
    is($a * $b, 1.25, 'num multiply');
    is($a / $b, 5, 'num divide');
    is($a ** 2, 6.25, 'num pow');
    is(-$a, -2.5, 'num negate');
    ok($b < $a, 'num lt');
    ok($a == 2.5, 'num eq');
    my num $four = 4;
    is(sqrt($four), 2, 'num sqrt');
    is(exp($b - $b), 1, 'num exp');
    is(log($four / $four), 0, 'num log');
    is(sin($b - $b), 0, 'num sin');
    is(cos($b - $b), 1, 'num cos');
    my num $zero = 0;
    ok(!eval { my num $x = $a / $zero; 1 }, 'num divide by zero');
    like($@, qr/^Illegal division by zero/, 'num divide by zero error');
    my num $neg = -1;
    ok(!eval { my num $x = sqrt($neg); 1 }, 'num sqrt of negative');
    like($@, qr/^Can't take sqrt of -1/, 'num sqrt error');
    ok(!eval { my num $x = log($zero); 1 }, 'num log of 0');
    like($@, qr/^Can't take log of 0/, 'num log error');
}

# uint
SKIP: {
    skip 'no 64bit ints', 5 unless $Config{ivsize} == 8;
    my uint $u = 5;
    is(~$u, 18446744073709551610, 'uint complement');
    is($u ** 3, 125, 'uint pow');
    is($u >> 1, 2, 'uint right shift');
    my uint $one = 1;
    is($one << 63, 9223372036854775808, 'uint left shift');
    is($one << 64, 0, 'uint left shift too far');
}

# native lexicals are normal scalars for all other ops
{
    my int $c = 3;
    my $cl = sub { $c * 2 };
    is($cl->(), 6, 'closure');
    $c = 10;
    is($cl->(), 20, 'closure sees the change');
    sub native_inc { $_[0]++ }
    my int $a = 5;
    native_inc($a);
    is($a, 6, 'aliased in @_');
    my $r = \$a;
    $$r = 7;
    is($a + 1, 8, 'written via a reference');
    {
        no warnings 'numeric';
        $$r = "abc";
        is($a + 1, 1, 'a string written via a reference is converted');
    }
    is("@{[ $c + 1, $c - 1 ]}", '11 9', 'in a list');
    is(sprintf("%d", $c * $c), 100, 'as argument');
    sub native_fib { my int $n = shift; $n < 2 ? $n : native_fib($n-1) + native_fib($n-2) }
    is(native_fib(20), 6765, 'recursion');
    is(eval 'my int $e = 40; $e + 2', 42, 'string eval');
    my int $s = 0;
    $s += $_ for 1..10;
    is($s, 55, 'foreach');
    my @l;
    for my int $i (1..3) { push @l, $i * $i }
    is("@l", '1 4 9', 'native loop variable');
}

# class fields are not native in methods
{
    class Native::Fld {
        has int $n = 1;
        method plus { $n + 1 }
        method set ($v) { $n = $v }
    }
    my $o = Native::Fld->new;
    is($o->plus, 2, 'int field');
    $o->set(5);
    is($o->plus, 6, 'int field after a set');
}

# warnings
{
    my $w = '';
    local $SIG{__WARN__} = sub { $w .= shift };
    use warnings;
    my int $x;
    my int $y = $x + 1;
    like($w, qr/^Use of uninitialized value \$x in /, 'uninitialized native lexical');
}

# the ops
SKIP: {
    skip 'no B in miniperl', 9 if is_miniperl();
    my $cv = sub { my int $a = shift; my int $b = $a * 2 + 1; $b };
    ok(has_op($cv, 'int_multiply'), 'int_multiply');
    ok(has_op($cv, 'int_add'), 'int_add');
    ok(has_op($cv, 'int_sassign'), 'int_sassign');
    ok(has_op($cv, 'int_padsv'), 'int_padsv');
    ok(has_op($cv, 'int_const'), 'int_const');
    ok(has_op($cv, 'unbox_int'), 'unbox_int for shift');
    ok(!has_op(sub { my $a = shift; $a * 2 + 1 }, 'int_add'), 'untyped stays');
    # no native num, if a NV does not fit into a stack slot
    ok($Config{nvsize} > $Config{ptrsize}
       || has_op(sub { my num $n = shift; $n * 0.5 < 1 }, 'num_lt'), 'num_lt');
    require B::Deparse;
    my $text = B::Deparse->new->coderef2text(
        sub { my int $i = shift; $i += 2; return $i * 3 });
    like($text, qr/\$i = \$i \+ 2;.*\$i \* 3/s, 'deparse');
}

# the raw values on the stack in -Ds
SKIP: {
    skip 'no DEBUGGING', 1 unless $Config{ccflags} =~ /-DDEBUGGING/;
    fresh_perl_like('my int $i = 3; my int $j = $i * 2 + $i; print $j',
                    qr/native\(6\).*9$/s, { switches => ['-Dts'] },
                    'raw native values in -Dts');
}
