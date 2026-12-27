use strict;
use warnings;
use FindBin;
use File::Spec;
use Test::More;

my $root = $ENV{BLISS_PROVIDER_REPO_ROOT};
plan skip_all => 'set BLISS_PROVIDER_REPO_ROOT to the directory containing both host and three provider clones'
    unless defined $root && -d $root;

BEGIN {
    package LocalPreferences;
    sub get { return undef }
    sub init { }
    package Slim::Utils::Prefs;
    sub preferences { return bless {}, 'LocalPreferences' }
    $INC{'Slim/Utils/Prefs.pm'} = __FILE__;
    package Slim::Utils::PluginManager;
    sub enabledPlugins { return () }
    $INC{'Slim/Utils/PluginManager.pm'} = __FILE__;
    package Slim::Web::Settings;
    sub handler { return 1 }
    $INC{'Slim/Web/Settings.pm'} = __FILE__;
}

use lib "$FindBin::Bin/..";
require Plugins::BlissGuidance::Discovery;
require Plugins::BlissGuidance::Policy;
require Plugins::BlissGuidance::SettingsModel;
my $better_call_bliss_discovery = File::Spec->catfile($root, 'lms-better-call-bliss',
    'BetterCallBliss', 'GuidanceProviderDiscovery.pm');
die "missing Better Call Bliss discovery source: $better_call_bliss_discovery"
    unless -f $better_call_bliss_discovery;
require $better_call_bliss_discovery;

sub normalized_source {
    my ($path) = @_;
    open my $fh, '<:raw', $path or die "cannot read $path: $!";
    local $/;
    my $text = <$fh>;
    $text =~ s/\r\n/\n/g;
    return $text;
}
my $canonical_dir = File::Spec->catdir($FindBin::Bin, '..', 'Plugins', 'BlissGuidance');
my $lab_dir = File::Spec->catdir($root, 'lms-blissmixer-lab', 'BlissMixerLab', 'Plugins', 'BlissGuidance');
my $preview_dir = File::Spec->catdir($root, 'lms-better-call-bliss', 'BetterCallBliss', 'Plugins', 'BlissGuidance');
for my $file (qw(Discovery.pm Policy.pm SettingsModel.pm Runtime.pm ResourceLease.pm)) {
    is(normalized_source(File::Spec->catfile($lab_dir, $file)),
        normalized_source(File::Spec->catfile($canonical_dir, $file)),
        "Lab bundles the shared $file used by this test");
}
is(normalized_source(File::Spec->catfile($preview_dir, 'ResourceLease.pm')),
    normalized_source(File::Spec->catfile($canonical_dir, 'ResourceLease.pm')),
    'Better Call Bliss bundles the same reader lifecycle registry as Lab');
is(normalized_source(File::Spec->catfile($preview_dir, 'Policy.pm')),
    normalized_source(File::Spec->catfile($canonical_dir, 'Policy.pm')),
    'Better Call Bliss bundles the shared policy used by this test');
is(normalized_source(File::Spec->catfile($preview_dir, 'SettingsModel.pm')),
    normalized_source(File::Spec->catfile($canonical_dir, 'SettingsModel.pm')),
    'Better Call Bliss bundles the shared settings model used by this test');

my @providers = (
    ['lastfm', 'lms-guidance-lastfm', 'LastFmGuidance', 'Plugins::LastFmGuidance::Provider', 'lastfm_artist_level', 40],
    ['listenbrainz', 'lms-guidance-listenbrainz', 'ListenBrainzGuidance', 'Plugins::ListenBrainzGuidance::Provider', 'listenbrainz_artist_level', 40],
    ['library-signals', 'lms-guidance-library-signals', 'LibrarySignals', 'Plugins::LibrarySignals::Provider', 'playcount_influence', -40],
);

