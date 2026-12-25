#!./perl
# types::infer 'subs': the types of the args and the return values
# across the calls of the subs of a compilation unit.  The programs
# behave the same as without the pragma.

use strict;
use warnings;
use Test::More;
BEGIN { require './t/common.pl' }

my $use = "use types::infer 'subs';";

# ---- closed lexical subs ----

same_prog('closed lexical sub: args and return value',
     'my sub sq { my ($x) = @_; $x * $x }
      my $s = 0;
      for my $k (0 .. 100) { my $q = sq($k); $s = $q if $q > $s }
      print $s',
     use => $use, is => '10000',
     trace => qr/^sub sq: args \{int\}, returns \{int\}, closed$/m,
     typed => { '$x' => 'int', '$q' => 'int' });

same_prog('closed sub with a signature',
     'my sub tri ($i, $j) { ($i + $j) * ($i + $j + 1) }
      my $m = 0;
      for my $a (0 .. 9) { for my $b (0 .. 9) {
          my $t = tri($a, $b); $m = $t if $t > $m } }
      print $m',
     use => $use, is => '342',
     trace => qr/^sub tri: args \{int\}, \{int\}, returns \{int\}, closed$/m,
     typed => { '$i' => 'int', '$j' => 'int', '$t' => 'int' });

same_prog('closed sub with shift',
     'my sub lt { my $p = shift; my $q = shift; $p < $q }
      my $n = 0;
      for my $i (0 .. 20) { $n++ if lt($i, 10) }
      print $n',
     use => $use, is => '10',
     trace => qr/^sub lt: args \{int\}, \{int\}, returns \{bool\}, closed$/m,
     typed => { '$p' => 'int', '$q' => 'int' });

same_prog('closed sub returns a float',
     'my sub half { my ($v) = @_; $v * 0.5 }
      my $t = 0.0;
      for my $i (1 .. 9) { $t = half($i) }
      print $t',
     use => $use, is => '4.5',
     trace => qr/^sub half: args \{int\}, returns \{num\}, closed$/m);

same_prog('the args of a closed sub are only read',
     'my sub f { my ($x, $y) = @_; $x + $y }
      my $a = 3; my $b = 4; my $c = 0;
      for my $i (1 .. 3) { $c = f($a, $b) + $a * $b }
      print "$a $b $c"',
     use => $use, is => '3 4 19',
     typed => { '$a' => 'int', '$b' => 'int', '$c' => 'int' });

same_prog('a closed sub which changes its args',
     'my sub inc { $_[0]++ }
      my $a = 1;
      for my $i (1 .. 3) { inc($a) }
      print $a',
     use => $use, is => '4',
     trace => qr/^sub inc$/m,
     typed => { '$a' => '' });

same_prog('a sub in the args of a closed sub',
     'my sub one { 1 } my sub two { my ($x, $y) = @_; "$x$y" }
      print two(one(), 2)',
     use => $use, is => '12');

same_prog('closed sub without its args',
     'my sub f { my ($x, $y) = @_; defined $y ? $x + $y : $x }
      print f(1), f(1, 2)',
     use => $use, is => '13');

same_prog('recursive closed sub',
     'my sub fib { my $n = shift; $n < 2 ? $n : __SUB__->($n - 1) + __SUB__->($n - 2) }
      print fib(15)',
     use => "use feature 'current_sub'; $use", is => '610',
     trace => qr/^sub fib$/m);

same_prog('closed sub which closes over a lexical',
     'my $k = 3;
      my sub mul { my ($x) = @_; $x < $k ? $x : $k }
      my $s = 0; for my $i (1 .. 10) { $s += mul($i) }
      print $s',
     use => $use, is => '27',
     trace => qr/^sub mul: args \{int\}, returns \{any\}, closed$/m);

