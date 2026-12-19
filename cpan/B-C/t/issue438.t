#! /usr/bin/env perl
# cperl #438: ByteLoader did not run programs with lexicals since 5.22:
# the pads, the op_aux items, the op tree, the stashes and the classes.
use strict;
use Config;
my @plan;
BEGIN {
  if ($ENV{PERL_CORE}) {
    unshift @INC, ('t', '../../lib');
  } else {
    unshift @INC, 't', "blib/arch", "blib/lib";
  }
  require TestBC;
  require B::C::Config;
  if ($] > 5.021006 and !$B::C::Config::have_byteloader) {
    @plan = (skip_all => 'perl5.22 broke ByteLoader');
  } else {
    @plan = (tests => 20);
  }
}
use Test::More @plan;

my $CPERL = $Config{usecperl};
my @tests = (
  [ 'my $x = 1; our $g = 2; { local $g = 3; print $x, $g } print "$g\n";',
    '^132$', 'my, our and local' ],
  [ 'my %h = (a => [1, {b => 2}]); my ($k, $i) = ("a", 1); our @g = (5);'
    .' print "<$h{$k}[$i]{b}><$g[0]>\n";',
    '^<2><5>$', 'multideref and multiconcat' ],
  [ 'use feature "state"; sub cnt { state $n = 0; ++$n } cnt(); cnt(); print cnt(), "\n";',
    '^3$', 'state' ],
  [ 'sub mk { my $n = shift; sub { $n++ } } my $c = mk(5); $c->(); my $d = mk(9);'
    .' print $c->(), $d->(), "\n";',
    '^69$', 'closures' ],
  [ 'my @s; for my $i (1..3) { push @s, sub { $i * 2 } } undef $s[0];'
    .' print join(",", map { $_ ? $_->() : "-" } @s), "\n";',
    '^-,4,6$', 'anon subs in a loop, freed closure' ],
  [ 'my $o = 1; sub fib { my $n = shift; $n < 2 ? $n : fib($n-1) + fib($n-2) }'
    .' print fib(12) + $o, "\n";',
    '^145$', 'recursion' ],
  [ 'use feature "signatures"; no warnings; my $d = 2;'
    .' sub f ($a, $b = $d, @r) { $a + $b + @r } print f(1), f(1, 3, 5), "\n";',
    '^35$', 'signatures' ],
  [ 'my $x = 40; sub f { my $y = 2; eval q{$x + $y} } print f(), "\n";',
    '^42$', 'string eval' ],
  [ 'my @r; OUTER: for my $i (1..3) { for my $j (1..3) { next OUTER if $j == 2;'
    .' push @r, "$i$j" } } my $j = 0; $j++ while $j < 4; print "@r $j\n";',
    '^11 21 31 4$', 'loops' ],
  [ 'my @w = split / /, "a b c"; my $s = "hello"; (my $t = $s) =~ s/l/L/g;'
    .' print scalar(@w), " $t\n";',
    '^3 heLLo$', 'split and subst' ],
  [ '"k=v" =~ /(?<k>\w)=(?<v>\w)/; print "$+{k}$+{v}\n";',
    '^kv$', 'named captures' ],
  [ 'package Pa; sub new { bless { n => $_[1] }, $_[0] } sub hi { "A" . $_[0]{n} }'
    .' package Pb; our @ISA = ("Pa"); sub hi { my $s = shift; "B" . $s->SUPER::hi() }'
    .' package main; print Pb->new(5)->hi, "\n";',
    '^BA5$', 'packages' ],
  [ 'use feature "lexical_subs"; no warnings; my sub sq { $_[0] ** 2 } print sq(4), "\n";',
    '^16$', 'lexical subs' ],
  [ 'sub by_num { $a <=> $b } my @s = sort by_num 10, 2, 33;'
    .' my @r = sort { $b cmp $a } qw(b a c); print "@s @r\n";',
    '^2 10 33 c b a$', 'sort' ],
  [ 'use warnings; my %h; local $SIG{__WARN__} = sub { print $_[0] =~ /uninitialized value \$h\{"x"\}/'
    .' ? "ok\n" : "nok $_[0]" }; my $t = $h{x} + 1;',
    '^ok$', 'uninitialized warning with the variable name' ],
);
# cperl only
my @cperl = (
  [ 'my int $i = 5; my str $s = "x"; my num $n = 1.5; $i += 2; print "$i$s$n\n";',
    '^7x1.5$', 'typed lexicals' ],
  [ 'sub add (int $a, int $b) :int { $a + $b } print add(2, 3), "\n";',
    '^5$', 'typed signature' ],
  [ 'class Pt { has $x = 1; has $y = 2; method sum { $x + $y } }'
    .' my $p = Pt->new; print $p->sum, "\n";',
    '^3$', 'class' ],
  [ 'role R { method hi { "hi" } } class C does R { has $n = 2; method n { $n } }'
    .' my $c = C->new; print $c->hi, $c->n, "\n";',
    '^hi2$', 'role' ],
  [ 'my int @a = (1, 2, 3); my int $s = 0; for my int $x (@a) { $s += $x } print "$s\n";',
    '^6$', 'native array' ],
);

my $i = 1;
plctest($i++, $_->[1], 'bcode438', $_->[0], "#438 $_->[2]") for @tests;
SKIP: {
  skip "no cperl", scalar @cperl unless $CPERL;
  for (@cperl) {
    SKIP: {
      # cperl before 5.32 composes the role method wrongly, also uncompiled
      if ($_->[2] eq 'role' and $] < 5.032) {
        $i++;
        skip "role methods broken before cperl 5.32", 1;
      }
      plctest($i++, $_->[1], 'bcode438', $_->[0], "#438 $_->[2]");
    }
  }
}
