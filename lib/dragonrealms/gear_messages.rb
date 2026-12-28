# frozen_string_literal: true

require_relative '../common/user_defs'

module Lich
  module DragonRealms
    # The wear and remove replies a player lists for their own items in the
    # +gear:+ section of their settings, as success patterns for those verbs.
    #
    # When the game answers WEAR or REMOVE for an item in words Lich does not
    # know yet, Lich waits out the bput timeout and reports failure. A player
    # who lists the reply on the item's gear entry fixes that for themselves:
    #
    #   gear:
    #   - :adjective: spidersilk
    #     :name: sling
    #     :is_worn: true
    #     :remove_text: You yank your sling off your belt
    #
    # Each text is matched as written (regex characters are literal), at the
    # start of a line, ignoring case, with any run of spaces matching any run
    # of whitespace, and after any leading XML tags the game puts on the line.
    # {Lich::DragonRealms::DRCI.item_bput} tries the patterns after every
    # built-in pattern of the call, for every WEAR or REMOVE, not only the
    # listed item's: a text that does not name its item is reported, because
    # a short or generic one could match another command's reply.
    #
    # Entries are validated before use. A value that is not text is reported
    # and skipped, without disabling the item's other texts (the
    # {Lich::Common::UserDefs} rules). The patterns are built once per verb,
    # on first use, and rebuilt after the player edits their settings: the
    # next time any script reads the settings (most do when they start,
    # weararmor included) sees the change, as it does for every other
    # setting. {reset!} (called at login) also rebuilds them.
    #
    # @see Lich::DragonRealms::DRCI.item_bput
    # @see Lich::Common::UserDefs
    module GearMessages
      extend Lich::Common::UserDefs

      # Prefix on every player-facing message.
      MESSAGE_PREFIX = '[GearMessages]'

      # Verb => the gear-entry key that holds the item's replies to it.
      FIELDS = { 'remove' => :remove_text, 'wear' => :wear_text }.freeze

      # Verbs that have player patterns.
      VERBS = FIELDS.keys.freeze

      # Leading XML tags the game may put before a reply on the same line.
      # Matches the aim-timer prefix the game puts on some lines, e.g.
      # +<dialogData id='AimTimerDialog'><timer ... /> </dialogData>+.
      LEADING_TAGS = '(?:\s*<[^>]*>)*\s*'

      class << self
        # The success patterns for +verb+ built from the player's gear
        # entries, memoized until the settings change or {reset!}.
        #
        # @param verb [String] one of {VERBS}
        # @return [Array<Regexp>] the patterns (possibly empty)
        # @raise [ArgumentError] if +verb+ is not in {VERBS}
        # @example
        #   GearMessages.patterns('remove') #=> [/^(?:\s*<[^>]*>)*\s*You\s+yank\s+your....*/i]
        def patterns(verb)
          field = FIELDS.fetch(verb.to_s) { raise ArgumentError, "unsupported verb #{verb.inspect}" }

          memoize(field) { build(field) }
        end

        # The pattern for one reply: +text+ as written, at the start of a line
        # or after leading XML tags, ignoring case, with each run of spaces
        # matching any run of whitespace, and then the rest of the line. bput
        # returns only the text its pattern matched, so ending in +.*+ makes it
        # return the whole line when a reply wins; see
        # {Lich::DragonRealms::DRCI.player_match?}.
        #
        # @param text [String] a reply as the game prints it
        # @return [Regexp]
        # @example
        #   GearMessages.reply_pattern('You yank your sling').match?('You yank  your sling off') #=> true
        def reply_pattern(text)
          words = text.split(/\s+/).reject(&:empty?).map { |word| Regexp.escape(word) }
          Regexp.new("^#{LEADING_TAGS}#{words.join('\s+')}.*", Regexp::IGNORECASE)
        end

        private

        # The memo follows the player's settings files.
        #
        # @return [Integer, nil]
        # @see Lich::Common::UserDefs#memo_stamp
        def memo_stamp
          settings_generation
        end

        # @param field [Symbol] a {FIELDS} value
        # @return [Array<Regexp>] the valid texts' patterns, deduplicated
        def build(field)
          gear_entries.each_with_index.flat_map { |entry, index| entry_texts(entry, index, field) }
                      .uniq
                      .map { |text| reply_pattern(text) }
        end

        # The player's +gear:+ list, or an empty list when settings are not
        # available (no dr-scripts, early boot, a raising accessor) or the
        # value is not a list.
        #
        # @return [Array]
        def gear_entries
          return [] unless defined?(get_settings)

          settings = get_settings
          gear = settings && settings[:gear]
          gear.is_a?(Array) ? gear : []
        rescue StandardError
          []
        end

        # The valid texts under +field+ of one gear entry, reporting each
        # invalid one and each that does not name the entry's item.
        #
        # @param entry [Object] one +gear:+ entry
        # @param index [Integer] its position, for messages
        # @param field [Symbol] {FIELDS} value
        # @return [Array<String>]
        def entry_texts(entry, index, field)
          return [] unless entry.is_a?(Hash)

          raw = fetch(entry, field)
          return [] if raw.nil?

          label = "gear[#{index}] (#{item_label(entry)}) #{field}"
          texts = raw.is_a?(Array) ? raw : [raw]
          texts.each_with_index.filter_map do |text, position|
            where = raw.is_a?(Array) ? "#{label}[#{position}]" : label
            valid_text(text, where, fetch(entry, :name))
          end
        end

        # @return [String, nil] the stripped text, or nil if it was rejected
        def valid_text(text, where, noun)
          unless text.is_a?(String) && !text.strip.empty?
            report("#{where} skipped -- expected the reply text, got #{text.inspect}. It will not be used.")
            return nil
          end

          text = text.strip
          warn_unnamed(text, where, noun)
          unless text.ascii_only?
            report("#{where} warning -- contains non-ASCII characters (#{text.inspect}); game text is ASCII, so this may be a typo. It will still be used.")
          end
          text
        end

        # Warns when +text+ does not contain the item's noun as a word.
        #
        # @return [void]
        def warn_unnamed(text, where, noun)
          return if noun.nil? || noun.to_s.strip.empty?
          return if text.match?(/\b#{Regexp.escape(noun.to_s.strip)}\b/i)

          report("#{where} warning -- #{text.inspect} does not mention #{noun.to_s.strip.inspect}. " \
                 'It is checked on every reply to that verb, not only this item\'s, so use the exact reply. It will still be used.')
        end

        # A gear entry's value for +key+, whether its keys are Symbols or
        # Strings.
        def fetch(entry, key)
          entry.key?(key) ? entry[key] : entry[key.to_s]
        end

        # "adjective noun" for messages.
        def item_label(entry)
          [fetch(entry, :adjective), fetch(entry, :name)].compact.join(' ')
        end
      end
    end
  end
end
