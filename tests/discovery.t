use strict;
use warnings;
use FindBin;
use JSON::PP qw(encode_json);
use Test::More;

BEGIN {
    package Slim::Utils::PluginManager;
    our @ENABLED;
    sub enabledPlugins { return @ENABLED; }
    $INC{'Slim/Utils/PluginManager.pm'} = __FILE__;

    package Plugins::GuidanceFixture::Plugin;
    sub guidance_provider_descriptor_v1 {
        return {
            protocol_version => 1,
            provider_id => 'library-signals',
            display_name => 'Library Signals',
            settings_uri => 'plugins/LibrarySignals/settings/librarysignals.html',
            capabilities => ['play_count'],
            scopes => ['global_candidate'],
            settings_schema_version => 1,
            controls => [{
                key => 'playcount_influence', type => 'integer',
                minimum => -100, maximum => 100, factory_default => 0,
                host_overridable => 1, guidance_channel => 'playcount',
                render_as => 'slider',
            }],
            native_spi => {
                provider_id => 'library-signals-guidance', spi_version => 2,
                protocol => 'bliss-guidance-jsonl-v2',
                channels => { play_count => 'playcount' },
                artifact_kinds => ['eligible-candidate-identities-v1'],
                resource_kinds => ['lms-persist-sqlite-v1'],
            },
        };
    }
    sub guidance_provider_defaults_v1 { return { playcount_influence => -80, settings_revision => 2 }; }
    sub guidance_provider_status_v1 { return { available => 1 }; }
    sub guidance_provider_native_spi_config_v1 {
        return { id => 'library-signals-guidance', program => '/trusted/provider', options => {}, artifacts => [], resources => [] };
    }
    sub guidance_provider_process_environment_v1 {
        return { BLISS_GUIDANCE_TEST_TOKEN => 'not-for-wire' };
    }
    sub guidance_provider_acquire_artifacts_v1 {
        my ($class, $policy, $context, $callback) = @_;
        $callback->({
            available => 1,
            artifacts => [{ kind => 'semantic-evidence-v1', path => '/trusted/evidence.json' }],
            diagnostic => '',
        });
    }
    sub guidance_provider_recover_artifact_lease_v1 {
        my ($class, $artifacts) = @_;
        return {durable=>1, guard=>{}, resources=>[], artifacts=>$artifacts, release=>sub { 1 }};
    }
    our @LOG_EVENTS;
    our $LOG_CONTEXT;
    sub guidance_provider_log_events_v1 {
        my ($class, $events, $context) = @_;
        @LOG_EVENTS = @$events;
        $LOG_CONTEXT = $context;
    }

    package Plugins::GuidanceBadEnvironment::Plugin;
    sub guidance_provider_process_environment_v1 {
        die 'secret-value-must-not-leak';
    }
}

use lib "$FindBin::Bin/..";
require Plugins::BlissGuidance::Discovery;

{
    my $provider = {available=>1, module=>'Plugins::GuidanceFixture::Plugin'};
    my $artifacts = [{kind=>'fixture',path=>'/private/evidence',sha256=>'a' x 64}];
    my $method = Plugins::BlissGuidance::Discovery->can('recover_artifact_lease');
    my $lease = $method && $method->($provider, $artifacts);
    ok(ref($lease) eq 'HASH' && $lease->{durable}, 'host recovers a provider-owned artifact lease');
    is_deeply($lease && $lease->{artifacts}, $artifacts, 'recovery keeps the exact artifact binding');
    {
        no warnings 'redefine';
        local *Plugins::GuidanceFixture::Plugin::guidance_provider_recover_lease_v1 = sub {
            my ($class, $resources, $items) = @_;
            return {durable=>1, guard=>{}, resources=>$resources, artifacts=>$items, release=>sub { 1 }};
        };
        my $resource = {kind=>'snapshot',path=>'/private/snapshot',access=>'read_only',consistency=>{kind=>'snapshot',generation=>'digest'}};
        my $generic = Plugins::BlissGuidance::Discovery->can('recover_lease');
        my $resource_lease = $generic && $generic->($provider, [$resource], $artifacts);
        is_deeply($resource_lease && $resource_lease->{resources}, [$resource],
            'provider-neutral recovery accepts exact immutable resource descriptors');
    }
    ok(!$method || !$method->({available=>0,module=>$provider->{module}}, $artifacts), 'unavailable providers are not invoked');
    {
        no warnings 'redefine';
        local *Plugins::GuidanceFixture::Plugin::guidance_provider_recover_artifact_lease_v1 = sub {
            my ($class, $copy) = @_;
            $copy->[0]{path} = '/other';
            return {durable=>1,guard=>{},resources=>[],artifacts=>$copy,release=>sub {1}};
        };
        ok(!$method->($provider, $artifacts), 'a provider cannot substitute an artifact during recovery');
        is($artifacts->[0]{path}, '/private/evidence', 'provider recovery cannot mutate the journal record');
    }
}

