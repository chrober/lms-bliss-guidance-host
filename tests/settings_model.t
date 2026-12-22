use strict;
use warnings;
use FindBin;
use Test::More;

use lib "$FindBin::Bin/..";

require Plugins::BlissGuidance::SettingsModel;

my $discovery = {
    providers => [
        {
            provider_id => 'z-last',
            available   => 1,
            descriptor  => {
                display_name => 'Z Last',
                settings_uri => 'plugins/ZLast/settings/zlast.html',
                controls => [
                    {
                        key => 'oldest_first_days', type => 'integer', render_as => 'number',
                        minimum => 1, maximum => 3650, step => 1, factory_default => 365,
                        host_overridable => 1, label => 'Age horizon', help => 'Cap age comparison.',
                    },
                ],
            },
            defaults => { oldest_first_days => 365, settings_revision => 7 },
        },
        {
            provider_id => 'library-signals',
            available   => 1,
            descriptor  => {
                display_name => 'Library Signals',
                settings_uri => 'plugins/LibrarySignals/settings/librarysignals.html',
                controls => [
                    {
                        key => 'playcount_influence', type => 'integer', render_as => 'slider',
                        minimum => -100, maximum => 100, step => 1, factory_default => 0,
                        host_overridable => 1, label => 'Play-count influence', help => 'Prefer less-played tracks.',
                    },
                    {
                        key => 'last_played_horizon_days', type => 'integer', render_as => 'number',
                        minimum => 30, maximum => 1825, step => 1, factory_default => 180,
                        host_overridable => 1, label => 'Last-played horizon', help => 'Saturate old play dates.',
                    },
                ],
            },
            defaults => {
                playcount_influence => -80,
                last_played_horizon_days => 180,
                settings_revision => 9,
            },
        },
    ],
};

my $provider_owned_sections = Plugins::BlissGuidance::SettingsModel::provider_sections({
    providers => [{ provider_id => 'example', available => 1,
        descriptor => {controls => [
            {key => 'source', type => 'enum', values => [qw(lastmix api_key)],
                factory_default => 'lastmix', host_overridable => 0},
            {key => 'level', type => 'integer', minimum => 0, maximum => 100,
                factory_default => 25, host_overridable => 1},
        ]}, defaults => {source => 'api_key', level => 25}}],
}, {}, {});
is_deeply([map { $_->{key} } @{$provider_owned_sections->[0]{controls}}],
    ['level'], 'provider-owned source is not offered as a host control');

my $fallback_sections = Plugins::BlissGuidance::SettingsModel::provider_sections({
    providers => [{ provider_id => 'example', available => 1,
        descriptor => {controls => [{ key => 'identity', type => 'enum',
            values => ['shared'], factory_default => 'shared', host_overridable => 1,
            unavailable_value_fallbacks => { follow => 'shared' },
            unavailable_value_fallback_tokens => { follow => 'EXAMPLE_FOLLOW_UNAVAILABLE' },
        }]}, defaults => { identity => 'shared' }}],
}, {providers => {example => {enabled => 1, overrides => {identity => 'follow'}}}}, {});
is($fallback_sections->[0]{controls}[0]{fallback_note_token}, 'EXAMPLE_FOLLOW_UNAVAILABLE',
    'provider-defined fallback explanation reaches the generic host settings model');
my $inherited_fallback_sections = Plugins::BlissGuidance::SettingsModel::provider_sections({
    providers => [{ provider_id => 'example', available => 1,
        descriptor => {controls => [{ key => 'identity', type => 'enum',
            values => ['shared'], factory_default => 'shared', host_overridable => 1,
            unavailable_value_fallback_tokens => { follow => 'EXAMPLE_FOLLOW_UNAVAILABLE' },
        }]}, defaults => { identity => 'shared' },
        status => { effective_default_fallbacks => { identity => 'follow' } } }],
}, {}, {});
is($inherited_fallback_sections->[0]{controls}[0]{fallback_note_token}, 'EXAMPLE_FOLLOW_UNAVAILABLE',
    'an inherited provider default also explains its temporary fallback');
my $explicit_sections = Plugins::BlissGuidance::SettingsModel::provider_sections({
    providers => [{ provider_id => 'example', available => 1,
        descriptor => {controls => [{ key => 'identity', type => 'enum',
            values => ['shared', 'primary'], factory_default => 'shared', host_overridable => 1,
            unavailable_value_fallback_tokens => { follow => 'EXAMPLE_FOLLOW_UNAVAILABLE' },
        }]}, defaults => { identity => 'shared' },
        status => { effective_default_fallbacks => { identity => 'follow' } } }],
}, {providers => {example => {enabled => 1, overrides => {identity => 'primary'}}}}, {});
ok(!defined $explicit_sections->[0]{controls}[0]{fallback_note_token},
    'a host override does not incorrectly inherit the provider fallback notice');

my $host_state = {
    providers => {
        'library-signals' => {
            enabled => 1,
            overrides => {
                playcount_influence => 0,
            },
        },
    },
};