same_prog('closed closure optimized again',
     'my @out;
      for my $k (1 .. 3) {
          my $pre = "k$k";
          my sub f { my ($x) = @_; my $y = $x * 2; my $z = $y + 1;
                     my $s = "$pre:$y:$z"; $z < 10 ? $s : uc($s) . "!" }
          for my $i (1 .. 5) { push @out, f($i) }
      }
      print "@out"',
     use => $use,
     trace => qr/^sub f: args \{int\}, returns \{str\+?\}, closed$/m,
     typed => { '$x' => 'int', '$y' => 'int', '$z' => 'int' });

same_prog('closed sub in a named sub',
     'sub outer { my sub inner { my ($x) = @_; $x < 5 ? $x : 5 }
                  my $s = 0; for my $i (1 .. 9) { my $v = inner($i); $s = $v if $v > $s } $s }
      print outer(), outer()',
     use => $use, is => '55',
     trace => qr/^sub inner: args \{int\}, returns \{int\}, closed$/m,
     typed => { '$v' => 'int' });

same_prog('closed state sub',
     'use feature "state";
      sub outer { state sub cnt { my ($x) = @_; $x < 10 } my $n = 0;
                  for my $i (1 .. 20) { $n++ if cnt($i) } $n }
      print outer()',
     use => $use, is => '9');

same_prog('a closed sub called by an anon sub',
     'my sub sq { my ($x) = @_; $x * $x }
      my $f = sub { my $s = 0; for my $i (1 .. 5) { my $q = sq($i); $s = $q if $q > $s } $s };
      print $f->(), $f->()',
     use => $use, is => '2525',
     typed => { '$q' => 'int' });

same_prog('a closed sub called in list context',
     'my sub two { my ($x) = @_; ($x, $x + 1) }
      my @a; for my $i (1 .. 3) { @a = two($i) }
      print "@a"',
     use => $use, is => '3 4');

same_prog('a closed sub with wantarray',
     'my sub w { my ($x) = @_; wantarray ? "list" : $x }
      my $s; for my $i (1 .. 3) { $s = w($i) }
      my @l = w(1);
      print "$s @l"',
     use => $use, is => '3 list',
     trace => qr/^sub w: args \{int\}, returns \{any\}, closed$/m);

same_prog('a lexical sub called in a block without the pragma',
     'my sub f { my ($x) = @_; $x < 2 }
      my $s = 0; for my $i (1 .. 3) { $s++ if f($i) }
      { no types::infer; $s .= f("a") ? "t" : "f" }
      print $s',
     use => $use, is => '1t',
     trace => qr/^sub f: args \{int,str\}, returns \{bool\}, closed$/m);

