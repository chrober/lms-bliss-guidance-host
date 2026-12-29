# lms-bliss-guidance-host

Shared, source-only Perl support for Lyrion plugins that consume discoverable
Bliss guidance providers. It is bundled by host plugins; it is not an
installable Lyrion extension and has no settings page of its own.

It provides provider discovery, host/default/job policy resolution, and a
bounded JSONL v2 Perl runtime. On this development branch, discovery also
accepts v3 native provider descriptors and validates their configuration; the
Perl runtime itself does not execute v3. A v3-capable native host handles v3
sessions. Guidance acts on candidates already admitted by the host and does
not replace its eligibility rules or hard constraints.

## Architecture

```mermaid
flowchart LR
    User["Lyrion user"]
    Host["Host plugin"]
    Shared["Guidance host library\nDiscovery, Policy, SettingsModel, Runtime"]
    Provider["Installed guidance provider\nDescriptor, defaults, status, settings page"]
    Native["Optional native provider executable"]
    Spi["Native guidance protocol"]
    Engine["Host music engine"]

    User --> Host
    Host --> Shared
    Shared --> Provider
    Host --> Engine
    Shared -->|Perl runtime: v2| Spi
    Engine --> Spi
    Spi --> Native
    Provider --> Native
```

The provider owns default settings and backend configuration. The host owns
the opt-in switch and sparse per-host overrides. The shared library keeps that
boundary consistent across hosts.

## Discovery, settings, and runtime flow

```mermaid
sequenceDiagram
    participant U as User or job
    participant H as Host plugin
    participant S as Shared host library
    participant P as Provider plugin
    participant E as Host music engine
    participant N as Native provider

    U->>H: Open settings or start a job
    H->>S: Discover enabled providers
    S->>P: Read descriptor, defaults, and status
    P-->>S: Validated provider metadata
    S-->>H: Available providers and effective policy
    H-->>U: Render opt-in controls and source labels

    U->>H: Save explicit host overrides
    H->>E: Submit candidate request
    E->>E: Apply host eligibility and constraints
    E->>N: Prepare and score admitted candidates
    N-->>E: Bounded signals and structured diagnostics
    E-->>H: Selected tracks, selection trace, and provider log events
    H->>S: Dispatch validated events to their owning provider
    S->>P: Invoke optional provider log hook
    H-->>U: Preview, queue action, or localized logs
```

Selecting **Use inherited default** updates only the current form value and
source label; the ordinary Save action is the only persistence action.
Hosts can treat optional provider failures as non-fatal and retain the result
without that provider's guidance when it is unavailable, invalid, slow, or
returns unusable output.

## Provider-owned logging

Native providers can attach bounded `guidance_log_event_v1` objects to prepare
and score diagnostics. The runtime validates their version, level, size, and
count, preserves prepare-before-score order, and invokes the optional
`guidance_provider_log_events_v1` hook on the owning Lyrion provider. Hosts and
native engines transport these objects but do not invent rendered messages.

This keeps log categories and wording provider-owned. It also keeps native
stdout strictly JSONL: diagnostic text never competes with the wire protocol,
and a missing or failing log hook never affects guidance scoring.

## Immutable resource leases (v3 development)

An integration that supplies immutable snapshots must retain them, together
with private artifacts, until the native reader is confirmed reaped. The
shared `ResourceLease` registry compares the exact resource and artifact
descriptors at acquisition and again at launch. It releases a provider-owned
lease only on confirmed `reaped` or `not_started` evidence; an HTTP error,
timeout, missing lifecycle value or failed release retains it.

Both host development branches supply a trusted `register_resource_lease_v1`
callback to generic provider configuration. A provider registers one hash
containing `durable => 1`, a strong `guard` reference, `resources` and
`artifacts` arrays exactly matching its native configuration, and a `release`
callback. The provider owns the underlying durable storage: process exit or a
Lyrion restart must not delete an unsettled resource. Release failures must
throw. The host never serializes the guard or callback into JSON.

A provider offering lease recovery must make recovery cleanup idempotent:
after a crash, its recovery hook and release callback may run again even if a
previous release completed. Verify the exact provider-owned resource and
artifact identities, safely handle an already-removed owned artifact, and never
delete an unrelated or substituted resource. This is necessary because the
provider's cleanup and the host's durable record cannot be one atomic operation.

