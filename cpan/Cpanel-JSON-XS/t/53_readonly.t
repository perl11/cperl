#!perl
use strict;
use warnings;
use Test::More $] < 5.008 ? (skip_all => "5.6") : (tests => 5);
use Cpanel::JSON::XS;

my $json = Cpanel::JSON::XS->new->convert_blessed;

sub Foo::TO_JSON {
    return 1;
}

my $string = "something";
my $object = \$string;
bless $object,'Foo';
Internals::SvREADONLY($string,1);
my $hash = {obj=>$object};

my $enc = $json->encode ($hash);
ok $enc eq '{"obj":1}', "$enc";

# decode must not write into read-only input, such as the static
# string buffer of native booleans
is( decode_json(!!1), 1, 'decode_json of a true boolean' );
eval { decode_json(!!0) };
like( $@, qr/malformed JSON string/, 'decode_json of a false boolean' );
{
  my $j = Cpanel::JSON::XS->new->utf8->unblessed_bool;
  my $o = $j->decode('{"payload":true}');
  is( $j->decode($o->{payload}), 1, 'decode of a decoded unblessed boolean' );
}
{
  my $ro = '[1]';
  Internals::SvREADONLY($ro, 1);
  is_deeply( decode_json($ro), [1], 'decode_json of a read-only string' );
}
