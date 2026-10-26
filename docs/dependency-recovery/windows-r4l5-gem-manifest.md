# Ruby4Lich5 gem recovery manifest

`Lich::GemCheck` reads `R4L5-gem-manifest.json` on every Windows startup,
before application dependency activation. Ruby4Lich5 publishes one manifest per
Windows platform, and the default location follows the running Ruby's platform
(`DependencyRecovery.default_manifest_url`):

| Platform | Release asset |
|---|---|
| `aarch64-mingw-ucrt` (native Windows ARM64 Ruby) | `R4L5-gem-bundle-aarch64-mingw-ucrt` |
| every other platform (x64, x86, and any runtime without its own manifest) | `R4L5-gem-bundle-x64-mingw-ucrt` |

A runtime without its own manifest still reads the x64 one, finds no target for
itself and takes the unsupported-runtime fallback (a plain missing-gem check),
rather than failing on a missing URL. `LICH_GEM_MANIFEST_URL` overrides the
default on every platform, for development and testing. The saved copy used
when the manifest can't be fetched is tied to the URL it came from, so a
different URL never reuses it.

The manifest is an allow-list, not a dependency resolver. Every recoverable
gem must be mapped to a specific package or ordered bundle unit. Lich accepts
only the exact Ruby ABI and platform of the running runtime, HTTPS URLs, and
lowercase SHA-256 digests in `sha256:<hex>` form.

## Shared Windows version contract

`Gemfile` and `Gemfile.lock` at an explicitly selected full lich-5 commit are
the version authority for non-GTK Windows packages, including transitive
dependencies. Ruby4Lich5 owns GTK versions and packaging. The producer vendors
`lib/runtime_gem_contract.rb` from that commit; the reader uses static Gemfile
declarations and lock checksums without evaluating Gemfile plugins or running
Bundler. Default and profanity roots apply to Windows. Development, VS Code
and GTK groups do not enter this version contract. Unsupported dynamic runtime
declarations fail the check and require an explicit reader update.

The Windows target's `contract` object has `schema: 2`, `lich5_commit` (40
lowercase hex characters), `gemfile_sha256`, `lock_sha256`, `promotable: true`,
`overrides: {}`, `windows_contract_sha256`, and `ruby_inventory`. All three
digests are bare lowercase SHA-256 hex strings. The raw file digests identify
the producer input bytes for provenance; they are not consumer eligibility gates. `ruby_inventory` records
`ruby_version`, `ruby_abi`, `platform`, and a `gems` mapping. Each supplied gem
records `version` and `dependencies` (a name-to-requirement-array mapping).
Its `gems` are floors, not the build Ruby's exact inventory: Ruby4Lich5 takes
them from the RubyInstaller release of this repository's `REQUIRED_RUBY`
(RubyInstaller 4.0.0-1 for `REQUIRED_RUBY = '4.0'`, on both x64 and ARM64),
the oldest Ruby Lich accepts. `ruby_version`, `ruby_abi` and `platform` stay
the build installer's, because `check_r4l5_contract.rb` requires the
provenance `ruby_installer_version` (for example `4.0.9-1`) to be that
`ruby_version` plus a RubyInstaller build suffix. The
build installer's exact capture, measured before application gems are
installed, is published next to it as `measured_ruby_inventory` for
provenance; Lich does not read it. The floors only rise when `REQUIRED_RUBY`
does; see Ruby4Lich5's `docs/RUBY-FLOORS.md`. Contracts built before that
change carry the build installer's exact capture as `ruby_inventory`, so
their floors are that patch's versions.
Supplied versions are checked against dependency requirements and differences
from the lock are reported; those gems are not shipped to hide a difference.
The reader selects the UCRT variant before a generic Ruby variant, so Windows
sqlite3 uses its upstream binary and excludes source-only mini_portile2.

The contract also carries producer-owned `build_roles.gtk`, an array of package
names in the tested GTK build role. Listed packages are exempt from the consumer
lock version/checksum comparison because Ruby4Lich5 owns that role's versions.
Non-GTK packages reached only through GTK remain lock-governed unless explicitly
assigned to that producer-owned role. The exemption does not bypass unit shape,
RubyInstaller-supplied package exclusion, manifest/contract digest checks or
installer provenance verification. Packages outside the role retain exact lock
version enforcement.