An acquisition result can also contain `artifact_lease_v1` with `durable`,
`guard` and `release` for provider-owned artifacts. The provider factory
receives it as `provider_artifact_lease_v1` and registers a complete lease
covering the exact native artifact and resource descriptors. Both hosts release
late acquisitions that could not reach a reader. Once a reader may have
started, they wait for explicit lifecycle proof.

Lab's generic path also accepts `register_freshness_lease_v1` with a guard and
`is_current` callback. A provider can opt into one retry with
`retry_without_optional_resource_v1`; the next factory call receives
`omit_optional_resource_v1` in its trusted context. Lab retries only while the
job is live and after the preceding reader is confirmed reaped or not started.
Provider-owned acquisition artifacts remain leased across both attempts. A
timeout or unconfirmed reader is not evidence that a retry or release is safe.
These are local host/provider callbacks, not native SPI messages; support in
other hosts is not implied.

For optimizer integration, `bind_optimizer` may bind a held lease once to a
job ID, provider ID and SHA-256 of the exact request bytes, after those bytes
are written and before launch. `settle_from_optimizer` accepts a complete,
trusted route or bridge result only when that binding matches and exactly one
matching reader is reported `reaped` or `not_started`. The latter requires
explicit proof from the optimizer, not a local inference from an error.
The caller must independently verify the
request bytes, result provenance and completion; a missing result, mismatched
hash, duplicate entry or `unconfirmed` state retains the lease.
Better Call Bliss uses this binding for optimizer jobs; Lab uses its native
mixer's reader lifecycle. Neither host infers safe deletion on restart.
Unconfirmed leases remain retained; hosts can reconcile them when verifiable
completion evidence becomes available. Recovery checks the result through
an exclusively held file handle (a nonblocking lock on Unix, or an exclusive
open via `Win32API::File` on Windows). If a writer still holds the file, the
Windows module is unavailable, or the result lacks matching lifecycle proof,
the lease stays in place.
Provider authors must not treat a timeout or transport failure as proof that
a native reader has exited.

## Provider-neutral presentation

Providers can optionally map standardized listening-history roles to their
declared channels, controls and family IDs with `listening_history_logging`.
Discovery validates those mappings; a host must explicitly implement the
formatter before using them. The mapping itself does not change scoring.

An optional provider descriptor `presentation` maps native channel IDs and
explanation message keys to Lyrion string tokens via `channel_labels` and
`explanations`. The shared `Presentation` helper resolves those tokens through
the host's translation callback and substitutes named `%{parameter}` values.
Unknown tokens or incomplete templates fall back to readable channel IDs and
message keys. Parameters are bounded and sanitized for log output; callers
must still escape the returned text for their output context. Hosts must opt
into this helper when rendering provider results; discovery alone does not
change existing host output.

## Settings UI contract

This repository owns the canonical schema-driven controls that a Lyrion host
vendors unchanged. A provider supplies descriptor metadata; a host supplies a
resolved `guidance_provider_sections` view model. Providers never inject HTML,
JavaScript, CSS, paths, or callbacks into a host page.

For each available provider, the partial renders, in order:

1. provider name;
2. provider-specific **Open <provider> settings** link;
3. **Use this provider** checkbox; and
4. schema-declared controls, only while enabled.

Controls preserve the descriptor's `render_as` value. A `slider` renders the
Material Skin range plus numeric control; a `number` renders only a numeric
input. A host must not infer widget style from the value type.

Each control shows its effective-value source. The reset button appears only
for an explicit host override. Selecting **Use inherited default** changes the
current form value and annotation immediately, without submitting the page;
the ordinary settings Save action is the only persistence action. Explicit `0`
and `false` are valid host overrides, never a request to inherit.

The JavaScript only controls unsaved visibility and reset state. It does not
fetch provider data, start native processes, or submit a settings form.

This repository is the authoritative consolidation target for shared
discovery, policy, and settings UI; it does not introduce a second provider
protocol. [Better Call Bliss](https://github.com/chrober/lms-better-call-bliss)
and [Bliss Mixer Lab](https://github.com/chrober/lms-blissmixer-lab) are current
examples of host plugins using this approach. See the
[`bliss-playlist-guidance-spi`](https://github.com/chrober/bliss-playlist-guidance-spi)
repository for the native protocol and provider contract.
