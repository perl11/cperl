# Detect BOM and possibly convert to UTF-8 and set UTF8 flag.
#
# https://tools.ietf.org/html/rfc7159#section-8.1
# JSON text SHALL be encoded in UTF-8, UTF-16, or UTF-32.
use Test::More ($] >= 5.008) ? (tests => 9 + 6 + 1 + 5) : (skip_all => "needs 5.8");;
use Config;
use Cpanel::JSON::XS;
use Encode; # Currently required for <5.20
use charnames qw(:short);
use utf8;

my $json = Cpanel::JSON::XS->new->utf8;

# parser need to succeed, result should be valid
sub y_pass {
  my ($str, $name) = @_;
  my $result = $json->decode($str);
  my $expected = ["é"];
  is_deeply($result, $expected, "bom $name");
}

my @bom =
  (
   ["\xef\xbb\xbf[\"\303\251\"]",                       'UTF-8'],
   ["\xfe\xff\000\133\000\042\000\351\000\042\000\135", 'UTF16-LE'],
   ["\xff\xfe\133\000\042\000\351\000\042\000\135\000", 'UTF16-BE'],
   ["\xff\xfe\000\000\133\000\000\000\042\000\000\000\351\000\000\000\042\000\000\000\135\000\000\000",   'UTF32-LE'],
   ["\000\000\xfe\xff\000\000\000\133\000\000\000\042\000\000\000\351\000\000\000\042\000\000\000\135",   'UTF32-BE'],
  );

for my $bom (@bom) {
  y_pass(@$bom);
}

# [GH #125] BOM in the middle corrupts state, sets utf8 flag
my $j = Cpanel::JSON::XS->new;

ok(my $as_json = eval {
    $j->encode({ example => "data with non-ASCII characters",
                 unicode => "\N{greek:Sigma}" })
}, 'can encode a basic structure');
ok(eval { $j->decode($as_json) }, 'can decode again');
ok(eval { $j->decode("\x{feff}" . $as_json) }, 'can decode with BOM');
ok(eval { $j->decode($as_json) }, 'can decode original');

# Tests by Paul Johnson:

# Assert the caller's input SV is preserved bit-for-bit across a decode
# call whose filter callback throws, for each of the three croak-reachable
# callback sites (filter_json_object, filter_json_single_key_object, and
# allow_tags + THAW), with a leading UTF-8 BOM on the input.

my $bom = "\xef\xbb\xbf";

sub assert_preserved {
  my ($name, $payload, $setup) = @_;
  my $original = $bom . $payload;
  my $s        = $bom . $payload;
  my $j        = Cpanel::JSON::XS->new;
  $setup->($j);
  eval { $j->decode ($s) };
  ok ($@, "$name: callback threw");
  # neither the bytes nor the UTF-8 flag of the caller's SV may change
  is ($s, $original, "$name: SV preserved across throw");
}

assert_preserved (
  "filter_json_object",
  '{}',
  sub { $_[0]->filter_json_object (sub { die "boom\n" }) },
);

assert_preserved (
  "filter_json_single_key_object",
  '{"k":1}',
  sub { $_[0]->filter_json_single_key_object (k => sub { die "boom\n" }) },
);

{
  package BomFilterCorruption::Thaw;
  sub THAW { die "boom\n" }
}
assert_preserved (
  "allow_tags THAW",
  '("BomFilterCorruption::Thaw")[]',
  sub { $_[0]->allow_tags (1) },
);

# a failed BOM decode must not leave utf8 switched on in the object
{
  my $j = Cpanel::JSON::XS->new;
  eval { $j->decode("\x{feff}[1,") };
  ok (!$j->get_utf8, 'failed BOM decode does not enable utf8');
  is_deeply ($j->decode(qq(["\x{263a}"])), ["\x{263a}"],
             'character decode still works after a failed BOM decode');
}

# a UTF-16 BOM decode returns exactly one value (stack balanced)
{
  my $s = "\xff\xfe" . Encode::encode('UTF-16LE', '[1,2]');
  my @r = (7, Cpanel::JSON::XS->new->decode($s), 8);
  is (scalar @r, 3, 'UTF-16 BOM decode returns one value in list context');
}

# the caller's SV is not flagged as UTF-8, and decode_prefix counts the BOM
{
  my $s = "\xef\xbb\xbf[1,\xff";
  eval { Cpanel::JSON::XS->new->decode($s) };
  ok (!utf8::is_utf8($s), 'UTF-8 BOM does not set the UTF-8 flag of the input');
  my (undef, $off) = Cpanel::JSON::XS->new->utf8->decode_prefix("\xef\xbb\xbf[1][2]");
  is ($off, 6, 'decode_prefix offset includes the BOM');
}

# a BOM decode leaks nothing
SKIP: {
  skip "RSS is not meaningful under a sanitizer", 1 if $Config{ccflags} =~ /-fsanitize/;
  skip "RSS is read from /proc/self/status on Linux only", 1 unless $^O eq 'linux';
  open my $f, '<', '/proc/self/status' or skip "no /proc/self/status", 1;
  my $rss = sub { seek $f, 0, 0; while (<$f>) { return $1 if /^VmRSS:\s+(\d+)/ } };
  defined $rss->() or skip "no VmRSS in /proc/self/status", 1;
  my $dec = Cpanel::JSON::XS->new;
  my $bom = "\xfe\xff\0[\0001\0]";
  for (1 .. 20_000) { $dec->decode($bom) }
  my $r0 = $rss->();
  for (1 .. 200_000) { $dec->decode($bom) }
  cmp_ok( $rss->() - $r0, '<', 4000, 'UTF-16 BOM decode: no leak' );
}