same_prog('a lexical sub called by a sub without the pragma',
     'my sub f { my ($x) = @_; $x < 2 }
      my $s = 0; for my $i (1 .. 3) { $s++ if f($i) }
      sub g { no types::infer; f("a") ? "t" : "f" }
      print $s, g()',
     use => $use, is => '1t',
     # PERL_TYPES_INFER_ALL ignores no types::infer
     trace => $ENV{PERL_TYPES_INFER_ALL} ? qr// : qr/^sub f: args \{int\}, guarded$/m);

same_prog('a named sub redefined at compile-time',
     'no warnings "redefine";
      sub f { my ($x) = @_; $x + 1 }
      sub f { my ($x) = @_; $x < 3 ? $x : 3 }
      my $s = 0; for my $i (1 .. 5) { $s += f($i) }
      print $s',
     use => $use, is => '12');

same_prog('a sub of another compilation unit',
     'eval q{ sub g { my ($x) = @_; $x < 3 } 1 } or die;
      my $s = 0; for my $i (1 .. 5) { $s++ if g($i) }
      print $s',
     use => $use, is => '2');

# The generic body of a guarded caller calls a closed sub with any args
same_prog('a closed sub called by a guarded sub',
     'no warnings;
      my sub f { my ($x) = @_; my $y = $x + 1; "$y" }
      sub g { my ($v) = @_; f($v) }
      my $s = 0; for my $i (1 .. 5) { $s = g($i) }
      my $r = \&g;
      print "$s ", $r->(2.5), " ", $r->(9223372036854775807), " ", $r->("abc")',
     use => $use, is => '6 3.5 9223372036854775808 1');

# ---- lexical subs which are not closed ----

same_prog('a lexical sub called by s///e and a regex block of other code',
     'no warnings;
      my sub f { my ($x) = @_; my $y = $x + 1; "$y" }
      sub g { no types::infer; my $s = "a"; $s =~ s/a/f(2.5)/e; $s }
      sub k { no types::infer; my $r; "z" =~ /z(?{ $r = f(4.5) })/; $r }
      my $s = 0; for my $i (1 .. 5) { $s = f($i) }
      print "$s ", g(), " ", k()',
     use => $use, is => '6 3.5 5.5');

same_prog('a predeclared lexical sub called by other code',
     'no warnings;
      my sub f;
      sub g { no types::infer; f(2.5) }
      sub f { my ($x) = @_; my $y = $x + 1; "$y" }
      my $s = 0; for my $i (1 .. 5) { $s = f($i) }
      print "$s ", g()',
     use => $use, is => '6 3.5');

same_prog('a predeclared lexical sub defined twice',
     'no warnings;
      my sub f;
      sub f { my ($x) = @_; $x + 1 }
      sub g { no types::infer; f(2.5) }
      sub f { my ($x) = @_; my $y = $x + 1; "$y" }
      my $s = 0; for my $i (1 .. 5) { $s = f($i) }
      print "$s ", g()',
     use => $use, is => '6 3.5');

same_prog('a predeclared lexical sub called before the pragma',
     'no warnings; no types::infer;
      my sub f;
      sub g { f(2.5) }
      use types::infer "subs";
      sub f { my ($x) = @_; my $y = $x + 1; "$y" }
      my $s = 0; for my $i (1 .. 5) { $s = f($i) }
      print "$s ", g()',
     use => 'no types::infer;', is => '6 3.5');

same_prog('a sub with FATAL warnings is not optimized again',
     'use warnings FATAL => "all";
      sub g { my ($i) = @_; my $k = $i * 2; h($k) + $k }
      sub h ($) { $_[0] + 1 }
      my $s = 0; for my $i (1 .. 5) { $s = g($i) }
      print $s',
     use => $use, is => '21');

same_prog('a sub with FATAL warnings in s///e is not optimized again',
     'sub g { my ($i) = @_; my $k = $i * 2; my $s = "a$k";
              $s =~ s/a(\d+)/do { use warnings FATAL => "all"; h($1) }/e; $s . $k }
      sub h ($) { $_[0] + 1 }
      my $s = 0; for my $i (1 .. 5) { $s = g($i) }
      print $s',
     use => $use, is => '1110');

same_prog('the signature of a sub optimized again',
     'my sub f { my ($x) = @_; $x * 2 }
      sub g ($o, $p) { my $s = 0; for my $i (1 .. 3) { my $v = f($i); $s += $v } $s }
      my $t = g([], {});
      for (1 .. 3) { my @junk = map { [$_, "x" x 40] } 1 .. 1000 }
      print $t, " ", prototype(\&g) // "undef"',
     use => $use, is => '12 ($o, $p)');

same_prog('the warnings of the optimizer once',
     'sub A { my ($i, $j) = @_; if ($i > 100) { exec "true"; my $z = 1 }
              my $k = $i + $j; my $m = $k * 2; $m }
      my $t = 0;
      for my $i (0 .. 9) { for my $j (0 .. 9) { $t = A($i, $j) } }
      print $t',
     use => $use, is => '36',
     trace => qr/^sub T\d+::A: args \{int\}, \{int\}, guarded$/m);

same_prog('a lexical sub as reference is not closed',
     'my sub sq { my ($x) = @_; $x * $x }
      my $r = \&sq;
      my $s = 0; for my $k (1 .. 10) { $s = sq($k) }
      print $s, " ", $r->("3"), " ", $r->(2.5)',
     use => $use, is => '100 9 6.25',
     trace => qr/^sub sq: args \{int\}, guarded$/m);

