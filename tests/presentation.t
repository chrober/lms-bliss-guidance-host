use strict;
use warnings;
use FindBin;
use Test::More;
use JSON::PP ();
use lib "$FindBin::Bin/..";
require Plugins::BlissGuidance::Presentation;

my $metadata = {
    channel_labels => { personal_rating => 'EXAMPLE_RATING_CHANNEL' },
    explanations => { 'rating.observed' => 'EXAMPLE_RATING_OBSERVED' },
};
my %translations = (
    EXAMPLE_RATING_CHANNEL => 'Personal rating',
    EXAMPLE_RATING_OBSERVED => 'Rated %{stars} of %{maximum}',
);
my $translate = sub { $translations{$_[0]} };
is(Plugins::BlissGuidance::Presentation::channel_label($metadata, 'personal_rating', $translate),
    'Personal rating', 'declared provider channel resolves through host translation');
is(Plugins::BlissGuidance::Presentation::channel_label($metadata, 'new_channel', $translate),
    'new_channel', 'unknown channels retain a generic provider-neutral label');
is(Plugins::BlissGuidance::Presentation::explanation($metadata,
    {message_key=>'rating.observed', parameters=>{stars=>4, maximum=>5}}, $translate),
    'Rated 4 of 5', 'translated explanation interpolates named scalar parameters');
is(Plugins::BlissGuidance::Presentation::explanation($metadata,
    {message_key=>'rating.other', parameters=>{stars=>4, active=>JSON::PP::true}}, $translate),
    'rating.other (active=true, stars=4)', 'unknown message uses a stable readable fallback');
is(Plugins::BlissGuidance::Presentation::explanation($metadata,
    {message_key=>'rating.other', parameters=>{password=>'do-not-print', stars=>"4\nforged", nested=>{x=>1}}}, $translate),
    'rating.other (stars=4 forged)', 'fallback omits sensitive and non-scalar values and prevents log injection');
is(Plugins::BlissGuidance::Presentation::explanation($metadata,
    {message_key=>'rating.observed', parameters=>{stars=>4}}, $translate),
    'rating.observed (stars=4)', 'missing interpolation parameters use the safe fallback');
is(Plugins::BlissGuidance::Presentation::explanation($metadata, {message_key=>''}, $translate),
    '', 'malformed empty message identity is ignored');
done_testing();
