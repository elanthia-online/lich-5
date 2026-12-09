# frozen_string_literal: true

require_relative 'cli_options_registry'
require_relative 'one_shot_commands'
require_relative 'active_sessions_query'
require_relative '../authentication/cli_password'
require_relative 'cli_conversion'
require_relative 'cli_encryption_mode_change'
require_relative '../authentication/cli'
require_relative '../authentication/login_helpers'
require_relative '../authentication/web_login'
require_relative '../gui/game_selection'
require_relative 'cli_option_validator'

module Lich
  module Common
    module CLI
      # Orchestrates CLI operations: early-exit handlers for password management,
      # data conversion, and login flow. Dispatches from
      # OneShotCommands::HANDLERS, the table gem recovery also reads to decide
      # whether to relaunch a command after a repair.
      module CLIOrchestration
        # Execute registered CLI operations
        # Processes ARGV for early-exit CLI operations (password mgmt, conversion)
        # Also handles conversion detection for login attempts
        def self.execute
          ActiveSessionsQuery.execute

          ARGV.each do |arg|
            handler = OneShotCommands::HANDLERS[arg]
            send(handler) if handler
          end

          # Check for conversion needed before login attempt
          # This is not an early-exit operation - it detects a precondition for login
          if ARGV.include?('--login')
            check_conversion_needed_for_login
          end
        end

        def self.check_conversion_needed_for_login
          # Check if conversion is required
          if Lich::Common::CLI::CLIConversion.conversion_needed?(DATA_DIR)
            Lich::Common::CLI::CLIConversion.print_conversion_help_message
            exit 1
          end
        end

        def self.handle_change_account_password
          idx = ARGV.index { |a| a =~ /^--change-account-password$|^-cap$/ }
          account = ARGV[idx + 1]

          lich_script = File.join(LICH_DIR, 'lich.rbw')
          usage = "Usage: ruby #{lich_script} --change-account-password ACCOUNT [--password-stdin]\n" \
                  "   or: ruby #{lich_script} -cap ACCOUNT [--password-stdin]\n" \
                  'Prompts for the new password; with --password-stdin, reads one line from stdin instead.'

          account = CliOptionValidator.require_positional(account, name: 'ACCOUNT', usage: usage)

          password_stdin = ARGV.include?(PASSWORD_STDIN_FLAG)
          reject_command_line_secret(ARGV[idx + 2], name: 'NEWPASSWORD', usage: usage)
          new_password = if password_stdin
                           read_secret_or_exit('New password: ', from_stdin: true, usage: usage)
                         else
                           read_confirmed_secret_or_exit('New password: ', 'Confirm new password: ', usage: usage)
                         end

          exit Lich::Common::Authentication::CLIPassword.change_account_password(account, new_password)
        end

        # Exits with an error when the word in a secret's position is a
        # password given on the command line.
        #
        # Until 5.26.0 that word was used as the secret, with a deprecation
        # warning: a password on the command line is saved in shell history
        # and visible to other users in the process list. It is now refused.
        # An option-shaped word is left for the option parser, so
        # `-cap ACCOUNT --password-stdin` and `-aa ACCOUNT --frontend wizard`
        # read their flags. The error never includes the secret.
        #
        # @param slot [String, nil] the word in the secret's position
        # @param name [String] the secret's name in the error
        # @param usage [String] usage text printed with the error
        # @return [void]
        def self.reject_command_line_secret(slot, name:, usage:)
          return if slot.nil? || slot.start_with?('-')

          # On $stdout like every other CLI message: lib/init.rb has already
          # pointed $stderr at the debug log, where the user would never see it.
          $stdout.puts "error: #{name} on the command line is no longer accepted: it is saved in your shell history " \
                       'and visible to other users in the process list.'
          $stdout.puts "Leave #{name} off to be prompted for it, or pipe it in with --password-stdin."
          $stdout.puts usage
          exit 1
        end

        # Reads a secret for a command handler, exiting with the usage text
        # when it cannot be read.
        #
        # @param prompt [String] prompt shown on the terminal
        # @param from_stdin [Boolean] true when --password-stdin was given
        # @param usage [String] usage text printed with an error
        # @return [String] the secret
        def self.read_secret_or_exit(prompt, from_stdin:, usage:)
          Lich::Common::Authentication::CLIPassword.read_secret(prompt, from_stdin: from_stdin)
        rescue Lich::Common::Authentication::CLIPassword::SecretInputError => e
          $stdout.puts "error: #{e.message}"
          $stdout.puts usage
          exit 1
        end

        # Prompts on the terminal for a new secret and its confirmation. What
        # is typed is hidden, so a mistyped secret would otherwise be stored
        # unseen.
        #
        # @param prompt [String] prompt for the secret
        # @param confirm_prompt [String] prompt for the confirmation
        # @param usage [String] usage text printed with an error
        # @return [String] the confirmed secret
        def self.read_confirmed_secret_or_exit(prompt, confirm_prompt, usage:)
          secret = read_secret_or_exit(prompt, from_stdin: false, usage: usage)
          return secret if secret == read_secret_or_exit(confirm_prompt, from_stdin: false, usage: usage)

          $stdout.puts 'error: Passwords do not match'
          exit 1
        end

        # Flag that tells a command to read its password from stdin.
        PASSWORD_STDIN_FLAG = '--password-stdin'

        def self.handle_add_account
          idx = ARGV.index { |a| a =~ /^--add-account$|^-aa$/ }
          account = ARGV[idx + 1]

          lich_script = File.join(LICH_DIR, 'lich.rbw')
          usage = "Usage: ruby #{lich_script} --add-account ACCOUNT [--password-stdin] [--frontend FRONTEND]\n" \
                  "   or: ruby #{lich_script} -aa ACCOUNT [--password-stdin] [--frontend FRONTEND]\n" \
                  'Prompts for the password; with --password-stdin, reads one line from stdin instead.'

          account = CliOptionValidator.require_positional(account, name: 'ACCOUNT', usage: usage)

          password_stdin = ARGV.include?(PASSWORD_STDIN_FLAG)
          reject_command_line_secret(ARGV[idx + 2], name: 'PASSWORD', usage: usage)

          # Validated before the password is read and before the legacy conversion
          # below, so a malformed command exits without prompting or writing
          # entry.yaml.
          frontend = CliOptionValidator.extract_flag_value(
            '--frontend',
            usage: usage,
            valid_values: Lich::Common::Authentication::LoginHelpers::VALID_FRONTENDS
          )

          begin
            password = Lich::Common::Authentication::CLIPassword.read_secret('Password: ', from_stdin: password_stdin)
          rescue Lich::Common::Authentication::CLIPassword::SecretInputError => e
            $stdout.puts "error: #{e.message}"
            $stdout.puts usage
            exit 1
          end

          # Check if YAML file exists; if not, check for DAT and auto-convert to plaintext
          yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(DATA_DIR)
          unless File.exist?(yaml_file)
            if Lich::Common::CLI::CLIConversion.conversion_needed?(DATA_DIR)
              $stdout.puts ''
              $stdout.puts '=' * 80
              $stdout.puts 'WARNING: No YAML entry file found. Legacy entry.dat detected.'
              $stdout.puts 'Creating plaintext YAML file to support this operation.'
              $stdout.puts '=' * 80
              $stdout.puts ''
              $stdout.puts 'SECURITY NOTICE: Plaintext storage is not recommended except for'
              $stdout.puts 'accessibility requirements. Passwords will be stored in clear text.'
              $stdout.puts ''
              $stdout.puts 'To upgrade encryption later, use:'
              $stdout.puts "  ruby #{File.join(LICH_DIR, 'lich.rbw')} --change-encryption-mode enhanced"
              $stdout.puts '  or: -cem enhanced'
              $stdout.puts '=' * 80
              $stdout.puts ''

              # Perform plaintext conversion
              success = Lich::Common::CLI::CLIConversion.convert(DATA_DIR, :plaintext)
              unless success
                $stdout.puts 'error: Failed to create YAML file from legacy data.'
                exit 1
              end
              # Continue with add-account operation below
            end
            # No DAT file either - CLIPassword.add_account will create new YAML
          end

          exit Lich::Common::Authentication::CLIPassword.add_account(
            account, password, frontend, prompt_frontend: !password_stdin
          )
        end

        def self.handle_refresh_characters
          idx = ARGV.index { |a| a =~ /^--refresh-characters$|^-rc$/ }
          account = ARGV[idx + 1]

          lich_script = File.join(LICH_DIR, 'lich.rbw')
          usage = "Usage: ruby #{lich_script} --refresh-characters ACCOUNT [--frontend FRONTEND] [--game-code CODE[,CODE...]] [--prune]\n" \
                  "   or: ruby #{lich_script} -rc ACCOUNT [--frontend FRONTEND] [--game-code CODE[,CODE...]] [--prune]"

          account = CliOptionValidator.require_positional(account, name: 'ACCOUNT', usage: usage)

          frontend = CliOptionValidator.extract_flag_value(
            '--frontend',
            usage: usage,
            valid_values: Lich::Common::Authentication::LoginHelpers::VALID_FRONTENDS
          )
          game_codes = extract_game_code_list(usage)
          prune = ARGV.include?('--prune')
          exit Lich::Common::Authentication::CLIPassword.refresh_characters(account, frontend, game_codes: game_codes, prune: prune)
        end

        # Reads a comma-separated --game-code list (e.g. "DR,DRF"). Exits with the
        # usage message when the flag has no value or any code in it is not a
        # recognized game code.
        #
        # @param usage [String] usage line printed alongside any error message
        # @return [Array<String>, nil] the game codes, without duplicates, or nil
        #   when --game-code was not supplied
        # @api private
        def self.extract_game_code_list(usage)
          value = CliOptionValidator.extract_flag_value('--game-code', usage: usage)
          return nil if value.nil?

          codes = value.split(',', -1).map(&:strip)
          unless codes.all? { |code| Lich::Common::Authentication::LoginHelpers.valid_game_code?(code) }
            CliOptionValidator.reject_invalid_value(
              '--game-code',
              value,
              valid_values: Lich::Common::Authentication::LoginHelpers::VALID_GAME_CODES,
              usage: usage
            )
          end

          codes.uniq
        end

        def self.handle_add_character
          idx = ARGV.index { |a| a =~ /^--add-character$|^-ac$/ }
          account = ARGV[idx + 1]
          char_name = ARGV[idx + 2]

          lich_script = File.join(LICH_DIR, 'lich.rbw')
          usage = "Usage: ruby #{lich_script} --add-character ACCOUNT CHAR_NAME --game-code CODE [--frontend FRONTEND]\n" \
                  "   or: ruby #{lich_script} -ac ACCOUNT CHAR_NAME --game-code CODE [--frontend FRONTEND]"

          account = CliOptionValidator.require_positional(account, name: 'ACCOUNT', usage: usage)
          char_name = CliOptionValidator.require_positional(char_name, name: 'CHAR_NAME', usage: usage)

          game_code = CliOptionValidator.extract_flag_value('--game-code', usage: usage)
          if game_code.nil?
            $stdout.puts 'error: --game-code is required'
            $stdout.puts usage
            exit 1
          end

          unless Lich::Common::Authentication::LoginHelpers.valid_game_code?(game_code)
            CliOptionValidator.reject_invalid_value(
              '--game-code',
              game_code,
              valid_values: Lich::Common::Authentication::LoginHelpers::VALID_GAME_CODES,
              usage: usage
            )
          end

          frontend = CliOptionValidator.extract_flag_value(
            '--frontend',
            usage: usage,
            valid_values: Lich::Common::Authentication::LoginHelpers::VALID_FRONTENDS
          )

          exit Lich::Common::Authentication::CLIPassword.add_character(
            account,
            char_name,
            game_code: game_code,
            frontend: frontend
          )
        end

        def self.handle_change_master_password
          idx = ARGV.index { |a| a =~ /^--change-master-password$|^-cmp$/ }

          lich_script = File.join(LICH_DIR, 'lich.rbw')
          usage = "Usage: ruby #{lich_script} --change-master-password [--password-stdin]\n" \
                  "   or: ruby #{lich_script} -cmp [--password-stdin]\n" \
                  "Prompts for the current master password, then the new one.\n" \
                  'With --password-stdin, reads the current password from the first line of stdin and the new one from the second.'

          password_stdin = ARGV.include?(PASSWORD_STDIN_FLAG)
          reject_command_line_secret(ARGV[idx + 1], name: 'OLDPASSWORD', usage: usage)
          new_password = nil
          if password_stdin
            old_password = read_secret_or_exit('Current master password: ', from_stdin: true, usage: usage)
            new_password = read_secret_or_exit('New master password: ', from_stdin: true, usage: usage)
          else
            # The new password is prompted for once this one has been checked.
            old_password = read_secret_or_exit('Current master password: ', from_stdin: false, usage: usage)
          end

          exit Lich::Common::Authentication::CLIPassword.change_master_password(old_password, new_password)
        end

        def self.handle_recover_master_password
          idx = ARGV.index { |a| a =~ /^--recover-master-password$|^-rmp$/ }

          lich_script = File.join(LICH_DIR, 'lich.rbw')
          usage = "Usage: ruby #{lich_script} --recover-master-password [--password-stdin]\n" \
                  "   or: ruby #{lich_script} -rmp [--password-stdin]\n" \
                  'Prompts for the master password; with --password-stdin, reads one line from stdin instead.'

          password_stdin = ARGV.include?(PASSWORD_STDIN_FLAG)
          reject_command_line_secret(ARGV[idx + 1], name: 'PASSWORD', usage: usage)
          master_password = (read_secret_or_exit('Enter master password: ', from_stdin: true, usage: usage) if password_stdin)

          # Left nil, recover_master_password prompts for it.
          exit Lich::Common::Authentication::CLIPassword.recover_master_password(master_password)
        end

        def self.handle_convert_entries
          idx = ARGV.index('--convert-entries')
          encryption_mode_str = ARGV[idx + 1]

          if encryption_mode_str.nil?
            lich_script = File.join(LICH_DIR, 'lich.rbw')
            $stdout.puts 'error: Missing required argument'
            $stdout.puts "Usage: ruby #{lich_script} --convert-entries [plaintext|standard|enhanced]"
            exit 1
          end

          unless %w[plaintext standard enhanced].include?(encryption_mode_str)
            $stdout.puts "error: Invalid encryption mode: #{encryption_mode_str}"
            $stdout.puts 'Valid modes: plaintext, standard, enhanced'
            exit 1
          end

          # For enhanced mode, prompt for master password and store in keychain before conversion
          # This way migrate_from_legacy will find it in keychain and not try to show GUI dialog
          if encryption_mode_str == 'enhanced'
            require_relative '../gui/master_password_manager'
            master_password = if ARGV.include?(PASSWORD_STDIN_FLAG)
                                piped_new_master_password
                              else
                                Lich::Common::Authentication::CLIPassword.prompt_and_confirm_password('Enter new master password for enhanced encryption')
                              end
            if master_password.nil?
              # Without a terminal the prompt has already said to add
              # --password-stdin; nothing was cancelled.
              puts 'error: Master password creation cancelled' if Lich::Common::Authentication::CLIPassword.master_password_prompt_available?
              exit 1
            end

            # Store password in keychain so ensure_master_password_exists finds it
            stored = Lich::Common::GUI::MasterPasswordManager.store_master_password(master_password)
            unless stored
              puts 'error: Failed to store master password in keychain'
              exit 1
            end
          end

          # Perform conversion
          success = Lich::Common::CLI::CLIConversion.convert(
            DATA_DIR,
            encryption_mode_str
          )

          if success
            $stdout.puts 'Conversion completed successfully!'
            exit 0
          else
            $stdout.puts 'Conversion failed. Please check the logs for details.'
            exit 1
          end
        end

        # Reads the new master password for --convert-entries enhanced from
        # stdin and applies the rule every new master password must pass.
        #
        # @return [String] the accepted password
        def self.piped_new_master_password
          lich_script = File.join(LICH_DIR, 'lich.rbw')
          usage = "Usage: ruby #{lich_script} --convert-entries enhanced [--password-stdin]\n" \
                  'Prompts for the new master password; with --password-stdin, reads one line from stdin instead.'
          password = read_secret_or_exit('Enter new master password: ', from_stdin: true, usage: usage)
          refusal = Lich::Common::GUI::MasterPasswordManager.new_password_refusal(password)
          return password unless refusal

          $stdout.puts "error: #{refusal}"
          exit 1
        end

        def self.handle_change_encryption_mode
          idx = ARGV.index { |a| a =~ /^--change-encryption-mode$|^-cem$/ }
          mode_arg = ARGV[idx + 1]

          lich_script = File.join(LICH_DIR, 'lich.rbw')
          usage = "Usage: ruby #{lich_script} --change-encryption-mode MODE [--password-stdin]\n" \
                  "       ruby #{lich_script} -cem MODE [--password-stdin]\n" \
                  "Modes: plaintext, standard, enhanced\n" \
                  'Prompts for the master password when the change needs one; with --password-stdin, reads it from stdin instead.'

          if mode_arg.nil?
            $stdout.puts 'error: Missing encryption mode'
            $stdout.puts usage
            exit 1
          end

          new_mode = mode_arg.to_sym

          # --master-password PASSWORD put the new master password on the
          # command line. Deprecated until 5.26.0; now refused.
          mp_flag = ARGV.find { |a| ['--master-password', '-mp'].include?(a) }
          if mp_flag
            $stdout.puts "error: #{mp_flag} is no longer accepted: a password on the command line is saved in your " \
                         'shell history and visible to other users in the process list.'
            $stdout.puts 'Leave it off to be prompted for the master password, or pipe it in with --password-stdin.'
            $stdout.puts usage
            exit 1
          end

          password_stdin = ARGV.include?(PASSWORD_STDIN_FLAG)
          exit Lich::Common::CLI::EncryptionModeChange.change_mode(new_mode, password_stdin: password_stdin)
        end

        # Standalone probe of the HTTPS web-login fallback path (see
        # https://github.com/elanthia-online/lich-5/wiki/Web-Login-Protocol-Analysis). Exercises
        # WebLogin.auth_with_timeout directly against play.net -- independent
        # of the real login path (Authenticator.authenticate), which also
        # uses WebLogin, either forced via --auth-provider=web or
        # automatically as a fallback when EAccess is unreachable.
        #
        # @return [void] exits the process; never returns normally
        def self.handle_web_login_test
          idx = ARGV.index('--web-login-test')
          account = ARGV[idx + 1]
          char_name = ARGV[idx + 2]

          lich_script = File.join(LICH_DIR, 'lich.rbw')
          usage = "Usage: ruby #{lich_script} --web-login-test ACCOUNT CHAR_NAME --game-code CODE\n" \
                  "Reads the account's password from data/entry.yaml (ACCOUNT must already be saved there).\n" \
                  'This is a standalone probe of the HTTPS web-login fallback path -- it does NOT ' \
                  'touch the normal EAccess login flow.'

          account = CliOptionValidator.require_positional(account, name: 'ACCOUNT', usage: usage)
          char_name = CliOptionValidator.require_positional(char_name, name: 'CHAR_NAME', usage: usage)

          game_code = CliOptionValidator.extract_flag_value(
            '--game-code',
            usage: usage,
            valid_values: Lich::Common::Authentication::LoginHelpers::VALID_GAME_CODES
          )
          if game_code.nil?
            $stdout.puts 'error: --game-code is required'
            $stdout.puts usage
            exit 1
          end

          entries = Lich::Common::Authentication::EntryStore.load_saved_entries(DATA_DIR, false)
          entry = entries.find { |e| e[:user_id].to_s.casecmp?(account) }
          if entry.nil?
            $stdout.puts "error: Account '#{account}' not found in #{Lich::Common::Authentication::EntryStore.yaml_file_path(DATA_DIR)}"
            exit 1
          end

          $stdout.puts "Probing web login fallback for #{account} / #{char_name} (#{game_code})..."

          begin
            login_info = Lich::Common::Authentication::WebLogin.auth_with_timeout(
              account: account,
              password: entry[:password],
              character: char_name,
              game_code: game_code
            )
            $stdout.puts 'Success:'
            # KEY is a live, usable one-time game-server credential -- printing
            # it would leave a real secret in terminal scrollback/log capture
            # for a probe that never consumes it. Only non-secret connection
            # metadata is shown.
            login_info.each { |k, v| $stdout.puts "  #{k.upcase}=#{k == 'key' ? '[scrubbed]' : v}" }
            exit 0
          rescue Lich::Common::Authentication::WebLogin::AuthenticationError => e
            $stdout.puts "error: web login failed: #{e.error_code}"
            exit 1
          rescue StandardError => e
            $stdout.puts "error: #{e.class}: #{e.message}"
            exit 1
          end
        end
      end
    end
  end
end
