#!/usr/bin/perl
# Check that perly.act, perly.h and perly.tab were regenerated from the
# current perly.y and regen_perly.pl: compare the SHA256 checksums they
# record with the actual ones. regen_perly.pl itself needs bison, so
# t/porting/regen.t skips it. Used by the pre-commit hooks.

use strict;
use warnings;
use Digest::SHA 'sha256_hex';

sub sha_of {
    my $file = shift;
    open my $fh, '<:raw', $file or die "Can't open $file: $!";
    local $/;
    return sha256_hex(<$fh>);
}

my %want = map { $_ => sha_of($_) } qw(perly.y regen_perly.pl);
my $fail = 0;
for my $out (qw(perly.act perly.h perly.tab)) {
    open my $fh, '<', $out or die "Can't open $out: $!";
    my %got;
    while (<$fh>) {
        $got{$2} = $1 if /^ \* ([0-9a-f]{64}) (perly\.y|regen_perly\.pl)$/;
    }
    for my $src (sort keys %want) {
        next if defined $got{$src} and $got{$src} eq $want{$src};
        print "$out is stale for $src, run: perl regen_perly.pl (bison 3.0-3.4)\n";
        $fail = 1;
    }
}
exit $fail;
