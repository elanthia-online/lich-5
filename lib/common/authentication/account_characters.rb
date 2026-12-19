# frozen_string_literal: true

require 'yaml'
require_relative 'entry_store'
require_relative '../gui/account_manager'

module Lich
  module Common
    module Authentication
      # Account-level character rules shared by the CLI and the launcher: the
      # default frontend and game for an account, and how a server character list
      # becomes characters to add and characters to prune.
      #
      # Nothing here prints, prompts, authenticates or writes entry.yaml. Callers
      # fetch the server list, choose a frontend, and persist the result through
      # their own storage path; failures raise {Error} with a reason and an
      # authored, secret-free message.
      module AccountCharacters
        # Frontend used when an account has no characters to take one from.
        DEFAULT_FRONTEND = 'stormfront'

        # A refresh that cannot go ahead. The message is authored and secret-free.
        class Error < StandardError
          # @return [Symbol] :auth_failed, :no_characters_on_instances or :conversion_empty
          attr_reader :reason

          # @param reason [Symbol] machine-readable failure reason
          # @param message [String] authored, secret-free description
          def initialize(reason, message)
            @reason = reason
            super(message)
          end
        end

        # The server's characters after the game-code filter, with the instances a
        # prune may clear and those it must skip.
        #
        # @!attribute [r] characters
        #   @return [Array<Hash>] server character hashes (symbol keys), filtered to game_codes
        # @!attribute [r] prune_codes
        #   @return [Array<String>] instances whose unlisted stored characters may be removed
        # @!attribute [r] skipped_codes
        #   @return [Array<String>] instances not pruned because their list came back incomplete
        # @!attribute [r] game_codes
        #   @return [Array<String>, nil] the game-code filter, or nil for every instance
        Selection = Data.define(:characters, :prune_codes, :skipped_codes, :game_codes)

        # What a refresh changes for one account.
        #
        # @!attribute [r] new_characters
        #   @return [Array<Hash>] server characters not yet stored, ready for storage (symbol keys)
        # @!attribute [r] unlisted
        #   @return [Array<Array(String, String)>] [char_name, game_code] pairs to prune
        # @!attribute [r] found
        #   @return [Integer] characters the server listed after conversion
        Changes = Data.define(:new_characters, :unlisted, :found)

        # The value most of the given values share, ignoring nil and empty ones.
        # A tie goes to the value seen first.
        #
        # @param values [Enumerable<String, nil>] one value per stored character
        # @return [String, nil] the most common value, or nil when there is none
        def self.most_common(values)
          counts = Hash.new(0)
          values.each { |value| counts[value] += 1 unless value.nil? || value.to_s.empty? }
          counts.max_by { |_value, count| count }&.first
        end

        # The frontend most of one account's stored characters use. Scoped to one
        # account so another account's preference never leaks in.
        #
        # @param yaml_file [String] path to entry.yaml
        # @param account [String] account name as stored (upcased)
        # @return [String, nil] predominant frontend, or nil when the account has none
        def self.predominant_frontend(yaml_file, account)
          most_common(stored_characters(yaml_file, account).map { |char| char['frontend'] })
        end

        # The game code most of one account's stored characters use.
        #
        # @param yaml_file [String] path to entry.yaml
        # @param account [String] account name as stored (upcased)
        # @return [String, nil] predominant game code, or nil when the account has none
        def self.predominant_game_code(yaml_file, account)
          most_common(stored_characters(yaml_file, account).map { |char| char['game_code'] })
        end

        # The frontend to use for an account when none was requested.
        #
        # @param data_dir [String] directory containing entry.yaml
        # @param account [String] account name as stored (upcased)
        # @return [String] the account's predominant frontend, or {DEFAULT_FRONTEND}
        def self.default_frontend(data_dir, account)
          predominant_frontend(EntryStore.yaml_file_path(data_dir), account) || DEFAULT_FRONTEND
        end

        # Validates a legacy authentication result and narrows it to game_codes.
        #
        # An instance with no characters adds no entries, so the instances a prune
        # may clear come from what the server enumerated, not from the characters
        # returned: a prune can go ahead on an instance whose list is now empty.
        #
        # @param auth_data [Object] result of a legacy (character-list) authentication
        # @param game_codes [Array<String>, nil] only consider these instances; nil for all
        # @param prune [Boolean] whether stored characters the server no longer lists are removed
        # @return [Selection] filtered characters and prune scope
        # @raise [Error] :auth_failed when there is nothing to add or prune;
        #   :no_characters_on_instances when game_codes filters every character out
        def self.select(auth_data, game_codes: nil, prune: false)
          prune_codes = prune ? prunable_game_codes(auth_data, game_codes) : []
          skipped_codes = prune ? incomplete_prune_codes(auth_data, game_codes) : []

          unless auth_data.is_a?(Array) && (!auth_data.empty? || !prune_codes.empty?)
            raise Error.new(:auth_failed, 'Authentication failed or no characters found')
          end

          characters = auth_data.to_a
          if game_codes
            characters = characters.select { |char| char.is_a?(Hash) && game_codes.include?(char[:game_code]) }
            if characters.empty? && prune_codes.empty?
              raise Error.new(:no_characters_on_instances, "No characters found on #{game_codes.join(', ')}")
            end
          end

          Selection.new(characters: characters, prune_codes: prune_codes, skipped_codes: skipped_codes, game_codes: game_codes)
        end

        # Works out which server characters to add and which stored ones to prune.
        #
        # A stored character is the user's own record (its frontend, custom launch
        # and favorite flag), so a refresh only appends characters it has not seen
        # and never restates a stored one. Unlisted means what the server returned,
        # not what conversion kept, so a conversion that drops entries can't turn
        # them into removals.
        #
        # @param selection [Selection] result of {select}
        # @param stored [Array<Hash>, nil] the account's entry.yaml characters (string keys)
        # @param frontend [String, nil] frontend for new characters; nil uses {DEFAULT_FRONTEND}
        # @return [Changes] characters to add and to prune
        # @raise [Error] :conversion_empty when the server listed characters but none converted
        def self.changes(selection, stored, frontend)
          character_list = Lich::Common::GUI::AccountManager.convert_auth_data_to_characters(
            selection.characters, frontend.to_s.empty? ? DEFAULT_FRONTEND : frontend
          )
          # On the production path (EAccess.auth's legacy branch) every entry carries
          # char_name/game_name/game_code, so this guards a later change to the
          # conversion filter from reporting "0 found" as success, or, with prune,
          # removing every stored character because none were converted.
          if character_list.empty? && !selection.characters.empty?
            raise Error.new(:conversion_empty, 'No valid characters found after conversion')
          end

          unlisted = if selection.prune_codes.empty?
                       []
                     else
                       unlisted_characters(stored, selection.characters.grep(Hash), selection.prune_codes)
                     end
          Changes.new(new_characters: reject_stored_characters(character_list, stored), unlisted: unlisted,
                      found: character_list.length)
        end

        # @api private
        # The instances whose stored characters a prune may remove: those the legacy
        # enumeration listed, narrowed to game_codes when given. A result without
        # that list (anything but an EAccess::LegacyCharacterList) prunes nothing.
        #
        # @param auth_data [Object] the legacy authentication result
        # @param game_codes [Array<String>, nil] the game-code filter, if any
        # @return [Array<String>] game codes that may be pruned
        def self.prunable_game_codes(auth_data, game_codes)
          return [] unless auth_data.respond_to?(:enumerated_game_codes)

          listed = auth_data.enumerated_game_codes
          game_codes ? listed & game_codes : listed.dup
        end

        # @api private
        # The instances a prune skips because their character list came back
        # incomplete (see EAccess.character_count_matches?), narrowed to game_codes
        # when given.
        #
        # @param auth_data [Object] the legacy authentication result
        # @param game_codes [Array<String>, nil] the game-code filter, if any
        # @return [Array<String>] game codes read in part
        def self.incomplete_prune_codes(auth_data, game_codes)
          return [] unless auth_data.respond_to?(:incomplete_game_codes)

          incomplete = auth_data.incomplete_game_codes
          game_codes ? incomplete & game_codes : incomplete.dup
        end

        # @api private
        # The stored characters a prune removes: those on a prunable instance that the
        # server's list no longer includes. Identity is char_name + game_code, as in
        # {reject_stored_characters}, so each character appears once however many
        # records (frontends, custom launches) it has.
        #
        # A stored name is kept when a name listed on the same instance is a strict,
        # case-insensitive prefix of it. A C reply cut inside its last name still
        # has as many pairs as its header says (see EAccess.character_count_matches?),
        # so "Idavoll" cut to "Ida" would otherwise read as Idavoll gone. The cost
        # is that a real "Ida" keeps a moved "Idavoll" from being pruned.
        #
        # @param stored [Array<Hash>, nil] the account's entry.yaml characters (string keys)
        # @param fetched [Array<Hash>] the character hashes the server returned (symbol keys)
        # @param game_codes [Array<String>] instances that may be pruned
        # @return [Array<Array(String, String)>] [char_name, game_code] pairs to remove
        def self.unlisted_characters(stored, fetched, game_codes)
          listed = fetched.map { |char| [EntryStore.normalize_character_name(char[:char_name]), char[:game_code]] }

          (stored || []).filter_map { |char|
            next unless game_codes.include?(char['game_code'])

            key = [EntryStore.normalize_character_name(char['char_name']), char['game_code']]
            next if listed.include?(key)
            next if listed.any? { |name, code| code == key[1] && name.size < key[0].size && key[0].downcase.start_with?(name.downcase) }

            key
          }.uniq
        end

        # @api private
        # Drops any freshly-fetched character already represented in the account's
        # stored records, so a refresh only ever appends genuinely new characters.
        #
        # Identity here is char_name + game_code, deliberately coarser than the
        # char_name + game_code + frontend + custom_launch that add_or_update_account
        # uses. A single character legitimately has several stored records (one per
        # frontend or custom launch config the user set up), and any of them is
        # enough to consider it known.
        #
        # @param fetched [Array<Hash>] characters built from the auth response (symbol keys)
        # @param stored [Array<Hash>, nil] the account's entry.yaml characters (string keys)
        # @return [Array<Hash>] the subset of fetched not already present in stored
        def self.reject_stored_characters(fetched, stored)
          known = (stored || []).map { |char| [EntryStore.normalize_character_name(char['char_name']), char['game_code']] }

          fetched.reject { |char| known.include?([EntryStore.normalize_character_name(char[:char_name]), char[:game_code]]) }
        end

        # @api private
        # One account's stored characters, read fresh from entry.yaml.
        #
        # @param yaml_file [String] path to entry.yaml
        # @param account [String] account name as stored (upcased)
        # @return [Array<Hash>] stored characters (string keys); empty when absent
        def self.stored_characters(yaml_file, account)
          return [] unless File.exist?(yaml_file)

          yaml_data = YAML.safe_load_file(yaml_file, permitted_classes: [Symbol])
          characters = yaml_data.is_a?(Hash) && yaml_data.dig('accounts', account, 'characters')
          characters.is_a?(Array) ? characters.grep(Hash) : []
        end
      end
    end
  end
end
