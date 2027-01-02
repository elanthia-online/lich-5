# Combat Defs: Onboarding

How the combat definition grammar (`lib/gemstone/combat/defs/*`) gets
extended from log evidence: the methods that worked, the traps already hit,
and the current backlog.

## The two projects (don't mix them)

**Creature messaging** (the other project): per-creature flavor — arrivals,
deaths, flees, lore — kept in the creature files
(`lib/gemstone/creatures/*.rb`). Per-creature
bespoke flavor is unbounded; the combat defs project deliberately does not
chase it.

**Combat defs** (this project): the *mechanics grammar* — the shared
messaging the game emits for combat resolution, identical across
creatures. Attack initiations, roll lines, damage, outcomes, flares,
sequences, status transitions. One pattern here serves all 600+ creatures.

The routing rule between them, per the status-bucket ruling (2026-09-01):
a creature-specific ACTIVE recovery ("the Illoke jarl shakes off the
stun") is creature messaging; a shared PASSIVE transition ("the stun wears
off", a moonbeam hold arresting movement) is a combat def. When a line
appears near-identically across many unrelated creatures, it is grammar,
not flavor.

## What the parser recognizes today

Everything flows through `lib/gemstone/combat/parser.rb`, dispatching to
the def families in `defs/`:

| Family | File | What it matches |
|---|---|---|
| Attack initiations | `attacks.rb`, `spells.rb` | About 135 named attacks (`:attack`, `:cast`, `:mstrike` parts, cmans, spells-as-attacks). Third-person defs capture `attacker:`. |
| Damage | `damage.rb` | "...N points of damage!", inline tick damage |
| Crits | `lib/gemstone/critranks.rb` (separate module) | 2,389 crit descriptor patterns, first-word-indexed. Crit lines NEVER belong in combat defs. |
| Resolutions | `outcomes.rb` (resolution section) | AS/DS, CS/TD, UAF/UDF, SMR/SSR, fear saves, activation rolls |
| Outcomes | `outcomes.rb` | why nothing landed: evade/block/parry/warded/miss/fumble/resisted/hindrance |
| Flares | `flares.rb` | weapon scripts, enchants, GEFs; carry weapon identity for attribution |
| Sequences | `sequences.rb` | multi-target brackets: mstrike, volley, earthen fury, sandstorm, meteor swarm, nature's fury |
| Assaults | `assaults.rb` | single-target multi-round brackets: flurry, barrage, pummel, guardant thrust, thrash |
| Statuses | `statuses.rb` | add/remove PAIRS per status (stunned, prone, kneeling, webbed, immobilized...) |
| UCS | `ucs.rb` | position/tierup/smite |
| Spell losses | `spell_losses.rb` | third-person spell wear-offs, keyed by spell number |
| Messages | `messages.rb` | non-combat lines delivered as `combat.<event>` while subscribed |
| Supplements | `supplements.rb` | the player's own `defs.yaml` additions |

## What is NOT parsed — the standing backlog

These families are known from log audits. Each needs its own observed lines
before a pattern ships.

1. **Status onsets and expiries** — the biggest pile. Pair each onset with its
   expiry and grow `statuses.rb`. The moonbeam hold and "is unharmed by the
   impact!" are done; thousands of smaller families remain.
2. **AoE outcome families** — for example "unable to avoid being injured by the
   firestorm!" and "dodges the effects of the raging tempest." These are
   outcomes of OUR spells; `outcomes.rb` material. ("is unaffected." is done.)
3. **Player-spell noise** — wear-offs, dispels and sigil visuals. Filter these
   out of an audit before reading the residue, with specific patterns rather
   than broad verbs.
4. **708 Limb Disruption** — `:limb_disruption` (`defs/spells.rb`) matches
   "right leg explodes!" but not multi-word limbs ("right hind leg"), and does
   not capture the limb, so the creature's amputation state
   (`CreatureInstance#amputate!`) is not updated from it. The collapse that
   follows and the "has no limbs left!" outcome are also unmatched.
5. **Known-pending from earlier rounds**: dazed-sway status; 3p
   spirit-strike flare wordings.
6. **Homeless line families** (reviewer-ruled skip-for-now):
   player-corpse taunts, enrage-on-ally-death, spell-absorb reactions.

## Methods that work

### 1. Blob audit (the core mining method)
Split logs into prompt-separated blobs (`[script]>cmd` echoes as
boundaries). Classify EVERY line through the compiled defs. Group the
unmatched combat-shaped residue into digit-normalized templates. Present
each candidate WITH its full annotated exchange, because the role must be
provable:
- an **initiation** precedes its own roll line
- a **hit line** sits between roll and damage
- a **prefix** precedes a matched attack line — and is therefore NEVER a
  def (adding one double-opens events; the trap has been hit repeatedly:
  quiver-draw before fire, "You position yourself to attack", "leap from
  hiding" before the maneuver line)

Line-grepping without the exchange context was tried and rejected — roles
are unprovable in isolation.

### 2. Evidence rules
- Patterns target the RAW XML feed. Captures span markup; use the
  `MK_PRE`/`MK_POST` tokens (`pattern_gate.rb`) at every possessive-glue
  and linked-pronoun site. A markup-blind pattern silently loses
  thousands of hits per month (46 def kinds were, before the round-6
  sweep).
- Cite the observed line and its count for every proposed pattern. A
  pattern with no observed line does not ship.
- Refuse over guess: ambiguous attribution, unresolved subjects, and
  lines carrying unaccounted capitalized tokens (player names) are
  dropped, not interpreted.
- The game's own bugs are preserved verbatim (elementals render "its
  still pulsating" — the skin-noun substitution has nothing to
  substitute). Check raw renders before assuming the tooling ate a word.

### 3. Performance shape
Each def family gates itself with a small literal union (`PatternGate`).
One combined mega-union was measured SLOWER (58µs vs 35µs/line) — Ruby
scans big alternations linearly. At hundreds of patterns per family, the
proven scale-up is a first-word bucket index (see CritRanks), not a
bigger union.

### 4. Validation loop (every change)
- **Replay fixtures**: `spec/fixtures/replay/<def>.txt` holds real feed chunks,
  each with an `# expect:` header. `spec/lib/gemstone/combat/replay_spec.rb`
  runs them through the real `Processor.parse_events`. Add a chunk for each new
  pattern, with character names replaced by placeholders.
- **Def specs**: `spec/lib/gemstone/combat/*_spec.rb`.
- Run both with `bundle exec rspec spec/lib/gemstone/combat`.
- To try a pattern in play without editing Lich, put it in
  `<Lich data directory>/combat/defs.yaml`; see
  `lib/gemstone/combat/defs/supplements.example.yaml`.

### 5. Processor routing rules (hard-won; don't rediscover)
- Maneuver-class rolls (SMR/SSR/fear) PRECEDE their per-target line;
  AS/DS-class rolls FOLLOW their attack line. A roll arriving on a
  settled event (has damage or an outcome) belongs to the NEXT target.
- The bare-gesture `:cast` event is a WRAPPER when a spell-specific
  initiation follows in-chunk: rolls transfer, wrapper discarded,
  `via: :cast`.
- A damaging flare's cursor closes once it has damage (or it steals the
  next swing's roll).
- Inbound events (creature → us) carry no creature target BY DESIGN and
  must never adopt one from a later link (emotes handed creatures their
  own damage). Same for foreign targets (players).
- No death defs, ever: death STATE is owned by `<crtrStatus dead="1">`;
  death MESSAGES are never pattern-matched into events. The processor turns
  the flag into one `combat.status` event (`status: 'dead'`) for a creature an
  attack touched.
- `parse_events` keeps inbound events only when attack events are requested
  (the `emit_attacks` setting, a `combat.attack` subscriber, or
  `include_attack_events: true`).

## Where everything lives

| Thing | Path |
|---|---|
| Def families | `lib/gemstone/combat/defs/*.rb` |
| Player supplements (example) | `lib/gemstone/combat/defs/supplements.example.yaml` |
| Parser / processor | `lib/gemstone/combat/{parser,processor}.rb` (events go out on `Events` as `combat.<type>`) |
| Message events | `lib/gemstone/combat/messages.rb`, `defs/messages.rb` |
| Recorder | `lib/gemstone/combat/recorder.rb` |
| Crit tables | `lib/gemstone/critranks.rb`, `lib/gemstone/critranks/` |
| Creature files | `lib/gemstone/creatures/*.rb` (template: `_creature_template.rb`) |
| Replay fixtures and spec | `spec/fixtures/replay/`, `spec/lib/gemstone/combat/replay_spec.rb` |

## Suggested first tasks (increasing difficulty)

1. **AoE outcome families**: mostly mechanical additions to `outcomes.rb`, and a
   good first exposure to the evidence-and-validation loop.
2. **Status onset/expiry pairing**: start with the highest-volume families. Each
   needs an add pattern, a remove pattern where observed, and a decision about
   which status name it maps to.
3. **708 limb family**: widen the limb pattern, capture the limb and feed it to
   `amputate!`, then add the prone follow-through and the "no limbs left!"
   outcome.
