#!./perl

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require "./test.pl";
}

use coretypes;
plan 83;

# native or coretypes. the result should be the same
my int $x = 4;
my int $y = 5;
my int $z;

$z = $x + $y;
is($z, 9, "i_add");

$z = $x - $y;
is($z, -1, "i_subtract");

$z = $x * $y;
is($z, 20, "i_multiply");

is($x / $y, 0.8, "divide (special case)");
is(4 / 5, 0.8, "divide (special case)");
$z = 4 / 5; # but z is int type, so use i_divide
ok($z == 0, "i_divide (result must be int, cheating using i_eq)");

$z = $x % $y;
is($z, 4, "i_modulo");

SKIP: {
    use integer;
    use Config;
    my $ivsize = $Config{ivsize};
    skip "ivsize == $ivsize", 4 unless $ivsize == 4 || $ivsize == 8;

    my int $null = 0;
    is(~$null, -1, "signed i_complement");
    my uint $unull = 0;
    my uint $z2;

    if ($ivsize == 4) {
	$z = 2**31 - 1;
	is($z + 1, -2147483648, "left shift (use integer)");
        {
            no integer;
            # native ints wrap around
            is(++$z, -2147483648, "int_preinc");
            is(~$unull, 4294967295, "unsigned i_complement");
        }
    } elsif ($ivsize == 8) {
	$z = 2**63 - 1;
	is($z + 1, -9223372036854775808, "left shift (use integer)");
        {
            no integer;
            # native ints wrap around
            is(++$z, -9223372036854775808, "int_preinc");
            is(~$unull, 18446744073709551615, "unsigned i_complement");
        }
    }
}

my num $a = 4.2;
my num $b = 5.1;
my num $c;

$c = $a + $b;
is($c, 9.3, "num_add");

sub EPS () {0.00001}
$c = $b - $a;
ok($c >= 0.9-EPS && $c <= 0.9+EPS, "num_subtract");

$c = $a * $b;
is($c, 21.42, "num_multiply");

$c = $a / $b;
is($c, 4.2/5.1, "num_divide");

$c = atan2 $a, $b;
ok($c >= 0.688924388214861-EPS && $c <= 0.688924388214861+EPS, "num_atan2");
$c = sin $a;
ok($c >= -0.871575772413588-EPS && $c <= -0.871575772413588+EPS, "num_sin");
$c = log $a;
ok($c >= 1.43508452528932-EPS && $c <= 1.43508452528932+EPS, "num_log");

my $args = { switches => ['-w', '-Mtypes=strict'] };
my $err = qr/Type of scalar assignment to [@%]a must be Int \(not Str\)/;
fresh_perl_like(<<'EOF', $err, $args, 'ck_sassign aelem strict');
my Int @a;
$a[0] = "";
EOF

fresh_perl_like(<<'EOF', $err, $args, 'ck_sassign helem strict');
my Int %a;
$a{"key"} = "";
EOF

$err = qr/Type of list assignment to [@%]a must be Int \(not Str\)/;
fresh_perl_like(<<'EOF', $err, $args, 'ck_aassign array strict');
my Int @a; my Str @b;
@a = @b;
EOF

fresh_perl_like(<<'EOF', $err, $args, 'ck_aassign hash strict');
my Int %a; my Str %b;
%a = %b;
EOF

# Warn on coretypes casts
$args = { switches => ['-w'] };
$err = qr/Type of scalar assignment to [@%]a must be Int \(not Str\)/;
fresh_perl_like(<<'EOF', $err, $args, 'ck_sassign aelem Int = Str');
my Int @a;
$a[0] = "";
EOF

fresh_perl_like(<<'EOF', $err, $args, 'ck_sassign helem Int = Str');
my Int %a;
$a{"key"} = "";
EOF

$err = qr/Type of list assignment to [@%]a must be Int \(not Str\)/;
fresh_perl_like(<<'EOF', $err, $args, 'ck_aassign array Int = Str');
my Int @a; my Str @b;
@a = @b;
EOF

fresh_perl_like(<<'EOF', $err, $args, 'ck_aassign hash Int = Str');
my Int %a; my Str %b;
%a = %b;
EOF

