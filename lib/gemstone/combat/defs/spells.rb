# frozen_string_literal: true

require_relative 'pattern_gate'

module Lich
  module Gemstone
    module Combat
      module Definitions
        # Spell attack definitions - reopens Attacks with the spell-initiation
        # def groups. Loaded from attacks.rb (mid-module require, after
        # AttackDef is defined); the constants here are spliced into
        # ALL_ATTACKS there, so ordering notes below refer to that final
        # concatenation.
        module Attacks
          # Spell-based attacks
          SPELL_ATTACKS = [
            AttackDef.new(:balefire, [/You hurl a ball of greenish-black flame at (?<target>[^!]+)!/].freeze),
            # 302 Bane, living-target version (the undead version has
            # different messaging - not yet catalogued)
            AttackDef.new(:bane, [/A sickly, violet haze encompasses (?<target>.+?)\./].freeze),
            AttackDef.new(:blood_burst, [/Blood sprays from (?<target>.+?) neck in a crimson arc!/].freeze),
            AttackDef.new(:cold_snap, [/An airy mist rolls into the area, carrying a harsh chill with it./].freeze),
            AttackDef.new(:ethereal_censer, [/(?<target>.+?) becomes enveloped in the incense smoke!/].freeze),
            # 335 Divine Wrath. The manifestation and strike lines are
            # deity-specific (~35 catalogued forms from wiki and game logs).
            AttackDef.new(:divine_wrath, [
              /The sounds of crashing waves increase to an almost deafening level until, suddenly, a powerful wave surges into the area, violently slamming directly into (?<target>[^.]+)\./,
              /White sparks flicker around you, and you sense electrical energy gathering in the instant before a massive bolt of lightning spears toward (?<target>[^.]+)\./,
              /A throwing knife formed of shimmering golden light hurtles from the hand of one of the spirit jesters toward (?<target>[^.]+)\./,
              /Within the reddish haze swirling beside (?<target>[^,]+), the man brings his forging-hammer sharply down upon the anvil, producing a loud clang\./,
              /Within the reddish haze, the man brings his forging-hammer sharply down upon the anvil, producing a loud clang\./,
              /A brown stag materializes in midair, leaping out of nowhere to try to impale (?<target>[^!]+) upon its magnificent antlers!/,
              /A beam of vermilion light lances away from the rainbow around you to strike (?<target>[^,]+), bathing the .+? in colored radiance\./,
              /A beam of cerulean light lances away from the rainbow around you to strike (?<target>[^,]+), bathing the .+? in colored radiance\./,
              /The ground shakes powerfully directly underneath (?<target>.+?) as a beam of golden light lances away from (?:you|.+?) to transfix .+?\./,
              /As several faintly glowing snowflakes settle upon (?<target>[^,]+), they ignite with cold white flame\./,
              /Guided by the knowledge within you, you concentrate upon (?<target>[^,]+), and, by strength of will alone, you expose the natural weaknesses of .+?\./,
              /A shroud of pale pink light suddenly encircles (?:a |an )?(?<target>[^,]+), and tiny tongues of pure white flame flicker at the heart of the shroud\./,
              /As your gaze falls across (?:a |an )?(?<target>[^,]+), brilliant radiance suddenly surrounds (?:him|her|it), burning as brightly as the sun\./,
              /Seen only by your spirit gaze, one of the dream unicorns lowers its head and charges fiercely toward (?<target>[^!]+)! Just before impact, the unicorn's horn glows fiercely amber in hue\./,
              /Accompanied by a particularly impressive gust of wind, a fleeting golden blur flashes past (?<target>[^.]+)\./,
              /Shimmering black flames lash out toward (?<target>[^,]+), encircling the .+? in their deadly grasp\./,
              /Long, spectral talons materialize from midair to tear viciously at the body of (?<target>[^!]+)!/,
              # Marlu, not Gosaena (GSWiki lists this line under Marlu; Gosaena has
              # a separate, still-unfilled section). 1p form, per the wiki.
              /A tendril of black mist suddenly senses the proximity of (?<target>[^.]+)\. The mist expands into a large, quickly moving, highly lethal cloud that rapidly surrounds .+?, obliterating it from view\./,
              # Marlu 3p: a groupmate's cast landing on a nearby creature. Log-
              # confirmed; the second and third mentions were pronouns ("her"),
              # not the creature name, hence the .+? tails.
              /As (?<target>.+?) comes too close to a tendril of black mist, the mist suddenly expands into a large black cloud, which rapidly surrounds .+?, obliterating .+? from view\./,
              # Not present on GSWiki as of this writing - log-sourced only.
              /A shadowy figure briefly materializes behind (?<target>[^,]+), and a silent scream courses over .+? visage\./,
              # a creature with no face (a golem) shudders instead
              /A shadowy figure briefly materializes behind (?<target>[^,]+), and .+? silently shudders\./,
              /The ethereal barbed whip that lies loosely coiled around you uncoils at terrifying speed\. It snaps out toward (?<target>[^!]+)!/,
              /Suddenly, (?<target>.+?) tries to bolt away, but instead smashes into a wall of spectral force hidden within the shadows!/,
              /Divine will surges through you, and you command the scimitar to strike at (?<target>[^.]+)\./,
              /An ethereal pair of feathered white wings materializes from midair and closes around (?<target>[^.]+)\./,
              /You notice (?<target>.+?) nearby\. How marvelous! You command (?:the moon Liabo|some lilies of the valley|the bartender|seventeen will'o'the'wisps) to /,
              /Suddenly, a long, leafy vine shoots out and tries to wrap around (?:a |an )?(?<target>[^.]+)\./,
              /[Aa] tendril of scarlet mist lashes away from you to coil around (?<target>.+?) with a suddenly razor-sharp edge\./,
              # Ghezresh's GSWiki section is an unfilled stub; log-sourced only,
              # confirmed via a live self-cast (target repeated verbatim both times).
              /A strand of barnacle-laced kelp suddenly lashes out at (?<target>[^!]+)!(?:  As the slippery skein connects, strands of silvery mist coil around .+? furiously\.)?/,
              /A silver-bladed scythe materializes from thin air, spinning end over end as it hurtles toward (?<target>[^!]+)!/,
              /One of the vines suddenly whips about and lashes out at (?<target>[^!]+)! Despite its slightly ethereal appearance, the vine moves with every evidence of heavy, solid weight\./,
              # Laethe, not Onar (GSWiki has this under Laethe; Onar's line is the
              # bone-shafted crossbow bolt below). The wiki's 3p form ends "...into
              # it." rather than repeating the target, so the tail accepts either.
              /A shadowy black rose touches (?<target>.+?) and wraps immediately about it, struggling to force its long, barbed thorns into (?:the .+?|it)\./,
              /A dagger of ivory light suddenly flashes away from the aura surrounding you to strike at (?<target>[^.]+)\./,
              /^(?:.*, )?[Tt]he intense waves of elegant sound focus upon (?<target>[^.]+)\./,
              # Onar - confirmed via a live self-cast (cast message and strike
              # line both observed against real targets).
              /A bone-shafted crossbow bolt flies out of the shadows toward (?<target>[^!]+)!/,
              /Listening carefully to the quiet harmony around you, you give voice to wordless song, and the notes of your song ring discordantly against the sounds of the world that relate to (?:a |an )?(?<target>[^.]+)\./,
              /A glowing golden rose touches (?<target>.+?) and bursts into scarlet flame!/,
            ].freeze),
            AttackDef.new(:earthen_fury, [
              /Fiery debris explodes from the ground beneath (?<target>[^!]+)!/,
              /Craggy debris explodes from the ground beneath (?<target>[^!]+)!/,
              /The earth cracks beneath (?<target>[^,]+), releasing a column of frigid air!/,
              /Icy stalagmites burst from the ground beneath (?<target>[^!]+)!/
            ].freeze),
            # Immolation (519): the later flare-up of a burning creature, 10
            # seconds after the cast and every 10 after that while the flames
            # last (GS4 logs 2026-11: 140 flare-ups over 660 casts). The cast
            # itself is the gesture's own event.
            AttackDef.new(:immolation, [/The flames surrounding (?<target>.+?) flare up violently\.\.\./].freeze),
            # Sandstorm (914), one line per creature. A damage round prints the
            # creature's name as plain text; a miss may carry a link (GS4 logs
            # 2026-11: ~55k each of buffets and scours, ~5k misses).
            AttackDef.new(:sandstorm, [
              /The sandstorm (?:buffets|scours) (?<target>.+?) with (?:violent, swirling winds|a blast of sand)!/,
              /The sandstorm whips around (?<target>.+?), but finds no purchase\./
            ].freeze),
            # Meteor Swarm (525), one line per creature hit, linked. The inline
            # "dealing N damage" and the "... N points of damage!" line that
            # follows are both dealt (the creature's health drops by each;
            # GS4 log 2026-11-28: 613 -> 570 -> 550 for "dealing 43" then 20).
            # Only the indoor "Blazing" wording is captured so far; the lead
            # word is left open for the outdoor and evoked (ice) forms.
            AttackDef.new(:meteor_swarm, [
              /\b[A-Z][a-z-]*(?: [a-z-]+)* meteorite fragments crash down onto (?<target>.+?), dealing \d+ damage!/
            ].freeze),
            # Sphere descriptors are multi-word ("icy blue", "snapping and
            # crackling"), hence .+? rather than \w+ (round-12 generic table:
            # icy blue 3,497x/14, snapping and crackling 3,315x/15,
            # crimson 3,312x/12). The ", but is unaffected" fused form is
            # deliberately NOT matched here - it settles through the
            # :unaffected outcome's named-target fallback instead.
            AttackDef.new(:ewave, [/(?:An?|Some) (?<target>.+?) is buffeted by the (?:.+? ethereal (?:waves|sphere)|formless black (?:waves|sphere))(?: and is knocked to the ground)?\./].freeze),
            # 730 Glimpse of Misfortune, one line per creature: the first warding
            # at the cast, the second when the rift shatters 3 seconds later.
            # Neither names the caster; the rift's own line does (see
            # Processor::RIFT_OPENING).
            AttackDef.new(:glimpse_of_misfortune, [
              /The reflection of (?<target>.+?) fades into view of the black surface\./,
              /Glossy black shards scream toward (?<target>[^!]+)!/
            ].freeze),
            AttackDef.new(:natures_fury, [/The surroundings advance upon (?<target>.+?) with relentless fury!/].freeze),
            # 711 Pain result line - names the spell the bare-gesture cast
            # wrapper cannot (exchange evidence 2026-09-03: sits between
            # "Warding failed!" and its damage; 17.9k lines / 50+ creatures)
            AttackDef.new(:pain, [/(?<target>.+?) twists in great pain!/].freeze),
            AttackDef.new(:searing_light, [/The radiant burst of light engulfs (?<target>[^!]+)!/].freeze),
            AttackDef.new(:spikethorn, [/Dozens of long thorns suddenly grow out from the ground underneath (?<target>[^!]+)!/].freeze),
            AttackDef.new(:stone_fist, [/The (?:ground|floor) beneath (?<target>you|.+?) rumbles, then erupts in a shower of rubble that coalesces in to an? (?:enormous|large),? ?.*?hand(?: with .+? fingers)? in mid-air\./].freeze),
            AttackDef.new(:sunburst, [/The dazzling solar blaze flashes before (?<target>[^!]+)!/].freeze),
            AttackDef.new(:tangleweed, [
              /The (?<weed>.+?) lashes out violently at (?<target>[^,]+), dragging .+? to the (?:ground|floor)!/,
              # ground|floor: indoor rooms print "floor" (Ojandhaart great hall,
              # real-feed 2026-09-07) - the ground-only form orphaned every
              # indoor entangle tick as an unknown attack with no target
              /The (?<weed>.+?) lashes out at (?<target>[^,]+), wraps itself around .+? body and entangles .+? on the (?:ground|floor)\./,
              # the miss: same line is the :miss outcome (defs/outcomes.rb).
              # Without an attack def the SMR before it was orphaned into a
              # targetless :unknown (hunt log 2026-09-07 19:21:44)
              /The (?<weed>.+?) lashes out at (?<target>[^,]+), but is unable to grasp/,
              # the other miss form (no SMR printed; hunt log 2026-09-07 21:30)
              /The (?<weed>.+?) grabs at (?<target>[^,]+), unable to find a purchase\./
            ].freeze),
            AttackDef.new(:tonis_bolt, [/You unleash a bolt of churning air at (?<target>[^!]+)!/].freeze),
            AttackDef.new(:unbalance, [/Bands of spectral mist ripple and surge beneath (?<target>[^!]+)!/].freeze),
            AttackDef.new(:web, [/Cloudy wisps swirl about (?<target>.+?)\./].freeze),
            # Paladin weapon infusion proc (a "star"-family weapon the
            # paladin charges by casting a spell into it - like Blink, the
            # spell that fires varies with what they infused). The wrapper
            # is invariant and names the caster TWICE, so a nearby player's
            # infusion on a creature we can see is attributable rather than
            # silently credited to us: without the attacker capture this
            # matched attacker=nil/target=creature and landed in our ledger
            # (real-feed, GSIV-Nisugi 2026-09-06: Heavenscent's Web infusion
            # on a brawny gigas shield-maiden). The 2p form ("through you")
            # is ours. foreign_caster is set downstream from the attacker.
            AttackDef.new(:weapon_infusion, [
              /As (?<attacker>.+?) attempts to strike with .+?, a surge of power flows out of it, through .+?, and leaps out at (?<target>[^!]+)!/
            ].freeze),
            # A nearby player's shadow-barb spell (SMR + damage follow; the
            # caster is the player link, so foreign_caster). Hunt log
            # 2026-09-07: Burns vs a shield-maiden, recorded as a targetless
            # unknown with an orphaned SMR.
            AttackDef.new(:fiery_barbs, [
              /Fiery red barbs uncoil from the shadows near (?<attacker>.+?) and lash out at (?<target>[^!]+)!/
            ].freeze),
            # A nearby player's flaming aura lashing a creature (SMR + damage
            # follow; hunt log 2026-09-07 23:20, Meb)
            AttackDef.new(:flaming_aura, [
              /The flaming aura surrounding (?<attacker>.+?) lashes out at (?<target>[^!]+)!/
            ].freeze),
            # DoT tick naming the victim, never the caster (unowned unless
            # our cast is in the blob - see UNOWNED_TICK_ATTACKS). Its
            # "causing N" is a summary: the "... N points of damage!" line
            # that follows carries the hit and its crit, so the inline
            # number is NOT applied (see SUMMARY_DAMAGE_ATTACKS).
            AttackDef.new(:spiritual_malady, [
              /A spiritual malady wracks (?<target>.+?) causing \d+ points? of damage!/
            ].freeze),
            # bard fear AoE, our own cry: an SSR + "X looks at you in utter
            # terror!" per creature follows (the third-person :fear_cry is in
            # THIRD_PERSON_SPELL_ATTACKS). Per-creature roll attribution:
            # Processor::ROLL_BEFORE_TARGET_AOE.
            AttackDef.new(:fear_cry, [/You let loose an eerie, modulating cry!/].freeze),
          ].freeze

          # Spell initiations catalogued from the wiki Messaging sections
          # on gswiki.play.net. Ordered AFTER SPELL_ATTACKS
          # so per-spell defs above (balefire, tonis_bolt) keep their names;
          # the generic 2p bolt def is LAST in this group for the same reason.
          WIKI_SPELL_ATTACKS = [
            AttackDef.new(:astral_spear, [/You project a thin spear of nacreous light at (?<target>[^!]+)!/].freeze),
            # 1106 Bone Shatter; the same "concentrate intently" wording is
            # used by energy runestave channels
            AttackDef.new(:bone_shatter, [
              /You concentrate intently on (?<target>[^,]+), and a pulse of .+? energy ripples toward #{MK_PRE}(?:it|him|her)#{MK_POST}!/,
              # 3p: a creature casts it at us (gigas skald, round-5 corpus)
              /(?<attacker>.+?) concentrates intently on (?<target>you|[^,]+), and a pulse of .+? energy ripples toward #{MK_PRE}(?:you|it|him|her)#{MK_POST}!/
            ].freeze),
            AttackDef.new(:curse, [
              /A thread of .+? magic issues forth from your hand toward (?<target>[^.]+)\./,
              /Holding (?<target>.+?) in your gaze, you utter a foul curse upon #{MK_PRE}(?:him|her|it)#{MK_POST}\./
            ].freeze),
            # 317 Divine Fury. Whole line - it began mid-sentence at "you
            # release ...". ground/floor varies by room.
            AttackDef.new(:divine_fury, [/Particles of dust and soot rise from the (?:ground|floor) at your feet as you release a pulsating, platinum ripple of energy toward (?<target>[^!]+)!/].freeze),
            # 717 Evil Eye cast line (per-target per-round; round-5)
            AttackDef.new(:evil_eye, [/You turn to stare at (?<target>[^.]+)\./].freeze),
            # Excalibur-style weapon spell surge: opens its own CS/TD (the
            # patron-aura flavor rides between); the actual swing opens
            # separately after. The fizzle form is a prefix - no def.
            AttackDef.new(:elemental_strike, [/A vortex of elemental energy suddenly strikes (?<target>[^!]+)!/].freeze),
            AttackDef.new(:fervent_reproach, [/With a quick flick of your wrists, the orbs dance through the air toward (?<target>[^!]+)!/].freeze),
            AttackDef.new(:force_projection, [/A translucent force moves outward from you and toward (?<target>[^.]+)\./].freeze),
            # 1630 Judgment. The summon is deity-specific and so is its strike
            # line - 35 catalogued forms (wiki Judgment_(1630) messaging).
            # Written whole rather than as an "ethereal .+?, striking X!"
            # fragment: four of them name no ethereal object at all (the
            # shadows, the claws, the silver arm, the two-headed serpent), so
            # the fragment MISSED those while matching any unrelated line
            # that happened to contain both words.
            AttackDef.new(:judgment, [
              /A chain of lightning erupts from the tip of the ethereal trident, striking (?<target>[^!]+)!/,
              /A strum of crimson notes float out from the strings of the ethereal lute, striking (?<target>[^!]+)!/,
              /A shockwave of golden energy ripples out from the head of the ethereal forging hammer, striking (?<target>[^!]+)!/,
              /A swarm of translucent bees spiral from the petals of the ethereal blossom, striking (?<target>[^!]+)!/,
              /A veil of grey vapor spews forth from the interior of the ethereal crystal ball, striking (?<target>[^!]+)!/,
              /A flare of silver energy blasts from the fist of the silver arm, striking (?<target>[^!]+)!/,
              /A blast of white energy bursts from the tip of the ethereal sceptre, striking (?<target>[^!]+)!/,
              /A flurry of golden snowflake-shaped motes unwind from the chain of the ethereal keys, striking (?<target>[^!]+)!/,
              /An arc of multihued light leaps from the parchment of the ethereal scroll, striking (?<target>[^!]+)!/,
              /A cloud of flame-hued petals drifts from the edge of the heart-shaped chakram, striking (?<target>[^!]+)!/,
              /A ray of brilliant sunlight gleams from the edge of the ethereal chakram, striking (?<target>[^!]+)!/,
              /A plume of silver starlit flames stream from the edge of (?:your|the) ethereal sword, striking (?<target>[^!]+)!/,
              /A volley of black shards gleam from the tip of the claws, striking (?<target>[^!]+)!/,
              /A curl of black flames unravel from the tip of the ethereal sceptre, striking (?<target>[^!]+)!/,
              /A flurry of parchment flies out from the inside of the ethereal tome, striking (?<target>[^!]+)!/,
              /A length of a green tentacle bursts out from the tendrils of mist, striking (?<target>[^!]+)!/,
              /A cloud of noxious black-green gas emits from the center of the ethereal pentacle, striking (?<target>[^!]+)!/,
              /A flurry of sanguine slivers fly from the edge of the ethereal whip, striking (?<target>[^!]+)!/,
              /A black jackal-shaped visage leaps from the shadows, striking (?<target>[^!]+)!/,
              /A barrage of purple essence flings from the surface of the ethereal shield, striking (?<target>[^!]+)!/,
              /A barrage of viridian essence sprays from the blade of the ethereal falarica, striking (?<target>[^!]+)!/,
              /A blast of multihued plasma flares out from the center of the ethereal sphere, striking (?<target>[^!]+)!/,
              /A chain of blazing fire whips out from the surface of the ethereal shield, striking (?<target>[^!]+)!/,
              /A gust of shimmering air blows from the edge of the ethereal feathered armband, striking (?<target>[^!]+)!/,
              /A number of green vines lash out from the center of the ethereal lily-shaped talisman, striking (?<target>[^!]+)!/,
              /A shaft of dark essence blazes from the center of the ethereal hourglass, striking (?<target>[^!]+)!/,
              /A simple beam of white energy flares out from the tip of the ethereal stiletto, striking (?<target>[^!]+)!/,
              /A spiral of multi-hued essence streams out from the edge of the ethereal boomerang, striking (?<target>[^!]+)!/,
              /A streak of ivory energy flares out from the blade of the ethereal dagger, striking (?<target>[^!]+)!/,
              /A succession of crimson energy is emitted from the two-headed serpent, striking (?<target>[^!]+)!/,
              /A surge of white fire blazes from the center of the ethereal shield, striking (?<target>[^!]+)!/,
              /A sweep of silver essence slashes out from the blade of the ethereal scythe, striking (?<target>[^!]+)!/,
              /A torrent of incarnadine essence streams out from the blade of the ethereal scimitar, striking (?<target>[^!]+)!/,
              /A trill of delicate, yellow notes drifts out from the end of the ethereal flute, striking (?<target>[^!]+)!/,
              /A wave of grey vibrations washes out from the inside of the ethereal conch shell, striking (?<target>[^!]+)!/,
              /An arc of silver-grey tendrils spiral out from the blade of the ethereal sickle, striking (?<target>[^!]+)!/
            ].freeze),
            AttackDef.new(:kais_smite, [/You attempt to smite (?<target>[^!]+)!/].freeze),
            # 708 Limb Disruption. Full line, with the leading article and the
            # possessive: a bare "<x> right leg explodes!" fragment also
            # matched OUR OWN limb ("Your right leg explodes!") and opened an
            # attack event against us.
            AttackDef.new(:limb_disruption, [/The (?<target>.+?)'s#{MK_POST} (?:right|left) (?:leg|arm|hand|eye) explodes!/].freeze),
            AttackDef.new(:moonbeam, [
              /You level a nebulous beam of shadowy luminescence at (?<target>[^!]+)!/,
              # 611 evoked: "Tapping the moons above, you draw down a shaft of
              # swirling moonlight and bathe X in its muted glow." then SMR
              # (hunt log 2026-09-09 10:45); the moon adjectives vary
              /you draw down a shaft of \w+ moonlight and bathes? (?<target>.+?) in its \w+ glow\./
            ].freeze),
            AttackDef.new(:pestilence, [
              /You exhale a virulent green mist toward (?<target>[^,]+), instantly infecting/,
              # 3p: a group member casts it. Without this the per-target
              # damage that follows had no event and was dropped - or worse,
              # was claimed by whatever event happened to still be open
              # (real-feed replay, GSIV-Nisugi 2026-01-01: Zoleta's 18 and 25
              # landed on the creature we were fighting).
              /(?<attacker>.+?) exhales a virulent green mist toward (?<target>[^,]+), instantly infecting/,
              # Per-round TICK forms. Pestilence keeps damaging its victim for
              # rounds after the cast, and each tick line carries BOTH its own
              # damage and the target - but with no def they had no event, so
              # the tick damage was dropped outright while the swing that
              # followed in the same chunk persisted normally (real-feed
              # replay: 59 and 44 lost against a tattooed gigas berserker).
              # Wiki Pestilence_(716) messaging plus the mist form from live
              # logs, which the wiki does not list.
              /(?<target>.+?) howls in pain as virulent green mist passes through #{MK_PRE}(?:his|her|its)#{MK_POST} form causing \d+ points of damage!/,
              /Boils rupture all over (?<target>.+?) causing \d+ points of damage!/,
              /Pustules break out all over (?<target>.+?) causing \d+ points of damage!/,
              /Pus-filled sores erupt on (?<target>.+?) causing \d+ points of damage!/,
              /(?<target>.+?) wails as painful boils form and erupt causing \d+ points of damage!/,
              /(?<target>.+?)'s#{MK_POST} skin hardens into a black rot and begins to crumble causing \d+ points of damage!/,
              /(?<target>.+?)'s#{MK_POST} skin necrotizes and falls away as an indiscernible mass causing \d+ points of damage!/,
              /(?<target>.+?) begins hemorrhaging from multiple orifices causing \d+ points of damage!/,
              /The sickly green miasma around (?<target>.+?) flares causing \d+ points of damage!/
            ].freeze),
            # 302 Smite, undead counterpart of the :bane living-target haze
            AttackDef.new(:smite_undead, [/A scintillating, blue-white aura encompasses (?<target>[^.]+)\./].freeze),
            AttackDef.new(:song_of_rage, [/A dull keening quickly crescendos into a singular shrill note focused directly at (?<target>[^.]+)\./].freeze),
            AttackDef.new(:stunning_shout, [/(?<target>.+?) is struck violently by the tightly focused sonic energy of your cacophonous shout!/].freeze),
            # shared cast line of targeted bard attack songs (1008, 1016...)
            AttackDef.new(:spellsong, [/You weave another verse into your harmony, directing the sound of your voice at (?<target>[^.]+)\./].freeze),
            AttackDef.new(:sunburst, [/A sudden burst of bright light emanates from your hand toward (?<target>[^!]+)!/].freeze),
            # 1603. The ERUPT line is the cast (wiki messaging: "You gesture
            # at X. Violet flames erupt from beneath X." then the CS/TD roll);
            # the envelops line that follows is its HIT line, deliberately
            # not a def. On a paladin the spell is usually RELEASED by a Holy
            # Weapon (1625) infusion mid-swing rather than gestured: the proc
            # is a flare (:weapon_cast, defs/flares) and the processor treats
            # the cast that follows it as an interruption of the swing - the
            # swing resumes when its own AS/DS arrives (SPELL_RELEASING_FLARES).
            AttackDef.new(:templars_verdict, [/Violet flames erupt from beneath (?<target>.+?)\./].freeze),
            AttackDef.new(:thought_lash, [/A crackling whip of energy lashes out at (?:the )?(?<target>[^!]+)!/].freeze),
            AttackDef.new(:web_bolt, [/You shoot strands of webbing at (?<target>[^!]+)!/].freeze),
            AttackDef.new(:wither, [/A nebulous haze shimmers into view around (?<target>[^,.]+)/].freeze),
            # generic 2p cast - "You gesture at X." opens warding spells the
            # same way the 3p "gestures at" does (logs/examples/moonbeam.txt,
            # wild_entropy.txt); second-to-LAST so specific spells name
            # themselves first
            AttackDef.new(:cast, [/You gesture at (?<target>[^.!]+)[.!]/].freeze),
            # generic 2p bolt - the standard initiation for the whole bolt
            # family (901/904/906/910/1707/1709/1710...); LAST so specific
            # bolt spells above name themselves first
            AttackDef.new(:bolt, [
              /You hurl (?:a|an|some) (?<bolt>.+?) at (?<target>[^!]+)!/,
              /You unleash a compact swirling vortex at (?<target>[^!]+)!/
            ].freeze)
          ].freeze

          # Third-person spell initiations: other players and creatures.
          # Split out of THIRD_PERSON_ATTACKS (attacks.rb) so all spell
          # grammar lives in this file; spliced into ALL_ATTACKS at the tail
          # alongside it (2p defs always come first).
          THIRD_PERSON_SPELL_ATTACKS = [
            # Creature spell initiations aimed at us, mined from orphaned
            # CS/TD rolls. Like the :natural additions these key on the
            # ACTION - one "points a clawed finger" pattern covers every
            # psionicist adjective the corpus contains.
            AttackDef.new(:creature_spell, [
              /(?<attacker>.+?) points a clawed finger toward (?<target>[^!]+)!/,
              /(?<attacker>.+?) points a single golden nail toward (?<target>[^!]+)!/,
              /(?<attacker>.+?) turns to look at (?<target>.+?), the empty pits where/,
              /(?<attacker>.+?) glares malevolently at (?<target>[^.!]+)[.!]/,
              /(?<attacker>.+?) flicks #{MK_PRE}(?:his|her|its)#{MK_POST} bulging eyes toward (?<target>[^!]+)!/,
              /(?<attacker>.+?) focuses a lambent beam of divine energy at (?<target>[^!]+)!/,
              /(?<attacker>.+?) levitates a sizeable stone at (?<target>[^!]+)!/,
              /(?<attacker>.+?) projects a thin spear of nacreous light at (?<target>[^!]+)!/,
              /A sudden burst of bright light emanates from (?<attacker>.+?) toward (?<target>[^!]+)!/,
              /(?<attacker>.+?) sends dripping tendrils of rust-colored ectoplasm (?:toward|at) (?<target>[^!]+)!/,
              /(?<attacker>.+?) artfully plays #{MK_PRE}(?:his|her|its)#{MK_POST} .+?, sending .+? toward (?<target>[^!]+)!/,
              # Round-10 (lich-5#2843), session logs 2026-01..2027-01: a
              # CS/TD roll follows each of these directly. Siren, moor
              # witch, triton sentry, Ithzir seer, kiramon strandweaver.
              /(?<attacker>.+?) focuses a soothing melody towards (?<target>[^!]+)!/,
              /(?<attacker>.+?) gazes upon .+? lovingly and blows a soft kiss toward (?<target>[^.]+)\./,
              /(?<attacker>.+?) screams an angry torrent of curses and points at (?<target>[^!]+)!/,
              /(?<attacker>.+?) points an ethereal, clawed finger toward (?<target>[^!]+)!/,
              /(?<attacker>.+?) raises #{MK_PRE}(?:his|her|its)#{MK_POST} hand, then slowly lets it descend toward (?<target>[^!]+)!/,
              /(?<attacker>.+?) spins a web of gleaming ethereal threads, which hurtle toward (?<target>.+?) in a coruscating wave!/
            ].freeze),
            # warding/bolt cast initiations (the spell itself names no verb);
            # the creature telegraph and rapid-cast forms open their own
            # CS/TD rolls just like "gestures at"
            AttackDef.new(:cast, [
              # bang terminator is the inbound form ("gestures at you!",
              # full-corpus sweep 2026-09-03: 839x across 21 creatures)
              /(?<attacker>.+?) gestures at (?<target>[^.!]+)[.!]/,
              # untargeted AoE cast (round-6: 8.4k "Nisugi gestures.");
              # per-target events unfold under it via the switch logic.
              # Collides with the bare GESTURE emote, but that event never
              # gains a target id, so event_savable? drops it silently
              /^(?<attacker>.+?) gestures\.\s*$/,
              /(?<attacker>.+?) brings a hand forward, pointing at (?<target>[^!]+)!/,
              /(?<attacker>.+?) makes a complex gesture at (?<target>[^.]+)\./,
              # generic creature warding grammar (round-5: ~5,600 + ~1,700
              # orphaned CS/TD rolls; the tendril/finger lead-ins that
              # precede the warp line are prefixes)
              /The force of (?<attacker>.+?)'s#{MK_POST} power warps the air as it surges toward (?<target>[^!]+)!/,
              /(?<attacker>.+?) points an? .+? finger at (?<target>[^!]+)!/,
              /(?<attacker>.+?) directs the force of #{MK_PRE}(?:his|her|its)#{MK_POST} voice at (?<target>[^!]+)!/
            ].freeze),
            AttackDef.new(:channel, [/(?<attacker>.+?) channels at (?<target>[^.]+)\./].freeze),
            # Nearby players' spells on creatures we can see (hunt log
            # 2026-09-09, gigas village). Each names the caster, so the
            # foreign latch keeps the CS/TD, SMR/SSR and damage lines that
            # follow off our ledger - a bard's sonic disruption kill was
            # credited to us before the 3p spellsong form existed.
            AttackDef.new(:spellsong, [
              /(?<attacker>.+?) skillfully weaves another verse into #{MK_PRE}(?:his|her)#{MK_POST} harmony, directing the sound of #{MK_PRE}(?:his|her)#{MK_POST} voice at (?<target>[^.]+)\./
            ].freeze),
            # bard fear AoE: one cry, then an SSR + "X looks at <bard> in
            # utter terror!" per creature in the room
            AttackDef.new(:fear_cry, [/(?<attacker>.+?) lets loose an eerie, modulating cry!/].freeze),
            AttackDef.new(:golden_waves, [/Golden brown waves billow outward from (?<attacker>.+?) to buffet (?<target>[^!]+)!/].freeze),
            AttackDef.new(:moonbeam, [/(?<attacker>.+?) draws down a shaft of \w+ moonlight and bathes (?<target>.+?) in its \w+ glow\./].freeze),
            # creature wand flourish - the erupt tail rides the same line
            AttackDef.new(:wand, [/(?<attacker>.+?) flourishes (?<weapon>.+?) at (?<target>[^.]+)\.\s+A .+? erupts toward/].freeze),
            # "hurls a/an <bolt>" - bolt spells from players AND creatures;
            # the reflexive form ("hurls himself") is the tackle maneuver
            AttackDef.new(:bolt, [
              /(?<attacker>.+?) hurls (?:a|an|some) (?<bolt>.+?) at (?<target>[^!]+)!/,
              /(?<attacker>.+?) throws (?:a|an) (?<bolt>.+?) at (?<target>[^!]+)!/,
              # haste-repeat rounds emit the vortex with no cast line; when a
              # cast line IS present it opened the event with the same target,
              # so the re-open is benign
              /(?<attacker>.+?) unleashes a compact swirling vortex at (?<target>[^!]+)!/,
              # Hand of Tonis, players and Ithzir adepts (AS/DS follows)
              /(?<attacker>.+?) unleashes a bolt of churning air at (?<target>[^!]+)!/
            ].freeze)
          ].freeze
        end
      end
    end
  end
end
