
use Test::More tests => 12;
use strict;
use Cpanel::JSON::XS;
#########################

my $json = Cpanel::JSON::XS->new;

eval q| $json->decode("{'foo':'bar'}") |;
ok($@, "error $@"); # in XS and PP, the error message differs.
# '"' expected, at character offset 1 (before "'foo':'bar'}")

eval q| $json->decode(qq[{"foo":'"ba\'r"}]) |;
ok($@, "error $@");

$json->allow_singlequote;

is($json->decode(q|{'foo':"bar"}|)->{foo}, 'bar');
is($json->decode(q|{'foo':'bar'}|)->{foo}, 'bar');
is($json->allow_barekey->decode(q|{foo:'bar'}|)->{foo}, 'bar');

is($json->decode(q|{'foo baz':'bar'}|)->{"foo baz"}, 'bar');

is($json->decode(q|{'foo baz':'ba\'r'}|)->{"foo baz"}, q[ba'r]);

# GH 54 from Locale::Wolowitz
is($json->decode(q|{xo:"how's it hangin 1"}|)->{"xo"}, q(how's it hangin 1));
$json->allow_barekey(0);
is($json->decode(q|{"xo":"how's it hangin 1"}|)->{"xo"}, q(how's it hangin 1));
$json->allow_singlequote(0);
is($json->decode(q|{"xo":"how's it hangin 1"}|)->{"xo"}, q(how's it hangin 1));

# the quote of one key does not apply to the next key
$json->allow_singlequote;
is_deeply($json->decode(q|{'a':1,"b":2}|), { a => 1, b => 2 }, 'mixed key quotes');
ok(!eval { $json->decode(q|{'a':1,"b":"x':3}|) }, 'a key ends at its own quote');
