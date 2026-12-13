#!./perl

# B::Deparse with the cperl specific optrees, which run here, unlike
# lib/B/Deparse.t.

BEGIN {
    require Config;
    if (($Config::Config{extensions} !~ /\bB\b/) ){
        print "1..0 # Skip -- Perl configured without B module\n";
        exit 0;
    }
}

use strict;
use warnings;
use Test::More;
use B::Deparse;

my $deparse = B::Deparse->new;

# [cperl #408] the iter, iter_ary and iter_lazyiv LOGOPs have the
# OP_AND of the loop inlined: leaveloop(enteriter, iter(null, lineseq)).
# Each sub is deparsed, compiled again and must return the same.
my @foreach = (
  'my $ok = 1; for my $i (values %{$_[0]}) { ($ok = 0, last) unless $i } $ok',
  'my $s = 0; for my $i (@{$_[1]}) { $s += $i } $s',
  'my $s = ""; for my $i (reverse @{$_[1]}) { $s .= $i } continue { $s .= "," } $s',
  'my $s = 0; for my $i (1 .. 4) { $s += $i } $s',
  'my $s = 0; for my $i (1 .. $_[2]) { $s += $i } $s',
  'my $s = 0; $s += $_ for @{$_[1]}; $s',
  'my $s = 0; foreach (1, 2) { $s += $_ } $s',
  'our $x; my $s = 0; foreach $x (2, 3) { $s += $x } $s',
);
plan tests => 2 * @foreach;

my @args = ({ a => 1, b => 2 }, [ 1, 2, 3 ], 5);
for my $code (@foreach) {
    my $sub = eval "sub { $code }" or die "$@ in $code";
    my $text = eval { $deparse->coderef2text($sub) };
    like $text, qr/\bforeach\b/, "deparse $code"
      or diag $@;
    my $again = defined $text ? eval "sub $text" : undef;
    is $again && $again->(@args), $sub->(@args), "round trip $code"
      or diag $@, $text;
}
