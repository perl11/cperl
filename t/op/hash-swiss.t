#!./perl

# The SwissTable hashes, built with -DPERL_HASH_SWISS [cperl #378].
# See perlguts/SwissTable hashes.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl("needs Hash::Util");
}
use strict;
use warnings;
use Config;
BEGIN {
    skip_all("needs -DPERL_HASH_SWISS")
      unless grep { $_ eq 'PERL_HASH_SWISS' } Config::bincompat_options();
}
use Hash::Util qw(num_buckets used_buckets bucket_info bucket_array
                  hash_value lock_keys unlock_keys lock_hash unlock_hash
                  legal_keys hidden_keys);

my $INLINE = grep { $_ eq 'PERL_HASH_SWISS_INLINE' } Config::bincompat_options();
my $KEYMAX = $Config{ptrsize}; # the longest inline key
plan tests => 70 + 34;

# the max. load is 7/8 of the slots, at least 8 slots
sub expected_buckets {
    my $n = shift;
    my $b = 8;
    $b *= 2 while $n > $b - $b / 8;
    $b
}
# the probe start H1 and the control bits H2 of a key
sub h1 {
    my $x = do { use integer; hash_value($_[0]) * 0x9E3779B1 } & 0xffffffff;
    (($x >> 7) | ($x << 25)) & 0xffffffff
}
sub h2 { hash_value($_[0]) >> 25 }

my $flood;
$SIG{__WARN__} = sub { $flood++ if $_[0] =~ /Hash flood/; print STDERR $_[0] };

note(($Config{ptrsize} == 4 || $Config{archname} !~ /^(x86_64|amd64|x64)/i
      || $Config{ccflags} =~ /PERL_HASH_SWISS_SWAR/)
     ? "8-byte SWAR control groups" : "16-byte SSE2 control groups");

# resize at the max. load
{
    my %h;
    is(num_buckets(%h), 8, 'empty hash has 8 slots');
    my $bad = 0;
    for my $n (1 .. 1000) {
        $h{"k$n"} = $n;
        if (num_buckets(%h) != expected_buckets($n)) {
            diag("$n keys: ".num_buckets(%h)." slots, expected "
                 .expected_buckets($n));
            $bad++;
            last;
        }
    }
    is($bad, 0, 'grows at 7/8 of the slots');
    is(num_buckets(%h), 2048, '1000 keys in 2048 slots');
    is(used_buckets(%h), 1000, 'every key uses its own slot');
    my ($keys, $buckets, $used, @len) = bucket_info(\%h);
    is($keys, 1000, 'bucket_info keys');
    is($buckets, 2048, 'bucket_info slots');
    is($used, 1000, 'bucket_info used slots');
    is(scalar @len, 2, 'only chains of length 0 or 1');
    is($len[1], 1000, 'used slots');
    is($len[0], 1048, 'empty slots');

    my %p;
    keys(%p) = 1000;
    is(num_buckets(%p), 1024, 'keys(%h) = 1000 allocates 1024 slots');
    $p{$_} = $_ for 1 .. 896;
    is(num_buckets(%p), 1024, '896 keys fit into 1024 slots');
    $p{$_} = $_ for 897 .. 1000;
    is(num_buckets(%p), 2048, '1000 keys need 2048 slots');
    keys(%p) = 1024;
    is(num_buckets(%p), 2048, 'presizing never shrinks');
}

# inserts, deletes and the reuse of tombstones
{
    my %h;
    for my $i (1 .. 10000) {
        $h{"x$i"} = $i;
        delete $h{"x$i"};
    }
    is(num_buckets(%h), 8, 'insert/delete cycles reuse the slots');
    is(scalar keys %h, 0, 'and leave no keys');

    %h = map { ("p$_" => $_) } 1 .. 90;
    my $b = num_buckets(%h);
    is($b, 128, '90 keys in 128 slots');
    for my $i (1 .. 20000) {
        $h{"t$i"} = $i;
        delete $h{"t$i"};
    }
    is(num_buckets(%h), $b, 'tombstones are reused or purged, no growth');
    is(scalar keys %h, 90, 'all keys still there');
    is(scalar(grep { $h{"p$_"} != $_ } 1 .. 90), 0, 'with their values');

    # delete every second key, then re-insert
    %h = map { ($_ => $_) } 1 .. 5000;
    delete $h{$_} for grep { $_ % 2 } 1 .. 5000;
    is(scalar keys %h, 2500, 'deleted half');
    is(scalar(grep { exists $h{$_} } grep { $_ % 2 } 1 .. 5000), 0,
       'deleted keys do not exist');
    is(scalar(grep { $h{$_} != $_ } grep { !($_ % 2) } 1 .. 5000), 0,
       'remaining keys are found');
    $h{$_} = -$_ for 1 .. 5000;
    is(scalar keys %h, 5000, 're-inserted');
    is(scalar(grep { $h{$_} != -$_ } 1 .. 5000), 0, 'with the new values');
    is(num_buckets(%h), 8192, 'in the same slots');
}

