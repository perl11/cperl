use strict;
use warnings;

use Cpanel::JSON::XS;
use Cpanel::JSON::XS::Type;

use Test::More tests => 35;

# GH #240: encode with type_spec must not modify the type_spec hash

my $cjson = Cpanel::JSON::XS->new->utf8->canonical;

# Basic: type_spec is unchanged after a single encode
{
    my $type_spec = { a => JSON_TYPE_STRING_OR_NULL, b => JSON_TYPE_INT };
    my $orig_a = $type_spec->{a};
    my $orig_b = $type_spec->{b};

    $cjson->encode({ a => "hello", b => 1 }, $type_spec);

    is($type_spec->{a}, $orig_a, 'type_spec->{a} unchanged after encode (non-null)');
    is($type_spec->{b}, $orig_b, 'type_spec->{b} unchanged after encode (non-null)');
}

# type_spec unchanged when value is null (undef)
{
    my $type_spec = { a => JSON_TYPE_STRING_OR_NULL, b => JSON_TYPE_INT_OR_NULL };
    my $orig_a = $type_spec->{a};
    my $orig_b = $type_spec->{b};

    $cjson->encode({ a => undef, b => undef }, $type_spec);

    is($type_spec->{a}, $orig_a, 'type_spec->{a} unchanged after encode (null value)');
    is($type_spec->{b}, $orig_b, 'type_spec->{b} unchanged after encode (null value)');
}

# Loop scenario: multiple encodes with the same type_spec (GH #240 core case)
{
    my $type_spec = { a => JSON_TYPE_STRING_OR_NULL, b => JSON_TYPE_INT };
    my $orig_a = $type_spec->{a};
    my $orig_b = $type_spec->{b};

    my @rows = (
        { a => "0.0",  b => 1 },
        { a => undef,  b => 2 },
        { a => "hello", b => 3 },
        { a => undef,  b => 4 },
        { a => "0.0",  b => 5 },
    );

    my @results;
    for my $row (@rows) {
        my $json = eval { $cjson->encode($row, $type_spec) };
        push @results, $json;
        is($type_spec->{a}, $orig_a, "type_spec->{a} unchanged after loop encode");
        is($type_spec->{b}, $orig_b, "type_spec->{b} unchanged after loop encode");
    }

    is($results[0], '{"a":"0.0","b":1}',   'loop encode result 1 correct');
    is($results[1], '{"a":null,"b":2}',    'loop encode result 2 correct (null)');
    is($results[2], '{"a":"hello","b":3}', 'loop encode result 3 correct');
    is($results[3], '{"a":null,"b":4}',    'loop encode result 4 correct (null)');
    is($results[4], '{"a":"0.0","b":5}',   'loop encode result 5 correct');
}

# type_spec loaded via raw integer values (as if decoded from a JSON config file)
{
    my $type_spec = Cpanel::JSON::XS->new->decode('{"a":260,"b":2}');
    is($type_spec->{a}, JSON_TYPE_STRING_OR_NULL, 'decoded type value matches JSON_TYPE_STRING_OR_NULL');
    is($type_spec->{b}, JSON_TYPE_INT,            'decoded type value matches JSON_TYPE_INT');

    my $result = $cjson->encode({ a => "test", b => 42 }, $type_spec);
    is($result, '{"a":"test","b":42}', 'encode with decoded-integer type_spec works');
    is($type_spec->{a}, JSON_TYPE_STRING_OR_NULL, 'type_spec unchanged after encode with decoded-integer types');
    is($type_spec->{b}, JSON_TYPE_INT,            'type_spec b unchanged after encode with decoded-integer types');
}

# GH #242: json_type_optional() must unwrap to its inner type for encode(),
# so a schema written for Cpanel::JSON::XS::Type::check_type() (where
# json_type_optional marks a hash key as allowed to be absent) can be
# reused as-is for encode().
{
    my $type_spec = {
        a => JSON_TYPE_INT,
        b => json_type_optional(JSON_TYPE_BOOL),
        c => json_type_optional(JSON_TYPE_STRING_OR_NULL),
    };

    is($cjson->encode({ a => 10, b => 1, c => undef }, $type_spec),
       '{"a":10,"b":true,"c":null}',
       'json_type_optional(BOOL) encodes like its wrapped type when the key is present');

    is($cjson->encode({ a => 10, b => 0 }, $type_spec),
       '{"a":10,"b":false}',
       'a json_type_optional key may simply be absent from the data');
}

# json_type_optional() unwraps everywhere a type is accepted, not just as a
# hash value: standalone, and nested inside arrayof/hashof.
{
    is($cjson->encode(5, json_type_optional(JSON_TYPE_INT)), '5',
       'json_type_optional() as the whole top-level type spec');

    is($cjson->encode([1, "2", 3], json_type_arrayof(json_type_optional(JSON_TYPE_INT))),
       '[1,2,3]',
       'json_type_optional() as the arrayof element type');

    is($cjson->encode({ a => 5 }, json_type_hashof(json_type_optional(JSON_TYPE_INT))),
       '{"a":5}',
       'json_type_optional() as the hashof value type');
}

# Strict-by-default is unchanged: a hash key with no entry at all in the
# type spec still croaks, even though the spec uses json_type_optional()
# elsewhere.
{
    my $type_spec = { b => json_type_optional(JSON_TYPE_BOOL) };
    eval { $cjson->encode({ a => 10, b => 1 }, $type_spec) };
    like($@, qr/no type was specified for hash key 'a'/,
         'undeclared hash keys still croak (GH #242 stays strict by default)');
}

# JSON_TYPE_BOOL of a reference to a scalar other than 0 or 1 used to crash
eval { Cpanel::JSON::XS->new->encode(\2, JSON_TYPE_BOOL) };
like($@, qr/cannot encode reference to scalar/,
     'JSON_TYPE_BOOL of \2 croaks');

# the ".0" appended to an integer with allow_bignum overflowed the buffer.
# A string, as the literal is an NV with a 32-bit IV, which takes the NV path.
is(Cpanel::JSON::XS->new->allow_bignum->encode({ k1 => '1446800527275131137' },
                                              json_type_hashof(JSON_TYPE_FLOAT)),
   '{"k1":1446800527275131137.0}',
   'JSON_TYPE_FLOAT integer with allow_bignum gets ".0"');

# typed scalars of plain references croak instead of emitting the address
eval { Cpanel::JSON::XS->new->encode([sub { 1 }], [JSON_TYPE_STRING]) };
like($@, qr/cannot encode reference to CODE as a typed scalar/,
     'JSON_TYPE_STRING of a code reference croaks');
eval { Cpanel::JSON::XS->new->encode([\my $x], [JSON_TYPE_INT]) };
like($@, qr/cannot encode reference to SCALAR as a typed scalar/,
     'JSON_TYPE_INT of a scalar reference croaks');

# a cyclic json_type_optional croaks instead of looping forever
{
    my $inner;
    my $cyclic = bless \$inner, 'Cpanel::JSON::XS::Type::Optional';
    $inner = $cyclic;
    eval { Cpanel::JSON::XS->new->encode(1, $cyclic) };
    like($@, qr/json_type_optional nested too deep or cyclic/,
         'cyclic json_type_optional croaks');
}
