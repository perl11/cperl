#!/usr/bin/perl
# Benchmark the hash tables of two or more perls, e.g. the chained and the
# SwissTable hashes (-Dusehashswiss) [cperl #378].
#
#   perl Porting/bench-hash.pl [-n 1000000] [-r 5] ./perl-chained ./perl-swiss
#
# Every case runs in a new process of each perl, the best of -r runs is
# reported, as markdown table. Use optimized non-DEBUGGING builds.
# Cases:
#   insert      store n new keys "key1" .. "keyN"
#   hit         fetch the n existing keys
#   miss        exists on n missing keys
#   delete      delete the n keys
#   iterate     each() and keys() over the n keys
#   wordcount   $count{lc $word}++ over the words of the pods, 4 times
#   rss         the max. RSS in MB of a process with a hash of n keys
#   startup     perl -e1, 50 times
use strict;
use warnings;
use Getopt::Long;
use Time::HiRes qw(time);
use File::Basename qw(dirname);
use Cwd qw(abs_path);

my $n = 1_000_000;
my $runs = 5;
GetOptions('n=i' => \$n, 'r|runs=i' => \$runs)
  && @ARGV or die "usage: $0 [-n keys] [-r runs] perl...\n";
my @perls = @ARGV;
my $podglob = dirname(abs_path($0)) . '/../pod/*.pod';

my $setup = <<'EOS';
use strict; use Time::HiRes qw(time);
my $n = shift; my $case = shift;
my @k = map { "key$_" } 1 .. $n;
my %h;
sub rss { open my $f, '<', '/proc/self/status' or return 0;
          while (<$f>) { return $1 / 1024 if /^VmHWM:\s+(\d+)/ } 0 }
my $t;
EOS

my %case = (
    insert  => '$t = time; $h{$_} = 1 for @k; print time - $t',
    hit     => '$h{$_} = 1 for @k; my $s = 0;
                $t = time; $s += $h{$_} for @k; print time - $t',
    miss    => '$h{$_} = 1 for @k; my @m = map { "miss$_" } 1 .. $n; my $s = 0;
                $t = time; exists $h{$_} and $s++ for @m; print time - $t',
    delete  => '$h{$_} = 1 for @k;
                $t = time; delete $h{$_} for @k; print time - $t',
    iterate => '$h{$_} = 1 for @k; my $c = 0;
                $t = time; while (my ($k, $v) = each %h) { $c++ }
                $c += () = keys %h; print time - $t',
    wordcount => 'my @w; for my $f (glob $ENV{BENCH_PODS}) { open my $fh, "<", $f or next;
                  local $/; push @w, split /\W+/, <$fh> } @w = (@w) x 4;
                $t = time; $h{lc $_}++ for @w; print time - $t',
    rss     => 'my $r0 = rss(); $h{$_} = $_ for 1 .. $n; @k = ();
                print rss() - $r0',
);
my @cases = qw(insert hit miss delete iterate wordcount rss startup);

$ENV{BENCH_PODS} = $podglob;
my %res;
for my $perl (@perls) {
    for my $case (@cases) {
        my @r;
        for (1 .. $runs) {
            if ($case eq 'startup') {
                my $t = time;
                system($perl, '-e1') for 1 .. 50;
                push @r, time - $t;
            }
            else {
                my $out = `$perl -e '$setup $case{$case}' $n $case`;
                die "$perl $case failed\n" if $? or $out eq '';
                push @r, $out;
            }
        }
        @r = sort { $a <=> $b } @r;
        $res{$perl}{$case} = $r[0];
    }
}

my %unit = (rss => 'MB', startup => 's / 50');
print "| case | ", join(" | ", @perls), " | change |\n";
print "|---", "|---:" x (@perls + 1), "|\n";
for my $case (@cases) {
    my @v = map { $res{$_}{$case} } @perls;
    my $base = $v[0];
    my $fmt = $case eq 'rss' ? "%.1f" : "%.3f";
    printf "| %s (%s) | %s | %s |\n", $case, $unit{$case} || 's',
      join(" | ", map { sprintf $fmt, $_ } @v),
      $base ? sprintf("%+.1f%%", ($v[-1] - $base) / $base * 100) : '-';
}
printf "\nn = %d keys, best of %d runs, wordcount: %s x4\n", $n, $runs, $podglob;