my $sections = Plugins::BlissGuidance::SettingsModel::provider_sections(
    $discovery,
    $host_state,
    {
        host_id => 'bettercallbliss',
        source_labels => {
            host_override => 'Better Call Bliss setting',
            provider_default => 'Provider setting',
            factory_default => 'Provider factory default',
        },
        ui_labels => {
            available       => 'Provider backend is available.',
            unavailable     => sub { return "Provider backend is unavailable: $_[0]"; },
            settings         => sub { return "Open $_[0] settings"; },
            enabled          => 'Use this provider',
            enabled_desc     => 'Enable this provider for this host.',
            origin_prefix    => 'Effective value source:',
            host_origin      => 'Better Call Bliss setting',
            origin_pending   => '(will apply when saved)',
            reset            => 'Use inherited default',
        },
    },
);

is_deeply(
    [ map { $_->{provider_id} } @$sections ],
    [ 'library-signals', 'z-last' ],
    'sections are descriptor ordered by provider ID',
);

my $library = $sections->[0];
ok($library->{enabled}, 'provider enablement is retained');
is($library->{settings_uri}, 'plugins/LibrarySignals/settings/librarysignals.html', 'provider settings URI is retained');
is($library->{settings_link_label}, 'Open Library Signals settings', 'settings link uses provider display name');
is($library->{available_label}, 'Provider backend is available.',
    'provider carries its host-rendered availability label');
is($library->{enabled_label}, 'Use this provider',
    'provider carries its host-rendered enablement label');
is($library->{enabled_desc}, 'Enable this provider for this host.',
    'provider carries its host-rendered enablement help');

my ($playcount) = grep { $_->{key} eq 'playcount_influence' } @{$library->{controls}};
my $grouped_sections = Plugins::BlissGuidance::SettingsModel::provider_sections({ providers => [{
    provider_id => 'example', available => 1,
    descriptor => { controls => [
        { key => 'first', type => 'integer', minimum => 0, maximum => 100, factory_default => 0, host_overridable => 1, group_label_token => 'EXAMPLE_GROUP_A' },
        { key => 'second', type => 'integer', minimum => 0, maximum => 100, factory_default => 0, host_overridable => 1, group_label_token => 'EXAMPLE_GROUP_A' },
        { key => 'third', type => 'integer', minimum => 0, maximum => 100, factory_default => 0, host_overridable => 1, group_label_token => 'EXAMPLE_GROUP_B' },
    ] }, defaults => {},
}] }, {}, {});
is_deeply([map { $_->{group_heading_token} || '' } @{$grouped_sections->[0]{controls}}],
    ['EXAMPLE_GROUP_A', '', 'EXAMPLE_GROUP_B'], 'headings appear once at each provider-declared group boundary');
my $boxed_sections = Plugins::BlissGuidance::SettingsModel::provider_sections({providers=>[{
    provider_id=>'boxed', available=>1, descriptor=>{controls=>[
        {key=>'one', type=>'integer', minimum=>0, maximum=>100, factory_default=>0, host_overridable=>1,
            group_label_token=>'GROUP_A', group_description_token=>'GROUP_A_DESC'},
        {key=>'hidden', type=>'integer', minimum=>0, maximum=>100, factory_default=>0, host_overridable=>0,
            group_label_token=>'GROUP_A', group_description_token=>'GROUP_A_DESC'},
        {key=>'two', type=>'integer', minimum=>0, maximum=>100, factory_default=>0, host_overridable=>1,
            group_label_token=>'GROUP_A', group_description_token=>'GROUP_A_DESC'},
        {key=>'three', type=>'integer', minimum=>0, maximum=>100, factory_default=>0, host_overridable=>1,
            group_label_token=>'GROUP_B', group_description_token=>'GROUP_B_DESC'},
    ]}, defaults=>{},
}]}, {}, {});
is_deeply([map { [$_->{group_box_start} || 0, $_->{group_box_end} || 0] } @{$boxed_sections->[0]{controls}}],
    [[1,0],[0,1],[1,1]], 'boxed groups surround only visible controls and close at each group boundary');
my $mixed_sections = Plugins::BlissGuidance::SettingsModel::provider_sections({providers=>[{
    provider_id=>'mixed', available=>1, descriptor=>{controls=>[
        {key=>'one', type=>'integer', minimum=>0, maximum=>100, factory_default=>0, host_overridable=>1,
            group_label_token=>'GROUP_A', group_description_token=>'GROUP_A_DESC'},
        {key=>'two', type=>'integer', minimum=>0, maximum=>100, factory_default=>0, host_overridable=>1,
            group_label_token=>'GROUP_A'},
    ]}, defaults=>{},
}]}, {}, {});
ok($mixed_sections->[0]{controls}[0]{group_box_end},
    'a boxed group closes before a control without boxed-group metadata');
