use strict;
use Cpanel::JSON::XS;
use Test::More tests => 36;

package ZZ;
use overload ('""' => sub { "<ZZ:".${$_[0]}.">" } );

package Verbatim;
use overload ('""' => sub { ${$_[0]} } );


package main;
sub XX::TO_JSON { {"__",""} }

my $o1 = bless { a => 3 }, "XX";       # with TO_JSON
my $o2 = bless \(my $dummy1 = 1), "YY"; # without stringification
my $o3 = bless \(my $dummy2 = 1), "ZZ"; # with stringification
my $o4 = bless \(my $dummy3 = "\x{1f603}"), "ZZ"; # with stringification Unicode
my $o5 = bless \(my $dummy4 = ""), "Verbatim"; # with stringification empty string result

if (eval 'require Hash::Util') {
  if ($Hash::Util::VERSION > 0.05) {
    Hash::Util::lock_ref_keys($o1);
    print "# blessed hash is locked\n";
  }
  else {
    Hash::Util::lock_hash($o1);
    print "# hash is locked\n";
  }
}
else {
  print "# locked hashes are not supported\n";
};

my $js = Cpanel::JSON::XS->new;

eval { $js->encode ($o1) }; ok ($@ =~ /allow_blessed/, 'error no allow_blessed');
eval { $js->encode ($o2) }; ok ($@ =~ /allow_blessed/, 'error w/o TO_JSON');
eval { $js->encode ($o3) }; ok ($@ =~ /allow_blessed/, 'error w stringify');
$js->convert_blessed;
my $r = $js->encode ($o1);
ok ($js->encode ($o1) eq '{"__":""}', "convert_blessed with TO_JSON $r");
$r = "";
eval { $r = $js->encode ($o2) }; ok ($@ =~ /allow_blessed/, "error w/o TO_JSON $r @_");
$r = $js->encode ($o3);
TODO: {
  local $TODO = '5.8.x' if $] < 5.010;
  ok ($r eq '"<ZZ:1>"', "stringify overload with convert_blessed: $r / $o3");
  $r = $js->encode ($o4);
  ok ($r eq "\"<ZZ:\x{1f603}>\"", "stringify overload Unicode with convert_blessed");
  $r = $js->encode ($o5);
  ok ($r eq "\"\"", "stringify overload empty string result with convert_blessed");
}

$js = Cpanel::JSON::XS->new;
$js->allow_blessed;
ok ($js->encode ($o1) eq "null", 'allow_blessed');
ok ($js->encode ($o2) eq "null");
ok ($js->encode ($o3) eq "null");
$js->allow_blessed->convert_blessed;
ok ($js->encode ($o1) eq '{"__":""}', 'allow_blessed + convert_blessed');
SKIP: {
  skip "5.6", 2 if $] < 5.008;
  # PP returns null
  $r = $js->encode ($o2);
  ok ($r eq 'null', "$r");
  $r = $js->encode ($o3);
 TODO: {
   local $TODO = '5.8.x' if $] < 5.010;
   ok ($r eq '"<ZZ:1>"', "stringify $r");
  }
}

$js->filter_json_object (sub { 5 });
$js->filter_json_single_key_object (a => sub { shift });
$js->filter_json_single_key_object (b => sub { 7 });

ok ("ARRAY" eq ref $js->decode ("[]"));
ok (5 eq join ":", @{ $js->decode ('[{}]') });
ok (6 eq join ":", @{ $js->decode ('[{"a":6}]') });
ok (5 eq join ":", @{ $js->decode ('[{"a":4,"b":7}]') });

$js->filter_json_object;
ok (7 == $js->decode ('[{"a":4,"b":7}]')->[0]{b});
ok (3 eq join ":", @{ $js->decode ('[{"a":3}]') });

$js->filter_json_object (sub { });
ok (7 == $js->decode ('[{"a":4,"b":7}]')->[0]{b});
ok (9 eq join ":", @{ $js->decode ('[{"a":9}]') });

$js->filter_json_single_key_object ("a");
ok (4 == $js->decode ('[{"a":4}]')->[0]{a});

SKIP: {
  skip "5.6 + 5.8.1", 1 if $] < 5.008002;
  $js->filter_json_single_key_object (a => sub { });
  ok (4 == $js->decode ('[{"a":4}]')->[0]{a});
}

{
  package SameObjectFreeze;
  sub FREEZE { $_[0] }

  package SameObjectTOJSON;
  sub TO_JSON { $_[0] }

  package main;
}

eval { Cpanel::JSON::XS->new->allow_tags->encode(bless {}, 'SameObjectFreeze') };
like($@, qr/FREEZE method returned same object/,
     'allow_tags rejects FREEZE returning its invocant');
eval { Cpanel::JSON::XS->new->convert_blessed->encode(bless {}, 'SameObjectTOJSON') };
like($@, qr/TO_JSON method returned same object/,
     'convert_blessed rejects TO_JSON returning its invocant');

# only objects made by new are accepted as Cpanel::JSON::XS objects
SKIP: {
  skip "no Storable", 1 unless eval { require Storable; 1 };
  eval { Storable::dclone(Cpanel::JSON::XS->new)->encode([1]) };
  like($@, qr/was not created by new/, 'a cloned object is rejected');
}
eval { (bless {}, 'Cpanel::JSON::XS')->utf8 };
like($@, qr/was not created by new/, 'a blessed hash is rejected');
{
  my $s = "\0" x 72 . "NOSJ" . "A" x 8;
  eval { (bless \$s, 'Cpanel::JSON::XS')->encode([1]) };
  like($@, qr/was not created by new/, 'a forged blessed string is rejected');
}
eval { Cpanel::JSON::XS::new(\my $x) };
like($@, qr/unblessed reference/, 'new on an unblessed reference croaks');

# TO_JSON freeing the data or the encoder that is being encoded
{
  package ClearsOuter;
  sub TO_JSON { @$main::outer = (); "x" }
  package UndefsEncoder;
  sub TO_JSON { undef $main::encoder; 3 }
  package main;
}
our $outer = [[bless([], 'ClearsOuter'), 1, 2]];
is(Cpanel::JSON::XS->new->convert_blessed->encode($outer), '[["x",1,2]]',
   'TO_JSON may clear the array being encoded');
our $encoder = Cpanel::JSON::XS->new->convert_blessed;
is($encoder->encode([bless {}, 'UndefsEncoder']), '[3]',
   'TO_JSON may free the encoder object');

my $json = Cpanel::JSON::XS->new->allow_tags->max_depth(32);
ok( !eval { $json->decode('(' x 1000) }, "catch deeply nested allow_tags->max_depth" );
like( $@, qr/maximum nesting level/, "caught allow_tags->max_depth" );
ok( !eval { $json->decode('("a")' x 1000) }, , "catch large linear allow_tags->max_depth" );
like( $@, qr/maximum nesting level/, "caught allow_tags->max_depth" );
