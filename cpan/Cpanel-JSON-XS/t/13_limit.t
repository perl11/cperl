use Test::More $] < 5.008 ? (skip_all => "5.6") : (tests => 16);
use Cpanel::JSON::XS;
use Config;

my $def = 512;

my $js = Cpanel::JSON::XS->new;

ok (!eval { $js->decode (("[" x ($def + 1)) . ("]" x ($def + 1))) });
ok (ref $js->decode (("[" x $def) . ("]" x $def)));
ok (ref $js->decode (("{\"\":" x ($def - 1)) . "[]" . ("}" x ($def - 1))));
ok (!eval { $js->decode (("{\"\":" x $def) . "[]" . ("}" x $def)) });

ok (ref $js->max_depth (32)->decode (("[" x 32) . ("]" x 32)));

ok ($js->max_depth(1)->encode ([]));
ok (!eval { $js->encode ([[]]), 1 });

ok ($js->max_depth(2)->encode ([{}]));
ok (!eval { $js->encode ([[{}]]), 1 });

ok (eval { ref $js->max_size (8)->decode ("[      ]") });
eval { $js->max_size (8)->decode ("[       ]") }; ok ($@ =~ /max_size/);

# max_depth also limits chains of TO_JSON and FREEZE results
{
  package ChainTOJSON; sub TO_JSON { bless {}, 'ChainTOJSON' }
  package ChainFREEZE; sub FREEZE { bless {}, 'ChainFREEZE' }
}
eval { Cpanel::JSON::XS->new->convert_blessed->max_depth(10)->encode([bless {}, 'ChainTOJSON']) };
like ($@, qr/maximum nesting level/, 'TO_JSON chain is limited by max_depth');
eval { Cpanel::JSON::XS->new->allow_tags->max_depth(10)->encode([bless {}, 'ChainFREEZE']) };
like ($@, qr/maximum nesting level/, 'FREEZE chain is limited by max_depth');

# max_size is not truncated to 32 bit, but clamped to the maximal
# string size (GH #263: 32-bit size_t with 64-bit IV)
{
  my $max = ($Config{ivsize} < 8 || $Config{sizesize} < 8) ? 2**32 - 1 : 2**32;
  is (Cpanel::JSON::XS->new->max_size (2**32)->get_max_size, $max, 'max_size 2**32');
  is (Cpanel::JSON::XS->new->max_size (3e9)->get_max_size, 3e9, 'max_size 3e9');
}

# max_size applies to the stringified value of a non-string input
{
  package BigText; use overload '""' => sub { '[' . join(',', (1) x 1000) . ']' };
}
eval { Cpanel::JSON::XS->new->max_size (100)->decode (bless {}, 'BigText') };
like ($@, qr/max_size/, 'max_size applies to overloaded objects');