`.github/scripts/check_r4l5_contract.rb` checks all non-GTK Windows closure versions
against the served recovery manifest and requires a matching installer
predecessor. The published `installer-provenance.json` must carry
`runtime_contract_sha256` (the canonical contract digest from
`Lich::RuntimeGemContract.digest`), `recovery_manifest_sha256` (the exact served
manifest bytes), `ruby_installer_version`, and `installer_sha256`. The three
digests use bare lowercase hex. `ruby_installer_version` must be a
RubyInstaller release (`X.Y.Z-N`) whose Ruby equals the contract's
`ruby_inventory.ruby_version`. Existing installer provenance fields remain.
`--installer PATH` also verifies the executable before release attachment.
`--manifest PATH --provenance PATH` supports offline validation. This is a
build/release check; it does not install gems or change startup recovery.

The CI contract job always reports and is included in `ci-gate`.
All PRs intentionally check the live contract, including unrelated changes:
unavailable or nonconformant accepted recovery keeps the aggregate check red
until the producer handoff is restored. There is no path-filter exemption.
Stable and prerelease workflows recheck before Release Please can write, and
verify the downloaded installer before attaching it. Manual asset rebuilds check the
target tag's Gemfile and lock before uploads, using the workflow checkout's
checker. Skipping installer attachment does not bypass the recovery check.
Only draft tags with supported static declarations and a Windows projection
matching the currently accepted contract are eligible. Pre-contract or
incompatible older tags are intentionally unsupported by this workflow; there
is no bypass input. A compatible older tag can still pass, so eligibility is
not determined by the tag's age alone. The workflow rejects a non-draft release
before checking its contract, and both checks precede all asset writes.

Release order: prepare the candidate lock, have an administrator select its
full SHA in Ruby4Lich5, promote tested recovery and publish its matching tested
installer, then rerun the lich-5 check before accepting/releasing the consumer.
The effort-3 producer PR requires Ruby4Lich5 PR #47 to merge first. The consumer
PR must wait for that producer's accepted recovery and installer. PR activity
does not dispatch privileged producer work.

The producer validates the selected candidate SHA explicitly. Both producer and
consumer compute `RuntimeGemContract#windows_contract_digest` with the
`ruby_inventory` floors (never `measured_ruby_inventory`), producer `build_roles`, and the flattened candidate-applicable
recovery-unit member names as `advertised_members` (after strict range selection
when ranges are present). The method hashes a versioned Windows projection:
normalized runtime root requirements, relevant selected Windows lock packages
(including checksums and normalized dependency requirements), supplied-gem
resolution and the `ruby_inventory` floors. Relevant packages include runtime
closure packages and advertised GTK-only non-GTK lock members. Producer-owned GTK
role members remain exempt from lock pinning. Unused development entries,
non-Windows variants and source comments do not enter eligibility. Changing an
applicable version, checksum or requirement does change eligibility even when the
old selected version would still satisfy a changed requirement.

Schema 2 requires this semantic digest and retains the full candidate SHA and raw
Gemfile/lock hashes for provenance. A normal merge or dev-only edit may change
consumer bytes without changing eligibility. `--candidate-sha SHA` still requires
the selected producer identity. Schema 1 contracts are rejected rather than
silently reinterpreted: the paired Ruby4Lich5 #48 producer change must vendor this
reader, emit schema 2 and its digest, and preserve provenance/installer binding.
Publish matching accepted recovery and installer before clearing consumer gates.
Do not add equality with the superseded main lock to producer promotion:
supported consumers retain coverage/recovery gates while the selected candidate
supplies new exact versions. This avoids a circular handoff.

Single-package units that require no local build use original rubygems.org
files and lock digests. Complete multi-package closures retain the ZIP
exception. Built/repacked packages have new digests tied to producer smoke
evidence. The installer must acquire both kinds from the accepted artifact
map rather than assume every file remains in the smaller ZIP. Any diagnostic
or override build is unpromotable, even if its versions happen to match.

## Startup version enforcement

The accepted manifest is Windows startup version policy. The static shared
reader reads selected Gemfile declarations without evaluating plugins or needing
a shipped lockfile. Current WebUI startup checks only default runtime roots;
it does not request GTK recovery. `--no-gui` and its legacy alias `--no-gtk`
suppress the WebUI launcher, not dependency validation. The build-time non-GTK
contract still includes the profanity group independently of these launch-time
groups.

