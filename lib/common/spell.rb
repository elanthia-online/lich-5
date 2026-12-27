=begin
spell.rb: Core lich file for spell management and for spell related scripts.
=end

require 'open-uri'
require 'ox'

module Lich
  module Common
    class Spell
      @@list ||= Array.new
      @@loaded ||= false
      @@cast_lock ||= Array.new
      @@bonus_list ||= Array.new
      @@cost_list ||= Array.new
      @@load_mutex = Mutex.new
      @@after_stance = nil
      attr_reader :num, :name, :timestamp, :msgup, :msgdn, :circle, :active, :type, :cast_proc, :real_time, :persist_on_death, :availability, :no_incant, :last_cast, :group_cooldown, :target_cooldown, :target_msgup
      attr_accessor :stance, :channel

      @@prepare_regex = Regexp.union(
        /^You already have a spell readied!  You must RELEASE it if you wish to prepare another!$/,
        /^Your spell(?:song)? is ready\./,
        /^You can't think clearly enough to prepare a spell!$/,
        /^You are concentrating too intently .*?to prepare a spell\.$/,
        /^You are too injured to make that dextrous of a movement/,
        /^The searing pain in your throat makes that impossible/,
        /^But you don't have any mana!\.$/,
        /^You can't make that dextrous of a move!$/,
        /^As you begin to prepare the spell the wind blows small objects at you thwarting your attempt\.$/,
        /^You do not know that spell!$/,
        /^All you manage to do is cough up some blood\.$/,
        /^You can't do that with all the ooze pressing in around you!$/,
        /^The incantations of countless spells swirl through your mind as a golden light flashes before your eyes\./
      )
      @@results_regex = Regexp.union(
        /^(?:Cast|Sing) Roundtime [0-9]+ Seconds?\.$/,
        /^Cast at what\?$/,
        /^But you don't have any mana!$/,
        /^You don't have a spell prepared!$/,
        /keeps? the spell from working\./,
        /^Be at peace my child, there is no need for spells of war in here\.$/,
        /Spells of War cannot be cast/,
        /^As you focus on your magic, your vision swims with a swirling haze of crimson\.$/,
        /^Your magic fizzles ineffectually\.$/,
        /^All you manage to do is cough up some blood\.$/,
        /^And give yourself away!  Never!$/,
        /^You are unable to do that right now\.$/,
        /^You can't do that with all the ooze pressing in around you!$/,
        /^You feel a sudden rush of power as you absorb [0-9]+ mana!$/,
        /^You are unable to drain it!$/,
        /leaving you casting at nothing but thin air!$/,
        /^You don't seem to be able to move to do that\.$/,
        /^Provoking a GameMaster is not such a good idea\.$/,
        /^You can't think clearly enough to prepare a spell!$/,
        /^You do not currently have a target\.$/,
        /The incantations of countless spells swirl through your mind as a golden light flashes before your eyes\./,
        /You can only evoke certain spells\./,
        /You can only channel certain spells for extra power\./,
        /That is not something you can prepare\./,
        /^\[Spell preparation time: \d seconds?\]$/,
        /^You are too injured to make that dextrous of a movement/,
        /^You can't make that dextrous of a move!$/
      )

      def initialize(xml_spell)
        @num = xml_spell['number'].to_i
        @name = xml_spell['name']
        @type = xml_spell['type']
        @no_incant = ((xml_spell['incant'] == 'no') ? true : false)
        if xml_spell['availability'] == 'all'
          @availability = 'all'
        elsif xml_spell['availability'] == 'group'
          @availability = 'group'
        else
          @availability = 'self-cast'
        end
        @bonus = Hash.new
        xml_spell.locate('bonus').each { |e|
          bonus_type = e['type']
          next unless bonus_type # skip malformed bonus elements

          @bonus[bonus_type] = e.text
        }
        @msgup = xml_spell.locate('message').select { |e| e['type'].downcase == 'start' }.collect { |e| e.text }.join('$|^')
        @msgup = nil if @msgup.empty?
        @msgdn = xml_spell.locate('message').select { |e| e['type'].downcase == 'end' }.collect { |e| e.text }.join('$|^')
        @msgdn = nil if @msgdn.empty?
        @stance = ((xml_spell['stance'] =~ /^(yes|true)$/i) ? true : false)
        @channel = ((xml_spell['channel'] =~ /^(yes|true)$/i) ? true : false)
        @cost = Hash.new
        xml_spell.locate('cost').each { |xml_cost|
          cost_type = xml_cost['type']&.downcase
          next unless cost_type # skip malformed cost elements

          @cost[cost_type] ||= Hash.new
          # cast-type defaults to 'self' if not specified (most cost elements omit it)
          if xml_cost['cast-type']&.downcase == 'target'
            @cost[cost_type]['target'] = xml_cost.text
          else
            @cost[cost_type]['self'] = xml_cost.text
          end
        }
        @duration = Hash.new
        xml_spell.locate('duration').each { |xml_duration|
          # cast-type defaults to 'self' if not specified
          if xml_duration['cast-type']&.downcase == 'target'
            cast_type = 'target'
          else
            cast_type = 'self'
            if xml_duration['real-time'] =~ /^(yes|true)$/i
              @real_time = true
            else
              @real_time = false
            end
          end
          @duration[cast_type] = Hash.new
          @duration[cast_type][:duration] = xml_duration.text
          span = xml_duration['span']&.downcase
          @duration[cast_type][:stackable] = (span == 'stackable')
          @duration[cast_type][:refreshable] = (span == 'refreshable')
          if xml_duration['multicastable'] =~ /^(yes|true)$/i
            @duration[cast_type][:multicastable] = true
          else
            @duration[cast_type][:multicastable] = false
          end
          if xml_duration['persist-on-death'] =~ /^(yes|true)$/i
            @persist_on_death = true
          else
            @persist_on_death = false
          end
          if xml_duration['max']
            @duration[cast_type][:max_duration] = xml_duration['max'].to_f
          else
            @duration[cast_type][:max_duration] = 250.0
          end
        }
        @cast_proc = xml_spell.locate('cast-proc').first&.text
        # Seconds a character is locked out of this spell, by kind. A 'group'
        # cooldown covers another group (EVOKE) casting of it; a 'target'
        # cooldown covers the spell landing on them from any caster, paired
        # with the third-person message that names them. Both are nil when the
        # spell declares no cooldown of that kind. See Group.spell_cooldown and
        # Group.spell_cooldown_ready?.
        xml_spell.locate('cooldown').each { |xml_cooldown|
          case xml_cooldown['type'].to_s.downcase
          when 'group'
            @group_cooldown = xml_cooldown.text.to_i
          when 'target'
            @target_cooldown = xml_cooldown.text.to_i
          end
        }
        @target_msgup = xml_spell.locate('message')
                                 .select { |e| e['type'].to_s.downcase == 'target-start' }
                                 .collect { |e| e.text }.join('$|^')
        @target_msgup = nil if @target_msgup.empty?
        @last_cast = Time.at(0)
        @timestamp = Time.now
        @timeleft = 0
        @active = false
        @circle = (num.to_s.length == 3 ? num.to_s[0..0] : num.to_s[0..1])
        @@list.push(self) unless @@list.find { |spell| spell.num == @num }
        # self # rubocop Lint/Void: self used in void context
      end

      # Every line that answers a cast: the regex {#cast} waits on, exposed
      # so a caller that sends and confirms on its own terms can wait on
      # the same lines instead of copying them.
      #
      # @param results_of_interest [Regexp, nil] extra lines to match, as {#cast} takes
      # @return [Regexp]
      def Spell.results_regex(results_of_interest: nil)
        return @@results_regex unless results_of_interest.is_a?(Regexp)
        Regexp.union(@@results_regex, results_of_interest)
      end

      def Spell.after_stance=(val)
        @@after_stance = val
      end

      def Spell.after_stance
        @@after_stance
      end

      def Spell.load(filename = nil)
        if filename.nil?
          filename = File.join(DATA_DIR, 'effect-list.xml')
          unless File.exist?(filename)
            begin
              File.write(filename, URI.open('https://raw.githubusercontent.com/elanthia-online/scripts/master/scripts/effect-list.xml').read)
              Lich.log('effect-list.xml missing from DATA dir. Downloaded effect-list.xml from EO\Scripts GitHub complete.')
            rescue StandardError
              respond "--- Lich: error: Spell.load: #{$!}"
              Lich.log "error: Spell.load: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
              Lich.log('Github retrieval of effect-list.xml failed, trying ;repository instead.')
              Script.run('repository', 'download effect-list.xml --game=gs')
              return false unless File.exist?(filename)
            end
          end
        end
        # script = Script.current #rubocop useless assignment to variable - script
        Script.current
        @@load_mutex.synchronize {
          return true if @loaded
          begin
            spell_times = Hash.new
            # reloading spell data should not reset spell tracking...
            unless @@list.empty?
              @@list.each { |spell| spell_times[spell.num] = spell.timeleft if spell.active? }
              @@list.clear
            end
            # skip: :skip_none preserves whitespace verbatim -- spell up/down
            # messages are stored as regexes, and Ox's default whitespace
            # collapsing would turn the double spaces after periods into single
            # spaces and stop those patterns matching the real game lines.
            # Ox.load returns an Ox::Document when the file has an XML prolog
            # (effect-list.xml does) and the bare root Ox::Element otherwise.
            parsed = Ox.load(File.read(filename), mode: :generic, skip: :skip_none)
            xml_root = parsed.is_a?(Ox::Document) ? parsed.root : parsed
            xml_root.locate('spell').each { |xml_spell| Spell.new(xml_spell) }
            @@list.each { |spell|
              if spell_times[spell.num]
                spell.timeleft = spell_times[spell.num]
                spell.active = true
              end
            }
            @@bonus_list = @@list.collect { |spell| spell._bonus.keys }.flatten
            # @@bonus_list = @@bonus_list # | @@bonus_list #rubocop Binary operator | has identical operands.
            @@cost_list = @@list.collect { |spell| spell._cost.keys }.flatten
            # @@cost_list = @@cost_list # | @@cost_list #rubocop Binary operator | has identical operands.
            @@loaded = true
            return true
          rescue
            respond "--- Lich: error: Spell.load: #{$!}"
            Lich.log "error: Spell.load: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
            @@loaded = false
            return false
          end
        }
      end

      def Spell.[](val)
        Spell.load unless @@loaded
        if val.is_a?(Spell)
          val
        elsif (val.is_a?(Integer)) or (val.is_a?(String) and val =~ /^[0-9]+$/)
          @@list.find { |spell| spell.num == val.to_i }
        else
          val = Regexp.escape(val)
          (@@list.find { |s| s.name =~ /^#{val}$/i } || @@list.find { |s| s.name =~ /^#{val}/i } || @@list.find { |s| s.msgup =~ /#{val}/i or s.msgdn =~ /#{val}/i })
        end
      end

      def Spell.active
        Spell.load unless @@loaded
        active = Array.new
        @@list.each { |spell| active.push(spell) if spell.active? }
        active
      end

      def Spell.active?(val)
        Spell.load unless @@loaded
        Spell[val].active?
      end

      def Spell.list
        Spell.load unless @@loaded
        @@list
      end

      def Spell.upmsgs
        Spell.load unless @@loaded
        @@list.collect { |spell| spell.msgup }.compact
      end

      # Third-person start messages, for spells that name the character they
      # land on. Empty until the effect list carries target-start messages.
      def Spell.target_upmsgs
        Spell.load unless @@loaded
        @@list.collect { |spell| spell.target_msgup }.compact
      end

      def Spell.dnmsgs
        Spell.load unless @@loaded
        @@list.collect { |spell| spell.msgdn }.compact
      end

      def time_per_formula(options = {})
        activator_modifier = { 'tap' => 0.5, 'rub' => 1, 'wave' => 1, 'raise' => 1.33, 'drink' => 0, 'bite' => 0, 'eat' => 0, 'gobble' => 0 }
        can_haz_spell_ranks = /Spells\.(?:minorelemental|majorelemental|minorspiritual|majorspiritual|wizard|sorcerer|ranger|paladin|empath|cleric|bard|minormental)/
        skills = ['Spells.minorelemental', 'Spells.majorelemental', 'Spells.minorspiritual', 'Spells.majorspiritual', 'Spells.wizard', 'Spells.sorcerer', 'Spells.ranger', 'Spells.paladin', 'Spells.empath', 'Spells.cleric', 'Spells.bard', 'Spells.minormental', 'Skills.magicitemuse', 'Skills.arcanesymbols']
        if options[:caster] and (options[:caster] !~ /^(?:self|#{XMLData.name})$/i)
          if options[:target] and (options[:target].downcase == options[:caster].downcase)
            formula = @duration['self'][:duration].to_s.dup
          else
            formula = @duration['target'][:duration].dup || @duration['self'][:duration].to_s.dup
          end
          if options[:activator] =~ /^(#{activator_modifier.keys.join('|')})$/i
            if formula =~ can_haz_spell_ranks
              skills.each { |skill_name| formula.gsub!(skill_name, "(SpellRanks['#{options[:caster]}'].magicitemuse * #{activator_modifier[options[:activator]]}).to_i") }
              formula = "(#{formula})/2.0"
            elsif formula =~ /Skills\.(?:magicitemuse|arcanesymbols)/
              skills.each { |skill_name| formula.gsub!(skill_name, "(SpellRanks['#{options[:caster]}'].magicitemuse * #{activator_modifier[options[:activator]]}).to_i") }
            end
          elsif options[:activator] =~ /^(invoke|scroll)$/i
            if formula =~ can_haz_spell_ranks
              skills.each { |skill_name| formula.gsub!(skill_name, "SpellRanks['#{options[:caster]}'].arcanesymbols.to_i") }
              formula = "(#{formula})/2.0"
            elsif formula =~ /Skills\.(?:magicitemuse|arcanesymbols)/
              skills.each { |skill_name| formula.gsub!(skill_name, "SpellRanks['#{options[:caster]}'].arcanesymbols.to_i") }
            end
          else
            skills.each { |skill_name| formula.gsub!(skill_name, "SpellRanks[#{options[:caster].to_s.inspect}].#{skill_name.sub(/^(?:Spells|Skills)\./, '')}.to_i") }
          end
        else
          if options[:target] and (options[:target] !~ /^(?:self|#{XMLData.name})$/i)
            formula = @duration['target'][:duration].dup || @duration['self'][:duration].to_s.dup
          else
            formula = @duration['self'][:duration].to_s.dup
          end
          if options[:activator] =~ /^(#{activator_modifier.keys.join('|')})$/i
            if formula =~ can_haz_spell_ranks
              skills.each { |skill_name| formula.gsub!(skill_name, "(Skills.magicitemuse * #{activator_modifier[options[:activator]]}).to_i") }
              formula = "(#{formula})/2.0"
            elsif formula =~ /Skills\.(?:magicitemuse|arcanesymbols)/
              skills.each { |skill_name| formula.gsub!(skill_name, "(Skills.magicitemuse * #{activator_modifier[options[:activator]]}).to_i") }
            end
          elsif options[:activator] =~ /^(invoke|scroll)$/i
            if formula =~ can_haz_spell_ranks
              skills.each { |skill_name| formula.gsub!(skill_name, "Skills.arcanesymbols.to_i") }
              formula = "(#{formula})/2.0"
            elsif formula =~ /Skills\.(?:magicitemuse|arcanesymbols)/
              skills.each { |skill_name| formula.gsub!(skill_name, "Skills.arcanesymbols.to_i") }
            end
          end
        end
        formula
      end

      def time_per(options = {})
        formula = self.time_per_formula(options)
        if options[:line]
          # line = options[:line] rubocop useless assignment to line
          options[:line]
        end
        result = proc { eval(formula) }.call.to_f
        return 10.0 if defined?(Lich::Gemstone::SK) && Lich::Gemstone::SK.known?(self) && (result.nil? || result < 10)
        return result
      end

      def timeleft=(val)
        @timeleft = val
        @timestamp = Time.now
      end

      def timeleft
        if self.time_per_formula.to_s == 'Spellsong.timeleft'
          @timeleft = Spellsong.timeleft
        else
          @timeleft = @timeleft - ((Time.now - @timestamp) / 60.to_f)
          if @timeleft <= 0
            self.putdown
            return 0.to_f
          end
        end
        @timestamp = Time.now
        @timeleft
      end

      def minsleft
        self.timeleft
      end

      def secsleft
        self.timeleft * 60
      end

      def active=(val)
        @active = val
      end

      # Whether the spell is up: its active flag is set and time remains.
      #
      # A spell whose flag is off is answered before {#timeleft} is read.
      # Reading timeleft rebuilds the duration formula ({#time_per_formula})
      # every time, and {Spell.active} asks every spell in the list, so the
      # flag check keeps that scan cheap. While the clock only moves forward,
      # skipping the read changes no later answer: timeleft counts down from
      # its last update whenever it is next read. If the clock steps back,
      # the old scan could revive an expired spell whose flag was off;
      # skipping the read stops that, though any other timeleft read still
      # clamps the countdown and can revive it.
      #
      # @return [Boolean, Object] false when inactive or expired, otherwise
      #   the active flag
      def active?
        return false unless @active

        (self.timeleft > 0) and @active
      end

      # The cast-type predicates below (stackable?, refreshable?, multicastable?)
      # and the duration formulas resolve against the 'self' cast-type unless a
      # :caster or :target naming someone else is supplied. A bare call therefore
      # answers for a self-cast only, which is not the same answer for spells
      # whose target cast-type differs: in the current effect list 14 group buffs
      # (Bravery 211 and Heroism 215 among them) are stackable when self-cast but
      # refreshable when cast on someone else. Pass :caster/:target whenever the
      # spell may have come from another character.
      def stackable?(options = {})
        if options[:caster] and (options[:caster] !~ /^(?:self|#{XMLData.name})$/i)
          if options[:target] and (options[:target].downcase == options[:caster].downcase)
            @duration['self'][:stackable]
          else
            if @duration['target'][:stackable].nil?
              @duration['self'][:stackable]
            else
              @duration['target'][:stackable]
            end
          end
        else
          if options[:target] and (options[:target] !~ /^(?:self|#{XMLData.name})$/i)
            if @duration['target'][:stackable].nil?
              @duration['self'][:stackable]
            else
              @duration['target'][:stackable]
            end
          else
            @duration['self'][:stackable]
          end
        end
      end

      def refreshable?(options = {})
        if options[:caster] and (options[:caster] !~ /^(?:self|#{XMLData.name})$/i)
          if options[:target] and (options[:target].downcase == options[:caster].downcase)
            @duration['self'][:refreshable]
          else
            if @duration['target'][:refreshable].nil?
              @duration['self'][:refreshable]
            else
              @duration['target'][:refreshable]
            end
          end
        else
          if options[:target] and (options[:target] !~ /^(?:self|#{XMLData.name})$/i)
            if @duration['target'][:refreshable].nil?
              @duration['self'][:refreshable]
            else
              @duration['target'][:refreshable]
            end
          else
            @duration['self'][:refreshable]
          end
        end
      end

      def multicastable?(options = {})
        if options[:caster] and (options[:caster] !~ /^(?:self|#{XMLData.name})$/i)
          if options[:target] and (options[:target].downcase == options[:caster].downcase)
            @duration['self'][:multicastable]
          else
            if @duration['target'][:multicastable].nil?
              @duration['self'][:multicastable]
            else
              @duration['target'][:multicastable]
            end
          end
        else
          if options[:target] and (options[:target] !~ /^(?:self|#{XMLData.name})$/i)
            if @duration['target'][:multicastable].nil?
              @duration['self'][:multicastable]
            else
              @duration['target'][:multicastable]
            end
          else
            @duration['self'][:multicastable]
          end
        end
      end

      def known?
        return true if defined?(Lich::Gemstone::SK) && Lich::Gemstone::SK.known?(self)
        if @num.to_s.length == 3
          circle_num = @num.to_s[0..0].to_i
        elsif @num.to_s.length == 4
          circle_num = @num.to_s[0..1].to_i
        else
          return false
        end
        if circle_num == 1
          ranks = [Spells.minorspiritual, XMLData.level].min
        elsif circle_num == 2
          ranks = [Spells.majorspiritual, XMLData.level].min
        elsif circle_num == 3
          ranks = [Spells.cleric, XMLData.level].min
        elsif circle_num == 4
          ranks = [Spells.minorelemental, XMLData.level].min
        elsif circle_num == 5
          ranks = [Spells.majorelemental, XMLData.level].min
        elsif circle_num == 6
          ranks = [Spells.ranger, XMLData.level].min
        elsif circle_num == 7
          ranks = [Spells.sorcerer, XMLData.level].min
        elsif circle_num == 9
          ranks = [Spells.wizard, XMLData.level].min
        elsif circle_num == 10
          ranks = [Spells.bard, XMLData.level].min
        elsif circle_num == 11
          ranks = [Spells.empath, XMLData.level].min
        elsif circle_num == 12
          ranks = [Spells.minormental, XMLData.level].min
        elsif circle_num == 16
          ranks = [Spells.paladin, XMLData.level].min
        elsif circle_num == 17
          if (@num == 1700) and (Stats.prof =~ /^(?:Wizard|Cleric|Empath|Sorcerer|Savant)$/)
            return true
          else
            return false
          end
        elsif (circle_num == 97) and (Society.status == 'Guardians of Sunfist')
          ranks = Society.rank
        elsif (circle_num == 98) and (Society.status == 'Order of Voln')
          ranks = Society.rank
        elsif (circle_num == 99) and (Society.status == 'Council of Light')
          ranks = Society.rank
        elsif (circle_num == 96)
          return false

        #          deprecate CMan from Spell class .known?
        #          See CMan, CMan.known? and CMan.available? methods in CMan class

        else
          return false
        end
        if (@num % 100) <= ranks.to_i
          return true
        else
          return false
        end
      end

      def available?(options = {})
        if self.known?
          if options[:caster] and (options[:caster] !~ /^(?:self|#{XMLData.name})$/i)
            if options[:target] and (options[:target].downcase == options[:caster].downcase)
              true
            else
              @availability == 'all'
            end
          else
            if options[:target] and (options[:target] !~ /^(?:self|#{XMLData.name})$/i)
              @availability == 'all'
            else
              true
            end
          end
        else
          false
        end
      end

      def incant?
        !@no_incant
      end

      def incant=(val)
        @no_incant = !val
      end

      def to_s
        @name.to_s
      end

      def max_duration(options = {})
        if options[:caster] and (options[:caster] !~ /^(?:self|#{XMLData.name})$/i)
          if options[:target] and (options[:target].downcase == options[:caster].downcase)
            @duration['self'][:max_duration]
          else
            @duration['target'][:max_duration] || @duration['self'][:max_duration]
          end
        else
          if options[:target] and (options[:target] !~ /^(?:self|#{XMLData.name})$/i)
            @duration['target'][:max_duration] || @duration['self'][:max_duration]
          else
            @duration['self'][:max_duration]
          end
        end
      end

      def putup(options = {})
        if stackable?(options)
          self.timeleft = [self.timeleft + self.time_per(options), self.max_duration(options)].min
        else
          self.timeleft = [self.time_per(options), self.max_duration(options)].min
        end
        @active = true
      end

      def putdown
        self.timeleft = 0
        @active = false
      end

      def remaining
        self.timeleft.as_time
      end

      def affordable?(options = {})
        # fixme: deal with them dirty bards!
        release_options = options.dup
        release_options[:multicast] = nil
        if (self.stamina_cost(options) > 0) and (Spell[9699].active? or not Char.stamina >= self.stamina_cost(options) or Effects::Debuffs.active?("Overexerted"))
          false
        elsif (self.spirit_cost(options) > 0) and not (Char.spirit >= (self.spirit_cost(options) + 1 + [9912, 9913, 9914, 9916, 9916, 9916].delete_if { |num| !Spell[num].active? }.length))
          false
        elsif (self.mana_cost(options) > 0)
          ## convert Spell[9699].active? to Effects::Debuffs test (if Debuffs is where it shows)
          if (Feat.known?(:mental_acuity) and self.num.between?(1201, 1220)) and (Spell[9699].active? or not Char.stamina >= (self.mana_cost(options) * 2) or Effects::Debuffs.active?("Overexerted"))
            false
          elsif (!(Feat.known?(:mental_acuity) and self.num.between?(1201, 1220))) and !(Char.mana >= self.mana_cost(options))
            false
          else
            true
          end
        else
          true
        end
      end

      def Spell.lock_cast
        script = Script.current
        @@cast_lock.push(script)
        until (@@cast_lock.first == script) or @@cast_lock.empty?
          sleep 0.1
          Script.current # allows this loop to be paused
          @@cast_lock.delete_if { |s| s.paused or not Script.list.include?(s) }
        end
      end

      def Spell.unlock_cast
        @@cast_lock.delete(Script.current)
      end

      def cast(target = nil, results_of_interest = nil, arg_options = nil, force_stance: nil)
        # fixme: find multicast in target and check mana for it
        check_energy = proc {
          if Feat.known?(:mental_acuity)
            unless (self.mana_cost <= 0) or Char.stamina >= (self.mana_cost * 2)
              echo 'cast: not enough stamina there, Monk!'
              sleep 0.1
              return false
            end
          else
            unless (self.mana_cost <= 0) or Char.mana >= self.mana_cost
              echo 'cast: not enough mana'
              sleep 0.1
              return false
            end
          end
          unless (self.spirit_cost <= 0) or Char.spirit >= (self.spirit_cost + 1 + [9912, 9913, 9914, 9916, 9916, 9916].delete_if { |num| !Spell[num].active? }.length)
            echo 'cast: not enough spirit'
            sleep 0.1
            return false
          end
          unless (self.stamina_cost <= 0) or Char.stamina >= self.stamina_cost
            echo 'cast: not enough stamina'
            sleep 0.1
            return false
          end
        }
        script = Script.current
        if @type.nil?
          echo "cast: spell missing type (#{@name})"
          sleep 0.1
          return false
        end
        check_energy.call
        begin
          save_want_downstream = script.want_downstream
          save_want_downstream_xml = script.want_downstream_xml
          script.want_downstream = true
          script.want_downstream_xml = false
          @@cast_lock.push(script)
          until (@@cast_lock.first == script) or @@cast_lock.empty?
            sleep 0.1
            Script.current # allows this loop to be paused
            @@cast_lock.delete_if { |s| s.paused or not Script.list.include?(s) }
          end
          check_energy.call
          if @cast_proc
            waitrt?
            waitcastrt?
            check_energy.call
            begin
              proc { eval(@cast_proc) }.call
            rescue
              echo "cast: error: #{$!}"
              respond $!.backtrace[0..2]
              return false
            end
          else
            if @channel
              cast_cmd = 'channel'
            else
              cast_cmd = 'cast'
            end
            unless (arg_options.nil? || arg_options.empty?)
              if arg_options.split(" ")[0] =~ /incant|channel|evoke|cast/
                cast_cmd = arg_options.split(" ")[0]
                arg_options = arg_options.split(" ").drop(1)
                arg_options = arg_options.join(" ") unless arg_options.empty?
              end
            end

            if (((target.nil? || target.to_s.empty?) && !(@no_incant)) && (cast_cmd == "cast" && arg_options.nil?) || cast_cmd == "incant") && cast_cmd !~ /^(?:channel|evoke)/
              cast_cmd = "incant #{@num}"
            elsif (target.nil? or target.to_s.empty?) and (@type =~ /attack/i) and not [410, 435, 525, 912, 909, 609].include?(@num)
              cast_cmd += ' target'
            elsif target.is_a?(GameObj)
              cast_cmd += " ##{target.id}"
            elsif target.is_a?(Integer)
              cast_cmd += " ##{target}"
            elsif cast_cmd !~ /^incant/
              cast_cmd += " #{target}"
            end

            unless (arg_options.nil? || arg_options.empty?)
              cast_cmd += " #{arg_options}"
            end

            cast_result = nil
            loop {
              waitrt?
              if cast_cmd =~ /^incant/
                if (checkprep != @name) and (checkprep != 'None')
                  dothistimeout 'release', 5, /^You feel the magic of your spell rush away from you\.$|^You don't have a prepared spell to release!$/
                end
              else
                unless checkprep == @name
                  unless checkprep == 'None'
                    dothistimeout 'release', 5, /^You feel the magic of your spell rush away from you\.$|^You don't have a prepared spell to release!$/
                    unless (self.mana_cost <= 0) or Char.mana >= self.mana_cost
                      echo 'cast: not enough mana'
                      sleep 0.1
                      return false
                    end
                    unless (self.spirit_cost <= 0) or Char.spirit >= (self.spirit_cost + 1 + (if checkspell(9912) then 1 else 0 end) + (if checkspell(9913) then 1 else 0 end) + (if checkspell(9914) then 1 else 0 end) + (if checkspell(9916) then 5 else 0 end))
                      echo 'cast: not enough spirit'
                      sleep 0.1
                      return false
                    end
                    unless (self.stamina_cost <= 0) or Char.stamina >= self.stamina_cost
                      echo 'cast: not enough stamina'
                      sleep 0.1
                      return false
                    end
                  end
                  loop {
                    waitrt?
                    waitcastrt?
                    prepare_result = dothistimeout "prepare #{@num}", 8, @@prepare_regex
                    if prepare_result =~ /^Your spell(?:song)? is ready\./
                      break
                    elsif prepare_result == 'You already have a spell readied!  You must RELEASE it if you wish to prepare another!'
                      dothistimeout 'release', 5, /^You feel the magic of your spell rush away from you\.$|^You don't have a prepared spell to release!$/
                      unless (self.mana_cost <= 0) or Char.mana >= self.mana_cost
                        echo 'cast: not enough mana'
                        sleep 0.1
                        return false
                      end
                    elsif prepare_result =~ /^You can't think clearly enough to prepare a spell!$|^You are concentrating too intently .*?to prepare a spell\.$|^You are too injured to make that dextrous of a movement|^The searing pain in your throat makes that impossible|^But you don't have any mana!\.$|^You can't make that dextrous of a move!$|^As you begin to prepare the spell the wind blows small objects at you thwarting your attempt\.$|^You do not know that spell!$|^All you manage to do is cough up some blood\.$|The incantations of countless spells swirl through your mind as a golden light flashes before your eyes\./
                      sleep 0.1
                      return prepare_result
                    elsif prepare_result =~ /^You can't do that with all the ooze pressing in around you!$/
                      return prepare_result
                    end
                  }
                end
              end
              waitcastrt?
              if ((@stance && force_stance != false) || force_stance == true) && Char.stance != 'offensive'
                put 'stance offensive'
                # dothistimeout 'stance offensive', 5, /^You (?:are now in|move into) an? offensive stance|^You are unable to change your stance\.$/
              end
              if results_of_interest.is_a?(Regexp)
                merged_results_regex = Regexp.union(@@results_regex, results_of_interest)
              else
                merged_results_regex = @@results_regex
              end

              if Effects::Spells.active?("Armored Casting")
                merged_results_regex = Regexp.union(/^Roundtime: \d+ sec.$/, merged_results_regex)
              else
                merged_results_regex = Regexp.union(/^\[Spell Hindrance for/, merged_results_regex)
              end
              cast_result = dothistimeout cast_cmd, 5, merged_results_regex
              if cast_result == "You don't seem to be able to move to do that."
                100.times { break if clear.any? { |line| line =~ /^You regain control of your senses!$/ }; sleep 0.1 }
                cast_result = dothistimeout cast_cmd, 5, merged_results_regex
              end
              if cast_cmd =~ /^incant/i && cast_result =~ /^\[Spell preparation time: (\d) seconds?\]$/
                sleep(Regexp.last_match(1).to_i + 0.5)
                cast_result = dothistimeout cast_cmd, 5, merged_results_regex
              end
              if ((@stance && force_stance != false) || force_stance == true)
                restore_stance_after_cast
              end
              if cast_result =~ /^Cast at what\?$|^Be at peace my child, there is no need for spells of war in here\.$|^Provoking a GameMaster is not such a good idea\.$/
                dothistimeout 'release', 5, /^You feel the magic of your spell rush away from you\.$|^You don't have a prepared spell to release!$/
              end
              if cast_result =~ /You can only evoke certain spells\.|You can only channel certain spells for extra power\./
                echo "cast: can't evoke/channel #{@num}"
                cast_cmd = cast_cmd.gsub(/^(?:evoke|channel)/, "cast")
                next
              end
              break unless ((@circle.to_i == 10) && (cast_result =~ /^\[Spell Hindrance for/))
            }
            cast_result
          end
        ensure
          @last_cast = Time.now
          script.want_downstream = save_want_downstream
          script.want_downstream_xml = save_want_downstream_xml
          @@cast_lock.delete(script)
        end
      end

      # After a stance spell is cast, put the character back into the stance
      # they asked for (Spell.after_stance), or the safest one the game allows.
      # Stance.change no-ops when already there and waits out roundtime itself.
      #
      # @return [void]
      def restore_stance_after_cast
        # after_stance can be a blank string when a script captured Char.stance
        # before the first pbarStance update arrived. Treat that as "no
        # preference" rather than letting it raise, which is what the old
        # inline regex check did.
        after = @@after_stance.to_s.strip
        if !after.empty?
          Lich::Gemstone::Stance.change(after)
        elsif Char.stance !~ /^guarded$|^defensive$/
          Lich::Gemstone::Stance.change(Lich::Gemstone::Stance.safest)
        end
      rescue ArgumentError => e
        echo "cast: #{e.message}"
      end
      private :restore_stance_after_cast

      def force_cast(target = nil, arg_options = nil, results_of_interest = nil, force_stance: nil)
        unless arg_options.nil? || arg_options.empty?
          arg_options = "cast #{arg_options}"
        else
          arg_options = "cast"
        end
        cast(target, results_of_interest, arg_options, force_stance: force_stance)
      end

      def force_channel(target = nil, arg_options = nil, results_of_interest = nil, force_stance: nil)
        unless arg_options.nil? || arg_options.empty?
          arg_options = "channel #{arg_options}"
        else
          arg_options = "channel"
        end
        cast(target, results_of_interest, arg_options, force_stance: force_stance)
      end

      def force_evoke(target = nil, arg_options = nil, results_of_interest = nil, force_stance: nil)
        unless arg_options.nil? || arg_options.empty?
          arg_options = "evoke #{arg_options}"
        else
          arg_options = "evoke"
        end
        cast(target, results_of_interest, arg_options, force_stance: force_stance)
      end

      def force_incant(arg_options = nil, results_of_interest = nil, force_stance: nil)
        unless arg_options.nil? || arg_options.empty?
          arg_options = "incant #{arg_options}"
        else
          arg_options = "incant"
        end
        cast(nil, results_of_interest, arg_options, force_stance: force_stance)
      end

      def _bonus
        @bonus.dup
      end

      def _cost
        @cost.dup
      end

      def method_missing(*args)
        if @@bonus_list.include?(args[0].to_s.gsub('_', '-'))
          if @bonus[args[0].to_s.gsub('_', '-')]
            proc { eval(@bonus[args[0].to_s.gsub('_', '-')]) }.call.to_i
          else
            0
          end
        elsif @@bonus_list.include?(args[0].to_s.sub(/_formula$/, '').gsub('_', '-'))
          @bonus[args[0].to_s.sub(/_formula$/, '').gsub('_', '-')].dup
        elsif (args[0].to_s =~ /_cost(?:_formula)?$/) and @@cost_list.include?(args[0].to_s.sub(/_formula$/, '').sub(/_cost$/, ''))
          options = args[1].to_hash
          if options[:caster] and (options[:caster] !~ /^(?:self|#{XMLData.name})$/i)
            if options[:target] and (options[:target].downcase == options[:caster].downcase)
              formula = @cost[args[0].to_s.sub(/_formula$/, '').sub(/_cost$/, '')]['self'].dup
            else
              formula = @cost[args[0].to_s.sub(/_formula$/, '').sub(/_cost$/, '')]['target'].dup || @cost[args[0].to_s.gsub('_', '-')]['self'].dup
            end
            skills = { 'Spells.minorelemental' => "SpellRanks['#{options[:caster]}'].minorelemental.to_i", 'Spells.majorelemental' => "SpellRanks['#{options[:caster]}'].majorelemental.to_i", 'Spells.minorspiritual' => "SpellRanks['#{options[:caster]}'].minorspiritual.to_i", 'Spells.majorspiritual' => "SpellRanks['#{options[:caster]}'].majorspiritual.to_i", 'Spells.wizard' => "SpellRanks['#{options[:caster]}'].wizard.to_i", 'Spells.sorcerer' => "SpellRanks['#{options[:caster]}'].sorcerer.to_i", 'Spells.ranger' => "SpellRanks['#{options[:caster]}'].ranger.to_i", 'Spells.paladin' => "SpellRanks['#{options[:caster]}'].paladin.to_i", 'Spells.empath' => "SpellRanks['#{options[:caster]}'].empath.to_i", 'Spells.cleric' => "SpellRanks['#{options[:caster]}'].cleric.to_i", 'Spells.bard' => "SpellRanks['#{options[:caster]}'].bard.to_i", 'Stats.level' => '100' }
            skills.each_pair { |a, b| formula.gsub!(a, b) }
          else
            if options[:target] and (options[:target] !~ /^(?:self|#{XMLData.name})$/i)
              formula = @cost[args[0].to_s.sub(/_formula$/, '').sub(/_cost$/, '')]['target'].dup || @cost[args[0].to_s.gsub('_', '-')]['self'].dup
            else
              formula = @cost[args[0].to_s.sub(/_formula$/, '').sub(/_cost$/, '')]['self'].dup
            end
          end
          if args[0].to_s =~ /mana/ and Spell[597].active? # Rapid Fire Penalty
            formula = "#{formula}+5"
          end
          if options[:multicast].to_i > 1
            formula = "(#{formula})*#{options[:multicast].to_i}"
          end
          if args[0].to_s =~ /_formula$/
            formula.dup
          else
            if formula
              proc { eval(formula) }.call.to_i
            else
              0
            end
          end
        else
          respond 'missing method: ' + args.inspect.to_s
          raise NoMethodError
        end
      end

      def circle_name
        Spells.get_circle_name(@circle)
      end

      def clear_on_death
        !@persist_on_death
      end

      # for backwards compatiblity
      def duration; self.time_per_formula; end
      def cost; self.mana_cost_formula || '0'; end
      def manaCost; self.mana_cost_formula || '0'; end
      def spiritCost; self.spirit_cost_formula || '0'; end
      def staminaCost; self.stamina_cost_formula || '0'; end
      def boltAS; self.bolt_as_formula; end
      def physicalAS; self.physical_as_formula; end
      def boltDS; self.bolt_ds_formula; end
      def physicalDS; self.physical_ds_formula; end
      def elementalCS; self.elemental_cs_formula; end
      def mentalCS; self.mental_cs_formula; end
      def spiritCS; self.spirit_cs_formula; end
      def sorcererCS; self.sorcerer_cs_formula; end
      def elementalTD; self.elemental_td_formula; end
      def mentalTD; self.mental_td_formula; end
      def spiritTD; self.spirit_td_formula; end
      def sorcererTD; self.sorcerer_td_formula; end
      def castProc; @cast_proc; end
      def stacks; self.stackable? end
      def command; nil; end
      def circlename; self.circle_name; end
      def selfonly; @availability != 'all'; end
    end # class
  end # mod
end # mod