# a full small table: lookups of missing keys must stop
{
    my %h = map { ($_ => 1) } 'a' .. 'g';
    is(num_buckets(%h), 8, '7 keys in 8 slots');
    is(scalar(grep { exists $h{$_} } 'h' .. 'z'), 0, 'missing keys');
    delete $h{$_} for 'a' .. 'f';
    $h{$_} = 2 for 'h' .. 'm';
    is(num_buckets(%h), 8, 'still 8 slots');
    is(join('', sort keys %h), 'ghijklm', 'keys');
}

# delete during each
{
    use hashiter;
    my %h = map { ($_ => 1) } 1 .. 1000;
    my %seen;
    while (my ($k) = each %h) {
        $seen{$k}++;
        delete $h{$k};
    }
    is(scalar keys %seen, 1000, 'each visits all keys when deleting the current');
    is(scalar(grep { $_ != 1 } values %seen), 0, 'once');
    is(scalar keys %h, 0, 'all deleted');

    %h = map { ($_ => 1) } 1 .. 1000;
    %seen = ();
    while (my ($k) = each %h) {
        $seen{$k}++;
        delete $h{$k ^ 1};     # the partner of the pair
    }
    is(scalar(grep { $_ != 1 } values %seen), 0,
       'each visits the keys once when deleting others');
    is(scalar(grep { exists $seen{$_} && exists $seen{$_ ^ 1} } keys %seen), 0,
       'and never a deleted one');
    is(scalar keys %seen, 501, 'one of each pair');
}

# restricted hashes and placeholders
{
    my %h = (a => 1, b => 2, c => 3);
    lock_keys(%h);
    delete $h{a};
    ok(!exists $h{a}, 'deleted key in a restricted hash');
    is(scalar keys %h, 2, 'keys without the placeholder');
    is(join(',', sort(legal_keys(%h))), 'a,b,c', 'legal_keys');
    is(join(',', hidden_keys(%h)), 'a', 'hidden_keys');
    eval { $h{d} = 4 };
    like($@, qr/disallowed key 'd'/, 'new key not allowed');
    $h{a} = 5;
    is($h{a}, 5, 'store into the placeholder');
    delete $h{$_} for qw(a b c);
    is(scalar keys %h, 0, 'all deleted');
    is(scalar(() = hidden_keys(%h)), 3, 'all placeholders');
    is(used_buckets(%h), 3, 'placeholders keep their slots');
    unlock_keys(%h);
    $h{"n$_"} = $_ for 1 .. 20;
    is(scalar keys %h, 20, 'unlocked, new keys');
    ok(!exists $h{a}, 'placeholder does not exist');
    is(used_buckets(%h), 20, 'the placeholders were cleared on growth');

    my %r = map { ($_ => $_) } 1 .. 100;
    lock_keys(%r);
    %r = ();
    is(scalar keys %r, 0, 'cleared restricted hash');
    is(scalar(() = legal_keys(%r)), 100, 'keeps the legal keys');
    $r{$_} = $_ for 1 .. 100;
    is(scalar keys %r, 100, 'and stores into them');
}

# iteration walks the slots in order, the order depends on the hash seed
{
    my %h = map { ($_ => 1) } 1 .. 50;
    my @slots = map { ref $_ ? @$_ : () } @{ bucket_array(\%h) };
    is("@slots", join(' ', keys %h), 'keys are in slot order');

    my $prog = 'my %h = map { ($_ => 1) } 1 .. 50; print join(q(,), keys %h)';
    local $ENV{PERL_HASH_SEED} = 1;
    my $o1 = runperl(prog => $prog);
    my $o1b = runperl(prog => $prog);
    $ENV{PERL_HASH_SEED} = 2;
    my $o2 = runperl(prog => $prog);
    is($o1, $o1b, 'same order with the same seed');
    isnt($o1, $o2, 'other order with another seed');

    my %p;
    keys(%p) = 4000;
    $p{$_} = 1 for 1 .. 50;
    isnt(join(',', keys %p), join(',', keys %h),
         'other order with another table size');
}