{
    my $descriptor = Plugins::GuidanceFixture::Plugin::guidance_provider_descriptor_v1();
    $descriptor->{presentation} = {similarity_logging=>{source_label=>'Example', compact_label=>'example',
        channel_roles=>{playcount=>'artist'}}};
    is(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), '',
        'provider-neutral similarity presentation is accepted');
    $descriptor->{presentation}{similarity_logging}{channel_roles}{unknown} = 'track';
    like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/similarity.*channel/i,
        'similarity presentation cannot claim an undeclared channel');
    delete $descriptor->{presentation}{similarity_logging}{channel_roles}{unknown};
    $descriptor->{presentation}{similarity_logging}{source_label} = "Unsafe\nlabel";
    like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/similarity.*label/i,
        'similarity presentation cannot inject log lines');
}

{
    my $descriptor = Plugins::GuidanceFixture::Plugin::guidance_provider_descriptor_v1();
    $descriptor->{native_spi}{host_budget_ms} = 12000;
    is(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), '',
        'a positive host budget hint is accepted');
    for my $bad (0, '-1', 'invalid', {}) {
        $descriptor->{native_spi}{host_budget_ms} = $bad;
        like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/host.*budget/i,
            'an invalid host budget hint is rejected');
    }
}

{
    my $descriptor = Plugins::GuidanceFixture::Plugin::guidance_provider_descriptor_v1();
    $descriptor->{presentation} = {
        channel_labels => { playcount => 'EXAMPLE_PLAYCOUNT' },
        explanations => { 'rating.observed' => 'EXAMPLE_RATING' },
    };
    is(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), '',
        'provider-owned translation tokens are accepted for declared channels');
    $descriptor->{presentation}->{channel_labels}->{unknown} = 'UNKNOWN_LABEL';
    like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/presentation.*channel/,
        'translation metadata cannot refer to an undeclared channel');
    delete $descriptor->{presentation}->{channel_labels}->{unknown};
    $descriptor->{presentation}->{explanations}->{'rating.observed'} = {html => '<b>unsafe</b>'};
    like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/presentation/,
        'translation metadata cannot inject markup objects');
}

{
    my $descriptor = Plugins::GuidanceFixture::Plugin::guidance_provider_descriptor_v1();
    $descriptor->{native_spi}{realtime_score_deadline_ms} = 500;
    is(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), '', 'a real-time score deadline hint is accepted');
    $descriptor->{native_spi}{realtime_score_deadline_ms} = 0;
    like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/real.time.*deadline/i,
        'zero cannot disable the score deadline');
}
{
    my $descriptor = Plugins::GuidanceFixture::Plugin::guidance_provider_descriptor_v1();
    $descriptor->{presentation} = {listening_history_logging=>{
        channels=>{playcount=>'playcount'}, controls=>{playcount_influence=>'playcount_influence'},
        families=>{custom_counts=>'listening_playcount'},
    }};
    is(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), '', 'generic listening-history roles are accepted');
    $descriptor->{presentation}{listening_history_logging}{channels}{playcount} = 'undeclared';
    like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/history.*channel/i, 'history roles cannot reference undeclared channels');
    $descriptor->{presentation}{listening_history_logging}{channels}{playcount} = 'playcount';
    $descriptor->{presentation}{listening_history_logging}{controls}{playcount_influence} = 'unknown_control';
    like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/history.*control/i, 'history roles cannot reference undeclared controls');
}
{
    my $descriptor = Plugins::GuidanceFixture::Plugin::guidance_provider_descriptor_v1();
    my $control = $descriptor->{controls}[0];
    $control->{guidance_signal_interpretation} = 'positive_presence';
    $control->{guidance_confidence_handling} = 'ignore';
    $control->{guidance_combination} = 'independent';
    is(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), '',
        'known provider scoring semantics are accepted');
    $control->{guidance_combination} = 'bounded_family';
    is(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), '',
        'provider-neutral bounded family scoring is accepted');
    $control->{guidance_combination} = 'independent';
    for my $field (qw(guidance_signal_interpretation guidance_confidence_handling guidance_combination)) {
        my $valid = $control->{$field};
        $control->{$field} = 'unknown_semantics';
        like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/scoring/,
            "unknown $field is rejected rather than guessed");
        $control->{$field} = $valid;
    }
    delete $control->{guidance_channel};
    like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/scoring/,
        'scoring semantics require a declared guidance channel');
}