# one warning only, no "Wrong type Bla, expected Int" [cperl #247]
$err = qr/\AType of scalar assignment to \@a must be Int \(not Bla\) at - line 4\.\z/;
fresh_perl_like(<<'EOF', $err, $args, 'warn with user-type to coretype');
package Bla;
my Bla $b;
my Int @a;
$a[0] = $b;
EOF

# user-types are only checked with use types
fresh_perl_is(<<'EOF', '', $args, 'allow coretype to user-type without use types');
package Bla;
my Bla %a;
$a{"key"} = "";
EOF

$args = { switches => ['-w', '-Mtypes=strict'] };
$err = qr/^Type of scalar assignment to %a must be Bla \(not Str\) at - line 3\.$/;
fresh_perl_like(<<'EOF', $err, $args, 'fail strict coretype to user-type');
package Bla;
my Bla %a;
$a{"key"} = "";
EOF

fresh_perl_is(<<'EOF', '', $args, 'scalar = implicit shift list. #258');
(my int $arg) = @_;
EOF

$err = qr/Type of list assignment to \$arg must be int \(not Bla\)/;
fresh_perl_like(<<'EOF', $err, $args, 'scalar = typed array');
package Bla;
my Bla @a;
(my int $arg) = @a;
EOF

$err = qr/Type of scalar assignment to \$arg must be int \(not Bla\)/;
fresh_perl_like(<<'EOF', $err, $args, 'scalar = typed aelem');
package Bla;
my Bla @a;
my int $arg = $a[0];
EOF
fresh_perl_like(<<'EOF', $err, $args, 'scalar = shift typed array');
package Bla;
my Bla @a;
my int $arg = shift @a;
EOF

# Need type cast or dynamic inheritence from Bla to int
fresh_perl_like(<<'EOF', $err, $args, 'scalar = typed hash');
package Bla;
my Bla %a;
my int $arg = $a{1};
EOF

$err = qr/^Type of scalar assignment to \$arg must be Bla \(not Int\) at - line 3\.$/;
fresh_perl_like(<<'EOF', $err, $args, 'scalar = typed mderef hash');
package Bla;
my int %a;
my Bla $arg = $a{1};
EOF

$args = { switches => ['-Mtypes=strict'] };
fresh_perl_is(<<'EOF', '', $args, 'scalar = helem');
my str $arg = $h{1};
EOF

# A normal dynamic class, inheriting from a restricted coreclass
# bug #250: Attempt to access disallowed key 'DESTROY' in the restricted hash '%Int::'
{
  @MyInt::ISA = ('Int');
  my $j = 1;
  my MyInt $i = bless \$j, "MyInt";
  sub dummy($x) { ok(1, "MyInt=>int arg") }
  dummy($i);
}

