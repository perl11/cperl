#!./perl
# Benchmarks perl, perl -j, and perl -j with the inlined pp functions.
# Usage, from the build directory:
#   ./perl -Ilib ext/jit/bench.pl [--bbv|--all] [--cold] [runs] [name...]
# --all: without jit, the new jit (bbv, the default) and the old jit
# (LLVM, needs -Dusellvmjit), as the CI job "bench jit".
# --bbv: perl, perl -jb (the bbv jit, see jit::bbv) without and with
# the native ops of types::infer, its default.
# Warm, the default: each run calls the benchmark once to warm up the
# jit, then times 7 more calls in the same process. Prints the median
# cpu time of a warm call in milliseconds, and the warm-up, the first
# call minus a warm call, which is mostly the compile time.
# --cold: times whole processes, start-up and compile time included,
# in seconds.
# The runs of the modes are interleaved, to spread the noise. The tables
# are markdown.
use strict;
use warnings;
use File::Temp qw(tempfile);

my $bbv = @ARGV && $ARGV[0] eq '--bbv' ? shift : 0;
my $all = @ARGV && $ARGV[0] eq '--all' ? shift : 0;
my $cold = @ARGV && $ARGV[0] eq '--cold' ? shift : 0;
my $runs = @ARGV && $ARGV[0] =~ /^\d+$/ ? shift : ($cold ? 5 : 3);
my $calls = 7;

