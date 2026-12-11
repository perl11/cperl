#!./perl
# Benchmarks perl, perl -j, and perl -j with the inlined pp functions.
# Usage, from the build directory:
#   ./perl -Ilib ext/jit/bench.pl [runs] [name...]
# Prints the median user+system time of the runs in seconds, start-up and
# compile time included, as markdown table. The runs of the modes are
# interleaved, to spread the noise.
use strict;
use warnings;

my %bench = (
    fib    => 'sub fib { my $n = shift; $n < 2 ? $n : fib($n-1) + fib($n-2) }
               print fib(30)',
    loop   => 'my $s = 0; for my $i (1..20_000_000) { $s += $i * 2; $s %= 1000003 }
               print $s',
    concat => 'my $s = ""; for my $i (1..10_000_000) { $s .= "x"; $s = "" if length($s) > 100 }
               print length $s',
    hash   => 'my %h; $h{$_ % 1000}++ for 1..10_000_000; print scalar keys %h',
    regex  => 'my $n = 0; for my $i (1..5_000_000) { $n++ if "abc$i" =~ /c(\d+)5$/ }
               print $n',
    sort   => 'srand 1; my @a = map { int rand 1e6 } 1..500_000;
               my @s = sort { $a % 1000 <=> $b % 1000 or $a <=> $b } @a; print $s[-1]',
    method => 'package P; sub new { bless {v => 1}, shift } sub v { $_[0]{v} }
               package main; my $o = P->new; my $s = 0; $s += $o->v for 1..5_000_000;
               print $s',
    startup => 'print 1',
);
my @modes = (
    [ 'perl',               [],     {} ],
    [ 'perl -j',            ['-j'], {} ],
    [ 'PERL_JIT_INLINE=1',  ['-j'], { PERL_JIT_INLINE => 1 } ],
);
my $runs = @ARGV && $ARGV[0] =~ /^\d+$/ ? shift : 5;
my @names = @ARGV ? @ARGV : sort keys %bench;

print '| ', join(' | ', 'benchmark', map { $_->[0] } @modes), " |\n";
print '|', join('|', ('---') x (@modes + 1)), "|\n";
for my $name (@names) {
    my (%t, $expect);
    for (1 .. $runs) {
        for my $m (@modes) {
            my ($label, $sw, $env) = @$m;
            local @ENV{keys %$env} = values %$env;
            my @t0 = times;
            my $out = `$^X -Ilib @$sw -e '$bench{$name}'`;
            my @t1 = times;
            die "$label $name failed\n" if $?;
            $expect //= $out;
            die "$label $name: $out ne $expect\n" if $out ne $expect;
            push @{$t{$label}}, $t1[2] - $t0[2] + $t1[3] - $t0[3];
        }
    }
    my @med = map {
        my @s = sort { $a <=> $b } @{$t{$_->[0]}};
        sprintf "%.2f", $s[$#s / 2];
    } @modes;
    print '| ', join(' | ', $name, @med), " |\n";
}
