# frozen_string_literal: true

module Lich
  module Gemstone
    module Infomon
      # this module handles all of the logic for parsing game lines that infomon depends on
      module Parser
        module Pattern
          # Regex patterns grouped for Info, Exp, Skill and PSM parsing - calls upsert_batch to reduce db impact
          CharRaceProf = /^Name:\s+(?<name>[A-Za-z\s'-]+)\s+Race:\s+(?<race>[A-Za-z]+|[A-Za-z]+(?: |-)[A-Za-z]+)\s+Profession:\s+(?<profession>[-A-Za-z]+)/.freeze
          CharGenderAgeExpLevel = /^Gender:\s+(?<gender>[A-Za-z]+)\s+Age:\s+(?<age>[,0-9]+)\s+Expr:\s+(?<experience>[0-9,]+)\s+Level:\s+(?<level>[0-9]+)/.freeze
          # Matches both 'info' (2 columns) and 'info full' (3 columns with base stats)
          # Base stats are optional - only present in 'info full' output
          Stat = /^\s*(?<stat>[A-Za-z]+)\s\((?:STR|CON|DEX|AGI|DIS|AUR|LOG|INT|WIS|INF)\):(?:\s+(?<base_value>\d+)\s+\((?<base_bonus>-?\d+)\)\s+[.]{3})?\s+(?<value>[0-9]+)\s\((?<bonus>-?[0-9]+)\)\s+[.]{3}\s+(?<enhanced_value>\d+)\s+\((?<enhanced_bonus>-?\d+)\)/.freeze
          StatEnd = /^Mana:\s+-?\d+\s+Silver:\s(?<silver>-?[\d,]+)$/.freeze
          Fame = /^\s+Level: \d+\s+Fame: (?<fame>-?[\d,]+)$/.freeze # serves as ExprStart
          RealExp = %r{^\s+Experience: [\d,]+\s+Field Exp: (?<fxp_current>[\d,]+)/(?<fxp_max>[\d,]+)$}.freeze
          AscExp = /^\s+Ascension Exp: (?<ascension_experience>[\d,]+)\s+Recent Deaths: [\d,]+$/.freeze
          TotalExp = /^\s+Total Exp: (?<total_experience>[\d,]+)\s+Death's Sting: (?<deaths_sting>None|Light|Moderate|Sharp|Harsh|Piercing|Crushing)$/.freeze
          LTE = /^\s+Long-Term Exp: (?<long_term_experience>[\d,]+)\s+Deeds: (?<deeds>\d+)$/.freeze
          ExprEnd = /^\s+Exp (?:until lvl|to next TP): -?[\d,]+/.freeze
          SkillStart = /^\s\w+\s\(at level \d+\), your current skill bonuses and ranks/.freeze
          Skill = /^\s+(?<name>[[a-zA-Z]\s\-']+)\.+\|\s+(?<bonus>\d+)\s+(?<ranks>\d+)/.freeze
          SpellRanks = /^\s+(?<name>[\w\s\-']+)\.+\|\s+(?<rank>\d+).*$/.freeze
          SkillEnd = /^Training Points: \d+ Phy \d+ Mnt/.freeze
          GoalsDetected = /^Skill goals updated!$/.freeze
          GoalsEnded = /^Further information can be found in the FAQs\.$/.freeze
          InnCheckedOut = /^Leaving your room, you check back out of .*, wander over to the front desk and hand the room key back to the innkeeper\./.freeze
          PSMStart = /^\w+, the following (?<cat>Ascension Abilities|Armor Specializations|Combat Maneuvers|Feats|Shield Specializations|Weapon Techniques) are available:$/.freeze
          PSM = /^\s+(?<name>[A-Za-z\s\-':]+)\s+(?<command>[a-z]+)\s+(?<ranks>\d+)\/(?<max>\d+).*$/.freeze
          PSMEnd = /^   Subcategory: all$/.freeze

          # Single / low impact - single db write
          Levelup = /^\s+(?<stat>\w+)\s+\(\w{3}\)\s+:\s+(?<value>\d+)\s+(?:\+1)\s+\.\.\.\s+(?<bonus>\d+)(?:\s+\+1)?$/.freeze
          SpellsSolo = /^(?<name>Bard|Cleric|Empath|Minor (?:Elemental|Mental|Spiritual)|Major (?:Elemental|Mental|Spiritual)|Paladin|Ranger|Savant|Sorcerer|Wizard)(?: Base)?\.+(?<rank>\d+).*$/.freeze # from SPELL command
          Citizenship = /^You currently have .*? citizenship in (?<town>.*)\.$/.freeze
          NoCitizenship = /^You don't seem to have citizenship\./.freeze
          Society = /^\s+You are a (?<standing>Master|member) (?:in|of) the (?<society>Order of Voln|Council of Light|Guardians of Sunfist)(?: at (?:rank|step) (?<rank>[0-9]+))?\.$/.freeze
          NoSociety = /^\s+You are not a member of any society at this time./.freeze
          SocietyStep = /^(?:Zarak|Faylanna|Draelox|Marl|Vindar|Taryn|Meaha|Oxanna|Cyndelle) traces the outline of a sigil into the air before you and says|^The High Taskmaster looks at you, consults (?:her|his) notes, and then announces in a loud voice|^The monk concludes ceremoniously,/.freeze
          SocietyJoin = /^The Grandmaster says, "Welcome to the Order|^The Grandmaster says, "You are now a member of the Guardians of Sunfist|^The Grand Poohbah smiles broadly.  "Welcome to the Lodge," he cries/.freeze
          SocietyResign = /^The Grandmaster says, "I'm sorry to hear that.  You are no longer in our service.|^The Poohbah looks at you sternly.  "I had high hopes for you," he says, "but if this be your decision, so be it\.  I hereby strip you of membership|^The Grandmaster says, "I'm sorry to hear that,.+I wish you well with any of your future endeavors./.freeze
          Warcries = /^\s+(?<name>(?:Bertrandt's Bellow|Yertie's Yowlp|Gerrelle's Growl|Seanette's Shout|Carn's Cry|Horland's Holler))$/.freeze
          NoWarcries = /^You must be an active member of the Warrior Guild to use this skill\.$/.freeze
          LearnPSM = /^You have now achieved rank (?<rank>\d+) of (?<psm>[A-Za-z\s\-':]+), costing \d+ (?<cat>[A-Za-z]+) .*?points\.$/
          # Technique covers Specialization (Armor and Shield), Technique (Weapon), and Feat
          LearnTechnique = /^\[You have (?:gained|increased to) rank (?<rank>\d+) of (?<cat>[A-Za-z]+).*: (?<psm>[A-Za-z\s\-':]+)\.\]$/.freeze
          UnlearnPSM = /^You decide to unlearn rank (?<rank>\d+) of (?<psm>[A-Za-z\s\-':]+), regaining \d+ (?<cat>[A-Za-z]+) .*?points\.$/
          UnlearnTechnique = /^\[You have decreased to rank (?<rank>\d+) of (?<cat>[A-Za-z]+).*: (?<psm>[A-Za-z\s\-':]+)\.\]$/.freeze
          LostTechnique = /^\[You are no longer trained in (?<cat>[A-Za-z]+) .*: (?<psm>[A-Za-z\s\-':]+)\.\]$/.freeze
          ResourceHeader = /^Health: -?\d+\/\d+\s+Mana: -?\d+\/\d+\s+Stamina: -?\d+\/\d+\s+Spirit: -?\d+\/\d+\s*$/.freeze
          Resource = /^(?:Essence|Necrotic Energy|Lore Knowledge|Motes of Tranquility|Devotion|Nature's Grace|Grit|Luck Inspiration|Guile|Vitality): (?<weekly>[0-9,]+)\/50,000 \(Weekly\)\s+(?<total>[0-9,]+)\/200,000 \(Total\)$/.freeze
          Suffused = /^Suffused (?<type>(?:Essence|Necrotic Energy|Lore Knowledge|Motes of Tranquility|Devotion|Nature's Grace|Grit|Luck Inspiration|Guile|Vitality)): (?<suffused>[0-9,]+)$/.freeze
          VolnFavor = /^Voln Favor: (?<favor>[-\d,]+)$/.freeze
          CovertArtsCharges = /^Covert Arts Charges: (?<charges>[-\d,]+)\/200$/.freeze
          ShadowEssence = /^Accumulated Shadow (?:E|e)ssence: (?<essence>\d)/.freeze
          ShadowEssenceGain = /^You violently shatter the bond on the soul of the .+\.  As you draw it into yourself, you manipulate the chaotic and broken life forces, forming shadow essence\./.freeze
          ShadowEssenceCap = /^You begin to sacrifice your victim but immediately sense that it would overwhelm you with shadow essence\./.freeze
          SacrificeMana = /^You summon the shadow essence from the inner depths of your body, surrounding yourself in a dark halo of power\.  You will the shadows into the eddies and currents of the flows of essence around you, spreading through them like blackened veins of corruption\.  The surroundings glow with silent anguish\.  Everything around you becomes pale and enervated with discoloration, like the life has been drained out of the world\.  There is a flood of power as you feel (?<amount>\d+) mana surge into you!$/.freeze
          # the rest of the line differs by minion (animated corpse, summoned imp)
          SacrificeChannel = /^Focusing on the bond to .+?, you force shadow essence into /.freeze
          SacrificeEmpower = /^You reach deep within yourself and draw upon your stored shadow essence\./.freeze
          # Major Summoning (725) by name: PREP 725, SUMMON {creature}
          SummonMinion = /^You begin shaping your shadow essence into a familiar sigil\./.freeze
          SacrificeInfest = /^Mastering the struggle against the frantic rush of stolen power, you unleash a dark haze of necrosis upon your unfortunate victim\.  With a small smirk, you force the sickly currents of shadow essence from your body, commanding them to seek and infest .+\.$/.freeze
          SacrificeFate = /^You close your eyes momentarily and visualize the strands of fate that tie together the firmament\.  Identifying a susceptible star, you compel the shadow essence within you to corrupt it\.$/.freeze
          SacrificeShift = /^Summoning the shadow essence within yourself, you will it to bleed through the veil, exposing your mind to the vast abyss of cosmic horror\.  Countless possible gateways reveal themselves, with runes hidden in the fabric of reality\.$/.freeze
          GigasArtifactFragments = /^You are carrying (?<gigas_artifact_fragments>[\d,]+) gigas artifact fragments?\.$/.freeze
          RedsteelMarks = /^(?:\s* Redsteel Marks:           |You are carrying) (?<redsteel_marks>[\d,]+)(?: redsteel marks?\.)?$/.freeze
          GemstoneDust = /^You are carrying (?<gemstone_dust>[\d,]+) Dust in your reserves?\.$/.freeze
          TicketGeneral = /^\s*General - (?<tickets>[\d,]+) tickets?\.$/.freeze
          TicketBlackscrip = /^\s*Troubled Waters - (?<blackscrip>[\d,]+) blackscrip\.$/.freeze
          TicketBloodscrip = /^\s*Duskruin Arena - (?<bloodscrip>[\d,]+) bloodscrip\.$/.freeze
          TicketEtherealScrip = /^\s*Reim - (?<ethereal_scrip>[\d,]+) ethereal scrip\.$/.freeze
          TicketSoulShards = /^\s*Ebon Gate - (?<soul_shards>[\d,]+) soul shards?\.$/.freeze
          TicketRaikhen = /^\s*Rumor Woods - (?<raikhen>[\d,]+) raikhen\.$/.freeze
          TicketAevit = /^\s*Inquisitor - (?<aevit>[\d,]+) aevit\.$/.freeze
          TicketGold = /^\s*Gold - (?<gold>[\d,]+) gold\.$/.freeze
          WealthSilver = /^You have (?<silver>no|[,\d]+|but one) silver with you\./.freeze
          WealthSilverContainer = /^You are carrying (?<silver>[\d,]+) silver stored within your /.freeze
          WealthSilverTotal = /^You are carrying a total of (?<silver>[\d,]+) silver\.$/.freeze
          WealthNotes = /^Total note value: (?<silver>[\d,]+)$/.freeze
          AccountName = /^Account Name:     (?<name>[\w\d\-\_]+)$/.freeze
          AccountSubscription = /^Account Type:     (?<subscription>F2P|Standard|Premium|Platinum)(?: with Shattered)?(?: \(\w+\))?$/.freeze
          ProfileStart = /^PERSONAL INFORMATION$/.freeze
          # The whole displayed name. A prename title can come before the first name,
          # a surname (which can carry ' or -) after it, and a status tag can end the
          # line, e.g.
          #   Name: Great Lord Somebody Ar'Example  (LOOKING FOR GROUP: Hunting)
          ProfileName = /^Name: (?<name>.+)$/.freeze
          # Identity lines between Name: and AFFILIATIONS. Race/Gender is always shown;
          # Profession can be hidden. Used to confirm a titled Name: line is ours.
          ProfileProfession = /^Profession: (?<profession>[-A-Za-z]+)(?:\s+Level: \d+)?$/.freeze
          ProfileRaceGender = /^Race: (?<race>.+?)\s{2,}Gender: (?<gender>[A-Za-z]+)$/.freeze
          ProfileHouseCHE = /^[A-Za-z\- ]+? (?:of House of the |of House of |of House |of )(?<house>Argent Aspis|Rising Phoenix|Paupers|Arcane Masters|Brigatta|Twilight Hall|Silvergate Inn|Sovyn|Sylvanfair|Helden Hall|White Haven|Beacon Hall|Rone Academy|Willow Hall|Moonstone Abbey|Obsidian Tower|Cairnfang Manor)(?: Archive)?$|^(?<none>No House affiliation)$/.freeze
          ResignCHE = /^(?:Once you have resigned from your House, you will be unable to rejoin without being inducted again by the |If you wish to renounce your membership in the |Before you can resign from the )(?:House |of House of the |of House of |of House |of )?(?<house>Argent Aspis|Rising Phoenix|Paupers|Arcane Masters|Brigatta|Twilight Hall|Silvergate Inn|Sovyn|Sylvanfair|Helden Hall|White Haven|Beacon Hall|Rone Academy|Willow Hall|Moonstone Abbey|Obsidian Tower|Cairnfang Manor)(?: Archive)?|^(?<none>The RESIGN command is for resigning your membership in a House, but you don't currently belong to any of the Cooperative Houses of Elanthia)\.$/.freeze
          ResignConfirmCHE = /^\[You have resigned from the (?:House |of House of the |of House of |of House |of )?(?<house>Argent Aspis|Rising Phoenix|Paupers|Arcane Masters|Brigatta|Twilight Hall|Silvergate Inn|Sovyn|Sylvanfair|Helden Hall|White Haven|Beacon Hall|Rone Academy|Willow Hall|Moonstone Abbey|Obsidian Tower|Cairnfang Manor)(?: Archive)?\.\]$/.freeze

          # TODO: refactor / streamline?
          SleepActive = /^Your mind goes completely blank\.$|^You close your eyes and slowly drift off to sleep\.$|^You slump to the ground and immediately fall asleep\.  You must have been exhausted!$|^That is impossible to do while unconscious$/.freeze
          SleepNoActive = /^Your thoughts slowly come back to you as you find yourself lying on the ground\.  You must have been sleeping\.$|^You wake up from your slumber\.$|^You are awoken|^You awake|^You slowly come back to alertness and realize you must have been sleeping\.$/.freeze
          BindActive = /^An unseen force (?:envelops|entangles) you, restricting (?:all|your) movement|^You are caught fast, the light of (?:Liabo|Lornon|Tilaok|Makiri|the moon) arresting your movements/.freeze
          BindNoActive = /^The restricting force that envelops you dissolves away\.|^You shake off the immobilization that was restricting your movements!|^The restricting force enveloping you fades away\./.freeze
          SilenceActive = /^A pall of silence settles over you\.|^The pall of silence settles more heavily over you\./.freeze
          SilenceNoActive = /^The pall of silence leaves you\./.freeze
          CalmActive = /^A calm washes over you\./.freeze
          CalmNoActive = /^You are enraged by .*? attack!|^The feeling of calm leaves you\./.freeze
          CutthroatActiveMid = /slices deep into your vocal cords!$/.freeze # mid-line: cannot be part of the anchored fast path
          CutthroatActiveStart = /^All you manage to do is cough up some blood\.$/.freeze
          CutthroatActive = Regexp.union(CutthroatActiveMid, CutthroatActiveStart).freeze
          CutthroatNoActive = /^\s*The horrible pain in your vocal cords subsides as you spit out the last of the blood clogging your throat\.$|^That tingles, but there are no head injuries to repair\.$/.freeze
          ThornPoisonStart = /^One of the vines surrounding .*? lashes out at you, driving a thorn into your skin!  You feel poison coursing through your veins\.$/.freeze
          ThornPoisonProgression = /^You begin to feel a strange fatigue, spreading throughout your body\.$|^The strange lassitude is growing worse, making it difficult to keep up with any strenuous activities\.$|^You find yourself gradually slowing down, your muscles trembling with fatigue\.$|^It\'s getting increasingly difficult to move. It feels almost as if the air itself is growing thick as molasses\.$|^No longer able to fight this odd paralysis, you collapse to the ground, as limp as an old washrag\.$/.freeze
          ThornPoisonDeprogression = /^With a shaky gasp and trembling muscles, you regain at least some small ability to move, however slowly\.$|Although you can\'t seem to move as quickly as you usually can, you\'re feeling better than you were just moments ago\.$|^Fine coordination is difficult, but at least you can move at something close to your normal speed again\.$|^While you\'re still a bit shaky, your muscles are responding better than they were\.$/.freeze
          ThornPoisonEnd = /^Your body begins to respond normally again\.$|^Your skin takes on a more pinkish tint\.$/.freeze

          # Adding spell regexes.  Does not save to infomon.db.  Used by Spell and by ActiveSpells
          SpellUpMsgs = /^#{Lich::Common::Spell.upmsgs.join('$|^')}$/o.freeze
          SpellDnMsgs = /^#{Lich::Common::Spell.dnmsgs.join('$|^')}$/o.freeze
          # Spells that name the character they land on. The alternation is
          # empty when no spell carries a target-start message, and an empty
          # union would match every line, so fall back to a pattern that
          # matches nothing.
          SpellTargetUpMsgs = (Lich::Common::Spell.target_upmsgs.empty? ? /(?!)/ : /^#{Lich::Common::Spell.target_upmsgs.join('$|^')}$/o).freeze
          SpellsongRenewed = /^Your songs? renews?/.freeze

          # Enhancive parsing patterns - from INVENTORY ENHANCIVE TOTALS command
          EnhanciveStart = /^Stats:$/.freeze
          EnhanciveStat = /^\s+(?<stat>Strength|Constitution|Dexterity|Agility|Discipline|Aura|Logic|Intuition|Wisdom|Influence)\s+\((?<abbr>\w{3})\):\s*(?<value>\d+)\/(?<cap>\d+)$/.freeze
          EnhanciveSkillsSection = /^Skills:$/.freeze
          EnhanciveSkillRanks = /^\s+(?<name>[\w\s\-']+?)\s+Ranks:\s*(?<value>\d+)\/(?<cap>\d+)$/.freeze
          EnhanciveSkillBonus = /^\s+(?<name>[\w\s\-']+?)\s+Bonus:\s*(?<value>\d+)\/(?<cap>\d+)$/.freeze
          EnhanciveResourcesSection = /^Resources:$/.freeze
          EnhanciveResource = /^\s+(?<name>[\w\s]+?):\s+(?<value>\d+)\/(?<cap>\d+)$/.freeze
          EnhanciveMartialSection = /^Martial Knowledge Skills:$/.freeze
          EnhanciveMartialSkill = /^\s+(?<name>[\w\s']+?):\s+\+(?<value>\d+)\s+ranks?$/.freeze
          EnhanciveSpellsSection = /^Self Knowledge Spells:$/.freeze
          EnhanciveSpells = /^\s+(?<spells>[\d,\s]+)$/.freeze
          EnhanciveStatisticsSection = /^Statistics:$/.freeze
          EnhanciveStatistic = /^\s+(?<name>Enhancive Items|Enhancive Properties|Total Enhancive Amount):\s*(?<value>\d+)$/.freeze
          EnhanciveEnd = /^For (?:more|fewer) details, see INVENTORY ENHANCIVE TOTALS(?: DETAILS)?\.$/.freeze
          EnhanciveNone = /^No enhancive item bonuses found\.$/.freeze

          # Enhancive active state tracking (on/off)
          EnhanciveOn = /^You are (?:now|already|currently) accepting the benefits of (?:your|any and all) enhancive (?:inventory )?items(?: in your inventory)?\./.freeze
          EnhanciveOff = /^You (?:are no longer|already are not|are not currently) accepting the benefit(?:s)? of (?:your|any) enhancive (?:inventory )?items(?: in your inventory)?\./.freeze
          EnhancivePauses = /^You currently have (?<pauses>\d+) enhancive pauses? available\.$/.freeze

          ALL_LIST = [CharRaceProf, CharGenderAgeExpLevel, Stat, StatEnd, Fame, RealExp, AscExp, TotalExp, LTE,
                      ExprEnd, SkillStart, Skill, SpellRanks, SkillEnd, PSMStart, PSM, PSMEnd, Levelup, SpellsSolo,
                      Citizenship, NoCitizenship, Society, NoSociety, SleepActive, SleepNoActive, BindActive,
                      BindNoActive, SilenceActive, SilenceNoActive, CalmActive, CalmNoActive, CutthroatActiveStart,
                      CutthroatNoActive, SpellUpMsgs, SpellTargetUpMsgs, SpellDnMsgs, Warcries, NoWarcries, SocietyJoin, SocietyStep,
                      SocietyResign, LearnPSM, UnlearnPSM, LostTechnique, LearnTechnique, UnlearnTechnique,
                      ResourceHeader, Resource, Suffused, VolnFavor, GigasArtifactFragments, RedsteelMarks, TicketGeneral, TicketGold,
                      TicketBlackscrip, TicketBloodscrip, TicketEtherealScrip, TicketSoulShards, TicketRaikhen, TicketAevit,
                      WealthSilver, WealthSilverContainer, WealthSilverTotal, WealthNotes, GoalsDetected, GoalsEnded, InnCheckedOut, SpellsongRenewed,
                      ThornPoisonStart, ThornPoisonProgression, ThornPoisonDeprogression, ThornPoisonEnd, CovertArtsCharges,
                      AccountName, AccountSubscription, ProfileStart, ProfileName, ProfileProfession, ProfileRaceGender,
                      ProfileHouseCHE, ResignCHE, ResignConfirmCHE,
                      ShadowEssence, ShadowEssenceGain, ShadowEssenceCap, SacrificeMana, SacrificeChannel, SacrificeInfest,
                      SacrificeFate, SacrificeShift, SacrificeEmpower, SummonMinion, GemstoneDust, EnhanciveStart, EnhanciveStat, EnhanciveSkillsSection,
                      EnhanciveSkillRanks, EnhanciveSkillBonus, EnhanciveResourcesSection, EnhanciveResource,
                      EnhanciveMartialSection, EnhanciveMartialSkill, EnhanciveSpellsSection, EnhanciveSpells,
                      EnhanciveStatisticsSection, EnhanciveStatistic, EnhanciveEnd, EnhanciveNone,
                      EnhanciveOn, EnhanciveOff, EnhancivePauses].freeze
          # Mid-line patterns are matched anywhere in the line, so they cannot be part
          # of the \A-anchored fast path. Add future mid-line patterns here (wrap in
          # Regexp.union for more than one); the Parser.parse guard does not change.
          AllMid = CutthroatActiveMid
          # Fast-path guard for Parser.parse. Every pattern in ALL_LIST is anchored to
          # the start of the line, so anchoring the union with \A lets the engine
          # attempt it only at position 0 instead of scanning every position of long
          # (usually non-matching) lines -- that scan was ~half of all server-thread
          # CPU. Mid-line patterns (AllMid) keep their own scanning check.
          AllStart = Regexp.new('\A(?:' + Regexp.union(ALL_LIST).source + ')').freeze
        end

        module State
          @state = :ready
          Goals = :goals
          Profile = :profile
          # PROFILE output whose Name: line is this character's; only this state
          # may write CHE. Entered from Profile or ProfileTitled, left on the House
          # line or prompt.
          ProfileSelf = :profile_self
          # PROFILE output whose Name: line has this character's name after other
          # words: our own prename title, or another player's title or surname. The
          # Race/Gender line decides: a match with our stored stats moves to
          # ProfileSelf, anything else to Ready. Entered from Profile only.
          ProfileTitled = :profile_titled
          Ready = :ready
          # Enhancive parsing states
          EnhanciveStats = :enhancive_stats
          EnhanciveSkills = :enhancive_skills
          EnhanciveResources = :enhancive_resources
          EnhanciveMartial = :enhancive_martial
          EnhanciveSpells = :enhancive_spells
          EnhanciveStatistics = :enhancive_statistics

          def self.set(state)
            case state
            when Goals, Profile
              unless @state.eql?(Ready)
                Lich.log "error: Infomon::Parser::State is in invalid state(#{@state}) - caller: #{caller[0]}"
                fail "--- Lich: error: Infomon::Parser::State is in invalid state(#{@state}) - caller: #{caller[0]}"
              end
            when ProfileTitled
              unless @state.eql?(Profile)
                Lich.log "error: Infomon::Parser::State is in invalid state(#{@state}) - caller: #{caller[0]}"
                fail "--- Lich: error: Infomon::Parser::State is in invalid state(#{@state}) - caller: #{caller[0]}"
              end
            when ProfileSelf
              unless @state.eql?(Profile) || @state.eql?(ProfileTitled)
                Lich.log "error: Infomon::Parser::State is in invalid state(#{@state}) - caller: #{caller[0]}"
                fail "--- Lich: error: Infomon::Parser::State is in invalid state(#{@state}) - caller: #{caller[0]}"
              end
            when EnhanciveStats, EnhanciveSkills, EnhanciveResources, EnhanciveMartial, EnhanciveSpells, EnhanciveStatistics
              # Enhancive states can start from Ready or transition between each other
              unless @state.eql?(Ready) || enhancive_state?
                Lich.log "error: Infomon::Parser::State is in invalid state(#{@state}) - caller: #{caller[0]}"
                fail "--- Lich: error: Infomon::Parser::State is in invalid state(#{@state}) - caller: #{caller[0]}"
              end
            end
            @state = state
          end

          def self.get
            @state
          end

          def self.enhancive_state?
            [EnhanciveStats, EnhanciveSkills, EnhanciveResources,
             EnhanciveMartial, EnhanciveSpells, EnhanciveStatistics].include?(@state)
          end
        end

        # Adjusts the shadow essence count from a game message. Does nothing
        # once the game reports the count itself (XMLParser.parse_shadow_essence),
        # which would otherwise count the same change twice.
        #
        # @param change [Integer] essence gained, or negative for spent
        # @return [void]
        def self.adjust_shadow_essence(change)
          return if Infomon.shadow_essence_reported

          Infomon.set('resources.shadow_essence', (Lich::Resources.shadow_essence.to_i + change).clamp(0, 5))
        end

        def self.find_cat(category)
          case category
          when /Armor/
            'Armor'
          when /Ascension/
            'Ascension'
          when /Combat/
            'CMan'
          when /Feat/
            'Feat'
          when /Shield/
            'Shield'
          when /Weapon/
            'Weapon'
          end
        end

        # Resolves a learn/unlearn line to its Infomon key.
        #
        # @param category [String] the category text from the game line
        # @param psm [String] the ability name from the game line
        # @return [String, nil] e.g. "ascension.kaistouch", or nil when the
        #   name is not in that category's lookups (so no junk key is written)
        def self.psm_key(category, psm)
          cat = find_cat(category)
          return nil unless cat

          db_name = PSMS.find_name(psm, cat)
          db_name && "#{cat.downcase}.#{db_name[:short_name]}"
        end

        # The value of a <block>.parsed_at key: Unix time in nanoseconds, as an
        # Integer because Infomon stores no Float. It differs from the stored
        # one on every parse, so the write is never skipped as unchanged.
        def self.parse_timestamp
          Process.clock_gettime(Process::CLOCK_REALTIME, :nanosecond)
        end
        private_class_method :parse_timestamp

        # Updates character data from one game-output line.
        #
        # @param line [String] One physical line of game output
        # @return [Symbol] :ok when handled, or :noop when ignored
        # @note Parsing errors are reported to the user, logged, and suppressed; their return is unspecified.
        def self.parse(line)
          # O(1) vs O(N): the anchored union is attempted only at line start; mid-line
          # patterns (AllMid) are checked separately.
          #
          # No multi-line fallback is needed here (unlike infomon/xmlparser.rb, which
          # is handed the raw, possibly multi-line server_string). Parser.parse is fed
          # one physical line at a time -- Game.process_xml_data does
          # stripped_server.split("\r\n").each { |l| Infomon::Parser.parse(l) } -- and
          # the server stream is \r\n-aligned, so +line+ never carries an interior
          # newline whose 2nd+ line an inner ^ anchor would need to match.
          return :noop unless Pattern::AllStart.match?(line) || Pattern::AllMid.match?(line)

          begin
            case line
            # blob saves
            when Pattern::CharRaceProf
              # name captured here, but do not rely on it - use XML instead
              @stat_hold = []
              Infomon.mutex_lock
              match = Regexp.last_match
              @stat_hold.push(['stat.race', match[:race].to_s],
                              ['stat.profession', match[:profession].to_s]) unless Effects::Spells.active?(1212)
              :ok
            when Pattern::CharGenderAgeExpLevel
              # level captured here, but do not rely on it - use XML instead
              match = Regexp.last_match
              @stat_hold.push(['stat.gender', match[:gender].to_s],
                              ['stat.age', match[:age].delete(',').to_i]) unless Effects::Spells.active?(1212)
              @stat_hold.push(['stat.experience', match[:experience].delete(',').to_i])
              :ok
            when Pattern::Stat
              match = Regexp.last_match
              @stat_hold.push(['stat.%s' % match[:stat], match[:value].to_i],
                              ['stat.%s_bonus' % match[:stat], match[:bonus].to_i],
                              ['stat.%s.enhanced' % match[:stat], match[:enhanced_value].to_i],
                              ['stat.%s.enhanced_bonus' % match[:stat], match[:enhanced_bonus].to_i])
              # Store base stats if present (from 'info full' command)
              if match[:base_value]
                @stat_hold.push(['stat.%s.base' % match[:stat], match[:base_value].to_i],
                                ['stat.%s.base_bonus' % match[:stat], match[:base_bonus].to_i])
              end
              :ok
            when Pattern::StatEnd
              match = Regexp.last_match
              @stat_hold.push(['currency.silver', match[:silver].delete(',').to_i])
              begin
                Infomon.upsert_batch(@stat_hold)
              ensure
                Infomon.mutex_unlock
              end
              :ok
            when Pattern::Fame # serves as ExprStart
              @expr_hold = []
              Infomon.mutex_lock
              match = Regexp.last_match
              @expr_hold.push(['experience.fame', match[:fame].delete(',').to_i])
              :ok
            when Pattern::RealExp
              match = Regexp.last_match
              @expr_hold.push(['experience.field_experience_current', match[:fxp_current].delete(',').to_i],
                              ['experience.field_experience_max', match[:fxp_max].delete(',').to_i])
              :ok
            when Pattern::AscExp
              match = Regexp.last_match
              @expr_hold.push(['experience.ascension_experience', match[:ascension_experience].delete(',').to_i])
              :ok
            when Pattern::TotalExp
              match = Regexp.last_match
              @expr_hold.push(['experience.total_experience', match[:total_experience].delete(',').to_i])
              @expr_hold.push(['experience.deaths_sting', match[:deaths_sting]])
              :ok
            when Pattern::LTE
              match = Regexp.last_match
              @expr_hold.push(['experience.long_term_experience', match[:long_term_experience].delete(',').to_i],
                              ['experience.deeds', match[:deeds].to_i])
              :ok
            when Pattern::ExprEnd
              begin
                Infomon.upsert_batch(@expr_hold + [['experience.parsed_at', parse_timestamp]])
              ensure
                Infomon.mutex_unlock
              end
              :ok
            when Pattern::SkillStart
              @skills_hold = []
              Infomon.mutex_lock
              :ok
            when Pattern::Skill
              if Infomon.mutex.owned?
                match = Regexp.last_match
                @skills_hold.push(['skill.%s' % match[:name].downcase, match[:ranks].to_i],
                                  ['skill.%s_bonus' % match[:name], match[:bonus].to_i])
                :ok
              else
                :noop
              end
            when Pattern::SpellRanks
              if Infomon.mutex.owned?
                match = Regexp.last_match
                @skills_hold.push(['spell.%s' % match[:name].downcase, match[:rank].to_i])
                :ok
              else
                :noop
              end
            when Pattern::SkillEnd
              if Infomon.mutex.owned?
                begin
                  Infomon.upsert_batch(@skills_hold)
                ensure
                  Infomon.mutex_unlock
                end
                :ok
              else
                :noop
              end
            when Pattern::GoalsDetected
              State.set(State::Goals)
              :ok
            when Pattern::GoalsEnded
              if State.get.eql?(State::Goals)
                State.set(State::Ready)
                respond
                _respond Lich::Messaging.monsterbold('You just trained your character.  Lich will gather your updated skills.')
                respond
                # temporary inform for users about command
                # fixme: update ExecCommand to consistently perform local API actions from lib files
                respond "[infomon_sync]#{$SEND_CHARACTER}skills"
                Game._puts("#{$cmd_prefix}skills")
                :ok
              else
                :noop
              end
            when Pattern::InnCheckedOut
              respond
              _respond Lich::Messaging.monsterbold('You just left an Inn.  Lich will gather your updated Stats and skills.')
              respond
              respond "[infomon_sync]#{$SEND_CHARACTER}skills"
              Game._puts("#{$cmd_prefix}skills")
              respond "[infomon_sync]#{$SEND_CHARACTER}info"
              Game._puts("#{$cmd_prefix}info")
              :ok
            when Pattern::PSMStart
              match = Regexp.last_match
              @psm_hold = []
              @psm_cat = find_cat(match[:cat])
              Infomon.mutex_lock
              :ok
            when Pattern::PSM
              match = Regexp.last_match
              @psm_hold.push(["#{@psm_cat.downcase}.%s" % match[:command], match[:ranks].to_i])
              :ok
            when Pattern::PSMEnd
              begin
                Infomon.upsert_batch(@psm_hold)
              ensure
                Infomon.mutex_unlock
              end
              :ok
            when Pattern::NoWarcries
              Infomon.upsert_batch([['warcry.bertrandts_bellow', 0],
                                    ['warcry.yerties_yowlp', 0],
                                    ['warcry.gerrelles_growl', 0],
                                    ['warcry.seanettes_shout', 0],
                                    ['warcry.carns_cry', 0],
                                    ['warcry.horlands_holler', 0]])
              :ok
            # end of blob saves
            when Pattern::Warcries
              match = Regexp.last_match
              Infomon.set('warcry.%s' % match[:name].split(' ')[1], 1)
              :ok
            when Pattern::Levelup
              match = Regexp.last_match
              Infomon.upsert_batch([['stat.%s' % match[:stat], match[:value].to_i],
                                    ['stat.%s_bonus' % match[:stat], match[:bonus].to_i]])
              :ok
            when Pattern::SpellsSolo
              match = Regexp.last_match
              Infomon.set('spell.%s' % match[:name].downcase, match[:rank].to_i)
              :ok
            when Pattern::Citizenship
              Infomon.set('citizenship', Regexp.last_match[:town].to_s)
              :ok
            when Pattern::NoCitizenship
              Infomon.set('citizenship', 'None')
              :ok
            when Pattern::Society
              match = Regexp.last_match
              Infomon.set('society.status', match[:society].to_s)
              Infomon.set('society.rank', match[:rank].to_i)
              case match[:standing] # if Master in society the rank match is nil
              when 'Master'
                if /Voln/.match?(match[:society])
                  Infomon.set('society.rank', 26)
                elsif /Council of Light|Guardians of Sunfist/.match?(match[:society])
                  Infomon.set('society.rank', 20)
                end
              end
              :ok
            when Pattern::NoSociety
              Infomon.set('society.status', 'None')
              Infomon.set('society.rank', 0)
              :ok
            when Pattern::SocietyJoin
              match = Regexp.last_match.to_s
              case match[/Order|Lodge|Guardians/]
              when 'Order'
                Infomon.set('society.status', 'Order of Voln')
                Infomon.set('society.rank', 1)
              when 'Guardians'
                Infomon.set('society.status', "Guardians of Sunfist")
                Infomon.set('society.rank', 0)
              when 'Lodge'
                Infomon.set('society.status', 'Council of Light')
                Infomon.set('society.rank', 1)
              end
              :ok
            when Pattern::SocietyStep
              Infomon.set('society.rank', Infomon.get('society.rank') + 1)
              :ok
            when Pattern::SocietyResign
              Infomon.set('society.status', 'None')
              Infomon.set('society.rank', 0)
              :ok
            when Pattern::LearnPSM, Pattern::LearnTechnique
              match = Regexp.last_match
              key = psm_key(match[:cat], match[:psm])
              return :noop unless key

              Infomon.set(key, match[:rank].to_i)
              :ok
            when Pattern::UnlearnPSM, Pattern::UnlearnTechnique
              match = Regexp.last_match
              key = psm_key(match[:cat], match[:psm])
              return :noop unless key

              no_decrement = (match.string =~ /have decreased to/)
              Infomon.set(key, (no_decrement ? match[:rank].to_i : match[:rank].to_i - 1))
              :ok
            when Pattern::LostTechnique
              match = Regexp.last_match
              key = psm_key(match[:cat], match[:psm])
              return :noop unless key

              Infomon.set(key, 0)
              :ok
            when Pattern::ResourceHeader
              # RESOURCE has no last line every character gets; this first one
              # is there even when no resource rows follow.
              Infomon.set('resources.parsed_at', parse_timestamp)
              :ok
            when Pattern::Resource
              match = Regexp.last_match
              Infomon.set('resources.weekly', match[:weekly].delete(',').to_i)
              Infomon.set('resources.total', match[:total].delete(',').to_i)
              :ok
            when Pattern::Suffused
              match = Regexp.last_match
              Infomon.set('resources.type', match[:type].to_s)
              Infomon.set('resources.suffused', match[:suffused].delete(',').to_i)
              :ok
            when Pattern::VolnFavor
              match = Regexp.last_match
              Infomon.set('resources.voln_favor', match[:favor].delete(',').to_i)
              :ok
            when Pattern::CovertArtsCharges
              match = Regexp.last_match
              Infomon.set('resources.covert_arts_charges', match[:charges].delete(',').to_i)
              :ok
            when Pattern::ShadowEssence
              match = Regexp.last_match
              Infomon.set('resources.shadow_essence', match[:essence].to_i.clamp(0, 5))
              :ok
            when Pattern::ShadowEssenceGain
              adjust_shadow_essence(1)
              :ok
            when Pattern::ShadowEssenceCap
              Infomon.set('resources.shadow_essence', 5)
              :ok
            when Pattern::SacrificeMana
              match = Regexp.last_match
              # Calculate effective mana control ranks
              effective_mana_ranks = [Skills.elemental_mana_control, Skills.spirit_mana_control].max + [Skills.elemental_mana_control, Skills.spirit_mana_control].min / 2

              # Base mana for first essence
              base_mana = Char.level + 20

              # Mana per essence after
              mana_per_essence = (base_mana * (0.5 + effective_mana_ranks.clamp(0, 60) / 120))

              # Estimate of essences used
              essences_used = (((match[:amount].to_i - mana_per_essence) / (base_mana * 0.5))).round.clamp(1, 5)
              adjust_shadow_essence(-essences_used)
              :ok
            when Pattern::SacrificeChannel, Pattern::SacrificeInfest, Pattern::SacrificeFate, Pattern::SacrificeShift,
                 Pattern::SacrificeEmpower, Pattern::SummonMinion
              adjust_shadow_essence(-1)
              :ok
            when Pattern::GigasArtifactFragments
              match = Regexp.last_match
              Infomon.set('currency.gigas_artifact_fragments', match[:gigas_artifact_fragments].delete(',').to_i)
              :ok
            when Pattern::RedsteelMarks
              match = Regexp.last_match
              Infomon.set('currency.redsteel_marks', match[:redsteel_marks].delete(',').to_i)
              :ok
            when Pattern::GemstoneDust
              match = Regexp.last_match
              Infomon.set('currency.gemstone_dust', match[:gemstone_dust].delete(',').to_i)
              :ok
            when Pattern::TicketGeneral
              match = Regexp.last_match
              Infomon.set('currency.tickets', match[:tickets].delete(',').to_i)
              :ok
            when Pattern::TicketBlackscrip
              match = Regexp.last_match
              Infomon.set('currency.blackscrip', match[:blackscrip].delete(',').to_i)
              :ok
            when Pattern::TicketBloodscrip
              match = Regexp.last_match
              Infomon.set('currency.bloodscrip', match[:bloodscrip].delete(',').to_i)
              :ok
            when Pattern::TicketEtherealScrip
              match = Regexp.last_match
              Infomon.set('currency.ethereal_scrip', match[:ethereal_scrip].delete(',').to_i)
              :ok
            when Pattern::TicketSoulShards
              match = Regexp.last_match
              Infomon.set('currency.soul_shards', match[:soul_shards].delete(',').to_i)
              :ok
            when Pattern::TicketGold
              match = Regexp.last_match
              Infomon.set('currency.gold', match[:gold].delete(',').to_i)
              :ok
            when Pattern::TicketRaikhen
              match = Regexp.last_match
              Infomon.set('currency.raikhen', match[:raikhen].delete(',').to_i)
              :ok
            when Pattern::TicketAevit
              match = Regexp.last_match
              Infomon.set('currency.aevit', match[:aevit].delete(',').to_i)
              :ok
            when Pattern::WealthSilver
              match = Regexp.last_match
              case match[:silver]
              when 'no'
                Infomon.set('currency.silver', 0)
              when 'but one'
                Infomon.set('currency.silver', 1)
              else
                Infomon.set('currency.silver', match[:silver].delete(',').to_i)
              end
              :ok
            when Pattern::WealthSilverContainer
              match = Regexp.last_match
              Infomon.set('currency.silver_container', match[:silver].delete(',').to_i)
              :ok
            when Pattern::WealthSilverTotal
              match = Regexp.last_match
              Infomon.set('currency.silver_total', match[:silver].delete(',').to_i)
              :ok
            when Pattern::WealthNotes
              match = Regexp.last_match
              Infomon.set('currency.notes', match[:silver].delete(',').to_i)
              :ok
            when Pattern::AccountName
              if Lich::Common::Account.name.nil?
                match = Regexp.last_match
                Lich::Common::Account.name = match[:name].upcase
                :ok
              else
                :noop
              end
            when Pattern::AccountSubscription
              match = Regexp.last_match
              Lich::Common::Account.subscription = match[:subscription].gsub('Standard', 'Normal').gsub('F2P', 'Free').gsub('Platinum', 'Premium').upcase
              Infomon.set('account.type', match[:subscription].gsub('Standard', 'Normal').gsub('F2P', 'Free').upcase)
              :ok
            when Pattern::ProfileStart
              State.set(State::Profile)
              :ok
            when Pattern::ProfileName
              if State.get.eql?(State::Profile)
                # Fail closed: CHE is only written once the profile is confirmed to
                # be this character's, so another player's House line (or a title
                # such as "Chatelaine of Rone Academy") can never be recorded as ours.
                # Our name first: ours. Our name after other words: either our own
                # prename title ("Great Lord Somebody") or another player's title or
                # surname ("Otherchar Somebody"), which the name alone cannot tell
                # apart, so ProfileTitled waits for the Race/Gender line.
                words = Regexp.last_match[:name].sub(/\s+\(.*\)\z/, '').split
                State.set(case words.index(Char.name)
                          when nil then State::Ready
                          when 0 then State::ProfileSelf
                          else State::ProfileTitled
                          end)
                :ok
              else
                :noop
              end
            when Pattern::ProfileProfession
              if State.get.eql?(State::ProfileTitled)
                profession = Infomon.get('stat.profession')
                State.set(State::Ready) if profession && !Regexp.last_match[:profession].eql?(profession)
                :ok
              else
                :noop
              end
            when Pattern::ProfileRaceGender
              if State.get.eql?(State::ProfileTitled)
                # Every PROFILE shows this line before AFFILIATIONS. Unknown stats
                # (no INFO parsed yet) cannot confirm, so they fail closed too.
                match = Regexp.last_match
                race = Infomon.get('stat.race')
                gender = Infomon.get('stat.gender')
                ours = race && gender && match[:race].eql?(race) && match[:gender].eql?(gender)
                State.set(ours ? State::ProfileSelf : State::Ready)
                :ok
              else
                :noop
              end
            when Pattern::ProfileHouseCHE
              if State.get.eql?(State::ProfileSelf)
                match = Regexp.last_match
                Infomon.set('che', (match[:none] ? 'none' : Lich::Util.normalize_name(match[:house])))
                State.set(State::Ready)
                :ok
              else
                :noop
              end
            when Pattern::ResignCHE
              match = Regexp.last_match
              Infomon.set('che', (match[:none] ? 'none' : Lich::Util.normalize_name(match[:house])))
              :ok
            when Pattern::ResignConfirmCHE
              Infomon.set('che', 'none')
              :ok

            # TODO: refactor / streamline?
            when Pattern::ThornPoisonStart, Pattern::ThornPoisonProgression, Pattern::ThornPoisonDeprogression
              Infomon.set('status.thorned', true)
              :ok
            when Pattern::ThornPoisonEnd
              Infomon.set('status.thorned', false)
              :ok
            when Pattern::SleepActive
              Infomon.set('status.sleeping', true)
              :ok
            when Pattern::SleepNoActive
              Infomon.set('status.sleeping', false)
              :ok
            when Pattern::BindActive
              Infomon.set('status.bound', true)
              :ok
            when Pattern::BindNoActive
              Infomon.set('status.bound', false)
              :ok
            when Pattern::SilenceActive
              Infomon.set('status.silenced', true)
              :ok
            when Pattern::SilenceNoActive
              Infomon.set('status.silenced', false)
              :ok
            when Pattern::CalmActive
              Infomon.set('status.calmed', true)
              :ok
            when Pattern::CalmNoActive
              Infomon.set('status.calmed', false)
              :ok
            when Pattern::CutthroatActive
              Infomon.set('status.cutthroat', true)
              :ok
            when Pattern::CutthroatNoActive
              Infomon.set('status.cutthroat', false)
              :ok
            when Pattern::SpellUpMsgs
              spell = Spell.list.find do |s|
                line =~ /^#{s.msgup}$/
              end
              # A start message while the spell is already up is the game
              # refreshing it: a refreshable timer resets to its full
              # duration, anything else keeps the timer it has.
              spell.putup if !spell.active? || spell.refreshable?
              # add various cooldowns back without affecting parse speed
              Spells.require_cooldown(spell)
              # The group (EVOKE) version of a spell says so in the caster's
              # own start message; every other view of the same spell (a
              # self-cast, or being on the receiving end) leaves the clause
              # out. That is the only notice the caster gets that a group
              # casting landed, so it is where the per-target cooldowns start.
              Group.record_spell_cooldown(spell) if line.include?('your group')
              :ok
            when Pattern::SpellTargetUpMsgs
              # A spell landing on someone else, named in the third person.
              # The cooldown it starts belongs to that character whoever cast
              # it, so this counts the same seen from across the room as it
              # does from the caster.
              target = Regexp.last_match(:noun)
              spell = Spell.list.find do |s|
                s.target_msgup && line =~ /^#{s.target_msgup}$/
              end
              Group.record_target_cooldown(spell, target) if spell
              :ok
            when Pattern::SpellDnMsgs
              spell = Spell.list.find do |s|
                line =~ /^#{s.msgdn}$/
              end
              spell.putdown if spell.active?
              :ok
            when Pattern::SpellsongRenewed
              Spellsong.renewed
              :ok
            # === ENHANCIVE PARSING ===
            # Any section header can start enhancive parsing (output may not include all sections)
            when Pattern::EnhanciveStart
              # Transition first: if State.set raises, the lock has not been taken yet.
              fresh = !State.enhancive_state?
              State.set(State::EnhanciveStats)
              if fresh
                @enhancive_hold = []
                Infomon.mutex_lock
                Lich::Gemstone::Enhancive.reset_all
              end
              :ok
            when Pattern::EnhanciveStat
              if State.get == State::EnhanciveStats
                match = Regexp.last_match
                stat_key = Lich::Gemstone::Enhancive::STAT_ABBREV[match[:abbr]]
                @enhancive_hold.push(["enhancive.stat.#{stat_key}", match[:value].to_i]) if stat_key
                :ok
              else
                :noop
              end
            when Pattern::EnhanciveSkillsSection
              # Transition first: if State.set raises, the lock has not been taken yet.
              fresh = !State.enhancive_state?
              State.set(State::EnhanciveSkills)
              if fresh
                @enhancive_hold = []
                Infomon.mutex_lock
                Lich::Gemstone::Enhancive.reset_all
              end
              :ok
            when Pattern::EnhanciveSkillRanks
              if State.get == State::EnhanciveSkills
                match = Regexp.last_match
                skill_key = Lich::Gemstone::Enhancive::SKILL_NAME_MAP[match[:name].strip]
                @enhancive_hold.push(["enhancive.skill.#{skill_key}.ranks", match[:value].to_i]) if skill_key
                :ok
              else
                :noop
              end
            when Pattern::EnhanciveSkillBonus
              if State.get == State::EnhanciveSkills
                match = Regexp.last_match
                skill_key = Lich::Gemstone::Enhancive::SKILL_NAME_MAP[match[:name].strip]
                @enhancive_hold.push(["enhancive.skill.#{skill_key}.bonus", match[:value].to_i]) if skill_key
                :ok
              else
                :noop
              end
            when Pattern::EnhanciveResourcesSection
              # Transition first: if State.set raises, the lock has not been taken yet.
              fresh = !State.enhancive_state?
              State.set(State::EnhanciveResources)
              if fresh
                @enhancive_hold = []
                Infomon.mutex_lock
                Lich::Gemstone::Enhancive.reset_all
              end
              :ok
            when Pattern::EnhanciveResource
              if State.get == State::EnhanciveResources
                match = Regexp.last_match
                resource_key = Lich::Gemstone::Enhancive::RESOURCE_NAME_MAP[match[:name].strip]
                @enhancive_hold.push(["enhancive.resource.#{resource_key}", match[:value].to_i]) if resource_key
                :ok
              else
                :noop
              end
            when Pattern::EnhanciveMartialSection
              # Transition first: if State.set raises, the lock has not been taken yet.
              fresh = !State.enhancive_state?
              State.set(State::EnhanciveMartial)
              if fresh
                @enhancive_hold = []
                Infomon.mutex_lock
                Lich::Gemstone::Enhancive.reset_all
              end
              :ok
            when Pattern::EnhanciveMartialSkill
              if State.get == State::EnhanciveMartial
                match = Regexp.last_match
                martial_key = Lich::Gemstone::Enhancive.martial_display_to_symbol(match[:name].strip)
                @enhancive_hold.push(["enhancive.martial.#{martial_key}", match[:value].to_i]) if martial_key
                :ok
              else
                :noop
              end
            when Pattern::EnhanciveSpellsSection
              # Transition first: if State.set raises, the lock has not been taken yet.
              fresh = !State.enhancive_state?
              State.set(State::EnhanciveSpells)
              if fresh
                @enhancive_hold = []
                Infomon.mutex_lock
                Lich::Gemstone::Enhancive.reset_all
              end
              :ok
            when Pattern::EnhanciveSpells
              if State.get == State::EnhanciveSpells
                match = Regexp.last_match
                spell_nums = match[:spells].split(',').map { |s| s.strip.to_i }
                @enhancive_hold.push(["enhancive.spells", spell_nums.join(',')])
                :ok
              else
                :noop
              end
            when Pattern::EnhanciveStatisticsSection
              # Transition first: if State.set raises, the lock has not been taken yet.
              fresh = !State.enhancive_state?
              State.set(State::EnhanciveStatistics)
              if fresh
                @enhancive_hold = []
                Infomon.mutex_lock
                Lich::Gemstone::Enhancive.reset_all
              end
              :ok
            when Pattern::EnhanciveStatistic
              if State.get == State::EnhanciveStatistics
                match = Regexp.last_match
                case match[:name]
                when 'Enhancive Items'
                  @enhancive_hold.push(['enhancive.stats.item_count', match[:value].to_i])
                when 'Enhancive Properties'
                  @enhancive_hold.push(['enhancive.stats.property_count', match[:value].to_i])
                when 'Total Enhancive Amount'
                  @enhancive_hold.push(['enhancive.stats.total_amount', match[:value].to_i])
                end
                :ok
              else
                :noop
              end
            when Pattern::EnhanciveEnd
              if State.enhancive_state?
                begin
                  Infomon.upsert_batch(@enhancive_hold + [['enhancive.parsed_at', parse_timestamp]])
                ensure
                  Infomon.mutex_unlock
                  State.set(State::Ready)
                end
                :ok
              else
                :noop
              end
            when Pattern::EnhanciveNone
              # Player has no enhancives - reset all values to 0
              Lich::Gemstone::Enhancive.reset_all
              Infomon.set('enhancive.parsed_at', parse_timestamp)
              :ok
            when Pattern::EnhanciveOn
              Infomon.set('enhancive.active', true)
              :ok
            when Pattern::EnhanciveOff
              Infomon.set('enhancive.active', false)
              :ok
            when Pattern::EnhancivePauses
              match = Regexp.last_match
              Infomon.set('enhancive.pauses', match[:pauses].to_i)
              :ok
            else
              :noop
            end
          rescue StandardError
            respond "--- Lich: error: Infomon::Parser.parse: #{$!}"
            respond "--- Lich: error: line: #{line}"
            Lich.log "error: Infomon::Parser.parse: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
            Lich.log "error: line: #{line}\n\t"
          end
        end
      end
    end
  end
end