# [cperl #247] user-types: no cast from a coretype value to a user-type,
# but an object can always be stringified to Str.
{
  my $pre = "package MyClass; sub new { bless {}, shift } package main;\n";
  my $set = 'my MyClass $c = "";';
  my $aelem = 'my MyClass @a; $a[0] = "x";';
  my $tostr = 'my MyClass $c = MyClass->new; my Str $s = $c; print ref(\$s), "\n";';
  my $toaelem = 'my MyClass $c = MyClass->new; my Str @s; $s[0] = $c; print ref(\$s[0]), "\n";';
  my $cast = "Inserting type cast from MyClass to Str at - line 2.\nSCALAR\n";
  my @tests =
    (['-w', $set,     "ok",  'without use types no user-type check'],
     ['-w', $aelem,   "ok",  'without use types no user-type check aelem'],
     ['-w', $tostr,   "${cast}ok", 'stringify object to Str'],
     ['-w', $toaelem, "${cast}ok", 'stringify object to Str aelem'],
     ['-Mtypes', $set,
      "Type of scalar assignment to \$c must be MyClass (not Str) at - line 2.\nok",
      'use types: Str to user-type warns'],
     ['-Mtypes', $aelem,
      "Type of scalar assignment to \@a must be MyClass (not Str) at - line 2.\nok",
      'use types: Str to user-type aelem warns'],
     ['-Mtypes', $tostr,   "${cast}ok", 'use types: stringify object to Str'],
     ['-Mtypes', $toaelem, "${cast}ok", 'use types: stringify object to Str aelem'],
     ['-Mtypes=strict', $set,
      "Type of scalar assignment to \$c must be MyClass (not Str) at - line 2.",
      'strict: Str to user-type dies'],
     ['-Mtypes=strict', $aelem,
      "Type of scalar assignment to \@a must be MyClass (not Str) at - line 2.",
      'strict: Str to user-type aelem dies'],
     ['-Mtypes=strict', $tostr,
      "Type of scalar assignment to \$s must be Str (not MyClass) at - line 2.",
      'strict: no type cast from object to Str'],
     ['-Mtypes=strict', $toaelem,
      "Type of scalar assignment to \@s must be Str (not MyClass) at - line 2.",
      'strict: no type cast from object to Str aelem'],
     ['-X', $tostr, "SCALAR\nok", 'stringify object to Str without warnings'],
     ['-Mtypes', 'my int $i = ""; no types; my MyClass $c = 0;',
      "Type of scalar assignment to \$i must be int (not Str) at - line 2.\nok",
      'use types enables types warnings, no types disables them'],
     ['-Mtypes', 'my MyClass $o; my $c = $o; $c = "";', "ok",
      'no check of inferred user-types'],
     ['-Mtypes', 'my $y = 1; my MyClass $x = $y + 1;', "ok",
      'no check of op results, which may be overloaded objects'],
    );
  for (@tests) {
    my ($sw, $code, $out, $name) = @$_;
    fresh_perl_is($pre.$code."\nprint \"ok\\n\";\n", $out,
                  { switches => [$sw] }, $name);
  }
}

# [cperl #439] objects of classes with a "" overload, also inherited, are
# accepted as Str and str, and stringified.
package StrOvl { use overload '""' => sub { "StrOvl(".$_[0]{v}.")" };
                 sub new { bless {v => $_[1]}, $_[0] } }
package StrOvlSub { BEGIN { our @ISA = ('StrOvl') } }
package StrOvlFb { use overload '""' => sub { "Fb" }, fallback => 1;
                   sub new { bless {}, shift } }
package NumOvl { use overload '0+' => sub { 42 }, fallback => 1;
                 sub new { bless {}, shift } }
package NoOvl { sub new { bless {}, shift } }
package main;
{
  my @warn;
  local $SIG{__WARN__} = sub { push @warn, $_[0] };
  sub ovl_str (Str $s)        { ref(\$s) . " $s" }
  sub ovl_nstr (str $s)       { ref(\$s) . " $s" }
  sub ovl_def (Str $s = "d")  { ref(\$s) . " $s" }
  sub ovl_ary (Str @s)        { join ",", map { ref(\$_) . " $_" } @s }
  sub ovl_hash (Str %h)       { join ",", map { "$_=" . ref(\$h{$_}) . " $h{$_}" } sort keys %h }
  sub ovl_ref (Str \$s)       { ref $s }
  my $o = StrOvl->new(1);
  is(ovl_str($o), "SCALAR StrOvl(1)", 'Str arg with "" overload is stringified');
  is(ovl_nstr($o), "SCALAR StrOvl(1)", 'str arg with "" overload');
  is(ovl_str(StrOvlSub->new(2)), "SCALAR StrOvl(2)", 'inherited "" overload');
  is(ovl_str(StrOvlFb->new), "SCALAR Fb", '"" overload with fallback');
  is(ovl_def($o), "SCALAR StrOvl(1)", 'Str arg with default');
  is(ovl_def(), "SCALAR d", 'Str arg default');
  is(ovl_ary($o, "x"), "SCALAR StrOvl(1),SCALAR x", 'Str array arg');
  is(ovl_hash(k => $o), "k=SCALAR StrOvl(1)", 'Str hash arg');
  is(ovl_ref($o), "StrOvl", 'Str ref arg is not converted');
  is($o->{v}, 1, 'the object is unchanged');
  is("@warn", "", 'no type warnings');
  @warn = ();
  like(ovl_str(NoOvl->new), qr/^REF NoOvl=HASH/, 'no overload: object passed unchanged');
  like($warn[0], qr/^Type of arg \$s to ovl_str should be Str \(not NoOvl\)/,
       'no overload: run-time type warning');
  @warn = ();
  like(ovl_str(NumOvl->new), qr/^REF 42/, 'only 0+ overload is not Str');
  like($warn[0], qr/^Type of arg \$s to ovl_str should be Str \(not NumOvl\)/,
       'only 0+ overload: run-time type warning');
  @warn = ();
  sub ovl_ret ($v) :Str { $v }
  is(ref(\ovl_ret($o)), "REF", ':Str return type returns the object');
  is("" . ovl_ret($o), "StrOvl(1)", ":Str return type");
  is("@warn", "", 'no return type warnings');
}

