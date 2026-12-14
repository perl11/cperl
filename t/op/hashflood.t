#!./perl -w

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl("miniperl"); # needs too much time for make minitest
}
use strict;

use Config;

if (grep { $_ eq 'PERL_HASH_SWISS' } Config::bincompat_options()) {
    # SwissTable hashes have no collision chains, the probed groups
    # without an empty slot are counted, each as 4 collisions. The keys
    # of the seed files below collide in the low 8 bits, which are the
    # H2 control bits there, not the probe start. Create keys with the
    # same 10 probe start bits (H1 = (hash * 0x9E3779B1) ror 7) instead,
    # for any hash function. They fill the groups on their probe
    # sequence, so the lookup of the next one probes n/group full
    # groups, a group counts as group/4 collisions. Stop at the first
    # warning, every warning sleeps. See perlguts/SwissTable hashes.
    my $group = ($Config{archname} =~ /^(x86_64|amd64|x64)/i
                 && $Config{ptrsize} == 8
                 && $Config{ccflags} !~ /PERL_HASH_SWISS_SWAR/) ? 16 : 8;
    my $weight = $group / 4;
    my $n = int((128 + $weight) / $weight) * $group + 1;
    plan tests => 1;
    fresh_perl_like(<<"EOI" . <<'EOI', qr/SECURITY: Hash flood /,
my \$max = $n;
EOI
use Hash::Util qw(hash_value);
my %h;
my $n = 0;
for (my $i = 0; $n < $max; $i++) {
    my $k = "k$i";
    my $x = do { use integer; hash_value($k) * 0x9E3779B1 } & 0xffffffff;
    next if ((($x >> 7) | ($x << 25)) & 0x3ff) != 5;
    $h{$k}++;
    $n++;
}
print "no flood detected\n";
EOI
        { switches => ['-w'], stderr => 1 }, 'colliding swiss probe starts');
    exit;
}

my $hash_func = $Config{hash_func};
unless ($hash_func) {
  $hash_func = $] >= 5.017 ? 'ONE_AT_A_TIME_HARD' : 'ONE_AT_A_TIME_OLD';
  if ($Config{ccflags} =~ /-DPERL_HASH_FUNC_(.*) /) {
    $hash_func = $1;
  }
}
$hash_func =~ s/ONE_AT_A_TIME/OAAT/;
my $fn = "op/seed-".lc($hash_func)."-8-0.dat";
# The 3 Murmur variants are yet missing
skip_all "TODO Unknown hash_func $hash_func" unless -e $fn;

plan tests => 1;

sub runperl_wo_seed {
    die "does not take a hashref"
	if ref $_[0] and ref $_[0] eq 'HASH';
    my $runperl = &_create_runperl;
    $ENV{PERL_HASH_SEED} = "0";
    my $result = `$runperl`;
    $result =~ s/\n\n/\n/g if $^O eq 'VMS';
    return $result;
}
undef *runperl;
*runperl = \&runperl_wo_seed;

# create >128 collisions, should warn. (here 8 bits: 511 collisions)
# exits at 138, so should warn 2-4 times, depending on NODEFAULT_SHAREKEYS.
# collisions easily created with an external C file, using hv_func.h
# too lazy yet to create the murmur collisions, it's trivial.
my $a = { switches=>['-w'], stderr=>1 };
fresh_perl_like(<<'EOI', qr/SECURITY: Hash flood /, $a, 'collide unseeded hash');
use Config;
my $hash_func = $Config{hash_func};
unless ($hash_func) {
  $hash_func = $] >= 5.017 ? 'ONE_AT_A_TIME_HARD' : 'ONE_AT_A_TIME_OLD';
  if ($Config{ccflags} =~ /-DPERL_HASH_FUNC_(.*) /) {
    $hash_func = $1;
  }
}
$hash_func =~ s/ONE_AT_A_TIME/OAAT/;
my $fn = "op/seed-".lc($hash_func)."-8-0.dat";
open my $fh, "<", $fn or die "$fn $!";
my (%h, $i);
while (<$fh>) {
  chomp;
  my($l,$s,$hash) = m/^(\d) (.+)\t(0x[0-9a-f]+)/;
  if (length($s) == $l) {
    $h{$s}++;
  } else {
    my $diff = $l - length($s);
    $s .= "\000" for (0..$diff);
    $h{$s}++;
  }
  if ($i++ > 137) {
    print "ok\n" if $ENV{PERL_HASH_SEED} eq "0";
    exit;
  }
}
close $fh;
EOI