same_prog('a string eval sees the lexical subs',
     'my sub sq { my ($x) = @_; $x * $x }
      my $s = 0; for my $k (1 .. 10) { $s = sq($k) }
      no warnings "numeric"; print $s, " ", eval q{sq("ab")}',
     use => $use, is => '100 0',
     trace => qr/^sub sq$/m);

same_prog('a lexical sub as sort block',
     'my sub by { $a <=> $b }
      print join ",", sort by 3, 1, 2',
     use => $use, is => '1,2,3');

same_prog('a lexical sub called without parens',
     'my sub tw { my ($x) = @_; ($x // 0) * 2 }
      sub outer { &tw } print outer(4), tw(3)',
     use => $use, is => '86');

# ---- named subs: the arg guard ----

same_prog('named sub with an arg guard',
     'sub A { my ($i, $j) = @_; return 1.0 / (($i + $j) * ($i + $j + 1) / 2 + $i + 1) }
      my $t = 0.0;
      for my $i (0 .. 9) { for my $j (0 .. 9) { $t += A($i, $j) } }
      printf "%.10f", $t',
     use => $use, is => '5.1091126807',
     trace => qr/^sub T\d+::A: args \{int\}, \{int\}, guarded$/m,
     typed => { '$i' => 'int', '$j' => 'int' });

# The calls with other args by a reference are not seen at compile-time,
# the guard sees them.
same_prog('the guard runs the generic sub for other args',
     'no warnings;
      sub add { my ($x, $y) = @_; $x + $y }
      my $s = 0;
      for my $i (1 .. 5) { $s = add($i, 1) }
      my $r = \&add;
      my $u = "4"; my $v = 4.5; my $big = 9e18 + 0; my $s12 = 12; my $p = "$s12";
      print join " ", $s, $r->($u, 1), $r->($v, 1), $r->("x", 1),
          $r->(undef, 1), $r->(1), $r->(9223372036854775807, 1),
          $r->(-9223372036854775807, -1), $r->(2, 1.5), $r->($big, $big),
          $r->($s12, 1), $r->(" 12", 1), $r->(4294967296, 1), $r->(1, ~0),
          $r->(\1, 1) > 0 ? "ref" : "", $r->(1, "inf")',
     use => $use,
     trace => qr/^sub T\d+::add: args \{int\}, \{int\}, guarded$/m);

same_prog('the guard with warnings of the generic sub',
     'sub add { my ($x, $y) = @_; $x + $y }
      my $s = 0; for my $i (1 .. 5) { $s = add($i, 1) }
      my $r = \&add;
      print $s, $r->("3abc", 1), $r->(undef, 2)',
     use => $use, is => '642');

same_prog('the guard with a tied arg',
     'sub TIESCALAR { bless [] } sub FETCH { 41 }
      sub inc { my ($x) = @_; $x + 1 }
      my $s = 0; for my $i (1 .. 5) { $s = inc($i) }
      tie my $t, __PACKAGE__; my $r = \&inc;
      print $s, " ", $r->($t)',
     use => $use, is => '6 42',
     trace => qr/^sub T\d+::inc: args \{int\}, guarded$/m);

same_prog('the guard with a signature',
     'sub d ($x, $y) { $x - $y }
      my $s = 0; for my $i (1 .. 5) { $s += d($i, 1) }
      my $r = \&d;
      print $s, " ", $r->("7", 2), " ", $r->(0.5, 0)',
     use => $use, is => '10 5 0.5',
     trace => qr/^sub T\d+::d: args \{int\}, \{int\}, guarded$/m,
     typed => { '$x' => 'int', '$y' => 'int' });

same_prog('the guard with too few args of a signature',
     'sub d ($x, $y) { $x - $y }
      my $s = 0; for my $i (1 .. 5) { $s += d($i, 1) }
      my $r = \&d;
      eval { $r->(1) }; print $s, " ", $@ =~ /Not enough arguments/ ? "ok" : $@',
     use => $use, is => '10 ok');