{
    my $descriptor = Plugins::GuidanceFixture::Plugin::guidance_provider_descriptor_v1();
    $descriptor->{native_spi}{spi_version} = 3;
    $descriptor->{native_spi}{protocol} = 'bliss-guidance-jsonl-v3';
    is(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), '', 'v3 provider descriptor is accepted');
    my $config = {id=>'library-signals-guidance', program=>'/trusted/provider', options=>{}, artifacts=>[], resources=>[], spi_version=>3};
    is(Plugins::BlissGuidance::Discovery::_validate_native_config($descriptor, $config), '', 'v3 native configuration matches its descriptor');
    $config->{resources_v3} = [{kind=>'features', path=>'/trusted/features', access=>'read_only', consistency=>{kind=>'snapshot', generation=>'sha256:abc'}}];
    is(Plugins::BlissGuidance::Discovery::_validate_native_config($descriptor, $config), '', 'v3 snapshot resource is accepted');
    delete $config->{resources_v3}[0]{consistency}{generation};
    like(Plugins::BlissGuidance::Discovery::_validate_native_config($descriptor, $config), qr/generation/, 'snapshot must include its generation');
    $config->{resources_v3}[0]{consistency}{generation} = 'sha256:abc';
    $config->{resources} = [{kind=>'history', path=>'/trusted/history', access=>'read_only'}];
    like(Plugins::BlissGuidance::Discovery::_validate_native_config($descriptor, $config), qr/mix/, 'legacy and v3 resources cannot be mixed');
    $config->{resources} = [{kind=>'history', path=>'/trusted/history', access=>'read_only', consistency=>{kind=>'live'}}];
    delete $config->{resources_v3};
    like(Plugins::BlissGuidance::Discovery::_validate_native_config($descriptor, $config), qr/consistency/, 'legacy resources cannot silently discard consistency');
    $config->{resources} = [];
    $config->{selected_channels} = [{channel=>'playcount', policy=>'bounded_influence', weight=>-0.8}];
    like(Plugins::BlissGuidance::Discovery::_validate_native_config($descriptor, $config), qr/channel/, 'provider cannot impose host channel selections');
    $descriptor->{native_spi}{protocol} = 'bliss-guidance-jsonl-v2';
    like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/protocol/, 'mismatched v3 protocol is rejected');
}

{
    my $descriptor = Plugins::GuidanceFixture::Plugin::guidance_provider_descriptor_v1();
    $descriptor->{controls} = [{ key => 'identity', type => 'enum', values => ['shared'],
        factory_default => 'shared', host_overridable => 1,
        unavailable_value_fallbacks => { follow => 'not_available' },
        unavailable_value_fallback_tokens => { follow => 'EXAMPLE_FALLBACK' } }];
    like(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), qr/fallback/,
        'fallback targets must be selectable enum values');
    $descriptor->{controls}[0]{unavailable_value_fallbacks}{follow} = 'shared';
    is(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), '',
        'valid provider-defined fallback metadata is accepted');
}

@Slim::Utils::PluginManager::ENABLED = ('Plugins::GuidanceFixture::Plugin');
my $discovery = Plugins::BlissGuidance::Discovery::discover();
is(scalar @{$discovery->{providers}}, 1, 'one provider is discovered');
ok($discovery->{providers}->[0]->{available}, 'valid provider is available');
is($discovery->{providers}->[0]->{provider_id}, 'library-signals', 'provider identity is retained');

my $config = Plugins::BlissGuidance::Discovery::native_spi_config(
    $discovery->{providers}->[0],
    { playcount_influence => -80 },
    { candidate_identity_artifact => { kind => 'eligible-candidate-identities-v1', path => '/trusted/candidates.json', sha256 => ('a' x 64) }, as_of_unix_seconds => 123 },
);
is($config->{id}, 'library-signals-guidance', 'trusted provider factory supplies its native configuration');

my $environment = Plugins::BlissGuidance::Discovery::process_environment(
    $discovery->{providers}->[0],
    { playcount_influence => -80 },
    { candidate_identity_artifact => { kind => 'eligible-candidate-identities-v1', path => '/trusted/candidates.json', sha256 => ('a' x 64) }, as_of_unix_seconds => 123 },
);
is_deeply($environment, { BLISS_GUIDANCE_TEST_TOKEN => 'not-for-wire' },
    'provider launch environment is returned through its separate lifecycle hook');