Lich validates every unit in the applicable ABI/platform target before selecting
required roots and their complete recovery closures. Every selected package's
startup floor is its `minimum` when present and otherwise its `version` (see
[Package minimum](#package-minimum)). An installed-only RubyGems resolver checks the declared
requirements, closure floors and package platforms, then Lich explicitly
activates and verifies the selected versions. Eligible newer installations remain
eligible; an already active accepted newer version is retained. RubyInstaller-
supplied roots must satisfy both their inventory floor and the Gemfile;
an unavailable supplied version requires reinstalling Ruby4Lich5. Startup
then stops with one error naming every supplied gem below its floor (its
installed and active versions, the floor and any Gemfile requirement) and
what to do. The inventory's `ruby_version` is the Ruby the accepted
Ruby4Lich5 build ships, so a Ruby older than it is told "Install Ruby4Lich5,
which currently ships Ruby X.Y.Z". On that Ruby or a newer one, a gem below
its floor means a damaged or downgraded install, so the message says
"Reinstall" instead. The failure entry's dependency table marks those gems
`BELOW FLOOR` instead of `OK`.

When the running Ruby is an older patch than the inventory's `ruby_version`,
a supplied gem below its floor whose installed (and any active) version still
satisfies the Gemfile does not stop startup: its resolver requirement falls
back to the Gemfile's, and the start's Lich debug log records it under the
recommended-update heading. On that Ruby or newer, a gem below its floor
still stops startup, since it means a broken or downgraded install. While
the floors come from the oldest Ruby Lich accepts, every accepted patch
ships at least the floors, so a gem below its floor is a downgrade there
too. The relaxation covers floors an accepted patch never shipped: a
contract whose floors are the build Ruby's exact capture, or a manifest
whose floors follow a later `REQUIRED_RUBY` than the running Lich release's.

A target may set an optional `minimum_ruby_version`: a canonical release
version (no prerelease, no surrounding whitespace). Lich stops a Ruby older
than it and names the Ruby to install. It is the only way a manifest
requires a newer Ruby; the inventory floors never do. A malformed value is
an invalid policy. The release contract check rejects a value above the
inventory's `ruby_version`, and the pre-publication startup check judges the
served floors as a start on that Ruby, not on the host's. That check
models every supplied gem at exactly its floor, so the host Ruby could not
relax a floor there, but a valid `minimum_ruby_version` above an older host
Ruby would fail it. Older Lich releases ignore the key.

A working older gem triggers repair even when no gem is missing. If an older
version is already active, merely installing a fixed copy does not permit
startup to continue. Lich requests one native consent decision for all affected
complete units before downloading artifacts or changing the runtime. Refusal,
missing confirmation UI or the two-minute consent timeout stops startup and
records the reason in `temp/lich5-missing-gems.log`.

Manifest lookup and parsing have a 30-second total deadline and a 5 MiB limit.
The complete staging transaction has a separate 300-second total budget for all
unit downloads, extraction and checksum verification. This bounds startup work;
it is not a claim that every supported connection can transfer any closure in
that time. No measured bundle-size or minimum-throughput guarantee is asserted.
Timeout stops before runtime writes or helper launch, removes partial staging,
and reports network retry guidance without an installer link. The next launch
starts a new workspace, so a persistently slow connection may hit the cap again;
use a faster connection or request a reviewed budget/package-sizing adjustment.
Per-connection/read limits also apply. Invalid declarations or invalid policy
stop Windows startup with an explicit error. A valid manifest without a target
for this Ruby and platform uses the plain missing-gem check.

An unreachable manifest is different: a network failure (for example GitHub's
release CDN answering `618 jwt:expired`) says nothing about whether the
installed gems are acceptable. Startup handles it in this order:

1. The fetch is retried once, after a short pause, within the same manifest
   time budget. The retry gets a newly signed release-asset redirect. A body
   that ended early counts as a network failure and is retried too: one
   shorter than its `Content-Length`, an empty one (headers and then a closed
   connection), or a compressed body that is damaged or cut short. The fetch
   asks for the manifest uncompressed (`Accept-Encoding: identity`); a body a
   server compresses anyway (gzip or deflate) arrives as sent, is checked
   against its `Content-Length` and is then decoded in full, so a cut stream
   fails to decode rather than yielding part of the JSON. A body in an
   encoding Lich cannot decode also counts as a failed download. An empty
   published manifest is therefore treated as a failed download. Client errors
   such as 404 are not retried, and a complete but malformed manifest is
   invalid policy.
2. A start whose live manifest startup accepts (the policy check passes and
   the selected gems activate) saves it to
   `DATA_DIR/r4l5-gem-manifest.cache.json`: raw bytes, source URL, Lich
   version, SHA-256 and fetch time, written atomically; a failed write is
   ignored. A manifest that startup rejects, or that needs a repair, never
   replaces the saved copy; after a repair, the next start saves it. When the
   fetch fails, the saved copy is used if it is for the same manifest URL and
   the same Lich version, and its digest matches. It goes through the same
   validation, and its accepted versions are enforced and activated as usual.
   The log records that the saved copy was checked and when it was fetched,
   including when that check stops startup. A copy saved by another Lich
   version is not used: it was accepted for that version's Gemfile, so the
   first start after an update during an outage takes step 3.
3. With no usable saved copy, startup applies the plain missing-gem check,
   as for an unsupported target, and the debug log records that accepted
   versions were not checked.

Neither fallback repairs. A repair is planned only from a live manifest, so
when one is needed, startup stops with the retry guidance. Invalid policy never
falls back to the saved copy, and repair planning (`recovery_plan`, such as the
sqlite3 load repair) always uses a freshly fetched manifest.

A missing transitive dependency in an otherwise accepted installed gem is a
local installation failure: repair or reinstall Ruby4Lich5, then retry. It is
reported separately from unreachable policy, missing server coverage and
incompatible accepted versions. Lich does not download an unlisted dependency
to conceal a damaged installation. Genuine requirement conflicts remain policy
compatibility failures and retain maintainer guidance.

### Developer bypass

`--bypass-gemcheck`, or `LICH_BYPASS_GEMCHECK` set to anything but empty, `0`,
`false`, `no` or `off`, skips the startup gem check on every platform. It also
skips the sqlite3 and gtk3 load repairs in `lib/init.rb`. Neither checks, pins
or repairs gems: normal RubyGems version resolution applies, and a missing gem
raises its `LoadError` where it is required. The few built-in
loaders that use `Lich::Util.install_gem_requirements` (for `ffi`, `os` and
`kramdown`) still install a missing gem. A launch with only the flag still opens
the GUI launcher. The flag carries over only to sessions Lich starts directly,
such as those the GTK and WebUI launchers start through `SessionLauncher`; the
variable reaches them through the environment. A session Saga starts gets
neither from Lich's command line: Saga builds its own. Set the variable instead,
which works only if Saga passes its environment to the Lich it starts. Startup prints a warning and records it in
the debug log. Use it while changing dependencies before the Gemfile and this
manifest agree, not for normal play.

### Package minimum

A package may carry an optional `minimum` next to its `version`:

```json
{ "name": "redis-client", "version": "0.26.0", "minimum": "0.25.0",
  "filename": "redis-client-0.26.0.gem", "sha256": "sha256:..." }
```

`version` stays the exact version a repair installs. `minimum` is the lowest
installed version startup accepts without a repair. It shares the package's
platform; it has no platform of its own. A missing `minimum` means
`minimum == version`, which is the strict behavior described above. When the
key is present it must be a release version (not a prerelease) written in
canonical RubyGems form, so `Gem::Version.new(minimum).to_s == minimum`, and no
higher than `version`. A blank or padded string (`" "`, `" 2.10.1"`,
`"2.10.1\n"`) or one RubyGems rewrites (`"2.10.1-1"` becomes `2.10.1.pre.1`) is
rejected. A prerelease minimum is rejected because startup requirements are
releases, so startup could never run on an installed prerelease. Otherwise the
policy is invalid and startup stops as for any other invalid policy. The
release contract check rejects the same shapes, and also units that give one
lock-checked package different minimums.

The effective minimum is part of a package's identity. Two selected units that
carry the same package with different minimums are conflicting identities
(`InvalidPolicyError`). Minimums are compared by version value, and an absent
minimum counts as `version`, so an absent minimum, `"2.10.2"` and `"2.10.2.0"`
for version 2.10.2 are the same package. The release contract check compares
minimums the same way.

Startup then sorts each package into one of three tiers:

- **Needed** (below `minimum`, wrong platform (see below), or an older or
  wrong-platform version already active): the existing consented repair runs for every unit containing a
  needed package, then Lich restarts (a session is relaunched; a one-shot
  command is not, see the recovery transaction below). The repair installs each package of
  those units at its `version`, so a package of the same unit that was only
  recommended is upgraded with it. A unit with only recommended packages is
  not added to this repair; the conflict fallback below can still repair one.
- **Recommended** (the installed version startup selects is at or above
  `minimum` but below `version`): log-only. Lich starts immediately on the
  installed version with no dialog, no wait and no repair attempt, and writes
  a short entry to that start's Lich debug log (`temp/debug-*.log`):

  ```
  [time]: info: Lich5 GemCheck recommended update
    Started on installed gems older than the accepted version but at or above its minimum.
    The accepted versions are installed by the next gem repair; nothing is required now.
      - redis-client: installed 0.25.0, accepted 0.26.0 (minimum 0.25.0), redis bundle
  ```

  GemCheck runs before the debug log opens, so it queues the entry and
  `init.rb` writes it once the log exists. Each start has its own debug log
  and Lich prunes old ones, so the entry is written on every such start.

- **Current** (`version` or an eligible newer version is installed): as before.

A package's installed copy normally counts only when its platform matches the
manifest's (the R4L5 build, such as `x64-mingw-ucrt`). A build for another
platform this runtime can load, usually a `ruby`-platform gem the user
compiled with `gem install` or `gem update`, also counts when its version is
**strictly newer than `version`** (not merely at `minimum`) and its native
extension finished building. Startup keeps that newer gem instead of
repairing it down to the accepted build. At `version` itself the R4L5 build is
still required, because Ruby4Lich5 patches the GTK stack, unless the package
carries `"self_build_equivalent": true`. The flag is meant for packages
Ruby4Lich5 builds from unchanged upstream source (such as `ox` and `curses`);
until Ruby4Lich5 emits it, no served package carries it and the strict rule
applies everywhere. With the flag, a self-built copy at `version` counts too,
under the same conditions as a newer one (a loadable platform and a finished
native extension), and only when no other package of its units depends on it,
judged from the installed gemspecs. At `version` an exact pin no longer
separates a self-built copy from the R4L5 builds, so a flagged glib2 beside an
R4L5 gtk3 that pins it is still repaired. Lich checks only that direction.
A flagged package that itself depends on a unit-mate whose R4L5 build bundles
DLLs (a flagged gtk3 over an R4L5 glib2) would start mixed, so Ruby4Lich5
must not flag such a package; a consumer check for it would also repair a
flagged sqlite3 over an R4L5 `mini_portile2`, which is safe. The flag must be
`true` or `false`; anything else is an invalid policy. It is part of a
package's identity, so two units that disagree on it conflict, and the
release contract check rejects lock-checked packages whose units disagree.
An absent flag keeps the strict behavior, and older Lich releases ignore it. Ruby-GNOME pins one
exact version across its gems, so a strictly newer self-built gtk3 only
resolves with equally new self-built glib2 and the rest of the stack, never
with an R4L5 build. If the self-built gems cannot resolve together (a
self-built gtk3 4.4.0 without glib2 4.4.0, say), startup decides again as if
only R4L5 builds counted: it uses them, or repairs to them. It also does so
when a package `minimum` turns that failure into a repair: if the R4L5 builds
alone need no repair, or repair different units, startup uses that decision,
so it never repairs a unit the R4L5 builds did not need. When the self-built
gems and every package outside the repaired units resolve together, a repair
another unit needs (a same-version self-built ox without the flag, say)
repairs only that unit,
and a complete self-built GTK stack is neither listed as missing nor repaired.
A self-built glib2 beside an R4L5 gtk3, which pins glib2 exactly, does not
resolve, so both units are repaired at once.

A self-built copy is only considered when every other package of its unit
that depends on it pins it exactly (`= version`), judged from the installed
gemspecs. **cairo** is the exception in the GTK unit: cairo-gobject requires
`cairo >= 1.16.2`, so a newer self-built cairo next to the R4L5 cairo-gobject
is ignored and the R4L5 cairo is used (or repaired to). The reverse mix, a
newer self-built Ruby-GNOME stack (glib2, cairo-gobject, gtk3 and the rest)
over the R4L5 cairo, is kept. Standalone packages such as `ox` and `curses`,
which no other package of their unit depends on, are kept when strictly newer,
and also at `version` when their package carries the flag.

If a kept self-built gtk3 or sqlite3 then fails to load, the existing
load-failure repair in `init.rb` installs the R4L5 build and moves the
self-built copy aside. A copy outside the runtime's gem home is not moved: the
repair stops and names it (see Recovery transaction). Other native packages
(for example `ox` and `curses`) have no load-failure repair, so a self-built
copy that builds but cannot load stops startup until the user reinstalls it or
reruns the Ruby4Lich5 installer.

Resolution and activation use the minimums as floors and keep the resolver's
existing preference: the highest acceptable installed version, or the version
already active. If the accepted version is installed alongside an older
acceptable one, it is selected and nothing is recommended.

On the same installed gems, a lower floor never turns a repairable state into
a startup failure. This holds for each installed state, not across a history of
starts: a repair deferred at one start can leave the next start in a state the
strict policy would never have reached. If the
installed gems cannot be resolved at the minimums (for example, an installed
newer `redis` requires `redis-client >= 0.26` while `redis-client` 0.25 meets
its minimum), Lich raises the floors of the units named by the failure to their
`version` and repairs those units. If that names no package below its version,
Lich decides exactly as with no minimums: a repair where some package is below
its version, otherwise today's local-installation or policy error.

The fallback can repair a unit that has nothing below its minimum, when the
resolver names it in the failure. It handles one resolver failure per start, so
a sequence of starts can need more consented repairs and restarts than the
strict policy would, and some such sequences still end in a policy error. One
example: a deferred unit whose installed newer dependent pins another member
exactly (`=`) can leave every later start with the policy error where the strict
policy would have repaired it at the first start.

`StartupPolicyCompatibility` checks every supported client at both the
`version` floors and the `minimum` floors, so a producer cannot publish a
minimum that a supported client's declared requirements reject. A failure at
the `version` floors keeps its existing message; one only at the minimums
reports `served package minimums cannot supply a complete startup`.

Lich releases without `minimum` support (5.24.x and earlier) do not read the
key: their package validation checks only `name`, `version`, `filename` and
`sha256`, and their identity comparison ignores it. They keep treating
`version` as the floor, the stricter direction, so publishing a `minimum` does
not change how they start. A manifest without any `minimum` behaves exactly as
before on every Lich release.

### Which log an entry goes to

- **`temp/lich5-missing-gems.log`** holds only starts that do not continue:
  a failure dialog, a declined or timed-out consent, a consented repair that
  exits or restarts Lich, and a failed native replacement helper. Each entry
  records the Lich version, Ruby description, Ruby executable path, gem home
  and working directory. Past 1 MiB, only the newest whole entries within the
  last 256 KiB are kept.
- **The Lich debug log** (`temp/debug-*.log`) holds everything noted on a
  start that continues, such as the recommended entry above.
- A start can stop after GemCheck queued a note and before `init.rb` writes
  it, for example when activation fails or a later `sqlite3` or `gtk3` load
  alerts. The missing-gems entry for that stop then carries the queued notes
  under "Noted earlier in this start", and they are not written again.
- A start that stops without an alert before `init.rb` writes the notes (an
  uncaught exception such as a failed `require 'ox'`, or an early `exit` such
  as the archaic `lich.sav` check) writes them from an exit hook that
  `lich.rbw` registers right after the gem check. That entry is headed "start
  stopped before the Lich log opened" and records the exception, if any.
- If `TEMP_DIR` itself cannot be written, for example when the debug log
  cannot be opened, the notes are lost along with the entry: both logs live
  there.

## Supported-client policy retention

Promotion must preserve startup compatibility for every explicitly supported
client revision, including clients that require reachable accepted policy.
Preserve each client's roots, manifest schema, target ABI/platform and
requirements.
A new client declaration or dependency floor must not silently withdraw policy
coverage or invalidate requirements for a still-supported older client. Retain
that client's compatible policy and recovery coverage until maintainers explicitly
retire support; a new producer candidate alone does not retire an older client.
No minimum supported version or retirement date is selected here.

Producer acceptance must exercise each supported revision's own startup-policy
implementation with its declarations and the proposed manifest. Running all
historical declarations through the newest reader is insufficient. Clients that
predate online startup policy require their pinned legacy recovery checks rather
than a claim that they implement the new policy. The paired producer enforcement
belongs in Ruby4Lich5 #50; this consumer documentation does not establish that
those per-version acceptance runs have passed.

## Recovery transaction

After consent, all selected artifacts are staged and hash-verified under Lich's
`temp` directory before a runtime write. Required version repairs are forced and
always finish after Lich exits, including pure-gem repairs and direct native
`.gem` downloads. One hidden `rubyw.exe` helper handles the complete transaction
after the original process exits. It backs up replaced variants in the runtime
gem directory, installs and verifies exact accepted packages, and probes
sqlite3/GTK entry points in a fresh bounded process when present. For a session
it then relaunches the original Lich command and arguments, and startup selects
and verifies accepted versions in the new process. The relaunch arguments leave
out any password (`--password=VALUE`, or `--password`, `--master-password` or
`-mp` followed by a value; `GemCheck.relaunch_arguments`): a failed replacement
keeps its work directory, payload included, for rollback and diagnosis, and
another process can read the relaunched command line. The session logs in from
its saved entry, so nothing it needs is lost. For an account, data or
session-query command (`Lich::Common::CLI::OneShotCommands`) nothing is
relaunched and its arguments are never written to the payload: Lich prints a
message saying the command did not run and exits 1, and the user runs it again
once the repair has finished. GemCheck makes that decision
(`GemCheck.relaunch_after_repair?`), and the consent prompt says which applies. Existing newer packages are retained. Failed installation rolls
back moved files and stops without relaunching. An unwritable gem home reports
an error rather than continuing with an older version.

No second permanent GTK tree or user `GEM_HOME` is used. Staging is removed after
direct recovery or after the replacement helper completes. This policy does not
remove old Ruby installations or user-added gems.

The helper only moves files inside the runtime's gem home. A copy of a repaired
package in another gem directory, such as the per-user one that
`gem install --user-install` fills (`~/.local/share/gem/ruby/<version>`), is
left in place by the accepted-version repair at startup: the accepted copy is
installed into the gem home, and startup then chooses among the copies by its
normal version and platform rules. The post-repair check counts only copies in
the gem home. A load-failure repair stops instead, naming the outside copy
(`installed gem path is outside Ruby runtime`), because that copy may be the one
that failed to load and startup could select it again; the player removes it and
starts Lich. So does any repair when the gem home is a player-set `GEM_HOME` and
the Ruby installation's own gem directory holds a copy.

Release order: accepted recovery artifacts and a matching installer must already
be available before this runtime change is released. Only clients that receive
this Lich update gain version enforcement; older clients continue to need the
recorded Ruby4Lich5 reinstall guidance. The producer's vendored static reader
must match the selected Lich candidate when building a new contract.

Other platforms retain their existing recovery paths: macOS may consent to
private non-GTK [Bundler recovery](macos-bundler-recovery.md), while Linux uses
its existing missing-gem notice. Neither fetches Windows policy at startup.
Neither graphical startup nor the script-local compatibility shim requires
native GTK. Terminal, `DISPLAY` and cron state do not implicitly select a
headless launch.

The schema example below retains a historical GTK ZIP unit to illustrate ordered
native-suite replacement. That recovery mechanism still exists, but the unit is
not requested by current startup. Example digests are placeholders, not usable
release checksums or a statement that the listed assets are current.

```json
{
  "schema": 1,
  "targets": [
    {
      "ruby_abi": "4.0",
      "platform": "x64-mingw-ucrt",
      "units": [
        {
          "id": "sqlite3",
          "members": ["sqlite3"],
          "artifact": {
            "url": "https://rubygems.org/downloads/sqlite3-2.10.2-x64-mingw-ucrt.gem",
            "filename": "sqlite3-2.10.2-x64-mingw-ucrt.gem",
            "sha256": "sha256:<64-lowercase-hex-characters>",
            "archive": "gem"
          },
          "packages": [
            {
              "name": "sqlite3",
              "version": "2.10.2",
              "filename": "sqlite3-2.10.2-x64-mingw-ucrt.gem",
              "sha256": "sha256:<64-lowercase-hex-characters>"
            }
          ],
          "install_order": ["sqlite3"]
        },
        {
          "id": "gtk3-runtime",
          "members": ["glib2", "gobject-introspection", "gio2", "cairo", "cairo-gobject", "pango", "gdk_pixbuf2", "atk", "gdk3", "gtk3"],
          "artifact": {
            "url": "https://github.com/elanthia-online/Ruby4Lich5/releases/download/R4L5-gem-bundle-x64-mingw-ucrt/R4L5-gem-bundle-x64-mingw-ucrt.zip",
            "filename": "R4L5-gem-bundle-x64-mingw-ucrt.zip",
            "sha256": "sha256:<64-lowercase-hex-characters>",
            "archive": "zip"
          },
          "packages": [
            {
              "name": "glib2",
              "version": "4.3.6",
              "filename": "glib2-4.3.6-x64-mingw-ucrt.gem",
              "sha256": "sha256:<64-lowercase-hex-characters>"
            },
            {
              "name": "gtk3",
              "version": "4.3.6",
              "filename": "gtk3-4.3.6-x64-mingw-ucrt.gem",
              "sha256": "sha256:<64-lowercase-hex-characters>"
            }
          ],
          "install_order": ["glib2", "gtk3"]
        }
      ]
    }
  ]
}
```

The historical GTK example is abbreviated only for readability. An actual native
suite must list its complete tested closure in dependency order. ZIP package filenames must be at
the archive root, and `install_order` must name every package exactly once.

Lich extracts ZIP bundles in-process with Zlib (`Lich::Archive.extract_zip`) and starts
no external program, so PowerShell's execution policy, Windows Script Host and
the presence of `unzip` do not matter. The bundle must be a single-disk,
non-ZIP64, unencrypted archive whose entries are stored or deflated. Data
descriptors are fine, since sizes are read from the central directory. Each
deflated entry's compressed size must end exactly where its deflate stream
ends. Entry names must be relative and separated by `/`, without `..`
segments, colons, backslashes, control characters or any of `< > " | ? *`
(which Windows refuses in file names), ASCII unless the entry
is flagged UTF-8, free of segments Windows would alter (a trailing dot or
space, or a device name such as `CON`, `NUL` or `COM1`, with or without an
extension), and unique: no two entries may name the same file, and no file
may share a path with a directory. Names are compared in Unicode's
canonical caseless form (NFD normalisation, full case folding, then NFD
again), so `A.gem` and `a.gem`, or a precomposed and a decomposed `é`,
count as the same file. This is stricter than NTFS: `ß` and `ss` also count as the same. Any other archive fails
extraction with a named reason, and nothing is installed.

The generator should derive package names, versions, filenames, and SHA-256
values from the exact staged `.gem` files used by the clean-runtime smoke test.
Publish it only after every referenced release asset is stable. A temporary
asset/manifest mismatch fails closed instead of installing an unchecked gem.

There is no signature verification yet. Hashes protect transfer integrity and
release-assembly mistakes, but a party able to replace both the manifest and
asset can also replace the expected hash. Treat the release promotion review
and GitHub repository protections as the current trust boundary until signing
is funded.

## Range-aware recovery and lifecycle

Units may carry `lich_versions` with an inclusive `min_inclusive` and/or an
exclusive `max_exclusive` version. At least one bound is required. The running
`LICH_VERSION` is used before both repair planning and startup version policy.
Applicable ranged closures replace intersecting legacy closures as whole units;
Lich never mixes a retained older shared package into a newer closure. Conflicting
applicable range package identities fail closed. Release checks apply the same selection
before comparing the candidate lock.

Whole-closure replacement intentionally permits shrinking: legacy `{a,b}` and
applicable ranged `{a,c}` select only `{a,c}` for the newer client. Legacy-only
members, including advertised-only or GTK-role members, are not automatically
retained and do not need tombstones merely because that version selects another
closure. Required application roots must still be covered, and the producer's
supported-client checks retain compatibility for published clients. This is the
same selection rule used by the producer, not permission to withdraw service
from supported older clients.

A ranged unit may name `legacy_unit`, the ID of a preceding, unranged unit
sharing at least one member. The reference validates legacy coverage; it does
not choose the replacement or relax package identity checks. Selection still
replaces every legacy unit intersecting the applicable ranged members. Missing,
disjoint or later references are rejected. Omitting `legacy_unit` retains the
normal preceding-overlap check.

### Explicitly versioned candidates and prerelease bounds

A ranged producer candidate must be a prepared commit containing both the
candidate lock and its intended `LICH_VERSION`. Administrators select that full
commit SHA; the producer does not infer a future release version from an
unversioned lock PR. Contract validation uses that candidate's version (or the
explicit offline checker version) when selecting applicable units.

Bounds use literal RubyGems `Gem::Version` ordering. For example,
`5.24.0-beta.1` precedes `5.24.0`: a minimum of `5.24.0` excludes its betas.
To include the beta series, use an explicit prerelease minimum such as
`5.24.0-beta.0`. These are illustrative bounds, not selected support cutoffs.

### Publication strictness and startup compatibility

Publication checks reject unknown `lich_versions` keys and malformed or unknown
lifecycle metadata. Startup ignores lifecycle annotations and unknown range
keys, but requires at least one recognized bound. It applies known
`min_inclusive` and `max_exclusive` bounds literally. Thus a range with a known
minimum and an unknown `max_inclusive` key has no recognized upper bound;
a range containing only unknown keys is rejected. This is the existing tolerant
startup rule, not permission to publish those shapes: strict checks reject both.

New fields that change mandatory selection semantics require an explicit
manifest-schema or reader-capability transition and supported-client acceptance.
Do not treat an ignored key as an enforced restriction on old readers. This
manifest schema transition is separate from the runtime contract's schema-2
semantic identity; the recovery manifest envelope remains schema 1 here.

Keep a complete legacy unit ahead of every ranged replacement. Older first-match
readers ignore these added fields and continue recovering their legacy closure.
The producer gates both pinned legacy consumers and the explicitly selected new
consumer on clean RubyInstaller. Before promoting ranges, it also verifies an
explicit `range_reader` release tag and full commit against the reviewed reader.
Release/install this Lich capability before publishing policy that relies on it.
No range or support cutoff is enabled by this change.

An obsolete unit carries `lifecycle: {"state":"obsolete"}`, optionally with one
`until_date` (ISO date) or `floor_lich_version`. These fields document support;
they never automatically remove service. Withdrawal is a separate reviewed
producer change, emitting `withdrawn_members` and its explicit decisions. No
unit may advertise or package a withdrawn member, including alternate units and
the promotion rollback manifest. Historical release files are kept.

GTK remains built and served under the current policy. Frozen GTK preparation
copies the complete published, hash-verified Ruby 4.0 closure into an immutable
standalone ZIP. Actual freeze waits for webUI go-live; the shim-retirement change
sets the future support floor. The v5.19.0 compaction boundary is a compatibility
consideration for that decision, not a selected support cutoff.