# PL_strtab refcounts: shared keys are freed
{
    my ($k0) = bucket_info(undef);
    {
        my %h;
        $h{"strtab_test_$_"} = 1 for 1 .. 5000;
        my %g = %h;
        delete $g{"strtab_test_$_"} for 1 .. 2500;
        my ($k1) = bucket_info(undef);
        cmp_ok($k1 - $k0, '>=', 5000, 'keys are shared in PL_strtab');
    }
    my ($k2) = bucket_info(undef);
    cmp_ok(abs($k2 - $k0), '<', 10, 'shared keys freed from PL_strtab');
  SKIP: {
        skip "no XS::APItest", 1
          unless eval { require XS::APItest; XS::APItest->can('sv_count') };
        my ($sv0, $sv1);
        for my $i (1 .. 5) {
            my %h;
            $h{$_} = $_ for 1 .. 300;
            delete $h{$_} for 1 .. 150;
            my %g = %h;
            undef %h;
            $sv1 = XS::APItest::sv_count();
            $sv0 = $sv1 if $i == 1;
        }
        is($sv1 - $sv0, 0, 'no SV leaks');
    }
}

# many keys with the same H2 control bits, or the same probe start
{
    my (@k2, @k1);
    for (my $i = 0; @k2 < 1000; $i++) {
        push @k2, "h$i" if h2("h$i") == 42;
    }
    for (my $i = 0; @k1 < 150; $i++) {
        push @k1, "s$i" if (h1("s$i") & 0xff) == 7;
    }
    my %h;
    $h{$_} = $_ for @k2, @k1;
    is(scalar keys %h, 1150, 'keys with colliding H2 and H1');
    is(scalar(grep { $h{$_} ne $_ } @k2, @k1), 0, 'are found');
    delete $h{$_} for @k2[0 .. 499], @k1[0 .. 74];
    is(scalar keys %h, 575, 'half deleted');
    is(scalar(grep { exists $h{$_} } @k2[0 .. 499], @k1[0 .. 74]), 0,
       'deleted keys are gone');
    is(scalar(grep { $h{$_} ne $_ } @k2[500 .. 999], @k1[75 .. 149]), 0,
       'remaining keys are found');
    ok(!$flood, 'no hash flood warning');
}

# a large hash
{
    my $n = 1_000_000;
    my %h;
    $h{$_} = $_ for 1 .. $n;
    is(scalar keys %h, $n, '1e6 keys');
    is(num_buckets(%h), expected_buckets($n), 'in 2**21 slots');
    my $bad = 0;
    for my $i (1 .. $n) { $bad++ if $h{$i} != $i }
    is($bad, 0, 'all found');
    delete $h{$_} for grep { $_ % 2 } 1 .. $n;
    is(scalar keys %h, $n / 2, 'half deleted');
    $bad = 0;
    for (my $i = 1; $i <= $n; $i += 2) { $bad++ if exists $h{$i} }
    for (my $i = 2; $i <= $n; $i += 2) { $bad++ unless $h{$i} == $i }
    is($bad, 0, 'consistent after deleting');
}