my $serialized_config = encode_json($config);
unlike($serialized_config, qr/BLISS_GUIDANCE_TEST_TOKEN/, 'native SPI configuration omits environment-variable names');
unlike($serialized_config, qr/not-for-wire/, 'native SPI configuration omits environment-variable values');

my $acquisition;
Plugins::BlissGuidance::Discovery::acquire_artifacts(
    $discovery->{providers}->[0], {}, {}, sub { $acquisition = shift },
);
is_deeply($acquisition->{artifacts},
    [{ kind => 'semantic-evidence-v1', path => '/trusted/evidence.json' }],
    'provider artifacts are acquired through the asynchronous lifecycle hook');
{
    no warnings 'redefine';
    my $released = 0;
    my $lease = {durable=>1, guard=>{}, release=>sub { $released++ }};
    local *Plugins::GuidanceFixture::Plugin::guidance_provider_acquire_artifacts_v1 = sub {
        $_[3]->({available=>1, artifacts=>[{kind=>'semantic-evidence-v1', path=>'/trusted/evidence.json'}],
            artifact_lease_v1=>$lease});
    };
    Plugins::BlissGuidance::Discovery::acquire_artifacts($discovery->{providers}->[0], {}, {}, sub { $acquisition = shift });
    is($acquisition->{artifact_lease_v1}, $lease, 'durable artifact lease remains attached to the acquisition');
    is($released, 0, 'discovery does not release an artifact before a reader starts');
    $lease->{durable} = 0;
    Plugins::BlissGuidance::Discovery::acquire_artifacts($discovery->{providers}->[0], {}, {}, sub { $acquisition = shift });
    ok(!$acquisition->{available}, 'a non-durable provider artifact lease is rejected');
}

my $environment_error;
eval {
    Plugins::BlissGuidance::Discovery::process_environment(
        {
            available => 1,
            module => 'Plugins::GuidanceBadEnvironment::Plugin',
            descriptor => $discovery->{providers}->[0]->{descriptor},
        },
        {}, {},
    );
};
$environment_error = $@;
like($environment_error, qr/^invalid provider process environment/, 'launch-environment failures use a neutral diagnostic');
unlike($environment_error, qr/secret-value-must-not-leak/, 'launch-environment diagnostics redact provider details');

Plugins::BlissGuidance::Discovery::dispatch_log_events(
    $discovery->{providers}->[0],
    [
        { event_version => 'guidance_log_event_v1', level => 'info', phase => 'prepare', event => 'fixture_prepared', provider_id => 'library-signals-guidance' },
        { event_version => 'unknown', level => 'info', phase => 'prepare', event => 'ignored', provider_id => 'library-signals-guidance' },
    ],
    { host => 'fixture-host', job_id => 'fixture-job' },
);
is_deeply(
    [map { $_->{event} } @Plugins::GuidanceFixture::Plugin::LOG_EVENTS],
    ['fixture_prepared'],
    'valid events are dispatched through the optional provider hook',
);
is($Plugins::GuidanceFixture::Plugin::LOG_CONTEXT->{host}, 'fixture-host',
    'provider log hook receives host context');

ok(
    Plugins::BlissGuidance::Discovery::dispatch_log_events(
        { available => 1, module => 'Plugins::GuidanceBadEnvironment::Plugin' },
        [],
        { host => 'fixture-host' },
    ),
    'a provider without a log hook remains compatible',
);

{
    package Plugins::OtherFixture::Plugin;
    our @ISA = ('Plugins::GuidanceFixture::Plugin');
    sub guidance_provider_descriptor_v1 {
        my $descriptor = Plugins::GuidanceFixture::Plugin::guidance_provider_descriptor_v1();
        $descriptor->{provider_id} = 'another-provider';
        return $descriptor;
    }
}
local @Slim::Utils::PluginManager::ENABLED = ('Plugins::GuidanceFixture::Plugin','Plugins::OtherFixture::Plugin');
my $collision = Plugins::BlissGuidance::Discovery::discover();
is(scalar @{$collision->{providers}},2,'native ID collision is visible to the host');
ok(!$_->{available} && $_->{diagnostic} =~ /duplicate native provider ID/,
    'ambiguous native IDs cannot share a session or log routing') for @{$collision->{providers}};
done_testing();
