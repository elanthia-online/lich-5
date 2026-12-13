# frozen_string_literal: true

module Lich
  module DragonRealms
    module DRCM
      module_function

      # Strips XML tags and decodes common HTML entities from game output lines.
      # @param lines [Array<String>] Array of raw game output lines
      # @return [Array<String>] Array of non-empty, trimmed strings with XML removed
      # @see DRC.strip_xml Delegates to shared utility
      def strip_xml(lines)
        DRC.strip_xml(lines)
      end

      def minimize_coins(copper)
        DENOMINATIONS.inject([copper, []]) do |result, denomination|
          remaining = result.first
          display = result.last
          if remaining / denomination.first > 0
            display << "#{remaining / denomination.first} #{denomination.last}"
          end
          [remaining % denomination.first, display]
        end.last
      end

      # Convert an amount to copper given a denomination name (abbreviation permitted).
      # If denomination is nil/empty, assumes coppers and logs a warning.
      # Supports fractional amounts (e.g., '1.5 plat' = 15000 copper).
      def convert_to_copper(amount, denomination)
        denomination = denomination.to_s.strip
        unless denomination.empty?
          DENOMINATION_VALUES.each do |name, multiplier|
            return (amount.to_f * multiplier).to_i if name.start_with?(denomination.downcase)
          end
        end
        Lich::Messaging.msg('bold', "DRCM: Unknown denomination, assuming coppers: #{denomination}")
        amount.to_i
      end

      # Returns full canonical currency name from an abbreviation.
      # e.g., "k" -> "kronars", "li" -> "lirums"
      def get_canonical_currency(currency)
        CURRENCIES.find { |c| c.start_with?(currency) }
      end

      # Converts an amount between DR currencies, accounting for exchange fees.
      # Use a negative fee to calculate how much is needed to receive a target amount.
      # Use a positive fee to calculate how much will be received after the exchange.
      def convert_currency(amount, from, to, fee)
        if fee < 0
          ((amount / EXCHANGE_RATES[from][to]).ceil / (1 + fee)).ceil
        else
          ((amount * EXCHANGE_RATES[from][to]).ceil * (1 - fee)).floor
        end
      end

      def hometown_currency(hometown_name)
        get_data('town')[hometown_name]['currency']
      end

      # Alias for backward compatibility - common-crafting.rb uses this name.
      def town_currency(town)
        hometown_currency(town)
      end

      def check_wealth(currency)
        DRC.bput("wealth #{currency}", /\(\d+ copper #{currency}\)/i, /No #{currency}/i).scan(/\d+/).first.to_i
      end

      def wealth(hometown)
        check_wealth(hometown_currency(hometown))
      end

      # Captures total on-hand wealth across all three currencies.
      # Returns a hash of currency name => copper value.
      # Uses DRC.capture_to_prompt for reliable bounded capture.
      #
      # When the reply does not arrive in time, a bold message is printed and all
      # zeros are returned. The WEALTH reply ends on the prompt, which is how a
      # complete reply is told from one cut off by the timeout. A cut-off reply
      # prints a bold message and returns what was parsed, with 0 for any
      # currency whose line never arrived.
      def get_total_wealth
        wealth_lines, complete = DRC.capture_to_prompt('wealth', /^Wealth:/)

        result = { 'kronars' => 0, 'lirums' => 0, 'dokoras' => 0 }
        if wealth_lines.empty?
          Lich::Messaging.msg("bold", "DRCM: Failed to capture WEALTH output (timeout).")
          return result
        end

        unless complete
          Lich::Messaging.msg("bold", "DRCM: WEALTH output was cut off (timeout); the result is incomplete.")
        end

        strip_xml(wealth_lines).each do |line|
          match = line.match(WEALTH_COPPER_REGEX)
          next unless match

          result[match[:currency].downcase] = match[:coppers].to_i
        end

        result
      end

      def ensure_copper_on_hand(copper, settings, hometown = nil)
        hometown = settings.hometown if hometown.nil?

        on_hand = wealth(hometown)
        return true if on_hand >= copper

        withdrawals = minimize_coins(copper - on_hand)

        withdrawals.all? { |amount| withdraw_exact_amount?(amount, settings, hometown) }
      end

      # Withdraws one amount of coins, from the bankbot or from the bank.
      #
      # The bankbot (dr-scripts bankbot.lic) is used only when it is enabled,
      # the requested town is the character's hometown (where the bot is kept)
      # and the bot is in its room. Otherwise the coins come from the bank of
      # the requested town, as {.get_money_from_bank} does.
      #
      # @param amount_as_string [String] amount and denomination, e.g. "5 gold"
      # @param settings [OpenStruct] character settings (hometown, bankbot_*)
      # @param hometown [String, nil] town to withdraw in; nil means settings.hometown
      # @return [Boolean] true when the coins were handed over; false when the
      #   bank's teller could not be reached, the bank refused, the bot
      #   refused the whisper, or a reply timed out
      #
      # @example
      #   DRCM.withdraw_exact_amount?('5 silver', settings)
      #   DRCM.withdraw_exact_amount?('12 platinum', settings, 'Riverhaven')
      #
      # @note A bot withdrawal counts only when "Your current balance is"
      #   arrives after ACCEPT TIP. That is the text bankbot.lic whispers after
      #   every withdrawal; how the game shows the whisper is unverified.
      def withdraw_exact_amount?(amount_as_string, settings, hometown = nil)
        hometown = settings.hometown if hometown.nil?

        if settings.bankbot_enabled && hometown == settings.hometown
          DRCT.walk_to(settings.bankbot_room_id)
          DRC.release_invisibility
          if DRRoom.pcs.include?(settings.bankbot_name)
            amount_convert, type = amount_as_string.split
            amount = convert_to_copper(amount_convert, type)
            currency = hometown_currency(hometown)
            case DRC.bput("whisper #{settings.bankbot_name} withdraw #{amount} #{currency}", 'offers you', 'Whisper what to who?')
            when 'offers you'
              DRC.bput('accept tip', 'Your current balance is').casecmp?('Your current balance is')
            else
              false
            end
          else
            get_money_from_bank(amount_as_string, settings, hometown)
          end
        else
          get_money_from_bank(amount_as_string, settings, hometown)
        end
      end

      # Withdraws one amount of coins at a town's bank teller.
      #
      # Nothing is withdrawn unless the character reaches that town's teller:
      # after a failed walk the character may be standing at another town's
      # teller, which would pay out its own currency and report success.
      #
      # @param amount_as_string [String] amount and denomination, e.g. "5 gold"
      # @param settings [OpenStruct] character settings (hometown)
      # @param hometown [String, nil] town whose bank to use; nil means settings.hometown
      # @return [Boolean] true when the clerk counted the coins out; false when
      #   the teller could not be reached, the bank refused, or the reply
      #   timed out
      #
      # @example
      #   DRCM.get_money_from_bank('5 gold', settings, 'Shard')
      def get_money_from_bank(amount_as_string, settings, hometown = nil)
        hometown = settings.hometown if hometown.nil?

        unless DRCT.walk_to(get_data('town')[hometown]['deposit']['id'])
          Lich::Messaging.msg('bold', "DRCM: Could not reach the #{hometown} bank teller. Not withdrawing #{amount_as_string}.")
          return false
        end
        DRC.release_invisibility
        loop do
          case DRC.bput("withdraw #{amount_as_string}", 'The clerk counts', 'The clerk tells',
                        'The clerk glares at you.', 'You count out', 'find a new deposit jar', 'If you value your hands',
                        'Hey!  Slow down!', "You must be at a bank teller's window to withdraw money",
                        "You don't have that much money", 'have an account',
                        /The clerk says, "I'm afraid you can't withdraw that much at once/,
                        /^How much do you wish to withdraw/i)
          when 'The clerk counts', 'You count out'
            break true
          when 'The clerk glares at you.', 'Hey!  Slow down!', "I don't know what you think you're doing"
            pause 15
          when 'The clerk tells', 'If you value your hands', 'find a new deposit jar',
            "You must be at a bank teller's window to withdraw money", "You don't have that much money",
            'have an account', /The clerk says, "I'm afraid you can't withdraw that much at once/,
            /^How much do you wish to withdraw/i
            break false
          else
            break false
          end
        end
      end

      def debt(hometown)
        currency = hometown_currency(hometown)
        DRC.bput('wealth', /\(\d+ copper #{currency}\)/i, /Wealth:/i).scan(/\d+/).first.to_i
      end

      # Deposits all coins at a town's bank and reads the balance back.
      #
      # In the character's hometown, keep_copper is withdrawn again at the same
      # teller (never from the bankbot), before CHECK BALANCE. A failed or
      # timed-out keep_copper withdrawal prints one bold DRCM line naming the
      # coins that did not come back; the rest are still withdrawn.
      #
      # @param keep_copper [Integer] copper to keep on hand after the deposit
      #   (withdrawn only in settings.hometown)
      # @param settings [OpenStruct] character settings (skip_bank, hometown)
      # @param hometown [String, nil] town whose bank to use; nil means settings.hometown
      # @return [Array(Integer, String), Array(nil, nil), nil] the bank balance in
      #   copper and its currency name (e.g. [5000, "Kronars"]); [nil, nil] when the
      #   balance reply is not recognised; nil when skip_bank is set, the
      #   town's teller could not be reached (nothing is deposited), or there
      #   is no teller
      #
      # @example
      #   balance, currency = DRCM.deposit_coins(500, settings)
      def deposit_coins(keep_copper, settings, hometown = nil)
        return if settings.skip_bank

        hometown = settings.hometown if hometown.nil?

        unless DRCT.walk_to(get_data('town')[hometown]['deposit']['id'])
          Lich::Messaging.msg('bold', "DRCM: Could not reach the #{hometown} bank teller. Cannot deposit coins.")
          return
        end
        DRC.release_invisibility
        DRC.bput('wealth', 'Wealth:')
        case DRC.bput('deposit all', 'you drop all your', 'You hand the clerk some coins', "You don't have any",
                      'There is no teller here', 'reached the maximum balance I can permit',
                      'You find your jar with little effort', 'Searching methodically through the shelves')
        when 'There is no teller here'
          Lich::Messaging.msg('bold', "DRCM: No teller found at this location. Cannot deposit coins.")
          return
        end
        if settings.hometown == hometown
          not_withdrawn = minimize_coins(keep_copper).reject { |amount| get_money_from_bank(amount, settings, hometown) }
          unless not_withdrawn.empty?
            Lich::Messaging.msg('bold', "DRCM: Could not withdraw #{not_withdrawn.join(', ')} of the #{keep_copper} copper to keep at the #{hometown} bank.")
          end
        end
        balance_result = DRC.bput('check balance',
                                  /current balance is .*? (?:Kronars?|Dokoras?|Lirums?)\."$/,
                                  /If you would like to open one, you need only deposit a few (?:Kronars?|Dokoras?|Lirums?)\."$/,
                                  /As expected, there are .*? (?:Kronars?|Dokoras?|Lirums?)\.$/,
                                  'Perhaps you should find a new deposit jar for your financial needs.  Be sure to mark it with your name')
        case balance_result
        when /current balance is (?<bal>.*?) (?<cur>Kronars?|Dokoras?|Lirums?)\."$/,
             /As expected, there are (?<bal>.*?) (?<cur>Kronars?|Dokoras?|Lirums?)\.$/
          match = balance_result.match(/(?:current balance is|As expected, there are) (?<bal>.*?) (?<cur>Kronars?|Dokoras?|Lirums?)/)
          currency = match[:cur]
          balance = 0
          match[:bal].gsub(/and /, '').split(', ').each do |amount_as_string|
            amount, denomination = amount_as_string.split
            balance += convert_to_copper(amount, denomination)
          end
        when /If you would like to open one, you need only deposit a few (?<cur>Kronars?|Dokoras?|Lirums?)\."$/
          match = balance_result.match(/deposit a few (?<cur>Kronars?|Dokoras?|Lirums?)/)
          balance = 0
          currency = match[:cur]
        when /Perhaps you should find a new deposit jar/
          balance = 0
          currency = 'Dokoras'
        end
        [balance, currency]
      end
    end
  end
end