is($playcount->{effective_value}, 0, 'explicit zero remains an effective override');
is($playcount->{origin}, 'host_override', 'explicit zero has host override provenance');
is($playcount->{origin_label}, 'Better Call Bliss setting', 'host-localized provenance label is used');
is($playcount->{render_as}, 'slider', 'descriptor slider rendering remains a slider');
ok($playcount->{show_reset}, 'overridden control offers inherited-default reset');
is($playcount->{form_id}, 'guidance_library-signals_playcount_influence', 'control has a stable form ID');
is($playcount->{origin_prefix_label}, 'Effective value source:',
    'control carries the host-rendered provenance prefix');
is($playcount->{host_origin_label}, 'Better Call Bliss setting',
    'control carries the host-rendered override provenance');
is($playcount->{origin_pending_label}, '(will apply when saved)',
    'control carries the host-rendered unsaved-state annotation');
is($playcount->{reset_label}, 'Use inherited default',
    'control carries the host-rendered inherited-default action label');

my ($horizon) = grep { $_->{key} eq 'last_played_horizon_days' } @{$library->{controls}};
is($horizon->{effective_value}, 180, 'provider default is the effective inherited value');
is($horizon->{origin}, 'provider_default', 'provider default provenance is retained');
is($horizon->{render_as}, 'number', 'descriptor number rendering stays a number input');
ok(!$horizon->{show_reset}, 'inherited control has no reset action');
is($horizon->{marker_id}, 'guidance_library-signals_last_played_horizon_days_origin', 'control has a stable origin marker ID');

my $legacy_sections = Plugins::BlissGuidance::SettingsModel::provider_sections(
    $discovery,
    $host_state,
    {
        source_labels => {
            host_override => 'Better Call Bliss setting',
            provider_default => 'Provider setting',
            factory_default => 'Provider factory default',
        },
        field_names => {
            enabled => sub { return 'pref_guidance_provider_' . $_[0] . '_enabled'; },
            control => sub { return 'pref_guidance_provider_' . $_[0] . '_' . $_[1]; },
            inherit => sub { return 'inherit_guidance_provider_' . $_[0] . '_' . $_[1]; },
            dirty => sub { return 'dirty_guidance_provider_' . $_[0] . '_' . $_[1]; },
        },
        origin_label_token => sub { return 'HOST_' . uc($_[0]); },
    },
);
my $legacy_control = $legacy_sections->[0]->{controls}->[0];
is($legacy_sections->[0]->{enable_field_name},
    'pref_guidance_provider_library-signals_enabled',
    'host field-name policy keeps the established enablement field');
is($legacy_control->{field_name},
    'pref_guidance_provider_library-signals_playcount_influence',
    'host field-name policy keeps the established control field');
is($legacy_control->{inherit_field_name},
    'inherit_guidance_provider_library-signals_playcount_influence',
    'host field-name policy keeps the established inherited marker');
is($legacy_control->{dirty_field_name},
    'dirty_guidance_provider_library-signals_playcount_influence',
    'host field-name policy keeps the established dirty marker');
is($legacy_control->{origin_label_token}, 'HOST_HOST_OVERRIDE',
    'host supplies its localized origin token without altering policy provenance');
is($legacy_control->{label_token}, undef,
    'descriptor label token is passed through without host-localized substitution');
is_deeply($legacy_control->{enum_values}, [],
    'non-enum controls expose a stable empty enum list to the canonical partial');

my $lastfm_sections = Plugins::BlissGuidance::SettingsModel::provider_sections(
    {
        providers => [{
            provider_id => 'lastfm', available => 1,
            descriptor => {
                display_name => 'Last.fm', controls => [{
                    key => 'artist_mode', type => 'enum',
                    values => [qw(target_share bounded_influence)],
                    option_labels => {
                        target_share => 'GUIDANCE_LASTFM_ARTIST_MODE_TARGET_SHARE',
                        bounded_influence => 'GUIDANCE_LASTFM_ARTIST_MODE_BOUNDED',
                    },
                    factory_default => 'target_share', host_overridable => 1,
                }],
            },
            defaults => { artist_mode => 'bounded_influence', settings_revision => 1 },
        }],
    }, {}, {},
);
is_deeply(
    $lastfm_sections->[0]{controls}[0]{enum_options},
    [
        { value => 'target_share', label_token => 'GUIDANCE_LASTFM_ARTIST_MODE_TARGET_SHARE' },
        { value => 'bounded_influence', label_token => 'GUIDANCE_LASTFM_ARTIST_MODE_BOUNDED' },
    ],
    'enum controls carry provider-declared localized option labels for host renderers',
);

my $invalid_discovery = {
    providers => [
        {
            %{$discovery->{providers}[1]},
            defaults => {
                %{$discovery->{providers}[1]{defaults}},
                last_played_horizon_days => 0,
            },
        },
    ],
};
my $invalid_sections = Plugins::BlissGuidance::SettingsModel::provider_sections(
    $invalid_discovery,
    $host_state,
    {},
);
ok(!$invalid_sections->[0]{policy_valid},
    'an invalid provider default remains visibly diagnosed');
ok(!$invalid_sections->[0]{enabled},
    'an invalid provider policy follows the legacy disabled-controls state');

done_testing();
