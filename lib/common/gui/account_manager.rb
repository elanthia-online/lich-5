# frozen_string_literal: true

require_relative '../frontend'

module Lich
  module Common
    module GUI
      # Manages account-related operations for the Lich GUI login system
      # Provides functionality for adding, removing, and modifying accounts and characters
      module AccountManager
        # Adds or updates an account with password and optional characters
        # Normalizes account and character names for consistent storage
        # When updating existing accounts, merges characters to preserve existing metadata (favorites, etc.)
        #
        # @param data_dir [String] Directory containing entry data
        # @param username [String] Account username (will be normalized to UPCASE)
        # @param password [String] Account password
        # @param characters [Array<Hash>] Optional array of character data hashes (will be normalized to Title case)
        #   Character hash format: { char_name:, game_code:, game_name:, frontend:, custom_launch:, custom_launch_dir: }
        # @return [Boolean] True if operation was successful
        #
        # @note For existing accounts:
        #   - Password is always updated
        #   - Characters are merged (existing preserved, new ones added if not duplicates)
        #   - Existing character metadata (favorites, custom settings) is preserved
        #   - Duplicate detection uses normalized char_name + game_code + frontend + custom_launch
        # @note For new accounts:
        #   - Account created with normalized username (UPCASE)
        #   - Characters added with normalized names (Title case)
        def self.add_or_update_account(data_dir, username, password, characters = [])
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          # Normalize username to UPCASE for consistent storage
          normalized_username = username.to_s.upcase

          # Load existing data or create new structure
          yaml_data = if File.exist?(yaml_file)
                        begin
                          YAML.load_file(yaml_file)
                        rescue StandardError => e
                          Lich.log "error: Error loading YAML entry file: #{e.message}"
                          return false
                        end
                      else
                        { 'accounts' => {} }
                      end

          # Initialize accounts hash if not present
          yaml_data['accounts'] ||= {}

          # Determine encryption mode and get master password if needed
          encryption_mode = yaml_data['encryption_mode'] || 'plaintext'
          master_password = nil
          if encryption_mode.to_sym == :enhanced
            master_password = Lich::Common::GUI::MasterPasswordManager.retrieve_master_password
            if master_password.nil?
              Lich.log "error: Enhanced mode enabled but master password not found in Keychain"
              raise StandardError, "Master password required for enhanced mode encryption"
            end
          end

          # Encrypt the password based on encryption mode
          encrypted_password = Lich::Common::Authentication::EntryStore.encrypt_password(
            password,
            mode: encryption_mode,
            account_name: normalized_username,
            master_password: master_password
          )

          return false if encrypted_password.nil?

          # Normalize character data if provided
          normalized_characters = characters.map do |char|
            {
              'char_name'         => Lich::Common::Authentication::EntryStore.normalize_character_name(char[:char_name]),
              'game_code'         => char[:game_code],
              'game_name'         => char[:game_name],
              'frontend'          => char[:frontend],
              'custom_launch'     => char[:custom_launch],
              'custom_launch_dir' => char[:custom_launch_dir]
            }
          end

          # Add or update account using normalized username
          if yaml_data['accounts'][normalized_username]
            # Update existing account password with encrypted value
            yaml_data['accounts'][normalized_username]['password'] = encrypted_password

            # Merge characters: preserve existing characters and their metadata (like favorites)
            # while adding any new characters from the provided list
            if !characters.empty?
              existing_characters = yaml_data['accounts'][normalized_username]['characters'] || []

              # Add new characters that don't already exist
              characters.each do |new_char|
                normalized_new_char_name = Lich::Common::Authentication::EntryStore.normalize_character_name(new_char[:char_name])

                # Check if character already exists (by char_name, game_code, frontend, custom_launch)
                # Including custom_launch allows multiple entries for same character with different launch configurations
                # Stored names are normalized too: older writes used a different form
                existing_char = existing_characters.find do |existing|
                  Lich::Common::Authentication::EntryStore.normalize_character_name(existing['char_name']) == normalized_new_char_name &&
                    existing['game_code'] == new_char[:game_code] &&
                    existing['frontend'] == new_char[:frontend] &&
                    existing['custom_launch'] == new_char[:custom_launch]
                end

                # Only add if character doesn't already exist
                unless existing_char
                  existing_characters << {
                    'char_name'         => normalized_new_char_name,
                    'game_code'         => new_char[:game_code],
                    'game_name'         => new_char[:game_name],
                    'frontend'          => new_char[:frontend],
                    'custom_launch'     => new_char[:custom_launch],
                    'custom_launch_dir' => new_char[:custom_launch_dir]
                  }
                end
              end

              yaml_data['accounts'][normalized_username]['characters'] = existing_characters
            end
          else
            # Create new account with normalized data and encrypted password
            yaml_data['accounts'][normalized_username] = {
              'password'   => encrypted_password,
              'characters' => normalized_characters
            }
          end

          # Save updated data with verification
          write_yaml_with_headers(yaml_file, yaml_data)
        end

        # Removes an account and all associated characters
        # Uses normalized account name for consistent lookup
        #
        # @param data_dir [String] Directory containing entry data
        # @param username [String] Account username to remove
        # @return [Boolean] True if operation was successful
        def self.remove_account(data_dir, username)
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          # Load existing data
          return false unless File.exist?(yaml_file)

          begin
            yaml_data = YAML.load_file(yaml_file)

            # Normalize username to UPCASE for consistent lookup
            normalized_username = username.to_s.upcase

            # Check if account exists
            return false unless yaml_data['accounts'] && yaml_data['accounts'][normalized_username]

            # Remove account
            yaml_data['accounts'].delete(normalized_username)

            # Save updated data with verification
            write_yaml_with_headers(yaml_file, yaml_data)
          rescue StandardError => e
            Lich.log "error: Error removing account: #{e.message}"
            false
          end
        end

        # Changes the password for an account
        # Updates the password for the specified account using normalized account name
        #
        # @param data_dir [String] Directory containing entry data
        # @param username [String] Account username
        # @param new_password [String] New password for the account
        # @return [Boolean] True if operation was successful
        def self.change_password(data_dir, username, new_password)
          # Normalize username to UPCASE for consistent storage
          normalized_username = username.to_s.upcase
          add_or_update_account(data_dir, normalized_username, new_password)
        end

        # Adds a character to an account
        # Normalizes account and character names for consistent storage
        # Prevents duplicate characters using normalized comparison
        # Returns detailed result information for user-friendly error messages
        #
        # @param data_dir [String] Directory containing entry data
        # @param username [String] Account username
        # @param character_data [Hash] Character data (char_name, game_code, game_name, frontend, etc.)
        # @return [Hash] Result hash with :success (Boolean) and :message (String) keys
        #   Success: { success: true, message: "Character added successfully" }
        #   Failure: { success: false, message: "Specific reason for failure" }
        def self.add_character(data_dir, username, character_data)
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          # Check if YAML file exists
          unless File.exist?(yaml_file)
            return { success: false, message: "No account data file found. Please add an account first." }
          end

          begin
            yaml_data = YAML.load_file(yaml_file)

            # Normalize username to UPCASE for consistent lookup
            normalized_username = username.to_s.upcase
            normalized_char_name = Lich::Common::Authentication::EntryStore.normalize_character_name(character_data[:char_name])

            if normalized_char_name.empty?
              return { success: false, message: "Character name cannot be empty." }
            end

            # Check if account exists
            unless yaml_data['accounts'] && yaml_data['accounts'][normalized_username]
              return { success: false, message: "Account '#{username}' not found. Please add the account first." }
            end

            # Initialize characters array if not present
            yaml_data['accounts'][normalized_username]['characters'] ||= []

            # Check for duplicate character using normalized comparison (both sides: older writes used a different form)
            # Including custom_launch allows multiple entries for same character with different launch configurations
            existing_character = yaml_data['accounts'][normalized_username]['characters'].find do |char|
              Lich::Common::Authentication::EntryStore.normalize_character_name(char['char_name']) == normalized_char_name &&
                char['game_code'] == character_data[:game_code] &&
                char['frontend'] == character_data[:frontend] &&
                char['custom_launch'] == character_data[:custom_launch]
            end

            # Return specific message if character already exists
            if existing_character
              return {
                success: false,
                message: "Character '#{normalized_char_name}' already exists for #{character_data[:game_code]} (#{character_data[:frontend]}) with this launch configuration. Duplicates are not allowed."
              }
            end

            # Add character data with normalized character name
            yaml_data['accounts'][normalized_username]['characters'] << {
              'char_name'         => normalized_char_name,
              'game_code'         => character_data[:game_code],
              'game_name'         => character_data[:game_name],
              'frontend'          => character_data[:frontend],
              'custom_launch'     => character_data[:custom_launch],
              'custom_launch_dir' => character_data[:custom_launch_dir]
            }

            # Save updated data with verification
            if write_yaml_with_headers(yaml_file, yaml_data)
              return { success: true, message: "Character '#{normalized_char_name}' added successfully." }
            else
              return { success: false, message: "Failed to save character data. Please check file permissions." }
            end
          rescue StandardError => e
            Lich.log "error: Error adding character: #{e.message}"
            return { success: false, message: "Error adding character: #{e.message}" }
          end
        end

        # Removes a character from an account with frontend precision
        # Uses normalized account and character names for consistent lookup
        #
        # @param data_dir [String] Directory containing entry data
        # @param username [String] Account username
        # @param char_name [String] Character name
        # @param game_code [String] Game code
        # @param frontend [String] Frontend identifier (optional for backward compatibility)
        # @param custom_launch [String, nil, Symbol] Exact custom launch command, or :__unset for legacy matching
        # @return [Boolean] True if operation was successful
        def self.remove_character(data_dir, username, char_name, game_code, frontend = nil, custom_launch = :__unset)
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          # Load existing data
          return false unless File.exist?(yaml_file)

          begin
            yaml_data = YAML.load_file(yaml_file)

            # Normalize username and character name for consistent lookup
            normalized_username = username.to_s.upcase
            normalized_char_name = Lich::Common::Authentication::EntryStore.normalize_character_name(char_name)

            # Check if account exists
            return false unless yaml_data['accounts'] &&
                                yaml_data['accounts'][normalized_username] &&
                                yaml_data['accounts'][normalized_username]['characters']

            # Find and remove character with frontend precision
            characters = yaml_data['accounts'][normalized_username]['characters']
            initial_count = characters.size

            characters.reject! do |char|
              # Normalize the stored side too, so records written in an older form stay removable
              matches_basic = Lich::Common::Authentication::EntryStore.normalize_character_name(char['char_name']) == normalized_char_name && char['game_code'] == game_code
              matches_custom_launch = custom_launch == :__unset ||
                                      char['custom_launch'].to_s.strip == custom_launch.to_s.strip

              if frontend.nil?
                # Backward compatibility: if no frontend specified, match any frontend
                matches_basic && matches_custom_launch
              else
                # Frontend precision: must match exact frontend
                matches_basic && char['frontend'] == frontend && matches_custom_launch
              end
            end

            # Check if any characters were removed
            return false if characters.size == initial_count

            # Save updated data with verification
            write_yaml_with_headers(yaml_file, yaml_data)
          rescue StandardError => e
            Lich.log "error: Error removing character: #{e.message}"
            false
          end
        end

        # Removes several characters in one load and one save, matching each by
        # char_name + game_code under any frontend and custom launch, as
        # {.remove_character} does with its defaults. One save means the entry.yaml
        # backup holds the file as it was before the whole batch, and a failed save
        # removes nothing.
        #
        # @param data_dir [String] Directory containing entry data
        # @param username [String] Account username
        # @param characters [Array<Array(String, String)>] [char_name, game_code] pairs
        # @return [Array<Array(String, String)>, false] the pairs that matched at least one
        #   record (nothing is written when none did), or false when the account is
        #   missing or the save fails
        def self.remove_characters(data_dir, username, characters)
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
          return false unless File.exist?(yaml_file)

          begin
            yaml_data = YAML.load_file(yaml_file)
            account = yaml_data.dig('accounts', username.to_s.upcase)
            return false unless account && account['characters']

            wanted = characters.map do |char_name, game_code|
              [Lich::Common::Authentication::EntryStore.normalize_character_name(char_name), game_code]
            end
            removed = []
            account['characters'].reject! do |char|
              key = [Lich::Common::Authentication::EntryStore.normalize_character_name(char['char_name']), char['game_code']]
              next false unless wanted.include?(key)

              removed << characters[wanted.index(key)]
              true
            end
            return [] if removed.empty?

            write_yaml_with_headers(yaml_file, yaml_data) && removed.uniq
          rescue StandardError => e
            Lich.log "error: Error removing characters: #{e.class}"
            false
          end
        end

        # Updates a character's properties
        #
        # @param data_dir [String] Directory containing entry data
        # @param username [String] Account username
        # @param char_name [String] Character name
        # @param game_code [String] Game code
        # @param updates [Hash] Properties to update
        # @return [Boolean] True if operation was successful
        def self.update_character(data_dir, username, char_name, game_code, updates)
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          # Load existing data
          return false unless File.exist?(yaml_file)

          begin
            yaml_data = YAML.load_file(yaml_file)

            # Check if account exists
            return false unless yaml_data['accounts'] &&
                                yaml_data['accounts'][username] &&
                                yaml_data['accounts'][username]['characters']

            # Find and update character
            characters = yaml_data['accounts'][username]['characters']
            character = characters.find { |char| char['char_name'] == char_name && char['game_code'] == game_code }

            return false unless character

            # Update properties
            updates.each do |key, value|
              character[key.to_s] = value
            end

            # Save updated data with verification
            write_yaml_with_headers(yaml_file, yaml_data)
          rescue StandardError => e
            Lich.log "error: Error updating character: #{e.message}"
            false
          end
        end

        # Reassigns exactly one saved entry without changing account credentials,
        # favorites or per-entry custom launch settings. Rejects stale selections
        # and duplicate destinations rather than editing a different entry.
        #
        # @param data_dir [String] saved entry directory
        # @param username [String] account name
        # @param char_name [String] character name
        # @param game_code [String] game instance
        # @param old_frontend [String] frontend of the selected entry
        # @param custom_launch [String, nil] exact selected custom command
        # @param frontend [String] new configured frontend identifier
        # @return [Boolean] whether the change was saved
        def self.update_launch_settings(data_dir, username, char_name, game_code, old_frontend:, custom_launch:, frontend: old_frontend)
          definition = Frontend.definition_for(frontend)
          return false if definition.dig(:metadata, :native_launch_only) && !custom_launch.to_s.strip.empty?

          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
          return false unless File.exist?(yaml_file)

          yaml_data = YAML.load_file(yaml_file)
          account = yaml_data.fetch('accounts', {}).find { |name, _| name.casecmp?(username) }&.last
          candidates = account&.fetch('characters', [])&.select do |character|
            character['char_name'] == char_name && character['game_code'] == game_code &&
              character['custom_launch'] == custom_launch
          end || []
          selected = candidates.select { |character| character['frontend'] == old_frontend }
          return false unless selected.one?

          character = selected.first
          return false if candidates.any? { |other| !other.equal?(character) && Frontend.canonical_name(other['frontend']) == definition[:id] }

          character['frontend'] = definition[:id]
          write_yaml_with_headers(yaml_file, yaml_data)
        rescue StandardError => e
          Lich.log "error: Could not change saved frontend: #{e.class}"
          false
        end

        # Converts authentication response data to character format for storage
        # Validates and filters character data, transforming from authentication response
        # format (symbol keys) to storage format (symbol keys with validation)
        #
        # @param auth_data [Array] Array of character hashes from authentication
        # @param frontend [String] Selected frontend for all characters
        # @return [Array] Array of character data hashes formatted for storage
        def self.convert_auth_data_to_characters(auth_data, frontend = 'stormfront')
          characters = []
          return characters unless auth_data.is_a?(Array)

          auth_data.each do |char_data|
            # Ensure we have the required fields with symbol keys (as returned by authentication)
            next unless char_data.is_a?(Hash) &&
                        char_data.key?(:char_name) &&
                        char_data.key?(:game_name) &&
                        char_data.key?(:game_code)

            characters << {
              char_name: char_data[:char_name],
              game_code: char_data[:game_code],
              game_name: char_data[:game_name],
              frontend: frontend
            }
          end

          characters
        end

        # Gets all accounts
        #
        # @param data_dir [String] Directory containing entry data
        # @return [Array] Array of account usernames
        def self.get_accounts(data_dir)
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          # Load existing data
          return [] unless File.exist?(yaml_file)

          begin
            yaml_data = YAML.load_file(yaml_file)
            yaml_data['accounts']&.keys || []
          rescue StandardError => e
            Lich.log "error: Error getting accounts: #{e.message}"
            []
          end
        end

        # Gets all accounts with their characters
        # Public provider API; no in-tree caller remains since the GTK
        # account manager view was retired
        #
        # @param data_dir [String] Directory containing entry data
        # @return [Hash] Hash of accounts with their characters
        def self.get_all_accounts(data_dir)
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          # Load existing data
          return {} unless File.exist?(yaml_file)

          begin
            yaml_data = YAML.load_file(yaml_file)
            return {} unless yaml_data['accounts']

            # Build accounts hash with characters
            accounts = {}
            yaml_data['accounts'].each do |username, account_data|
              accounts[username] = account_data['characters']&.map do |char|
                {
                  char_name: char['char_name'],
                  game_code: char['game_code'],
                  game_name: char['game_name'],
                  frontend: char['frontend'],
                  custom_launch: char['custom_launch'],
                  custom_launch_dir: char['custom_launch_dir']
                }
              end || []
            end

            accounts
          rescue StandardError => e
            Lich.log "error: Error getting all accounts: #{e.message}"
            {}
          end
        end

        # Gets all characters for an account
        #
        # @param data_dir [String] Directory containing entry data
        # @param username [String] Account username
        # @return [Array] Array of character data hashes
        def self.get_characters(data_dir, username)
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          # Load existing data
          return [] unless File.exist?(yaml_file)

          begin
            yaml_data = YAML.load_file(yaml_file)

            # Normalize username to UPCASE for consistent lookup
            normalized_username = username.to_s.upcase

            # Check if account exists
            return [] unless yaml_data['accounts'] &&
                             yaml_data['accounts'][normalized_username] &&
                             yaml_data['accounts'][normalized_username]['characters']

            # Return characters with symbolized keys
            yaml_data['accounts'][normalized_username]['characters'].map do |char|
              char.transform_keys(&:to_sym)
            end
          rescue StandardError => e
            Lich.log "error: Error getting characters: #{e.message}"
            []
          end
        end

        # Converts the YAML data to legacy format for compatibility
        #
        # @param data_dir [String] Directory containing entry data
        # @return [Array] Array of entry data in legacy format
        def self.to_legacy_format(data_dir)
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          # Load existing data
          return [] unless File.exist?(yaml_file)

          begin
            yaml_data = YAML.load_file(yaml_file)
            Lich::Common::Authentication::EntryStore.convert_yaml_to_legacy_format(yaml_data)
          rescue StandardError => e
            Lich.log "error: Error converting to legacy format: #{e.message}"
            []
          end
        end

        # Writes YAML data with proper headers
        # Private helper method to maintain consistent file format
        # Ensures top-level fields (encryption_mode, master_password_validation_test) are preserved
        # Preserves encrypted passwords by ensuring they are serialized as quoted strings
        #
        # @param yaml_file [String] Path to YAML file
        # @param yaml_data [Hash] YAML data structure
        # @return [Boolean] True if write succeeded
        def self.write_yaml_with_headers(yaml_file, yaml_data)
          Lich::Common::Authentication::EntryStore.write_yaml_file(yaml_file, yaml_data, backup: true)
          true
        rescue StandardError => e
          # Exception messages can contain serialized credentials; log only safe
          # operation, destination and OS error context.
          detail = e.is_a?(SystemCallError) ? " (errno=#{e.errno})" : ''
          Lich.log "error: Could not save account data to #{yaml_file.inspect}: #{e.class}#{detail}"
          false
        end
        private_class_method :write_yaml_with_headers
      end
    end
  end
end
