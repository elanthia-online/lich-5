# frozen_string_literal: true

require 'yaml'
require_relative 'entry_store'
require_relative '../gui/utilities'
require_relative '../gui/account_manager'
require_relative 'authenticator'
require_relative 'login_helpers'

module Lich
  module Common
    module Authentication
      # Headless password management operations for CLI execution
      # Thin wrapper around EntryStore and PasswordCipher
      # Handles: change account password, add account, change master password
      #
      # @example
      #   Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'NewPass123')
      module CLIPassword
        # Raised by {read_secret} when no secret can be read. The message is
        # user-facing and never contains the secret.
        class SecretInputError < StandardError; end

        # Reads a secret without it ever appearing on the command line.
        #
        # With +from_stdin+ (the caller saw --password-stdin) one line is read
        # from +input+ and only its line ending is removed, so leading and
        # trailing spaces are kept as the GUI keeps them. A leading UTF-8
        # byte-order mark is removed too: Windows PowerShell 5.1 puts one in
        # front of everything it pipes to a native program. Without it, the
        # secret is only read from a terminal, with echo off: a pipe is never
        # taken as a secret unless the caller asked for that, because a
        # launcher or wrapper that leaves stdin attached to something else
        # would otherwise send unrelated bytes to the auth server.
        #
        # The prompt is written to +output+, not passed to IO#getpass: getpass
        # writes its prompt and closing newline to $stderr, which lib/init.rb
        # has already pointed at the debug log by the time CLI commands run.
        #
        # @param prompt [String] prompt shown on the terminal
        # @param from_stdin [Boolean] true when --password-stdin was given
        # @param input [IO] where to read from (defaults to $stdin)
        # @param output [IO] where the terminal prompt goes (defaults to $stdout)
        # @return [String] the secret, without its trailing line ending
        # @raise [SecretInputError] at end-of-input, on an empty secret, or when
        #   there is no terminal to prompt on and +from_stdin+ is false
        def self.read_secret(prompt, from_stdin:, input: $stdin, output: $stdout)
          unless from_stdin || input.tty?
            raise SecretInputError, 'No terminal to prompt for the password on. ' \
                                    'To read it from a pipe, add --password-stdin.'
          end

          secret = if input.tty?
                     read_hidden_line(prompt, input, output)
                   else
                     strip_byte_order_mark(input.gets&.chomp)
                   end
          raise SecretInputError, 'Unable to read password from STDIN / terminal' if secret.nil?
          # Matches the GUI's Add Account tab, which refuses an empty password
          # rather than sending one to the auth server.
          raise SecretInputError, 'Password cannot be empty' if secret.empty?

          secret
        end

        # @api private
        # Reads one line from a terminal with echo off.
        #
        # @param prompt [String] prompt shown before reading
        # @param input [IO] the terminal
        # @param output [IO] where the prompt goes
        # @return [String, nil] the line without its line ending, or nil at end-of-input
        def self.read_hidden_line(prompt, input, output)
          require 'io/console'
          # Echo goes off before the prompt is shown. getpass only turns it off
          # once it starts reading, so a reply sent the moment the prompt
          # appears (an expect script, a password manager's auto-type) would
          # otherwise be shown on screen and then used.
          input.noecho do
            # On a POSIX terminal anything typed or pasted during startup was
            # already shown on screen. Discard it, as getpass(3) does, rather
            # than take a password the terminal has displayed. On Windows
            # iflush does nothing (io-console only implements it with
            # termios), and the console shows typed input only once a read
            # takes it, so early typing there is read, unseen.
            input.iflush
            # A job-control shell restores its own terminal modes when Ctrl-Z
            # gives it the terminal, so after fg echo would be back on. Turn it
            # off again and show the prompt again, as readpassphrase(3) does.
            # The handler goes in before the prompt is shown, so a stop at the
            # prompt is always caught.
            on_resume(lambda {
              input.echo = false
              output.print prompt
              output.flush
            }) do
              output.print prompt
              output.flush
              input.getpass
            end
          end
        ensure
          # Echo was off, so the Enter the user pressed never reached the screen.
          output.puts
        end
        private_class_method :read_hidden_line

        # @api private
        # Runs the block with a SIGCONT handler that calls on_continue, then
        # puts the previous handler back. Windows has no SIGCONT and no job
        # control, so there the block just runs.
        #
        # @param on_continue [#call] called each time the process is resumed
        # @yield the work to protect
        # @return [Object] the block's value
        def self.on_resume(on_continue)
          return yield unless Signal.list.key?('CONT')

          previous = Signal.trap('CONT') { on_continue.call }
          begin
            yield
          ensure
            Signal.trap('CONT', previous)
          end
        end
        private_class_method :on_resume

        # The UTF-8 encoding of U+FEFF, the byte-order mark. Built from bytes:
        # the AsciiOnlySource cop would autocorrect the escaped literal away.
        UTF8_BYTE_ORDER_MARK = [0xEF, 0xBB, 0xBF].pack('C*').freeze
        private_constant :UTF8_BYTE_ORDER_MARK

        # @api private
        # Removes one leading UTF-8 byte-order mark. Compared byte for byte, so
        # it works whatever encoding Ruby tagged the piped line with.
        #
        # @param line [String, nil] a line read from a pipe
        # @return [String, nil] +line+ without a leading byte-order mark
        def self.strip_byte_order_mark(line)
          return line unless line&.b&.start_with?(UTF8_BYTE_ORDER_MARK)

          line.byteslice(UTF8_BYTE_ORDER_MARK.bytesize..)
        end
        private_class_method :strip_byte_order_mark

        # @api private
        # Reads one line for a master-password prompt.
        #
        # On a terminal the line is read with echo off. The caller removes the
        # line ending with MasterPasswordManager.normalize_entry, so what was
        # typed is otherwise used as typed.
        #
        # Without a terminal nothing is read: a pipe is read only when the
        # command was given --password-stdin, and those commands read it with
        # read_secret instead. Until 5.26.0 these prompts read the pipe anyway,
        # with a deprecation warning.
        #
        # @param prompt [String] prompt shown before reading
        # @param input [IO] where to read from (defaults to $stdin)
        # @param output [IO] where the prompt and refusal go (defaults to $stdout)
        # @return [String, nil] the line as entered, or nil at end-of-input or
        #   when there is no terminal
        def self.read_master_password_line(prompt, input: $stdin, output: $stdout)
          return read_hidden_line(prompt, input, output) if input.tty?

          output.puts 'error: No terminal to prompt for the master password on. ' \
                      'To read it from a pipe, add --password-stdin (see: lich --help accounts).'
          nil
        end

        # @api private
        # Whether a master-password prompt can be shown: false without a
        # terminal, where read_master_password_line refuses to read.
        #
        # @param input [IO] where the prompt would read from (defaults to $stdin)
        # @return [Boolean]
        def self.master_password_prompt_available?(input = $stdin)
          input.tty?
        end

        # @api private
        # Reports a master-password prompt that returned nil, once. Without a
        # terminal, read_master_password_line has already said why and pointed
        # at --password-stdin, so nothing more is printed. On a terminal the
        # input ended (Ctrl-D, or Ctrl-Z then Enter on Windows).
        #
        # @param context [String] what failed, for the debug log
        # @param input [IO] where the prompt read from (defaults to $stdin)
        # @return [void]
        def self.report_unread_master_password(context, input: $stdin)
          if master_password_prompt_available?(input)
            puts 'error: Unable to read password from STDIN / terminal'
            Lich.log "error: #{context} - input ended"
          else
            Lich.log "error: #{context} - no terminal and no --password-stdin"
          end
        end

        # Changes account password in entry.yaml
        # Handles all encryption modes (plaintext, standard, enhanced)
        #
        # @param account [String] Account username
        # @param new_password [String] New plaintext password
        # @return [Integer] Exit code (0=success, 1=error, 2=not found)
        def self.change_account_password(account, new_password)
          # Normalize account name to uppercase (accounts are stored uppercase)
          account = account.upcase

          # Validate master password availability before attempting change
          unless validate_master_password_available
            return 1
          end

          data_dir = DATA_DIR
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          unless File.exist?(yaml_file)
            puts "error: entry.yaml not found at #{yaml_file}"
            return 2
          end

          begin
            yaml_data = YAML.safe_load_file(yaml_file, permitted_classes: [Symbol])
            encryption_mode = (yaml_data['encryption_mode'] || 'plaintext').to_sym

            # Find account
            unless yaml_data['accounts'] && yaml_data['accounts'][account]
              puts "error: Account '#{account}' not found"
              Lich.log "error: CLI change password failed - account '#{account}' not found"
              return 2
            end

            Lich.log "info: Changing password for account '#{account}' (mode: #{encryption_mode})"

            # Encrypt password based on mode
            encrypted = case encryption_mode
                        when :plaintext
                          new_password
                        when :standard
                          Lich::Common::GUI::PasswordCipher.encrypt(
                            new_password,
                            mode: :standard,
                            account_name: account
                          )
                        when :enhanced
                          master_password = Lich::Common::GUI::MasterPasswordManager.retrieve_master_password
                          if master_password.nil?
                            puts 'error: Enhanced mode requires master password in keychain'
                            Lich.log 'error: CLI change password failed - master password not in keychain'
                            return 1
                          end
                          Lich::Common::GUI::PasswordCipher.encrypt(
                            new_password,
                            mode: :enhanced,
                            account_name: account,
                            master_password: master_password
                          )
                        else
                          puts "error: Unknown encryption mode: #{encryption_mode}"
                          Lich.log "error: CLI change password failed - unknown encryption mode: #{encryption_mode}"
                          return 1
                        end

            raise StandardError, "Failed to encrypt account password" if encrypted.nil?

            # Update account password
            yaml_data['accounts'][account]['password'] = encrypted

            # Save YAML
            Lich::Common::Authentication::EntryStore.write_yaml_file(yaml_file, yaml_data)

            puts "success: Password changed for account '#{account}'"
            Lich.log "info: Password changed successfully for account '#{account}'"
            0
          rescue StandardError => e
            # CRITICAL: Only log e.message, NEVER log password values
            puts "error: #{e.message}"
            Lich.log "error: CLI change password failed for '#{account}': #{e.message}"
            1
          end
        end

        # Adds new account to entry.yaml
        # Authenticates with game servers to fetch all characters
        # Mimics GUI "Add Account" behavior
        #
        # @param account [String] Account username
        # @param password [String] Account password
        # @param frontend [String, nil] Frontend (wizard, stormfront, avalon, or nil)
        # @param prompt_frontend [Boolean] false when stdin has already been
        #   consumed (the password came in with --password-stdin), so asking for
        #   a frontend would only hit end-of-input; the frontend is then left
        #   unset, the same as pressing Enter at the prompt
        # @return [Integer] Exit code (0=success, 1=error, 2=auth failed)
        def self.add_account(account, password, frontend = nil, prompt_frontend: true)
          # Normalize account name to uppercase (accounts are stored uppercase)
          account = account.upcase

          data_dir = DATA_DIR
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          begin
            # Check if account already exists
            if File.exist?(yaml_file)
              yaml_data = YAML.safe_load_file(yaml_file, permitted_classes: [Symbol])
              if yaml_data['accounts'] && yaml_data['accounts'][account]
                puts "error: Account '#{account}' already exists"
                puts "Use --change-account-password to update the password."
                Lich.log "error: CLI add account failed - account '#{account}' already exists"
                return 1
              end
            end

            Lich.log "info: Adding account '#{account}' via CLI"

            # Authenticate with game servers to fetch characters (like GUI does)
            puts "Authenticating with game servers..."
            Lich.log "info: Authenticating account '#{account}' with game servers"
            auth_data = Lich::Common::Authentication.authenticate(
              account: account,
              password: password,
              legacy: true
            )

            unless auth_data && auth_data.is_a?(Array) && !auth_data.empty?
              puts "error: Authentication failed or no characters found"
              Lich.log "error: CLI add account failed - game server authentication failed for '#{account}'"
              return 2
            end

            Lich.log "info: Authentication successful - found #{auth_data.length} character(s)"

            # Determine frontend
            selected_frontend = if frontend
                                  # Frontend provided via --frontend flag
                                  Lich.log "info: Using provided frontend: #{frontend}"
                                  frontend
                                else
                                  # Check predominant frontend in YAML, or prompt
                                  predominant = determine_predominant_frontend(yaml_file, account)
                                  if predominant
                                    puts "Using predominant frontend: #{predominant}"
                                    Lich.log "info: Using predominant frontend: #{predominant}"
                                    predominant
                                  elsif prompt_frontend
                                    prompt_for_frontend
                                  end
                                end

            # Convert authentication data to character list
            character_list = Lich::Common::GUI::AccountManager.convert_auth_data_to_characters(
              auth_data,
              selected_frontend || 'stormfront'
            )

            # Save account + characters using AccountManager
            if Lich::Common::GUI::AccountManager.add_or_update_account(data_dir, account, password, character_list)
              puts "success: Account '#{account}' added with #{character_list.length} character(s)"
              Lich.log "info: Account '#{account}' added successfully with #{character_list.length} character(s)"
              if selected_frontend.nil? || selected_frontend.empty?
                puts "note: No frontend selected - characters stored with frontend stormfront"
                Lich.log "warning: No frontend selected for account '#{account}' - characters stored with frontend defaulted to stormfront"
              end
              0
            else
              puts "error: Failed to save account"
              Lich.log "error: CLI add account failed - could not save account '#{account}'"
              1
            end
          rescue StandardError => e
            # CRITICAL: Only log e.message, NEVER log password values
            puts "error: #{e.message}"
            Lich.log "error: CLI add account failed for '#{account}': #{e.message}"
            1
          end
        end

        # Re-fetches an account's character list from the game servers and merges it
        # into entry.yaml. Only characters the account does not already have stored are
        # appended, each with the selected frontend; every stored record for a character
        # the account already has - including its frontend, custom launch config, and
        # favorite flag, and including several records for the same character - is left
        # exactly as it was. Re-running a refresh that finds nothing new is therefore a
        # no-op that doesn't rewrite entry.yaml at all.
        # Mirrors add_account's authentication flow, but requires the account to
        # already exist (the opposite of add_account's guard), and authenticates using
        # the account's already-stored password (decrypted here) instead of a
        # CLI-supplied one, so the password never appears in shell history or `ps`.
        #
        # With game_codes, only characters on those instances are considered, so a
        # refresh can skip instances such as Prime Test (DRT, GST), whose characters
        # are snapshots that can belong to another account by now.
        #
        # With prune, stored characters the server no longer lists are removed too,
        # every record of each (any frontend or custom launch), so the account can be
        # synced after a character moves to another account. Only instances the server
        # listed are pruned (narrowed to game_codes when given): a stored character on
        # an instance the account is not subscribed to is left alone, because the
        # server never says what is there.
        #
        # @param account [String] Account username
        # @param frontend [String, nil] Frontend (wizard, stormfront, avalon, or nil)
        # @param game_codes [Array<String>, nil] Only add (and prune) characters on these
        #   game instances (e.g. ["DR", "DRF"]); nil considers every instance
        # @param prune [Boolean] Also remove stored characters the server no longer lists
        # @return [Integer] Exit code (0=success, 1=save error, 2=account not found, 3=auth failed, 4=decrypt failed)
        def self.refresh_characters(account, frontend = nil, game_codes: nil, prune: false)
          account = account.upcase

          data_dir = DATA_DIR
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          begin
            unless File.exist?(yaml_file)
              puts "error: Account '#{account}' not found"
              Lich.log "error: CLI refresh characters failed - entry.yaml not found"
              return 2
            end

            yaml_data = YAML.safe_load_file(yaml_file, permitted_classes: [Symbol])
            unless yaml_data['accounts'] && yaml_data['accounts'][account]
              puts "error: Account '#{account}' not found"
              Lich.log "error: CLI refresh characters failed - account '#{account}' not found"
              return 2
            end

            Lich.log "info: Refreshing characters for account '#{account}' via CLI"

            encryption_mode = (yaml_data['encryption_mode'] || 'plaintext').to_sym
            begin
              password = Lich::Common::Authentication::EntryStore.decrypt_password(
                yaml_data['accounts'][account]['password'],
                mode: encryption_mode,
                account_name: account
              )
            rescue StandardError => e
              # CRITICAL: Only log e.message, NEVER log password values
              puts "error: Failed to decrypt stored password: #{e.message}"
              Lich.log "error: CLI refresh characters failed - could not decrypt stored password for '#{account}': #{e.message}"
              return 4
            end

            # Authenticate with game servers to fetch characters (like GUI does)
            puts "Authenticating with game servers..."
            Lich.log "info: Authenticating account '#{account}' with game servers"
            auth_data = Lich::Common::Authentication.authenticate(
              account: account,
              password: password,
              legacy: true
            )

            # An instance with no characters adds no entries, so the instances --prune may
            # clear come from what the server listed, not from the characters returned.
            prune_codes = prune ? prunable_game_codes(auth_data, game_codes) : []
            skipped_codes = prune ? incomplete_prune_codes(auth_data, game_codes) : []

            unless auth_data.is_a?(Array) && (!auth_data.empty? || !prune_codes.empty?)
              puts "error: Authentication failed or no characters found"
              Lich.log "error: CLI refresh characters failed - game server authentication failed for '#{account}'"
              return 3
            end

            Lich.log "info: Authentication successful - found #{auth_data.length} character(s)"

            if game_codes
              instances = game_codes.join(', ')
              auth_data = auth_data.select { |char_data| char_data.is_a?(Hash) && game_codes.include?(char_data[:game_code]) }
              if auth_data.empty? && prune_codes.empty?
                puts "error: No characters found on #{instances}"
                Lich.log "error: CLI refresh characters failed - no characters on #{instances} for '#{account}'"
                return 3
              end
              Lich.log "info: Keeping #{auth_data.length} character(s) on #{instances}"
            end
            found = game_codes ? "found on #{game_codes.join(', ')}" : 'found'

            # Determine frontend
            selected_frontend = if frontend
                                  Lich.log "info: Using provided frontend: #{frontend}"
                                  frontend
                                else
                                  predominant = determine_predominant_frontend(yaml_file, account)
                                  if predominant
                                    puts "Using predominant frontend: #{predominant}"
                                    Lich.log "info: Using predominant frontend: #{predominant}"
                                    predominant
                                  else
                                    prompt_for_frontend
                                  end
                                end

            # Convert authentication data to character list
            character_list = Lich::Common::GUI::AccountManager.convert_auth_data_to_characters(
              auth_data,
              selected_frontend || 'stormfront'
            )

            # Defensive guard: on the only production path here (EAccess.auth's legacy
            # branch) every entry carries char_name/game_name/game_code, so this can't
            # currently happen. Guards against convert_auth_data_to_characters's filter (or
            # the auth path) changing later and silently reporting "success (0 found)" -
            # or, with prune, removing every stored character because none were converted.
            # An empty auth_data only gets here with prune, when a listed instance really
            # has no characters.
            if character_list.empty? && !auth_data.empty?
              puts "error: No valid characters found after conversion"
              Lich.log "error: CLI refresh characters failed - conversion produced no characters for '#{account}'"
              return 3
            end

            # Keep only characters the server reports that aren't already stored. A stored
            # character is the user's own record - they chose its frontend, custom launch,
            # and favorite flag - so a refresh must not restate it. add_or_update_account
            # keys character identity on char_name+game_code+frontend+custom_launch, and
            # every record built here carries the one selected frontend and a nil custom
            # launch, so handing it a stored character under any other frontend or launch
            # config would append a second entry rather than match the existing one.
            stored_characters = yaml_data['accounts'][account]['characters']
            new_characters = reject_stored_characters(character_list, stored_characters)
            # Listed means what the server returned, not what conversion kept, so a
            # conversion that drops some entries can't turn them into removals.
            unlisted = prune ? unlisted_characters(stored_characters, auth_data.grep(Hash), prune_codes) : []

            # Merge into existing account using AccountManager (preserves other data)
            unless new_characters.empty? ||
                   Lich::Common::GUI::AccountManager.add_or_update_account(data_dir, account, password, new_characters)
              puts "error: Failed to save characters"
              Lich.log "error: CLI refresh characters failed - could not save account '#{account}'"
              return 1
            end

            # One batch, so entry.yaml.bak keeps every pruned record and a failed save
            # removes nothing.
            removed = []
            unless unlisted.empty?
              removed = Lich::Common::GUI::AccountManager.remove_characters(data_dir, account, unlisted)
              unless removed
                names = unlisted.map { |char_name, game_code| "#{char_name} (#{game_code})" }.join(', ')
                puts "error: Failed to remove #{names}"
                Lich.log "error: CLI refresh characters failed - could not remove #{names} from '#{account}'"
                return 1
              end
            end
            removed.each do |char_name, game_code|
              puts "removed: #{char_name} (#{game_code}) - the server no longer lists it"
              Lich.log "info: Pruned #{char_name} (#{game_code}) from account '#{account}' - the server no longer lists it"
            end
            skipped_codes.each do |game_code|
              puts "note: Nothing pruned on #{game_code} - its character list did not match its count, rerun to retry"
              Lich.log "warning: Skipped pruning #{game_code} for '#{account}' - its C reply did not match its character count"
            end

            summary = [new_characters.empty? ? 'no new characters' : "#{new_characters.length} added"]
            summary << "#{removed.length} removed" if prune
            summary << "#{character_list.length} #{found}"
            puts "success: Characters refreshed for account '#{account}' (#{summary.join(', ')})"
            Lich.log "info: Characters refreshed for account '#{account}' (#{summary.join(', ')})"
            if !new_characters.empty? && (selected_frontend.nil? || selected_frontend.empty?)
              puts "note: No frontend selected - defaulted to stormfront, rerun with --frontend to change it"
              Lich.log "warning: No frontend selected for account '#{account}' - characters stored with frontend defaulted to stormfront"
            end
            0
          rescue StandardError => e
            # CRITICAL: Only log e.message, NEVER log password values
            puts "error: #{e.message}"
            Lich.log "error: CLI refresh characters failed for '#{account}': #{e.message}"
            1
          end
        end

        # Adds a single character to an existing account's entry.yaml record, with no
        # server round-trip. Thin CLI wrapper around AccountManager.add_character (the
        # same method the GUI's "Add Character" tab calls) - duplicate detection and
        # account-not-found messaging live there, not here.
        #
        # The game code is validated here rather than only at the CLI boundary: a
        # direct call carrying a retired code (LoginHelpers::RETIRED_GAME_CODES) or a runtime-only one would
        # otherwise persist a character record whose game_name is 'Unknown'.
        #
        # @param account [String] Account username
        # @param char_name [String] Character name
        # @param game_code [String] Game code (default 'DR' - DragonRealms)
        # @param frontend [String, nil] Frontend (wizard, stormfront, avalon, or nil)
        # @return [Integer] Exit code (0=success, 1=failure)
        def self.add_character(account, char_name, game_code: 'DR', frontend: nil)
          unless Lich::Common::Authentication::LoginHelpers.valid_game_code?(game_code)
            valid_codes = Lich::Common::Authentication::LoginHelpers::VALID_GAME_CODES.join(', ')
            puts "error: Invalid game code: #{game_code}"
            puts "Valid game codes: #{valid_codes}"
            Lich.log "error: CLI add character failed for '#{account}': invalid game code '#{game_code}'"
            return 1
          end

          account = account.upcase

          data_dir = DATA_DIR
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          begin
            selected_frontend = frontend || determine_predominant_frontend(yaml_file, account) || 'stormfront'

            character_data = {
              char_name: char_name,
              game_code: game_code,
              game_name: LoginHelpers::GAME_NAMES.fetch(game_code, 'Unknown'),
              frontend: selected_frontend,
              custom_launch: nil,
              custom_launch_dir: nil
            }

            result = Lich::Common::GUI::AccountManager.add_character(data_dir, account, character_data)

            if result[:success]
              puts "success: #{result[:message]}"
              Lich.log "info: CLI add character succeeded for '#{account}': #{result[:message]}"
              0
            else
              puts "error: #{result[:message]}"
              Lich.log "error: CLI add character failed for '#{account}': #{result[:message]}"
              1
            end
          rescue StandardError => e
            puts "error: #{e.message}"
            Lich.log "error: CLI add character failed for '#{account}': #{e.message}"
            1
          end
        end

        # Changes master password and re-encrypts all accounts
        # Only works in Enhanced encryption mode
        # Prompts for new password if not provided
        #
        # @param old_password [String] Current master password
        # @param new_password [String, nil] New master password (optional, will prompt if nil)
        # @return [Integer] Exit code (0=success, 1=error, 3=wrong mode)
        def self.change_master_password(old_password, new_password = nil)
          data_dir = DATA_DIR
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          unless File.exist?(yaml_file)
            puts "error: entry.yaml not found at #{yaml_file}"
            return 2
          end

          begin
            yaml_data = YAML.safe_load_file(yaml_file, permitted_classes: [Symbol])
            encryption_mode = (yaml_data['encryption_mode'] || 'plaintext').to_sym

            unless encryption_mode == :enhanced
              puts "error: Master password only used in Enhanced encryption mode"
              puts "Current mode: #{encryption_mode}"
              Lich.log "error: CLI change master password failed - wrong encryption mode: #{encryption_mode}"
              return 3
            end

            Lich.log "info: Starting CLI master password change"

            # Validate old password
            validation_test = yaml_data['master_password_validation_test']
            unless Lich::Common::GUI::MasterPasswordManager.validate_master_password(old_password, validation_test)
              puts 'error: Current master password incorrect'
              Lich.log 'error: CLI change master password failed - incorrect current password'
              return 1
            end

            Lich.log "info: Current master password validated successfully"

            # Use provided password or prompt for new password
            if new_password.nil?
              input = read_master_password_line("Enter new master password: ")
              if input.nil?
                report_unread_master_password('CLI change master password failed')
                return 1
              end
              new_password = Lich::Common::GUI::MasterPasswordManager.normalize_entry(input)

              input = read_master_password_line("Confirm new master password: ")
              if input.nil?
                report_unread_master_password('CLI change master password failed')
                return 1
              end
              confirm_password = Lich::Common::GUI::MasterPasswordManager.normalize_entry(input)

              unless new_password == confirm_password
                puts "error: Passwords do not match"
                Lich.log "error: CLI change master password failed - password confirmation mismatch"
                return 1
              end
            end

            refusal = Lich::Common::GUI::MasterPasswordManager.new_password_refusal(new_password)
            if refusal
              puts "error: #{refusal}"
              Lich.log "error: CLI change master password failed - #{refusal}"
              return 1
            end

            account_count = yaml_data['accounts'].length
            Lich.log "info: Re-encrypting #{account_count} account(s) with new master password"

            # Re-encrypt all accounts
            yaml_data['accounts'].each do |_username, account_data|
              # Decrypt with old password
              plaintext = Lich::Common::GUI::PasswordCipher.decrypt(
                account_data['password'],
                mode: :enhanced,
                master_password: old_password
              )

              raise StandardError, "Failed to decrypt account password" if plaintext.nil?

              # Encrypt with new password
              new_encrypted = Lich::Common::GUI::PasswordCipher.encrypt(
                plaintext,
                mode: :enhanced,
                master_password: new_password
              )

              raise StandardError, "Failed to encrypt account password" if new_encrypted.nil?

              account_data['password'] = new_encrypted
            end

            # Update validation test
            new_validation = Lich::Common::GUI::MasterPasswordManager.create_validation_test(new_password)
            raise StandardError, "Failed to create master password validation test" if new_validation.nil?
            yaml_data['master_password_validation_test'] = new_validation

            # Publish through the shared writer, restoring keychain state on failure.
            Lich::Common::Authentication::EntryStore.write_yaml_with_master_password(
              yaml_file, yaml_data, new_password,
              manager: Lich::Common::GUI::MasterPasswordManager
            )

            puts 'success: Master password changed'
            Lich.log 'info: Master password changed successfully via CLI'
            0
          rescue StandardError => e
            # CRITICAL: Only log e.message, NEVER log password values
            puts "error: #{e.message}"
            Lich.log "error: CLI change master password failed: #{e.message}"
            1
          end
        end

        # @api private
        # The instances whose stored characters a prune may remove: those the legacy
        # enumeration listed, narrowed to game_codes when given. A result without
        # that list (anything but an EAccess::LegacyCharacterList) prunes nothing.
        #
        # @param auth_data [Object] the legacy authentication result
        # @param game_codes [Array<String>, nil] the --game-code filter, if any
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
        # @param game_codes [Array<String>, nil] the --game-code filter, if any
        # @return [Array<String>] game codes read in part
        def self.incomplete_prune_codes(auth_data, game_codes)
          return [] unless auth_data.respond_to?(:incomplete_game_codes)

          incomplete = auth_data.incomplete_game_codes
          game_codes ? incomplete & game_codes : incomplete.dup
        end

        # @api private
        # The stored characters a prune removes: those on a prunable instance that the
        # server's list no longer includes. Identity is char_name + game_code, as in
        # reject_stored_characters, so each character appears once however many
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
          listed = fetched.map do |char|
            [Lich::Common::Authentication::EntryStore.normalize_character_name(char[:char_name]), char[:game_code]]
          end

          (stored || []).filter_map { |char|
            next unless game_codes.include?(char['game_code'])

            key = [Lich::Common::Authentication::EntryStore.normalize_character_name(char['char_name']), char['game_code']]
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
        # uses. A single character legitimately has several stored records - one per
        # frontend or custom launch config the user set up - and all of them describe
        # a character the server has already told us about, so any of them is enough
        # to consider it known.
        #
        # @param fetched [Array<Hash>] characters built from the auth response (symbol keys)
        # @param stored [Array<Hash>, nil] the account's entry.yaml characters (string keys)
        # @return [Array<Hash>] the subset of fetched not already present in stored
        def self.reject_stored_characters(fetched, stored)
          known = (stored || []).map do |char|
            [Lich::Common::Authentication::EntryStore.normalize_character_name(char['char_name']), char['game_code']]
          end

          fetched.reject do |char|
            known.include?([Lich::Common::Authentication::EntryStore.normalize_character_name(char[:char_name]), char[:game_code]])
          end
        end

        # @api private
        # Determines the predominant frontend among a single account's existing
        # characters. Scoped to one account so a multi-account entry.yaml doesn't
        # leak another account's frontend preference into this one.
        #
        # @param yaml_file [String] Path to entry.yaml
        # @param account [String] Account username (already upcased) to scope the count to
        # @return [String, nil] Predominant frontend or nil
        def self.determine_predominant_frontend(yaml_file, account)
          return nil unless File.exist?(yaml_file)

          yaml_data = YAML.safe_load_file(yaml_file, permitted_classes: [Symbol])
          account_data = yaml_data['accounts'] && yaml_data['accounts'][account]
          return nil unless account_data && account_data['characters']

          frontend_counts = Hash.new(0)
          account_data['characters'].each do |char|
            fe = char['frontend']
            frontend_counts[fe] += 1 if fe && !fe.empty?
          end

          return nil if frontend_counts.empty?

          frontend_counts.max_by { |_fe, count| count }&.first
        end

        # @api private
        # Prompts user for frontend selection
        #
        # @return [String, nil] Selected frontend or nil (user skipped)
        def self.prompt_for_frontend
          puts "\nSelect frontend (or press Enter to skip):"
          puts "  1. wizard"
          puts "  2. stormfront"
          puts "  3. avalon"
          print "Choice (1-3 or Enter): "

          input = $stdin.gets
          if input.nil?
            puts 'error: Unable to read input from STDIN / terminal'
            puts 'Please run this command interactively (not in a pipe or automated script without input)'
            return nil
          end
          choice = input.strip
          return nil if choice.empty?

          case choice
          when '1' then 'wizard'
          when '2' then 'stormfront'
          when '3' then 'avalon'
          else
            puts "Invalid choice, skipping frontend selection"
            nil
          end
        end

        # Validates if master password is available in keychain for enhanced mode
        # Checks: YAML exists, validation test present, keychain available with password
        #
        # @param data_dir [String] directory containing entry.yaml (defaults to DATA_DIR)
        # @return [Boolean] true if ready for operations, false if issues found
        def self.validate_master_password_available(data_dir: DATA_DIR)
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          unless File.exist?(yaml_file)
            puts "error: entry.yaml not found"
            return false
          end

          begin
            yaml_data = YAML.safe_load_file(yaml_file, permitted_classes: [Symbol])
            encryption_mode = (yaml_data['encryption_mode'] || 'plaintext').to_sym

            # Non-enhanced modes don't need master password
            return true unless encryption_mode == :enhanced

            # Check if validation test exists (indicator of Enhanced mode setup)
            unless yaml_data['master_password_validation_test']
              puts "error: No validation test found in entry.yaml"
              puts "Master password recovery may be needed"
              return false
            end

            # Check if keychain is available and has the password
            unless Lich::Common::GUI::MasterPasswordManager.keychain_available?
              puts "error: Keychain not available on this system"
              return false
            end

            master_password = Lich::Common::GUI::MasterPasswordManager.retrieve_master_password
            if master_password.nil? || master_password.empty?
              puts "error: Master password not found in keychain"
              puts "Use: lich --recover-master-password"
              puts "     to restore the master password from your accounts"
              Lich.log "info: Master password validation failed - keychain missing, user can recover"
              return false
            end

            true
          rescue StandardError => e
            Lich.log "error: Master password validation failed: #{e.message}"
            false
          end
        end

        # Recovers access to keychain by validating and restoring original master password
        # User re-enters original master password which is validated against validation_test
        # Account passwords remain unchanged (already encrypted with original password)
        # Only works in Enhanced encryption mode when validation test exists
        #
        # @param master_password [String, nil] Original master password (optional, will prompt if nil)
        # @return [Integer] Exit code (0=success, 1=error, 2=not found, 3=wrong mode)
        def self.recover_master_password(master_password = nil)
          data_dir = DATA_DIR
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)

          unless File.exist?(yaml_file)
            puts "error: entry.yaml not found at #{yaml_file}"
            return 2
          end

          begin
            yaml_data = YAML.safe_load_file(yaml_file, permitted_classes: [Symbol])
            encryption_mode = (yaml_data['encryption_mode'] || 'plaintext').to_sym

            unless encryption_mode == :enhanced
              puts "error: Master password recovery only works in Enhanced encryption mode"
              puts "Current mode: #{encryption_mode}"
              Lich.log "error: CLI recover master password failed - wrong encryption mode: #{encryption_mode}"
              return 3
            end

            # Must have validation test to validate password
            validation_test = yaml_data['master_password_validation_test']
            unless validation_test
              puts "error: No validation test found - cannot recover master password"
              Lich.log "error: CLI recover master password failed - no validation test"
              return 1
            end

            Lich.log "info: Starting master password recovery"

            # Get password to validate
            if master_password.nil?
              input = read_master_password_line("Enter master password: ")
              if input.nil?
                report_unread_master_password('CLI recover master password failed')
                return 1
              end
              master_password = Lich::Common::GUI::MasterPasswordManager.normalize_entry(input)
            end

            # The validation test decides, not the length: a password created before
            # the creation minimum existed must still be recoverable.
            # Validate password against validation test
            unless Lich::Common::GUI::MasterPasswordManager.validate_master_password(master_password, validation_test)
              puts "error: Password validation failed"
              Lich.log "error: CLI recover master password failed - password validation failed"
              return 1
            end

            Lich.log "info: Password validated successfully"

            # Store validated password in keychain
            unless Lich::Common::GUI::MasterPasswordManager.store_master_password(master_password)
              puts 'error: Failed to store master password in keychain'
              Lich.log 'error: CLI recover master password failed - keychain storage failed'
              return 1
            end

            puts 'success: Master password recovered and restored to keychain'
            Lich.log 'info: Master password recovered successfully via CLI'
            0
          rescue StandardError => e
            # CRITICAL: Only log e.message, NEVER log password values
            puts "error: #{e.message}"
            Lich.log "error: CLI recover master password failed: #{e.message}"
            1
          end
        end

        # @api private
        # Helper: Prompts user for a password with confirmation
        # Used for creating new master passwords or changing existing ones
        #
        # @param prompt [String] Prompt to show user (default: "Enter password")
        # @return [String, nil] Password if valid, nil if cancelled or error
        def self.prompt_and_confirm_password(prompt = "Enter password")
          input = read_master_password_line("#{prompt}: ")
          if input.nil?
            report_unread_master_password('Password prompt failed')
            return nil
          end
          password = Lich::Common::GUI::MasterPasswordManager.normalize_entry(input)

          input = read_master_password_line("Confirm #{prompt.downcase}: ")
          if input.nil?
            report_unread_master_password('Password confirmation failed')
            return nil
          end
          confirm_password = Lich::Common::GUI::MasterPasswordManager.normalize_entry(input)

          unless password == confirm_password
            puts "error: Passwords do not match"
            Lich.log "error: Password confirmation mismatch"
            return nil
          end

          refusal = Lich::Common::GUI::MasterPasswordManager.new_password_refusal(password)
          if refusal
            puts "error: #{refusal}"
            Lich.log "error: New master password refused - #{refusal}"
            return nil
          end

          password
        rescue StandardError => e
          Lich.log "error: Password prompt failed: #{e.message}"
          nil
        end

        # @api private
        # Gets master password from keychain or prompts user if not available
        # Used when entering Enhanced mode - checks keychain first, prompts if missing
        #
        # @return [String, nil] Master password or nil if unavailable/cancelled
        def self.get_master_password_from_keychain_or_prompt
          # Check if password already exists in keychain
          existing = Lich::Common::GUI::MasterPasswordManager.retrieve_master_password
          return existing if existing

          # Not in keychain, prompt user to create one
          puts "Creating new master password for Enhanced encryption mode..."
          prompt_and_confirm_password("Enter new master password")
        end

        # @api private
        # Prompts for master password (single prompt, no confirmation)
        # Used when validating current password when leaving Enhanced mode
        #
        # @return [String, nil] Master password or nil if unavailable
        def self.prompt_for_master_password
          input = read_master_password_line("Enter master password: ")
          if input.nil?
            report_unread_master_password('Master password prompt failed')
            return nil
          end
          Lich::Common::GUI::MasterPasswordManager.normalize_entry(input)
        rescue StandardError => e
          Lich.log "error: Master password prompt failed: #{e.message}"
          nil
        end
      end
    end
  end
end