for my $entry (@providers) {
    my ($id, $repo, $dir, $package, $key, $override) = @$entry;
    my $path = File::Spec->catfile($root, $repo, $dir, 'Provider.pm');
    die "missing provider source: $path" unless -f $path;
    require $path;
    no strict 'refs';
    my $descriptor = &{"${package}::guidance_provider_descriptor_v1"}();
    my $defaults = &{"${package}::guidance_provider_defaults_v1"}();
    my $provider = {provider_id=>$id, descriptor=>$descriptor, defaults=>$defaults};
    is(Plugins::BlissGuidance::Discovery::_validate_descriptor($descriptor), '', "$id: actual descriptor is accepted");
    is(Plugins::BetterCallBliss::GuidanceProviderDiscovery::_validate_descriptor($descriptor), '',
        "$id: Better Call Bliss discovery accepts the actual descriptor");
    is($descriptor->{native_spi}{spi_version}, 3, "$id: actual descriptor advertises SPIv3");
    my $disabled = Plugins::BlissGuidance::Policy::resolve($provider,
        Plugins::BlissGuidance::Policy::host_state({}, $id), {});
    ok($disabled->{valid} && !$disabled->{enabled}, "$id: discovery alone does not enable guidance");
    my $resolved = Plugins::BlissGuidance::Policy::resolve($provider,
        {enabled=>1, overrides=>{$key=>$override}}, {});
    ok($resolved->{valid} && $resolved->{enabled}, "$id: shared policy can enable the provider");
    is($resolved->{effective}{$key}, $override, "$id: shared policy applies a host override");
    is($resolved->{origins}{$key}, 'host_override', "$id: shared policy retains override provenance");
    my $inherited = Plugins::BlissGuidance::Policy::resolve($provider, {enabled=>1}, {});
    is($inherited->{effective}{$key}, $defaults->{$key}, "$id: another host independently inherits the provider value");
    if ($id eq 'library-signals') {
        my $acquired;
        &{"${package}::guidance_provider_acquire_artifacts_v1"}({},{
            candidate_identity_artifact=>{kind=>'eligible-candidate-identities-v1',
                path=>'/private/candidates.json', sha256=>'a' x 64}
        },sub { $acquired=shift });
        ok($acquired->{available} && !$acquired->{artifact_lease_v1},
            'file-backed host preparation keeps the existing inventory under host ownership');
        $INC{'Plugins/LibrarySignals/Provider.pm'} = $path;
        my $settings = File::Spec->catfile($root, $repo, $dir, 'Settings.pm');
        require $settings;
        my $provider_groups = Plugins::LibrarySignals::Settings::_settings_groups($descriptor, $defaults, {});
        my $host_sections = Plugins::BlissGuidance::SettingsModel::provider_sections(
            {providers=>[$provider]}, {providers=>{$id=>{enabled=>1}}}, {});
        my @provider_controls = grep { !defined($_->{host_overridable}) || $_->{host_overridable} }
            map { @{$_->{controls}} } @$provider_groups;
        my @host_controls = @{$host_sections->[0]{controls}};
        my $layout = sub { [map { [map { defined($_) ? $_ : '' }
            @{$_}{qw(key group_label_token group_description_token render_as)}] } @_] };
        is_deeply($layout->(@host_controls), $layout->(@provider_controls),
            'Library Signals provider and host use the same declaration for shared control layout');
    }
    {
        no warnings 'redefine';
        local *{"${package}::_provider_status_for_source"} = sub { return {available=>1,program=>'/trusted/provider'} };
        local *{"${package}::guidance_provider_status_v1"} = sub { return {available=>1,program=>'/trusted/provider'} };
        local *{"${package}::_graph_store_path"} = sub { return '/private/graph.sqlite' };
        local *{"${package}::_legacy_cache_path"} = sub { return '/private/cache.json' };
        local *{"${package}::_library_db_path"} = sub { return '' };
        local *{"${package}::_persist_db"} = sub { return '/private/persist.db' };
        my $config = &{"${package}::guidance_provider_native_spi_config_v1"}(
            {}, {as_of_unix_seconds=>1000, candidate_identity_artifact=>{
                kind=>'eligible-candidate-identities-v1', path=>'/private/candidates.json', sha256=>'a' x 64},
                lastfm_relations_artifact=>{kind=>'resolved-lastfm-evidence-v1',
                    path=>'/private/evidence.json', sha256=>'b' x 64}});
        is(Plugins::BlissGuidance::Discovery::_validate_native_config($descriptor, $config), '',
            "$id: real native configuration is accepted by the shared host");
        is(Plugins::BetterCallBliss::GuidanceProviderDiscovery::_validate_native_config($descriptor, $config), '',
            "$id: real native configuration is accepted by Better Call Bliss");
        if ($id eq 'lastfm') {
            local *{"${package}::guidance_provider_defaults_v1"} = sub { return {%$defaults, source=>'api_key'} };
            my $direct = &{"${package}::guidance_provider_native_spi_config_v1"}({}, {});
            is($direct->{options}{acquisition_mode}, 'direct', 'Last.fm API Key chooses direct acquisition');
            is(Plugins::BlissGuidance::Discovery::_validate_native_config($descriptor, $direct), '',
                'Last.fm API Key configuration is accepted by the shared host');
            is(Plugins::BetterCallBliss::GuidanceProviderDiscovery::_validate_native_config($descriptor, $direct), '',
                'Last.fm API Key configuration is accepted by Better Call Bliss');
        }
    }
}

done_testing();