# compile-time with a known class
{
  my $pre = <<'EOF2';
package Ovl; use overload '""' => sub { "Ovl" }; sub new { bless {}, shift }
package OvlSub; use parent -norequire, 'Ovl';
package Plain; sub new { bless {}, shift }
package main;
sub f (Str $s) { ref(\$s) . " $s" }
EOF2
  my @tests =
    (['-w', 'my Ovl $o = Ovl->new; my Str $s = $o; print ref(\$s), " $s\n";',
      "SCALAR Ovl", 'assign "" overload to Str: no cast warning'],
     ['-w', 'my OvlSub $o = OvlSub->new; my str $s = $o; print ref(\$s), " $s\n";',
      "SCALAR Ovl", 'assign inherited "" overload to str'],
     ['-w', 'my Ovl $o = Ovl->new; my Str @s; $s[0] = $o; print ref(\$s[0]), " $s[0]\n";',
      "SCALAR Ovl", 'assign "" overload to Str aelem'],
     ['-Mtypes=strict', 'my Ovl $o = Ovl->new; my Str $s = $o; print ref(\$s), " $s\n";',
      "SCALAR Ovl", 'strict: "" overload to Str is no type error'],
     ['-Mtypes=strict', 'my Plain $o = Plain->new; my Str $s = $o;',
      "Type of scalar assignment to \$s must be Str (not Plain) at - line 6.",
      'strict: no overload to Str is a type error'],
     ['-w', 'my Ovl $o = Ovl->new; print f($o), "\n";',
      "SCALAR Ovl", 'Str arg: "" overload, compile-time'],
     ['-w', 'my OvlSub $o = OvlSub->new; print f($o), "\n";',
      "SCALAR Ovl", 'Str arg: inherited "" overload, compile-time'],
     ['-w', 'my Plain $o = Plain->new; print f($o), "\n";',
      "Type of arg \$s to f must be Str (not Plain) at - line 6, near \"\$o)\"\n"
      ."Execution of - aborted due to compilation errors.",
      'Str arg: no overload is a compile-time type error'],
     ['-w', 'class Cls { has $v; use overload q("") => sub { "Cls(".$_[0]->v.")" }; }
my Cls $c = Cls->new(1); my Str $s = $c; print f($c), " ", ref(\$s), " $s ", Cls->new(2), "\n";',
      "SCALAR Cls(1) SCALAR Cls(1) Cls(2)", 'class with "" overload'],
     ['-w', 'class Fld { has Str $name; } my $f = Fld->new(Ovl->new);
print ref(\$f->name), " ", $f->name, "\n";',
      "SCALAR Ovl", 'Str field of a class'],
     ['-w', 'sub g ($v) :Str { $v } print g(Ovl->new), "\n";',
      "Ovl", ':Str return type after a typed signature'],
     ['-w', 'sub h :Str { my $s = shift; my Int $i = 1; substr($s, $i) } print h("abc"), "\n";',
      "bc", 'lexicals of a sub with a return type'],
    );
  for (@tests) {
    my ($sw, $code, $out, $name) = @$_;
    fresh_perl_is($pre.$code, $out, { switches => [$sw] }, $name);
  }
}
