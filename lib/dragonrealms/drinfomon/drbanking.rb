# frozen_string_literal: true

module Lich
  module DragonRealms
    # DRBanking provides bank account tracking and vault information storage.
    #
    # Bank balances are tracked passively by parsing game output when players
    # deposit, withdraw, or check their balance at banks across Elanthia.
    #
    # Storage: each character's balances live in that character's own row of
    # the shared settings table (script STORE_SCRIPT, scope "<game>:<name>",
    # value { "Town" => copper }). Normally only that character's session
    # writes its row; the one-time migration and `;banks reset all` write all
    # of this game's rows, each in one transaction. Every read comes straight
    # from the database, and every write is an atomic read-modify-write. So
    # several sessions on one install can't overwrite each other's balances,
    # and `;banks all` always shows every character's latest recorded
    # balances. A row that can't be loaded is logged and treated as empty.
    #
    # Older versions kept every character in one game-wide row (script 'core',
    # scope "<game>", key 'banking'), and each session wrote back its own stale
    # copy of it. The first read or write that finds that row moves it into
    # per-character rows (see migrate_legacy!).
    #
    # Usage:
    #   DRBanking.my_accounts                    # Current character's bank balances
    #   DRBanking.all_accounts                   # All characters' bank balances
    #   DRBanking.update_balance("Crossings", 15000)  # Update a balance
    #   DRBanking.total_wealth                   # Sum of current character's balances
    #   DRBanking.total_wealth_all               # Sum across all characters
    #
    module DRBanking
      # Pattern constants for bank transaction parsing
      # Every pattern is pinned to where the game's own message starts, so
      # someone in the bank who says, whispers or thinks the same words
      # can't change the recorded balance. Speech always starts with the
      # speaker's name and puts the words in quotes.
      module Pattern
        # Start of a teller-bank line: the clerk's messages always begin
        # "The clerk", after any markup tags.
        CLERK = /\A(?:<[^>]*>)*The clerk /i.freeze

        # Start of a jar-bank deposit, withdrawal or balance line: the game
        # opens each with one of two lead-ins, after any markup tags. One
        # quotes the jar's label, so anything may come between the lead-in
        # and the message.
        # "Searching methodically through the shelves, you finally manage to locate the jar labeled "Surname, Name", and ..."
        # "You find your jar with little effort, thankfully, and thrust your hand inside.  ..."
        JAR = /\A(?:<[^>]*>)*(?:Searching methodically through the shelves|You find your jar with little effort).*?/i.freeze

        # Deposit a portion of money
        # "The clerk slides a small metal box across the counter into which you drop 1 platinum Kronars.  She counts them carefully and records the deposit in her ledger."
        DEPOSIT_PORTION = /#{CLERK}slides a small metal box across the counter into which you drop (?<amount>\d+) (?<denomination>\w+) (?<currency>Kronars|Lirums|Dokoras)/i.freeze

        # Deposit all money (teller bank)
        # "The clerk slides a small metal box across the counter into which you drop all your Kronars.  She counts them carefully and records the deposit in her ledger."
        DEPOSIT_ALL_TELLER = /#{CLERK}slides a small metal box across the counter into which you drop all your (?<currency>Kronars|Lirums|Dokoras)\.\s+She counts them carefully and records the deposit in her ledger/i.freeze

        # Deposit at a jar bank (Fang Cove), any amount. The line gives the
        # new balance in copper.
        # "... and drop your coins inside.  You cross through the old balance on the label and update it to reflect your new balance: 2728329 Dokoras."
        DEPOSIT_JAR = /#{JAR}You cross through the old balance on the label and update it to reflect your new balance(?::\s*(?<copper>\d+) (?<currency>Kronars|Lirums|Dokoras))?/i.freeze

        # Withdraw a portion of money
        # "The clerk counts out 5 gold Kronars and hands them over, making a notation in her ledger."
        # "... and thrust your hand inside.  You count out 1 platinum Dokoras and quickly pocket them, updating the notation on your jar."
        WITHDRAW_PORTION = /#{CLERK}counts out (?<amount>\d+) (?<denomination>platinum|gold|silver|bronze|copper) (?<currency>Kronars|Lirums|Dokoras) and hands them over, making a notation in her ledger|#{JAR}You count out (?<amount>\d+) (?<denomination>platinum|gold|silver|bronze|copper) (?<currency>Kronars|Lirums|Dokoras) and quickly pocket them, updating the notation on your jar/i.freeze

        # Withdraw all money. The jar form needs "and quickly pocket them":
        # a jar money-changer's "You count out all of your Kronars and drop
        # them in the proper jar" is an exchange, not a withdrawal.
        # "The clerk counts out all your Kronars and hands them over, making a notation in her ledger."
        # "... and thrust your hand inside.  You count out all of your Dokoras and quickly pocket them, updating the notation on your jar."
        WITHDRAW_ALL = /#{CLERK}counts out all your (?<currency>Kronars|Lirums|Dokoras) and hands them over|#{JAR}You count out all of your (?<currency>Kronars|Lirums|Dokoras) and quickly pocket them/i.freeze

        # Balance check
        # "The clerk pages through her ledger.  "Name, it looks like your current balance is 5 platinum Kronars.""
        # "The clerk pages through her ledger.  "Surname, Name," she says to herself.  "Here we are.  Your current balance is 10 gold, 5 silver Lirums.""
        # "... and carefully count out the contents of it.  As expected, there are 272 platinum, 8 gold, 3 silver, 2 bronze, and 9 copper Dokoras."
        BALANCE_CHECK = /#{CLERK}.*?(?:it looks like|"Here we are\.)\s*[Yy]our current balance is (?<balance>.*)\s+(?<currency>Kronars|Lirums|Dokoras)|#{JAR}As expected, there are (?<balance>.*)\s+(?<currency>Kronars|Lirums|Dokoras)/i.freeze

        # No account at this bank. A jar bank says so without the jar
        # lead-ins: a voice calls out (the words are in its quotes), or you
        # can't find your jar.
        # "The clerk flips through her ledger then says, "Name, you do not seem to have an account with us.  If you would like to open one, you need only deposit a few Kronars.""
        # "A voice behind you calls out, "I don't recognize you, ... Perhaps you should find a new deposit jar for your financial needs. ...""
        # "You sift through shelf after shelf of the jars -- "Gorund," "Wickett," ... but can't for the life of you find one with your name!"
        # "Perhaps you should find a new deposit jar for your financial needs.  Be sure to mark it with your name"
        NO_ACCOUNT = /#{CLERK}.*?you do not seem to have an account with us|\A(?:<[^>]*>)*(?:A voice behind you calls out, "I don't recognize you,.*?)?Perhaps you should find a new deposit jar for your financial needs|\A(?:<[^>]*>)*You sift through shelf after shelf of the jars/i.freeze
      end

      # Denomination multipliers for converting to copper
      DENOMINATION_VALUES = {
        'platinum' => 10_000,
        'gold'     => 1_000,
        'silver'   => 100,
        'bronze'   => 10,
        'copper'   => 1
      }.freeze

      # Currency to bank list mapping
      CURRENCY_BANKS = {
        'Kronars' => KRONAR_BANKS,
        'Lirums'  => LIRUM_BANKS,
        'Dokoras' => DOKORA_BANKS
      }.freeze

      # Key that held every character's balances in the legacy game-wide row
      SETTINGS_KEY = 'banking'

      # Script name of the per-character balance rows in script_auto_settings
      STORE_SCRIPT = 'core.banking'

      # Script name of the legacy game-wide row (InstanceSettings.game)
      LEGACY_SCRIPT = 'core'

      # Pattern for parsing balance amounts from strings
      BALANCE_AMOUNT_PATTERN = /(\d+)\s+(platinum|gold|silver|bronze|copper)/i.freeze

      # Thread-local key of the log lines held back while a transaction runs
      # (see in_transaction)
      DEFERRED_LOG_KEY = :lich_drbanking_deferred_log

      # Added to a failed balance write's error: nothing is cached, so the
      # change is gone and the recorded balance stays off until a BALANCE.
      SYNC_HINT = 'check BALANCE to sync'

      class << self
        # Returns the bank accounts of every character in this game, read
        # fresh from the database on every call (nothing is cached).
        # Characters with no recorded balance are left out. A database error
        # is reported and gives {}.
        # @return [Hash] { "CharName" => { "Town" => copper_amount } }
        def all_accounts
          read_all_accounts || {}
        end

        # Returns bank accounts for the current character (a fresh copy)
        # @return [Hash] { "Town" => copper_amount }
        def my_accounts
          read_my_accounts || {}
        end

        # Updates a bank balance for the current character
        # @param town [String] The town/bank name
        # @param copper [Integer] The balance in copper
        def update_balance(town, copper)
          stored = modify_my_accounts("save the #{town} balance", hint: SYNC_HINT) do |accounts|
            accounts[town] = copper.to_i
            accounts
          end
          return unless stored

          Lich::Messaging.msg('info', "DRBanking: Updated #{town} balance to #{format_currency(copper)}")
        end

        # Clears the balance for a town (no account)
        # @param town [String] The town/bank name
        def clear_balance(town)
          update_balance(town, 0)
        end

        # Calculates total wealth for current character
        # @return [Integer] Total copper across all banks
        def total_wealth
          my_accounts.values.sum
        end

        # Calculates total wealth across all characters
        # @return [Integer] Total copper across all characters and banks
        def total_wealth_all
          all_accounts.values.map { |banks| banks.values.sum }.sum
        end

        # Converts an amount and denomination to copper
        # @param amount [Integer, String] The amount
        # @param denomination [String] The denomination (platinum, gold, silver, bronze, copper)
        # @return [Integer] The value in copper
        def to_copper(amount, denomination)
          multiplier = DENOMINATION_VALUES[denomination.downcase] || 1
          amount.to_i * multiplier
        end

        # Parses a balance string like "5 platinum, 3 gold, 2 silver" into copper
        # @param balance_string [String] The balance text from game output
        # @return [Integer] The total value in copper
        def parse_balance_string(balance_string)
          return 0 if balance_string.nil? || balance_string.empty?

          copper = 0
          balance_string.scan(BALANCE_AMOUNT_PATTERN) do |amount, denom|
            copper += to_copper(amount, denom)
          end
          copper
        end

        # Formats copper amount as a readable currency string
        # @param copper [Integer, String] Amount in copper
        # @return [String] Formatted string like "5 platinum, 3 gold, 2 silver"
        def format_currency(copper)
          copper = copper.to_i
          return 'none' if copper <= 0

          parts = []
          DENOMINATION_VALUES.each do |name, value|
            count = copper / value
            if count > 0
              parts << "#{count} #{name}"
              copper %= value
            end
          end
          parts.empty? ? 'none' : parts.join(', ')
        end

        # Finds the current bank town based on room title
        # @return [String, nil] The town name or nil if not in a bank
        def current_bank_town
          room_title = XMLData.room_title
          return nil if room_title.nil? || room_title.empty?

          BANK_TITLES.each do |town, titles|
            return town if titles.any? { |title| room_title.include?(title.gsub('[[', '').gsub(']]', '')) }
          end
          nil
        end

        # Parses a line of game output for bank transactions
        # Called by DRParser for each line of server output
        # @param line [String] A line of game output
        # @note Uses explicit match variables instead of Regexp.last_match for reliability
        def parse(line)
          return unless line.is_a?(String)

          town = current_bank_town
          return unless town

          # Use explicit match variables instead of Regexp.last_match (more reliable)
          if (match = line.match(Pattern::DEPOSIT_PORTION))
            handle_deposit_portion(town, match)
          elsif line.match?(Pattern::DEPOSIT_ALL_TELLER)
            handle_deposit_all(town)
          elsif (match = line.match(Pattern::DEPOSIT_JAR))
            handle_deposit_jar(town, match)
          elsif (match = line.match(Pattern::WITHDRAW_PORTION))
            handle_withdraw_portion(town, match)
          elsif line.match?(Pattern::WITHDRAW_ALL)
            handle_withdraw_all(town)
          elsif (match = line.match(Pattern::BALANCE_CHECK))
            handle_balance_check(town, match)
          elsif line.match?(Pattern::NO_ACCOUNT)
            handle_no_account(town)
          end
        end

        # Displays bank balances for current character
        def display_banks
          # One read: the per-bank lines and the totals come from the same copy.
          accounts = read_my_accounts
          return unless accounts # the failed read was already reported

          if accounts.empty?
            Lich::Messaging.msg('info', 'DRBanking: No bank account info recorded.')
            return
          end

          Lich::Messaging.msg('info', 'DRBanking: Your bank balances:')
          Lich::Messaging.msg('info', '-' * 50)

          # Group by currency
          { 'Kronars' => KRONAR_BANKS, 'Lirums' => LIRUM_BANKS, 'Dokoras' => DOKORA_BANKS }.each do |currency, banks|
            currency_total = 0
            banks.each do |bank_town|
              next unless accounts[bank_town]

              amount = accounts[bank_town]
              currency_total += amount
              Lich::Messaging.msg('info', "  #{bank_town.rjust(25)}: #{format_currency(amount)}")
            end
            Lich::Messaging.msg('info', "  #{currency} Total:".rjust(27) + " #{format_currency(currency_total)}") if currency_total > 0
          end

          Lich::Messaging.msg('info', '-' * 50)
          Lich::Messaging.msg('info', "  #{'Grand Total:'.rjust(25)} #{format_currency(accounts.values.sum)}")
        end

        # Displays bank balances for all characters
        def display_banks_all
          accounts = read_all_accounts
          return unless accounts # the failed read was already reported

          if accounts.empty?
            Lich::Messaging.msg('info', 'DRBanking: No bank account info recorded for any character.')
            return
          end

          Lich::Messaging.msg('info', 'DRBanking: Bank balances for all characters:')
          Lich::Messaging.msg('info', '=' * 60)

          grand_total = 0
          accounts.each do |char_name, char_accounts|
            next if char_accounts.empty?

            char_total = char_accounts.values.sum
            grand_total += char_total

            Lich::Messaging.msg('info', "#{char_name}:")
            char_accounts.each do |town, amount|
              Lich::Messaging.msg('info', "    #{town.rjust(23)}: #{format_currency(amount)}")
            end
            Lich::Messaging.msg('info', "    #{'Character Total:'.rjust(23)} #{format_currency(char_total)}")
            Lich::Messaging.msg('info', '')
          end

          Lich::Messaging.msg('info', '=' * 60)
          Lich::Messaging.msg('info', "Grand Total (all characters): #{format_currency(grand_total)}")
        end

        # Balances are no longer cached, so there is nothing to reload.
        # Kept for compatibility; returns a fresh read, like all_accounts.
        def reload!
          all_accounts
        end

        # Reset current character's bank data. The row is overwritten without
        # being read, so a row that can't be loaded is cleared too.
        def reset_character!
          cleared = in_my_row_transaction('clear your bank data') do |db, scope|
            db.save_settings!(STORE_SCRIPT, {}, scope)
          end
          return unless cleared

          Lich::Messaging.msg('info', "DRBanking: Cleared bank data for #{character_name}.")
        end

        # Reset all bank data for all characters in this game.
        # Empties every character's row and removes the old game-wide row's
        # 'banking' key, in one transaction. Character rows are overwritten
        # without being read, so a character row that can't be loaded is
        # cleared too. An old game-wide row that can't be loaded is left as it
        # is, since it isn't DRBanking's alone.
        def reset_all!
          game = game_code
          unless game
            Lich::Messaging.msg('info', "DRBanking: Can't clear bank data before the game is known.")
            return
          end

          db = adapter
          in_transaction(db) do
            migrate_legacy!(db)
            db.scopes_by_prefix(STORE_SCRIPT, "#{game}:").each do |scope|
              db.save_settings!(STORE_SCRIPT, {}, scope)
            end
          end
          Lich::Messaging.msg('info', 'DRBanking: Cleared all bank data for all characters.')
        rescue StandardError => e
          report_storage_error('clear all bank data', e)
        end

        private

        def character_name
          XMLData.name
        end

        # @return [String, nil] the game code ("DR", "DRF"...), nil if not known yet
        def game_code
          game = XMLData.game.to_s
          game.empty? ? nil : game
        end

        # @return [String, nil] this character's row scope, nil if not known yet
        def my_scope
          game = game_code
          name = character_name.to_s
          return nil if game.nil? || name.empty?

          "#{game}:#{name}"
        end

        def adapter
          Lich::Common::Settings.db_adapter
        end

        # Reads every character's accounts (see all_accounts).
        # @return [Hash, nil] nil if the read failed (already reported)
        def read_all_accounts
          game = game_code
          return {} unless game

          db = adapter
          legacy = migrate_before_read(db, game)
          accounts = stored_accounts(db, game)
          # If the move failed, still show the old entries, read-only, for
          # characters with no row (the move would keep an existing row).
          if legacy
            prefix = "#{game}:"
            existing = db.scopes_by_prefix(STORE_SCRIPT, prefix)
            legacy.each { |name, towns| accounts[name] = towns unless existing.include?("#{prefix}#{name}") }
          end
          # An empty row is a character whose data was cleared.
          accounts.reject { |_name, towns| towns.empty? }
        rescue StandardError => e
          report_storage_error('read bank data', e)
          nil
        end

        # Reads this character's accounts: only this character's row, plus the
        # old shared row (loaded on every call to check for data left to
        # move). Gives what all_accounts gives for this character, or {}.
        # @return [Hash, nil] {} if the character or game isn't known yet;
        #   nil if the read failed (already reported)
        def read_my_accounts
          scope = my_scope
          return {} unless scope

          db = adapter
          name = character_name.to_s
          legacy = migrate_before_read(db, game_code)
          if legacy&.key?(name) && !db.scopes_by_prefix(STORE_SCRIPT, scope).include?(scope)
            return legacy[name] # the move failed; shown read-only
          end

          read_row(db, STORE_SCRIPT, scope)
        rescue StandardError => e
          report_storage_error('read bank data', e)
          nil
        end

        # Before a read: moves any legacy data into per-character rows.
        # @return [Hash, nil] the legacy entries if there were some and moving
        #   them failed (already reported); nil otherwise
        # @raise [Sequel::Error] if the legacy row can't be read
        def migrate_before_read(db, game)
          legacy = legacy_entries(read_row(db, LEGACY_SCRIPT, game), present_only: true)
          return nil unless legacy

          begin
            in_transaction(db) { migrate_legacy!(db) }
            nil
          rescue StandardError => e
            report_storage_error('move old bank data to per-character storage', e)
            legacy
          end
        end

        # Reads every character's row for this game.
        # @return [Hash] { "CharName" => { "Town" => copper } }
        def stored_accounts(db, game)
          prefix = "#{game}:"
          db.get_settings_by_scope_prefix(STORE_SCRIPT, prefix).each_with_object({}) do |(scope, towns), accounts|
            name = scope.delete_prefix(prefix)
            next if name.empty? || !towns.is_a?(Hash)

            accounts[name] = towns
          end
        end

        # Atomically changes this character's row, after moving any legacy
        # data in the same transaction. Yields a fresh copy of the row ({}
        # when there is none or it can't be loaded); the block returns the
        # Hash to store, or nil to store nothing.
        # @param action [String] what is being done, for error messages
        # @param hint [String, nil] added to the error message on failure
        # @return [Hash, nil] the stored Hash; nil if nothing was stored
        def modify_my_accounts(action, hint: nil)
          in_my_row_transaction(action, hint: hint) do |db, scope|
            updated = yield read_row(db, STORE_SCRIPT, scope)
            db.save_settings!(STORE_SCRIPT, updated, scope) unless updated.nil?
            updated
          end
        end

        # Runs the block in one transaction with this character's row scope,
        # after moving any legacy data. Any error is reported and gives nil.
        # @param action [String] what is being done, for error messages
        # @param hint [String, nil] added to the error message on failure
        # @yieldparam db [Lich::Common::DatabaseAdapter]
        # @yieldparam scope [String] this character's row scope
        # @return [Object, nil] what the block returned; nil on error
        def in_my_row_transaction(action, hint: nil)
          scope = my_scope
          unless scope
            Lich::Messaging.msg('info', "DRBanking: Can't #{action} before the character is known.")
            return nil
          end

          db = adapter
          in_transaction(db) do
            migrate_legacy!(db)
            yield db, scope
          end
        rescue StandardError => e
          report_storage_error(action, e, hint: hint)
          nil
        end

        # Runs the block in one write transaction (adapter.transaction), and
        # holds back the row problems logged meanwhile (see log_row_problem)
        # until the transaction has ended. Nested calls share the outermost
        # call's buffer. The held-back lines are written however the block
        # ends, error or not.
        #
        # This is defence in depth, not a fix for a known stall. Every
        # connection Lich opens to lich.db3 (the Sequel pool, Lich.db, the
        # session summary connection) waits for the lock in Ruby (see
        # Lich::SQLiteBusyWait), so another thread's write that starts while
        # this transaction holds the lock just waits for the commit. Holding
        # the log lines back still keeps log IO out of the write lock, which
        # every Lich session on this install waits on, and covers a connection
        # left on SQLite's C busy timeout (sqlite3 without the busy_handler
        # API): that waits with the GVL held, so this thread couldn't run again
        # to commit and the whole process would stall for the busy timeout.
        # @return [Object] what the block returned
        def in_transaction(db, &block)
          outer = Thread.current[DEFERRED_LOG_KEY]
          Thread.current[DEFERRED_LOG_KEY] = outer || []
          db.transaction(&block)
        ensure
          unless outer
            held = Thread.current[DEFERRED_LOG_KEY] || []
            Thread.current[DEFERRED_LOG_KEY] = nil
            held.each { |line| Lich.log(line) }
          end
        end

        # Logs a problem with a stored row: right away, or after the
        # transaction when called inside in_transaction.
        def log_row_problem(line)
          held = Thread.current[DEFERRED_LOG_KEY]
          held ? held << line : Lich.log(line)
        end

        # Moves the legacy game-wide blob into per-character rows. Must run
        # inside in_transaction. Safe to run any number of times, and
        # from several sessions at once:
        # - A character that already has a row keeps it (even one that can't
        #   be loaded). That row is newer than the blob, or was cleared on
        #   purpose.
        # - The 'banking' key leaves the old row in the same transaction, so
        #   the next run finds nothing to do.
        # @return [Boolean] true if there was legacy data to move
        def migrate_legacy!(db)
          game = game_code
          return false unless game

          entries = legacy_entries(read_row(db, LEGACY_SCRIPT, game), present_only: true)
          return false unless entries

          prefix = "#{game}:"
          existing = db.scopes_by_prefix(STORE_SCRIPT, prefix)
          entries.each do |name, towns|
            scope = "#{prefix}#{name}"
            next if existing.include?(scope)

            db.save_settings!(STORE_SCRIPT, towns, scope)
          end
          db.update_settings!(LEGACY_SCRIPT, game) do |row|
            row.delete(SETTINGS_KEY)
            row
          end
          true
        end

        # Reads one row. A row that can't be loaded (a damaged blob can make
        # Marshal.load raise almost any StandardError), or doesn't hold a
        # Hash, is logged and treated as empty, so one corrupted row can't
        # block every read and write of balances (a BALANCE line or
        # `;banks reset` overwrites a character's own row; the old game-wide
        # row is left as it is). Database errors still raise.
        # @return [Hash]
        def read_row(db, script, scope)
          row = db.get_settings(script, scope)
          return row if row.is_a?(Hash)

          log_row_problem("error: DRBanking ignoring settings row #{script}/#{scope} holding a #{row.class}")
          {}
        rescue Sequel::Error
          raise
        rescue StandardError => e
          log_row_problem("error: DRBanking ignoring unreadable settings row #{script}/#{scope}: #{e.class}: #{e.message}")
          {}
        end

        # Extracts the well-formed character entries from a legacy row.
        # DRBanking only ever stored Integer amounts; anything else (a
        # non-finite Float, a Rational...) is dropped, so it can't raise later.
        # @param row [Hash] the legacy game-wide row
        # @param present_only [Boolean] return nil when the row has no 'banking' key
        # @return [Hash, nil] { "CharName" => { "Town" => copper } }
        def legacy_entries(row, present_only: false)
          return nil if present_only && !(row.is_a?(Hash) && row.key?(SETTINGS_KEY))

          blob = row.is_a?(Hash) ? row[SETTINGS_KEY] : nil
          return {} unless blob.is_a?(Hash)

          blob.each_with_object({}) do |(name, towns), entries|
            next unless name.is_a?(String) && name.valid_encoding? && !name.strip.empty? && towns.is_a?(Hash)

            entries[name] = towns.each_with_object({}) do |(town, copper), clean|
              next unless town.is_a?(String)

              clean[town] = copper.to_i if copper.is_a?(Integer) || (copper.is_a?(Float) && copper.finite?)
            end
          end
        end

        def report_storage_error(action, error, hint: nil)
          suffix = hint ? " - #{hint}." : ''
          Lich::Messaging.msg('bold', "DRBanking: could not #{action}: #{error.class}: #{error.message}#{suffix}")
          Lich.log("error: DRBanking could not #{action}: #{error.class}: #{error.message}\n\t#{(error.backtrace || []).first(5).join("\n\t")}")
        end

        # Applies a deposit or withdrawal to the recorded balance, atomically.
        # Without a recorded balance there is nothing to apply it to.
        def change_balance(town, delta, description)
          unknown = false
          stored = modify_my_accounts("save the #{town} balance", hint: SYNC_HINT) do |accounts|
            if accounts[town].nil?
              unknown = true
              nil
            else
              accounts[town] = [accounts[town].to_i + delta, 0].max
              accounts
            end
          end

          if unknown
            Lich::Messaging.msg('info', "DRBanking: #{description}. No prior balance recorded - #{SYNC_HINT}.")
          elsif stored
            Lich::Messaging.msg('info', "DRBanking: Updated #{town} balance to #{format_currency(stored[town])}")
          end
        end

        def handle_deposit_portion(town, match)
          copper = to_copper(match[:amount].to_i, match[:denomination])
          change_balance(town, copper, "Deposited #{format_currency(copper)} at #{town}")
        end

        # A deposit-all line doesn't say how much went in, so ask the game for
        # the new balance (as drinfomon.lic did); BALANCE_CHECK records the
        # reply.
        def handle_deposit_all(town)
          Lich::Messaging.msg('info', "DRBanking: Deposited all money at #{town}. Checking balance...")
          request_balance
        end

        # Sends BALANCE straight to the game. parse runs on the game reader
        # thread (DRParser.parse), so this must not wait for a reply: a
        # blocking fput there would wait for output only that thread reads.
        # The echo matches how infomon shows the commands it sends.
        def request_balance
          respond "[drbanking]#{$SEND_CHARACTER}balance"
          Game._puts("#{$cmd_prefix}balance")
        end

        def handle_deposit_jar(town, match)
          # A jar deposit of any amount reports the new balance in copper
          return handle_deposit_all(town) unless match[:copper]

          update_balance(town, match[:copper].to_i)
        end

        def handle_withdraw_portion(town, match)
          copper = to_copper(match[:amount].to_i, match[:denomination])
          change_balance(town, -copper, "Withdrew #{format_currency(copper)} from #{town}")
        end

        def handle_withdraw_all(town)
          update_balance(town, 0)
          Lich::Messaging.msg('info', "DRBanking: Withdrew all money from #{town}.")
        end

        def handle_balance_check(town, match)
          balance_str = match[:balance]
          copper = parse_balance_string(balance_str)
          update_balance(town, copper)
        end

        def handle_no_account(town)
          clear_balance(town)
          Lich::Messaging.msg('info', "DRBanking: No account at #{town}.")
        end
      end
    end
  end
end
