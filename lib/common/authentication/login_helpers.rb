# frozen_string_literal: true

require_relative '../front-end'

# login_helpers.rb: Core lich file for collection of utilities to extend Lich capabilities.
# Entries added here should always be accessible from Lich::Common::Authentication::LoginHelpers.method namespace.

module Lich
  module Common
    module Authentication
      module LoginHelpers
        # Load up / require gem 'os' for operating system detection work
        Lich::Util.install_gem_requirements({ 'os' => true })

        # Game codes accepted for login and character creation.
        VALID_GAME_CODES = %w[GS3 GST GSF DR DRX DRT DRF].freeze

        # Returns whether a game code is accepted for login and character creation.
        # Callers remain responsible for any input normalization they require.
        #
        # @param game_code [String, nil] game instance code
        # @return [Boolean]
        def self.valid_game_code?(game_code)
          VALID_GAME_CODES.include?(game_code)
        end

        # Instances Simutronics has shut down, by game code. VALID_GAME_CODES
        # leaves them out, so Lich never logs in to one. Saved entries and old
        # command lines can still name one, and this table lets Lich say why it
        # refuses instead of sending the code to the login server.
        RETIRED_GAME_CODES = { 'GSX' => 'GemStone IV Platinum' }.freeze

        # Returns whether a game code names a shut-down instance. Unlike
        # {valid_game_code?} it ignores case, because saved-entry lookup
        # (find_character_by_attributes) matches game codes case-insensitively.
        #
        # @param game_code [String, Symbol, nil] game instance code
        # @return [Boolean]
        def self.retired_game_code?(game_code)
          RETIRED_GAME_CODES.key?(game_code.to_s.upcase)
        end

        # Explains why Lich refuses a retired game code.
        #
        # @param game_code [String] a code for which {retired_game_code?} is true
        # @return [String] e.g. "GemStone IV Platinum (GSX) has been shut down,
        #   so Lich can no longer log in to it."
        # @raise [KeyError] when game_code is not retired
        def self.retired_game_code_message(game_code)
          code = game_code.to_s.upcase
          "#{RETIRED_GAME_CODES.fetch(code)} (#{code}) has been shut down, so Lich can no longer log in to it."
        end

        # Explains why Lich refuses a saved entry on a retired instance, and
        # what to do about it.
        #
        # @param game_code [String] a code for which {retired_game_code?} is true
        # @param character [String, nil] the saved character's name
        # @return [String]
        # @raise [KeyError] when game_code is not retired
        def self.retired_entry_message(game_code, character)
          who = character.to_s.strip.empty? ? 'this character' : character
          "#{retired_game_code_message(game_code)} Remove #{who} from your saved entries."
        end

        # CLI login name that requests the character generator instead of
        # selecting an existing character (e.g. `--login NEW`). This is a
        # user-facing CLI convention; the generator decision is carried to the
        # lower layers as explicit intent, not as a magic character name.
        NEW_CHARACTER_LOGIN = /\Anew\z/i

        # Valid frontend flags accepted by CLI login argument parsing.
        # Note: wizard/stormfront/avalon/saga affect protocol path selection;
        # other values are treated as frontend launch selectors/modifiers.
        VALID_FRONTENDS = %w[avalon stormfront wizard genie frostbite wrayth saga].freeze

        # Valid realms for elogin support
        VALID_REALMS = %w[prime shattered test].freeze

        # Gemstone game flag aliases for CLI shorthand (--gs is alias for --gemstone)
        GEMSTONE_FLAGS = %w[--gemstone --gs].freeze

        # DragonRealms game flag aliases for CLI shorthand (--dr is alias for --dragonrealms)
        DRAGONREALMS_FLAGS = %w[--dragonrealms --dr].freeze

        # Frontend pattern for regex matching
        FRONTEND_PATTERN = /^--(?:frontend=)?(?<fe>avalon|stormfront|wizard|genie|frostbite|wrayth|saga)$/i.freeze
        REGISTERED_FRONTEND_PATTERN = /^--frontend=(?<fe>[a-z0-9][a-z0-9_-]{0,63})$/i.freeze
        INSTANCE_PATTERN = /^--(?<inst>GS.?$|DR.?$)/i.freeze

        # Custom launch pattern for regex matching
        CUSTOM_LAUNCH_PATTERN = /^--custom-launch=(?<cl>.+)$/i.freeze

        # CLI flags that should never be interpreted as game-instance selectors.
        NON_INSTANCE_FLAGS = %w[
          keep-fe-string
          login gui no-gui without-frontend headless reconnect reconnected save
          genie frostbite wrayth saga suks sentinel pipe no-wine no-gtk debug bypass-gemcheck
        ].freeze

        # CLI options (key portion before '=') that are non-instance modifiers.
        NON_INSTANCE_OPTION_KEYS = %w[
          start-scripts custom-launch dark-mode headless
          auth-provider bind-address game-transport host
          home data scripts temp maps logs backup lib
          script-dir data-dir temp-dir map-dir log-dir backup-dir lib-dir active-session-dir
          hosts-dir hosts-file account password character frontend frontend-command
          detachable-client reconnect-delay game wine wine-prefix fe-version frontend-caps
        ].freeze

        # elogin realm to game code mappings
        REALM_TO_GAME_CODE = {
          'prime'     => 'GS3',
          'shattered' => 'GSF',
          'test'      => 'GST'
        }.freeze

        # Game code to human-readable name mappings
        GAME_CODE_TO_NAME = {
          'GS3' => 'GemStone IV',
          'GSF' => 'GemStone IV Shattered',
          'GST' => 'GemStone IV Test',
          'DR'  => 'DragonRealms',
          'DRX' => 'DragonRealms Platinum',
          'DRF' => 'DragonRealms Fallen',
          'DRT' => 'DragonRealms Test'
        }.freeze

        # CLI/WebUI labels use accepted codes and retain their Prime Test wording.
        # GAME_CODE_TO_NAME keeps the shorter Test labels.
        GAME_NAMES = VALID_GAME_CODES.to_h { |code| [code, GAME_CODE_TO_NAME.fetch(code)] }.merge(
          'GST' => 'GemStone IV Prime Test', 'DRT' => 'DragonRealms Prime Test'
        ).freeze

        # Returns the game code for an elogin realm.
        #
        # @param realm [String] realm name, e.g. 'prime'
        # @return [String, nil] game code, or nil for a realm with no live instance
        def self.realm_to_game_code(realm)
          REALM_TO_GAME_CODE[realm]
        end

        # Returns whether a realm name is one elogin can log in to.
        #
        # @param realm [String] realm name
        # @return [Boolean]
        def self.valid_realm?(realm)
          VALID_REALMS.include?(realm)
        end

        # Emits a Lich::Messaging message only when the messaging surface is
        # available in the current runtime or isolated spec context.
        #
        # @param level [String] message level passed to `Lich::Messaging.msg`
        # @param text [String] message body
        # @return [void]
        def self.messaging_msg(level, text)
          return unless defined?(Lich::Messaging)
          return unless Lich::Messaging.respond_to?(:msg)

          Lich::Messaging.msg(level, text)
        end

        # Recursively converts string keys to symbols in nested hash and array structures.
        #
        # This method ensures that YAML data loaded with string keys can be accessed
        # using Ruby symbols, which is the preferred approach for hash keys in Ruby.
        #
        # @param obj [Hash, Array, Object] The object to process
        # @return [Hash, Array, Object] The object with string keys converted to symbols
        #
        def self.symbolize_keys(obj)
          case obj
          when Hash
            obj.each_with_object({}) do |(key, value), result|
              symbol_key = key.respond_to?(:to_sym) ? key.to_sym : key
              result[symbol_key] = symbolize_keys(value)
            end
          when Array
            obj.map { |element| symbolize_keys(element) }
          else
            obj
          end
        end

        # Detects the data format of the provided symbolized structure.
        #
        # @param data [Object] The symbolized data to analyze
        # @return [Symbol] :yaml_accounts, :legacy_array, or :unknown
        def self.data_format(data)
          return :legacy_array if data.is_a?(Array)
          return :yaml_accounts if data.is_a?(Hash) && data.key?(:accounts)
          :unknown
        end

        # Extracts character hashes and their owning account context from any supported data structure.
        #
        # @param data [Object] The symbolized data (YAML or legacy entry format)
        # @return [Array<Array>] An array of [account_name, account_data, character_hash]
        def self.extract_candidate_characters_with_accounts(data)
          case data_format(data)
          when :legacy_array
            data.map { |char| { account_name: nil, account_data: nil, character: char } }
          when :yaml_accounts
            data[:accounts].flat_map do |account_name, account_data|
              (account_data[:characters] || []).map do |character|
                { account_name: account_name, account_data: account_data, character: character }
              end
            end
          else
            Lich::Messaging.msg('info', "[WARN] Unsupported character data structure.")
            Lich.log("info: Unsupported character data structure in saved entries.")
            []
          end
        end

        # Searches for characters across all accounts based on specified criteria.
        #
        # This method filters a symbolized account data structure to return character
        # records that match the provided character name, game code, and frontend.
        # All parameters are optional except for the symbolized data and character name,
        # allowing for flexible search patterns.
        #
        # Matching Rules:
        # - `char_name` must match to include a record.
        # - If `game_code` is provided, it must match exactly OR fall back to a substitute:
        #     - 'GST' falls back to 'GS3'
        #     - 'DRT' falls back to 'DR'
        # - If `custom_launch` is provided, it must match (partial, case-insensitive) and frontend is ignored.
        # - If `frontend` is provided (and custom_launch is not), it must match exactly and custom_launch must be nil.
        #
        # All parameters are optional except `symbolized_data` and character name. If no
        # other parameters are provided, multiple character records may be returned.
        #
        # @param symbolized_data [Object] The symbolized YAML or legacy data structure.
        # @param char_name [String] The character name to match against `:char_name`. If nil, all names are considered.
        # @param game_code [String, Symbol, nil] The desired game instance (`:__unset` by default). Supports fallbacks for 'GST' and 'DRT'.
        # @param frontend [String, Symbol, nil] The frontend to match against `:frontend`. If nil, all frontends are considered.
        # @param custom_launch [String, Symbol, nil] The custom launch filter. If provided, frontend filter is ignored.
        # @return [Array<Hash>] An array of character result hashes matching the provided criteria.
        def self.find_character_by_attributes(symbolized_data, char_name: nil, game_code: :__unset, frontend: :__unset, custom_launch: :__unset)
          candidates = extract_candidate_characters_with_accounts(symbolized_data)

          # Step 1: Try to find exact matches only
          exact_matches = candidates.filter_map do |entry|
            character = entry[:character] || entry # supports flat and nested formats
            account_name = entry[:account_name] rescue nil
            account_data = entry[:account_data] rescue nil

            next unless character[:char_name].casecmp?(char_name)
            next unless game_code == :__unset || character[:game_code].to_s.casecmp?(game_code.to_s)

            # Custom launch filter (if specified, ignore frontend filter)
            if custom_launch != :__unset && !custom_launch.nil?
              next unless character[:custom_launch].to_s.downcase.include?(custom_launch.to_s.downcase)
            elsif frontend != :__unset && !frontend.nil?
              # For standard entries, ensure custom_launch is nil to avoid matching custom entries
              next unless character[:custom_launch].nil? || character[:custom_launch].to_s.empty?
              next unless Frontend.canonical_name(character[:frontend]) == Frontend.canonical_name(frontend)
            end

            build_character_result(account_name, account_data, character)
          end

          messaging_msg('debug', "RETURNING EXACT MATCH COUNT OF #{exact_matches.count} RECORD(S).")
          messaging_msg('debug', "Exact match character = #{exact_matches[0][:char_name]} for instance #{exact_matches[0][:game_code]}.") unless exact_matches.empty?
          Lich.log("info: Returning exact match count of #{exact_matches.count}") if Lich.respond_to?(:log)
          return exact_matches unless exact_matches.empty?

          # Step 2: Fallback match (if needed)
          fallback_code = case game_code.to_s.upcase
                          when 'GST' then 'GS3'
                          when 'DRT' then 'DR'
                          else nil
                          end

          candidates.filter_map do |entry|
            account_name = entry[:account_name]
            account_data = entry[:account_data]
            character    = entry[:character]

            next unless character[:char_name].casecmp?(char_name)

            char_code = character[:game_code].to_s.upcase

            # Fallback logic
            next unless fallback_code && char_code == fallback_code

            # Optional: mark that this was a fallback
            character = character.dup
            character[:_requested_game_code] = game_code

            # Custom launch filter (if specified, ignore frontend filter)
            if custom_launch != :__unset && !custom_launch.nil?
              next unless character[:custom_launch].to_s.downcase.include?(custom_launch.to_s.downcase)
            elsif frontend != :__unset && !frontend.nil?
              # For standard entries, ensure custom_launch is nil to avoid matching custom entries
              next unless character[:custom_launch].nil? || character[:custom_launch].to_s.empty?
              next unless Frontend.canonical_name(character[:frontend]) == Frontend.canonical_name(frontend)
            end

            build_character_result(account_name, account_data, character)
          end
        end

        # Constructs a unified character hash with necessary login metadata.
        #
        # For legacy data (no account context), the character hash is returned as-is.
        # For YAML-sourced data, it extracts username/password and flattens the result.
        #
        # @param account_name [String, nil] The owning account's name (YAML mode)
        # @param account_data [Hash, nil] The owning account's data hash (YAML mode)
        # @param character [Hash] The raw character data hash
        # @return [Hash] A flattened login entry hash suitable for authentication
        def self.build_character_result(account_name, account_data, character)
          return character if account_name.nil? && account_data.nil?

          {
            username: account_name.to_s,
            password: account_data[:password],
            char_name: character[:char_name],
            game_code: character[:_requested_game_code] || character[:game_code],
            game_name: character[:game_name],
            frontend: character[:frontend],
            custom_launch: character[:custom_launch],
            custom_launch_dir: character[:custom_launch_dir],
            is_favorite: character[:is_favorite],
            favorite_order: character[:favorite_order],
            favorite_added: character[:favorite_added],
          }.compact
        end

        # Returns the first character matching the specified criteria, or nil if none found.
        #
        # This convenience method wraps find_character_by_attributes to return only the
        # first match, which is useful when you expect a unique result or only need one
        # character from potentially multiple matches.
        #
        # @param symbolized_data [Hash] The symbolized YAML data structure
        # @param char_name [String, nil] The character name to search for (optional)
        # @param game_code [String, nil] The game code/instance to filter by (optional)
        # @param frontend [String, nil] The frontend type to filter by (optional)
        # @return [Hash, nil] First matching character result hash, or nil if no matches
        def self.find_first_character_by_attributes(symbolized_data, char_name: nil, game_code: nil, frontend: nil)
          matches = find_character_by_attributes(symbolized_data, char_name: char_name, game_code: game_code, frontend: frontend)
          matches.first
        end

        # Finds all characters with the specified name across all accounts and games.
        #
        # @param symbolized_data [Hash] The symbolized YAML data structure
        # @param char_name [String] The character name to search for
        # @return [Array<Hash>] Array of all characters with the specified name
        def self.find_character_by_name(symbolized_data, char_name)
          find_character_by_attributes(symbolized_data, char_name: char_name)
        end

        # Finds all characters with the specified name in the specified game.
        #
        # @param symbolized_data [Hash] The symbolized YAML data structure
        # @param char_name [String] The character name to search for
        # @param game_code [String] The game code/instance to filter by
        # @return [Array<Hash>] Array of characters matching name and game
        def self.find_character_by_name_and_game(symbolized_data, char_name, game_code)
          find_character_by_attributes(symbolized_data, char_name: char_name, game_code: game_code)
        end

        # Finds characters matching name, game code, frontend, and optionally custom_launch.
        #
        # This method provides the most specific search, useful when you need to find
        # a character with exact specifications. When custom_launch is provided, the
        # frontend filter is ignored for matching purposes.
        #
        # @param symbolized_data [Hash] The symbolized YAML data structure
        # @param char_name [String] The character name to search for
        # @param game_code [String] The game code/instance to filter by
        # @param frontend [String] The frontend type to filter by (ignored if custom_launch provided)
        # @param custom_launch [String, nil] The custom launch filter (if provided, frontend is ignored)
        # @return [Array<Hash>] Array of characters matching criteria
        def self.find_character_by_name_game_and_frontend(symbolized_data, char_name, game_code, frontend, custom_launch = :__unset)
          find_character_by_attributes(symbolized_data, char_name: char_name, game_code: game_code, frontend: frontend, custom_launch: custom_launch)
        end

        # Selects the best matching character data hash from an array based on weighted criteria.
        #
        # Rules:
        # - A match on `:char_name` is required for any record to be considered.
        # - If `requested_instance` is not provided, a record on a retired instance
        #   (RETIRED_GAME_CODES) is dropped when a live record remains; this only
        #   chooses among the records the caller passed in (already filtered by
        #   frontend, if one was requested).
        # - If `requested_instance` is provided, a match on `:game_code` is also required.
        # - Among valid matches, `:frontend` improves the match but is not required.
        #
        # Scoring:
        # - Matching `:frontend` = 1 point
        #
        # The highest-scoring matching record is returned. If scores are tied,
        # the first encountered is returned. If no valid instance match, returns nil.
        # The hash with the highest cumulative score is returned. If there is a tie,
        # the first highest-scoring hash encountered is returned.
        #
        # @param char_data_sets [Array<Hash>] An array of character data hashes, each containing keys :char_name, :game_code, and :frontend.
        # @param requested_character [String] The character name to match against `:char_name`.
        # @param requested_instance [String, nil] The game instance to match against if provided `:game_code` or nil.
        # @param requested_fe [String, nil] The frontend to optionally match against `:frontend` or nil.
        # @return [Hash, nil] The best matching character hash, or nil if the input array is nil or empty.
        def self.select_best_fit(char_data_sets:, requested_character:, requested_instance: :__unset, requested_fe: :__unset)
          return nil if char_data_sets.nil? || char_data_sets.empty?
          return nil unless requested_character

          # Filter by required character match
          matching_chars = char_data_sets.select { |char| char[:char_name].casecmp?(requested_character) }
          return nil if matching_chars.empty?

          # Without an instance filter, a saved entry on a shut-down instance
          # loses to any live entry for the same name. When it is the only
          # match it is still returned, so the login refuses it with the reason.
          if requested_instance == :__unset
            live_chars = matching_chars.reject { |char| retired_game_code?(char[:game_code]) }
            matching_chars = live_chars unless live_chars.empty?
          end

          # Filter by game instance if explicitly provided and valid, includes fallback GST -> GS3
          if requested_instance != :__unset
            if requested_instance.nil? || !valid_game_code?(requested_instance)
              Lich.log "error: Probable invalid instance detected. Valid instances: #{VALID_GAME_CODES.join(', ')}" if Lich.respond_to?(:log)
              messaging_msg('error', "Probable invalid instance detected. Valid instances: #{VALID_GAME_CODES.join(', ')}")

              return nil
            end

            matching_chars.select! do |char|
              effective_code = char[:_requested_game_code] || char[:game_code]
              effective_code == requested_instance
            end
            return nil if matching_chars.empty?
          end

          # Rank by frontend if provided
          best_match = matching_chars.first
          highest_score = 0

          matching_chars.each do |char|
            score = 0
            if requested_fe != :__unset &&
               Frontend.canonical_name(char[:frontend]) == Frontend.canonical_name(requested_fe)
              score += 1
            end

            if score > highest_score
              best_match = char
              highest_score = score
            end
          end

          best_match
        end

        # Resolves the game instance from command line arguments
        # @param argv [Array<String>] command line arguments
        # @return [String, Symbol, nil] game instance code, :__unset when no instance
        #   selector is present, or nil for probable invalid instance intent.
        #
        # Supports shorthand aliases:
        #   --gs  -> equivalent to --gemstone
        #   --dr  -> equivalent to --dragonrealms
        def self.resolve_instance(argv)
          requested, instance_flags_seen = requested_instance(argv)

          return requested if valid_game_code?(requested)
          return :__unset unless instance_flags_seen
          nil
        end

        # Builds the error the CLI prints when {resolve_instance} returns nil.
        # A request for a shut-down instance (`--gemstone --platinum`, or a
        # direct `--GSX`) is told so; anything else gets the list of codes.
        #
        # @param argv [Array<String>] command line arguments
        # @return [String] error message, without the "error: " prefix
        def self.invalid_instance_message(argv)
          valid_codes = "Valid game codes: #{VALID_GAME_CODES.join(', ')}"
          requested, = requested_instance(argv)
          return "Invalid game code. #{valid_codes}" unless retired_game_code?(requested)

          platinum_hint = if !(gemstone_flag?(argv) && argv.include?('--platinum'))
                            ''
                          elsif dragonrealms_flag?(argv)
                            ' Drop --gemstone to select DragonRealms Platinum.'
                          else
                            ' --platinum selects DragonRealms Platinum (--dragonrealms --platinum).'
                          end
          "#{retired_game_code_message(requested)}#{platinum_hint} #{valid_codes}"
        end

        # Reads the instance argv asks for, before validation.
        #
        # @param argv [Array<String>] command line arguments
        # @return [Array(String, Boolean)] the requested code (nil when none,
        #   possibly a retired code) and whether any instance selector was present
        # @api private
        def self.requested_instance(argv)
          instance_flags_seen = false
          resolved_instance = nil

          # Check for --gemstone (or --gs alias) with variants
          if gemstone_flag?(argv)
            instance_flags_seen = true
            resolved_instance ||= 'GST' if argv.include?('--test')
            # GemStone Platinum is retired. Resolving it to GSX, which
            # VALID_GAME_CODES leaves out, refuses the request instead of
            # letting it fall through to Shattered or Prime.
            resolved_instance ||= 'GSX' if argv.include?('--platinum')
            resolved_instance ||= 'GSF' if argv.include?('--shattered')
            resolved_instance ||= 'GS3' # default gemstone
          end

          # Check for --dragonrealms (or --dr alias) with variants
          if dragonrealms_flag?(argv)
            instance_flags_seen = true
            resolved_instance ||= 'DRT' if argv.include?('--test')
            resolved_instance ||= 'DRX' if argv.include?('--platinum')
            resolved_instance ||= 'DRF' if argv.include?('--fallen')
            resolved_instance ||= 'DR' # default dragonrealms
          end

          # Check for standalone --shattered
          if argv.include?('--shattered')
            instance_flags_seen = true
            resolved_instance ||= 'GSF'
          end
          if argv.include?('--fallen')
            instance_flags_seen = true
            resolved_instance ||= 'DRF'
          end

          # Check for direct instance codes (GS3, GST, GSF, DR, etc.).
          # Non-instance flags are ignored so CLI modifiers do not force invalid-instance
          # handling when the user did not request an explicit instance.
          # A retired code (--GSX) is remembered for the error message only; a
          # valid code later in argv still wins, as for any unknown flag.
          if resolved_instance.nil?
            retired_instance = nil
            argv.each do |arg|
              next unless arg.start_with?('--')
              flag = arg.sub('--', '').downcase
              if valid_game_code?(flag.upcase)
                instance_flags_seen = true
                resolved_instance = flag.upcase
                break
              elsif non_instance_option_flag?(flag)
                next
              else
                instance_flags_seen = true # set to true so that we fall through to returning nil
                retired_instance ||= flag.upcase if retired_game_code?(flag.upcase)
              end
            end
            resolved_instance ||= retired_instance
          end

          [resolved_instance, instance_flags_seen]
        end

        # Determines whether a CLI flag should be ignored by instance resolution.
        #
        # @param flag [String] argument content without leading "--"
        # @return [Boolean]
        def self.non_instance_option_flag?(flag)
          return true if VALID_FRONTENDS.include?(flag)
          return true if NON_INSTANCE_FLAGS.include?(flag)

          option_key = flag.split('=', 2).first
          NON_INSTANCE_OPTION_KEYS.include?(option_key)
        end

        # Checks if any Gemstone game flag (including aliases) is present in argv
        #
        # @param argv [Array<String>] command line arguments
        # @return [Boolean] true if --gemstone or --gs is present
        def self.gemstone_flag?(argv)
          GEMSTONE_FLAGS.any? { |flag| argv.include?(flag) }
        end

        # Checks if any DragonRealms game flag (including aliases) is present in argv
        #
        # @param argv [Array<String>] command line arguments
        # @return [Boolean] true if --dragonrealms or --dr is present
        def self.dragonrealms_flag?(argv)
          DRAGONREALMS_FLAGS.any? { |flag| argv.include?(flag) }
        end

        # Parses Lich CLI args to determine game instance, frontend, and custom launch filter.
        #
        # Returns [instance, frontend, custom_launch] (all may be nil or :__unset).
        # Invalid game codes resolve to nil through the canonical game-code validator.
        #
        # Examples:
        #   --gemstone --shattered       -> ['GSF', :__unset, :__unset]
        #   --dragonrealms --fallen      -> ['DRF', :__unset, :__unset]
        #   --GST --wizard               -> ['GST', 'wizard', :__unset]
        #   --GS3 --custom-launch=warlock -> ['GS3', :__unset, 'warlock']
        #
        # @param argv [Array<String>] e.g. ARGV
        # @return [Array(String, String, String)] [game_code, frontend, custom_launch]
        def self.resolve_login_args(argv)
          frontend = resolve_frontend_arg(argv)
          custom_launch = :__unset
          instance = resolve_instance(argv)

          argv.each do |arg|
            if (match = arg.match(CUSTOM_LAUNCH_PATTERN))
              custom_launch = match[:cl]
            end
          end

          messaging_msg('debug', "Login arguments from CLI login -> #{argv.inspect}")
          Lich.log "debug: Login arguments from CLI login -> #{argv.inspect}" if Lich.respond_to?(:log)
          unless instance.nil?
            messaging_msg('debug', "Resolved instance: #{instance.inspect}, frontend: #{frontend.inspect}, custom_launch: #{custom_launch.inspect}")
            Lich.log "debug: Resolved instance: #{instance.inspect}, frontend: #{frontend.inspect}, custom_launch: #{custom_launch.inspect}" if Lich.respond_to?(:log)
          end

          [instance, frontend, custom_launch]
        end

        # Resolves the final recognized frontend selector from CLI arguments.
        # Legacy shorthand flags and registry-backed long-form identifiers share
        # this path so login matching and detachable runtime identity agree.
        #
        # @param argv [Array<String>] command line arguments
        # @return [String, Symbol] canonical frontend id, or :__unset
        def self.resolve_frontend_arg(argv)
          frontend = :__unset
          argv.each do |arg|
            if (match = arg.match(FRONTEND_PATTERN))
              frontend = Frontend.canonical_name(match[:fe])
            elsif (match = arg.match(REGISTERED_FRONTEND_PATTERN))
              candidate = Frontend.canonical_name(match[:fe])
              frontend = candidate if Frontend.registered_frontends.include?(candidate)
            end
          end
          frontend
        end

        # Resolves which frontend should be used when matching a saved entry for
        # CLI login.
        #
        # Headless CLI launches still carry an intended frontend for downstream
        # runtime behavior, but saved-entry matching should not reject an entry
        # solely because `--without-frontend` was passed.
        #
        # @param requested_frontend [String, Symbol] frontend parsed from CLI args
        # @param argv [Array<String>] command line arguments
        # @return [String, Symbol] frontend for saved-entry lookup, or :__unset
        #   when headless mode should ignore frontend during matching
        def self.resolve_lookup_frontend(requested_frontend, argv)
          return :__unset if argv.include?('--without-frontend')

          requested_frontend
        end

        # Resolves the frontend identity for a headless (`--without-frontend`)
        # launch.
        #
        # Lich spawns no frontend here, but a detachable client still attaches
        # and renders the stream, so the identity has to name whatever is
        # reading it: `respond` uses the frontend's registered capabilities to
        # decide whether to XML-escape script output and wrap it in mono
        # brackets. A Genie client left as 'unknown' receives unescaped output,
        # so any script text containing angle brackets is swallowed by Genie's
        # XML parser as if it were a tag.
        #
        # @param argv [Array<String>] command line arguments
        # @param detachable_client [Boolean] whether a detachable client port is configured
        # @return [String] frontend identity for Frontend.client
        def self.resolve_headless_frontend(argv, detachable_client: false)
          requested_frontend = resolve_frontend_arg(argv)
          return 'saga' if requested_frontend == 'saga'
          return 'unknown' unless detachable_client
          return requested_frontend unless requested_frontend == :__unset

          'profanity'
        end

        # Resolves the frontend identity for a `--pipe -g HOST:PORT` launch.
        #
        # Whatever reads stdout is the client, so an explicit frontend flag
        # names it and `respond` escapes and wraps script output the way that
        # frontend expects. With no flag the identity stays 'unknown', which
        # keeps the stream untouched for consumers that are not frontends
        # (the benchmark harness).
        #
        # @param argv [Array<String>] command line arguments
        # @return [String] frontend identity for Frontend.client
        def self.resolve_pipe_frontend(argv)
          requested_frontend = resolve_frontend_arg(argv)
          return 'unknown' if requested_frontend == :__unset

          requested_frontend
        end

        # Formats the game instance launch flag for a spawned Lich session.
        #
        # Always emits the generalized `--GAMECODE` form that
        # {resolve_instance} parses. Every Lich that ships this method
        # (5.13.0-beta.3 and later) accepts that form. A non-blank code is
        # upcased and passed through unvalidated; the child Lich reports an
        # invalid instance itself.
        #
        # @param game_code [String, Symbol, nil] the game instance code (e.g., 'GS3', 'GST', 'DRX')
        # @return [String, nil] the upcased launch flag (e.g., '--GS3', '--GST'), or nil when game_code is blank
        def self.format_launch_flag(game_code)
          return nil if game_code.to_s.strip.empty?

          "--#{game_code.to_s.upcase}"
        end
      end
    end
  end
end