# name => [setup, body of sub bench, which returns the result]
my %bench = (
    fib    => [ 'sub fib { my $n = shift; $n < 2 ? $n : fib($n-1) + fib($n-2) }',
                'fib(25)' ],
    loop   => [ '', 'my $s = 0; for my $i (1..3_000_000) { $s += $i * 2; $s %= 1000003 } $s' ],
    concat => [ '', 'my $s = ""; for my $i (1..2_000_000) { $s .= "x"; $s = "" if length($s) > 100 }
                     length $s' ],
    hash   => [ '', 'my %h; $h{$_ % 1000}++ for 1..2_000_000; scalar keys %h' ],
    regex  => [ '', 'my $n = 0; for my $i (1..1_000_000) { $n++ if "abc$i" =~ /c(\d+)5$/ } $n' ],
    sort   => [ 'srand 1; our @A = map { int rand 1e6 } 1..100_000;',
                'my @s = sort { $a % 1000 <=> $b % 1000 or $a <=> $b } @A; $s[-1]' ],
    method => [ 'package P; sub new { bless {v => 1}, shift } sub v { $_[0]{v} }
                 package main; our $O = P->new;',
                'my $s = 0; $s += $O->v for 1..1_000_000; $s' ],
    # integer code, where types::infer selects native ops
    intloop => [ '', 'my $s = 0; my $i = 0; while ($i < 3_000_000) { $s = ($s + $i * 3) % 65521; $i++ } $s' ],
    sieve  => [ '', 'my @p = (1) x 200_001; my $n = 0;
                     for my $i (2 .. 200_000) { next unless $p[$i]; $n++;
                       for (my $j = $i * $i; $j <= 200_000; $j += $i) { $p[$j] = 0 } } $n' ],
    collatz => [ '', 'my $max = 0; for my $k (1 .. 100_000) { my $n = $k; my $c = 0;
                       while ($n != 1) { $n = $n % 2 ? 3 * $n + 1 : $n >> 1; $c++ }
                       $max = $c if $c > $max } $max' ],
    nbody  => [ '', 'my ($x, $v) = (1.0, 0.0); for my $i (1 .. 2_000_000) { my $a = -$x * 0.001;
                       $v += $a; $x += $v * 0.001 } sprintf "%.6f", $x' ],
);
my @modes = (
    [ 'perl',                ['-j0'], {} ],
    [ 'perl -j',             ['-j'], { PERL_JIT => 'llvm' } ],
    [ 'PERL_JIT_INLINE=1',   ['-j'], { PERL_JIT => 'llvm', PERL_JIT_INLINE => 1 } ],
    [ 'PERL_JIT_INLINE=400', ['-j'], { PERL_JIT => 'llvm', PERL_JIT_INLINE => 400 } ],
);
@modes = (
    [ 'perl',                  ['-j0'], {} ],
    [ 'PERL_JIT_INFER=0 -jb',  ['-jb'], { PERL_JIT_INFER => 0 } ],
    [ 'perl -jb',              ['-jb'], { PERL_JIT_INFER => 3 } ],
) if $bbv;
@modes = (
    [ 'no jit',           ['-j0'], {} ],
    [ 'new jit (bbv)',    ['-jb'], {} ],
    [ 'old jit (LLVM)',   ['-j'],  { PERL_JIT => 'llvm' } ],
) if $all;
my @names = @ARGV ? @ARGV : sort keys %bench;
push @names, 'startup' if $cold and !@ARGV;
$bench{startup} = [ '', '1' ];

sub median { my @s = sort { $a <=> $b } @_; $s[$#s / 2] }

sub program {
    my ($setup, $body) = @{$bench{+shift}};
    return "$setup\nprint do { $body }, qq(\\n);\n" if $cold;
    return <<"EOP";
use Time::HiRes qw(clock_gettime CLOCK_PROCESS_CPUTIME_ID);
$setup
sub bench { $body }
my \$t = clock_gettime(CLOCK_PROCESS_CPUTIME_ID);
my \$r = bench();
my \$first = clock_gettime(CLOCK_PROCESS_CPUTIME_ID) - \$t;
my \@t;
for (1 .. $calls) {
    \$t = clock_gettime(CLOCK_PROCESS_CPUTIME_ID);
    bench();
    push \@t, clock_gettime(CLOCK_PROCESS_CPUTIME_ID) - \$t;
}
\@t = sort { \$a <=> \$b } \@t;
print "\$r \$first \$t[\$#t / 2]\\n";
EOP
}

my (%warm, %warmup);
my @rows;
for my $name (@names) {
    my ($fh, $file) = tempfile(UNLINK => 1);
    print $fh program($name);
    close $fh;
    my (%t, %first, $expect);
    for (1 .. $runs) {
        for my $m (@modes) {
            my ($label, $sw, $env) = @$m;
            local @ENV{keys %$env} = values %$env;
            my @t0 = times;
            my $out = `$^X -Ilib @$sw $file`;
            my @t1 = times;
            die "$label $name failed\n" if $?;
            my ($r, $first, $warm) = split ' ', $out;
            $expect //= $r;
            die "$label $name: $r ne $expect\n" if $r ne $expect;
            if ($cold) {
                push @{$t{$label}}, $t1[2] - $t0[2] + $t1[3] - $t0[3];
            } else {
                push @{$t{$label}}, $warm * 1000;
                push @{$first{$label}}, ($first - $warm) * 1000;
            }
        }
    }
    push @rows, [ $name,
                  map { sprintf $cold ? "%.2f" : "%.0f", median(@{$t{$_->[0]}}) }
                  @modes ];
    $warmup{$name} = [ map { sprintf "%.0f", median(@{$first{$_->[0]}}) }
                       @modes[1 .. $#modes] ] unless $cold;
}

my @head = map { $_->[0] } @modes;
print $cold ? "Cold, seconds per process:\n\n" : "Warm, ms per call:\n\n";
print '| ', join(' | ', 'benchmark', @head), " |\n";
print '|', join('|', ('---') x (@head + 1)), "|\n";
print '| ', join(' | ', @$_), " |\n" for @rows;
exit if $cold;
print "\nWarm-up, ms of the first call more than a warm call:\n\n";
print '| ', join(' | ', 'benchmark', @head[1 .. $#head]), " |\n";
print '|', join('|', ('---') x @head), "|\n";
print '| ', join(' | ', $_, @{$warmup{$_}}), " |\n" for @names;