# Inline slots, -DPERL_HASH_SWISS_INLINE: short keys in the slot, long
# keys as HEK. Also valid for the HE slots.
note($INLINE ? "inline slots, keys up to $KEYMAX bytes inline" : "HE slots");
{
    # around the short/long key boundary, 7/8/9 bytes on 64-bit
    my @keys = map { 'k' x $_ } 0 .. 2 * $KEYMAX + 1;
    push @keys, map { "\0" x $_ } 1 .. $KEYMAX + 1;   # zero bytes are no padding
    push @keys, map { substr("abcdefghijklmnopq", 0, $_) . "\0" } 1 .. $KEYMAX;
    my %h;
    $h{$_} = length($_) . "|$_" for @keys;
    is(scalar keys %h, scalar @keys, 'short and long keys around the boundary');
    is(scalar(grep { $h{$_} ne length($_) . "|$_" } @keys), 0, 'are found');
    is(join(',', map { length } sort keys %h),
       join(',', map { length } sort @keys), 'keys returns them');
    my %e; my $n = 0;
    while (my ($k, $v) = each %h) { $n++; $e{$k} = $v }
    is($n, scalar @keys, 'each');
    is(scalar(grep { $e{$_} ne $h{$_} } @keys), 0, 'with the values');
    ok(!exists $h{'k' x ($KEYMAX - 1) . 'x'}, 'same length, other key');
    ok(!exists $h{"\0" x ($KEYMAX + 2)}, 'longer zero key');
    delete $h{$_} for grep { length($_) & 1 } @keys;
    is(scalar(grep { exists $h{$_} } grep { length($_) & 1 } @keys), 0,
       'deleted odd lengths');
    is(scalar(grep { !exists $h{$_} } grep { !(length($_) & 1) } @keys), 0,
       'kept even lengths');
    my %c = %h;
    is(join(',', sort keys %c), join(',', sort keys %h), 'copy');
}
{
    # UTF-8 keys: short and long, and downgradable ones (WASUTF8)
    my @u = ("\x{100}", "\x{100}" x ($KEYMAX / 2), "\x{100}" x ($KEYMAX / 2 + 1),
             "\x{263a}" x 3, "\x{263a}" x 4);
    my @w = map { my $k = "\xe9" x $_; utf8::upgrade($k); $k } 1 .. $KEYMAX + 1;
    my %h;
    $h{$_} = $_ for @u, @w;
    is(scalar keys %h, @u + @w, 'utf8 keys');
    is(scalar(grep { !defined $h{$_} || $h{$_} ne $_ } @u, @w), 0, 'found');
    is(scalar(grep { !exists $h{"\xe9" x $_} } 1 .. $KEYMAX + 1), 0,
       'downgraded keys found by bytes');
    is(scalar(grep { !utf8::is_utf8($_) } keys %h), 0,
       'keys are returned as utf8');
    my %b = ("\xe9" x 2 => 1);
    my $k = "\xe9" x 2; utf8::upgrade($k);
    $b{$k} = 2;
    is(scalar keys %b, 1, 'bytes and utf8 key are the same');
    ok(utf8::is_utf8((keys %b)[0]), 'store with the utf8 key updates the flag');
    delete $h{$_} for @u;
    is(scalar keys %h, scalar @w, 'utf8 keys deleted');
}
{
    # delete during each, short and long keys
    use hashiter;
    my %h = ((map { ($_ => 1) } 1 .. 300),
             (map { ("long key number $_" => 2) } 1 .. 300));
    my %seen;
    while (my ($k, $v) = each %h) {
        $seen{$k} = $v;
        delete $h{$k};
    }
    is(scalar keys %seen, 600, 'delete the current entry of each');
    is(scalar keys %h, 0, 'all deleted');
    is(scalar(grep { $seen{$_} != (/long/ ? 2 : 1) } keys %seen), 0,
       'values seen before the delete');
}
{
    # restricted hashes with long keys
    my %h = (short => 1, "a rather long key" => 2);
    lock_keys(%h);
    delete $h{"a rather long key"};
    is(join(',', hidden_keys(%h)), 'a rather long key', 'long placeholder');
    $h{"a rather long key"} = 3;
    is($h{"a rather long key"}, 3, 'stored into the long placeholder');
    eval { $h{"another long key"} = 1 };
    like($@, qr/disallowed key/, 'restricted');
    unlock_keys(%h);
}
{
    # tied hashes, %ENV and %SIG
    require Tie::Hash;
    tie my %t, 'Tie::StdHash';
    $t{$_} = $_ for 'a', 'a longer key';
    is(join(',', sort keys %t), 'a,a longer key', 'tied hash');
    delete $t{a};
    ok(!exists $t{a} && exists $t{'a longer key'}, 'tied delete');
    local $ENV{SWISS} = 'short';
    local $ENV{SWISS_INLINE_LONG} = 'long';
    is(runperl(prog => 'print qq($ENV{SWISS},$ENV{SWISS_INLINE_LONG})'),
       'short,long', '%ENV short and long keys');
    delete $ENV{SWISS};
    is(runperl(prog => 'print exists $ENV{SWISS} ? 1 : 0'), '0', '%ENV delete');
    local $SIG{INT} = sub { 1 };
    is(ref $SIG{INT}, 'CODE', '%SIG');
}
{
    # a hash becomes a stash, and HE views via the XS API
    my %h = (a => 1, "a long key" => 2, "a long key::" => 3);
    no strict 'refs';
    *{"SwissInline::"} = \%h;
    is(join(',', sort keys %SwissInline::), 'a,a long key,a long key::',
       'hash as stash');
    is($SwissInline::{"a long key"}, 2, 'values in the stash');
  SKIP: {
        skip "no XS::APItest", 4 unless eval { require XS::APItest };
        my %v = (x => 1, "a long key for the view" => 2);
        is(XS::APItest::hv_fetch_ent_store_more(\%v, "x", 1000, 42), 'x',
           'HE view of a short key after a resize');
        is(XS::APItest::hv_fetch_ent_store_more(\%v, "a long key for the view",
                                                 1000, 43),
           'a long key for the view', 'and of a long key');
        is("$v{x},$v{'a long key for the view'}", '42,43',
           'HeVAL writes reached the slots');
        my %one = ("only key" => 1);
        is(XS::APItest::hv_iternext_iterinit(\%one) . "=$one{'only key'}",
           'only key=only key', 'hv_iternext HE after hv_iterinit');
    }
}

# threads clone the control bytes
SKIP: {
    skip "no threads", 1 unless $Config{useithreads};
    require threads;
    my %h = map { ($_ => $_ * 2) } 1 .. 1000;
    delete $h{$_} for 1 .. 300;
    my $ok = threads->create(sub {
        my $bad = grep { $h{$_} != $_ * 2 } 301 .. 1000;
        $bad += grep { exists $h{$_} } 1 .. 300;
        $h{"new$_"} = 1 for 1 .. 1000;
        !$bad && keys(%h) == 1700
    })->join;
    ok($ok, 'cloned hash in a thread');
}
