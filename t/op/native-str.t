#!./perl

# The native str type, compiled to the native str ops.
# See pod/perltypes.pod "native types" and S_native_upgrade in op.c.

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
}
use Config;

plan(tests => 120);

# the names of the ops of a sub, without B in miniperl
sub ops {
    my $cv = shift;
    return () if is_miniperl();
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

# declarations and assignments
{
    my str $s = "abc";
    is($s, "abc", 'string constant');
    my str $n = 42;
    is($n, "42", 'int constant is stringified');
    is($n | "1", "52", 'a stringified int is a string for |');
    my str $f = 1.5;
    is($f, "1.5", 'num constant is stringified');
    my $i = 7;
    my str $t = $i + 1;
    is($t, "8", 'boxed number is stringified');
    is($t | "16", "96", 'a stringified number has no IV');
    my $v = "12";
    { no warnings; my $d = $v + 0 }     # POK and IOK
    is($v | "16", 28, 'a numified string is a number for |');
    my str $u = $v;
    is($u | "16", "16", 'the numeric flags are not copied');
    $s = $u;
    is($s, "12", 'native str to native str');
    $s = $s;
    is($s, "12", 'self assignment');
    my str $e;
    ok(!defined $e, 'a declaration without assignment is undef');
    my str $empty = "";
    is(length($empty), 0, 'empty string');
}

# undef, references and objects
{
    my $w = '';
    local $SIG{__WARN__} = sub { $w .= shift };
    use warnings;
    my str $u = undef;
    ok(defined $u, 'undef is stored as an empty string');
    is($u, '', 'undef is the empty string');
    like($w, qr/^Use of uninitialized value in native str assignment/,
         'uninitialized warning for undef');
    $w = '';
    my str $r = [1];
    like($r, qr/^ARRAY\(0x[0-9a-f]+\)$/, 'a reference is stringified');
    ok(!ref $r, 'the str is no reference');
    like($w, qr/^Use of reference "ARRAY\(0x[0-9a-f]+\)" as native str/,
         'reference warning');
    $w = '';
    {
        no warnings 'types';
        my str $r2 = {};
        is($w, '', 'no reference warning with no warnings types');
    }
    {
        package NStr::Ov;
        use overload '""' => sub { "ov:" . $_[0][0] }, fallback => 1;
    }
    my str $o = bless ['x'], 'NStr::Ov';
    is($o, 'ov:x', 'an object with a "" overload is stringified');
    ok(!ref $o, 'the stringified object is no reference');
    is($w, '', 'no warning for an object with a "" overload');
    my str $x;
    my str $y = $x . "a";
    like($w, qr/^Use of uninitialized value \$x in concatenation/,
         'uninitialized native str lexical');
    $w = '';
    my str $z;
    my int $len = length($z);
    like($w, qr/^Use of uninitialized value \$z in native str lexical/,
         'uninitialized native str lexical in a native op');
    is($len, 0, 'length of an undefined native str');
}

# the ops
{
    my str $s = "abcdef";
    my str $t = "abd";
    is(length($s), 6, 'length');
    is(ord($s), 97, 'ord');
    ok($s eq "abcdef", 'eq');
    ok($s ne $t, 'ne');
    ok($s lt $t, 'lt');
    ok(!($s gt $t), 'gt');
    ok($s le "abcdef", 'le');
    ok($t ge $s, 'ge');
    is($s cmp $t, -1, 'cmp -1');
    is($t cmp $s, 1, 'cmp 1');
    is($s cmp "abcdef", 0, 'cmp 0');
    is("abc" cmp $s, -1, 'cmp shorter');
    is(($s eq "abcdef") + 0, 1, 'eq is a boolean');
    is(($s eq $t) . "", "", 'ne is a boolean false');
    ok($s eq "abcdef" && $t eq "abd", 'in a condition');
    is($s eq 5 ? 1 : 0, 0, 'eq with a number constant');
    my str $five = "5";
    ok($five eq 5, 'a number constant is stringified');
    ok($five eq 5.0, 'a num constant is stringified');
    my int $i = 2;
    is(substr($s, $i, 2), "cd", 'substr int');
    is(substr($s, 1), "bcdef", 'substr 2 args');
    is(substr($s, -2), "ef", 'substr negative');
    is(substr($s, 1, -2), "bcd", 'substr negative length');
    is(substr($s, 6), "", 'substr at the end');
    is(index($s, "cd"), 2, 'index');
    is(index($s, "x"), -1, 'index not found');
    is(index($s, "c", 3), -1, 'index with position');
    is(rindex($s, "e", 5), 4, 'rindex with position');
    is(rindex("$s$s", "a"), 6, 'rindex of a boxed value is not native');
    my str $c = "c";
    is(index($s, $c), 2, 'index of a native str');
    is(rindex($s, $c), 2, 'rindex of a native str');
    my int $n = 0;
    for my int $j (0 .. length($s) - 1) {
        $n++ if substr($s, $j, 1) ge "c";
    }
    is($n, 4, 'a native loop');
    my int $p = index($s, "e");
    is($p, 4, 'index into a native int');
    my int $l;
    $l = length $s;
    is($l, 6, 'length into a native int with TARGET_MY');
    is(length($s) * 2, 12, 'length in a native int expression');
    is(substr($s, 0, 1) eq "a" ? "y" : "n", "y", 'substr eq');
    is(ord(substr($s, 3, 1)), 100, 'ord of substr');
}

# substr outside of the string
{
    my $w = '';
    local $SIG{__WARN__} = sub { $w .= shift };
    use warnings;
    my str $s = "abc";
    my $r = substr($s, 5, 1);
    ok(!defined $r, 'substr outside of string is undef boxed');
    like($w, qr/^substr outside of string/, 'substr outside of string warns');
    $w = '';
    ok(substr($s, 5, 1) eq "", 'and an empty string raw');
    like($w, qr/^substr outside of string/, 'also warns raw');
}

# utf8
{
    my str $u = "\x{263a}ab\x{263a}c";
    my str $b = "ab";
    is(length($u), 5, 'utf8 length');
    is(ord($u), 0x263a, 'utf8 ord');
    is(substr($u, 1, 2), "ab", 'utf8 substr');
    is(substr($u, 3), "\x{263a}c", 'utf8 substr 2 args');
    is(index($u, $b), 1, 'utf8 index of bytes');
    is(index($u, "c"), 4, 'utf8 index');
    is(rindex($u, "\x{263a}"), 3, 'utf8 rindex');
    is(index($u, "\x{263a}", 1), 3, 'utf8 index with position');
    my str $l1 = "\xe9";
    my str $l2 = "\x{e9}\x{100}";
    chop $l2;
    ok($l1 eq $l2, 'latin1 eq utf8');
    is($l1 cmp $l2, 0, 'latin1 cmp utf8');
    ok("\xe9" lt $u, 'latin1 lt utf8');
    is(index($l1, "\x{263a}"), -1, 'index utf8 in latin1');
    {
        use bytes;
        is(length($u), 9, 'length under use bytes');
    }
}

# string ops into native str lexicals
{
    my str $s = "abc";
    my str $t = "x" . $s;
    is($t, "xabc", 'concat');
    $t .= "y";
    is($t, "xabcy", 'append');
    my str $u = "<$s>";
    is($u, "<abc>", 'interpolation');
    $u = "$s-$t";
    is($u, "abc-xabcy", 'multiconcat');
    $u = sprintf("%s:%d", $s, 3);
    is($u, "abc:3", 'sprintf');
    $u = $s x 2;
    is($u, "abcabc", 'repeat');
    $u = uc $s;
    is($u, "ABC", 'uc');
    my str $n = "5";
    $n += 2;
    is($n, 7, 'op= stores the number');
    is(length($n), 1, 'and a native op converts it');
}

# boxing at the boundaries
{
    sub nstr_len (str $s) { length $s }
    is(nstr_len("abcd"), 4, 'typed signature');
    is(nstr_len(12345), 5, 'typed signature with a number');
    is(nstr_len(bless ['xy'], 'NStr::Ov'), 5, 'typed signature with an object');
    sub nstr_ret :str { my str $s = shift; substr($s, 1) }
    is(nstr_ret("abc"), "bc", 'return value');
    sub nstr_mod { $_[0] .= "!" }
    my str $s = "hi";
    nstr_mod($s);
    is($s, "hi!", 'aliased in @_');
    my $r = \$s;
    $$r = 42;
    is(length($s), 2, 'a number written via a reference is converted');
    is($s eq "42" ? 1 : 0, 1, 'and compared as string');
    $$r = [1];
    {
        no warnings 'types';
        like(substr($s, 0, 5), qr/^ARRAY/, 'a reference written via a reference');
    }
    my str $c = "cl";
    my $cl = sub { $c . length($c) };
    is($cl->(), "cl2", 'closure');
    my @l;
    for my str $x ("a", 12, "ccc") { push @l, length($x) }
    is("@l", "1 2 3", 'loop variable');
    is(eval 'my str $e = "abc"; length($e) + 1', 4, 'string eval');
}

# class fields are not native in methods
{
    class NStr::Fld {
        has str $name = "ab";
        method len { length($name) + 1 }
        method is_ab { $name eq "ab" ? 1 : 0 }
        method set ($v) { $name = $v }
    }
    my $o = NStr::Fld->new;
    is($o->len, 3, 'str field');
    $o->set("abcd");
    is($o->len, 5, 'str field after a set');
    is($o->is_ab, 0, 'str field compare after a set');
}

# not under taint mode
fresh_perl_is('my str $s = "ab"; print length($s), substr($s,1)', '2b',
              { switches => ['-T'] }, 'taint mode');

# the ops
SKIP: {
    skip 'no B in miniperl', 17 if is_miniperl();
    my $cv = sub { my str $s = shift; my int $n = length($s) + 1;
                   $n + index($s, "a") + ($s eq "x") + ord(substr($s, 1, 1)) };
    ok(has_op($cv, 'str_sassign'), 'str_sassign');
    ok(has_op($cv, 'str_padsv'), 'str_padsv');
    ok(has_op($cv, 'str_length'), 'str_length');
    ok(has_op($cv, 'str_index'), 'str_index');
    ok(has_op($cv, 'str_eq'), 'str_eq');
    ok(has_op($cv, 'str_ord'), 'str_ord');
    ok(has_op($cv, 'str_substr'), 'str_substr');
    ok(has_op($cv, 'int_add'), 'int_add of str_length');
    ok(has_op(sub { my str $s = shift; $s lt "b" }, 'str_lt'), 'str_lt');
    ok(has_op(sub { my str $s = shift; $s cmp "b" }, 'str_cmp'), 'str_cmp');
    ok(has_op(sub { my str $s = shift; rindex $s, "b" }, 'str_rindex'), 'str_rindex');
    ok(!has_op(sub { my $s = shift; length($s) + 1 }, 'str_length'), 'untyped stays');
    ok(!has_op(sub { my Str $s = shift; $s eq "a" }, 'str_eq'), 'Str stays boxed');
    ok(!has_op(sub { $_ = index "foo", "o" }, 'str_index'), 'constants only stay');
    ok(has_op(sub { my str $s = shift; my str $t = "a$s" }, 'multiconcat'),
       'multiconcat into a native str');
    require B::Deparse;
    my $text = B::Deparse->new->coderef2text(
        sub { my str $s = shift; my str $t = "<$s>"; return substr($s, 1) eq $t });
    like($text, qr/my str \$s = shift\(\);\s+my str \$t = "<\$s>";\s+return substr\(\$s, 1\) eq \$t/,
         'deparse');
    $text = B::Deparse->new->coderef2text(
        sub { my str $s = shift; my int $i = index($s, "a"); rindex($s, "b", 2) });
    like($text, qr/my int \$i = index\(\$s, 'a'\);\s+rindex \$s, 'b', 2/, 'deparse index');
}

# threads
SKIP: {
    skip 'no threads', 1 unless $Config{useithreads};
    fresh_perl_is(<<'EOS', 'bc:3:1', {}, 'threads');
use threads;
my str $s = "abc";
my $t = threads->create(sub { my str $x = "z$s"; substr($s, 1) . ":" . length($s) . ":" . index($x, "a") });
print $t->join;
EOS
}