same_prog('the guard with shift',
     'no warnings;
      sub m2 { my $x = shift; my $y = shift; $x * $y }
      my $s = 0; for my $i (1 .. 5) { $s = m2($i, $i) }
      my $r = \&m2;
      print $s, " ", $r->("3", 3), " ", $r->(1.5, 2), " ", $r->(3)',
     use => $use, is => '25 9 3 0',
     trace => qr/^sub T\d+::m2: args \{int\}, \{int\}, guarded$/m);

same_prog('a named sub redefined at run-time',
     'no warnings "redefine";
      sub one { my ($x) = @_; $x + 1 }
      my $s = 0; for my $i (1 .. 3) { $s += one($i) }
      *one = sub { "s" . $_[0] };
      print $s, " ", one(5)',
     use => $use, is => '9 s5');

same_prog('a named sub which changes its args',
     'sub inc { $_[0]++ }
      my $a = 1; for my $i (1 .. 3) { inc($a) }
      print $a',
     use => $use, is => '4', typed => { '$a' => '' });

same_prog('recursive named sub',
     'sub fib { my $n = shift; $n < 2 ? $n : fib($n - 1) + fib($n - 2) }
      print fib(20)',
     use => $use, is => '6765');

same_prog('named sub called with a list',
     'sub sum { my ($x, $y, $z) = @_; $x + $y + ($z // 0) }
      my @a = (1, 2); my $s = 0;
      for my $i (1 .. 3) { $s = sum($i, @a) + sum(@a) }
      print $s',
     use => $use, is => '9');

same_prog('named sub called from a string eval',
     'no warnings;
      sub add { my ($x, $y) = @_; $x + $y }
      my $s = 0; for my $i (1 .. 3) { $s = add($i, 1) }
      print $s, " ", eval q{add("a", 1)}',
     use => $use, is => '4 1');

same_prog('named sub with @_ besides the params',
     'sub f { my ($x) = @_; $x + @_ }
      my $s = 0; for my $i (1 .. 3) { $s = f($i, 2) }
      print $s',
     use => $use, is => '5');

same_prog('named sub with a native array',
     'sub fill { my ($n) = @_; my @a = (0) x 10; my $s = 0;
                 for my $i (0 .. $#a) { $a[$i] = $i * $n; $s += $a[$i] } $s }
      my $t = 0; for my $k (1 .. 3) { $t = fill($k) }
      print $t, " ", fill("2")',
     use => $use, is => '135 90');

{
    # code compiled later calls a guarded sub with other args: the
    # inferred types of its params are not checked
    my ($got, $trace) = run_prog(
        'package Subs::Later;
         sub tg ($x) { my $r = 0; for my $k (1 .. 2) { $r = $x < 2 } $r }
         my $s = 0; $s++ if tg(1); $s++ if tg(5); print $s', $use);
    is($got->[0], '1', 'later calls: run');
    like($trace, qr/^sub Subs::Later::tg: args \{int\}, guarded$/m,
         'later calls: guarded');
    my @warn;
    local $SIG{__WARN__} = sub { push @warn, $_[0] };
    my $v = eval q{ use warnings;
                    join ",", map { Subs::Later::tg($_) ? 1 : 0 }
                        "abc", 1.5, 7, undef };
    is($v, '1,1,0,1', 'later calls: values');
    is(scalar(grep /isn't numeric/, @warn), 1, 'later calls: numeric warning');
    # in each iteration
    is(scalar(grep /uninitialized/, @warn), 2, 'later calls: undef warning');
    is(scalar(@warn), 3, 'later calls: no type warnings') or diag(@warn);
}

# ---- the trace, deparse ----

{
    my ($got, $trace) = run_prog(
        'package Subs::Deparse; sub g { my ($x) = @_; $x * 2 } my $s = 0;
         for my $i (1 .. 3) { $s = g($i) } print $s', $use);
    is($got->[0], 6, 'deparse: run');
    like($trace, qr/^sub Subs::Deparse::g: args \{int\}, guarded$/m,
         'deparse: guarded');
    require B::Deparse;
    my $text = B::Deparse->new->coderef2text(\&Subs::Deparse::g);
    like($text, qr/\$x \* 2/, 'deparse of a guarded sub');
}

done_testing();
